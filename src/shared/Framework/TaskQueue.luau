--!strict

--	Pure due-time task queue (min-heap) with generation-safe cancellation and
--	owner-tracked cleanup. The clock is injected at construction, so the queue
--	is fully deterministic and unit-testable; the Scheduler service drives it
--	from TimeService:GetMonotonic() once per heartbeat.
--
--	Contract (docs/TIME_POLICY.md):
--	- Callbacks must not yield. A suspended callback is reported through
--	  config.onTaskYielded; the suspended coroutine is left for the engine
--	  (engine-managed yields still resume and finish it) while the drain
--	  continues with the next due task.
--	- One drain executes at most config.maxTasksPerDrain tasks; remaining due
--	  tasks run on the next drain (combat deadlines are deferred at most one
--	  heartbeat, and only past the cap).
--	- Tasks scheduled while a drain is running are deferred to the next drain,
--	  so a zero-delay self-reschedule cannot monopolize one pass.
--	- Repeating tasks fire at most once per drain; their next beat is the
--	  first scheduled beat after `now` (missed beats coalesce, never replay).
--	- Cancellation is generation-safe: Cancel(handle) targets one scheduled
--	  instance; Unschedule(id) cancels whichever generation currently holds
--	  the id. An owner cleanup always targets the instance it was registered
--	  for — cleaning a stale owner can never cancel a newer task that reused
--	  the same logical id. Completed/cancelled/replaced tasks detach their
--	  cleanup registration from the owner immediately.
--	- Owner is a Trove-like interface: Add(fn) registers a cleanup callback,
--	  Pop(obj) unregisters it without running it.

local DEFAULT_MAX_PER_DRAIN = 256

export type Task = {
	id: string,
	dueAt: number,
	callback: () -> (),
	repeating: boolean,
	interval: number,
	-- internal bookkeeping; consumers must treat the handle as opaque
	_owner: any?,
	_ownerCleanup: (() -> ())?,
}

export type Handle = Task

export type Owner = {
	Add: (self: any, fn: () -> ()) -> any,
	Pop: (self: any, obj: any) -> boolean,
}

export type Config = {
	maxTasksPerDrain: number?,
	onTaskError: ((id: string, err: any) -> ())?,
	onTaskYielded: ((id: string) -> ())?,
}

export type DrainStats = {
	executed: number,
	deferred: number,
	capped: boolean,
	skipped: boolean,
}

export type Stats = {
	pending: number,
	deferred: number,
	repeating: number,
	ownerRefs: number,
}

local Queue = {}
Queue.__index = Queue

export type TaskQueue = typeof(setmetatable({} :: any, Queue))

function Queue.new(now: () -> number, config: Config?): TaskQueue
	local self = setmetatable({}, Queue)
	self._now = now
	self._maxPerDrain = if config and config.maxTasksPerDrain then config.maxTasksPerDrain else DEFAULT_MAX_PER_DRAIN
	self._onTaskError = if config then config.onTaskError else nil
	self._onTaskYielded = if config then config.onTaskYielded else nil
	self._heap = {}
	self._heapIndex = {} :: { [Task]: number }
	self._tasks = {} :: { [string]: Task }
	self._deferred = {} :: { Task }
	self._ownerRefs = 0
	self._repeating = 0
	self._draining = false
	return self
end

local function swap(self: any, i: number, j: number)
	local heap = self._heap
	local a = heap[i]
	local b = heap[j]
	heap[i] = b
	heap[j] = a
	self._heapIndex[a] = j
	self._heapIndex[b] = i
end

local function siftUp(self: any, index: number)
	local heap = self._heap
	local node = heap[index]
	while index > 1 do
		local parent = index // 2
		if heap[parent].dueAt <= node.dueAt then
			break
		end
		swap(self, index, parent)
		index = parent
	end
end

local function siftDown(self: any, index: number)
	local heap = self._heap
	local n = #heap

	while true do
		local left = 2 * index
		if left > n then
			break
		end
		local right = left + 1
		local smallest = left
		if right <= n and heap[right].dueAt < heap[left].dueAt then
			smallest = right
		end
		if heap[smallest].dueAt >= heap[index].dueAt then
			break
		end
		swap(self, index, smallest)
		index = smallest
	end
end

local function removeAt(self: any, index: number): Task
	local heap = self._heap
	local n = #heap
	local removed = heap[index]

	if index == n then
		table.remove(heap)
		self._heapIndex[removed] = nil
		return removed
	end

	local last = table.remove(heap) :: Task
	heap[index] = last
	self._heapIndex[last] = index
	self._heapIndex[removed] = nil
	siftDown(self, index)
	siftUp(self, index)
	return removed
end

local function insertHeap(self: any, task: Task)
	table.insert(self._heap, task)
	local index = #self._heap
	self._heapIndex[task] = index
	siftUp(self, index)
end

local function detachOwner(self: any, task: Task)
	local cleanup = task._ownerCleanup
	if cleanup == nil then
		return
	end
	task._ownerCleanup = nil
	local owner = task._owner
	task._owner = nil
	self._ownerRefs -= 1
	if owner == nil then
		return
	end
	-- Pop (not Remove): the registration is dead weight once the task is
	-- retired — running it would only recurse back into unschedule. Trove
	-- errors on Pop while the owner is mid-Clean; in that case the pending
	-- cleanup still fires inside that Clean and finishes the detach.
	pcall(function()
		owner:Pop(cleanup)
	end)
end

local function unscheduleTask(self: any, task: Task): boolean
	if self._tasks[task.id] ~= task then
		return false
	end
	self._tasks[task.id] = nil
	if task.repeating then
		self._repeating -= 1
	end
	detachOwner(self, task)

	local index = self._heapIndex[task]
	if index then
		removeAt(self, index)
	else
		local deferredIndex = table.find(self._deferred, task)
		if deferredIndex then
			table.remove(self._deferred, deferredIndex)
		end
	end
	return true
end

local function attachOwner(self: any, task: Task, owner: any)
	if owner == nil then
		return
	end

	local cleanup
	cleanup = function()
		-- Fired by the owner (e.g. trove:Clean). Marks itself consumed first so
		-- detachOwner never Pops back into a trove that is mid-Clean, and a
		-- stale/double fire is a no-op. The task-identity check makes this a
		-- generation cancel: a stale owner cannot kill a newer task that
		-- reused the same id.
		if task._ownerCleanup ~= cleanup then
			return
		end
		task._ownerCleanup = nil
		task._owner = nil
		self._ownerRefs -= 1
		unscheduleTask(self, task)
	end

	owner:Add(cleanup)
	task._owner = owner
	task._ownerCleanup = cleanup
	self._ownerRefs += 1
end

local function schedule(self: any, id: string, delay: number, callback: () -> (), owner: any?, interval: number): Task
	local existing = self._tasks[id]
	if existing then
		unscheduleTask(self, existing)
	end

	local task: Task = {
		id = id,
		dueAt = self._now() + delay,
		callback = callback,
		repeating = interval > 0,
		interval = interval,
	}

	self._tasks[id] = task
	if task.repeating then
		self._repeating += 1
	end
	attachOwner(self, task, owner)

	if self._draining then
		table.insert(self._deferred, task)
	else
		insertHeap(self, task)
	end

	return task
end

-- delay 0 means "the next drain", never the current pass.
function Queue:Schedule(id: string, delay: number, callback: () -> (), owner: Owner?): Handle
	return schedule(self, id, delay, callback, owner, 0)
end

function Queue:ScheduleRepeating(id: string, interval: number, callback: () -> (), owner: Owner?): Handle
	return schedule(self, id, interval, callback, owner, interval)
end

-- Generation-checked cancel: only unschedules if this exact handle is still
-- the live task for its id.
function Queue:Cancel(handle: Handle): boolean
	if typeof(handle) ~= "table" then
		return false
	end
	return unscheduleTask(self, handle :: Task)
end

-- Cancels whichever generation currently holds the id.
function Queue:Unschedule(id: string): boolean
	local task = self._tasks[id]
	if not task then
		return false
	end
	return unscheduleTask(self, task)
end

function Queue:Has(id: string): boolean
	return self._tasks[id] ~= nil
end

function Queue:Now(): number
	return self._now()
end

local function runCallback(self: any, task: Task)
	local co = coroutine.create(task.callback)
	local ok, err = coroutine.resume(co)
	if coroutine.status(co) == "suspended" then
		-- Contract violation: timing callbacks must not yield. The suspended
		-- coroutine is left for the engine (task.wait and yielding engine
		-- calls still resume and finish it off-queue) so the callback's work
		-- is not lost, and the drain keeps running.
		if self._onTaskYielded then
			self._onTaskYielded(task.id)
		end
	elseif not ok and self._onTaskError then
		self._onTaskError(task.id, err)
	end
end

function Queue:Drain(): DrainStats
	if self._draining then
		return { executed = 0, deferred = 0, capped = false, skipped = true }
	end
	self._draining = true

	local now = self._now()
	local executed = 0
	local capped = false

	while true do
		local task = self._heap[1]
		if task == nil or task.dueAt > now then
			break
		end
		if executed >= self._maxPerDrain then
			capped = true
			break
		end

		removeAt(self, 1)
		if self._tasks[task.id] ~= task then
			continue
		end
		executed += 1

		if task.repeating then
			-- Reinserted before the callback so the callback can cancel itself
			-- through Cancel/Unschedule. Next beat is the first scheduled beat
			-- after `now` — missed beats coalesce into this single fire.
			local missed = math.max(0, math.floor((now - task.dueAt) / task.interval))
			task.dueAt += task.interval * (missed + 1)
			insertHeap(self, task)
		else
			if self._tasks[task.id] == task then
				self._tasks[task.id] = nil
			end
			detachOwner(self, task)
		end

		runCallback(self, task)
	end

	local deferred = #self._deferred
	for _, task in ipairs(self._deferred) do
		insertHeap(self, task)
	end
	table.clear(self._deferred)

	self._draining = false
	return { executed = executed, deferred = deferred, capped = capped, skipped = false }
end

-- Read-only snapshot for diagnostics; fresh table, no internal references.
function Queue:GetStats(): Stats
	return {
		pending = #self._heap,
		deferred = #self._deferred,
		repeating = self._repeating,
		ownerRefs = self._ownerRefs,
	}
end

local TaskQueue = {}
TaskQueue.new = Queue.new
TaskQueue.DEFAULT_MAX_PER_DRAIN = DEFAULT_MAX_PER_DRAIN

return TaskQueue
