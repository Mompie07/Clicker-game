--!strict

--	Pure held-input bookkeeping (client-side). CombatInputController owns the
--	scheduling thread and the press sends; the tracker owns the arm boundary:
--	the sequence number of the press that armed the current hold.
--
--	A verdict (denial or timeout) may cancel the hold only if it answers a
--	request sent at or after that boundary — the arming press itself or a
--	chained press it scheduled. A stale verdict for an older request belongs
--	to a previous chain and must never kill a hold re-armed after it.

export type HoldTracker = {
	Arm: (self: HoldTracker, seq: number) -> (),
	Release: (self: HoldTracker) -> (),
	IsArmed: (self: HoldTracker) -> boolean,
	ArmSeq: (self: HoldTracker) -> number?,
	VerdictCancels: (self: HoldTracker, seq: number) -> boolean,
	_armSeq: number?,
}

local Tracker = {}
Tracker.__index = Tracker

function Tracker:Arm(seq: number)
	self._armSeq = seq
end

function Tracker:Release()
	self._armSeq = nil
end

function Tracker:IsArmed(): boolean
	return self._armSeq ~= nil
end

function Tracker:ArmSeq(): number?
	return self._armSeq
end

function Tracker:VerdictCancels(seq: number): boolean
	local armSeq = self._armSeq
	return armSeq ~= nil and seq >= armSeq
end

local HoldTracker = {}

function HoldTracker.new(): HoldTracker
	return (setmetatable({ _armSeq = nil :: number? }, Tracker) :: any) :: HoldTracker
end

table.freeze(HoldTracker)

return HoldTracker
