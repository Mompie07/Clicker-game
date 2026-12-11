--!strict

--	Pure dash request/session reconciliation. No services, no instances.
--	Tracks every Dodge request through sent → predicted → confirmed /
--	buffered → finished so that a verdict (Accepted / Denied / Buffered /
--	server-ended) only ever affects the request it belongs to — never
--	whatever dash session happens to be active.
--
--	DashController owns the physical actuator (LinearVelocity) and feeds
--	events in; the returned Decision says what to do, nothing more.

export type RequestState = "sent" | "predicted" | "confirmed" | "buffered" | "finished"

export type Request = {
	seq: number,
	moveInput: Vector2?,
	moveId: string?,
	state: RequestState,
	sentAt: number,
	finishedAt: number?,
	-- Retained metadata for a finished prediction: enough to account for a
	-- late denial without trusting the request's age or another action's
	-- starting point.
	startPos: Vector3?,
	finishEpoch: number?,
	travelBudget: number?,
}

export type FinishInfo = {
	-- Where the prediction started (the rewind anchor for a late denial).
	startPos: Vector3,
	-- The movement-authority epoch at finish; a newer dash/knockback/ragdoll
	-- increments it so an old denial can never rewind newer motion.
	epoch: number,
	-- Max horizontal distance the prediction could legitimately have
	-- travelled; a denial only rewinds while the root is still inside it.
	travelBudget: number,
}

export type DenialContext = {
	now: number,
	-- Current movement-authority epoch (see FinishInfo.epoch).
	epoch: number,
	-- Current root position, for the travel-budget bound.
	currentPos: Vector3?,
	-- Denials older than this are ignored outright (result timeout).
	timeout: number,
}

export type Decision =
	"predict"
	| "queue"
	| "confirm"
	| "start"
	| "supersede"
	| "rewind"
	| "rewindFinished"
	| "stop"
	| "interrupt"
	| "hardStop"
	| "ignore"

export type Reconciler = {
	OnRequestSent: (self: Reconciler, seq: number, moveInput: Vector2?, now: number, eligible: boolean) -> Decision,
	OnAccepted: (self: Reconciler, seq: number, moveId: string?, activeSeq: number?) -> Decision,
	OnBuffered: (self: Reconciler, seq: number, activeSeq: number?) -> Decision,
	OnDenied: (self: Reconciler, seq: number, reason: string?, activeSeq: number?, ctx: DenialContext?) -> Decision,
	OnSessionFinished: (self: Reconciler, seq: number, now: number, finish: FinishInfo?) -> (),
	OnServerEnded: (self: Reconciler, seq: number?, reason: string?, activeSeq: number?) -> Decision,
	Prune: (self: Reconciler, now: number, timeout: number) -> (),
	Clear: (self: Reconciler) -> (),
	Get: (self: Reconciler, seq: number) -> Request?,
	_requests: { [number]: Request },
}

local ReconcilerImpl = {}
ReconcilerImpl.__index = ReconcilerImpl

-- A request was sent to the server. `eligible` is the caller's local
-- legality check; only eligible requests are physically predicted.
function ReconcilerImpl:OnRequestSent(seq: number, moveInput: Vector2?, now: number, eligible: boolean): Decision
	self._requests[seq] = {
		seq = seq,
		moveInput = moveInput,
		moveId = nil,
		state = if eligible then "predicted" else "sent",
		sentAt = now,
		finishedAt = nil,
	}
	return if eligible then "predict" else "queue"
end

-- Server accepted the request. A live matching prediction is confirmed in
-- place; a request that was never physically predicted starts now; a
-- prediction that already finished must NOT replay. Acceptance for a
-- different request while a session is live supersedes it (the server is
-- executing this dash, so the older session is the stale one).
function ReconcilerImpl:OnAccepted(seq: number, moveId: string?, activeSeq: number?): Decision
	local rec = self._requests[seq]
	if not rec then
		return "ignore"
	end
	if rec.state == "predicted" then
		if activeSeq == seq then
			rec.state = "confirmed"
			rec.moveId = moveId
			return "confirm"
		end
		-- The predicted session is already gone; do not start a second dash.
		self._requests[seq] = nil
		return "ignore"
	end
	if rec.state == "sent" or rec.state == "buffered" then
		rec.state = "confirmed"
		rec.moveId = moveId
		if activeSeq ~= nil and activeSeq ~= seq then
			return "supersede"
		end
		return "start"
	end
	-- "finished": the prediction already ran; acceptance confirms execution,
	-- never re-executes.
	self._requests[seq] = nil
	return "ignore"
end

-- Server queued the request for later execution. Queued is not denied: a
-- live matching prediction is rewound once, but the record survives so a
-- later Accepted can start the dash.
function ReconcilerImpl:OnBuffered(seq: number, activeSeq: number?): Decision
	local rec = self._requests[seq]
	if not rec or rec.state == "confirmed" then
		return "ignore"
	end
	if rec.state == "predicted" and activeSeq == seq then
		rec.state = "buffered"
		return "rewind"
	end
	rec.state = "buffered"
	return "ignore"
end

-- Server denied the request (or the local pipeline gave up on it). A live
-- matching prediction is undone; anything else is already resolved.
-- "Timeout"/"Reset" carry no verdict, so they stop movement without
-- rewinding — the dash may have been legal server-side.
-- A denial for a finished prediction still rewinds, but only while the
-- retained metadata keeps it provably the same motion: inside the result
-- timeout, in the same movement epoch, and with the root still inside the
-- prediction's travel budget. Otherwise the travelled distance stands —
-- the denial is accounted for (the record is closed) but newer legitimate
-- motion is never rewound.
function ReconcilerImpl:OnDenied(seq: number, reason: string?, activeSeq: number?, ctx: DenialContext?): Decision
	local rec = self._requests[seq]
	if not rec then
		return "ignore"
	end
	self._requests[seq] = nil
	if rec.state == "finished" then
		if reason == "Timeout" or reason == "Reset" then
			return "ignore"
		end
		if
			ctx ~= nil
			and rec.startPos ~= nil
			and rec.finishedAt ~= nil
			and rec.finishEpoch ~= nil
			and ctx.epoch == rec.finishEpoch
			and ctx.now - rec.finishedAt <= ctx.timeout
			and ctx.currentPos ~= nil
			and rec.travelBudget ~= nil
		then
			local drift = Vector3.new(ctx.currentPos.X - rec.startPos.X, 0, ctx.currentPos.Z - rec.startPos.Z)
			if drift.Magnitude <= rec.travelBudget then
				return "rewindFinished"
			end
		end
		return "ignore"
	end
	if rec.state ~= "predicted" or activeSeq ~= seq then
		return "ignore"
	end
	if reason == "Timeout" or reason == "Reset" then
		return "stop"
	end
	return "rewind"
end

-- The local movement session for `seq` ended (duration, decel done, or the
-- constraint was destroyed). An unconfirmed prediction is retained briefly
-- as "finished" so a late verdict reconciles instead of replaying; `finish`
-- carries the anchor/epoch/budget needed to bound a later rewind.
function ReconcilerImpl:OnSessionFinished(seq: number, now: number, finish: FinishInfo?)
	local rec = self._requests[seq]
	if not rec then
		return
	end
	if rec.state == "confirmed" then
		self._requests[seq] = nil
	elseif rec.state == "predicted" or rec.state == "sent" then
		rec.state = "finished"
		rec.finishedAt = now
		if finish then
			rec.startPos = finish.startPos
			rec.finishEpoch = finish.epoch
			rec.travelBudget = finish.travelBudget
		end
	end
	-- "buffered" survives: the queued request may still execute server-side.
end

-- The server ended the matching dash session early (correction, cancel,
-- stun, death). Violations are corrected server-side already, so the client
-- hard-stops; every other early end decelerates.
function ReconcilerImpl:OnServerEnded(seq: number?, reason: string?, activeSeq: number?): Decision
	if not seq then
		return "ignore"
	end
	self._requests[seq] = nil
	if activeSeq ~= seq then
		return "ignore"
	end
	if reason == "violation" then
		return "hardStop"
	end
	return "interrupt"
end

-- Drop stale records: finished predictions whose verdict never arrived, and
-- unresolved requests older than the result timeout.
function ReconcilerImpl:Prune(now: number, timeout: number)
	for seq, rec in pairs(self._requests) do
		local staleAt = if rec.state == "finished" and rec.finishedAt then rec.finishedAt else rec.sentAt
		if now - staleAt > timeout then
			self._requests[seq] = nil
		end
	end
end

function ReconcilerImpl:Clear()
	self._requests = {}
end

function ReconcilerImpl:Get(seq: number): Request?
	return self._requests[seq]
end

local DashReconcile = {}

function DashReconcile.new(): Reconciler
	return (setmetatable({ _requests = {} }, ReconcilerImpl) :: any) :: Reconciler
end

table.freeze(DashReconcile)

return DashReconcile
