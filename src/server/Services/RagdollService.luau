--!strict

local RagdollService = {}
RagdollService.Name = "RagdollService"
RagdollService.Dependencies = {
	"TimeService",
	"Scheduler",
	"PlayerService",
	"CharacterService",
	"CombatantService",
	"StateService",
	"MovementService",
	"CollisionService",
}
RagdollService.LifecycleListeners = { "PlayerLeaving" }

local Trove = require(game.ReplicatedStorage.Packages.Trove)
local Signal = require(game.ReplicatedStorage.Packages.Signal)
local Log = require(game.ReplicatedStorage.Shared.Framework.Log)
local Guard = require(game.ReplicatedStorage.Shared.Framework.Guard)
local Loader = require(game.ReplicatedStorage.Shared.Framework.Loader)
local CombatantModule = require(game.ReplicatedStorage.Shared.Combat.Combatant)
local RagdollDefs = require(game.ReplicatedStorage.Shared.Physics.RagdollDefs)
local RagdollRig = require(game.ReplicatedStorage.Shared.Physics.RagdollRig)

export type Combatant = CombatantModule.Combatant
export type RagdollType = RagdollDefs.RagdollType
export type RagdollRequest = RagdollDefs.RagdollRequest

type RagdollSession = {
	combatant: Combatant,
	model: Model,
	humanoid: Humanoid,
	root: BasePart,
	statusHandle: number?,
	trove: any,
	tier: RagdollType,
	endTime: number,
	scheduledId: string,
	task: any,
	-- Set once the session has ended (any reason): RagdollEnded fires at most
	-- once, and ended entries linger only as corpse-cleanup bookkeeping until
	-- CombatantRemoved.
	ended: boolean?,
	originalCanCollide: { [string]: boolean },
	originalMassless: boolean,
	recoveryImmunity: number?,
}

local _sessions: { [string]: RagdollSession } = {}

-- (combatant, tier, durationSeconds, launchSpeed) — launchSpeed is the
-- applied force magnitude, 0 when the request carried no force.
RagdollService.RagdollStarted = Signal.new()
-- (combatant, tier, remainingSeconds, launchSpeed)
RagdollService.RagdollExtended = Signal.new()
-- (combatant, reason)
RagdollService.RagdollEnded = Signal.new()

local TimeService: any
local Scheduler: any
local CombatantService: any
local StateService: any
local MovementService: any
local CollisionService: any

local function getTorso(model: Model): BasePart?
	local found = model:FindFirstChild("Torso")
	if found and found:IsA("BasePart") then
		return found :: BasePart
	end
	return nil
end

local function setLimbCollisions(model: Model, value: boolean, record: { [string]: boolean })
	for _, partName in ipairs(RagdollDefs.CollidableLimbParts) do
		local child = model:FindFirstChild(partName)
		if child and child:IsA("BasePart") then
			local part = child :: BasePart
			record[partName] = part.CanCollide
			part.CanCollide = value
		end
	end
end

local function restoreLimbCollisions(model: Model, record: { [string]: boolean })
	for partName, value in pairs(record) do
		local child = model:FindFirstChild(partName)
		if child and child:IsA("BasePart") then
			(child :: BasePart).CanCollide = value
		end
	end
end

-- Applies the request's launch force and returns its speed (0 when none).
-- Listeners that exempt ragdoll motion from movement validation key off the
-- real magnitude, not the worst-case clamp.
local function applyForce(combatant: Combatant, force: RagdollDefs.RagdollForce?): number
	if not force then
		return 0
	end
	local v = force.vector
	v = Vector3.new(
		math.clamp(v.X, -RagdollDefs.MaxForceMagnitude, RagdollDefs.MaxForceMagnitude),
		math.clamp(v.Y, -RagdollDefs.MaxForceMagnitude, RagdollDefs.MaxForceMagnitude),
		math.clamp(v.Z, -RagdollDefs.MaxForceMagnitude, RagdollDefs.MaxForceMagnitude)
	)
	if v.Magnitude <= 1e-4 then
		return 0
	end
	if force.mode == "Velocity" then
		MovementService:ApplyKnockback(combatant, v)
	else
		MovementService:ApplyPhysicalImpulse(combatant, v)
	end
	return v.Magnitude
end

local function pinNetworkOwner(combatant: Combatant)
	local root = combatant.root
	if not root then
		return
	end
	local canOwn, why = root:CanSetNetworkOwnership()
	if not canOwn then
		-- Anchored/welded-to-anchored roots (e.g. spec dummies) cannot be
		-- owned; skip quietly rather than warning on an expected failure.
		Log.Debug("RagdollService", "network owner pin skipped", { combatant = combatant.id, reason = why })
		return
	end
	local owner = combatant.player
	local ok, err = pcall(function()
		root:SetNetworkOwner(owner)
	end)
	if not ok then
		Log.Warn("RagdollService", "network owner pin failed", { combatant = combatant.id, err = err })
	end
end

local function setHumanoidPhysics(humanoid: Humanoid, enabled: boolean)
	if enabled then
		humanoid.PlatformStand = true
		humanoid.AutoRotate = false
		local ok = pcall(function()
			humanoid:SetStateEnabled(Enum.HumanoidStateType.GettingUp, false)
			humanoid:ChangeState(Enum.HumanoidStateType.Physics)
		end)
		if not ok then
			Log.Warn("RagdollService", "ChangeState(Physics) failed", {})
		end
	else
		humanoid.PlatformStand = false
		humanoid.AutoRotate = true
		local ok = pcall(function()
			humanoid:SetStateEnabled(Enum.HumanoidStateType.GettingUp, true)
			humanoid:ChangeState(Enum.HumanoidStateType.GettingUp)
		end)
		if not ok then
			Log.Warn("RagdollService", "ChangeState(GettingUp) failed", {})
		end
	end
end

local function applyStatus(combatant: Combatant, source: string): number?
	local ok, handle = pcall(function()
		return StateService:ApplyStatusTo(combatant, "Ragdolled", { source = source })
	end)
	if not ok then
		Log.Warn("RagdollService", "ApplyStatus failed", { combatant = combatant.id, err = handle })
		return nil
	end
	return handle :: number
end

local function removeStatus(handle: number?)
	if handle then
		local ok, err = pcall(function()
			StateService:RemoveStatus(handle)
		end)
		if not ok then
			Log.Warn("RagdollService", "RemoveStatus failed", { err = err })
		end
	end
end

local function tryRecoverUpright(session: RagdollSession)
	local torso = getTorso(session.model)
	if not torso then
		return
	end

	local current = session.model:GetPivot()
	local _, yaw = current:ToOrientation()
	local floor = torso.Position.Y

	if RagdollDefs.RecoveryRequiresGround then
		local params = RaycastParams.new()
		params.FilterDescendantsInstances = { session.model }
		params.FilterType = Enum.RaycastFilterType.Exclude
		local result = game.Workspace:Raycast(torso.Position, Vector3.new(0, -10, 0), params)
		if result then
			floor = math.max(floor, result.Position.Y + 2.5)
		end
	end

	local restored = CFrame.new(Vector3.new(torso.Position.X, floor, torso.Position.Z)) * CFrame.Angles(0, yaw, 0)
	local ok, err = pcall(function()
		session.model:PivotTo(restored)
	end)
	if not ok then
		Log.Warn("RagdollService", "PivotTo failed", { combatant = session.combatant.id, err = err })
	end
end

-- Removes a session entry and its trove (releasing the collision override and
-- the scheduled task's owner cleanup). No physics/state restoration — callers
-- have already restored the live model or deliberately kept the presentation.
-- Fires RagdollEnded at most once per session.
local function releaseSession(id: string, session: RagdollSession)
	_sessions[id] = nil
	session.trove:Clean()
	if not session.ended then
		session.ended = true
		RagdollService.RagdollEnded:Fire(session.combatant, "removed")
	end
end

local function endSessionNow(id: string, reason: string)
	local session = _sessions[id]
	if not session or session.ended then
		return
	end
	session.ended = true

	removeStatus(session.statusHandle)
	session.statusHandle = nil

	if reason == "death" then
		-- Corpse stays ragdolled: keep the RagdollType attribute (client-side
		-- articulation persists) and the trove-owned collision override so the
		-- corpse neither blocks characters nor is resurrected by cleanup. The
		-- ended entry lingers as bookkeeping until CombatantRemoved.
		Scheduler:Cancel(session.task)
		RagdollService.RagdollEnded:Fire(session.combatant, reason)
		return
	end

	local ok = pcall(function()
		local alive = session.model.Parent ~= nil and session.humanoid.Parent ~= nil
		-- Partial sessions never touched physics/collision/ownership, so
		-- there is nothing to restore — skip the upright recovery too (the
		-- character never fell; PivotTo would teleport a walking character).
		if session.tier ~= "Partial" and alive then
			setHumanoidPhysics(session.humanoid, false)
			restoreLimbCollisions(session.model, session.originalCanCollide)

			local hrp = session.root
			if hrp and hrp:IsA("BasePart") then
				hrp.Massless = session.originalMassless
			end

			-- A removed model is being torn down; upright recovery would
			-- teleport wreckage. Restore property state only.
			if reason ~= "removed" then
				tryRecoverUpright(session)
			end
		end
		if alive then
			session.model:SetAttribute("RagdollType", nil)
			session.model:SetAttribute("RagdollJointMask", nil)
		end
	end)

	if not ok then
		Log.Warn("RagdollService", "physical restore failed", { combatant = id, reason = reason })
	end

	local immunity = session.recoveryImmunity or RagdollDefs.RecoveryImmunitySeconds
	if reason ~= "removed" and session.tier ~= "Partial" and immunity and immunity > 0 then
		local ok2, err2 = pcall(function()
			StateService:ApplyStatusTo(
				session.combatant,
				"Invulnerable",
				{ duration = immunity, source = "ragdoll:recovery" }
			)
		end)
		if not ok2 then
			Log.Warn("RagdollService", "recovery immunity failed", { combatant = id, err = err2 })
		end
	end

	session.trove:Clean()
	_sessions[id] = nil
	RagdollService.RagdollEnded:Fire(session.combatant, reason)
end

local function startSession(combatant: Combatant, config: RagdollRequest, tier: RagdollType, now: number)
	local model = combatant.model
	local humanoid = combatant.humanoid
	local root = combatant.root
	if not model or not humanoid or not root then
		return false
	end

	if not RagdollRig.CanPrebuild(model) then
		return false
	end

	if not RagdollRig.IsPrebuilt(model) and not RagdollRig.Prebuild(model) then
		Log.Warn("RagdollService", "prebuild failed", { combatant = combatant.id })
		return false
	end

	local trove = Trove.new()
	local scheduledId = "Ragdoll:" .. combatant.id
	Scheduler:Unschedule(scheduledId)

	local jointMask = if tier == "Partial" then config.jointMask else nil

	-- Partial is articulation-only: it writes the ragdoll attributes (and
	-- optional knockback) but makes no humanoid-physics, massless,
	-- limb-collision, collision-group, status, or network-ownership changes —
	-- locomotion stays fully live (invariant 2).
	local physical = tier ~= "Partial"

	local originalCanCollide: { [string]: boolean } = {}
	local originalMassless = root.Massless
	if physical then
		setLimbCollisions(model, true, originalCanCollide)
		CollisionService:ApplyRagdoll(combatant, trove)
		root.Massless = true
	end

	local statusHandle = if physical then applyStatus(combatant, config.source) else nil
	if physical and not statusHandle then
		Log.Warn("RagdollService", "status application failed", { combatant = combatant.id, tier = tier })
		trove:Clean()
		restoreLimbCollisions(model, originalCanCollide)
		root.Massless = originalMassless
		return false
	end

	if physical then
		setHumanoidPhysics(humanoid, true)
		pinNetworkOwner(combatant)
	end

	local endTime = now + config.duration
	-- The trove is the task owner; cleaning it generation-cancels this exact
	-- scheduled instance (no separate manual Unschedule hook needed).
	local task = Scheduler:Schedule(scheduledId, config.duration, function()
		endSessionNow(combatant.id, "expired")
	end, trove)

	local session: RagdollSession = {
		combatant = combatant,
		model = model,
		humanoid = humanoid,
		root = root,
		statusHandle = statusHandle,
		trove = trove,
		tier = tier,
		endTime = endTime,
		scheduledId = scheduledId,
		task = task,
		ended = false,
		originalCanCollide = originalCanCollide,
		originalMassless = originalMassless,
		recoveryImmunity = config.recoveryImmunity,
	}
	_sessions[combatant.id] = session

	model:SetAttribute("RagdollType", tier)
	model:SetAttribute("RagdollJointMask", RagdollRig.EncodeMask(jointMask))
	local launchSpeed = applyForce(combatant, config.force)
	RagdollService.RagdollStarted:Fire(combatant, tier, config.duration, launchSpeed)
	return true
end

local function resolveRequest(config: RagdollRequest): (RagdollType, number, { [string]: boolean }?)
	local tier: RagdollType = "Regular"
	if config.ragdollType == "True" or config.ragdollType == "Partial" then
		tier = config.ragdollType
	end

	local duration = math.clamp(config.duration, RagdollDefs.MinDuration, RagdollDefs.MaxDuration)
	if duration ~= duration or math.abs(duration) == math.huge then
		duration = RagdollDefs.DefaultDuration
	end

	local mask = config.jointMask
	if tier == "Partial" and (not mask or not next(mask)) then
		tier = "Regular"
		mask = nil
	end

	return tier, duration, mask
end

function RagdollService:Request(combatant: Combatant, config: RagdollRequest): boolean
	if not combatant or type(combatant.id) ~= "string" then
		return false
	end
	-- Stale-generation guard: only the current life may start or mutate a
	-- session, so a stale combatant object can never end its replacement's
	-- ragdoll (invariant 19).
	if not CombatantService:IsCurrent(combatant) then
		return false
	end
	if
		not CombatantModule.isAlive(combatant)
		or not combatant.model
		or not combatant.humanoid
		or not combatant.root
	then
		return false
	end

	local source = Guard.String(config.source)
	local tier: RagdollType
	local duration: number
	local mask: { [string]: boolean }?
	tier, duration, mask = resolveRequest(config)
	local now = TimeService:GetMonotonic()

	-- Drop stale entries: an ended session is corpse bookkeeping from a prior
	-- death, and a model mismatch means the entry belongs to an earlier life.
	local existing: RagdollSession? = _sessions[combatant.id]
	if existing and (existing.ended or existing.model ~= combatant.model) then
		if existing.ended then
			releaseSession(combatant.id, existing)
		else
			endSessionNow(combatant.id, "removed")
		end
		existing = nil
	end

	if not existing then
		local newConfig: RagdollRequest = {
			ragdollType = tier,
			duration = duration,
			force = config.force,
			jointMask = mask,
			source = source,
			recoveryImmunity = config.recoveryImmunity,
		}
		return startSession(combatant, newConfig, tier, now)
	end

	-- existing session: resolve overrides / extensions
	local newForce = config.force

	-- A weaker request can never downgrade the active session; only its force
	-- is applied (True blocks everything below it, Regular blocks Partial).
	local rank = { Partial = 0, Regular = 1, True = 2 }
	if rank[tier] < rank[existing.tier] then
		applyForce(combatant, newForce)
		return true
	end

	-- max() end-time semantics: upgrades and extensions keep the later of the
	-- current end and now + requested duration.
	local newEnd = math.max(existing.endTime, now + duration)

	if existing.tier == "Partial" then
		if tier ~= "Partial" then
			-- In-place Partial → full upgrade onto the live session. The
			-- restoration snapshot is captured now — Partial never touched
			-- physics, so these are still the true pre-ragdoll values — and
			-- the session's trove/scheduled id stay authoritative (one session
			-- per generation).
			local statusHandle = applyStatus(combatant, source)
			if not statusHandle then
				Log.Warn("RagdollService", "status application failed", { combatant = combatant.id, tier = tier })
				return false
			end
			existing.statusHandle = statusHandle
			setLimbCollisions(existing.model, true, existing.originalCanCollide)
			CollisionService:ApplyRagdoll(combatant, existing.trove)
			existing.root.Massless = true
			setHumanoidPhysics(existing.humanoid, true)
			pinNetworkOwner(combatant)
			existing.tier = tier
			existing.model:SetAttribute("RagdollType", tier)
			existing.model:SetAttribute("RagdollJointMask", nil)
			existing.endTime = newEnd
			-- Scheduler delay is relative to now: schedule the full remaining
			-- duration, not merely the added interval. Rescheduling the same id
			-- replaces the previous generation.
			existing.task = Scheduler:Schedule(existing.scheduledId, newEnd - now, function()
				endSessionNow(combatant.id, "expired")
			end, existing.trove)
			local launchSpeed = applyForce(combatant, newForce)
			RagdollService.RagdollExtended:Fire(combatant, tier, math.max(0, newEnd - now), launchSpeed)
			return true
		end
		-- Partial→Partial: extension only, handled by the shared path below.
	end

	if newEnd > existing.endTime then
		existing.endTime = newEnd
		-- Same fix: delay is newEnd - now. Rescheduling the same id replaces
		-- the previous generation and detaches its owner cleanup.
		existing.task = Scheduler:Schedule(existing.scheduledId, newEnd - now, function()
			endSessionNow(combatant.id, "expired")
		end, existing.trove)
	end

	if existing.tier == "Regular" and tier == "True" then
		existing.tier = "True"
		existing.model:SetAttribute("RagdollType", "True")
		if not existing.statusHandle then
			existing.statusHandle = applyStatus(combatant, source)
		end
	end

	local launchSpeed = applyForce(combatant, newForce)
	RagdollService.RagdollExtended:Fire(combatant, existing.tier, math.max(0, newEnd - now), launchSpeed)
	return true
end

function RagdollService:ForceEnd(combatant: Combatant, reason: string, privileged: boolean?): boolean
	local session = _sessions[combatant.id]
	if not session or session.ended then
		return false
	end
	if session.tier == "True" and not privileged then
		return false
	end
	endSessionNow(combatant.id, reason or "forced")
	return true
end

function RagdollService:IsRagdolled(combatant: Combatant): boolean
	local session = _sessions[combatant.id]
	if not session then
		return false
	end
	return session.model == combatant.model and not session.ended
end

function RagdollService:GetActiveType(combatant: Combatant): RagdollType?
	local session = _sessions[combatant.id]
	if not session or session.model ~= combatant.model or session.ended then
		return nil
	end
	return session.tier
end

function RagdollService:GetRemaining(combatant: Combatant): number
	local session = _sessions[combatant.id]
	if not session or session.model ~= combatant.model or session.ended then
		return 0
	end
	return math.max(0, session.endTime - TimeService:GetMonotonic())
end

local function onCombatantRegistered(combatant: Combatant)
	if combatant.model and RagdollRig.CanPrebuild(combatant.model) then
		RagdollRig.Prebuild(combatant.model)
	end
end

local function onCombatantDied(combatant: Combatant, _source: string?)
	local session = _sessions[combatant.id]
	-- Identity check: only the session belonging to this combatant's model may
	-- die with it; a stale session from an earlier life is untouched.
	if session and session.model == combatant.model and not session.ended then
		endSessionNow(combatant.id, "death")
	end
end

local function onCombatantRemoved(combatant: Combatant)
	local session = _sessions[combatant.id]
	if session and (session.combatant == combatant or session.model == combatant.model) then
		-- Route through the shared teardown: an active session restores the
		-- live model's physics/collision (the old divergent path skipped that
		-- and never fired RagdollEnded); an ended corpse-bookkeeping entry
		-- just releases its trove.
		if session.ended then
			releaseSession(combatant.id, session)
		else
			endSessionNow(combatant.id, "removed")
		end
	end
	if combatant.model then
		pcall(function()
			combatant.model:SetAttribute("RagdollType", nil)
			combatant.model:SetAttribute("RagdollJointMask", nil)
		end)
	end
end

local function onPlayerLeaving(player: Player)
	local combatant = CombatantService:GetByPlayer(player)
	if combatant then
		onCombatantRemoved(combatant)
	end
end

-- Read-only session snapshot for tests/diagnostics; fresh table, no internal
-- references. `ended` counts corpse-bookkeeping entries awaiting removal.
function RagdollService:GetDiagnostics(): { [string]: number }
	local active = 0
	local ended = 0
	for _, session in pairs(_sessions) do
		if session.ended then
			ended += 1
		else
			active += 1
		end
	end
	return { sessions = active + ended, activeSessions = active, endedSessions = ended }
end

function RagdollService:OnInit()
	TimeService = Loader.GetService("TimeService") :: any
	Scheduler = Loader.GetService("Scheduler") :: any
	CombatantService = Loader.GetService("CombatantService") :: any
	StateService = Loader.GetService("StateService") :: any
	MovementService = Loader.GetService("MovementService") :: any
	CollisionService = Loader.GetService("CollisionService") :: any

	CombatantService.CombatantRegistered:Connect(onCombatantRegistered)
	CombatantService.CombatantDied:Connect(onCombatantDied)
	CombatantService.CombatantRemoved:Connect(onCombatantRemoved)
	Loader.ConnectLifecycle("PlayerLeaving", onPlayerLeaving)
end

function RagdollService:OnStart()
	for _, combatant in ipairs(CombatantService:GetAll()) do
		onCombatantRegistered(combatant)
	end
end

return RagdollService
