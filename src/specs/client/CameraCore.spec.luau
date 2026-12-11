--# selene: allow(undefined_variable)
--!strict

local CameraCore = require(script.Parent.Parent.Controllers.Camera.CameraCore)

return function()
	local function vApprox(a: Vector3, b: Vector3, tol: number): boolean
		return (a - b).Magnitude <= tol
	end

	describe("CameraCore.PlanarBasisFromYaw + ResolveMovementDirection", function()
		-- Camera orientation convention: forward = (-sin yaw, 0, -cos yaw).
		local cases = {
			{ yaw = 0, forward = Vector3.new(0, 0, -1), right = Vector3.new(1, 0, 0) },
			{ yaw = math.pi / 2, forward = Vector3.new(-1, 0, 0), right = Vector3.new(0, 0, -1) },
			{ yaw = math.pi, forward = Vector3.new(0, 0, 1), right = Vector3.new(-1, 0, 0) },
			{ yaw = 3 * math.pi / 2, forward = Vector3.new(1, 0, 0), right = Vector3.new(0, 0, 1) },
		}

		for _, c in ipairs(cases) do
			it(`maps W at yaw {math.deg(c.yaw)}deg to camera forward`, function()
				local basis = CameraCore.PlanarBasisFromYaw(c.yaw)
				expect(vApprox(basis.forward, c.forward, 1e-4)).to.equal(true)
				expect(vApprox(basis.right, c.right, 1e-4)).to.equal(true)

				local dir = CameraCore.ResolveMovementDirection(Vector2.new(0, 1), basis)
				expect(vApprox(dir, c.forward, 1e-4)).to.equal(true)
				expect(dir.Y).to.equal(0)
				expect(math.abs(dir.Magnitude - 1) < 1e-4).to.equal(true)
			end)

			it(`maps S/A/D at yaw {math.deg(c.yaw)}deg`, function()
				local basis = CameraCore.PlanarBasisFromYaw(c.yaw)
				expect(vApprox(CameraCore.ResolveMovementDirection(Vector2.new(0, -1), basis), -c.forward, 1e-4)).to.equal(
					true
				)
				expect(vApprox(CameraCore.ResolveMovementDirection(Vector2.new(1, 0), basis), c.right, 1e-4)).to.equal(
					true
				)
				expect(vApprox(CameraCore.ResolveMovementDirection(Vector2.new(-1, 0), basis), -c.right, 1e-4)).to.equal(
					true
				)
			end)
		end

		it("normalizes diagonals and discards analog magnitude", function()
			local basis = CameraCore.PlanarBasisFromYaw(0)
			local d1 = CameraCore.ResolveMovementDirection(Vector2.new(1, 1), basis)
			local d2 = CameraCore.ResolveMovementDirection(Vector2.new(0.3, 0.3), basis)
			expect(vApprox(d1, d2, 1e-6)).to.equal(true)
			expect(math.abs(d1.Magnitude - 1) < 1e-4).to.equal(true)
			expect(vApprox(d1, Vector3.new(1, 0, -1).Unit, 1e-4)).to.equal(true)
		end)

		it("zero input resolves to camera-planar forward", function()
			local basis = CameraCore.PlanarBasisFromYaw(math.pi / 4)
			expect(CameraCore.ResolveMovementDirection(Vector2.zero, basis)).to.equal(basis.forward)
		end)
	end)

	describe("CameraCore.YawFromLookVector", function()
		it("recovers yaw from flat look vectors", function()
			expect(CameraCore.YawFromLookVector(Vector3.new(0, 0, -1), Vector3.yAxis, 99)).to.near(0, 1e-4)
			expect(CameraCore.YawFromLookVector(Vector3.new(-1, 0, 0), Vector3.yAxis, 99)).to.near(math.pi / 2, 1e-4)
			expect(CameraCore.YawFromLookVector(Vector3.new(0, 0, 1), Vector3.yAxis, 99)).to.near(math.pi, 1e-4)
		end)

		it("handles near-vertical pitch via the up vector", function()
			-- Looking straight down with up = -Z: yaw should recover to 0.
			local yaw = CameraCore.YawFromLookVector(Vector3.new(0, -1, 0), Vector3.new(0, 0, -1), 99)
			expect(yaw).to.near(0, 1e-4)
		end)

		it("falls back to lastYaw when degenerate", function()
			local yaw = CameraCore.YawFromLookVector(Vector3.new(0, -1, 0), Vector3.new(0, 0, 0.00001), 1.234)
			expect(yaw).to.equal(1.234)
		end)
	end)

	describe("CameraCore.BlendPose", function()
		it("returns endpoints at t=0 and t=1", function()
			local a = CFrame.new(0, 0, 0)
			local b = CFrame.new(10, 0, 0)
			expect(CameraCore.BlendPose(a, b, 0).Position).to.equal(a.Position)
			expect(CameraCore.BlendPose(a, b, 1).Position).to.equal(b.Position)
		end)
	end)
end
