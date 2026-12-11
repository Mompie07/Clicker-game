--!strict

local ResourceService = {}
ResourceService.Name = "ResourceService"
ResourceService.Dependencies = { "TimeService", "CombatantService", "StatService" }

local Signal = require(game.ReplicatedStorage.Packages.Signal)
local Loader = require(game.ReplicatedStorage.Shared.Framework.Loader)
local Log = require(game.ReplicatedStorage.Shared.Framework.Log)
local Net = require(game.ReplicatedStorage.Shared.Framework.Net)
local Guard = require(game.ReplicatedStorage.Shared.Framework.Guard)
local ResourceDefs = require(game.ReplicatedStorage.Shared.Resources.ResourceDefs)
local ResourceSyncProtocol = require(game.ReplicatedStorage.Shared.Resources.ResourceSyncProtocol)
local CombatTypes = require(game.ReplicatedStorage.Shared.Combat.Types)
local CombatantModule = require(game.ReplicatedStorage.Shared.Combat.Combatant)

export type Combatant = CombatantModule.Combatant
export type ResourceCost = CombatTypes.ResourceCost
export type ResourceSnapshot = ResourceDefs.ResourceSnapshot

export type ResourceEntry = {
	current: number,
	max: number,
	regenPerSecond: number,
	regenBlockedUntil: number,
	reserved: number,
	token: number,
}

export type ResourceRecord = {
	combatant: Combatant,
	resources: { [string]: ResourceEntry },
	token: number,
}

export type Reservation = {
	Commit: (Reservation) -> (boolean, string?),
	Rollback: (Reservation) -> (boolean, string?),
	IsFor: (Reservation, Combatant) -> boolean,
}

local TimeService: any
local CombatantService: any
local StatService: any

type RegenToken = { record: ResourceRecord, combatantId: string, resourceType: string }

local _records: { [string]: ResourceRecord } = {}
local _dirty: { [string]: boolean } = {}
local _regenList: { RegenToken } = {}
-- Membership is token-identity, not a boolean flag: the set entry names the
-- *live* queue token for that combatant+resource. This is what guarantees
-- exactly one active regen entry — a dequeue leaves the old token in the
-- list where it fails the identity check next heartbeat, and an obsolete
-- entry can never clear a newer token's membership.
local _regenSet: { [string]: { [string]: RegenToken } } = {}
local _nextFlush: number = 0
local _REPLICATION_INTERVAL: number = 0.1
local _recordTokenCounter: number = 0
local _lastFlush = { sent = 0, skipped = 0, errors = 0 }

ResourceService.ResourceChanged = Signal.new()
ResourceService.ResourceDepleted = Signal.new()
ResourceService.ResourceCapsChanged = Signal.new()

local function getRecord(combatant: Combatant): ResourceRecord?
	return _records[combatant.id]
end

-- Records are keyed by combatant.id, which collides across generations by
-- design. A stale object (old generation sharing the id) must never mutate
-- or replace the replacement's record — logged no-op at every mutation
-- boundary (invariant 19). Unregistered combatants (spec fixtures) are not
-- stale: Get returns nil.
local function isStale(combatant: Combatant): boolean
	local current = CombatantService:Get(combatant.id)
	return current ~= nil and current ~= combatant
end

local considerRegen: (record: ResourceRecord, resourceType: string) -> ()

local Reservation = {}
Reservation.__index = Reservation

function Reservation:Commit(): (boolean, string?)
	local selfAny = self :: any
	if selfAny.consumed then
		Log.Debug("ResourceService", "Commit failed", { combatant = selfAny.combatantId, reason = "consumed" })
		return false, "consumed"
	end
	selfAny.consumed = true

	local record = _records[selfAny.combatantId]
	if not record then
		Log.Debug("ResourceService", "Commit failed", { combatant = selfAny.combatantId, reason = "combatantRemoved" })
		return false, "combatantRemoved"
	end
	if record.combatant ~= selfAny.combatant or record.token ~= selfAny.recordToken then
		Log.Debug("ResourceService", "Commit failed", { combatant = selfAny.combatantId, reason = "stale" })
		return false, "stale"
	end

	for resourceType, _ in pairs(selfAny.deltas) do
		local entry = record.resources[resourceType]
		if not entry then
			continue
		end
		if entry.token ~= selfAny.resourceTokens[resourceType] then
			Log.Debug(
				"ResourceService",
				"Commit failed",
				{ combatant = selfAny.combatantId, resourceType = resourceType, reason = "stale" }
			)
			for rt, am in pairs(selfAny.deltas) do
				local release = record.resources[rt]
				if release and release.token == selfAny.resourceTokens[rt] then
					release.reserved = math.max(0, release.reserved - am)
				end
			end
			return false, "stale"
		end
	end

	local now = TimeService:GetMonotonic()
	local changes = {}

	for resourceType, amount in pairs(selfAny.deltas) do
		local entry = record.resources[resourceType]
		local def = ResourceDefs.Get(resourceType)
		if not entry or not def then
			continue
		end

		local old = entry.current
		entry.reserved = math.max(0, entry.reserved - amount)
		entry.current = math.max(0, entry.current - amount)
		entry.regenBlockedUntil = now + def.RegenDelayAfterSpend
		considerRegen(record, resourceType)
		_dirty[selfAny.combatantId] = true
		table.insert(changes, {
			resourceType = resourceType,
			old = old,
			new = entry.current,
			max = entry.max,
		})
	end

	for _, change in ipairs(changes) do
		ResourceService.ResourceChanged:Fire(
			record.combatant,
			change.resourceType,
			change.old,
			change.new,
			change.max,
			selfAny.reason or "spend"
		)

		if change.new == 0 and change.old > 0 then
			ResourceService.ResourceDepleted:Fire(record.combatant, change.resourceType)
		end
	end

	return true, nil
end

function Reservation:Rollback(): (boolean, string?)
	local selfAny = self :: any
	if selfAny.consumed then
		Log.Debug("ResourceService", "Commit failed", { combatant = selfAny.combatantId, reason = "consumed" })
		return false, "consumed"
	end
	selfAny.consumed = true

	local record = _records[selfAny.combatantId]
	if not record or record.combatant ~= selfAny.combatant or record.token ~= selfAny.recordToken then
		return false, "stale"
	end

	for resourceType, amount in pairs(selfAny.deltas) do
		local entry = record.resources[resourceType]
		if not entry then
			continue
		end
		if entry.token ~= selfAny.resourceTokens[resourceType] then
			continue
		end
		entry.reserved = math.max(0, entry.reserved - amount)
	end

	return true, nil
end

-- Read-only identity check so a commit-boundary caller (CombatService:Execute)
-- can verify the reservation was issued for the combatant it is about to
-- execute for — without touching the reservation's internals.
function Reservation:IsFor(combatant: Combatant): boolean
	return (self :: any).combatant == combatant
end

local function createReservation(
	combatantId: string,
	deltas: { [string]: number },
	reason: string?,
	combatant: Combatant?,
	recordToken: number,
	resourceTokens: { [string]: number }
): Reservation
	return setmetatable({
		combatantId = combatantId,
		deltas = deltas,
		reason = reason,
		consumed = false,
		combatant = combatant,
		recordToken = recordToken,
		resourceTokens = resourceTokens,
	}, Reservation) :: any
end

local function ensureRecord(combatant: Combatant): ResourceRecord
	local record = _records[combatant.id]
	if record and record.combatant == combatant then
		return record
	end

	_recordTokenCounter += 1
	local newToken = _recordTokenCounter

	local resources: { [string]: ResourceEntry } = {}
	for resourceType in pairs(ResourceDefs.Resources) do
		resources[resourceType] = {
			current = 0,
			max = 0,
			regenPerSecond = 0,
			regenBlockedUntil = 0,
			reserved = 0,
			token = newToken,
		}
	end

	if record then
		for resourceType, oldEntry in pairs(record.resources) do
			local newEntry = resources[resourceType]
			if newEntry then
				-- Caps are id-scoped derived state: a same-id replacement
				-- keeps them so Set/regen work before the next RecalculateCaps.
				newEntry.current = oldEntry.current
				newEntry.max = oldEntry.max
				newEntry.regenPerSecond = oldEntry.regenPerSecond
				newEntry.regenBlockedUntil = oldEntry.regenBlockedUntil
			end
		end
	end

	local newRecord: ResourceRecord = {
		combatant = combatant,
		resources = resources,
		token = newToken,
	}
	_records[combatant.id] = newRecord
	_dirty[combatant.id] = true
	return newRecord
end

local function bumpResourceToken(record: ResourceRecord, resourceType: string)
	local entry = record.resources[resourceType]
	if not entry then
		return
	end
	_recordTokenCounter += 1
	entry.token = _recordTokenCounter
	entry.reserved = 0
	_dirty[record.combatant.id] = true
end

local function bumpRecordToken(record: ResourceRecord)
	_recordTokenCounter += 1
	record.token = _recordTokenCounter
	for _, entry in pairs(record.resources) do
		_recordTokenCounter += 1
		entry.token = _recordTokenCounter
		entry.reserved = 0
	end
	_dirty[record.combatant.id] = true
end

local function buildSnapshot(record: ResourceRecord, replicateOnly: boolean): ResourceSnapshot
	local snapshot: ResourceSnapshot = {}
	for resourceType, entry in pairs(record.resources) do
		if replicateOnly then
			local def = ResourceDefs.Get(resourceType)
			if not def or not def.ReplicateToOwner then
				continue
			end
		end
		snapshot[resourceType] = { current = entry.current, max = entry.max }
	end
	return snapshot
end

local function queueRegen(record: ResourceRecord, resourceType: string)
	local set = _regenSet[record.combatant.id]
	if not set then
		set = {}
		_regenSet[record.combatant.id] = set
	end
	-- Already queued for *this* record: skip. An entry held for a different
	-- record object (replaced generation) is obsolete — overwrite it so the
	-- new record's regeneration is never suppressed.
	local existing = set[resourceType]
	if existing and existing.record == record then
		return
	end
	local token: RegenToken = { record = record, combatantId = record.combatant.id, resourceType = resourceType }
	set[resourceType] = token
	table.insert(_regenList, token)
end

local function dequeueRegen(record: ResourceRecord, resourceType: string)
	local set = _regenSet[record.combatant.id]
	if not set then
		return
	end
	-- Only clear membership that still belongs to this record.
	local existing = set[resourceType]
	if existing and existing.record == record then
		set[resourceType] = nil
	end
end

considerRegen = function(record: ResourceRecord, resourceType: string)
	local entry = record.resources[resourceType]
	if not entry then
		return
	end
	if entry.current < entry.max then
		queueRegen(record, resourceType)
	else
		dequeueRegen(record, resourceType)
	end
end

local function setCurrent(record: ResourceRecord, resourceType: string, newValue: number, reason: string?)
	local entry = record.resources[resourceType]
	if not entry then
		return
	end

	local old = entry.current
	local clamped = math.clamp(newValue, 0, entry.max)
	if clamped == old then
		return
	end

	entry.current = clamped
	considerRegen(record, resourceType)
	_dirty[record.combatant.id] = true
	ResourceService.ResourceChanged:Fire(record.combatant, resourceType, old, clamped, entry.max, reason or "set")

	if clamped == 0 and old > 0 then
		ResourceService.ResourceDepleted:Fire(record.combatant, resourceType)
	end
end

local function updateRegen(record: ResourceRecord, resourceType: string, dt: number, now: number): boolean
	local entry = record.resources[resourceType]
	if not entry then
		return false
	end
	if entry.current >= entry.max then
		return false
	end
	if now < entry.regenBlockedUntil then
		return true
	end
	if entry.regenPerSecond <= 0 then
		return false
	end

	local old = entry.current
	local new = math.min(entry.max, entry.current + entry.regenPerSecond * dt)
	if new == old then
		return true
	end

	entry.current = new
	_dirty[record.combatant.id] = true
	ResourceService.ResourceChanged:Fire(record.combatant, resourceType, old, new, entry.max, "regen")
	return new < entry.max
end

local function combineCosts(costs: { ResourceCost }): { [string]: number }
	local combined: { [string]: number } = {}
	for _, cost in ipairs(costs) do
		local resourceType = Guard.String(cost.type)
		local amount = Guard.Number(cost.amount)
		if amount < 0 then
			error("ResourceService: negative cost amount")
		end
		combined[resourceType] = (combined[resourceType] or 0) + amount
	end
	return combined
end

local function canAfford(record: ResourceRecord, combined: { [string]: number }): (boolean, string?)
	for resourceType, amount in pairs(combined) do
		local entry = record.resources[resourceType]
		if not entry then
			return false, "unknownResource:" .. resourceType
		end
		local available = entry.current - entry.reserved
		if available < amount then
			return false, "insufficient:" .. resourceType
		end
	end
	return true, nil
end

local function flushReplication()
	_lastFlush.sent = 0
	_lastFlush.skipped = 0
	_lastFlush.errors = 0
	for id, _ in pairs(_dirty) do
		local record = _records[id]
		local player = record and record.combatant.player
		-- FireClient targets must be live Player Instances: departed players
		-- and spec fake players (plain tables that spoof IsDescendantOf) are
		-- not valid targets.
		if player ~= nil and typeof(player) == "Instance" and player:IsA("Player") and player:IsDescendantOf(game) then
			-- Per-record isolation: one bad record must not abort the flush
			-- (starving the rest) or leave _dirty uncleared (retry storms).
			-- The generation stamp lets the client drop a snapshot that
			-- belongs to an older life than the one it is currently playing.
			local ok, err = pcall(function()
				Net.FireClient(
					"ResourceSync",
					player :: Player,
					ResourceSyncProtocol.MakePayload(record.combatant.generation, buildSnapshot(record, true))
				)
			end)
			if ok then
				_lastFlush.sent += 1
			else
				_lastFlush.errors += 1
				Log.Warn("ResourceService", "replication failed", { combatant = id, error = err })
			end
		else
			_lastFlush.skipped += 1
		end
	end
	_dirty = {}
end

local function onHeartbeat(scaledDt: number, _rawDt: number)
	local now = TimeService:GetMonotonic()
	local i = 1
	while i <= #_regenList do
		local token = _regenList[i]
		local record = _records[token.combatantId]
		local set = _regenSet[token.combatantId]
		if record ~= token.record or not set or set[token.resourceType] ~= token then
			-- Obsolete token: drop it WITHOUT clearing set[resourceType] —
			-- that slot may now name a newer token's membership.
			table.remove(_regenList, i)
			continue
		end

		local keep = updateRegen(record, token.resourceType, scaledDt, now)
		if keep then
			i += 1
		else
			table.remove(_regenList, i)
			if set[token.resourceType] == token then
				set[token.resourceType] = nil
			end
		end
	end

	if now >= _nextFlush and next(_dirty) ~= nil then
		flushReplication()
		_nextFlush = now + _REPLICATION_INTERVAL
	end
end

function ResourceService:Get(combatant: Combatant, resourceType: string): number
	local record = getRecord(combatant)
	if not record then
		return 0
	end
	local entry = record.resources[resourceType]
	return entry and entry.current or 0
end

function ResourceService:GetMax(combatant: Combatant, resourceType: string): number
	local record = getRecord(combatant)
	if not record then
		return 0
	end
	local entry = record.resources[resourceType]
	return entry and entry.max or 0
end

function ResourceService:GetSnapshot(combatant: Combatant): ResourceSnapshot
	local record = getRecord(combatant)
	if not record then
		return {}
	end
	return buildSnapshot(record, false)
end

function ResourceService:Has(combatant: Combatant, resourceType: string, amount: number): boolean
	local ok, n = pcall(Guard.Number, amount)
	if not ok or n < 0 then
		return false
	end

	local record = getRecord(combatant)
	if not record then
		return false
	end
	local entry = record.resources[resourceType]
	if not entry then
		return false
	end
	return (entry.current - entry.reserved) >= n
end

function ResourceService:CanAfford(combatant: Combatant, costs: { ResourceCost }?): boolean
	if not costs or #costs == 0 then
		return true
	end
	local record = getRecord(combatant)
	if not record then
		return false
	end

	local combined: { [string]: number }
	local ok, result = pcall(combineCosts, costs)
	if not ok then
		return false
	end
	combined = result :: { [string]: number }

	local affordable, _ = canAfford(record, combined)
	return affordable
end

function ResourceService:ReserveCosts(
	combatant: Combatant,
	costs: { ResourceCost }?,
	reason: string?
): (Reservation?, string?)
	if not costs or #costs == 0 then
		local record = getRecord(combatant)
		return createReservation(combatant.id, {}, reason, combatant, record and record.token or 0, {}), nil
	end

	if isStale(combatant) then
		Log.Debug("ResourceService", "stale ReserveCosts ignored", { combatant = combatant.id })
		return nil, "stale"
	end

	local record = getRecord(combatant)
	if not record then
		Log.Debug("ResourceService", "ReserveCosts failed", { combatant = combatant.id, reason = "unknownCombatant" })
		return nil, "unknownCombatant"
	end
	if not CombatantService:IsAlive(combatant) then
		Log.Debug("ResourceService", "ReserveCosts failed", { combatant = combatant.id, reason = "dead" })
		return nil, "dead"
	end

	local combined: { [string]: number }
	local ok, result = pcall(combineCosts, costs)
	if not ok then
		Log.Debug("ResourceService", "ReserveCosts failed", { combatant = combatant.id, reason = tostring(result) })
		return nil, tostring(result)
	end
	combined = result :: { [string]: number }

	local affordable, why = canAfford(record, combined)
	if not affordable then
		Log.Debug(
			"ResourceService",
			"ReserveCosts failed",
			{ combatant = combatant.id, reason = why, costs = combined }
		)
		return nil, why
	end

	local resourceTokens: { [string]: number } = {}
	for resourceType, amount in pairs(combined) do
		record.resources[resourceType].reserved += amount
		resourceTokens[resourceType] = record.resources[resourceType].token
	end

	return createReservation(combatant.id, combined, reason, combatant, record.token, resourceTokens), nil
end

function ResourceService:TrySpend(
	combatant: Combatant,
	resourceType: string,
	amount: number,
	reason: string?
): (boolean, string?)
	local reservation, why = self:ReserveCosts(combatant, { { type = resourceType, amount = amount } }, reason)
	if not reservation then
		return false, why
	end
	local committed, commitReason = reservation:Commit()
	if not committed then
		return false, commitReason or "stale"
	end
	return true, nil
end

function ResourceService:TrySpendCosts(
	combatant: Combatant,
	costs: { ResourceCost }?,
	reason: string?
): (boolean, string?)
	local reservation, why = self:ReserveCosts(combatant, costs, reason)
	if not reservation then
		return false, why
	end
	local committed, commitReason = reservation:Commit()
	if not committed then
		return false, commitReason or "stale"
	end
	return true, nil
end

function ResourceService:Restore(combatant: Combatant, resourceType: string, amount: number, reason: string?): number
	local n = Guard.Number(amount)
	if n < 0 then
		error("ResourceService:Restore: negative amount")
	end
	if not ResourceDefs.IsResource(resourceType) then
		error("ResourceService:Restore: unknown resource type " .. resourceType)
	end

	if isStale(combatant) then
		Log.Debug("ResourceService", "stale Restore ignored", { combatant = combatant.id })
		return ResourceService:Get(combatant, resourceType)
	end

	local record = getRecord(combatant)
	if not record then
		return 0
	end
	local entry = record.resources[resourceType]
	if not entry then
		return 0
	end

	local new = math.min(entry.max, entry.current + n)
	setCurrent(record, resourceType, new, reason or "restore")
	return new
end

function ResourceService:RestoreCosts(
	combatant: Combatant,
	costs: { ResourceCost }?,
	reason: string?
): { [string]: number }
	if not costs or #costs == 0 then
		return {}
	end

	if isStale(combatant) then
		Log.Debug("ResourceService", "stale RestoreCosts ignored", { combatant = combatant.id })
		return {}
	end

	local record = getRecord(combatant)
	if not record then
		return {}
	end

	local combined: { [string]: number }
	local ok, result = pcall(combineCosts, costs)
	if not ok then
		error(tostring(result))
	end
	combined = result :: { [string]: number }

	for resourceType in pairs(combined) do
		if not record.resources[resourceType] then
			error("ResourceService:RestoreCosts: unknown resource type " .. resourceType)
		end
	end

	local newValues: { [string]: number } = {}
	local changes = {}

	for resourceType, amount in pairs(combined) do
		local entry = record.resources[resourceType] :: ResourceEntry

		local old = entry.current
		local new = math.min(entry.max, entry.current + amount)
		entry.current = new
		newValues[resourceType] = new
		considerRegen(record, resourceType)
		_dirty[combatant.id] = true

		if new ~= old then
			table.insert(changes, {
				resourceType = resourceType,
				old = old,
				new = new,
				max = entry.max,
			})
		end
	end

	for _, change in ipairs(changes) do
		ResourceService.ResourceChanged:Fire(
			record.combatant,
			change.resourceType,
			change.old,
			change.new,
			change.max,
			reason or "restore"
		)
	end

	return newValues
end

function ResourceService:Set(combatant: Combatant, resourceType: string, amount: number, reason: string?): number
	local n = Guard.Number(amount)
	if n < 0 then
		error("ResourceService:Set: negative amount")
	end
	if not ResourceDefs.IsResource(resourceType) then
		error("ResourceService:Set: unknown resource type " .. resourceType)
	end

	if isStale(combatant) then
		Log.Debug("ResourceService", "stale Set ignored", { combatant = combatant.id })
		return ResourceService:Get(combatant, resourceType)
	end

	local record = ensureRecord(combatant)
	bumpResourceToken(record, resourceType)
	setCurrent(record, resourceType, n, reason or "set")
	return record.resources[resourceType].current
end

function ResourceService:Reset(combatant: Combatant)
	if isStale(combatant) then
		Log.Debug("ResourceService", "stale Reset ignored", { combatant = combatant.id })
		return
	end
	self:RecalculateCaps(combatant)
	local record = getRecord(combatant)
	if not record then
		return
	end

	local now = TimeService:GetMonotonic()
	for resourceType, entry in pairs(record.resources) do
		local def = ResourceDefs.Get(resourceType)
		if not def then
			continue
		end
		if not def.ResetOnSpawn then
			continue
		end
		local start = def.StartFull and entry.max or 0
		setCurrent(record, resourceType, start, "reset")
		entry.regenBlockedUntil = now
	end
	bumpRecordToken(record)
end

function ResourceService:RecalculateCaps(combatant: Combatant)
	if isStale(combatant) then
		Log.Debug("ResourceService", "stale RecalculateCaps ignored", { combatant = combatant.id })
		return
	end
	local record = ensureRecord(combatant)
	for resourceType, def in pairs(ResourceDefs.Resources) do
		local entry = record.resources[resourceType]
		if not entry then
			entry = {
				current = 0,
				max = 0,
				regenPerSecond = 0,
				regenBlockedUntil = 0,
				reserved = 0,
				token = record.token,
			}
			record.resources[resourceType] = entry
		end

		local oldMax = entry.max
		local newMax = if combatant.player
			then StatService:GetResourceMax(combatant.player, resourceType)
			else def.BaseMax
		local newRegen = if combatant.player
			then StatService:GetResourceRegen(combatant.player, resourceType)
			else def.BaseRegenPerSecond

		local shouldBump = newMax ~= oldMax or newRegen ~= entry.regenPerSecond or entry.current > newMax

		if shouldBump then
			bumpResourceToken(record, resourceType)
		end

		entry.max = newMax
		entry.regenPerSecond = newRegen

		if newMax ~= oldMax then
			_dirty[record.combatant.id] = true
			ResourceService.ResourceCapsChanged:Fire(combatant, resourceType, newMax)
		end
		if entry.current > newMax then
			setCurrent(record, resourceType, newMax, "cap")
		elseif entry.current < newMax then
			considerRegen(record, resourceType)
		end
	end
end

local function onCombatantRegistered(combatant: Combatant)
	ResourceService:Reset(combatant)
end

local function onCombatantDied(combatant: Combatant, _source: string?)
	local record = getRecord(combatant)
	if not record then
		return
	end

	bumpRecordToken(record)

	for resourceType, entry in pairs(record.resources) do
		local def = ResourceDefs.Get(resourceType)
		if def and def.ResetOnDeath then
			local start = def.StartFull and entry.max or 0
			setCurrent(record, resourceType, start, "death")
			entry.regenBlockedUntil = TimeService:GetMonotonic()
		end
	end
end

local function onCombatantRemoved(combatant: Combatant)
	local record = _records[combatant.id]
	if not record then
		return
	end

	local current = CombatantService:Get(combatant.id)
	if current and current ~= combatant then
		record.combatant = current
		bumpRecordToken(record)
		_dirty[combatant.id] = true
		return
	end

	_records[combatant.id] = nil
	_dirty[combatant.id] = nil
	_regenSet[combatant.id] = nil
end

local function onDerivedStatsChanged(player: Player)
	local combatant = CombatantService:GetByPlayer(player)
	if not combatant then
		return
	end
	ResourceService:RecalculateCaps(combatant)
end

-- Drops the resource record for this combatant id unconditionally.
-- Registered combatants are cleaned through CombatantRemoved; this exists for
-- combatants that never registered (e.g. spec fixtures), where that signal
-- never fires. Stale _regenList tokens drop lazily on the next heartbeat.
function ResourceService:Remove(combatant: Combatant)
	local id = combatant.id
	_records[id] = nil
	_dirty[id] = nil
	_regenSet[id] = nil
end

-- Read-only diagnostic: number of live resource records (leak check for tests).
function ResourceService:GetRecordCount(): number
	local n = 0
	for _ in pairs(_records) do
		n += 1
	end
	return n
end

-- Read-only diagnostic: fresh table, no internal references. lastFlush counts
-- the most recent replication pass — sent (FireClient issued), skipped (dirty
-- record without a valid Player target), errors (FireClient threw).
function ResourceService:GetDiagnostics(): { records: number, lastFlush: { sent: number, skipped: number, errors: number } }
	return {
		records = ResourceService:GetRecordCount(),
		lastFlush = {
			sent = _lastFlush.sent,
			skipped = _lastFlush.skipped,
			errors = _lastFlush.errors,
		},
	}
end

function ResourceService:OnInit()
	TimeService = Loader.GetService("TimeService") :: any
	CombatantService = Loader.GetService("CombatantService") :: any
	StatService = Loader.GetService("StatService") :: any

	CombatantService.CombatantRegistered:Connect(onCombatantRegistered)
	CombatantService.CombatantDied:Connect(onCombatantDied)
	CombatantService.CombatantRemoved:Connect(onCombatantRemoved)
	StatService.DerivedStatsChanged:Connect(onDerivedStatsChanged)
end

function ResourceService:OnStart()
	TimeService.Heartbeat:Connect(onHeartbeat)
end

return ResourceService
