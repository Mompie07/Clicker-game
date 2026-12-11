--!strict

local TagService = {}
TagService.Name = "TagService"
TagService.Dependencies = { "CombatantService", "Scheduler" }

local Signal = require(game.ReplicatedStorage.Packages.Signal)
local Trove = require(game.ReplicatedStorage.Packages.Trove)
local Guard = require(game.ReplicatedStorage.Shared.Framework.Guard)
local Loader = require(game.ReplicatedStorage.Shared.Framework.Loader)
local CombatantModule = require(game.ReplicatedStorage.Shared.Combat.Combatant)

export type Combatant = CombatantModule.Combatant

type TagInstance = {
	tag: string,
	source: string,
	task: any?,
}

type TagRecord = {
	combatantId: string,
	counts: { [string]: number },
	instances: { [number]: TagInstance },
	trove: any,
}

local _records: { [string]: TagRecord } = {}
local _handleToCombatant: { [number]: string } = {}
local _nextHandle = 0

TagService.TagChanged = Signal.new()

local CombatantService: any
local Scheduler: any

local function getRecord(combatant: Combatant): TagRecord?
	return _records[combatant.id]
end

local function ensureRecord(combatant: Combatant): TagRecord
	local record = _records[combatant.id]
	if record then
		return record
	end

	local newRecord: TagRecord = {
		combatantId = combatant.id,
		counts = {},
		instances = {},
		trove = Trove.new(),
	}
	_records[combatant.id] = newRecord
	return newRecord
end

local function fireChanged(combatant: Combatant, tag: string, count: number)
	TagService.TagChanged:Fire(combatant, tag, count)
end

function TagService:Apply(combatant: Combatant, tag: string, source: string, duration: number?): number
	local t = Guard.String(tag)
	local s = Guard.String(source)
	if duration ~= nil then
		local d = Guard.Number(duration)
		if d < 0 then
			error("TagService: duration cannot be negative")
		end
		if d == 0 then
			-- Zero must not silently become permanent: nil is the explicit
			-- indefinite form, positive values are timed (docs/TIME_POLICY.md).
			error("TagService: duration must be positive; omit duration for an indefinite tag")
		end
	end

	local record = ensureRecord(combatant)

	_nextHandle += 1
	local handle = _nextHandle

	local task: any = nil
	if duration ~= nil then
		task = Scheduler:Schedule(`Tag:{handle}`, duration, function()
			TagService:_removeByHandle(handle)
		end, record.trove)
	end

	record.instances[handle] = {
		tag = t,
		source = s,
		task = task,
	}
	record.counts[t] = (record.counts[t] or 0) + 1
	_handleToCombatant[handle] = combatant.id

	fireChanged(combatant, t, record.counts[t])
	return handle
end

function TagService:_removeByHandle(handle: number)
	local combatantId = _handleToCombatant[handle]
	if not combatantId then
		return
	end

	local record = _records[combatantId]
	local instance = record and record.instances[handle]
	if not instance then
		return
	end

	local combatant = CombatantService:Get(combatantId)
	self:_doRemove(record, combatant, handle, instance)
end

function TagService:_doRemove(record: TagRecord, combatant: Combatant?, handle: number, instance: TagInstance)
	if not record.instances[handle] then
		return
	end

	if instance.task then
		Scheduler:Cancel(instance.task)
	end

	record.instances[handle] = nil
	_handleToCombatant[handle] = nil
	record.counts[instance.tag] -= 1
	if record.counts[instance.tag] <= 0 then
		record.counts[instance.tag] = nil
	end

	if combatant then
		fireChanged(combatant, instance.tag, record.counts[instance.tag] or 0)
	end
end

function TagService:Remove(handle: number): boolean
	local combatantId = _handleToCombatant[handle]
	if not combatantId then
		return false
	end

	local record = _records[combatantId]
	local instance = record and record.instances[handle]
	if not instance then
		return false
	end

	local combatant = CombatantService:Get(combatantId)
	self:_doRemove(record, combatant, handle, instance)
	return true
end

function TagService:Has(combatant: Combatant, tag: string): boolean
	local record = getRecord(combatant)
	if not record then
		return false
	end
	return (record.counts[tag] or 0) > 0
end

function TagService:GetTagCount(combatant: Combatant, tag: string): number
	local record = getRecord(combatant)
	if not record then
		return 0
	end
	return record.counts[tag] or 0
end

-- Read-only snapshot: fresh table, no internal references.
function TagService:GetDiagnostics(): { records: number, instances: number }
	local records = 0
	local instances = 0
	for _, record in pairs(_records) do
		records += 1
		for _ in pairs(record.instances) do
			instances += 1
		end
	end
	return { records = records, instances = instances }
end

function TagService:Clear(combatant: Combatant)
	local record = _records[combatant.id]
	if not record then
		return
	end

	for tag, count in pairs(record.counts) do
		if count > 0 then
			fireChanged(combatant, tag, 0)
		end
	end

	record.trove:Clean()
	for handle in pairs(record.instances) do
		_handleToCombatant[handle] = nil
	end
	_records[combatant.id] = nil
end

function TagService:OnInit()
	CombatantService = Loader.GetService("CombatantService") :: any
	Scheduler = Loader.GetService("Scheduler") :: any

	CombatantService.CombatantRemoved:Connect(function(combatant: Combatant)
		TagService:Clear(combatant)
	end)
end

return TagService
