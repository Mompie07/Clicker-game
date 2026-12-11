--# selene: allow(undefined_variable)
--!strict

local MovementDefs = require(game.ReplicatedStorage.Shared.Movement.MovementDefs)

return function()
	describe("MovementDefs", function()
		it("every numeric value is finite and non-negative", function()
			local numbers = {
				MovementDefs.BaseMoveSpeed,
				MovementDefs.BaseJumpHeight,
				MovementDefs.BaseJumpPower,
				MovementDefs.BaseMaxSlopeAngle,
				MovementDefs.MaxEffectiveMoveSpeed,
				MovementDefs.ValidationSpeedTolerance,
			}
			for _, v in ipairs(numbers) do
				expect(typeof(v)).to.equal("number")
				expect(v == v).to.equal(true)
				expect(math.abs(v)).to.never.equal(math.huge)
				expect(v >= 0).to.equal(true)
			end
		end)

		it("BaseJumpPower is a positive number", function()
			expect(typeof(MovementDefs.BaseJumpPower)).to.equal("number")
			expect(MovementDefs.BaseJumpPower > 0).to.equal(true)
		end)

		it("BaseMaxSlopeAngle is within the Humanoid range", function()
			local angle = MovementDefs.BaseMaxSlopeAngle
			expect(typeof(angle)).to.equal("number")
			expect(angle >= 0).to.equal(true)
			expect(angle <= 89).to.equal(true)
		end)

		it("MaxEffectiveMoveSpeed is a positive, finite cap", function()
			local max = MovementDefs.MaxEffectiveMoveSpeed
			expect(typeof(max)).to.equal("number")
			expect(max == max).to.equal(true)
			expect(max > 0).to.equal(true)
			expect(math.abs(max)).to.never.equal(math.huge)
		end)

		it("module is deep-frozen", function()
			expect(function()
				(MovementDefs :: any).BaseMoveSpeed = 99
			end).to.throw()
		end)
	end)
end
