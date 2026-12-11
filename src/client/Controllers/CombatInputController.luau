--!strict

local CombatInputController = {}
CombatInputController.Name = "CombatInputController"
CombatInputController.Dependencies = { "InputController", "StateController", "CameraController" }

local Players = game:GetService("Players")

local Signal = require(game.ReplicatedStorage.Packages.Signal)
local Loader = require(game.ReplicatedStorage.Shared.Framework.Loader)
local Net = require(game.ReplicatedStorage.Shared.Framework.Net)
local Log = require(game.ReplicatedStorage.Shared.Framework.Log)
local InputProtocol = require(game.ReplicatedStorage.Shared.Combat.InputProtocol)
local InputReconcile = require(game.ReplicatedStorage.Shared.Combat.InputReconcile)
local HoldTracker = require(game.ReplicatedStorage.Shared.Combat.HoldTracker)
local ActionDefs = require(game.ReplicatedStorage.Shared.Input.ActionDefs)
local MoveRegistry = require(game.ReplicatedStorage.Shared.Combat.MoveRegistry)
local DashDefs = require(game.ReplicatedStorage.Shared.Movement.DashDefs)

local _localPlayer = Players.LocalPlayer
local _seq = 0
local _lastSent: { [string]: number } = {}
local _chargeRecords: { [any]: { actionName: string, seq: number } } = {}
local _requests = InputReconcile.new()
local _activePresses: { [any]: string } = {}
-- The M1 hold is armed at the sequence number of the press that started it;
-- only a verdict for that press or a chained press it scheduled may cancel
-- it. A stale denial/timeout for an older seq must not kill a re-armed hold.
local _m1Hold = HoldTracker.new()
local _m1Thread: thread? = nil
-- Bounded release recovery: a Release that never produced a terminal verdict
-- is resent (fresh seq) a bounded number of times so an accepted hold can
-- never stay stuck just because the release packet was rate-limited or lost.
local _releaseRetries: { [string]: { attempts: number, lastSentAt: number, satisfied: boolean } } = {}
local RELEASE_ACK_TIMEOUT = 0.45
local RELEASE_RETRY_MAX = 4
local sendInput

CombatInputController.ChargeHoldBegan = Signal.new()
CombatInputController.RequestSent = Signal.new()
CombatInputController.ActionPredicted = Signal.new()
CombatInputController.ActionConfirmed = Signal.new()
CombatInputController.ActionDenied = Signal.new()
CombatInputController.ActionBuffered = Signal.new()

local _cameraController: any = nil
local _inputController: any = nil

-- The server-owned CharacterGeneration stamped on the live character, or nil
-- while none is readable (no character, attribute still replicating). When nil
-- the client omits gen and the server skips its generation check — a just-
-- spawned character must not have its first inputs falsely dropped.
local function currentGen(): number?
	local character = _localPlayer and _localPlayer.Character
	if not character then
		return nil
	end
	local gen = character:GetAttribute("CharacterGeneration")
	if typeof(gen) == "number" and gen > 0 then
		return gen
	end
	return nil
end

-- Resolves input-space move intent to a world-space planar unit direction via
-- the camera control basis. Zero input resolves to camera-planar forward.
local function getDirection(moveInput: Vector2?): Vector3?
	if not _cameraController then
		return nil
	end
	return _cameraController:ResolveMovementDirection(moveInput or Vector2.zero)
end

-- Direction for chained light attacks: current move intent, else camera-forward.
local function getChainDirection(): Vector3?
	local moveInput = if _inputController then _inputController:GetMoveInput() else Vector2.zero
	return getDirection(moveInput)
end

local function normalizeDirection(actionName: string, direction: Vector3?): Vector3?
	if not direction then
		return nil
	end
	local def = ActionDefs.Actions[actionName]
	if not def or not def.directional then
		return nil
	end
	if DashDefs.IsDashAction(actionName) then
		local flat = Vector3.new(direction.X, 0, direction.Z)
		if flat.Magnitude == 0 then
			return nil
		end
		return flat.Unit
	end
	if direction.Magnitude == 0 then
		return nil
	end
	return direction.Unit
end

local function cancelM1Hold()
	if _m1Thread then
		task.cancel(_m1Thread)
		_m1Thread = nil
	end
	_m1Hold:Release()
end

local function scheduleNextLightAttack(moveId: string?)
	if not _m1Hold:IsArmed() then
		return
	end
	local def = if moveId then MoveRegistry.Get(moveId) else nil
	local delay = 0.25
	if def and def.m1 then
		local chainDelay = def.m1.chainDelay
		if chainDelay then
			delay = def.phases.startup + def.phases.active + chainDelay - 0.08
		elseif def.m1.comboLockout then
			delay = def.phases.recovery + def.m1.comboLockout - 0.08
		else
			delay = def.phases.recovery - 0.08
		end
	end
	_m1Thread = task.delay(math.max(0.05, delay), function()
		_m1Thread = nil
		if _m1Hold:IsArmed() then
			sendInput("LightAttack", "Began", getChainDirection(), nil)
		end
	end)
end

local function checkReleaseRetries()
	local now = os.clock()
	for actionName, t in pairs(_releaseRetries) do
		if t.satisfied then
			_releaseRetries[actionName] = nil
		elseif now - t.lastSentAt > RELEASE_ACK_TIMEOUT then
			if t.attempts >= RELEASE_RETRY_MAX then
				Log.Warn("CombatInputController", "release never acknowledged", { action = actionName })
				_releaseRetries[actionName] = nil
			else
				t.attempts += 1
				sendInput(actionName, "Released", nil, nil)
			end
		end
	end
end

local function pruneRequests()
	local expired = _requests:Prune(os.clock(), InputProtocol.ResultTimeoutSeconds)
	for _, rec in ipairs(expired) do
		CombatInputController.ActionDenied:Fire(rec.seq, rec.action, "Timeout")
		-- A timed-out LightAttack is a terminal denial for the hold: keep
		-- re-pressing only while a press could still be confirmed. The verdict
		-- must belong to the current hold's chain — a stale timeout for an
		-- older request must not cancel a hold re-armed after it was sent.
		if rec.action == "LightAttack" and _m1Hold:VerdictCancels(rec.seq) then
			cancelM1Hold()
		end
	end
	checkReleaseRetries()
end

function sendInput(actionName: string, phase: string, direction: Vector3?, rawToken: any?, moveInput: Vector2?)
	local now = os.clock()
	if phase ~= "Released" then
		-- Releases bypass the send debounce: a release is safety-critical for
		-- held actions and repeats are idempotent server-side (InvalidRelease).
		local key = actionName .. ":" .. phase
		local last = _lastSent[key] or 0
		if now - last < ActionDefs.SendDebounceSeconds then
			return
		end
		_lastSent[key] = now
	end

	local seq = _seq + 1
	if seq > InputProtocol.MaxSeq then
		seq = 1
	end
	_seq = seq

	local payload: any = { seq = seq, action = actionName, phase = phase }
	local gen = currentGen()
	if gen then
		payload.gen = gen
	end
	local safeDir = normalizeDirection(actionName, direction)
	if safeDir then
		payload.direction = safeDir
	end
	if moveInput and DashDefs.IsDashAction(actionName) and moveInput.Magnitude < 1.5 then
		payload.moveInput = moveInput
	end

	_requests:OnSent(seq, actionName, phase, gen, now)
	if phase == "Released" then
		local t = _releaseRetries[actionName]
		if not t then
			t = { attempts = 0, lastSentAt = 0, satisfied = false }
			_releaseRetries[actionName] = t
		end
		t.lastSentAt = now
	else
		-- A new begin supersedes any pending release retry for the action:
		-- resending the old release would drop the hold the player just
		-- re-established.
		_releaseRetries[actionName] = nil
	end
	CombatInputController.ActionPredicted:Fire(seq, actionName, phase)

	Net.FireServer("CombatInput", payload)
	CombatInputController.RequestSent:Fire("CombatInput", payload, rawToken)
end

local function onInputBegan(
	_StateController: any,
	rawToken: any,
	actionName: string,
	_device: string,
	moveInput: Vector2?
)
	local def = ActionDefs.Actions[actionName]
	if not def then
		return
	end

	if rawToken and _activePresses[rawToken] then
		return
	end
	if rawToken then
		_activePresses[rawToken] = actionName
	end

	local direction = getDirection(moveInput)

	if def.kind == "Charge" then
		_chargeRecords[rawToken] = { actionName = actionName, seq = _seq + 1 }
		sendInput(actionName, "Began", direction, rawToken)
		task.delay(ActionDefs.ChargeHoldThreshold, function()
			if _chargeRecords[rawToken] then
				CombatInputController.ChargeHoldBegan:Fire(actionName)
			end
		end)
		return
	end

	if actionName == "LightAttack" then
		cancelM1Hold()
		-- Arm at the sequence number the imminent send will use, so verdicts
		-- for older requests can never cancel this hold.
		local armSeq = _seq + 1
		if armSeq > InputProtocol.MaxSeq then
			armSeq = 1
		end
		_m1Hold:Arm(armSeq)
	end

	sendInput(actionName, "Began", direction, rawToken, moveInput)
end

local function onInputEnded(_StateController: any, rawToken: any, actionName: string, _device: string)
	local def = ActionDefs.Actions[actionName]
	if not def then
		return
	end

	if rawToken then
		local active = _activePresses[rawToken]
		if active ~= actionName then
			return
		end
		_activePresses[rawToken] = nil
	end

	local chargeRecord = _chargeRecords[rawToken]
	if chargeRecord then
		_chargeRecords[rawToken] = nil
		sendInput(actionName, "Released", nil, rawToken)
		return
	end

	if actionName == "LightAttack" then
		cancelM1Hold()
	end

	if def.kind == "Hold" then
		sendInput(actionName, "Released", nil, rawToken)
		return
	end
end

local function onResult(result: any)
	if typeof(result) ~= "table" then
		return
	end
	local seq = result.seq
	if typeof(seq) ~= "number" then
		return
	end
	local verdict = result.verdict

	pruneRequests()

	local decision = _requests:OnResult(seq, verdict, currentGen(), os.clock())
	if decision == "ignore" then
		-- Unknown seq, duplicate terminal verdict, or obsolete generation:
		-- the result must not restart held input or touch live requests.
		return
	end

	if decision ~= "buffered" then
		local rec = _requests:Get(seq)
		if rec and rec.phase == "Released" then
			local t = _releaseRetries[rec.action]
			if t then
				t.satisfied = true
			end
		end
	end

	if decision == "confirmed" then
		CombatInputController.ActionConfirmed:Fire(seq, result.action, result)
		if result.action == "LightAttack" and _m1Hold:IsArmed() then
			scheduleNextLightAttack(result.moveId)
		end
	elseif decision == "buffered" then
		CombatInputController.ActionBuffered:Fire(seq, result.action, result)
	else
		CombatInputController.ActionDenied:Fire(seq, result.action, result.reason)
		if result.action == "LightAttack" and _m1Hold:VerdictCancels(seq) then
			cancelM1Hold()
		end
	end
end

local function clearAll()
	-- Synthesize releases for every tracked hold BEFORE clearing. Signal
	-- handlers fire newest-connection-first, so this runs before
	-- InputController's own LocalCharacterRemoving flush — the release path
	-- must be self-contained. Duplicate releases are harmless server-side.
	local held: { [string]: boolean } = {}
	for _token, actionName in pairs(_activePresses) do
		held[actionName] = true
	end
	for _token, chargeRecord in pairs(_chargeRecords) do
		held[chargeRecord.actionName] = true
	end
	for actionName in pairs(held) do
		local def = ActionDefs.Actions[actionName]
		if def and (def.kind == "Hold" or def.kind == "Charge") then
			sendInput(actionName, "Released", nil, nil)
		end
	end

	cancelM1Hold()
	_chargeRecords = {}
	_activePresses = {}
	_lastSent = {}
	_releaseRetries = {}
	for _, rec in ipairs(_requests:Clear()) do
		CombatInputController.ActionDenied:Fire(rec.seq, rec.action, "Reset")
	end
end

function CombatInputController:Reset()
	clearAll()
	Net.FireServer("CombatInputReset")
end

function CombatInputController:OnStart()
	local InputController = Loader.GetService("InputController") :: any
	local StateController = Loader.GetService("StateController") :: any
	_inputController = InputController
	_cameraController = Loader.GetService("CameraController") :: any

	InputController.InputBegan:Connect(function(rawToken: any, actionName: string, device: string, moveInput: Vector2?)
		onInputBegan(nil, rawToken, actionName, device, moveInput)
	end)

	InputController.InputEnded:Connect(function(rawToken: any, actionName: string, device: string)
		onInputEnded(nil, rawToken, actionName, device)
	end)

	Net.OnClientEvent("CombatInputResult", onResult)

	StateController.LocalCharacterRemoving:Connect(clearAll)
	StateController.LocalCharacterDied:Connect(clearAll)

	task.spawn(function()
		while true do
			task.wait(0.25)
			pruneRequests()
		end
	end)
end

return CombatInputController
