--!strict

-- CameraController: camera-planar basis provider plus an effects/cinematic
-- layer on top of the stock Roblox camera.
--
-- Ownership:
--   * The stock Roblox PlayerModule camera (CameraType.Custom) owns the base
--     pose, zoom, occlusion, look input, MouseBehavior/MouseIcon, and shift
--     lock (StarterPlayer.EnableMouseLockOption = true).
--   * This is the only PROJECT module that writes Workspace.CurrentCamera
--     properties: CameraType (Scriptable only while a camera mode wins),
--     CFrame/Focus (mode poses, the effects layer, blends), and FieldOfView.
--   * The only project module that writes UserGameSettings.RotationType,
--     set-once/restore-once for camera-relative body facing. No project module
--     writes MouseBehavior/MouseIconEnabled/MouseIcon or CameraSubject.
--
-- Two orientations are kept separate:
--   * Control  (yaw/pitch derived from the PRE-EFFECT camera pose, frozen
--     while a scripted mode wins) -- gameplay intent: GetControlYaw/Pitch,
--     GetPlanarForward/Right, ResolveMovementDirection.
--   * Rendered (stock pose + mode + effects + blend) -- what is written to
--     CurrentCamera. Presentation only; gameplay must never read it.
--
-- The stock camera integrates rotation input from CurrentCamera.CFrame every
-- frame, so two render steps keep it honest:
--   * JJKCameraPre  (Camera.Value - 1): restores the clean stock CFrame saved
--     last frame, so the stock update never sees leftover effect rotation.
--   * JJKCameraPost (Camera.Value + 1): reads the fresh stock pose, derives
--     the control basis, then applies modes/effects/blend and writes the pose.
--
-- All durations are real (unscaled) seconds.

local CameraController = {}
CameraController.Name = "CameraController"
CameraController.Dependencies = { "StateController" }

local RunService = game:GetService("RunService")
local Players = game:GetService("Players")
local Workspace = game:GetService("Workspace")
local UserGameSettings = UserSettings():GetService("UserGameSettings")

local Signal = require(game.ReplicatedStorage.Packages.Signal)
local Loader = require(game.ReplicatedStorage.Shared.Framework.Loader)
local Log = require(game.ReplicatedStorage.Shared.Framework.Log)
local CameraCore = require(script.Parent.Camera.CameraCore)

local _localPlayer = Players.LocalPlayer
local Defaults = CameraCore.Defaults

export type Handle = { Cancel: (self: any) -> (), IsActive: (self: any) -> boolean }

-- ---------------------------------------------------------------------------
-- State
-- ---------------------------------------------------------------------------

-- Control state (logical, no effects).
local _controlYaw = 0
local _controlPitch = 0

-- Runtime tunables.
local _baseFOV = Defaults.BaseFOV
local _motionScale = 1

-- Rendered state.
local _rendered: CFrame = CFrame.new()
local _lastFOV = Defaults.BaseFOV

-- The clean stock-camera CFrame saved by the post step and handed back by the
-- pre step. Nil while the camera is Scriptable (stock camera inactive).
local _stockBase: CFrame? = nil

-- Character lifecycle.
local _character: Model? = nil
local _root: BasePart? = nil
local _humanoid: Humanoid? = nil
local _gen = 0

-- Camera-relative facing requests (handle -> reason). While any reason is
-- active the character rotates with the camera yaw.
local _facingReasons: { [any]: string } = {}
local _facingSaved: Enum.RotationType? = nil
local _facingWritten: Enum.RotationType? = nil

-- Effects and modes (pure mixers owned here).
local _effects: CameraCore.EffectMixer? = nil
local _modes: any = nil
local _lastWinner: any = nil
local _leavingMode: any = nil
local _blend: { from: CFrame, fromFOV: number, t: number, dur: number }? = nil

CameraController.CharacterGenerationChanged = Signal.new()

-- ---------------------------------------------------------------------------
-- Helpers
-- ---------------------------------------------------------------------------

local function camera(): Camera?
	return Workspace.CurrentCamera
end

local function refreshCharacterParts()
	if not _character then
		_root = nil
		_humanoid = nil
		return
	end
	if not _root or not _root.Parent then
		_root = _character:FindFirstChild("HumanoidRootPart") :: BasePart?
	end
	if not _humanoid or not _humanoid.Parent then
		_humanoid = _character:FindFirstChildOfClass("Humanoid")
	end
end

-- Facing writes are set-once/restore-once, never per-frame. The stock
-- CameraModule's restoreRotationType() only reverts values it still owns, so a
-- one-shot write from us composes cleanly: with shift lock on, our CameraRelative
-- write is a no-op value-wise and release restores it; if shift lock toggles
-- mid-request and changes RotationType away from our write, we leave the new
-- value alone on release.
local function applyFacing()
	if _facingWritten then
		return
	end
	_facingSaved = UserGameSettings.RotationType
	_facingWritten = Enum.RotationType.CameraRelative
	pcall(function()
		UserGameSettings.RotationType = Enum.RotationType.CameraRelative
	end)
end

local function releaseFacing()
	if not _facingWritten then
		return
	end
	if UserGameSettings.RotationType == _facingWritten and _facingSaved then
		pcall(function()
			UserGameSettings.RotationType = _facingSaved :: Enum.RotationType
		end)
	end
	_facingSaved = nil
	_facingWritten = nil
end

local function onCharacterAdded(character: Model)
	_character = character
	_root = nil
	_humanoid = nil
	refreshCharacterParts()

	_gen += 1
	CameraController.CharacterGenerationChanged:Fire(_gen)
	if _effects then
		_effects:InvalidateGeneration(_gen)
	end

	-- The stock camera re-aims at the new character on its own; drop the saved
	-- base so the pre step cannot restore a stale pose across the respawn.
	_stockBase = nil
end

local function onCharacterRemoving()
	_character = nil
	_root = nil
	_humanoid = nil
	if _modes then
		_modes:CancelNonPersistent()
	end
	table.clear(_facingReasons)
	releaseFacing()
	_stockBase = nil
	-- The stock camera intentionally keeps its last pose until the next spawn
	-- (a proper death camera is future work).
end

-- ---------------------------------------------------------------------------
-- Frame update
-- ---------------------------------------------------------------------------

-- Runs before the stock camera update: give it back the clean pose it produced
-- last frame so leftover effect rotation is never adopted as its orientation.
local function preStep()
	local cam = camera()
	if not cam then
		return
	end
	if _stockBase and cam.CameraType ~= Enum.CameraType.Scriptable then
		cam.CFrame = _stockBase
	end
end

local function postStep(dt: number)
	dt = math.min(dt, Defaults.MaxDt)
	local now = os.clock()
	local cam = camera()
	if not cam then
		return
	end

	local winner = _modes and _modes:Winner() or nil
	local winnerMode = winner and winner.mode or nil

	-- Winner change -> start a blend from the live rendered pose.
	if winner ~= _lastWinner then
		local leaving = _lastWinner and _lastWinner.mode or _leavingMode
		local duration = 0
		if winnerMode then
			duration = winnerMode.blendIn
		elseif leaving then
			duration = leaving.blendOut
		end
		if duration and duration > 0 then
			_blend = { from = _rendered, fromFOV = _lastFOV, t = 0, dur = duration }
		else
			_blend = nil
		end
		_leavingMode = _lastWinner and _lastWinner.mode or nil
		_lastWinner = winner
	end

	refreshCharacterParts()

	local baseCFrame: CFrame
	local baseFocus: Vector3
	local modeFOV: number? = nil
	local mask = winnerMode and winnerMode.effectMask or nil
	local scripted = winnerMode ~= nil

	if scripted then
		-- The stock camera deactivates itself on Scriptable.
		if cam.CameraType ~= Enum.CameraType.Scriptable then
			cam.CameraType = Enum.CameraType.Scriptable
		end
		_stockBase = nil
		local result = winnerMode.pose(dt, {
			now = now,
			dt = dt,
			gen = _gen,
			character = _character,
			root = _root,
			humanoid = _humanoid,
		})
		if result == nil then
			-- Target loss / end of cinematic: auto-cancel this mode.
			Log.Warn("CameraController", "camera mode auto-cancelled (nil pose)", { name = winnerMode.name })
			if winnerMode.onInterrupted then
				task.spawn(winnerMode.onInterrupted)
			end
			_modes:Remove(winner)
			winner = nil
			winnerMode = nil
			mask = nil
			scripted = false
		else
			baseCFrame = result.cframe
			baseFocus = result.focus or (result.cframe.Position + result.cframe.LookVector * 10)
			modeFOV = result.fov
		end
	end

	if not scripted then
		if cam.CameraType == Enum.CameraType.Scriptable then
			cam.CameraType = Enum.CameraType.Custom
		end
		-- The stock camera already wrote this frame's pose at Camera.Value.
		baseCFrame = cam.CFrame
		baseFocus = cam.Focus.Position
		_stockBase = baseCFrame
		-- Control basis from the PRE-EFFECT pose so effects never leak into
		-- gameplay direction.
		local look = baseCFrame.LookVector
		_controlYaw = CameraCore.YawFromLookVector(look, baseCFrame.UpVector, _controlYaw)
		_controlPitch = math.asin(math.clamp(look.Y, -1, 1))
	end

	-- Compose effects (rebuilt from base; never reads previous camera state).
	local comp = _effects and _effects:Compose(now, _motionScale) or nil
	local fovDelta = 0
	local offsetCamera = Vector3.zero
	local offsetWorld = Vector3.zero
	local eulerDeg = Vector3.zero
	local shakeOffset = Vector3.zero
	local shakeEuler = Vector3.zero
	if comp then
		if not mask or mask.fov ~= false then
			fovDelta = comp.fovDelta
		end
		if not mask or mask.offset ~= false then
			offsetCamera = comp.offsetCamera
			offsetWorld = comp.offsetWorld
		end
		if not mask or mask.rotation ~= false then
			eulerDeg = comp.eulerDeg
		end
		if not mask or mask.shake ~= false then
			shakeOffset = comp.shakeOffset
			shakeEuler = comp.shakeEulerDeg
		end
	end

	-- Position effects (camera-local use the BASE orientation).
	local pos = baseCFrame.Position + baseCFrame.Rotation * (offsetCamera + shakeOffset) + offsetWorld

	-- Rotation effects applied about the final camera position.
	local rot = baseCFrame.Rotation
		* CFrame.fromEulerAnglesYXZ(
			math.rad(eulerDeg.X + shakeEuler.X),
			math.rad(eulerDeg.Y + shakeEuler.Y),
			math.rad(eulerDeg.Z + shakeEuler.Z)
		)

	local finalCFrame = CFrame.new(pos) * rot
	local finalFOV = math.clamp((modeFOV or _baseFOV) + fovDelta, Defaults.FOVBounds[1], Defaults.FOVBounds[2])

	-- Mode-transition blend: from the captured live pose toward the LIVE target.
	if _blend then
		_blend.t += dt
		local t = math.clamp(_blend.t / _blend.dur, 0, 1)
		finalCFrame = CameraCore.BlendPose(_blend.from, finalCFrame, t)
		finalFOV = _blend.fromFOV + (finalFOV - _blend.fromFOV) * CameraCore.Smoothstep(t)
		if t >= 1 then
			_blend = nil
		end
	end

	cam.CFrame = finalCFrame
	cam.FieldOfView = finalFOV
	if scripted then
		cam.Focus = CFrame.new(baseFocus)
	end

	_rendered = finalCFrame
	_lastFOV = finalFOV
end

-- ---------------------------------------------------------------------------
-- Loader lifecycle
-- ---------------------------------------------------------------------------

function CameraController:OnStart()
	local StateController = Loader.GetService("StateController") :: any

	local effects = CameraCore.Effects.new(os.clock)
	_effects = effects
	effects:SetOnEvicted(function(effect: any)
		Log.Warn("CameraController", "camera effect evicted (32-effect bound)", {
			owner = effect.owner,
			kind = effect.kind,
		})
	end)
	_modes = CameraCore.Modes.new()

	StateController.LocalCharacterAdded:Connect(onCharacterAdded)
	StateController.LocalCharacterRemoving:Connect(onCharacterRemoving)

	RunService:BindToRenderStep("JJKCameraPre", Enum.RenderPriority.Camera.Value - 1, preStep)
	RunService:BindToRenderStep("JJKCameraPost", Enum.RenderPriority.Camera.Value + 1, postStep)

	if _localPlayer and _localPlayer.Character then
		onCharacterAdded(_localPlayer.Character)
	end
end

-- ---------------------------------------------------------------------------
-- Public API
-- ---------------------------------------------------------------------------

-- Control basis (logical, NO effects). Gameplay intent reads these.

function CameraController:GetControlYaw(): number
	return _controlYaw
end

function CameraController:GetControlPitch(): number
	return _controlPitch
end

function CameraController:GetPlanarForward(): Vector3
	return CameraCore.PlanarBasisFromYaw(_controlYaw).forward
end

function CameraController:GetPlanarRight(): Vector3
	return CameraCore.PlanarBasisFromYaw(_controlYaw).right
end

-- Resolves input-space move intent to a world-space planar unit direction.
-- Zero input -> camera-planar forward. Never affected by effects or modes.
function CameraController:ResolveMovementDirection(moveInput: Vector2): Vector3
	return CameraCore.ResolveMovementDirection(moveInput, CameraCore.PlanarBasisFromYaw(_controlYaw))
end

-- Rendered pose (WITH effects/modes). Presentation only -- never use for
-- gameplay logic.
function CameraController:GetRenderedCFrame(): CFrame
	return _rendered
end

-- Clean stock-camera pose captured by the post step (nil while Scriptable).
-- Presentation/diagnostic only -- never a source of gameplay truth.
function CameraController:GetStockBaseCFrame(): CFrame?
	return _stockBase
end

-- Pushes a camera-relative body-facing reason; while any reason is active the
-- character's rotation type is CameraRelative so the body tracks the camera
-- yaw. Cancel the handle to lift. The RotationType write is applied once and
-- restored once -- see applyFacing/releaseFacing.
function CameraController:RequestCameraRelativeFacing(reason: string): Handle
	local handle: any = {}
	_facingReasons[handle] = reason
	applyFacing()
	function handle.Cancel()
		if _facingReasons[handle] == nil then
			return
		end
		_facingReasons[handle] = nil
		if next(_facingReasons) == nil then
			releaseFacing()
		end
	end
	function handle.IsActive(): boolean
		return _facingReasons[handle] ~= nil
	end
	return handle :: Handle
end

function CameraController:IsCameraRelativeFacingRequested(): boolean
	return next(_facingReasons) ~= nil
end

function CameraController:SetBaseFOV(fov: number)
	_baseFOV = math.clamp(fov, Defaults.FOVBounds[1], Defaults.FOVBounds[2])
end

function CameraController:GetBaseFOV(): number
	return _baseFOV
end

-- Effects (handles are stamped with the current character generation;
-- non-persistent effects are invalidated on respawn).

local function stampGen(spec: any): any
	local s = table.clone(spec)
	s.gen = _gen
	return s
end

function CameraController:AddFOVEffect(spec: CameraCore.EffectSpec): CameraCore.EffectHandle
	return (_effects :: CameraCore.EffectMixer):AddFOV(stampGen(spec))
end

function CameraController:AddOffset(spec: CameraCore.EffectSpec): CameraCore.EffectHandle
	return (_effects :: CameraCore.EffectMixer):AddOffset(stampGen(spec))
end

function CameraController:AddRotation(spec: CameraCore.EffectSpec): CameraCore.EffectHandle
	return (_effects :: CameraCore.EffectMixer):AddRotation(stampGen(spec))
end

function CameraController:Shake(spec: CameraCore.EffectSpec): CameraCore.EffectHandle
	return (_effects :: CameraCore.EffectMixer):Shake(stampGen(spec))
end

function CameraController:Impulse(spec: CameraCore.EffectSpec): CameraCore.EffectHandle
	return (_effects :: CameraCore.EffectMixer):Impulse(stampGen(spec))
end

function CameraController:Recoil(spec: CameraCore.EffectSpec): CameraCore.EffectHandle
	return (_effects :: CameraCore.EffectMixer):Recoil(stampGen(spec))
end

function CameraController:CancelEffectsByOwner(owner: string)
	(_effects :: CameraCore.EffectMixer):CancelByOwner(owner)
end

-- Motion scale (accessibility): 0 disables respecting effects (shake, pulses).
function CameraController:SetMotionScale(scale: number)
	_motionScale = math.clamp(scale, 0, 1)
end

function CameraController:GetMotionScale(): number
	return _motionScale
end

-- Modes.

function CameraController:PushMode(mode: CameraCore.CameraMode): CameraCore.ModeHandle
	return _modes:Push(mode)
end

function CameraController:CancelModesByOwner(owner: string)
	_modes:CancelByOwner(owner)
end

function CameraController:GetActiveModeName(): string
	local winner = _modes and _modes:Winner()
	return if winner then winner.mode.name else "Gameplay"
end

-- Convenience wrapper: pushes a priority-100 scripted mode. The stock camera
-- is inactive while any mode wins, so look input is implicitly suppressed;
-- `allowLookInput` is accepted for compatibility but has no runtime effect.
function CameraController:StartCinematic(spec: {
	pose: (dt: number, ctx: any) -> { cframe: CFrame, fov: number?, focus: Vector3? }?,
	owner: string?,
	allowLookInput: boolean?,
	effectMask: any?,
	blendIn: number?,
	blendOut: number?,
	persistent: boolean?,
	onInterrupted: (() -> ())?,
}): CameraCore.ModeHandle
	local mask = spec.effectMask or { fov = true, offset = true, rotation = true, shake = false }
	return self:PushMode({
		name = "Cinematic",
		priority = 100,
		owner = spec.owner or "Cinematic",
		pose = spec.pose,
		allowLookInput = if spec.allowLookInput == nil then false else spec.allowLookInput,
		effectMask = mask,
		blendIn = spec.blendIn or 0.4,
		blendOut = spec.blendOut or 0.4,
		persistent = spec.persistent == true,
		onInterrupted = spec.onInterrupted,
	})
end

-- Studio-only test hook: pushes a simple orbit cinematic around the character.
if RunService:IsStudio() then
	function CameraController:_PushTestCinematic(duration: number?)
		local t0 = os.clock()
		local dur = duration or 2.5
		return self:StartCinematic({
			owner = "TestCinematic",
			pose = function(_dt: number, ctx: any): { cframe: CFrame, fov: number?, focus: Vector3? }?
				if os.clock() - t0 > dur then
					return nil
				end
				local root = ctx.root
				if not root then
					return nil
				end
				local angle = (os.clock() - t0) * 1.2
				local pos = root.Position + Vector3.new(math.sin(angle) * 10, 5, math.cos(angle) * 10)
				return { cframe = CFrame.lookAt(pos, root.Position), fov = 55 }
			end,
		})
	end
end

return CameraController
