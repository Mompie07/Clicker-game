--!strict

--	Client-side dash prediction. Drives the local character root with a planar
--	LinearVelocity steered from the camera control yaw each frame. The server
--	(DashService) authorizes, times, and bounds displacement; this controller
--	reconciles every dash request (Dodge or LongDash) against its own verdict
--	via DashReconcile —
--	a denial, buffer, acceptance, or server-ended message only ever affects
--	the request seq it belongs to, and mispredicted movement is rewound on the
--	horizontal plane only (jump/fall height is never rolled back).
--
--	DashController is the ONLY client module that writes root velocity during a
--	dash session; the server remains the authority and corrects position on
--	violation.

local DashController = {}
DashController.Name = "DashController"
DashController.Dependencies = { "StateController", "CameraController", "CombatInputController" }

local Players = game:GetService("Players")
local RunService = game:GetService("RunService")

local Loader = require(game.ReplicatedStorage.Shared.Framework.Loader)
local Log = require(game.ReplicatedStorage.Shared.Framework.Log)
local Net = require(game.ReplicatedStorage.Shared.Framework.Net)
local Signal = require(game.ReplicatedStorage.Packages.Signal)
local InputProtocol = require(game.ReplicatedStorage.Shared.Combat.InputProtocol)
local DashDefs = require(game.ReplicatedStorage.Shared.Movement.DashDefs)
local DashMath = require(game.ReplicatedStorage.Shared.Movement.DashMath)
local DashReconcile = require(game.ReplicatedStorage.Shared.Movement.DashReconcile)

export type DashSession = {
	seq: number,
	variant: string,
	def: DashDefs.DashVariantDef,
	localDir: Vector2,
	currentDir: Vector3,
	startTime: number,
	startPos: Vector3,
	phase: string, -- "startup" | "drive" | "decel"
	decelStart: number,
	velocity: LinearVelocity,
	-- The last velocity this session wrote. Tracked so ending the session
	-- removes only the dash contribution and never zeroes unrelated
	-- legitimate motion (e.g. knockback applied mid-dash).
	applied: Vector3,
	-- The movement-authority epoch this session ran under (captured at
	-- begin). A finish records this, so a superseded session can never make
	-- a newer authority's epoch look like its own.
	epoch: number,
}

-- (combatantVariant, speed) — debug/observability; session state is private.
DashController.DashPredicted = Signal.new()
DashController.DashEnded = Signal.new()

local _session: DashSession? = nil
local _reconcile = DashReconcile.new()
local _groupReadyAt = 0
local _variantReadyAt: { [string]: number } = {}
local _airDashesUsed = 0
local _cameraController: any = nil
-- Movement-authority epoch: bumped whenever a new authority engages (a new
-- dash session, ragdoll) so a late verdict for an older request can never
-- rewind motion it does not own.
local _epoch = 0
-- Pre-consumption snapshot of the mirrored cooldowns/air-dash budget, keyed
-- by request seq; restored when the prediction that consumed them is undone.
-- The captured epoch gates the restore: a newer dash superseding this one
-- bumps _epoch, so a stale refund can never roll back newer marks.
local _refunds: {
	[number]: { groupReadyAt: number, variantReadyAt: number, variant: string, airDashed: boolean, epoch: number },
} =
	{}

local function getRoot(): BasePart?
	local character = Players.LocalPlayer and Players.LocalPlayer.Character
	return character and character:FindFirstChild("HumanoidRootPart") :: BasePart?
end

local function getHumanoid(): Humanoid?
	local character = Players.LocalPlayer and Players.LocalPlayer.Character
	return character and character:FindFirstChildOfClass("Humanoid")
end

local function isAirborne(): boolean
	local humanoid = getHumanoid()
	return humanoid ~= nil and humanoid.FloorMaterial == Enum.Material.Air
end

-- Mirrors the server cooldowns (variant cooldown starts at Execute, group
-- cooldown at Active). Refreshing on acceptance keeps the local timers at
-- least as late as the server's under any latency.
local function markCooldowns(variantName: string, def: DashDefs.DashVariantDef)
	local now = os.clock()
	_groupReadyAt = now + DashDefs.GroupCooldown
	_variantReadyAt[variantName] = now + def.cooldown
end

local function getAttachment(root: BasePart): Attachment?
	local existing = root:FindFirstChild("RootAttachment")
	if existing and existing:IsA("Attachment") then
		return existing
	end
	return nil
end

-- Max horizontal distance the predicted session could legitimately have
-- travelled (drive + decel + validation slack). Bounds a late rewind to the
-- dash's own footprint.
local function travelBudget(def: DashDefs.DashVariantDef): number
	return def.speed * (def.startup + def.duration + DashDefs.DecelSeconds) * DashDefs.ValidationSlackRatio
		+ DashDefs.ValidationSlackStuds
end

-- Restore the mirrored cooldowns/air-dash budget a prediction consumed. The
-- server never executed an undone prediction, so the local mirrors must not
-- stay charged (they re-mark if a later acceptance actually executes it).
-- A refund whose epoch is stale belongs to a superseded dash — restoring it
-- would erase a newer dash's marks, so it is discarded instead.
local function applyRefund(seq: number)
	local refund = _refunds[seq]
	_refunds[seq] = nil
	if not refund or refund.epoch ~= _epoch then
		return
	end
	_groupReadyAt = refund.groupReadyAt
	_variantReadyAt[refund.variant] = refund.variantReadyAt
	if refund.airDashed then
		_airDashesUsed = math.max(0, _airDashesUsed - 1)
	end
end

local function hardStop(root: BasePart?)
	local session = _session
	_session = nil
	if session then
		_reconcile:OnSessionFinished(session.seq, os.clock(), {
			startPos = session.startPos,
			epoch = session.epoch,
			travelBudget = travelBudget(session.def),
		})
		session.velocity:Destroy()
		if root then
			local v = root.AssemblyLinearVelocity
			root.AssemblyLinearVelocity = DashMath.RemoveContribution(v, session.applied)
		end
		DashController.DashEnded:Fire(session.variant)
	end
end

local function interrupt()
	local session = _session
	if not session or session.phase == "decel" then
		return
	end
	-- Startup never gained dash momentum, so the decel ramp would fling at
	-- full speed; a startup interruption stops outright instead.
	if session.phase == "startup" then
		hardStop(getRoot())
		return
	end
	session.phase = "decel"
	session.decelStart = os.clock()
end

-- A misprediction is undone on the horizontal plane only: height changes
-- from jumping or falling during the prediction are never rolled back.
local function rewindHorizontal()
	local session = _session
	if not session then
		return
	end
	local root = getRoot()
	hardStop(root)
	if root then
		local pos = root.Position
		root.CFrame = CFrame.new(session.startPos.X, pos.Y, session.startPos.Z) * root.CFrame.Rotation
	end
end

local function beginSession(seq: number, moveInput: Vector2?, moveId: string?, action: string?)
	local root = getRoot()
	if not root then
		return
	end
	local attachment = getAttachment(root)
	if not attachment then
		return
	end

	local variantName: string
	if moveId then
		variantName = ""
		for name, def in pairs(DashDefs.Variants) do
			if def.moveId == moveId then
				variantName = name
				break
			end
		end
		if variantName == "" then
			return
		end
	else
		variantName = DashMath.ResolveVariant(moveInput, action)
	end

	local def = DashDefs.Variants[variantName]
	local localDir = DashMath.LocalDirection(moveInput)

	local forward = _cameraController:GetPlanarForward()
	local right = _cameraController:GetPlanarRight()
	local worldDir = DashMath.WorldDirection(localDir, forward, right)

	-- Snapshot the budget this session is about to consume so an undone
	-- prediction can restore it.
	local airDashed = isAirborne()
	_epoch += 1
	_refunds[seq] = {
		groupReadyAt = _groupReadyAt,
		variantReadyAt = _variantReadyAt[variantName] or 0,
		variant = variantName,
		airDashed = airDashed,
		epoch = _epoch,
	}

	local lv = Instance.new("LinearVelocity")
	lv.VelocityConstraintMode = Enum.VelocityConstraintMode.Vector
	lv.RelativeTo = Enum.ActuatorRelativeTo.World
	lv.ForceLimitMode = Enum.ForceLimitMode.PerAxis
	lv.MaxAxesForce = Vector3.new(DashDefs.MaxForce, 0, DashDefs.MaxForce)
	lv.Attachment0 = attachment
	-- During startup the constraint holds the root horizontally still (the
	-- committed windup); drive velocity is applied once startup elapses.
	lv.VectorVelocity = if def.startup > 0 then Vector3.zero else worldDir * def.speed
	lv.Parent = root

	hardStop(root) -- replaces any prior session's LV before storing the new one

	_session = {
		seq = seq,
		variant = variantName,
		def = def,
		localDir = localDir,
		currentDir = worldDir,
		startTime = os.clock(),
		startPos = root.Position,
		phase = if def.startup > 0 then "startup" else "drive",
		decelStart = 0,
		velocity = lv,
		applied = lv.VectorVelocity,
		epoch = _epoch,
	}
	markCooldowns(variantName, def)
	if airDashed then
		_airDashesUsed += 1
	end
	DashController.DashPredicted:Fire(variantName, def.speed)
end

local function stepSession(dt: number)
	local session = _session
	if not session then
		return
	end
	local root = getRoot()
	if not root or not session.velocity.Parent then
		_reconcile:OnSessionFinished(session.seq, os.clock(), {
			startPos = session.startPos,
			epoch = session.epoch,
			travelBudget = travelBudget(session.def),
		})
		_session = nil
		return
	end

	local now = os.clock()
	local elapsed = now - session.startTime

	if session.phase == "decel" then
		local scale = DashMath.DecelScale(now - session.decelStart, DashDefs.DecelSeconds)
		if scale <= 0 then
			hardStop(root)
			return
		end
		session.applied = session.currentDir * session.def.speed * scale
		session.velocity.VectorVelocity = session.applied
		return
	end

	-- Startup holds the root still until the variant's windup elapses; the
	-- drive then runs the full duration so the total matches the server's
	-- session (which measures duration from DashService:Begin).
	if session.phase == "startup" then
		if elapsed < session.def.startup then
			return
		end
		session.phase = "drive"
	end

	if elapsed >= session.def.startup + session.def.duration then
		-- A natural end hands off through the same decel ramp an interruption
		-- uses; the server's MaxDisplacement already budgets duration + decel.
		interrupt()
		return
	end

	local forward = _cameraController:GetPlanarForward()
	local right = _cameraController:GetPlanarRight()
	local desired = DashMath.WorldDirection(session.localDir, forward, right)
	session.currentDir = DashMath.SteerToward(session.currentDir, desired, session.def.maxTurnRateDeg, dt)
	session.applied = session.currentDir * session.def.speed
	session.velocity.VectorVelocity = session.applied
end

local function activeSeq(): number?
	local session = _session
	return session and session.seq or nil
end

function DashController:GetActiveSession(): { seq: number, variant: string, phase: string }?
	local session = _session
	if not session then
		return nil
	end
	return { seq = session.seq, variant = session.variant, phase = session.phase }
end

function DashController:GetRequestState(seq: number): string?
	local rec = _reconcile:Get(seq)
	return rec and rec.state or nil
end

function DashController:OnStart()
	local StateController = Loader.GetService("StateController") :: any
	_cameraController = Loader.GetService("CameraController") :: any
	local CombatInputController = Loader.GetService("CombatInputController") :: any

	CombatInputController.RequestSent:Connect(function(remoteName: string, payload: any, _rawToken: any)
		if remoteName ~= "CombatInput" then
			return
		end
		if DashDefs.IsDashAction(payload.action) and payload.phase == "Began" then
			-- Prediction only runs for requests the client has enough state to
			-- consider legal (DashMath.CanPredict mirrors the server checks).
			-- Ineligible requests are still sent; a server-side accept (e.g. a
			-- buffered flush) starts a session via ActionConfirmed.
			local variant = DashMath.ResolveVariant(payload.moveInput, payload.action)
			local eligible, why = DashMath.CanPredict({
				actionState = StateController:GetActionState(),
				stunned = StateController:HasStatus("Stunned"),
				ragdolled = StateController:HasStatus("Ragdolled"),
				blockstun = StateController:HasStatus("Blockstun"),
				airborne = isAirborne(),
				airDashesUsed = _airDashesUsed,
				now = os.clock(),
				groupReadyAt = _groupReadyAt,
				variantReadyAt = _variantReadyAt[variant] or 0,
				hasActiveSession = _session ~= nil,
			})
			local decision = _reconcile:OnRequestSent(payload.seq, payload.moveInput, os.clock(), eligible)
			if decision == "predict" then
				beginSession(payload.seq, payload.moveInput, nil, payload.action)
			else
				Log.Debug("DashController", "prediction skipped", { seq = payload.seq, reason = why })
			end
		end
	end)

	CombatInputController.ActionConfirmed:Connect(function(seq: number, action: string?, result: any)
		if DashDefs.IsDashAction(action) then
			local decision = _reconcile:OnAccepted(seq, result and result.moveId or nil, activeSeq())
			if decision == "confirm" then
				-- Refresh the mirrored cooldowns at acceptance time: the server
				-- started them no earlier than now, so the local timers stay
				-- conservative under any latency.
				_refunds[seq] = nil
				local session = _session
				if session then
					markCooldowns(session.variant, session.def)
				end
			elseif decision == "start" or decision == "supersede" then
				-- Queued earlier (not predicted); server accepted, e.g. on a
				-- buffered flush. Start the session now. If a different
				-- session is live the server is executing THIS dash, so the
				-- live one is stale — hand it off through the decel ramp.
				if decision == "supersede" then
					interrupt()
				end
				local rec = _reconcile:Get(seq)
				beginSession(seq, rec and rec.moveInput or nil, result and result.moveId or nil, action)
			end
		elseif action == "LightAttack" and _session then
			interrupt()
		end
	end)

	CombatInputController.ActionBuffered:Connect(function(seq: number, action: string?, _result: any)
		if not DashDefs.IsDashAction(action) then
			return
		end
		local decision = _reconcile:OnBuffered(seq, activeSeq())
		if decision == "rewind" then
			Log.Debug("DashController", "rewind", { seq = seq, reason = "Buffered" })
			rewindHorizontal()
			applyRefund(seq)
		end
	end)

	CombatInputController.ActionDenied:Connect(function(seq: number, action: string?, reason: any)
		if not DashDefs.IsDashAction(action) then
			return
		end
		local rec = _reconcile:Get(seq)
		local root = getRoot()
		local decision = _reconcile:OnDenied(seq, reason, activeSeq(), {
			now = os.clock(),
			epoch = _epoch,
			currentPos = root and root.Position or nil,
			timeout = InputProtocol.ResultTimeoutSeconds,
		})
		if decision == "rewind" then
			Log.Debug("DashController", "rewind", { seq = seq, reason = tostring(reason) })
			rewindHorizontal()
			applyRefund(seq)
		elseif decision == "rewindFinished" then
			-- The prediction already completed locally but never executed
			-- server-side: the reconcile proved the root is still inside this
			-- dash's own footprint, so restore its start on the horizontal
			-- plane (height is never rolled back).
			Log.Debug("DashController", "rewind", { seq = seq, reason = tostring(reason), late = true })
			applyRefund(seq)
			if root and rec and rec.startPos then
				local pos = root.Position
				root.CFrame = CFrame.new(rec.startPos.X, pos.Y, rec.startPos.Z) * root.CFrame.Rotation
				local v = root.AssemblyLinearVelocity
				root.AssemblyLinearVelocity = Vector3.new(0, v.Y, 0)
			end
		elseif decision == "stop" then
			_refunds[seq] = nil
			hardStop(root)
		elseif
			-- A finished prediction denied outside the rewind bounds still
			-- never executed server-side: refund its budget even though the
			-- position stands. Timeout/Reset carry no verdict — no refund.
			rec ~= nil
			and rec.state == "finished"
			and reason ~= "Timeout"
			and reason ~= "Reset"
		then
			applyRefund(seq)
		end
	end)

	-- The server ended a dash session early (correction, cancel, stun,
	-- death). A violation already restored the root server-side, so the
	-- client hard-stops; every other early end decelerates. The request seq
	-- ensures only the matching session is closed.
	Net.OnClientEvent("DashSessionEnded", function(msg: any)
		if typeof(msg) ~= "table" then
			return
		end
		local decision = _reconcile:OnServerEnded(msg.requestSeq, msg.reason, activeSeq())
		if decision == "hardStop" then
			hardStop(getRoot())
		elseif decision == "interrupt" then
			interrupt()
		end
	end)

	StateController.LocalStateChanged:Connect(function(attribute: string, value: any)
		if not _session then
			return
		end
		if attribute == "Stunned" and value == true then
			interrupt()
		elseif attribute == "Ragdolled" and value == true then
			hardStop(getRoot())
			-- Ragdoll is a new movement authority: bump the epoch after the
			-- finish is recorded so a late denial for the dash just ended can
			-- never rewind ragdoll motion.
			_epoch += 1
		end
	end)

	StateController.LocalCharacterRemoving:Connect(function()
		hardStop(nil)
		_reconcile:Clear()
		_groupReadyAt = 0
		_variantReadyAt = {}
		_airDashesUsed = 0
		_refunds = {}
	end)

	-- PreSimulation: the camera basis captured in RenderStepped drives the
	-- same frame's physics step instead of lagging it by one frame.
	RunService.PreSimulation:Connect(function(dt: number)
		_reconcile:Prune(os.clock(), InputProtocol.ResultTimeoutSeconds)
		-- Refunds live and die with their request record.
		for seq in pairs(_refunds) do
			if not _reconcile:Get(seq) then
				_refunds[seq] = nil
			end
		end
		-- Mirror of the DashService air-dash reset: landing with no active
		-- session restores the air-dash budget.
		if not _session and not isAirborne() then
			_airDashesUsed = 0
		end
		stepSession(dt)
	end)
end

return DashController
