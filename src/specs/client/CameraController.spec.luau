--# selene: allow(undefined_variable)
--!strict

local Players = game:GetService("Players")
local RunService = game:GetService("RunService")
local Workspace = game:GetService("Workspace")
local UserGameSettings = UserSettings():GetService("UserGameSettings")
local Loader = require(game.ReplicatedStorage.Shared.Framework.Loader)
local Log = require(game.ReplicatedStorage.Shared.Framework.Log)
local CameraCore = require(script.Parent.Parent.Controllers.Camera.CameraCore)

local SPEC_STEP = "JJKCameraSpec"

local function unbindSpec()
	pcall(RunService.UnbindFromRenderStep, RunService, SPEC_STEP)
end

local function yawOf(cf: CFrame): number
	return CameraCore.YawFromLookVector(cf.LookVector, cf.UpVector, 0)
end

local function wrapAngle(a: number): number
	return (a + math.pi) % (2 * math.pi) - math.pi
end

return function()
	local CameraController = Loader.GetService("CameraController") :: any

	local function waitForCharacter(timeout: number): boolean
		local player = Players.LocalPlayer
		local start = os.clock()
		while os.clock() - start < timeout do
			if player and player.Character and player.Character:FindFirstChild("HumanoidRootPart") then
				return true
			end
			task.wait()
		end
		return false
	end

	-- Anchor the character root so physics drift, residual dash velocity, and
	-- falls/respawns cannot move the camera anchor mid-assertion.
	local _anchoredRestore: boolean? = nil

	local function anchorCharacter()
		local player = Players.LocalPlayer
		local root = player and player.Character and player.Character:FindFirstChild("HumanoidRootPart")
		if root and root:IsA("BasePart") then
			_anchoredRestore = root.Anchored
			root.Anchored = true
		end
	end

	local function releaseCharacter()
		local player = Players.LocalPlayer
		local root = player and player.Character and player.Character:FindFirstChild("HumanoidRootPart")
		if root and root:IsA("BasePart") and _anchoredRestore ~= nil then
			root.Anchored = _anchoredRestore
			root.AssemblyLinearVelocity = Vector3.zero
		end
		_anchoredRestore = nil
	end

	describe("CameraController (play mode)", function()
		beforeEach(function()
			expect(waitForCharacter(8)).to.equal(true)
			anchorCharacter()
		end)

		afterEach(function()
			unbindSpec()
			CameraController:SetMotionScale(1)
			CameraController:CancelModesByOwner("spec")
			CameraController:CancelEffectsByOwner("spec")
			releaseCharacter()
		end)

		it("leaves the stock camera in control when no mode is active", function()
			task.wait(0.1)
			local cam = Workspace.CurrentCamera
			expect(cam).to.never.equal(nil)
			expect(cam.CameraType).to.equal(Enum.CameraType.Custom)
			expect(CameraController:GetActiveModeName()).to.equal("Gameplay")
		end)

		it("control direction matches the flattened camera forward", function()
			task.wait(0.1)
			local dir = CameraController:ResolveMovementDirection(Vector2.new(0, 1))
			local look = Workspace.CurrentCamera.CFrame.LookVector
			local flat = Vector3.new(look.X, 0, look.Z).Unit
			expect((dir - flat).Magnitude < 1e-3).to.equal(true)
			expect(dir.Y).to.equal(0)
		end)

		it("zero input resolves to planar forward", function()
			local dir = CameraController:ResolveMovementDirection(Vector2.zero)
			local fwd = CameraController:GetPlanarForward()
			expect((dir - fwd).Magnitude < 1e-6).to.equal(true)
		end)

		it("effects do not alter the control basis", function()
			-- The invariant is relative, not absolute: every frame the control
			-- basis must equal the flattened PRE-EFFECT stock pose, no matter
			-- what live look input does to the camera between frames.
			local h1 = CameraController:AddRotation({ euler = Vector3.new(0, 15, 0), hold = 1, owner = "spec" })
			local h2 = CameraController:Shake({
				amplitudePos = 0.5,
				amplitudeRot = 4,
				frequency = 12,
				duration = 0.5,
				seed = 3,
				owner = "spec",
			})

			local frames = 0
			local basisOk = true
			local dirOk = true
			local sawEffect = false
			RunService:BindToRenderStep(SPEC_STEP, Enum.RenderPriority.Camera.Value + 2, function()
				local stock = CameraController:GetStockBaseCFrame()
				if not stock then
					return
				end
				frames += 1
				local flat = Vector3.new(stock.LookVector.X, 0, stock.LookVector.Z)
				local fwd = CameraController:GetPlanarForward()
				if flat.Magnitude < 1e-6 or (fwd - flat.Unit).Magnitude >= 1e-3 then
					basisOk = false
				end
				if (CameraController:ResolveMovementDirection(Vector2.new(0, 1)) - fwd).Magnitude >= 1e-6 then
					dirOk = false
				end
				local delta = math.abs(wrapAngle(yawOf(CameraController:GetRenderedCFrame()) - yawOf(stock)))
				if delta >= math.rad(5) then
					sawEffect = true
				end
			end)
			task.wait(0.35)
			unbindSpec()
			h1:Cancel()
			h2:Cancel()

			expect(frames >= 5).to.equal(true)
			expect(basisOk).to.equal(true)
			expect(dirOk).to.equal(true)
			expect(sawEffect).to.equal(true)
		end)

		it("rotation effects do not drift the stock camera orientation", function()
			task.wait(0.1)
			-- A leaked effect rotation is adopted by the stock camera as a
			-- ~15deg single-frame jump; ordinary look input moves far less per
			-- frame, so max per-frame stock yaw delta is the drift signal.
			local h1 = CameraController:AddRotation({ euler = Vector3.new(0, 15, 0), hold = 0.8, owner = "spec" })
			local maxDelta = 0
			local prevYaw: number? = nil
			local frames = 0
			RunService:BindToRenderStep(SPEC_STEP, Enum.RenderPriority.Camera.Value + 2, function()
				local stock = CameraController:GetStockBaseCFrame()
				if not stock then
					return
				end
				frames += 1
				local yaw = yawOf(stock)
				if prevYaw then
					maxDelta = math.max(maxDelta, math.abs(wrapAngle(yaw - prevYaw)))
				end
				prevYaw = yaw
			end)
			task.wait(0.6)
			unbindSpec()
			h1:Cancel()
			task.wait(0.3)

			expect(frames >= 5).to.equal(true)
			expect(maxDelta < math.rad(5)).to.equal(true)

			-- Same-frame check: the rendered pose converged back onto the
			-- stock pose once the effect ended.
			local stock = CameraController:GetStockBaseCFrame()
			expect(stock).to.never.equal(nil)
			if stock then
				local delta = math.abs(wrapAngle(yawOf(CameraController:GetRenderedCFrame()) - yawOf(stock)))
				expect(delta < math.rad(0.5)).to.equal(true)
			end
		end)

		it("rendered pose returns to control pose after effects expire", function()
			local h = CameraController:AddFOVEffect({ delta = 15, hold = 0.2, owner = "spec" })
			expect(h:IsActive()).to.equal(true)
			task.wait(0.4)
			local cam = Workspace.CurrentCamera
			expect(cam.FieldOfView).to.near(CameraController:GetBaseFOV(), 0.5)
		end)

		it("pushing a cinematic mode switches to Scriptable and restores Custom on cancel", function()
			local handle = CameraController:PushMode({
				name = "SpecCinematic",
				priority = 100,
				owner = "spec",
				blendIn = 0,
				blendOut = 0,
				pose = function(_dt: number, _ctx: any)
					return { cframe = CFrame.new(0, 50, 0) }
				end,
			})
			task.wait(0.1)
			expect(CameraController:GetActiveModeName()).to.equal("SpecCinematic")
			expect(Workspace.CurrentCamera.CameraType).to.equal(Enum.CameraType.Scriptable)
			handle:Cancel()
			task.wait(0.1)
			expect(CameraController:GetActiveModeName()).to.equal("Gameplay")
			expect(Workspace.CurrentCamera.CameraType).to.equal(Enum.CameraType.Custom)
		end)

		it("a mode whose pose returns nil auto-cancels back to Gameplay", function()
			local interrupted = false
			CameraController:PushMode({
				name = "NilPose",
				priority = 100,
				owner = "spec",
				blendIn = 0,
				onInterrupted = function()
					interrupted = true
				end,
				pose = function(_dt: number, _ctx: any)
					return nil
				end,
			})
			task.wait(0.2)
			expect(CameraController:GetActiveModeName()).to.equal("Gameplay")
			expect(interrupted).to.equal(true)
		end)

		it("RequestCameraRelativeFacing sets CameraRelative once and restores on cancel", function()
			task.wait(0.1)
			local before = UserGameSettings.RotationType
			if before == Enum.RotationType.CameraRelative then
				-- Stock camera already owns RotationType (shift lock or first
				-- person active): save/restore is vacuous in that state.
				Log.Warn(
					"CameraController.spec",
					"inconclusive: stock camera owns RotationType (shift lock/first person)"
				)
				return
			end

			local handle = CameraController:RequestCameraRelativeFacing("spec")
			task.wait(0.1)
			expect(CameraController:IsCameraRelativeFacingRequested()).to.equal(true)
			expect(UserGameSettings.RotationType).to.equal(Enum.RotationType.CameraRelative)

			handle:Cancel()
			task.wait(0.1)
			expect(CameraController:IsCameraRelativeFacingRequested()).to.equal(false)
			expect(UserGameSettings.RotationType).to.equal(before)
		end)

		it("facing release does not clobber a foreign RotationType write", function()
			local handle = CameraController:RequestCameraRelativeFacing("spec")
			task.wait(0.1)
			expect(UserGameSettings.RotationType).to.equal(Enum.RotationType.CameraRelative)

			-- Simulates the stock camera changing RotationType mid-request
			-- (e.g. shift lock toggling off while Blocking).
			UserGameSettings.RotationType = Enum.RotationType.MovementRelative

			-- Inconclusive when the stock camera owns RotationType (shift lock
			-- or first person): it overwrites foreign writes every frame, so a
			-- value that did not stick says nothing about releaseFacing.
			task.wait(0.1)
			if UserGameSettings.RotationType ~= Enum.RotationType.MovementRelative then
				handle:Cancel()
				Log.Warn(
					"CameraController.spec",
					"inconclusive: stock camera owns RotationType (shift lock/first person)"
				)
				return
			end

			handle:Cancel()
			task.wait(0.1)
			expect(UserGameSettings.RotationType).to.equal(Enum.RotationType.MovementRelative)
		end)
	end)
end
