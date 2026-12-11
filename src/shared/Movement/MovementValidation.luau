--!strict

--	Pure movement-plausibility scoring used by MovementValidationService.
--	No services, no instances — every input is explicit so specs can drive it.
--	One evaluation produces an anomaly delta plus a flag for displacement that
--	is impossible even under the most generous bound (an immediate correction
--	trigger). Scoring normalizes against a floored expected speed so a zero
--	expected speed (rooted / blocks modifier with no exemption) yields finite
--	bounded scores instead of division-by-zero infinity.

local MovementDefs = require(script.Parent.MovementDefs)

local MovementValidation = {}

export type EvalInput = {
	-- Expected max horizontal speed this window (base + exemptions + platform
	-- carry). May be zero when the combatant is rooted with no exemption.
	expected: number,
	-- Current measured horizontal speed.
	actualSpeed: number,
	-- Horizontal displacement over the sampling window.
	displacement: number,
	-- Window length in seconds.
	timeDelta: number,
}

export type EvalResult = {
	-- Anomaly score accrued this evaluation (always finite, >= 0).
	anomaly: number,
	-- Displacement exceeded the impossible bound — immediate correction case.
	impossible: boolean,
	-- Average horizontal speed over the window (diagnostic).
	avgSpeed: number,
	-- The speed scored against (post-floor), for diagnostics.
	expected: number,
}

local function horizontalMagnitude(v: Vector3): number
	return Vector3.new(v.X, 0, v.Z).Magnitude
end

local function finiteNonNegative(v: number): number
	return if v == v and math.abs(v) ~= math.huge then math.max(v, 0) else 0
end

function MovementValidation.Evaluate(input: EvalInput): EvalResult
	-- `expected` is the bound: NaN/negative/inf collapses to zero (strictest).
	-- `actualSpeed`/`displacement` are observations: NaN collapses to zero,
	-- but inf stays — an infinite observation is an anomaly, not missing data.
	local expected = finiteNonNegative(input.expected)
	local actualSpeed = if input.actualSpeed == input.actualSpeed then input.actualSpeed else 0
	local scoringExpected = math.max(expected, MovementDefs.ZeroSpeedEpsilon)
	local displacement = if input.displacement == input.displacement then math.max(input.displacement, 0) else 0
	local timeDelta = if input.timeDelta == input.timeDelta then math.max(input.timeDelta, 0.001) else 0.001
	local avgSpeed = displacement / timeDelta

	local anomaly = 0
	local impossible = false

	local displacementLimit = expected * timeDelta + MovementDefs.ImpossibleDisplacementThreshold
	if displacement > displacementLimit then
		impossible = true
		anomaly += (displacement - displacementLimit) / MovementDefs.ImpossibleDisplacementThreshold
	end

	-- Short windows (right after an exemption rebase) are dominated by
	-- replication and decel noise, so sustained-speed scoring is skipped.
	if timeDelta >= MovementDefs.MinSustainedWindowSeconds then
		local sustainedLimit = scoringExpected * MovementDefs.SustainedSpeedThreshold
		if avgSpeed > sustainedLimit and actualSpeed > expected + MovementDefs.ValidationSpeedTolerance then
			anomaly += (avgSpeed - sustainedLimit) / scoringExpected
		end
	end

	return {
		anomaly = anomaly,
		impossible = impossible,
		avgSpeed = avgSpeed,
		expected = expected,
	}
end

export type AnchorInput = {
	now: number,
	-- Seconds since the last evaluation ran for this combatant. A gap past
	-- EvalStallSeconds is a heartbeat stall — no evaluation could have run,
	-- so the step is unverifiable lag rather than a contested freeze.
	dtSinceEval: number,
	-- The last-validated sample this step is judged against.
	trustedT: number,
	trustedPos: Vector3,
	-- Current observed position.
	currentPos: Vector3,
	-- Expected max horizontal speed this window (base + exemptions + carry).
	expected: number,
	-- Result flags from Evaluate for the same sample.
	evalImpossible: boolean,
	evalAnomaly: number,
	-- When the last corrective teleport fired (0 if never).
	lastCorrectionAt: number,
	-- When the anchor first observed an implausible step (nil if none).
	frozenSince: number?,
}

export type AnchorResult = {
	-- The trusted sample may advance to currentPos.
	promote: boolean,
	-- New frozen-anchor timestamp (nil clears the freeze).
	frozenSince: number?,
	-- Immediate correction trigger (impossible step or stale frozen gap).
	impossible: boolean,
	-- A correction is still settling — observed position is contested.
	correcting: boolean,
	plausibleStep: boolean,
	-- The step followed a heartbeat stall and re-anchored on implied speed.
	stallReanchor: boolean,
	stepDt: number,
	stepDisplacement: number,
	stepLimit: number,
}

-- Judges the step from the last-validated sample to the current position:
-- whether the trusted anchor may follow (promote), whether the step is
-- frozen (implausible but not yet a violation), and whether the sample is
-- impossible outright (correction trigger). A plausible step requires both
-- an implied speed inside the sustained bound AND an absolute gap under the
-- lag-grace cap, so a parked exploit position can never decay into
-- plausibility. After a heartbeat stall (dtSinceEval > EvalStallSeconds)
-- the step is unverifiable lag: motion still consistent with walking speed
-- re-anchors instead of false-correcting; a gap no duration explains
-- freezes and escalates normally.
function MovementValidation.EvaluateAnchor(input: AnchorInput): AnchorResult
	local expected = finiteNonNegative(input.expected)
	local stepDt = math.clamp(input.now - input.trustedT, 0.001, MovementDefs.TrustedStepSecondsCap)
	local stepDisplacement = horizontalMagnitude(input.currentPos - input.trustedPos)
	local implicitSpeed = stepDisplacement / stepDt
	local plausibleStep = implicitSpeed
			<= expected * MovementDefs.SustainedSpeedThreshold + MovementDefs.ValidationSpeedTolerance
		and stepDisplacement <= expected * MovementDefs.PlausibleStepDtCapSeconds + MovementDefs.PromotionSlackStuds
	local impossibleStepDt = math.min(stepDt, MovementDefs.ImpossibleStepDtCapSeconds)
	local stepLimit = expected * impossibleStepDt + MovementDefs.ImpossibleDisplacementThreshold
	-- A 0 stamp means no correction has fired yet; without the guard a small
	-- `now` would put a never-corrected anchor inside the settle window.
	local correcting = input.lastCorrectionAt > 0
		and input.now - input.lastCorrectionAt < MovementDefs.CorrectionSettleSeconds

	local frozenSince = input.frozenSince
	local stallReanchor = false
	if input.dtSinceEval > MovementDefs.EvalStallSeconds then
		local realDt = math.max(input.now - input.trustedT, 0.001)
		local stallSpeed = stepDisplacement / realDt
		if
			not correcting
			and stallSpeed
				<= expected * MovementDefs.SustainedSpeedThreshold + MovementDefs.ValidationSpeedTolerance
		then
			frozenSince = nil
			stallReanchor = true
		elseif correcting or not plausibleStep then
			frozenSince = frozenSince or input.now
		else
			frozenSince = nil
		end
	else
		if correcting or not plausibleStep then
			frozenSince = frozenSince or input.now
		else
			frozenSince = nil
		end
	end

	local frozenViolation = frozenSince ~= nil and input.now - frozenSince > MovementDefs.FrozenAnchorViolationSeconds
	local impossible = input.evalImpossible or stepDisplacement > stepLimit or frozenViolation
	local promote = not impossible and not correcting and input.evalAnomaly <= 0 and (plausibleStep or stallReanchor)

	return {
		promote = promote,
		frozenSince = frozenSince,
		impossible = impossible,
		correcting = correcting,
		plausibleStep = plausibleStep,
		stallReanchor = stallReanchor,
		stepDt = stepDt,
		stepDisplacement = stepDisplacement,
		stepLimit = stepLimit,
	}
end

table.freeze(MovementValidation)

return MovementValidation
