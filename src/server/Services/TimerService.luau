--!strict

local TimerService = {}
TimerService.Name = "TimerService"
TimerService.Dependencies = { "TimeService", "CombatantService", "PlayerService", "Scheduler" }
TimerService.LifecycleListeners = { "PlayerLeaving" }

local Signal = require(game.ReplicatedStorage.Packages.Signal)
local Trove = require(game.ReplicatedStorage.Packages.Trove)
local Guard = require(game.ReplicatedStorage.Shared.Framework.Guard)
local Loader = require(game.ReplicatedStorage.Shared.Framework.Loader)
local CombatantModule = require(game.ReplicatedStorage.Shared.Combat.Combatant)

export type Combatant = CombatantModule.Combatant

type TimerEntry = {
	endTime: number,
	source: string?,
	task: any,
}

type OwnerRecord = {
	ownerId: string,
	trove: any,
	timers: { [string]: TimerEntry },
}

local _owners: { [string]: OwnerRecord } = {}

TimerService.TimerExpired = Signal.new()

local TimeService: any
local Scheduler: any
local CombatantService: any

local function getOwnerId(owner: Player | Combatant): string
	if typeof(owner) == "Instance" and owner:IsA("Player") then
		return CombatantService:GetPlayerCombatantId(owner)
	end
	return (owner :: Combatant).id
end

local function ensureOwner(ownerId: string): OwnerRecord
	local record = _owners[ownerId]
	if record then
		return record
	end

	local newRecord: OwnerRecord = {
		ownerId = ownerId,
		trove = Trove.new(),
		timers = {},
	}
	_owners[ownerId] = newRecord
	return newRecord
end

local function scheduleId(ownerId: string, key: string): string
	return `Timer:{ownerId}:{key}`
end

function TimerService:_onExpired(ownerId: string, key: string)
	local record = _owners[ownerId]
	if not record then
		return
	end
	local entry = record.timers[key]
	if not entry then
		return
	end

	record.timers[key] = nil
	if next(record.timers) == nil then
		_owners[ownerId] = nil
		record.trove:Clean()
	end

	TimerService.TimerExpired:Fire(ownerId, key)
end

function TimerService:StopById(ownerId: string, key: string): boolean
	local record = _owners[ownerId]
	if not record then
		return false
	end
	local entry = record.timers[key]
	if not entry then
		return false
	end

	Scheduler:Cancel(entry.task)
	record.timers[key] = nil

	if next(record.timers) == nil then
		_owners[ownerId] = nil
		record.trove:Clean()
	end

	return true
end

function TimerService:Start(owner: Player | Combatant, key: string, duration: number, source: string?): boolean
	local k = Guard.String(key)
	local d = Guard.Number(duration)
	if d <= 0 then
		error("TimerService: duration must be positive")
	end
	if source ~= nil then
		Guard.String(source)
	end

	local ownerId = getOwnerId(owner)
	TimerService:StopById(ownerId, k)

	local record = ensureOwner(ownerId)
	local id = scheduleId(ownerId, k)
	local endTime = TimeService:GetMonotonic() + d

	record.timers[k] = {
		endTime = endTime,
		source = source,
		task = Scheduler:Schedule(id, d, function()
			TimerService:_onExpired(ownerId, k)
		end, record.trove),
	}

	return true
end

function TimerService:Stop(owner: Player | Combatant, key: string): boolean
	return self:StopById(getOwnerId(owner), Guard.String(key))
end

function TimerService:IsRunning(owner: Player | Combatant, key: string): boolean
	local ownerId = getOwnerId(owner)
	local record = _owners[ownerId]
	if not record then
		return false
	end
	return record.timers[Guard.String(key)] ~= nil
end

function TimerService:Remaining(owner: Player | Combatant, key: string): number
	local ownerId = getOwnerId(owner)
	local record = _owners[ownerId]
	if not record then
		return 0
	end
	local entry = record.timers[Guard.String(key)]
	if not entry then
		return 0
	end
	return math.max(0, entry.endTime - TimeService:GetMonotonic())
end

function TimerService:ClearOwner(ownerId: string)
	local record = _owners[ownerId]
	if not record then
		return
	end
	record.trove:Clean()
	_owners[ownerId] = nil
end

-- Read-only snapshot: fresh table, no internal references.
function TimerService:GetDiagnostics(): { owners: number, timers: number }
	local owners = 0
	local timers = 0
	for _, record in pairs(_owners) do
		owners += 1
		for _ in pairs(record.timers) do
			timers += 1
		end
	end
	return { owners = owners, timers = timers }
end

function TimerService:OnInit()
	TimeService = Loader.GetService("TimeService") :: any
	Scheduler = Loader.GetService("Scheduler") :: any
	CombatantService = Loader.GetService("CombatantService") :: any

	CombatantService.CombatantRemoved:Connect(function(combatant: Combatant)
		TimerService:ClearOwner(combatant.id)
	end)

	Loader.ConnectLifecycle("PlayerLeaving", function(player: Player)
		TimerService:ClearOwner(CombatantService:GetPlayerCombatantId(player))
	end)
end

return TimerService
