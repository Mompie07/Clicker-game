--!strict

--	Pure combat-input request reconciliation (client-side). No services, no
--	instances. Every CombatInput request is tracked through
--	sent → buffered → accepted | denied | expired so a result only ever
--	affects the request it belongs to:
--
--	  - Buffered is nonterminal: the record is retained until a terminal
--	    verdict (Accepted/Denied/Stale) or bounded expiry.
--	  - Terminal records are kept briefly as tombstones so duplicate results
--	    are ignored instead of re-firing signals.
--	  - A request stamped with a stale CharacterGeneration is obsolete: its
--	    result is dropped before any signal fires, so a late verdict from a
--	    dead life can never restart held input or affect a new request.
--	  - A request that omitted gen cannot be filtered; the server skipped
--	    its generation check on the same request.
--
--	CombatInputController feeds network events in; the returned Decision
--	says what to signal, nothing more.

export type RequestState = "sent" | "buffered" | "accepted" | "denied" | "expired"

export type Request = {
	seq: number,
	action: string,
	phase: string,
	gen: number?,
	state: RequestState,
	sentAt: number,
	resolvedAt: number?,
}

export type Decision = "confirmed" | "denied" | "buffered" | "ignore"

export type Reconciler = {
	OnSent: (self: Reconciler, seq: number, action: string, phase: string, gen: number?, now: number) -> (),
	OnResult: (self: Reconciler, seq: number, verdict: string, currentGen: number?, now: number) -> (Decision, string?),
	Prune: (self: Reconciler, now: number, timeout: number) -> { Request },
	Clear: (self: Reconciler) -> { Request },
	Get: (self: Reconciler, seq: number) -> Request?,
	Count: (self: Reconciler) -> number,
	_requests: { [number]: Request },
}

local ReconcilerImpl = {}
ReconcilerImpl.__index = ReconcilerImpl

local MAX_RECORDS = 256

local function isTerminal(rec: Request): boolean
	return rec.state == "accepted" or rec.state == "denied" or rec.state == "expired"
end

function ReconcilerImpl:OnSent(seq: number, action: string, phase: string, gen: number?, now: number)
	self._requests[seq] = {
		seq = seq,
		action = action,
		phase = phase,
		gen = gen,
		state = "sent" :: RequestState,
		sentAt = now,
		resolvedAt = nil,
	}
	-- Bounded retention: at cap, shed tombstones first, then the oldest live
	-- record. Send rate (≤20/s) × result timeout (5s) keeps this far below cap
	-- in practice; the cap exists for adversarial flooding only.
	local count = self:Count()
	if count <= MAX_RECORDS then
		return
	end
	for s, rec in pairs(self._requests) do
		if isTerminal(rec) then
			self._requests[s] = nil
		end
	end
	if self:Count() > MAX_RECORDS then
		local oldestSeq, oldestAt = 0, math.huge
		for s, rec in pairs(self._requests) do
			if rec.sentAt < oldestAt then
				oldestSeq = s
				oldestAt = rec.sentAt
			end
		end
		self._requests[oldestSeq] = nil
	end
end

-- Apply a server verdict. Returns "ignore" for results that must not fire
-- signals: unknown seq (already cleared/expired), stale-generation request,
-- or a duplicate terminal verdict.
function ReconcilerImpl:OnResult(seq: number, verdict: string, currentGen: number?, now: number): (Decision, string?)
	local rec = self._requests[seq]
	if not rec then
		return "ignore", nil
	end
	if rec.gen ~= nil and rec.gen ~= currentGen then
		-- Obsolete generation: the request belongs to a dead life. Drop the
		-- record entirely — its verdict must not restart held input or touch
		-- any request sent for the new life.
		self._requests[seq] = nil
		return "ignore", nil
	end
	if isTerminal(rec) then
		return "ignore", nil
	end
	if verdict == "Buffered" then
		rec.state = "buffered"
		return "buffered", rec.action
	end
	if verdict == "Accepted" then
		rec.state = "accepted"
	else
		-- "Denied", "Stale", or any unknown terminal verdict.
		rec.state = "denied"
	end
	rec.resolvedAt = now
	if rec.state == "accepted" then
		return "confirmed", rec.action
	end
	return "denied", rec.action
end

-- Expire live records past the timeout (returns them for "Timeout" denial
-- signalling) and drop terminal tombstones past the same window.
function ReconcilerImpl:Prune(now: number, timeout: number): { Request }
	local expired = {}
	for seq, rec in pairs(self._requests) do
		if isTerminal(rec) then
			if rec.resolvedAt and now - rec.resolvedAt > timeout then
				self._requests[seq] = nil
			end
		elseif now - rec.sentAt > timeout then
			rec.state = "expired"
			rec.resolvedAt = now
			table.insert(expired, rec)
		end
	end
	return expired
end

-- Drop every record (character teardown, reset). Returns the still-live
-- records so the caller can fire "Reset" denials for them.
function ReconcilerImpl:Clear(): { Request }
	local live = {}
	for _, rec in pairs(self._requests) do
		if not isTerminal(rec) then
			table.insert(live, rec)
		end
	end
	self._requests = {}
	return live
end

function ReconcilerImpl:Get(seq: number): Request?
	return self._requests[seq]
end

function ReconcilerImpl:Count(): number
	local n = 0
	for _ in pairs(self._requests) do
		n += 1
	end
	return n
end

local InputReconcile = {}

function InputReconcile.new(): Reconciler
	return (setmetatable({ _requests = {} }, ReconcilerImpl) :: any) :: Reconciler
end

table.freeze(InputReconcile)

return InputReconcile
