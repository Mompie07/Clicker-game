--!strict

export type MovementDef = {
	BaseMoveSpeed: number,
	BaseJumpHeight: number,
	BaseJumpPower: number,
	BaseMaxSlopeAngle: number,
	MaxEffectiveMoveSpeed: number,
	MaxEffectiveJumpHeight: number,
	MaxEffectiveJumpPower: number,
	ValidationSpeedTolerance: number,
	DodgeExemptionWindowSeconds: number,
	KnockbackExemptionWindowSeconds: number,
	PositionHistorySampleInterval: number,
	PositionHistoryWindowSeconds: number,
	ImpossibleDisplacementThreshold: number,
	PromotionSlackStuds: number,
	PlausibleStepDtCapSeconds: number,
	ImpossibleStepDtCapSeconds: number,
	FrozenAnchorViolationSeconds: number,
	SustainedSpeedThreshold: number,
	AnomalyScoreThreshold: number,
	AnomalyScoreDecayPerSecond: number,
	SpeedDecreaseGraceSeconds: number,
	MinSustainedWindowSeconds: number,
	ZeroSpeedEpsilon: number,
	PlatformRaycastDepth: number,
	PlatformSpeedEpsilon: number,
	MinCorrectionIntervalSeconds: number,
	TrustedStepSecondsCap: number,
	CorrectionSettleSeconds: number,
	EvalStallSeconds: number,
	RagdollTumbleAllowance: number,
}

local MovementDefs: MovementDef = {
	BaseMoveSpeed = 16,
	BaseJumpHeight = 7.2,
	BaseJumpPower = 50,
	BaseMaxSlopeAngle = 89,
	MaxEffectiveMoveSpeed = 32,
	MaxEffectiveJumpHeight = 10,
	MaxEffectiveJumpPower = 70,
	ValidationSpeedTolerance = 2.0,
	DodgeExemptionWindowSeconds = 0.25,
	KnockbackExemptionWindowSeconds = 0.5,
	PositionHistorySampleInterval = 0.1,
	PositionHistoryWindowSeconds = 1.5,
	-- Flat distance from the trusted anchor (plus a capped lag grace) that is
	-- treated as a teleport and corrected. Chosen well above any plausible
	-- single-update movement.
	ImpossibleDisplacementThreshold = 24,
	-- Extra jitter slack on the plausible-step bound used to promote the
	-- trusted anchor. The anchor may only follow movement that is actually
	-- plausible; larger observed steps freeze it rather than letting it chase
	-- teleports (which replicate as server-smoothed small steps).
	PromotionSlackStuds = 6,
	-- Cap on the lag-grace term inside the plausible-step bound. If the bound
	-- grew with the full staleness of a frozen anchor, a parked exploit
	-- position would simply wait out the cap and ratify itself; at this cap
	-- the bound only absorbs sub-second replication bursts.
	PlausibleStepDtCapSeconds = 0.3,
	-- Cap on the lag-grace term inside the impossible-step bound: a frozen
	-- anchor must never ratify a large persistent gap no matter how long it
	-- has sat un-promoted.
	ImpossibleStepDtCapSeconds = 0.5,
	-- How long the observed position may sit at an implausible step from the
	-- anchor before the gap itself is treated as a violation. Teleport writes
	-- replicate as smoothed small steps that individually clear the plausible
	-- bound; only persistence separates them from legitimate fast motion.
	FrozenAnchorViolationSeconds = 1.0,
	SustainedSpeedThreshold = 1.35,
	AnomalyScoreThreshold = 10,
	AnomalyScoreDecayPerSecond = 2,
	-- Holds the previous peak effective speed this long after a decrease so
	-- client WalkSpeed replication lag is never scored as an anomaly.
	SpeedDecreaseGraceSeconds = 0.5,
	-- Displacement windows shorter than this skip sustained-speed scoring;
	-- they are dominated by exemption rebases and replication noise.
	MinSustainedWindowSeconds = 0.3,
	-- Scoring normalization floor: when the expected speed is zero (rooted /
	-- blocks modifier, no exemption) residual motion still scores against a
	-- bounded denominator instead of dividing by zero.
	ZeroSpeedEpsilon = 1,
	-- Downward raycast length used to detect a moving platform under the
	-- character, and the minimum floor-part speed counted as carry.
	PlatformRaycastDepth = 5,
	PlatformSpeedEpsilon = 0.5,
	-- Minimum interval between corrective teleports for one combatant so a
	-- persistent violator is corrected discretely, not every heartbeat.
	MinCorrectionIntervalSeconds = 0.25,
	-- Bound on the plausible-step dt between the last trusted sample and the
	-- current position. Without a cap, a stale anchor accepts arbitrarily
	-- large jumps ("it could have walked that far") — including mid-correction
	-- positions — which lets a persistent teleport pollute the anchor itself.
	TrustedStepSecondsCap = 1.0,
	-- While corrective teleports are actively firing, sampled positions are
	-- contest positions (client assertion vs. server snap-back), never
	-- movement truth: promotion of the trusted sample is suppressed until
	-- corrections have been quiet this long.
	CorrectionSettleSeconds = 0.75,
	-- Heartbeat gap beyond which the step since the last evaluation is a
	-- stall, not a contested freeze. During a server hitch no evaluations
	-- ran, so the resulting large step is unverifiable rather than
	-- suspicious: motion still consistent with walking speed re-anchors the
	-- trusted sample instead of producing a false correction.
	EvalStallSeconds = 0.5,
	-- Post-launch residual speed allowed for the whole ragdoll exemption
	-- window. The launch itself is exempted at its real applied magnitude;
	-- this covers tumble/settle motion after the launch decays.
	RagdollTumbleAllowance = 25,
}

local function deepFreeze(t: any)
	table.freeze(t)
	for _, v in pairs(t) do
		if typeof(v) == "table" then
			deepFreeze(v)
		end
	end
end

deepFreeze(MovementDefs)

return MovementDefs
