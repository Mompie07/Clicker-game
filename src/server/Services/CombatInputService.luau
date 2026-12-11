--!strict

local CombatInputService = {}
CombatInputService.Name = "CombatInputService"
CombatInputService.Dependencies = {
	"PlayerService",
	"CharacterService",
	"TimeService",
	"Scheduler",
	"StateService",
	"CombatantService",
	"ActionService",
	"CombatService",
	"DashService",
	"CooldownService",
	"DataService",
	"AuditService",
}
CombatInputService.LifecycleListeners = { "PlayerReady", "PlayerLeaving" }

local RunService = game:GetService("RunService")

local Signal = require(game.ReplicatedStorage.Packages.Signal)
local Trove = require(game.ReplicatedStorage.Packages.Trove)
local Loader = require(game.ReplicatedStorage.Shared.Framework.Loader)
local Net = require(game.ReplicatedStorage.Shared.Framework.Net)
local Sanity = require(game.ReplicatedStorage.Shared.Framework.Sanity)
local Log = require(game.ReplicatedStorage.Shared.Framework.Log)
local ActionDefs = require(game.ReplicatedStorage.Shared.Input.ActionDefs)
local ActionStates = require(game.ReplicatedStorage.Shared.State.ActionStates)
local ActionRunner = require(game.ReplicatedStorage.Shared.Combat.ActionRunner)
local InputProtocol = require(game.ReplicatedStorage.Shared.Combat.InputProtocol)
local InputResolver = require(game.ReplicatedStorage.Shared.Combat.InputResolver)
local InputBuffer = require(game.ReplicatedStorage.Shared.Input.InputBuffer)
local MoveRegistry = require(game.ReplicatedStorage.Shared.Combat.MoveRegistry)
local DashDefs = require(game.ReplicatedStorage.Shared.Movement.DashDefs)
local CombatantModule = require(game.ReplicatedStorage.Shared.Combat.Combatant)

export type Combatant = CombatantModule.Combatant
export type InputResult = InputProtocol.InputResult
export type InputRequest = InputProtocol.InputRequest

local TimeService: any
local Scheduler: any
local StateService: any
local CombatantService: any
local ActionService: any
local CombatService: any
local DashService: any
local CooldownService: any
local DataService: any
local AuditService: any
local PlayerService: any

CombatInputService.InputAccepted = Signal.new()
CombatInputService.InputDenied = Signal.new()
-- Fired for every result produced, including asynchronous outcomes (buffer
-- flush/expiry) that bypass HandleRequest's return value.
CombatInputService.ResultSent = Signal.new()

local _records: { [Player]: InputRecord } = {}

-- Aggregated malformed-request diagnostics per player (real clock: this is
-- anti-abuse accounting, not gameplay timing). A single warn is emitted per
-- interval carrying the suppressed count; every event is audit-recorded.
local _malformed: { [any]: { count: number, suppressed: number, lastWarnAt: number } } = {}
local MALFORMED_WARN_INTERVAL = 5

export type InputRecord = {
	lastSeq: number,
	trove: any,
	held: { [string]: HeldEntry },
	charge: ChargeState?,
	combo: ComboState,
	buffer: InputBuffer.InputBuffer,
	bufferExp: { [number]: any },
	activeMoveId: string?,
	activeMoveDef: any,
	activeMoveHit: boolean,
	activePhase: string?,
	activePhaseStartTime: number?,
	activeChainPoint: any?,
	pendingRelease: { seq: number }?,
}

type HeldEntry = { seq: number, beganAt: number }
type ChargeState = { action: string, seq: number, startedAt: number, direction: Vector3? }
type ComboState = { stage: number, lastAdvanceTime: number, lastMoveId: string? }

local cancelChainPoint: (record: InputRecord) -> ()

local function defaultCombo(): ComboState
	return { stage = 1, lastAdvanceTime = 0, lastMoveId = nil }
end

local function createRecord(): InputRecord
	return {
		lastSeq = 0,
		trove = Trove.new(),
		held = {},
		charge = nil,
		combo = defaultCombo(),
		buffer = InputBuffer.new(InputProtocol.MaxBufferSize),
		bufferExp = {},
		activeMoveId = nil,
		activeMoveDef = nil,
		activeMoveHit = false,
		activePhase = nil,
		activePhaseStartTime = nil,
		activeChainPoint = nil,
		pendingRelease = nil,
	}
end

local function cancelBufferExpiry(record: InputRecord, seq: number)
	local handle = record.bufferExp[seq]
	if handle then
		Scheduler:Cancel(handle)
		record.bufferExp[seq] = nil
	end
end

local function cancelAllBufferExpiries(record: InputRecord)
	for seq in pairs(record.bufferExp) do
		cancelBufferExpiry(record, seq)
	end
end

local function clearRecord(record: InputRecord)
	record.held = {}
	record.charge = nil
	record.combo = defaultCombo()
	cancelAllBufferExpiries(record)
	record.buffer:Clear()
	record.activeMoveId = nil
	record.activeMoveDef = nil
	record.activeMoveHit = false
	record.activePhase = nil
	record.activePhaseStartTime = nil
	-- Cancel, not just clear: a surviving scheduled chain point would mutate
	-- the record of the replacement life when it fires.
	cancelChainPoint(record)
	record.pendingRelease = nil
end

local function getRecord(player: Player): InputRecord?
	return _records[player]
end

local function recordMalformed(player: Player, reason: string)
	local now = os.clock()
	local state = _malformed[player]
	if not state then
		state = { count = 0, suppressed = 0, lastWarnAt = 0 }
		_malformed[player] = state
	end
	state.count += 1
	local name = if typeof(player) == "table" or typeof(player) == "Instance"
		then (player :: any).Name
		else tostring(player)
	AuditService.Record(player, "input", "malformed", { reason = reason, total = state.count })
	if now - state.lastWarnAt >= MALFORMED_WARN_INTERVAL then
		Log.Warn("CombatInputService", "malformed input", {
			player = name,
			reason = reason,
			suppressed = state.suppressed,
		})
		state.suppressed = 0
		state.lastWarnAt = now
	else
		state.suppressed += 1
	end
end

local function sendResult(player: Player, result: InputResult)
	Net.FireClient("CombatInputResult", player, result)
	CombatInputService.ResultSent:Fire(player, result)

	AuditService.Record(player, "input", `{result.verdict} {result.reason or ""}`, {
		seq = result.seq,
		action = result.action,
		moveId = result.moveId,
		comboStage = result.comboStage,
		chargeDuration = result.chargeDuration,
		reason = result.reason,
	})

	Log.Debug("CombatInputService", "result", {
		player = player.Name,
		seq = result.seq,
		action = result.action,
		verdict = result.verdict,
		reason = result.reason,
		moveId = result.moveId,
		comboStage = result.comboStage,
	})
end

local function normalizeDirection(action: string, raw: any): Vector3?
	if not raw then
		return nil
	end
	local def = ActionDefs.Actions[action]
	if not def or not def.directional then
		return nil
	end

	local bounded = Sanity.Vector3WithinMagnitude(raw, 10)
	if bounded.Magnitude == 0 then
		return nil
	end

	local dir = bounded.Unit
	if DashDefs.IsDashAction(action) then
		dir = Vector3.new(dir.X, 0, dir.Z)
		if dir.Magnitude == 0 then
			return nil
		end
		dir = dir.Unit
	end
	return dir
end

local function resolveTechniqueSlot(slot: number, player: Player): string?
	local abilities = DataService:Get(player, "Abilities")
	local equipped = abilities.Equipped or MoveRegistry.DEFAULT_EQUIPPED
	return MoveRegistry.ResolveSlot(slot, equipped)
end

local function resolveActionMoveId(
	action: string,
	record: InputRecord,
	now: number,
	player: Player,
	combatant: Combatant,
	moveInput: Vector2?
): (string?, number?, InputProtocol.DenialReason?)
	if action == "LightAttack" then
		local lastMoveDef = if record.combo.lastMoveId then MoveRegistry.Get(record.combo.lastMoveId) else nil
		local comboRules = if lastMoveDef then lastMoveDef.comboRules else nil
		local moveId, newStage = InputResolver.ResolveComboMove(
			action,
			record.combo,
			now,
			ActionDefs.Actions.LightAttack.comboWindow :: number,
			MoveRegistry.M1_CHAIN_LENGTH,
			"M1_1",
			comboRules
		)
		if not moveId or not newStage then
			return nil, nil, "InvalidCombo"
		end
		if moveId == "M1_1" and CooldownService:IsOnCooldown(combatant, "M1Combo") then
			return nil, nil, "Cooldown"
		end
		return moveId, newStage, nil
	end

	-- "TechniqueSlot" is 13 characters; the slot index is everything after it.
	if action:sub(1, 13) == "TechniqueSlot" then
		local slot = tonumber(action:sub(14))
		if not slot or slot % 1 ~= 0 then
			return nil, nil, "MoveUnavailable"
		end
		local moveId = resolveTechniqueSlot(slot, player)
		if not moveId then
			return nil, nil, "MoveUnavailable"
		end
		return moveId, nil, nil
	end

	if DashDefs.IsDashAction(action) then
		local moveId = MoveRegistry.ResolveDash(moveInput, action)
		local def = MoveRegistry.Get(moveId)
		if not def then
			return nil, nil, "MoveUnavailable"
		end
		local ok, reason = DashService:CanBegin(combatant, def)
		if not ok then
			return nil, nil, reason
		end
		return moveId, nil, nil
	end

	local moveId = MoveRegistry.ResolveBasic(action)
	if not moveId then
		return nil, nil, "MoveUnavailable"
	end
	return moveId, nil, nil
end

local function evaluateCancelOrBuffer(
	record: InputRecord,
	combatant: Combatant,
	action: string,
	moveDef: any,
	now: number
): ("execute" | "buffer" | "deny", InputProtocol.DenialReason?)
	if not record.activeMoveId or not record.activeMoveDef then
		return "execute", nil
	end

	local allowed, cancelReason = InputResolver.EvaluateCancel(
		record.activeMoveDef,
		record.activePhase :: string,
		record.activePhaseStartTime :: number,
		now,
		action,
		record.activeMoveHit
	)
	if allowed then
		if moveDef then
			local ok, reason = ActionService:CanReplace(combatant, moveDef)
			if not ok then
				return "deny", reason
			end
		end
		CombatService:Interrupt(combatant, "cancelled")
		return "execute", nil
	end

	local def = ActionDefs.Actions[action]
	if def and def.bufferable then
		return "buffer", nil
	end

	if cancelReason == "CancelWindowClosed" then
		return "deny", "CancelWindowClosed"
	end
	return "deny", "WrongState"
end

local function denialFromExecReason(execReason: string): InputProtocol.DenialReason
	if execReason == "transition" then
		return "WrongState"
	elseif execReason == "resource" then
		return "InsufficientResource"
	elseif execReason == "stale" then
		return "Stale"
	end
	return "ExecutionFailed"
end

-- Projected end of the currently running move on the gameplay clock, or nil
-- for held moves (no natural end) and states that do not project. Buffered
-- LightAttack entries must outlive the move they are queued behind — a fixed
-- window can expire inside whiff recovery long before the move actually ends.
local function projectedMoveEnd(record: InputRecord, now: number): number?
	local def = record.activeMoveDef
	if not def or def.held then
		return nil
	end
	local phase = record.activePhase
	local phaseStart = record.activePhaseStartTime
	if not phase or not phaseStart then
		return nil
	end
	local phases = def.phases
	local recovery = phases.recovery
	if def.m1 and def.m1.whiffRecovery and def.m1.whiffRecovery > recovery then
		recovery = def.m1.whiffRecovery
	end
	local endsAt: number?
	if phase == "Startup" then
		endsAt = phaseStart + phases.startup + phases.active + recovery
	elseif phase == "Active" then
		endsAt = phaseStart + phases.active + recovery
	elseif phase == "Recovery" then
		endsAt = phaseStart + recovery
	end
	if not endsAt then
		return nil
	end
	return math.max(endsAt, now)
end

local function executeMove(
	record: InputRecord,
	player: Player,
	action: string,
	moveId: string,
	direction: Vector3?,
	holdRatio: number?,
	seq: number,
	newStage: number?
): InputResult
	local combatant = CombatantService:GetByPlayer(player)
	if not combatant then
		return { seq = seq, action = action, verdict = "Denied", reason = "Dead" }
	end

	local def = MoveRegistry.Get(moveId)
	if not def then
		return { seq = seq, action = action, verdict = "Denied", reason = "MoveUnavailable" }
	end

	local ok, reason, reservation = ActionService:Authorize(combatant, def)
	if not ok then
		return { seq = seq, action = action, verdict = "Denied", reason = reason }
	end

	local execOk, execReason = CombatService:Execute(combatant, def, {
		direction = direction,
		holdRatio = holdRatio,
		reservation = reservation,
		requestSeq = seq,
	})
	if not execOk then
		return { seq = seq, action = action, verdict = "Denied", reason = denialFromExecReason(execReason :: string) }
	end

	if action == "LightAttack" and newStage then
		record.combo.lastMoveId = moveId
		record.combo.stage = newStage
	else
		record.combo = defaultCombo()
	end

	CombatInputService.InputAccepted:Fire(player, action, moveId)
	return { seq = seq, action = action, verdict = "Accepted", moveId = moveId, comboStage = record.combo.stage }
end

local function tryBuffer(player: Player, record: InputRecord, req: InputRequest, now: number): InputResult
	-- Chain-eligible inputs must outlive the move they are queued behind —
	-- chain points and the move-end pop are their consumers, and a fixed
	-- window can expire inside whiff recovery long before the move ends.
	-- All other buffered actions keep the plain window: they have no
	-- mid-move consumer and only execute if the move ends inside it.
	local expiresAt = ActionDefs.BufferWindowSeconds
		+ if req.action == "LightAttack" then projectedMoveEnd(record, now) or now else now
	local ok, reason, pruned = record.buffer:Push({
		seq = req.seq,
		action = req.action,
		phase = req.phase,
		direction = req.direction,
		moveInput = req.moveInput,
		gen = req.gen,
		receivedAt = now,
		expiresAt = expiresAt,
	})
	for _, entry in ipairs(pruned) do
		cancelBufferExpiry(record, entry.seq)
		sendResult(player, {
			seq = entry.seq,
			action = entry.action,
			verdict = "Denied",
			reason = "BufferExpired",
			gen = entry.gen,
		})
	end
	if not ok then
		return { seq = req.seq, action = req.action, verdict = "Denied", reason = reason, gen = req.gen }
	end
	-- Per-entry scheduled expiry: a buffered request resolves on time even if
	-- no move-end or later push triggers an opportunistic prune.
	record.bufferExp[req.seq] = Scheduler:Schedule(
		`InputBufferExpire:{player.UserId}:{req.seq}`,
		expiresAt - now,
		function()
			if _records[player] ~= record then
				return
			end
			record.bufferExp[req.seq] = nil
			local entry = record.buffer:TakeBySeq(req.seq)
			if not entry then
				return
			end
			sendResult(player, {
				seq = entry.seq,
				action = entry.action,
				verdict = "Denied",
				reason = "BufferExpired",
				gen = entry.gen,
			})
		end,
		record.trove
	)
	return { seq = req.seq, action = req.action, verdict = "Buffered", gen = req.gen }
end

local function processBeganInner(player: Player, req: InputRequest, record: InputRecord, now: number): InputResult
	local action = req.action
	local seq = req.seq
	local direction = normalizeDirection(action, req.direction)

	local combatant = CombatantService:GetByPlayer(player)
	if not combatant then
		return { seq = seq, action = action, verdict = "Denied", reason = "Dead" }
	end
	-- Buffered replays re-enter here without HandleRequest's generation gate;
	-- recheck at the execution boundary so a dead life's queued input can
	-- never act on the replacement.
	if req.gen ~= nil and combatant.generation ~= req.gen then
		return { seq = seq, action = action, verdict = "Denied", reason = "Stale" }
	end

	if record.charge and (DashDefs.IsDashAction(action) or action == "Block") then
		record.charge = nil
		record.held["HeavyAttack"] = nil
		AuditService.Record(player, "input", "feint", { action = action, seq = seq })
	end

	if action == "HeavyAttack" then
		if record.charge then
			return { seq = seq, action = action, verdict = "Denied", reason = "AlreadyCharging" }
		end
		local ok, reason = ActionService:Precheck(combatant, "Heavy")
		if not ok then
			return { seq = seq, action = action, verdict = "Denied", reason = reason }
		end
		record.charge = { action = action :: string, seq = seq, startedAt = now, direction = direction }
		return { seq = seq, action = action, verdict = "Accepted" }
	end

	local moveId, newStage, resolveErr: InputProtocol.DenialReason? =
		resolveActionMoveId(action, record, now, player, combatant, req.moveInput)
	if not moveId then
		return { seq = seq, action = action, verdict = "Denied", reason = resolveErr }
	end

	local moveDef = MoveRegistry.Get(moveId)
	local decision, denyReason: InputProtocol.DenialReason? =
		evaluateCancelOrBuffer(record, combatant, action, moveDef, now)
	if decision == "buffer" then
		return tryBuffer(player, record, req, now)
	end
	if decision == "deny" then
		return { seq = seq, action = action, verdict = "Denied", reason = denyReason }
	end

	return executeMove(record, player, action, moveId, direction, nil, seq, newStage)
end

-- A begin only marks the action held once it is *accepted* — denied begins
-- and buffered begins never create a releasable hold. Tap actions never send
-- releases, so tracking them would leave dead held state.
local function processBegan(player: Player, req: InputRequest, record: InputRecord, now: number): InputResult
	local result = processBeganInner(player, req, record, now)
	local actionDef = ActionDefs.Actions[req.action]
	if result.verdict == "Accepted" and (not actionDef or actionDef.kind ~= "Tap") then
		record.held[req.action] = { seq = req.seq, beganAt = now }
	end
	result.gen = req.gen
	return result
end

local function processReleasedInner(player: Player, req: InputRequest, record: InputRecord, now: number): InputResult
	local action = req.action
	local seq = req.seq
	local held = record.held[action]
	if not held then
		return { seq = seq, action = action, verdict = "Denied", reason = "InvalidRelease" }
	end
	record.held[action] = nil

	local combatant = CombatantService:GetByPlayer(player)
	if not combatant then
		return { seq = seq, action = action, verdict = "Denied", reason = "Dead" }
	end

	if record.charge and record.charge.action == action then
		local charge = record.charge
		record.charge = nil
		local moveId, _newStage, _resolveErr = resolveActionMoveId(action, record, now, player, combatant)
		if not moveId then
			return { seq = seq, action = action, verdict = "Denied", reason = "MoveUnavailable" }
		end
		local chargeDuration = now - charge.startedAt
		local holdRatio = InputResolver.ResolveChargeRatio(charge.startedAt, now, ActionDefs.ChargeHoldThreshold)
		local result = executeMove(record, player, action, moveId, charge.direction, holdRatio, seq, nil)
		if result.verdict == "Accepted" then
			result.chargeDuration = chargeDuration
		end
		return result
	end

	local active = ActionRunner.GetActive(combatant)
	if active and active.def.held and active.moveId == MoveRegistry.ResolveBasic(action) then
		-- A blocked hit applies Blockstun, which blocksActions: the held Block
		-- cannot be released until the blockstun expires, so defer the release.
		if StateService:HasStatusOf(combatant, "Blockstun") then
			record.pendingRelease = { seq = seq }
			return { seq = seq, action = action, verdict = "Accepted" }
		end
		local released = CombatService:Release(combatant)
		if released then
			return { seq = seq, action = action, verdict = "Accepted" }
		end
	end

	return { seq = seq, action = action, verdict = "Denied", reason = "InvalidRelease" }
end

local function processReleased(player: Player, req: InputRequest, record: InputRecord, now: number): InputResult
	local result = processReleasedInner(player, req, record, now)
	result.gen = req.gen
	return result
end

local function onMoveStarted(combatant: Combatant, _moveId: string, active: any)
	local player = combatant.player
	if not player then
		return
	end
	local record = _records[player]
	if not record then
		return
	end
	cancelChainPoint(record)
	record.activeMoveId = active.moveId
	record.activeMoveDef = active.def
	record.activeMoveHit = false
	record.activePhase = active.phase
	record.activePhaseStartTime = active.startTime
end

local function onHitDetected(combatant: Combatant, _moveId: string, _targets: any, outcome: string?)
	local player = combatant.player
	if not player then
		return
	end
	local record = _records[player]
	if not record then
		return
	end
	if outcome == "Hit" then
		record.activeMoveHit = true
	end
end

cancelChainPoint = function(record: InputRecord)
	if record.activeChainPoint then
		Scheduler:Cancel(record.activeChainPoint)
		record.activeChainPoint = nil
	end
end

local function tryPopBufferedChain(player: Player, record: InputRecord, now: number, expectedMoveId: string)
	if not record or record.activeMoveId ~= expectedMoveId then
		return
	end
	local combatant = CombatantService:GetByPlayer(player)
	if not combatant or not CombatantService:IsAlive(combatant) then
		return
	end
	if not record.activeMoveHit then
		return
	end
	local entry = record.buffer:Peek(now)
	if not entry or entry.action ~= "LightAttack" then
		return
	end
	local popped = record.buffer:PopValid(now)
	if popped then
		cancelBufferExpiry(record, popped.seq)
	end
	local result = processBegan(player, {
		seq = entry.seq,
		action = entry.action,
		phase = "Began",
		direction = entry.direction,
		moveInput = entry.moveInput,
		gen = entry.gen,
	}, record, now)
	sendResult(player, result)
end

local function scheduleChainPoint(player: Player, record: InputRecord, def: any, moveId: string)
	if not def or not def.m1 then
		return
	end
	local chainDelay = def.m1.chainDelay
	if not chainDelay then
		return
	end
	cancelChainPoint(record)
	-- The generation handle (record.activeChainPoint) is the cancel authority;
	-- the id only needs to be unique per player/move.
	local id = `M1Chain:{player.UserId}:{moveId}`
	record.activeChainPoint = Scheduler:Schedule(id, chainDelay, function()
		record.activeChainPoint = nil
		local now = TimeService:GetMonotonic()
		tryPopBufferedChain(player, record, now, moveId)
	end)
end

local function onMovePhaseChanged(combatant: Combatant, moveId: string, phase: string)
	local player = combatant.player
	if not player then
		return
	end
	local record = _records[player]
	if not record then
		return
	end
	record.activePhase = phase
	record.activePhaseStartTime = TimeService:GetMonotonic()

	if phase == "Recovery" and record.activeMoveDef then
		scheduleChainPoint(player, record, record.activeMoveDef, moveId)
	end
end

local function onMoveEnded(combatant: Combatant, moveId: string, _reason: string, _hit: boolean?)
	local player = combatant.player
	if not player then
		return
	end
	local record = _records[player]
	if not record then
		return
	end

	if record.activeMoveId == moveId then
		cancelChainPoint(record)
		record.activeMoveId = nil
		record.activeMoveDef = nil
		record.activeMoveHit = false
		record.activePhase = nil
		record.activePhaseStartTime = nil
		record.pendingRelease = nil
	end

	local now = TimeService:GetMonotonic()
	record.combo.lastAdvanceTime = now

	if _reason == "cancelled" then
		return
	end

	if not CombatantService:IsAlive(combatant) then
		return
	end
	if StateService:GetActionStateOf(combatant) ~= ActionStates.Idle then
		return
	end

	local expired = record.buffer:PruneExpired(now)
	for _, entry in ipairs(expired) do
		cancelBufferExpiry(record, entry.seq)
		sendResult(player, {
			seq = entry.seq,
			action = entry.action,
			verdict = "Denied",
			reason = "BufferExpired",
			gen = entry.gen,
		})
	end

	local entry = record.buffer:PopValid(now)
	if not entry then
		return
	end
	cancelBufferExpiry(record, entry.seq)
	local result = processBegan(player, {
		seq = entry.seq,
		action = entry.action,
		phase = "Began",
		direction = entry.direction,
		moveInput = entry.moveInput,
		gen = entry.gen,
	}, record, now)
	sendResult(player, result)
end

local function onStatusApplied(combatant: Combatant, statusType: string, _handle: number)
	local player = combatant.player
	if not player then
		return
	end
	local record = _records[player]
	if not record then
		return
	end
	if statusType == "Stunned" or statusType == "Ragdolled" then
		cancelChainPoint(record)
		record.charge = nil
		cancelAllBufferExpiries(record)
		record.buffer:Clear()
		record.held = {}
		record.combo = defaultCombo()
		record.activeMoveHit = false
	end
end

local function onStatusRemoved(combatant: Combatant, statusType: string, _handle: number)
	if statusType ~= "Blockstun" then
		return
	end
	local player = combatant.player
	if not player then
		return
	end
	local record = _records[player]
	if not record or not record.pendingRelease then
		return
	end
	if StateService:HasStatusOf(combatant, "Blockstun") then
		-- Another Blockstun handle is still active — the deferred release
		-- must wait for the last one, not the first.
		return
	end
	record.pendingRelease = nil
	local active = ActionRunner.GetActive(combatant)
	if active and active.def.held and active.moveId == "Block" then
		CombatService:Release(combatant)
	end
end

local function onCombatantDied(combatant: Combatant)
	local player = combatant.player
	if not player then
		return
	end
	local record = _records[player]
	if not record then
		return
	end
	clearRecord(record)
end

local function onActionStateChanged(combatant: Combatant, from: string, to: string)
	local player = combatant.player
	if not player then
		return
	end
	if from ~= ActionStates.Idle then
		return
	end
	if to == ActionStates.Idle then
		return
	end
	local record = _records[player]
	if not record then
		return
	end
	if record.charge then
		record.charge = nil
		record.held["HeavyAttack"] = nil
		Log.Debug("CombatInputService", "charge dropped on move", { player = player.Name })
	end
end

local function onPlayerReady(player: Player)
	if _records[player] then
		return
	end
	_records[player] = createRecord()
end

local function onPlayerLeaving(player: Player)
	local record = _records[player]
	if record then
		cancelAllBufferExpiries(record)
		record.trove:Clean()
		record.trove = nil
		_records[player] = nil
	end
	_malformed[player] = nil
end

-- The single request pipeline for the CombatInput remote AND direct callers
-- (specs, test seams). Returns the result to send, or nil for a silent drop
-- (malformed payload / obsolete generation). Validation runs before any
-- field is used; results echo only bounded, validated identity fields.
function CombatInputService:HandleRequest(player: Player, payload: any): InputResult?
	local ok, req, malformedReason = InputProtocol.ValidateRequest(payload)
	if not ok or not req then
		recordMalformed(player, malformedReason or "invalid")
		return nil
	end

	local record = getRecord(player)
	if not record or not PlayerService:IsReady(player) then
		return { seq = req.seq, action = req.action, verdict = "Denied", reason = "NotReady", gen = req.gen }
	end

	if req.gen ~= nil then
		local combatant = CombatantService:GetByPlayer(player)
		if not combatant or combatant.generation ~= req.gen then
			-- Obsolete generation: the request belongs to a dead life. Silent
			-- drop — lastSeq, held, and buffer state are left untouched and
			-- the client discards the result for a generation it no longer owns.
			Log.Debug("CombatInputService", "obsolete-generation request dropped", {
				player = player.Name,
				seq = req.seq,
				gen = req.gen,
			})
			AuditService.Record(player, "input", "obsoleteGen", { seq = req.seq, gen = req.gen })
			return nil
		end
	end

	if not InputResolver.IsSequenceValid(record.lastSeq, req.seq) then
		return { seq = req.seq, action = req.action, verdict = "Stale", gen = req.gen }
	end
	record.lastSeq = req.seq

	local now = TimeService:GetMonotonic()
	if req.phase == "Began" then
		return processBegan(player, req, record, now)
	end
	return processReleased(player, req, record, now)
end

-- Test/debug-only reset: honored only in Studio while a TestService run is
-- armed. Production servers and ordinary Play sessions never accept this;
-- the client cannot widen the gate. Clears transient input state only —
-- cooldowns and recovery are never erased.
function CombatInputService:HandleReset(player: Player): boolean
	if not RunService:IsStudio() then
		return false
	end
	local okService, testService = pcall(Loader.GetService, "TestService")
	if not okService or not (testService :: any).IsRunActive or not (testService :: any):IsRunActive() then
		return false
	end

	local record = getRecord(player)
	if not record then
		return false
	end
	local combatant = CombatantService:GetByPlayer(player)
	if combatant and ActionRunner.GetActive(combatant) then
		CombatService:Interrupt(combatant, "reset")
	end
	cancelChainPoint(record)
	clearRecord(record)
	return true
end

function CombatInputService:OnInit()
	TimeService = Loader.GetService("TimeService") :: any
	Scheduler = Loader.GetService("Scheduler") :: any
	StateService = Loader.GetService("StateService") :: any
	CombatantService = Loader.GetService("CombatantService") :: any
	ActionService = Loader.GetService("ActionService") :: any
	CombatService = Loader.GetService("CombatService") :: any
	DashService = Loader.GetService("DashService") :: any
	CooldownService = Loader.GetService("CooldownService") :: any
	DataService = Loader.GetService("DataService") :: any
	AuditService = Loader.GetService("AuditService") :: any
	PlayerService = Loader.GetService("PlayerService") :: any

	CombatService.MoveStarted:Connect(onMoveStarted)
	CombatService.MovePhaseChanged:Connect(onMovePhaseChanged)
	CombatService.MoveEnded:Connect(onMoveEnded)
	CombatService.HitDetected:Connect(onHitDetected)
	StateService.StatusApplied:Connect(onStatusApplied)
	StateService.StatusRemoved:Connect(onStatusRemoved)
	CombatantService.CombatantDied:Connect(onCombatantDied)
	StateService.ActionStateChanged:Connect(onActionStateChanged)

	Loader.ConnectLifecycle("PlayerReady", onPlayerReady)
	Loader.ConnectLifecycle("PlayerLeaving", onPlayerLeaving)

	Net.On("CombatInput", function(player: Player, payload: any)
		local result = CombatInputService:HandleRequest(player, payload)
		if result then
			sendResult(player, result)
		end
	end)

	Net.On("CombatInputReset", function(player: Player)
		CombatInputService:HandleReset(player)
	end)
end

return CombatInputService
