--!strict

--	Pure dash math shared by the client DashController (prediction + steering)
--	and the server (variant resolution + validation bounds).
--

local DashDefs = require(script.Parent.DashDefs)

local DashMath = {}

-- Resolves input-space move intent to a direction key. Nil or near-zero
-- input is a Forward dash.
function DashMath.ResolveDirection(moveInput: Vector2?): string
	if not moveInput or moveInput.Magnitude < 0.1 then
		return "Forward"
	end
	local angleDeg = math.deg(math.atan2(moveInput.X, moveInput.Y))
	local split = DashDefs.ForwardSplitDeg
	if math.abs(angleDeg) <= split then
		return "Forward"
	end
	if math.abs(angleDeg) >= 180 - split then
		return "Back"
	end
	return "Side"
end

-- Resolves input-space move intent to a dash variant for the given semantic
-- action (defaults to "Dodge"). The action selects the variant family in
-- DashDefs.Actions; the direction cones are identical for every dash action.
function DashMath.ResolveVariant(moveInput: Vector2?, action: string?): string
	local family = DashDefs.Actions[action or "Dodge"]
	return family[DashMath.ResolveDirection(moveInput)]
end

-- The input-space direction stored for the session; zero input is forward.
function DashMath.LocalDirection(moveInput: Vector2?): Vector2
	if not moveInput or moveInput.Magnitude < 0.1 then
		return Vector2.new(0, 1)
	end
	return moveInput.Unit
end

-- Projects a local (input-space) direction into the world using a planar
-- camera/character basis. direction = right * localX + forward * localY.
function DashMath.WorldDirection(localDir: Vector2, forward: Vector3, right: Vector3): Vector3
	local world = right * localDir.X + forward * localDir.Y
	local flat = Vector3.new(world.X, 0, world.Z)
	if flat.Magnitude < 1e-4 then
		return forward
	end
	return flat.Unit
end

-- Rotates `current` toward `desired` in the horizontal plane, clamped to
-- maxTurnRateDeg degrees per second. Both inputs must be horizontal unit
-- vectors; the result is a horizontal unit vector.
function DashMath.SteerToward(current: Vector3, desired: Vector3, maxTurnRateDeg: number, dt: number): Vector3
	local c = current:Cross(desired)
	local d = math.clamp(current:Dot(desired), -1, 1)
	local angle = math.atan2(c.Y, d)
	local maxTurn = math.rad(maxTurnRateDeg) * dt
	local step = math.clamp(angle, -maxTurn, maxTurn)
	local rotated = CFrame.fromAxisAngle(Vector3.yAxis, step) * current
	return Vector3.new(rotated.X, 0, rotated.Z).Unit
end

-- Maximum allowed horizontal displacement for a dash after `elapsed` seconds
-- (drive duration plus decel travel and slack).
function DashMath.MaxDisplacement(
	speed: number,
	duration: number,
	elapsed: number,
	slackRatio: number,
	slackStuds: number
): number
	local driven = math.min(elapsed, duration + DashDefs.DecelSeconds) * speed
	return driven * slackRatio + slackStuds
end

-- Linear decel ramp: 1 at session end, 0 at elapsed == decelSeconds.
function DashMath.DecelScale(elapsed: number, decelSeconds: number): number
	if decelSeconds <= 0 then
		return 0
	end
	return math.clamp(1 - elapsed / decelSeconds, 0, 1)
end

-- Maximum allowed horizontal displacement between two consecutive validation
-- samples `stepDt` seconds apart at dash `speed`. Catches a mid-dash teleport
-- that total displacement from the start position would miss.
function DashMath.StepAllowed(speed: number, stepDt: number, slackRatio: number, slackStuds: number): number
	return math.max(stepDt, 0) * speed * slackRatio + slackStuds
end

-- Whether a travel step direction stays within the steering cone the variant
-- allows: the declared initial direction may bend at most
-- maxTurnRateDeg * elapsed (+ slackDeg) from session start. Both directions
-- are projected to the horizontal plane; a near-zero step carries no heading
-- information and always passes.
function DashMath.WithinTurnBudget(
	initialDir: Vector3,
	stepDir: Vector3,
	elapsed: number,
	maxTurnRateDeg: number,
	slackDeg: number
): boolean
	local i = Vector3.new(initialDir.X, 0, initialDir.Z)
	local s = Vector3.new(stepDir.X, 0, stepDir.Z)
	if i.Magnitude < 1e-4 or s.Magnitude < 1e-4 then
		return true
	end
	local cosA = math.clamp(i.Unit:Dot(s.Unit), -1, 1)
	local angleDeg = math.deg(math.acos(cosA))
	return angleDeg <= maxTurnRateDeg * math.max(elapsed, 0) + slackDeg
end

-- Removes the tracked dash contribution from the current velocity so ending
-- a predicted session does not zero unrelated legitimate motion (knockback
-- applied mid-dash). Per horizontal axis: when current and applied share a
-- sign the dash part is removed toward zero without flipping direction; an
-- opposing residual is unrelated momentum and is kept as-is.
function DashMath.RemoveContribution(current: Vector3, applied: Vector3): Vector3
	local function axis(c: number, a: number): number
		if a == 0 or c == 0 then
			return c
		end
		if (c > 0) == (a > 0) then
			local residual = c - a
			if (residual > 0) ~= (c > 0) then
				return 0
			end
			return residual
		end
		return c
	end
	return Vector3.new(axis(current.X, applied.X), current.Y, axis(current.Z, applied.Z))
end

export type PredictInput = {
	actionState: string?,
	stunned: boolean,
	ragdolled: boolean,
	blockstun: boolean,
	airborne: boolean,
	airDashesUsed: number,
	now: number,
	groupReadyAt: number,
	variantReadyAt: number,
	hasActiveSession: boolean,
}

-- Mirrors the server-side legality checks the client has enough replicated
-- state to evaluate, so prediction only runs for requests that can execute
-- right now. Idle always predicts; Blocking predicts because Block has an
-- unconditional Active→Dodge cancel rule. Every other action state needs
-- server-owned phase/hit information, so those requests are sent but only
-- start physically on an Accepted verdict.
function DashMath.CanPredict(input: PredictInput): (boolean, string?)
	if input.hasActiveSession then
		return false, "Busy"
	end
	if input.actionState ~= "Idle" and input.actionState ~= "Blocking" then
		return false, "WrongState"
	end
	if input.stunned or input.ragdolled then
		return false, "Stunned"
	end
	if input.blockstun then
		return false, "Blockstun"
	end
	if input.now < input.groupReadyAt or input.now < input.variantReadyAt then
		return false, "Cooldown"
	end
	if input.airborne and input.airDashesUsed >= DashDefs.MaxAirDashes then
		return false, "AirDashExhausted"
	end
	return true, nil
end

table.freeze(DashMath)

return DashMath
