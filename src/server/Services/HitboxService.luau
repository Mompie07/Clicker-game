--!strict

local HitboxService = {}
HitboxService.Name = "HitboxService"
HitboxService.Dependencies = { "TimeService", "CombatantService", "SpatialQueryService" }

local Signal = require(game.ReplicatedStorage.Packages.Signal)
local Trove = require(game.ReplicatedStorage.Packages.Trove)
local Loader = require(game.ReplicatedStorage.Shared.Framework.Loader)
local Log = require(game.ReplicatedStorage.Shared.Framework.Log)
local Assert = require(game.ReplicatedStorage.Shared.Framework.Assert)
local CombatTypes = require(game.ReplicatedStorage.Shared.Combat.Types)

export type Combatant = CombatTypes.Combatant
export type HitboxProfile = CombatTypes.HitboxProfile

export type HitboxHandle = {
	Cancel: (self: HitboxHandle) -> (),
	IsActive: (self: HitboxHandle) -> boolean,
}

export type HitboxContext = {
	duration: number,
	onHit: (target: Combatant, hitPart: BasePart) -> (),
	canHitTarget: ((target: Combatant) -> boolean)?,
}

local CombatantService: any
local SpatialQueryService: any

local _activeHandles: { [string]: HitboxHandle } = {}
local TimeService: any

HitboxService.HitboxStarted = Signal.new()
HitboxService.TargetEntered = Signal.new()
HitboxService.HitboxEnded = Signal.new()

local function buildFilter(attacker: Combatant): any
	if attacker.model then
		return { exclude = { attacker.model } }
	end
	return {}
end

local function getWorldCFrame(attacker: Combatant, profile: HitboxProfile): CFrame
	local root: BasePart = Assert.IsNotNil(attacker.root, "HitboxService: attacker has no root part")
	return root.CFrame * profile.offset
end

local function queryParts(
	profile: HitboxProfile,
	worldCFrame: CFrame,
	previousCFrame: CFrame?,
	filter: any
): { BasePart }
	local shape = profile.shape
	if shape == "Box" then
		return SpatialQueryService:Box(worldCFrame, (profile :: any).size, filter)
	elseif shape == "Sphere" then
		return SpatialQueryService:Radius(worldCFrame.Position, (profile :: any).radius, filter)
	elseif shape == "Cylinder" then
		return SpatialQueryService:Cylinder(worldCFrame, (profile :: any).radius, (profile :: any).height, filter)
	elseif shape == "Sweep" then
		if previousCFrame then
			-- SweepBox's second return is the truncation flag; hitboxes only
			-- consume the part list.
			local parts = SpatialQueryService:SweepBox(previousCFrame, worldCFrame, (profile :: any).size, filter)
			return parts
		end
		return SpatialQueryService:Box(worldCFrame, (profile :: any).size, filter)
	end
	return {}
end

local function resolveCombatant(part: BasePart, attacker: Combatant): Combatant?
	local combatant = CombatantService:GetByPart(part)
	if not combatant then
		return nil
	end
	if combatant.id == attacker.id then
		return nil
	end
	if not CombatantService:IsAlive(combatant) then
		return nil
	end
	return combatant
end

function HitboxService:DetectTargets(attacker: Combatant, profile: HitboxProfile): { Combatant }
	if not attacker or not CombatantService:IsAlive(attacker) or not attacker.root then
		return {}
	end

	local worldCFrame = getWorldCFrame(attacker, profile)
	local filter = buildFilter(attacker)
	local parts = queryParts(profile, worldCFrame, nil, filter)

	local seen: { [string]: boolean } = {}
	local out: { Combatant } = {}

	for _, part in ipairs(parts) do
		local combatant = resolveCombatant(part, attacker)
		if combatant and not seen[combatant.id] then
			seen[combatant.id] = true
			table.insert(out, combatant)
		end
	end

	return out
end

function HitboxService:StartWindow(attacker: Combatant, profile: HitboxProfile, context: HitboxContext): HitboxHandle
	local root = attacker.root
	if not root or not CombatantService:IsAlive(attacker) then
		return {
			Cancel = function() end,
			IsActive = function()
				return false
			end,
		} :: any
	end

	local existing = _activeHandles[attacker.id]
	if existing then
		existing:Cancel()
		_activeHandles[attacker.id] = nil
	end

	local trove = Trove.new()
	local alreadyHit: { [string]: boolean } = {}
	local previousCFrame: CFrame? = nil
	local startTime = TimeService:GetMonotonic()
	local active = true

	local handle: HitboxHandle
	handle = {
		Cancel = function(_self: HitboxHandle)
			if not active then
				return
			end
			active = false
			if _activeHandles[attacker.id] == handle then
				_activeHandles[attacker.id] = nil
			end
			trove:Clean()
			HitboxService.HitboxEnded:Fire(attacker, profile)
		end,
		IsActive = function(_self: HitboxHandle)
			return active
		end,
	} :: any

	_activeHandles[attacker.id] = handle
	HitboxService.HitboxStarted:Fire(attacker, profile)
	Log.Debug(
		"HitboxService",
		"start window",
		{ attacker = attacker.id, shape = profile.shape, duration = context.duration }
	)

	if context.duration <= 0 then
		handle:Cancel()
		return handle
	end

	local function runQuery()
		if not active then
			return
		end
		local worldCFrame = getWorldCFrame(attacker, profile)
		local filter = buildFilter(attacker)
		local parts = queryParts(profile, worldCFrame, previousCFrame, filter)
		previousCFrame = worldCFrame

		local processedThisFrame: { [string]: boolean } = {}

		for _, part in ipairs(parts) do
			if not active then
				return
			end
			local combatant = resolveCombatant(part, attacker)
			if not combatant then
				continue
			end
			if processedThisFrame[combatant.id] then
				continue
			end
			processedThisFrame[combatant.id] = true

			if alreadyHit[combatant.id] then
				continue
			end

			if context.canHitTarget and not context.canHitTarget(combatant) then
				continue
			end

			alreadyHit[combatant.id] = true
			Log.Debug(
				"HitboxService",
				"target entered",
				{ attacker = attacker.id, target = combatant.id, part = part.Name }
			)
			HitboxService.TargetEntered:Fire(attacker, combatant, part)
			if not active then
				return
			end
			-- onHit may cancel this window (parry stun, death, Interrupt). A
			-- raising handler tears the window down instead of leaking a live
			-- heartbeat that keeps resolving hits for a dead move.
			-- table.pack: strict-typed pcall of a () -> () returns one value.
			local res = table.pack(pcall(function()
				context.onHit(combatant, part)
			end))
			if res[1] ~= true then
				handle:Cancel()
				error(tostring(res[2]), 0)
			end
			if not active then
				return
			end
		end
	end

	local function onHeartbeat()
		if not active then
			return
		end

		if TimeService:GetMonotonic() >= startTime + context.duration or not CombatantService:IsAlive(attacker) then
			handle:Cancel()
			return
		end

		runQuery()
	end

	runQuery()

	-- The handle is registered before the synchronous first query so a cancel
	-- during it (parry/stun/death) already stops the loop; only connect the
	-- heartbeat if the window survived it.
	if active then
		trove:Connect(TimeService.Heartbeat, onHeartbeat)
	end

	return handle
end

-- Owner-level cancel for the window active under `attacker.id`. CombatService
-- uses this when a move dies during the synchronous first query, before the
-- StartWindow handle has been handed back to the move's finish path.
function HitboxService:CancelActive(attacker: Combatant): boolean
	local handle = _activeHandles[attacker.id]
	if not handle then
		return false
	end
	handle:Cancel()
	return true
end

local function onCombatantDied(combatant: Combatant, _source: string?)
	local handle = _activeHandles[combatant.id]
	if handle then
		handle:Cancel()
		_activeHandles[combatant.id] = nil
	end
end

local function onCombatantRemoved(combatant: Combatant)
	local handle = _activeHandles[combatant.id]
	if handle then
		handle:Cancel()
		_activeHandles[combatant.id] = nil
	end
end

function HitboxService:OnInit()
	TimeService = Loader.GetService("TimeService") :: any
	CombatantService = Loader.GetService("CombatantService") :: any
	SpatialQueryService = Loader.GetService("SpatialQueryService") :: any

	CombatantService.CombatantDied:Connect(onCombatantDied)
	CombatantService.CombatantRemoved:Connect(onCombatantRemoved)
end

return HitboxService
