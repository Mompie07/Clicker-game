--# selene: allow(undefined_variable)
--!strict

local UserInputDriver = require(script.Parent.Parent.Controllers.Input.UserInputDriver)

return function()
	local function approx(a: number, b: number, tol: number): boolean
		return math.abs(a - b) <= tol
	end

	describe("UserInputDriver.KeyNameFor", function()
		it("maps keyboard keys to their KeyCode name", function()
			expect(UserInputDriver.KeyNameFor(Enum.UserInputType.Keyboard, Enum.KeyCode.Q)).to.equal("Q")
			expect(UserInputDriver.KeyNameFor(Enum.UserInputType.Keyboard, Enum.KeyCode.Space)).to.equal("Space")
		end)

		it("maps gamepad buttons to their KeyCode name", function()
			expect(UserInputDriver.KeyNameFor(Enum.UserInputType.Gamepad1, Enum.KeyCode.ButtonR2)).to.equal("ButtonR2")
			expect(UserInputDriver.KeyNameFor(Enum.UserInputType.Gamepad1, Enum.KeyCode.ButtonB)).to.equal("ButtonB")
		end)

		it("maps mouse buttons to their UserInputType name", function()
			expect(UserInputDriver.KeyNameFor(Enum.UserInputType.MouseButton2, Enum.KeyCode.None)).to.equal(
				"MouseButton2"
			)
		end)

		it("maps touch to its UserInputType name", function()
			expect(UserInputDriver.KeyNameFor(Enum.UserInputType.Touch, Enum.KeyCode.None)).to.equal("Touch")
		end)
	end)

	describe("UserInputDriver.ApplyRadialDeadzone", function()
		local dz = UserInputDriver.THUMBSTICK_DEADZONE

		it("zeroes input inside the deadzone", function()
			expect(UserInputDriver.ApplyRadialDeadzone(Vector2.new(0.1, 0), dz)).to.equal(Vector2.zero)
			expect(UserInputDriver.ApplyRadialDeadzone(Vector2.new(0.1, 0.1), dz).Magnitude).to.equal(0)
		end)

		it("rescales just past the deadzone", function()
			-- (0.575, 0): (0.575 - 0.15) / (1 - 0.15) = 0.5
			local v = UserInputDriver.ApplyRadialDeadzone(Vector2.new(0.575, 0), dz)
			expect(approx(v.X, 0.5, 1e-4)).to.equal(true)
			expect(v.Y).to.equal(0)
		end)

		it("clamps rescaled output to magnitude <= 1", function()
			local v = UserInputDriver.ApplyRadialDeadzone(Vector2.new(0.8, 0.8), dz)
			expect(v.Magnitude <= 1 + 1e-6).to.equal(true)
			expect(v.Magnitude > 0.9).to.equal(true)
		end)

		it("preserves direction", function()
			local v = UserInputDriver.ApplyRadialDeadzone(Vector2.new(0, 1), dz)
			expect(approx(v.Unit.Y, 1, 0.001)).to.equal(true)
		end)
	end)

	describe("UserInputDriver.ComputeKbmMoveInput", function()
		local function withKeys(keys: { [Enum.KeyCode]: boolean }): Vector2
			return UserInputDriver.ComputeKbmMoveInput(function(key: Enum.KeyCode)
				return keys[key] == true
			end)
		end

		it("maps WASD to input-space directions (X right, Y forward)", function()
			expect(withKeys({ [Enum.KeyCode.W] = true })).to.equal(Vector2.new(0, 1))
			expect(withKeys({ [Enum.KeyCode.S] = true })).to.equal(Vector2.new(0, -1))
			expect(withKeys({ [Enum.KeyCode.A] = true })).to.equal(Vector2.new(-1, 0))
			expect(withKeys({ [Enum.KeyCode.D] = true })).to.equal(Vector2.new(1, 0))
		end)

		it("normalizes diagonals", function()
			local v = withKeys({ [Enum.KeyCode.W] = true, [Enum.KeyCode.D] = true })
			expect(approx(v.Magnitude, 1, 1e-4)).to.equal(true)
			expect(approx(v.X, math.sqrt(2) / 2, 1e-4)).to.equal(true)
			expect(approx(v.Y, math.sqrt(2) / 2, 1e-4)).to.equal(true)
		end)

		it("returns zero with no keys", function()
			expect(withKeys({})).to.equal(Vector2.zero)
		end)
	end)
end
