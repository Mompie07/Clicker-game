--!strict

local DashService = {}
DashService.Name = "DashService"
DashService.Dependencies =
	{ "TimeService", "CombatantService", "MovementService", "CooldownService", "SpatialQueryService" }

local Signal = require(game.ReplicatedStorage.Packages.Signal)
local Loader = require(game.ReplicatedStorage.Shared.Framework.Loader)
local Net = require(game.ReplicatedStorage.Shared.Framework.Net)
local Log = require(game.ReplicatedStorage.Shared.Framework.Log)
local DashDefs = require(game.ReplicatedStorage.Shared.Movement.DashDefs)
local DashMath = require(game.ReplicatedStorage.Shared.Movement.DashMath)
local CollisionDefs = require(game.ReplicatedStorage.Shared.Physics.CollisionDefs)
local CombatantModule = require(game.ReplicatedStorage.Shared.Combat.Combatant)

export type Combatant = CombatantModule.Combatant
export type DashSession = {
	variant: string,
	def: DashDefs.DashVariantDef,
	startTime: number,
	duration: number,
	startPos: Vector3,
	lastValidPos: Vector3,
	lastSample: number,
	initialDir: Vector3,
	airborne: boolean,
	npcImpulseId: string?,
	requestSeq: number?,
	skipStrictOnce: boolean,
}

-- Fired when a dash session begins (combatant, variant, speed, duration).
DashService.DashStarted = Signal.new()
-- Fired when a session ends for any reason (combatant, variant, reason,
-- requestSeq).
DashService.DashEnded = Signal.new()
-- Fired when session validation detects excessive displacement
-- (combatant, variant, displacement, allowed).
DashService.DashViolated = Signal.new()

local _sessions: { [string]: DashSession } = {}
local _airDashes: { [string]: number } = {}

local TimeService: any
local CombatantService: any
local MovementService: any
local CooldownService: any
local SpatialQueryService: any

local function isAirborne(combatant: Combatant): boolean
	local humanoid = combatant.humanoid
	return humanoid ~= nil and humanoid.FloorMaterial == Enum.Material.Air
end

local function horizontalDisplacement(a: Vector3, b: Vector3): number
	return Vector3.new(a.X - b.X, 0, a.Z - b.Z).Magnitude
end

function DashService:CanBegin(combatant: Combatant, _def: any): (boolean, string?)
	if CooldownService:IsOnCooldown(combatant, DashDefs.GroupKey) then
		return false, "Cooldown"
	end
	if isAirborne(combatant) and (_airDashes[combatant.id] or 0) >= DashDefs.MaxAirDashes then
		return false, "AirDashExhausted"
	end
	return true, nil
end

-- Starts a validated dash session. `worldDir` is only used for the NPC
-- movement-impulse path; player combatants drive their own root velocity on
-- the client and are bounded here by displacement validation. `requestSeq`
-- ties the session to the client's predicted dash request so an early end
-- can stop the matching local actuator.
function DashService:Begin(combatant: Combatant, def: any, worldDir: Vector3?, requestSeq: number?): boolean
	local variant = def.dash and def.dash.variant
	local variantDef = variant and DashDefs.Variants[variant]
	if not variantDef then
		return false
	end
	local root = combatant.root
	if not root then
		return false
	end

	DashService:End(combatant, "replaced")

	-- Real clock: a dash drives real velocity and the client predicts in real
	-- time, so session timing and the displacement bound must not scale.
	local now = TimeService:GetUnscaled()
	local airborne = isAirborne(combatant)
	if airborne then
		_airDashes[combatant.id] = (_airDashes[combatant.id] or 0) + 1
	end

	CooldownService:Start(combatant, DashDefs.GroupKey, DashDefs.GroupCooldown)

	-- The declared dash direction is the session's steering origin: travel
	-- may bend away from it at most maxTurnRateDeg*elapsed (camera steering is
	-- legal, instant reversals are not).
	local initialDir = worldDir or root.CFrame.LookVector
	initialDir = Vector3.new(initialDir.X, 0, initialDir.Z)
	if initialDir.Magnitude < 1e-4 then
		initialDir = Vector3.zAxis
	else
		initialDir = initialDir.Unit
	end

	local session: DashSession = {
		variant = variant,
		def = variantDef,
		startTime = now,
		duration = variantDef.duration,
		startPos = root.Position,
		lastValidPos = root.Position,
		lastSample = now,
		initialDir = initialDir,
		airborne = airborne,
		npcImpulseId = nil,
		requestSeq = requestSeq,
		skipStrictOnce = false,
	}
	_sessions[combatant.id] = session

	if combatant.model then
		combatant.model:SetAttribute("DashVariant", variant)
	end

	if combatant.player == nil then
		local dir = worldDir or root.CFrame.LookVector
		session.npcImpulseId = MovementService:ApplyImpulse(combatant, dir, variantDef.speed, variantDef.duration)
	end

	DashService.DashStarted:Fire(combatant, variant, variantDef.speed, variantDef.duration)
	return true
end

function DashService:End(combatant: Combatant, reason: string)
	local session = _sessions[combatant.id]
	if not session then
		return
	end
	_sessions[combatant.id] = nil

	if session.npcImpulseId then
		MovementService:CancelImpulse(session.npcImpulseId)
	end
	if combatant.model then
		combatant.model:SetAttribute("DashVariant", nil)
	end
	-- A natural completion needs no correction (the predicted dash already
	-- stopped itself); every other end must close the client's actuator.
	-- The target must be a live Player Instance: departed players and spec
	-- fake players (plain tables that spoof IsDescendantOf) are not valid
	-- FireClient targets.
	local player = combatant.player
	if
		player ~= nil
		and typeof(player) == "Instance"
		and player:IsA("Player")
		and player:IsDescendantOf(game)
		and reason ~= "completed"
	then
		Net.FireClient("DashSessionEnded", player, {
			requestSeq = session.requestSeq,
			variant = session.variant,
			reason = reason,
		})
	end
	DashService.DashEnded:Fire(combatant, session.variant, reason, session.requestSeq)
end

function DashService:IsDashing(combatant: Combatant): boolean
	return _sessions[combatant.id] ~= nil
end

function DashService:GetVariant(combatant: Combatant): string?
	local session = _sessions[combatant.id]
	return session and session.variant or nil
end

-- Raycast between two validation samples against the combatant's own
-- collision group: the ray hits exactly what the character physically
-- collides with (its own group self-skips — no filter gymnastics), so a
-- dash segment that ends in-bounds but crossed a wall still violates.
local function segmentBlocked(combatant: Combatant, from: Vector3, to: Vector3): boolean
	local delta = to - from
	if delta.Magnitude < 1e-3 then
		return false
	end
	local group = CollisionDefs.GetGroupForCombatant(combatant.kind)
	local result = SpatialQueryService:Raycast(from, delta, {
		collisionGroup = group,
		exclude = if combatant.model then { combatant.model } else nil,
	})
	return result ~= nil
end

local function validateSession(combatant: Combatant, session: DashSession, now: number)
	local stepDt = now - session.lastSample
	if stepDt < DashDefs.ValidationSampleInterval then
		return
	end
	session.lastSample = now

	local root = combatant.root
	if not root then
		DashService:End(combatant, "noRoot")
		return
	end

	local elapsed = now - session.startTime
	local allowed = DashMath.MaxDisplacement(
		session.def.speed,
		session.duration,
		elapsed,
		DashDefs.ValidationSlackRatio,
		DashDefs.ValidationSlackStuds
	)
	local displacement = horizontalDisplacement(root.Position, session.startPos)

	local violation: string? = nil
	if displacement > allowed then
		violation = "displacement"
	end

	-- Strict intermediate-motion checks: a knockback or impulse that landed
	-- mid-dash legitimately moved the root, so the sample after such an event
	-- skips these checks (the total displacement bound above still applies).
	if not violation then
		if session.skipStrictOnce then
			session.skipStrictOnce = false
		else
			local stepDelta = root.Position - session.lastValidPos
			local stepDisp = horizontalDisplacement(root.Position, session.lastValidPos)
			local stepAllowed =
				DashMath.StepAllowed(session.def.speed, stepDt, DashDefs.ValidationSlackRatio, DashDefs.StepSlackStuds)
			if stepDisp > stepAllowed then
				violation = "step"
			elseif
				stepDisp >= DashDefs.SteeringMinStepStuds
				and not DashMath.WithinTurnBudget(
					session.initialDir,
					stepDelta,
					elapsed,
					session.def.maxTurnRateDeg,
					DashDefs.SteeringSlackDeg
				)
			then
				violation = "steering"
			elseif segmentBlocked(combatant, session.lastValidPos, root.Position) then
				violation = "obstruction"
			end
		end
	end

	if violation then
		-- Bound + correct: restore the last accepted position and interrupt.
		root.CFrame = CFrame.new(session.lastValidPos) * root.CFrame.Rotation
		Log.Warn("DashService", "dash violation", {
			combatant = combatant.id,
			variant = session.variant,
			check = violation,
			displacement = displacement,
			allowed = allowed,
		})
		-- End the session BEFORE firing DashViolated: listeners (CombatService)
		-- cancel the move, which ends the session again — ending first keeps
		-- "violation" as the end reason (and the client-facing message)
		-- instead of the cancellation's "dashViolation".
		DashService:End(combatant, "violation")
		DashService.DashViolated:Fire(combatant, session.variant, displacement, allowed)
		return
	end

	session.lastValidPos = root.Position
end

function DashService:OnInit()
	TimeService = Loader.GetService("TimeService") :: any
	CombatantService = Loader.GetService("CombatantService") :: any
	MovementService = Loader.GetService("MovementService") :: any
	CooldownService = Loader.GetService("CooldownService") :: any
	SpatialQueryService = Loader.GetService("SpatialQueryService") :: any

	-- A legitimate knockback/impulse landing mid-dash moves the root outside
	-- the strict step/steering/obstruction bounds for that moment — mute
	-- those checks for the next validation sample only. The total
	-- displacement bound still applies.
	local function softenNextSample(combatant: Combatant)
		local session = _sessions[combatant.id]
		if session then
			session.skipStrictOnce = true
		end
	end
	MovementService.KnockbackApplied:Connect(function(combatant: Combatant, _velocity: Vector3)
		softenNextSample(combatant)
	end)
	MovementService.ImpulseApplied:Connect(function(combatant: Combatant, _speed: number, _duration: number)
		softenNextSample(combatant)
	end)

	TimeService.Heartbeat:Connect(function(_scaledDt: number, _rawDt: number)
		local now = TimeService:GetUnscaled()
		for id, session in pairs(_sessions) do
			local combatant = CombatantService:Get(id)
			if combatant then
				validateSession(combatant, session, now)
			end
		end
		for id, count in pairs(_airDashes) do
			if count > 0 and not _sessions[id] then
				local combatant = CombatantService:Get(id)
				if combatant and not isAirborne(combatant) then
					_airDashes[id] = 0
				end
			end
		end
	end)

	CombatantService.CombatantDied:Connect(function(combatant: Combatant)
		DashService:End(combatant, "died")
		_airDashes[combatant.id] = 0
	end)
	CombatantService.CombatantRemoved:Connect(function(combatant: Combatant)
		DashService:End(combatant, "removed")
		_airDashes[combatant.id] = nil
	end)
end

return DashService
