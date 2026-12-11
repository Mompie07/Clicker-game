--!strict

--	Pure, stateless combat input resolution. No services, no side effects.
--	All functions take an explicit `now` parameter for deterministic testing.
--

local CombatTypes = require(script.Parent.Types)
local InputProtocol = require(script.Parent.InputProtocol)

export type ComboRule = CombatTypes.ComboRule
export type CancelRule = CombatTypes.CancelRule
export type MoveDef = CombatTypes.MoveDef

local InputResolver = {}

export type ComboRecord = {
	stage: number,
	lastAdvanceTime: number,
}

export type ChargeRecord = {
	action: string,
	startedAt: number,
	direction: Vector3?,
}

-- Bounded sequence: a seq outside [1, MaxSeq] can never advance lastSeq, so a
-- crafted request cannot stale the rest of the session. Exact wrap rule: once
-- lastSeq reaches MaxSeq the only valid next seq is 1.
function InputResolver.IsSequenceValid(lastSeq: number, seq: number): boolean
	if not InputProtocol.IsBoundedSeq(seq) then
		return false
	end
	return seq > lastSeq or (seq == 1 and lastSeq == InputProtocol.MaxSeq)
end

function InputResolver.ResolveComboMove(
	action: string,
	record: ComboRecord,
	now: number,
	comboWindow: number,
	maxStage: number,
	firstMoveId: string,
	currentMoveComboRules: { ComboRule }?
): (string?, number?)
	local stage = record.stage
	if now - record.lastAdvanceTime > comboWindow then
		stage = 1
	end

	if stage == 1 and action == "LightAttack" then
		return firstMoveId, math.min(2, maxStage)
	end

	local rules: { ComboRule } = currentMoveComboRules or {}
	for _, rule in rules do
		if rule.input == action and rule.count == stage then
			local nextStage = if stage == maxStage then 1 else stage + 1
			return rule.into, nextStage
		end
	end

	return nil, nil
end

function InputResolver.EvaluateCancel(
	activeMoveDef: MoveDef,
	activePhase: string,
	phaseStartTime: number,
	now: number,
	incomingAction: string,
	didHit: boolean?
): (boolean, string?)
	local rules = activeMoveDef.cancelRules
	if not rules then
		return false, nil
	end

	local matched = false
	for _, rule in rules do
		if rule.from == activePhase and rule.to == incomingAction then
			matched = true
			local elapsed = now - phaseStartTime
			local minDelay = rule.minDelay or 0
			if rule.requiresHit and not didHit then
				continue
			end
			if elapsed < minDelay then
				continue
			end
			if rule.window <= 0 or elapsed <= rule.window then
				return true, nil
			end
		end
	end

	if matched then
		return false, "CancelWindowClosed"
	end
	return false, nil
end

function InputResolver.ResolveChargeRatio(startedAt: number, releasedAt: number, threshold: number): number
	if threshold <= 0 then
		return 1
	end
	return math.clamp((releasedAt - startedAt) / threshold, 0, 1)
end

return InputResolver
