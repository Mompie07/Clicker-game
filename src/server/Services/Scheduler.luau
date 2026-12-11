--!strict

local Scheduler = {}
Scheduler.Name = "Scheduler"
Scheduler.Dependencies = { "TimeService" }
Scheduler.Critical = true

local Signal = require(game.ReplicatedStorage.Packages.Signal)
local Guard = require(game.ReplicatedStorage.Shared.Framework.Guard)
local Loader = require(game.ReplicatedStorage.Shared.Framework.Loader)
local Log = require(game.ReplicatedStorage.Shared.Framework.Log)
local TaskQueue = require(game.ReplicatedStorage.Shared.Framework.TaskQueue)

export type Task = TaskQueue.Task
export type Handle = TaskQueue.Handle
export type Diagnostics = {
	pending: number,
	deferred: number,
	repeating: number,
	ownerRefs: number,
	lastPassExecuted: number,
	lastPassDeferred: number,
	lastPassCapped: boolean,
}

Scheduler.Heartbeat = Signal.new()

local TimeService: any
local _queue: TaskQueue.TaskQueue
local _lastPass = { executed = 0, deferred = 0, capped = false }

-- Gameplay-clock read on the same domain the scheduler processes due times.
-- Consumers that stamp phase/start times for later comparison against
-- scheduled work (e.g. ActionRunner) must use this, never os.clock().
function Scheduler:Now(): number
	return TimeService:GetMonotonic()
end

-- delay 0 means "the next drain", never the current pass. Returns an opaque
-- generation handle for Cancel; the legacy Unschedule(id) still cancels
-- whichever generation currently holds the id. ownerTrove cleanup is
-- generation-checked: a stale owner can never cancel a newer task that
-- reused the same logical id.
function Scheduler:Schedule(id: string, delay: number, callback: () -> (), ownerTrove: any?): Handle
	Guard.String(id)
	local d = Guard.Number(delay)
	if d < 0 then
		error("Scheduler: delay cannot be negative")
	end
	if typeof(callback) ~= "function" then
		error("Scheduler: callback must be a function")
	end

	return _queue:Schedule(id, d, callback, ownerTrove)
end

function Scheduler:ScheduleRepeating(id: string, interval: number, callback: () -> (), ownerTrove: any?): Handle
	Guard.String(id)
	local i = Guard.Number(interval)
	if i <= 0 then
		error("Scheduler: interval must be positive")
	end
	if typeof(callback) ~= "function" then
		error("Scheduler: callback must be a function")
	end

	return _queue:ScheduleRepeating(id, i, callback, ownerTrove)
end

-- Generation-checked cancel: only unschedules if this exact handle is still
-- the live task for its id.
function Scheduler:Cancel(handle: Handle?): boolean
	if handle == nil then
		return false
	end
	return _queue:Cancel(handle)
end

-- Cancels whichever generation currently holds the id.
function Scheduler:Unschedule(id: string): boolean
	return _queue:Unschedule(id)
end

function Scheduler:Has(id: string): boolean
	return _queue:Has(id)
end

-- Read-only snapshot: fresh table, no internal references.
function Scheduler:GetDiagnostics(): Diagnostics
	local stats = _queue:GetStats()
	return {
		pending = stats.pending,
		deferred = stats.deferred,
		repeating = stats.repeating,
		ownerRefs = stats.ownerRefs,
		lastPassExecuted = _lastPass.executed,
		lastPassDeferred = _lastPass.deferred,
		lastPassCapped = _lastPass.capped,
	}
end

function Scheduler:OnInit()
	TimeService = Loader.GetService("TimeService") :: any

	_queue = TaskQueue.new(function()
		return TimeService:GetMonotonic()
	end, {
		onTaskError = function(id: string, err: any)
			Log.Warn("Scheduler", "task failed", { taskId = id, error = err })
		end,
		onTaskYielded = function(id: string)
			-- Timing callbacks must not yield; the suspended coroutine is
			-- finished by the engine off-queue, so the drain keeps running.
			Log.Warn("Scheduler", "task yielded — timing callbacks must not yield", { taskId = id })
		end,
	})

	TimeService.Heartbeat:Connect(function(scaledDt: number, rawDt: number)
		_lastPass = _queue:Drain()
		Scheduler.Heartbeat:Fire(scaledDt, rawDt)
	end)
end

return Scheduler
