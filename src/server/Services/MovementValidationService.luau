--!strict

local MovementValidationService = {}
MovementValidationService.Name = "MovementValidationService"
MovementValidationService.Dependencies = {
	"TimeService",
	"PlayerService",
	"CharacterService",
	"MovementService",
	"CombatantService",
	"RagdollService",
	"DashService",
	"SpatialQueryService",
}
MovementValidationService.LifecycleListeners = { "PlayerLeaving" }

local Loader = require(game.ReplicatedStorage.Shared.Framework.Loader)
local Log = require(game.ReplicatedStorage.Shared.Framework.Log)
local MovementDefs = require(game.ReplicatedStorage.Shared.Movement.MovementDefs)
local MovementValidation = require(game.ReplicatedStorage.Shared.Movement.MovementValidation)
local DashDefs = require(game.ReplicatedStorage.Shared.Movement.DashDefs)
local RagdollDefs = require(game.ReplicatedStorage.Shared.Physics.RagdollDefs)
local CombatantModule = require(game.ReplicatedStorage.Shared.Combat.Combatant)

export type Combatant = CombatantModule.Combatant

export type PositionSample = {
	t: number,
	position: Vector3,
}

export type AnomalyRecord = {
	score: number,
	lastUpdate: number,
	warned: boolean,
	gen: number,
}

type History = {
	gen: number,
	samples: { PositionSample },
}

type Exemption = {
	speed: number,
	expiresAt: number,
	gen: number,
}

type TrustedSample = {
	gen: number,
	t: number,
	position: Vector3,
}

-- Every per-id record is generation-scoped: combatant ids collide across
-- respawns by design, so a stale-generation event must never write into or
-- clear the current life's validation state.
local _histories: { [string]: History } = {}
local _anomalyScores: { [string]: AnomalyRecord } = {}
local _nextSample: { [string]: number } = {}
-- Each exemption (dash, impulse, knockback, ragdoll) is honoured for its own
-- window; the active exemption speed is the max of the unexpired entries.
local _exemptions: { [string]: { Exemption } } = {}
-- Peak effective speed, held briefly after a decrease so WalkSpeed
-- replication lag on the client-owned Humanoid is not scored.
local _peakSpeeds: { [string]: { speed: number, heldUntil: number, gen: number } } = {}
-- The authoritative last-validated sample per combatant: only promoted when
-- the step from the previous trusted position is plausible. Correction
-- teleports snap back to this anchor — never to the attacker's own motion.
local _trusted: { [string]: TrustedSample } = {}
local _lastCorrection: { [string]: number } = {}
-- First unscaled time at which the position sat at an implausible step from
-- the anchor. A persistent implausible gap cannot be legitimate movement —
-- smoothed teleport replication produces exactly this — so the freeze
-- escalating past FrozenAnchorViolationSeconds is itself a violation.
local _frozenSince: { [string]: number } = {}
local _correctionCount = 0
-- Read-only copy of the most recent per-frame evaluation inputs per id, for
-- diagnostics (the /mvs debug command) — never feeds back into decisions.
local _lastEval: { [string]: { [string]: any } } = {}
-- Small ring of evals that observed a large step, so a fast promote/correct
-- cycle stays inspectable after the fact.
local _evalEvents: { [string]: { { [string]: any } } } = {}

local TimeService: any
local RagdollService: any
local CombatantService: any
local SpatialQueryService: any
local MovementServiceRef: any
local PlayerServiceRef: any

local function horizontalMagnitude(v: Vector3): number
	return Vector3.new(v.X, 0, v.Z).Magnitude
end

local function recordPosition(combatant: Combatant, now: number)
	local root = combatant.root
	if not root then
		return
	end

	local id = combatant.id
	local nextTime = _nextSample[id] or 0
	if now < nextTime then
		return
	end

	local history = _histories[id]
	if not history or history.gen ~= combatant.generation then
		local fresh: History = { gen = combatant.generation, samples = {} }
		_histories[id] = fresh
		history = fresh
	end

	table.insert(history.samples, { t = now, position = root.Position })

	local cutoff = now - MovementDefs.PositionHistoryWindowSeconds
	while #history.samples > 0 and history.samples[1].t < cutoff do
		table.remove(history.samples, 1)
	end

	_nextSample[id] = now + MovementDefs.PositionHistorySampleInterval
end

local function displacementOverWindow(combatant: Combatant, now: number): (number, number)
	local history = _histories[combatant.id]
	if not history or history.gen ~= combatant.generation or #history.samples == 0 then
		return 0, 0
	end

	local root = combatant.root
	if not root then
		return 0, 0
	end

	local windowStart = now - MovementDefs.PositionHistoryWindowSeconds
	local oldest: PositionSample = history.samples[#history.samples]
	for _, sample in ipairs(history.samples) do
		if sample.t >= windowStart then
			oldest = sample
			break
		end
	end

	local delta = root.Position - oldest.position
	local timeDelta = math.max(0.001, now - oldest.t)
	return horizontalMagnitude(delta), timeDelta
end

-- Re-anchors the displacement window and the last-validated sample at the
-- combatant's current position so exempted motion (dashes, impulses,
-- knockback, ragdoll) and server-side corrections do not keep scoring after
-- their exemption expires.
local function rebaseHistory(combatant: Combatant, now: number)
	local root = combatant.root
	if not root then
		return
	end
	_histories[combatant.id] = { gen = combatant.generation, samples = { { t = now, position = root.Position } } }
	_trusted[combatant.id] = { gen = combatant.generation, t = now, position = root.Position }
	-- A correction/rebase installs a fresh anchor, so the frozen-anchor window
	-- restarts too: otherwise a freeze that outlived CorrectionSettleSeconds
	-- is re-armed by `correcting` every eval and the violation can never clear
	-- (permanent correction loop until the combatant leaves or respawns).
	_frozenSince[combatant.id] = nil
end

local function getExemptionSpeed(combatantId: string, gen: number, now: number): number
	local list = _exemptions[combatantId]
	if not list then
		return 0
	end
	local best = 0
	for i = #list, 1, -1 do
		-- Stale-generation entries are dropped alongside expired ones.
		if now >= list[i].expiresAt or list[i].gen ~= gen then
			table.remove(list, i)
		else
			best = math.max(best, list[i].speed)
		end
	end
	if #list == 0 then
		_exemptions[combatantId] = nil
	end
	return best
end

local function setExemption(combatant: Combatant, speed: number, expiresAt: number)
	local list = _exemptions[combatant.id]
	if not list then
		list = {}
		_exemptions[combatant.id] = list
	end
	table.insert(list, { speed = speed, expiresAt = expiresAt, gen = combatant.generation })
	while #list > 8 do
		table.remove(list, 1)
	end
end

local function resolveExpectedBase(combatantId: string, gen: number, base: number, now: number): number
	local peak = _peakSpeeds[combatantId]
	if not peak or peak.gen ~= gen or base >= peak.speed or now >= peak.heldUntil then
		_peakSpeeds[combatantId] = { speed = base, heldUntil = now + MovementDefs.SpeedDecreaseGraceSeconds, gen = gen }
		return base
	end
	return peak.speed
end

-- A moving platform under the character legitimately carries it: measure the
-- floor part's real velocity and add it to the expected bound so carried
-- motion is never scored as cheating.
local function measurePlatformCarry(combatant: Combatant, root: BasePart): number
	local model = combatant.model
	if not model then
		return 0
	end
	local result = SpatialQueryService:Raycast(
		root.Position,
		Vector3.new(0, -MovementDefs.PlatformRaycastDepth, 0),
		{ exclude = { model } }
	)
	if not result then
		return 0
	end
	local velocity = result.Instance.AssemblyLinearVelocity
	local carry = horizontalMagnitude(velocity)
	if carry < MovementDefs.PlatformSpeedEpsilon then
		return 0
	end
	return carry
end

local function evaluatePlayer(player: Player, now: number, _deltaTime: number)
	-- Canonical registration only: a manufactured combatant could resolve a
	-- replaced character's stale identity.
	local combatant = CombatantService:GetByPlayer(player)
	if not combatant or not CombatantModule.isAlive(combatant) then
		return
	end

	local root = combatant.root
	if not root then
		return
	end

	local id = combatant.id
	local gen = combatant.generation

	recordPosition(combatant, now)

	local baseExpected = resolveExpectedBase(id, gen, MovementServiceRef:GetExpectedMaxVelocity(player), now)
	local actual = MovementServiceRef:GetCurrentHorizontalVelocity(player)
	local exempt = getExemptionSpeed(id, gen, now)
	local platformCarry = measurePlatformCarry(combatant, root)
	local expected = math.max(baseExpected, exempt) + platformCarry

	local displacement, timeDelta = displacementOverWindow(combatant, now)

	local eval = MovementValidation.Evaluate({
		expected = expected,
		actualSpeed = actual,
		displacement = displacement,
		timeDelta = timeDelta,
	})

	-- The last-validated sample is promoted only when the step from it is
	-- plausible under the same impossible-displacement bound; a teleport or
	-- fling leaves the anchor at the last good position so correction has a
	-- trusted target.
	local trusted = _trusted[id]
	if not trusted or trusted.gen ~= gen then
		local fresh: TrustedSample = { gen = gen, t = now, position = root.Position }
		_trusted[id] = fresh
		trusted = fresh
	end
	-- A heartbeat gap past EvalStallSeconds is a stall, not a contested
	-- freeze: no evaluation could have run during it, so motion still
	-- consistent with walking speed re-anchors rather than false-correcting.
	local lastEval = _lastEval[id]
	local anchor = MovementValidation.EvaluateAnchor({
		now = now,
		dtSinceEval = if lastEval then now - lastEval.t else 0,
		trustedT = trusted.t,
		trustedPos = trusted.position,
		currentPos = root.Position,
		expected = expected,
		evalImpossible = eval.impossible,
		evalAnomaly = eval.anomaly,
		lastCorrectionAt = _lastCorrection[id] or 0,
		frozenSince = _frozenSince[id],
	})
	local stepDisplacement = anchor.stepDisplacement
	local impossible = anchor.impossible
	if anchor.frozenSince then
		_frozenSince[id] = anchor.frozenSince
	else
		_frozenSince[id] = nil
	end
	if anchor.promote then
		trusted.t = now
		trusted.position = root.Position
	end

	local evalSnapshot = {
		t = now,
		gen = gen,
		expected = expected,
		baseExpected = baseExpected,
		exempt = exempt,
		platformCarry = platformCarry,
		displacement = displacement,
		timeDelta = timeDelta,
		avgSpeed = eval.avgSpeed,
		stepDt = anchor.stepDt,
		stepDisplacement = stepDisplacement,
		stepLimit = anchor.stepLimit,
		evalImpossible = eval.impossible,
		impossible = impossible,
		correcting = anchor.correcting,
	}
	_lastEval[id] = evalSnapshot
	if stepDisplacement > 8 then
		local events = _evalEvents[id]
		if not events then
			events = {}
			_evalEvents[id] = events
		end
		table.insert(events, evalSnapshot)
		while #events > 8 do
			table.remove(events, 1)
		end
	end

	local record: AnomalyRecord? = _anomalyScores[id]
	if record and record.gen ~= gen then
		record = nil
	end
	if record then
		local elapsed = now - record.lastUpdate
		record.lastUpdate = now
		record.score = math.max(0, record.score - elapsed * MovementDefs.AnomalyScoreDecayPerSecond)
	end

	if eval.anomaly > 0 then
		local target: AnomalyRecord = record or { score = 0, lastUpdate = now, warned = false, gen = gen }
		_anomalyScores[id] = target
		target.score += eval.anomaly
		record = target
	end

	-- Narrow enforcement: impossible displacement, or a sustained breach past
	-- the anomaly threshold, snaps the root back to the last-validated sample
	-- through the single authorized teleport path. Score resets after a
	-- correction so decay and recovery remain possible.
	local breached = record ~= nil and record.score > MovementDefs.AnomalyScoreThreshold
	if (impossible or breached) and now - (_lastCorrection[id] or 0) >= MovementDefs.MinCorrectionIntervalSeconds then
		_lastCorrection[id] = now
		_correctionCount += 1
		local scoreAtCorrection = if record then record.score else 0
		MovementServiceRef:Teleport(
			combatant,
			CFrame.new(trusted.position) * root.CFrame.Rotation,
			"movementCorrection",
			{ zeroHorizontalVelocity = true }
		)
		if record then
			record.score = 0
			record.warned = false
		end
		Log.Warn("MovementValidation", "correction", {
			player = player.Name,
			score = scoreAtCorrection,
			displacement = displacement,
			stepDisplacement = stepDisplacement,
			avgSpeed = eval.avgSpeed,
			expected = expected,
			impossible = impossible,
		})
		return
	end

	if not record then
		return
	end

	-- Rising-edge warn: one log per anomaly episode. The flag re-arms once the
	-- decayed score falls well below the threshold.
	if record.score > MovementDefs.AnomalyScoreThreshold then
		if not record.warned then
			record.warned = true
			Log.Warn("MovementValidation", "anomaly", {
				player = player.Name,
				score = record.score,
				displacement = displacement,
				timeDelta = timeDelta,
				avgSpeed = eval.avgSpeed,
				expected = expected,
			})
		end
	elseif record.score < MovementDefs.AnomalyScoreThreshold * 0.5 then
		record.warned = false
	end
end

function MovementValidationService:OnInit()
	CombatantService = Loader.GetService("CombatantService") :: any
	TimeService = Loader.GetService("TimeService") :: any
	MovementServiceRef = Loader.GetService("MovementService") :: any
	PlayerServiceRef = Loader.GetService("PlayerService") :: any
	RagdollService = Loader.GetService("RagdollService") :: any
	SpatialQueryService = Loader.GetService("SpatialQueryService") :: any

	local function clear(id: string)
		_histories[id] = nil
		_anomalyScores[id] = nil
		_nextSample[id] = nil
		_exemptions[id] = nil
		_peakSpeeds[id] = nil
		_trusted[id] = nil
		_lastCorrection[id] = nil
		_frozenSince[id] = nil
		_lastEval[id] = nil
		_evalEvents[id] = nil
	end

	Loader.ConnectLifecycle("PlayerLeaving", function(player: Player)
		-- The player's combatant may already be deregistered by the time this
		-- listener runs; resolve the canonical id directly.
		clear(CombatantService:GetPlayerCombatantId(player))
	end)

	CombatantService.CombatantRemoved:Connect(function(combatant: Combatant)
		clear(combatant.id)
	end)

	MovementServiceRef.ImpulseApplied:Connect(function(combatant: Combatant, speed: number, duration: number)
		local now = TimeService:GetUnscaled()
		local expiresAt = now + duration + MovementDefs.DodgeExemptionWindowSeconds
		setExemption(combatant, speed, expiresAt)
		rebaseHistory(combatant, now)
	end)

	MovementServiceRef.KnockbackApplied:Connect(function(combatant: Combatant, velocity: Vector3)
		local now = TimeService:GetUnscaled()
		local expiresAt = now + MovementDefs.KnockbackExemptionWindowSeconds
		local speed = velocity.Magnitude
		setExemption(combatant, speed, expiresAt)
		rebaseHistory(combatant, now)
	end)

	MovementServiceRef.Teleported:Connect(function(combatant: Combatant, _reason: string?)
		local now = TimeService:GetUnscaled()
		-- Authorized reposition: drop the stale window so the jump is never
		-- scored as displacement.
		rebaseHistory(combatant, now)
	end)

	-- The ragdoll exemption rides at the actual applied launch speed plus a
	-- tumble allowance — not the worst-case force clamp — so the window is
	-- never an unlimited permission to teleport.
	RagdollService.RagdollStarted:Connect(function(combatant: any, tier: string, duration: number, launchSpeed: number?)
		-- Partial is articulation-only: the character keeps normal locomotion
		-- and must stay fully validated (any knockback is exempted separately
		-- via KnockbackApplied).
		if tier == "Partial" then
			return
		end
		local now = TimeService:GetUnscaled()
		local expiresAt = now + duration + RagdollDefs.RagdollExemptionPaddingSeconds
		setExemption(combatant, (launchSpeed or 0) + MovementDefs.RagdollTumbleAllowance, expiresAt)
		rebaseHistory(combatant, now)
	end)

	RagdollService.RagdollExtended:Connect(
		function(combatant: any, tier: string, remaining: number, launchSpeed: number?)
			if tier == "Partial" then
				return
			end
			local now = TimeService:GetUnscaled()
			local expiresAt = now + remaining + RagdollDefs.RagdollExemptionPaddingSeconds
			setExemption(combatant, (launchSpeed or 0) + MovementDefs.RagdollTumbleAllowance, expiresAt)
			rebaseHistory(combatant, now)
		end
	)

	local DashService = Loader.GetService("DashService") :: any
	DashService.DashStarted:Connect(function(combatant: Combatant, variant: string, speed: number, duration: number)
		local now = TimeService:GetUnscaled()
		local expiresAt = now + duration + MovementDefs.DodgeExemptionWindowSeconds
		setExemption(combatant, speed, expiresAt)
		rebaseHistory(combatant, now)
		Log.Debug("MovementValidation", "dash exemption", { id = combatant.id, variant = variant })
	end)
	DashService.DashViolated:Connect(function(combatant: Combatant, variant: string, disp: number, allowed: number)
		local now = TimeService:GetUnscaled()
		-- The root was just snapped back to lastValidPos; drop the stale window
		-- so the correction itself is not scored as displacement.
		rebaseHistory(combatant, now)
		local record = _anomalyScores[combatant.id]
		if not record or record.gen ~= combatant.generation then
			local fresh: AnomalyRecord = { score = 0, lastUpdate = now, warned = false, gen = combatant.generation }
			_anomalyScores[combatant.id] = fresh
			record = fresh
		end
		record.score += DashDefs.ViolationAnomalyScore
		record.lastUpdate = now
		Log.Warn("MovementValidation", "dash correction", {
			id = combatant.id,
			variant = variant,
			displacement = disp,
			allowed = allowed,
		})
	end)

	TimeService.Heartbeat:Connect(function(_scaledDt: number, _rawDt: number)
		local now = TimeService:GetUnscaled()
		for _, player in ipairs(PlayerServiceRef:GetReadyPlayers()) do
			local ok, err = pcall(function()
				evaluatePlayer(player, now, _rawDt)
			end)
			if not ok then
				Log.Warn("MovementValidation", "evaluation error", { player = player.Name, err = err })
			end
		end
	end)
end

function MovementValidationService:OnStart()
	-- Validation begins automatically via the heartbeat.
end

function MovementValidationService:GetExemptionSpeed(combatant: any): number
	if not combatant or not combatant.id then
		return 0
	end
	return getExemptionSpeed(combatant.id, combatant.generation or 0, TimeService:GetUnscaled())
end

-- Effective expected base speed after the peak-hold grace: increases apply
-- immediately; decreases hold the previous peak for SpeedDecreaseGraceSeconds.
function MovementValidationService:ResolveExpectedSpeed(combatant: any, baseExpected: number): number
	if not combatant or not combatant.id then
		return baseExpected
	end
	return resolveExpectedBase(combatant.id, combatant.generation or 0, baseExpected, TimeService:GetUnscaled())
end

-- Read-only anomaly score for diagnostics/specs (0 for unknown combatants).
function MovementValidationService:GetAnomalyScore(combatant: any): number
	if not combatant or not combatant.id then
		return 0
	end
	local record = _anomalyScores[combatant.id]
	if not record or record.gen ~= (combatant.generation or 0) then
		return 0
	end
	return record.score
end

-- Read-only copy of the last-validated sample for diagnostics/specs.
function MovementValidationService:GetLastTrusted(combatant: any): { t: number, position: Vector3 }?
	if not combatant or not combatant.id then
		return nil
	end
	local trusted = _trusted[combatant.id]
	if not trusted or trusted.gen ~= (combatant.generation or 0) then
		return nil
	end
	return { t = trusted.t, position = trusted.position }
end

-- Read-only copy of the most recent evaluation inputs for diagnostics/specs.
function MovementValidationService:GetLastEval(combatant: any): { [string]: any }?
	if not combatant or not combatant.id then
		return nil
	end
	return _lastEval[combatant.id]
end

-- Read-only ring of recent large-step evaluations for diagnostics/specs.
function MovementValidationService:GetEvalEvents(combatant: any): { { [string]: any } }
	if not combatant or not combatant.id then
		return {}
	end
	return _evalEvents[combatant.id] or {}
end

-- Read-only snapshot for operational diagnostics.
function MovementValidationService:GetDiagnostics(): { [string]: number }
	local histories = 0
	for _ in pairs(_histories) do
		histories += 1
	end
	local anomalyRecords = 0
	for _ in pairs(_anomalyScores) do
		anomalyRecords += 1
	end
	local exemptionEntries = 0
	for _, list in pairs(_exemptions) do
		exemptionEntries += #list
	end
	return {
		trackedHistories = histories,
		anomalyRecords = anomalyRecords,
		exemptionEntries = exemptionEntries,
		corrections = _correctionCount,
	}
end

return MovementValidationService
