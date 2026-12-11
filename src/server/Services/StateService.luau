--!strict

local StateService = {}
StateService.Name = "StateService"
StateService.Dependencies = { "TimeService", "PlayerService", "CombatantService", "Scheduler" }

local Signal = require(game.ReplicatedStorage.Packages.Signal)
local Guard = require(game.ReplicatedStorage.Shared.Framework.Guard)
local Log = require(game.ReplicatedStorage.Shared.Framework.Log)

local ActionStates = require(game.ReplicatedStorage.Shared.State.ActionStates)
local StatusEffects = require(game.ReplicatedStorage.Shared.State.StatusEffects)
local Loader = require(game.ReplicatedStorage.Shared.Framework.Loader)
local CombatantModule = require(game.ReplicatedStorage.Shared.Combat.Combatant)

export type Combatant = CombatantModule.Combatant

type StatusInstance = {
	handle: number,
	statusType: string,
	source: string,
	duration: number?,
	startTime: number,
	magnitude: number?,
	task: any?,
}

type StateRecord = {
	combatant: Combatant,
	actionState: string,
	statuses: { [number]: StatusInstance },
	statusesByType: { [string]: number },
}

local _records: { [string]: StateRecord } = {}
local _nextHandle = 0
local _statusOwners: { [number]: Combatant } = {}

StateService.ActionStateChanged = Signal.new()
StateService.StatusApplied = Signal.new()
StateService.StatusRemoved = Signal.new()
StateService.MovementModifiersChanged = Signal.new()

local TimeService: any
local PlayerService: any
local CombatantService: any
local Scheduler: any

local function toCombatant(subject: Player | Combatant): Combatant?
	if typeof(subject) == "Instance" and subject:IsA("Player") then
		return CombatantService:GetByPlayer(subject)
	end
	return subject :: Combatant
end

local function recomputeMovement(combatant: Combatant, record: StateRecord)
	local blocks = false
	local blocksJump = false
	local speedMultiplier = 1
	local jumpMultiplier = 1
	for _, instance in pairs(record.statuses) do
		local def = StatusEffects[instance.statusType]
		if def then
			if def.blocksMovement then
				blocks = true
			end
			if def.blocksJump then
				blocksJump = true
			end
			if def.hasMagnitude and instance.magnitude then
				if def.affectsSpeed ~= false then
					speedMultiplier *= instance.magnitude
				end
				if def.affectsJump ~= false then
					jumpMultiplier *= instance.magnitude
				end
			end
		end
	end

	StateService.MovementModifiersChanged:Fire(combatant, {
		blocks = blocks,
		blocksJump = blocksJump,
		speedMultiplier = speedMultiplier,
		jumpMultiplier = jumpMultiplier,
	})
end

local function mirrorAttributes(combatant: Combatant, record: StateRecord)
	local character = combatant.model
	if not character then
		return
	end
	character:SetAttribute("ActionState", record.actionState)
	character:SetAttribute("Stunned", record.statusesByType.Stunned ~= nil)
	character:SetAttribute("Ragdolled", record.statusesByType.Ragdolled ~= nil)
	character:SetAttribute("Rooted", record.statusesByType.Rooted ~= nil)
	character:SetAttribute("Parrying", record.statusesByType.Parrying ~= nil)
	character:SetAttribute("Invulnerable", record.statusesByType.Invulnerable ~= nil)
	character:SetAttribute("Silenced", record.statusesByType.Silenced ~= nil)
	character:SetAttribute("Blockstun", record.statusesByType.Blockstun ~= nil)
	character:SetAttribute("Guarding", record.statusesByType.Guarding ~= nil)
end

function StateService:CreateRecord(combatant: Combatant)
	local record = _records[combatant.id]
	if record then
		for handle in pairs(record.statuses) do
			StateService:RemoveStatus(handle)
		end
		record.combatant = combatant
		record.actionState = ActionStates.Idle
		record.statusesByType = {}
		mirrorAttributes(combatant, record)
		recomputeMovement(combatant, record)
		return
	end

	_records[combatant.id] = {
		combatant = combatant,
		actionState = ActionStates.Idle,
		statuses = {},
		statusesByType = {},
	}
	mirrorAttributes(combatant, _records[combatant.id])
	recomputeMovement(combatant, _records[combatant.id])
end

function StateService:DestroyRecord(combatant: Combatant)
	local record = _records[combatant.id]
	if record then
		for handle in pairs(record.statuses) do
			StateService:RemoveStatus(handle)
		end
	end
	_records[combatant.id] = nil
end

function StateService:GetActionStateOf(subject: Player | Combatant): string
	local combatant = toCombatant(subject)
	if not combatant then
		return ActionStates.Idle
	end
	local record = _records[combatant.id]
	return record and record.actionState or ActionStates.Idle
end

function StateService:HasStatusOf(subject: Player | Combatant, statusType: string): boolean
	local combatant = toCombatant(subject)
	if not combatant then
		return false
	end
	local record = _records[combatant.id]
	if not record then
		return false
	end
	return record.statusesByType[statusType] ~= nil
end

function StateService:CanAct(combatantOrPlayer: Player | Combatant): boolean
	local combatant = toCombatant(combatantOrPlayer)
	if not combatant then
		return false
	end
	if combatant.player then
		if not PlayerService:IsReady(combatant.player) then
			return false
		end
	end
	if not combatant.humanoid or combatant.humanoid.Health <= 0 then
		return false
	end
	local record = _records[combatant.id]
	if not record then
		return false
	end
	for _, instance in pairs(record.statuses) do
		local def = StatusEffects[instance.statusType]
		if def and def.blocksActions then
			return false
		end
	end
	return true
end

function StateService:CanUseAbility(combatantOrPlayer: Player | Combatant): boolean
	if not StateService:CanAct(combatantOrPlayer) then
		return false
	end
	return not StateService:HasStatusOf(combatantOrPlayer, "Silenced")
end

function StateService:TryTransition(combatantOrPlayer: Player | Combatant, toState: string): boolean
	local combatant = toCombatant(combatantOrPlayer)
	if not combatant then
		Log.Debug("StateService", "TryTransition denied", { reason = "noCombatant", to = toState })
		return false
	end
	local record = _records[combatant.id]
	if not record then
		Log.Debug(
			"StateService",
			"TryTransition denied",
			{ combatant = combatant.id, reason = "noRecord", to = toState }
		)
		return false
	end

	if toState ~= ActionStates.Idle then
		if combatant.player then
			if not PlayerService:IsReady(combatant.player) then
				Log.Debug(
					"StateService",
					"TryTransition denied",
					{ combatant = combatant.id, reason = "notReady", from = record.actionState, to = toState }
				)
				return false
			end
		end
		if not combatant.humanoid or combatant.humanoid.Health <= 0 then
			Log.Debug(
				"StateService",
				"TryTransition denied",
				{ combatant = combatant.id, reason = "dead", from = record.actionState, to = toState }
			)
			return false
		end
		if not ActionStates.CanTransition(record.actionState, toState) then
			Log.Debug(
				"StateService",
				"TryTransition denied",
				{ combatant = combatant.id, reason = "transition", from = record.actionState, to = toState }
			)
			return false
		end
		for _, instance in pairs(record.statuses) do
			local def = StatusEffects[instance.statusType]
			if def and def.blocksActions then
				Log.Debug("StateService", "TryTransition denied", {
					combatant = combatant.id,
					reason = "blocked",
					from = record.actionState,
					to = toState,
					status = instance.statusType,
				})
				return false
			end
		end
	end

	local from = record.actionState
	record.actionState = toState
	StateService.ActionStateChanged:Fire(combatant, from, toState)
	mirrorAttributes(combatant, record)
	Log.Debug("StateService", "TryTransition", { combatant = combatant.id, from = from, to = toState })
	return true
end

function StateService:ForceIdle(combatantOrPlayer: Player | Combatant, _reason: string)
	local combatant = toCombatant(combatantOrPlayer)
	if not combatant then
		return
	end
	local record = _records[combatant.id]
	if not record then
		return
	end
	local from = record.actionState
	if from == ActionStates.Idle then
		return
	end
	record.actionState = ActionStates.Idle
	StateService.ActionStateChanged:Fire(combatant, from, ActionStates.Idle)
	mirrorAttributes(combatant, record)
	Log.Debug("StateService", "ForceIdle", { combatant = combatant.id, from = from, reason = _reason })
end

function StateService:ApplyStatusTo(
	combatantOrPlayer: Player | Combatant,
	statusType: string,
	config: { duration: number?, source: string, magnitude: number? }
): number
	local combatant = toCombatant(combatantOrPlayer)
	if not combatant then
		error("StateService:ApplyStatus no combatant")
	end
	local record = _records[combatant.id]
	if not record then
		error(`StateService:ApplyStatus no record for {combatant.id}`)
	end
	local def = StatusEffects[statusType]
	if not def then
		error(`StateService:ApplyStatus unknown status {statusType}`)
	end

	local source = Guard.String(config.source)

	if config.duration ~= nil then
		local d = Guard.Number(config.duration)
		if d < 0 then
			error(`StateService:ApplyStatus duration cannot be negative for {statusType}`)
		end
		if d == 0 then
			-- Zero must not silently become permanent: nil is the explicit
			-- indefinite form, positive values are timed (docs/TIME_POLICY.md).
			error(
				`StateService:ApplyStatus duration must be positive; omit duration for an indefinite status ({statusType})`
			)
		end
		config.duration = d
	end

	local magnitude: number? = nil
	if config.magnitude ~= nil then
		local m = Guard.Number(config.magnitude)
		if m < 0 then
			error(`StateService:ApplyStatus magnitude cannot be negative for {statusType}`)
		end
		magnitude = m
	end

	_nextHandle += 1
	local handle = _nextHandle
	local instance: StatusInstance = {
		handle = handle,
		statusType = statusType,
		source = source,
		duration = config.duration,
		startTime = TimeService:GetMonotonic(),
		magnitude = if def.hasMagnitude then magnitude else nil,
		task = nil,
	}

	record.statuses[handle] = instance
	record.statusesByType[statusType] = (record.statusesByType[statusType] or 0) + 1
	_statusOwners[handle] = combatant

	if def.forcesIdle then
		StateService:ForceIdle(combatant, "status:" .. statusType)
	end

	if instance.duration ~= nil then
		instance.task = Scheduler:Schedule(`Status:{handle}`, instance.duration, function()
			StateService:RemoveStatus(handle)
		end)
	end

	StateService.StatusApplied:Fire(combatant, statusType, handle)
	mirrorAttributes(combatant, record)
	recomputeMovement(combatant, record)
	Log.Debug("StateService", "ApplyStatus", {
		combatant = combatant.id,
		statusType = statusType,
		source = source,
		handle = handle,
		duration = config.duration,
		magnitude = magnitude,
	})
	return handle
end

function StateService:RemoveStatus(handle: number)
	local combatant = _statusOwners[handle]
	if not combatant then
		return
	end
	local record = _records[combatant.id]
	if not record then
		_statusOwners[handle] = nil
		return
	end
	local instance = record.statuses[handle]
	if not instance then
		_statusOwners[handle] = nil
		return
	end

	if instance.task then
		Scheduler:Cancel(instance.task)
	end

	record.statuses[handle] = nil
	record.statusesByType[instance.statusType] -= 1
	if record.statusesByType[instance.statusType] <= 0 then
		record.statusesByType[instance.statusType] = nil
	end
	_statusOwners[handle] = nil

	StateService.StatusRemoved:Fire(combatant, instance.statusType, handle)
	mirrorAttributes(combatant, record)
	recomputeMovement(combatant, record)
end

function StateService:OnInit()
	TimeService = Loader.GetService("TimeService") :: any
	PlayerService = Loader.GetService("PlayerService") :: any
	CombatantService = Loader.GetService("CombatantService") :: any
	Scheduler = Loader.GetService("Scheduler") :: any

	CombatantService.CombatantRegistered:Connect(function(combatant: Combatant)
		StateService:CreateRecord(combatant)
	end)

	CombatantService.CombatantDied:Connect(function(combatant: Combatant, _source: string?)
		local record = _records[combatant.id]
		if not record then
			return
		end
		for handle in pairs(record.statuses) do
			StateService:RemoveStatus(handle)
		end
		StateService:ForceIdle(combatant, "death")
	end)

	CombatantService.CombatantRemoved:Connect(function(combatant: Combatant)
		StateService:DestroyRecord(combatant)
	end)
end

function StateService:OnStart()
	for _, player in ipairs(game:GetService("Players"):GetPlayers()) do
		if PlayerService:IsReady(player) then
			local combatant = CombatantService:GetByPlayer(player)
			if combatant then
				StateService:CreateRecord(combatant)
			end
		end
	end
end

-- Player-keyed aliases and requested *Of / *To names.
StateService.GetActionState = StateService.GetActionStateOf
StateService.HasStatus = StateService.HasStatusOf
StateService.ApplyStatus = StateService.ApplyStatusTo

return StateService
