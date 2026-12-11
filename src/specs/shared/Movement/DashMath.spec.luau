--# selene: allow(undefined_variable)
--!strict

local DashDefs = require(game.ReplicatedStorage.Shared.Movement.DashDefs)
local DashMath = require(game.ReplicatedStorage.Shared.Movement.DashMath)

return function()
	describe("DashMath.ResolveVariant", function()
		it("nil and near-zero input resolve to Forward", function()
			expect(DashMath.ResolveVariant(nil)).to.equal("Forward")
			expect(DashMath.ResolveVariant(Vector2.zero)).to.equal("Forward")
		end)

		it("resolves cardinal directions", function()
			expect(DashMath.ResolveVariant(Vector2.new(0, 1))).to.equal("Forward")
			expect(DashMath.ResolveVariant(Vector2.new(0, -1))).to.equal("Back")
			expect(DashMath.ResolveVariant(Vector2.new(1, 0))).to.equal("Side")
			expect(DashMath.ResolveVariant(Vector2.new(-1, 0))).to.equal("Side")
		end)

		it("splits at the 45-degree boundary", function()
			local fwd44 = Vector2.new(math.sin(math.rad(44)), math.cos(math.rad(44)))
			local fwd46 = Vector2.new(math.sin(math.rad(46)), math.cos(math.rad(46)))
			expect(DashMath.ResolveVariant(fwd44)).to.equal("Forward")
			expect(DashMath.ResolveVariant(fwd46)).to.equal("Side")

			local back134 = Vector2.new(math.sin(math.rad(134)), math.cos(math.rad(134)))
			local back136 = Vector2.new(math.sin(math.rad(136)), math.cos(math.rad(136)))
			expect(DashMath.ResolveVariant(back134)).to.equal("Side")
			expect(DashMath.ResolveVariant(back136)).to.equal("Back")
		end)

		it("defaults to the Dodge family when no action is given", function()
			expect(DashMath.ResolveVariant(Vector2.new(0, 1), "Dodge")).to.equal("Forward")
			expect(DashMath.ResolveVariant(Vector2.new(0, 1))).to.equal(
				DashMath.ResolveVariant(Vector2.new(0, 1), "Dodge")
			)
		end)

		it("resolves the LongDash family from the same direction cones", function()
			expect(DashMath.ResolveVariant(nil, "LongDash")).to.equal("LongForward")
			expect(DashMath.ResolveVariant(Vector2.new(0, 1), "LongDash")).to.equal("LongForward")
			expect(DashMath.ResolveVariant(Vector2.new(0, -1), "LongDash")).to.equal("LongBack")
			expect(DashMath.ResolveVariant(Vector2.new(1, 0), "LongDash")).to.equal("LongSide")
			expect(DashMath.ResolveVariant(Vector2.new(-1, 0), "LongDash")).to.equal("LongSide")
		end)
	end)

	describe("DashDefs.IsDashAction", function()
		it("accepts every registered dash action", function()
			expect(DashDefs.IsDashAction("Dodge")).to.equal(true)
			expect(DashDefs.IsDashAction("LongDash")).to.equal(true)
		end)

		it("rejects non-dash actions and nil", function()
			expect(DashDefs.IsDashAction("LightAttack")).to.equal(false)
			expect(DashDefs.IsDashAction("Block")).to.equal(false)
			expect(DashDefs.IsDashAction(nil)).to.equal(false)
		end)
	end)

	describe("DashMath.WorldDirection", function()
		it("maps local Y onto basis forward and local X onto basis right", function()
			local fwd = Vector3.new(0, 0, -1)
			local right = Vector3.new(1, 0, 0)
			local dir = DashMath.WorldDirection(Vector2.new(0, 1), fwd, right)
			expect((dir - fwd).Magnitude < 1e-4).to.equal(true)
			dir = DashMath.WorldDirection(Vector2.new(1, 0), fwd, right)
			expect((dir - right).Magnitude < 1e-4).to.equal(true)
		end)

		it("rotates with the basis (camera steering)", function()
			-- Basis yawed 90 degrees: right input should track the new right.
			local fwd = Vector3.new(-1, 0, 0)
			local right = Vector3.new(0, 0, -1)
			local dir = DashMath.WorldDirection(Vector2.new(1, 0), fwd, right)
			expect((dir - right).Magnitude < 1e-4).to.equal(true)
		end)
	end)

	describe("DashMath.SteerToward", function()
		it("clamps the turn to maxTurnRateDeg per second", function()
			local current = Vector3.new(0, 0, -1)
			local desired = Vector3.new(1, 0, 0)
			local turned = DashMath.SteerToward(current, desired, 90, 0.1) -- max 9 deg
			local angle = math.deg(math.acos(math.clamp(current:Dot(turned), -1, 1)))
			expect(math.abs(angle - 9) < 0.5).to.equal(true)
			-- turned toward +X, not away
			expect(turned:Dot(desired) > current:Dot(desired)).to.equal(true)
		end)

		it("reaches the desired direction when within the rate limit", function()
			local current = Vector3.new(0, 0, -1)
			local desired = Vector3.new(1, 0, 0)
			local turned = DashMath.SteerToward(current, desired, 720, 0.2) -- max 144 deg
			expect((turned - desired).Magnitude < 1e-4).to.equal(true)
		end)
	end)

	describe("DashMath.MaxDisplacement", function()
		it("bounds displacement by speed times duration plus slack", function()
			local bound = DashMath.MaxDisplacement(70, 0.23, 0.23, 1.25, 4)
			expect(bound > 70 * 0.23).to.equal(true)
			expect(bound < 70 * 0.31 * 1.25 + 4).to.equal(true)
		end)
	end)

	describe("DashMath.DecelScale", function()
		it("ramps linearly to zero", function()
			expect(DashMath.DecelScale(0, 0.08)).to.equal(1)
			expect(DashMath.DecelScale(0.04, 0.08)).to.near(0.5, 1e-4)
			expect(DashMath.DecelScale(0.08, 0.08)).to.equal(0)
			expect(DashMath.DecelScale(1, 0.08)).to.equal(0)
		end)
	end)

	describe("DashMath.StepAllowed", function()
		it("bounds a per-sample step by speed*dt*slack plus studs", function()
			local allowed = DashMath.StepAllowed(70, 0.1, 1.25, 2)
			expect(allowed > 70 * 0.1).to.equal(true)
			expect(allowed < 70 * 0.1 * 1.25 + 2 + 1e-4).to.equal(true)
		end)

		it("a zero or negative step time still allows the stud slack", function()
			expect(DashMath.StepAllowed(70, 0, 1.25, 2)).to.equal(2)
			expect(DashMath.StepAllowed(70, -1, 1.25, 2)).to.equal(2)
		end)
	end)

	describe("DashMath.WithinTurnBudget", function()
		local function rotY(v: Vector3, deg: number): Vector3
			return CFrame.fromAxisAngle(Vector3.yAxis, math.rad(deg)) * v
		end

		it("a straight step passes", function()
			local i = Vector3.new(0, 0, -1)
			expect(DashMath.WithinTurnBudget(i, i, 0.1, 360, 30)).to.equal(true)
		end)

		it("steering inside the rate budget passes", function()
			local i = Vector3.new(0, 0, -1)
			-- 40 degrees off after 0.15s at 360 deg/s + 30 slack = 84 allowed.
			expect(DashMath.WithinTurnBudget(i, rotY(i, 40), 0.15, 360, 30)).to.equal(true)
		end)

		it("an instant reversal violates", function()
			local i = Vector3.new(0, 0, -1)
			expect(DashMath.WithinTurnBudget(i, -i, 0.1, 360, 30)).to.equal(false)
		end)

		it("the budget grows with elapsed time", function()
			local i = Vector3.new(0, 0, -1)
			local s = rotY(i, 90)
			expect(DashMath.WithinTurnBudget(i, s, 0.1, 360, 30)).to.equal(false) -- 66 allowed
			expect(DashMath.WithinTurnBudget(i, s, 0.2, 360, 30)).to.equal(true) -- 102 allowed
		end)

		it("near-zero steps carry no heading and pass", function()
			local i = Vector3.new(0, 0, -1)
			expect(DashMath.WithinTurnBudget(i, Vector3.zero, 0.1, 360, 30)).to.equal(true)
		end)
	end)

	describe("DashMath.RemoveContribution", function()
		it("removes the dash contribution and keeps same-direction momentum", function()
			-- Dash drove +70 X, a knockback added +30: residual is the +30.
			local residual = DashMath.RemoveContribution(Vector3.new(100, 5, 0), Vector3.new(70, 0, 0))
			expect(residual.X).to.equal(30)
			expect(residual.Y).to.equal(5)
		end)

		it("keeps momentum that already opposes the dash direction", function()
			-- Knockback -100 flipped the net to -30: unrelated momentum, kept.
			local residual = DashMath.RemoveContribution(Vector3.new(-30, 0, 0), Vector3.new(70, 0, 0))
			expect(residual.X).to.equal(-30)
		end)

		it("clamps to zero rather than manufacturing reverse momentum", function()
			-- Net still travels dash-ward but slower (70 - 30 opposing
			-- knockback or friction decay): the subtracted residual would
			-- flip the axis, so it clamps to zero — bounded loss, never a
			-- backwards fling.
			local residual = DashMath.RemoveContribution(Vector3.new(40, 0, 0), Vector3.new(70, 0, 0))
			expect(residual.X).to.equal(0)
			-- Fully decayed or resisted dash: nothing left to remove.
			residual = DashMath.RemoveContribution(Vector3.new(0, 0, 0), Vector3.new(70, 0, 0))
			expect(residual.X).to.equal(0)
		end)

		it("handles axes independently and preserves vertical velocity", function()
			local residual = DashMath.RemoveContribution(Vector3.new(70, -12, -20), Vector3.new(70, 0, 0))
			expect(residual.X).to.equal(0)
			expect(residual.Y).to.equal(-12)
			expect(residual.Z).to.equal(-20)
		end)
	end)

	describe("DashMath.CanPredict", function()
		local function input(overrides: { [string]: any }?): DashMath.PredictInput
			local base = {
				actionState = "Idle",
				stunned = false,
				ragdolled = false,
				blockstun = false,
				airborne = false,
				airDashesUsed = 0,
				now = 10,
				groupReadyAt = 0,
				variantReadyAt = 0,
				hasActiveSession = false,
			}
			for k, v in pairs(overrides or {}) do
				base[k] = v
			end
			return base :: any
		end

		it("permits prediction while Idle or Blocking", function()
			expect((DashMath.CanPredict(input()))).to.equal(true)
			expect((DashMath.CanPredict(input({ actionState = "Blocking" })))).to.equal(true)
		end)

		it("rejects prediction in states needing server phase/hit info", function()
			local ok, reason = DashMath.CanPredict(input({ actionState = "Attacking" }))
			expect(ok).to.equal(false)
			expect(reason).to.equal("WrongState")
			expect((DashMath.CanPredict(input({ actionState = "Dodging" })))).to.equal(false)
			expect((DashMath.CanPredict(input({ actionState = "UsingAbility" })))).to.equal(false)
			local noState = input()
			noState.actionState = nil
			expect((DashMath.CanPredict(noState))).to.equal(false)
		end)

		it("rejects while busy, stunned, or in blockstun", function()
			expect((DashMath.CanPredict(input({ hasActiveSession = true })))).to.equal(false)
			expect((DashMath.CanPredict(input({ stunned = true })))).to.equal(false)
			expect((DashMath.CanPredict(input({ ragdolled = true })))).to.equal(false)
			local _, reason = DashMath.CanPredict(input({ blockstun = true }))
			expect(reason).to.equal("Blockstun")
		end)

		it("enforces group and variant cooldowns independently", function()
			expect((DashMath.CanPredict(input({ now = 10, groupReadyAt = 10.2 })))).to.equal(false)
			expect((DashMath.CanPredict(input({ now = 10, variantReadyAt = 10.2 })))).to.equal(false)
			expect((DashMath.CanPredict(input({ now = 10, groupReadyAt = 9.9, variantReadyAt = 9.9 })))).to.equal(true)
		end)

		it("enforces the air-dash budget", function()
			local ok, reason = DashMath.CanPredict(input({ airborne = true, airDashesUsed = 1 }))
			expect(ok).to.equal(false)
			expect(reason).to.equal("AirDashExhausted")
			expect((DashMath.CanPredict(input({ airborne = true, airDashesUsed = 0 })))).to.equal(true)
		end)
	end)
end
