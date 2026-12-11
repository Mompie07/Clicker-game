--# selene: allow(undefined_variable)
--!strict

local DefenseMath = require(game.ReplicatedStorage.Shared.Combat.DefenseMath)

local CONE = 120

-- Defender at origin facing -Z (CFrame.identity LookVector).
local function attackerAt(x: number, z: number): Vector3
	return Vector3.new(x, 0, z)
end

return function()
	describe("DefenseMath.IsFrontal", function()
		it("treats a directly-forward attacker as frontal", function()
			expect(DefenseMath.IsFrontal(CFrame.identity, attackerAt(0, -5), CONE)).to.equal(true)
		end)

		it("treats an attacker inside the 120-degree cone as frontal", function()
			-- 59 degrees off-axis: inside.
			local inside = CFrame.new() * CFrame.Angles(0, math.rad(59), 0)
			local attacker = (inside:VectorToWorldSpace(Vector3.new(0, 0, -5)))
			expect(DefenseMath.IsFrontal(CFrame.identity, attacker, CONE)).to.equal(true)
		end)

		it("treats an attacker outside the cone as rear", function()
			-- 61 degrees off-axis: outside.
			local rotated = CFrame.new() * CFrame.Angles(0, math.rad(61), 0)
			local attacker = rotated:VectorToWorldSpace(Vector3.new(0, 0, -5))
			expect(DefenseMath.IsFrontal(CFrame.identity, attacker, CONE)).to.equal(false)
		end)

		it("treats a directly-behind attacker as rear", function()
			expect(DefenseMath.IsFrontal(CFrame.identity, attackerAt(0, 5), CONE)).to.equal(false)
		end)

		it("treats an attacker on the defender as frontal", function()
			expect(DefenseMath.IsFrontal(CFrame.identity, attackerAt(0, 0), CONE)).to.equal(true)
		end)

		it("ignores vertical separation", function()
			expect(DefenseMath.IsFrontal(CFrame.identity, Vector3.new(0, 50, -5), CONE)).to.equal(true)
		end)

		it("respects the defender's actual facing", function()
			-- Defender faces +X; attacker in front of that facing is frontal.
			local facing = CFrame.new() * CFrame.Angles(0, -math.rad(90), 0)
			expect(DefenseMath.IsFrontal(facing, attackerAt(5, 0), CONE)).to.equal(true)
			expect(DefenseMath.IsFrontal(facing, attackerAt(0, -5), CONE)).to.equal(false)
		end)
	end)
end
