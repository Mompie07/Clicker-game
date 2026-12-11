--# selene: allow(undefined_variable)
--!strict

local CameraCore = require(script.Parent.Parent.Controllers.Camera.CameraCore)

return function()
	local t = 0
	local clock = function()
		return t
	end

	describe("CameraCore.Effects composition", function()
		it("sums overlapping FOV deltas and cancels independently", function()
			t = 0
			local fx = CameraCore.Effects.new(clock)
			fx:AddFOV({ delta = 10, hold = 1, owner = "a" })
			fx:AddFOV({ delta = 5, hold = 1, owner = "b" })
			expect(fx:Compose(0, 1).fovDelta).to.near(15, 1e-4)

			fx:CancelByOwner("b")
			expect(fx:Compose(0, 1).fovDelta).to.near(10, 1e-4)
		end)

		it("expires effects independently", function()
			t = 0
			local fx = CameraCore.Effects.new(clock)
			fx:AddFOV({ delta = 10, hold = 0.5, fadeOut = 0, owner = "a" })
			fx:AddFOV({ delta = 5, hold = 5, owner = "b" })
			local c = fx:Compose(1, 1)
			expect(c.fovDelta).to.near(5, 1e-4)
		end)

		it("trapezoid envelope ramps in, holds, and ramps out", function()
			t = 0
			local fx = CameraCore.Effects.new(clock)
			fx:AddFOV({ delta = 10, fadeIn = 0.2, hold = 0.1, fadeOut = 0.2, owner = "a" })
			expect(fx:Compose(0.1, 1).fovDelta).to.near(5, 1e-4)
			expect(fx:Compose(0.25, 1).fovDelta).to.near(10, 1e-4)
			expect(fx:Compose(0.4, 1).fovDelta).to.near(5, 1e-4)
			expect(fx:Compose(0.5, 1).fovDelta).to.near(0, 1e-4)
		end)

		it("cancel fades out from the current weight", function()
			t = 0
			local fx = CameraCore.Effects.new(clock)
			local h = fx:AddFOV({ delta = 10, fadeIn = 1, hold = 10, fadeOut = 0.4, owner = "a" })
			t = 0.5 -- mid fade-in: weight = 0.5
			h:Cancel()
			expect(fx:Compose(0.5, 1).fovDelta).to.near(5, 1e-4)
			expect(fx:Compose(0.6, 1).fovDelta).to.near(5 * 0.75, 1e-4)
			expect(fx:Compose(1.0, 1).fovDelta).to.near(0, 1e-4)
		end)

		it("a same-key effect replaces without double counting", function()
			t = 0
			local fx = CameraCore.Effects.new(clock)
			fx:AddFOV({ delta = 10, hold = math.huge, key = "sprint", owner = "a" })
			fx:AddFOV({ delta = 4, hold = math.huge, key = "sprint", owner = "a" })
			local c = fx:Compose(0, 1)
			expect(c.fovDelta).to.near(4, 1e-4)
			expect(fx:Count()).to.equal(1)
		end)

		it("clamps aggregate fov/offset/rotation bounds", function()
			t = 0
			local fx = CameraCore.Effects.new(clock)
			fx:AddFOV({ delta = 100, hold = math.huge, owner = "a" })
			fx:AddOffset({ offset = Vector3.new(10, 0, 0), space = "Camera", hold = math.huge, owner = "a" })
			fx:AddRotation({ euler = Vector3.new(90, 90, 90), hold = math.huge, owner = "a" })
			local c = fx:Compose(0, 1)
			expect(c.fovDelta).to.equal(40)
			expect(c.offsetCamera.Magnitude).to.near(3, 1e-4)
			expect(c.eulerDeg.X).to.equal(15)
			expect(c.eulerDeg.Y).to.equal(15)
			expect(c.eulerDeg.Z).to.equal(20)
		end)

		it("evicts the oldest non-persistent effect at the 32 bound", function()
			t = 0
			local fx = CameraCore.Effects.new(clock)
			local evicted: any = nil
			fx:SetOnEvicted(function(e: any)
				evicted = e
			end)
			for i = 1, 33 do
				fx:AddFOV({ delta = 1, hold = math.huge, owner = `e{i}` })
			end
			expect(fx:Count()).to.equal(32)
			expect(evicted).to.never.equal(nil)
			expect(evicted.owner).to.equal("e1")
		end)

		it("InvalidateGeneration drops old-gen non-persistent effects only", function()
			t = 0
			local fx = CameraCore.Effects.new(clock)
			fx:AddFOV({ delta = 10, hold = math.huge, gen = 1, owner = "a" })
			fx:AddFOV({ delta = 5, hold = math.huge, gen = 1, persistent = true, owner = "b" })
			fx:InvalidateGeneration(2)
			expect(fx:Compose(0, 1).fovDelta).to.near(5, 1e-4)
			expect(fx:Count()).to.equal(1)
		end)

		it("motionScale zeroes respecting effects only", function()
			t = 0
			local fx = CameraCore.Effects.new(clock)
			fx:AddFOV({ delta = 10, hold = math.huge, owner = "a" })
			fx:AddFOV({ delta = 5, hold = math.huge, owner = "b", respectsMotionScale = false })
			expect(fx:Compose(0, 0).fovDelta).to.near(5, 1e-4)
			expect(fx:Compose(0, 0.5).fovDelta).to.near(10, 1e-4)
		end)
	end)

	describe("CameraCore.Effects shake/impulse/recoil", function()
		it("shake is deterministic for a fixed seed", function()
			t = 0
			local fx = CameraCore.Effects.new(clock)
			fx:Shake({ amplitudePos = 0.5, amplitudeRot = 4, frequency = 12, duration = 0.5, seed = 7 })
			local c = fx:Compose(0.1, 1)
			-- Layered noise can overshoot nominal amplitude slightly (~1.5x).
			expect(c.shakeOffset.Magnitude <= 0.5 * 1.6).to.equal(true)
			expect(c.shakeEulerDeg.Magnitude <= 4 * 1.6).to.equal(true)
			-- Same seed, fresh mixer -> identical output.
			local fx2 = CameraCore.Effects.new(clock)
			fx2:Shake({ amplitudePos = 0.5, amplitudeRot = 4, frequency = 12, duration = 0.5, seed = 7 })
			local c2 = fx2:Compose(0.1, 1)
			expect(c.shakeOffset).to.equal(c2.shakeOffset)
		end)

		it("shake decays to zero at duration", function()
			t = 0
			local fx = CameraCore.Effects.new(clock)
			fx:Shake({ amplitudePos = 0.5, amplitudeRot = 4, frequency = 12, duration = 0.3, seed = 1 })
			local c = fx:Compose(0.31, 1)
			expect(c.shakeOffset.Magnitude < 0.01).to.equal(true)
		end)

		it("impulse decays exponentially", function()
			t = 0
			local fx = CameraCore.Effects.new(clock)
			fx:Impulse({
				direction = Vector3.xAxis,
				space = "World",
				magnitude = 2,
				decay = 6,
				owner = "a",
			})
			local c = fx:Compose(0.1, 1)
			expect(c.offsetWorld.X).to.near(2 * math.exp(-0.6), 1e-4)
		end)

		it("recoil decays exponentially on rotation", function()
			t = 0
			local fx = CameraCore.Effects.new(clock)
			fx:Recoil({ euler = Vector3.new(5, 0, 0), decay = 6, owner = "a" })
			local c = fx:Compose(0.1, 1)
			expect(c.eulerDeg.X).to.near(5 * math.exp(-0.6), 1e-4)
		end)
	end)
end
