--!strict

--	Pure request-correlation stores for the OperationDefs protocol. No
--	services, no instances, no clock — callers inject `now`.
--
--	DedupStore (server): remembers the first result produced for each
--	(owner, opId) pair so a retried request replays the recorded verdict
--	instead of executing twice. Memory is bounded per owner and scoped to
--	the owner session — services drop an owner's entries on PlayerLeaving.
--	This is at-most-once *execution* over a session, not exactly-once
--	persistence: results live in memory only.
--
--	PendingTracker (client): records in-flight opIds until a matching
--	OperationResult arrives; a bounded sweep expires stale entries so a
--	lost reply resolves as "timeout" instead of leaking.

local OperationDefs = require(script.Parent.OperationDefs)

export type DedupEntry = {
	opId: number,
	op: string,
	accepted: boolean,
	reason: string?,
	order: number,
}

export type DedupStore = {
	Get: (self: DedupStore, owner: any, opId: number) -> DedupEntry?,
	Store: (self: DedupStore, owner: any, opId: number, op: string, accepted: boolean, reason: string?) -> (),
	Resolve: (
		self: DedupStore,
		owner: any,
		opId: number,
		op: OperationDefs.OpName,
		exec: () -> (boolean, string?)
	) -> (OperationDefs.OpResult, boolean, any?),
	Drop: (self: DedupStore, owner: any) -> (),
	Count: (self: DedupStore, owner: any) -> number,
	_ownerEntries: { [any]: { [number]: DedupEntry } },
	_inFlight: { [any]: { [number]: boolean } },
	_nextOrder: number,
	_capacity: number,
}

export type PendingEntry = {
	opId: number,
	op: string,
	sentAt: number,
}

export type PendingTracker = {
	Track: (self: PendingTracker, opId: number, op: string, now: number) -> boolean,
	Resolve: (self: PendingTracker, opId: number) -> PendingEntry?,
	Get: (self: PendingTracker, opId: number) -> PendingEntry?,
	Prune: (self: PendingTracker, now: number, timeout: number) -> { PendingEntry },
	Clear: (self: PendingTracker) -> (),
	Count: (self: PendingTracker) -> number,
	_pending: { [number]: PendingEntry },
	_capacity: number,
}

local DedupImpl = {}
DedupImpl.__index = DedupImpl

function DedupImpl.Get(self: DedupStore, owner: any, opId: number): DedupEntry?
	local entries = self._ownerEntries[owner]
	return entries and entries[opId]
end

-- First writer wins: an already-recorded opId is never overwritten, so the
-- replayed verdict always describes the original execution.
function DedupImpl.Store(self: DedupStore, owner: any, opId: number, op: string, accepted: boolean, reason: string?)
	local entries = self._ownerEntries[owner]
	if not entries then
		entries = {}
		self._ownerEntries[owner] = entries
	end
	if entries[opId] then
		return
	end

	-- Bounded retention: at capacity, evict the entry with the smallest
	-- insertion order (the oldest). A replay of an evicted id degrades to a
	-- fresh execution — never to a wrong result.
	local count = self:Count(owner)
	if count >= self._capacity then
		local oldestId, oldestOrder = 0, math.huge
		for id, entry in pairs(entries) do
			if entry.order < oldestOrder then
				oldestId = id
				oldestOrder = entry.order
			end
		end
		entries[oldestId] = nil
	end

	self._nextOrder += 1
	entries[opId] = {
		opId = opId,
		op = op,
		accepted = accepted,
		reason = reason,
		order = self._nextOrder,
	}
end

-- At-most-once pipeline for one opId-bearing request. A prior entry for the
-- same (owner, opId) replays its recorded verdict verbatim; if the retry came
-- in on a different op, the request is rejected "opIdReused" rather than
-- answered with an unrelated verdict (and the rejection is not stored, so the
-- original entry still replays for its own op). A fresh opId runs `exec`
-- under pcall: a thrown error becomes an explicit rejected result
-- ("internalError") that is still stored, so a retry replays the rejection
-- instead of re-executing. Returns (result, replayed, execErr) — execErr is
-- the caught error for the caller to log, nil otherwise.
function DedupImpl.Resolve(
	self: DedupStore,
	owner: any,
	opId: number,
	op: OperationDefs.OpName,
	exec: () -> (boolean, string?)
): (OperationDefs.OpResult, boolean, any?)
	if not OperationDefs.IsValidOpId(opId) then
		error(`OperationLedger: invalid opId {tostring(opId)}`)
	end
	local prior = self:Get(owner, opId)
	if prior then
		if prior.op ~= op then
			local rejected: OperationDefs.OpResult = {
				opId = opId,
				op = op,
				accepted = false,
				reason = "opIdReused",
			}
			return rejected, false, nil
		end
		local replay: OperationDefs.OpResult = {
			opId = prior.opId,
			op = prior.op :: OperationDefs.OpName,
			accepted = prior.accepted,
			reason = prior.reason,
			replayed = true,
		}
		return replay, true, nil
	end

	-- In-flight guard: a nested request for the same (owner, opId) while its
	-- execution is still running cannot be a replay (nothing stored yet) —
	-- reject it without storing so the in-flight verdict is not poisoned by
	-- first-writer-wins. Unreachable from the wire (the server is
	-- single-threaded); this covers reentrant exec bodies.
	local inFlight = self._inFlight[owner]
	if inFlight ~= nil and inFlight[opId] == true then
		local rejected: OperationDefs.OpResult = {
			opId = opId,
			op = op,
			accepted = false,
			reason = "opIdInFlight",
		}
		return rejected, false, nil
	end
	if inFlight == nil then
		inFlight = {}
		self._inFlight[owner] = inFlight
	end
	inFlight[opId] = true

	local execOk, accepted, reason = pcall(exec)
	inFlight[opId] = nil
	local execErr: any = nil
	if not execOk then
		execErr = accepted
		accepted = false
		reason = "internalError"
	end
	local result: OperationDefs.OpResult = {
		opId = opId,
		op = op,
		accepted = accepted :: boolean,
		reason = reason,
	}
	self:Store(owner, opId, op, accepted :: boolean, reason)
	return result, false, execErr
end

function DedupImpl.Drop(self: DedupStore, owner: any)
	self._ownerEntries[owner] = nil
	self._inFlight[owner] = nil
end

function DedupImpl.Count(self: DedupStore, owner: any): number
	local entries = self._ownerEntries[owner]
	if not entries then
		return 0
	end
	local n = 0
	for _ in pairs(entries) do
		n += 1
	end
	return n
end

local PendingImpl = {}
PendingImpl.__index = PendingImpl

-- Registers an in-flight request. Returns false when the id is already
-- tracked or the tracker is at capacity — the caller must not send a
-- request it cannot correlate.
function PendingImpl.Track(self: PendingTracker, opId: number, op: string, now: number): boolean
	if self._pending[opId] then
		return false
	end
	if self:Count() >= self._capacity then
		return false
	end
	self._pending[opId] = {
		opId = opId,
		op = op,
		sentAt = now,
	}
	return true
end

-- Pops the pending entry for a resolved opId. Returns nil for unknown ids
-- (never sent, already resolved, or expired) so duplicate/late results are
-- dropped by the caller before any signal fires.
function PendingImpl.Resolve(self: PendingTracker, opId: number): PendingEntry?
	local entry = self._pending[opId]
	self._pending[opId] = nil
	return entry
end

function PendingImpl.Get(self: PendingTracker, opId: number): PendingEntry?
	return self._pending[opId]
end

-- Expires entries older than `timeout`; returns them so the caller can
-- resolve each as a timed-out request.
function PendingImpl.Prune(self: PendingTracker, now: number, timeout: number): { PendingEntry }
	local expired: { PendingEntry } = {}
	for opId, entry in pairs(self._pending) do
		if now - entry.sentAt > timeout then
			self._pending[opId] = nil
			table.insert(expired, entry)
		end
	end
	return expired
end

function PendingImpl.Clear(self: PendingTracker)
	self._pending = {}
end

function PendingImpl.Count(self: PendingTracker): number
	local n = 0
	for _ in pairs(self._pending) do
		n += 1
	end
	return n
end

local OperationLedger = {}

function OperationLedger.newDedup(capacity: number): DedupStore
	return (
		setmetatable({
			_ownerEntries = {},
			_inFlight = {},
			_nextOrder = 0,
			_capacity = capacity,
		}, DedupImpl) :: any
	) :: DedupStore
end

function OperationLedger.newPending(capacity: number): PendingTracker
	return (setmetatable({
		_pending = {},
		_capacity = capacity,
	}, PendingImpl) :: any) :: PendingTracker
end

table.freeze(OperationLedger)

return OperationLedger
