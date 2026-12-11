--!strict

local HealthService = {}
HealthService.Name = "HealthService"
HealthService.Dependencies = { "CombatantService", "TimeService" }

local Signal = require(game.ReplicatedStorage.Packages.Signal)
local Loader = require(game.ReplicatedStorage.Shared.Framework.Loader)
local Log = require(game.ReplicatedStorage.Shared.Framework.Log)
local Guard = require(game.ReplicatedStorage.Shared.Framework.Guard)
local CombatantModule = require(game.ReplicatedStorage.Shared.Combat.Combatant)

export type Combatant = CombatantModule.Combatant

local BASE_POSTURE = 100

type HealthRecord = {
	current: number,
	max: number,
	posture: number,
	maxPosture: number,
	lastAttacker: string?,
}

local _records: { [string]: HealthRecord } = {}
local _driftWarned: { [string]: boolean } = {}

HealthService.HealthChanged = Signal.new()
HealthService.PostureChanged = Signal.new()

local CombatantService: any
local TimeService: any

-- Records are keyed by combatant.id, which collides across generations by
-- design. A stale object (old generation sharing the id) must never mutate
-- the replacement's record — logged no-op, consistent with invariant 19.
-- Unregistered combatants (spec fixtures) are not stale: Get returns nil.
local function isStale(combatant: Combatant): boolean
	local current = CombatantService:Get(combatant.id)
	return current ~= nil and current ~= combatant
end

local function amountArg(amount: number, api: string): number
	local n = Guard.Number(amount)
	if n < 0 then
		error(`HealthService:{api}: negative amount`)
	end
	return n
end

local function isEngineDead(combatant: Combatant): boolean
	local humanoid = combatant.humanoid
	return humanoid ~= nil and humanoid.Health <= 0
end

function HealthService:Reset(combatant: Combatant)
	if isStale(combatant) then
		Log.Debug("HealthService", "stale Reset ignored", { combatant = combatant.id })
		return
	end
	if CombatantService:IsDead(combatant) then
		Log.Debug("HealthService", "Reset on dead combatant ignored", { combatant = combatant.id })
		return
	end
	if isEngineDead(combatant) then
		-- Engine death without a recorded death: funnel through MarkDied
		-- instead of resurrecting the humanoid mirror.
		CombatantService:MarkDied(combatant, nil)
		return
	end

	local record = _records[combatant.id]
	if not record then
		record = { current = 0, max = 0, posture = BASE_POSTURE, maxPosture = BASE_POSTURE, lastAttacker = nil }
		_records[combatant.id] = record
	end

	local humanoid = combatant.humanoid
	if humanoid then
		record.max = humanoid.MaxHealth
		record.current = record.max
		humanoid.Health = record.current
	else
		record.max = 100
		record.current = 100
	end
	record.posture = BASE_POSTURE
	record.maxPosture = BASE_POSTURE
	record.lastAttacker = nil

	HealthService.HealthChanged:Fire(combatant, record.current, record.max)
	HealthService.PostureChanged:Fire(combatant, record.posture, record.maxPosture)
	Log.Debug(
		"HealthService",
		"reset",
		{ combatant = combatant.id, health = record.current, maxHealth = record.max, posture = record.posture }
	)
end

function HealthService:TakeDamage(combatant: Combatant, amount: number, source: string): (number, boolean)
	local clamped = amountArg(amount, "TakeDamage")

	if isStale(combatant) then
		Log.Debug("HealthService", "stale TakeDamage ignored", { combatant = combatant.id })
		return 0, false
	end

	local record = _records[combatant.id]
	if not record then
		if isEngineDead(combatant) then
			-- A missing record must never resurrect a dead humanoid via Reset;
			-- the death funnels through MarkDied like any other.
			CombatantService:MarkDied(combatant, source)
			return 0, false
		end
		self:Reset(combatant)
		record = _records[combatant.id] :: HealthRecord
	end

	if record.current <= 0 then
		return record.current, false
	end

	record.current = math.max(0, record.current - clamped)
	record.lastAttacker = source

	-- Mirror before MarkDied so CombatantDied listeners already observe the
	-- combatant as dead (IsDead and humanoid.Health agree).
	local humanoid = combatant.humanoid
	if humanoid then
		humanoid.Health = record.current
	end

	if record.current <= 0 then
		CombatantService:MarkDied(combatant, source)
	end

	HealthService.HealthChanged:Fire(combatant, record.current, record.max)
	Log.Debug("HealthService", "damage", {
		combatant = combatant.id,
		amount = clamped,
		source = source,
		current = record.current,
		max = record.max,
		killed = record.current <= 0,
	})

	if record.current <= 0 then
		return 0, true
	end

	return record.current, false
end

function HealthService:Heal(combatant: Combatant, amount: number): number
	local n = amountArg(amount, "Heal")

	if isStale(combatant) then
		Log.Debug("HealthService", "stale Heal ignored", { combatant = combatant.id })
		return 0
	end

	local record = _records[combatant.id]
	if not record then
		return 0
	end
	if CombatantService:IsDead(combatant) then
		return 0
	end

	record.current = math.min(record.max, record.current + n)

	local humanoid = combatant.humanoid
	if humanoid then
		humanoid.Health = record.current
	end

	HealthService.HealthChanged:Fire(combatant, record.current, record.max)
	Log.Debug(
		"HealthService",
		"heal",
		{ combatant = combatant.id, amount = amount, current = record.current, max = record.max }
	)
	return record.current
end

function HealthService:SetMaxHealth(combatant: Combatant, newMax: number): number
	local n = Guard.Number(newMax)
	if n <= 0 then
		error("HealthService:SetMaxHealth: max health must be positive")
	end

	if isStale(combatant) then
		Log.Debug("HealthService", "stale SetMaxHealth ignored", { combatant = combatant.id })
		return 0
	end

	local record = _records[combatant.id]
	if not record then
		self:Reset(combatant)
		record = _records[combatant.id]
	end
	if not record then
		return 0
	end

	record.max = n
	record.current = math.min(record.current, n)

	local humanoid = combatant.humanoid
	if humanoid then
		humanoid.MaxHealth = n
		humanoid.Health = record.current
	end

	HealthService.HealthChanged:Fire(combatant, record.current, record.max)
	Log.Debug("HealthService", "setMaxHealth", { combatant = combatant.id, current = record.current, max = record.max })
	return record.max
end

function HealthService:DamagePosture(combatant: Combatant, amount: number): number
	local clamped = amountArg(amount, "DamagePosture")

	if isStale(combatant) then
		Log.Debug("HealthService", "stale DamagePosture ignored", { combatant = combatant.id })
		return 0
	end

	local record = _records[combatant.id]
	if not record then
		return 0
	end

	record.posture = math.max(0, record.posture - clamped)
	HealthService.PostureChanged:Fire(combatant, record.posture, record.maxPosture)
	Log.Debug(
		"HealthService",
		"posture",
		{ combatant = combatant.id, amount = clamped, current = record.posture, max = record.maxPosture }
	)
	return record.posture
end

function HealthService:ResetPosture(combatant: Combatant)
	if isStale(combatant) then
		Log.Debug("HealthService", "stale ResetPosture ignored", { combatant = combatant.id })
		return
	end

	local record = _records[combatant.id]
	if not record then
		return
	end

	record.posture = record.maxPosture
	HealthService.PostureChanged:Fire(combatant, record.posture, record.maxPosture)
end

function HealthService:GetHealth(combatant: Combatant): number
	local record = _records[combatant.id]
	return record and record.current or 0
end

function HealthService:GetMaxHealth(combatant: Combatant): number
	local record = _records[combatant.id]
	return record and record.max or 0
end

function HealthService:GetPosture(combatant: Combatant): number
	local record = _records[combatant.id]
	return record and record.posture or 0
end

function HealthService:GetMaxPosture(combatant: Combatant): number
	local record = _records[combatant.id]
	return record and record.maxPosture or BASE_POSTURE
end

function HealthService:IsAlive(combatant: Combatant): boolean
	return self:GetHealth(combatant) > 0
end

local function onCombatantRegistered(combatant: Combatant)
	HealthService:Reset(combatant)
end

local function onCombatantRemoved(combatant: Combatant)
	_records[combatant.id] = nil
	_driftWarned[combatant.id] = nil
end

-- The record is authoritative; humanoid.Health is a write-only mirror.
-- This sweep is the backstop for anything that bypasses TakeDamage:
-- environmental death (health <= 0 with no recorded death) funnels through
-- MarkDied, dead combatants can never be resurrected by an external write,
-- and any other divergence is corrected back to the record (and logged —
-- drift means an unauthorized writer).
local function reconcileMirrors()
	for id, record in pairs(_records) do
		local combatant = CombatantService:Get(id)
		local humanoid = combatant and combatant.humanoid or nil
		if not combatant or not humanoid then
			continue
		end

		if CombatantService:IsDead(combatant) then
			if humanoid.Health > 0 then
				humanoid.Health = 0
			end
		elseif humanoid.Health <= 0 then
			CombatantService:MarkDied(combatant, nil)
		elseif humanoid.Health ~= record.current then
			humanoid.Health = record.current
			if not _driftWarned[id] then
				_driftWarned[id] = true
				Log.Warn(
					"HealthService",
					"humanoid health drift corrected",
					{ combatant = id, record = record.current, humanoid = humanoid.Health }
				)
			end
		end
	end
end

local function onCombatantDied(combatant: Combatant, source: string?)
	local record = _records[combatant.id]
	if not record then
		return
	end
	record.current = 0
	if source then
		record.lastAttacker = source
	end
	-- Mirror immediately: a dead combatant must not keep a positive-health
	-- humanoid until the next reconcile sweep.
	local humanoid = combatant.humanoid
	if humanoid and humanoid.Health > 0 then
		humanoid.Health = 0
	end
end

function HealthService:OnInit()
	CombatantService = Loader.GetService("CombatantService") :: any
	TimeService = Loader.GetService("TimeService") :: any

	CombatantService.CombatantRegistered:Connect(onCombatantRegistered)
	CombatantService.CombatantDied:Connect(onCombatantDied)
	CombatantService.CombatantRemoved:Connect(onCombatantRemoved)
	TimeService.Heartbeat:Connect(function()
		reconcileMirrors()
	end)
end

return HealthService
