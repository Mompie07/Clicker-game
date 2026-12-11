--!strict

--	Shared dash tuning. Pure constants; no services.
--	The client drives dash movement (planar LinearVelocity re-derived from the
--	camera control yaw each frame); the server authorizes, times, and validates.
--	maxTurnRateDeg caps how fast steering can bend the path.
--	startup is the per-variant windup: the move's Startup phase and the
--	predicted session hold the root horizontally still for that long before
--	the dash drives.
--

export type DashVariantDef = {
	speed: number,
	duration: number,
	startup: number,
	invulnWindow: number,
	maxTurnRateDeg: number,
	cooldown: number,
	moveId: string,
}

local DashDefs = {
	Variants = {
		Forward = {
			speed = 70,
			duration = 0.23,
			startup = 0.07,
			invulnWindow = 0,
			maxTurnRateDeg = 360,
			cooldown = 0.8,
			moveId = "Dash_Forward",
		},
		Side = {
			speed = 65,
			duration = 0.20,
			startup = 0.07,
			invulnWindow = 0.15,
			maxTurnRateDeg = 540,
			cooldown = 0.7,
			moveId = "Dash_Side",
		},
		Back = {
			speed = 60,
			duration = 0.17,
			startup = 0.07,
			invulnWindow = 0.12,
			maxTurnRateDeg = 180,
			cooldown = 0.8,
			moveId = "Dash_Back",
		},
		LongForward = {
			speed = 40,
			duration = 0.75,
			startup = 0.07,
			invulnWindow = 0,
			maxTurnRateDeg = 360,
			cooldown = 2.0,
			moveId = "LongDash_Forward",
		},
		LongSide = {
			speed = 38,
			duration = 0.7,
			startup = 0.07,
			invulnWindow = 0.15,
			maxTurnRateDeg = 540,
			cooldown = 1.9,
			moveId = "LongDash_Side",
		},
		LongBack = {
			speed = 36,
			duration = 0.65,
			startup = 0.07,
			invulnWindow = 0.12,
			maxTurnRateDeg = 180,
			cooldown = 2.0,
			moveId = "LongDash_Back",
		},
	} :: { [string]: DashVariantDef },

	-- Semantic action -> variant chosen for each input-space direction.
	-- Dodge and LongDash share the same pipeline; the action picks the family.
	Actions = {
		Dodge = { Forward = "Forward", Side = "Side", Back = "Back" },
		LongDash = { Forward = "LongForward", Side = "LongSide", Back = "LongBack" },
	} :: { [string]: { [string]: string } },

	GroupKey = "DashGroup",
	GroupCooldown = 0.35,
	DecelSeconds = 0.08,
	MaxAirDashes = 1,

	-- Input-space variant split: angle from +Y (forward) under ForwardSplitDeg
	-- is Forward, over 180 - ForwardSplitDeg is Back, else Side.
	ForwardSplitDeg = 45,

	Recovery = 0.12,

	ValidationSlackRatio = 1.25,
	ValidationSlackStuds = 4,
	ValidationSampleInterval = 0.1,
	ViolationAnomalyScore = 4,
	-- Per-sample step bound: displacement between consecutive validation
	-- samples beyond speed*dt*slackRatio + this is a violation, so a mid-dash
	-- teleport out and back cannot hide inside the total displacement bound.
	StepSlackStuds = 2,
	-- Steering cone: the travel direction may deviate from the session's
	-- declared initial direction by at most maxTurnRateDeg*elapsed + this.
	SteeringSlackDeg = 30,
	-- Per-sample steering evidence floor: a validation step shorter than
	-- this carries no reliable heading — replication/physics jitter on a
	-- near-stationary dasher points anywhere — so it can never trip the
	-- steering cone (the step and displacement bounds still apply).
	SteeringMinStepStuds = 1,

	MaxForce = 100000,
}

function DashDefs.IsDashAction(action: string?): boolean
	return action ~= nil and DashDefs.Actions[action] ~= nil
end

table.freeze(DashDefs)
for _, v in pairs(DashDefs.Variants) do
	table.freeze(v)
end
for _, v in pairs(DashDefs.Actions) do
	table.freeze(v)
end

return DashDefs
