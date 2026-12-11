--# selene: allow(undefined_variable)
--!strict

local InputResolver = require(game.ReplicatedStorage.Shared.Combat.InputResolver)
local MoveRegistry = require(game.ReplicatedStorage.Shared.Combat.MoveRegistry)

return function()
	describe("InputResolver", function()
		describe("IsSequenceValid", function()
			it("accepts increasing positive integers", function()
				expect(InputResolver.IsSequenceValid(0, 1)).to.equal(true)
				expect(InputResolver.IsSequenceValid(5, 6)).to.equal(true)
			end)

			it("rejects duplicates and stale numbers", function()
				expect(InputResolver.IsSequenceValid(5, 5)).to.equal(false)
				expect(InputResolver.IsSequenceValid(5, 4)).to.equal(false)
			end)

			it("rejects invalid numbers", function()
				expect(InputResolver.IsSequenceValid(0, 0)).to.equal(false)
				expect(InputResolver.IsSequenceValid(0, -1)).to.equal(false)
				expect(InputResolver.IsSequenceValid(0, 1.5)).to.equal(false)
				expect(InputResolver.IsSequenceValid(0, math.huge)).to.equal(false)
				expect(InputResolver.IsSequenceValid(0, 0 / 0)).to.equal(false)
			end)

			it("rejects values beyond MaxSeq so lastSeq cannot be poisoned", function()
				local InputProtocol = require(game.ReplicatedStorage.Shared.Combat.InputProtocol)
				expect(InputResolver.IsSequenceValid(0, InputProtocol.MaxSeq)).to.equal(true)
				expect(InputResolver.IsSequenceValid(0, InputProtocol.MaxSeq + 1)).to.equal(false)
				expect(InputResolver.IsSequenceValid(0, 1e300)).to.equal(false)
			end)

			it("wraps only from MaxSeq to 1", function()
				local InputProtocol = require(game.ReplicatedStorage.Shared.Combat.InputProtocol)
				local max = InputProtocol.MaxSeq
				expect(InputResolver.IsSequenceValid(max, 1)).to.equal(true)
				expect(InputResolver.IsSequenceValid(max, 2)).to.equal(false)
				expect(InputResolver.IsSequenceValid(max - 1, 1)).to.equal(false)
				expect(InputResolver.IsSequenceValid(1, 1)).to.equal(false)
			end)
		end)

		describe("ResolveComboMove", function()
			local m1_1 = MoveRegistry.Get("M1_1")
			local rules = if m1_1 and m1_1.comboRules then m1_1.comboRules else {}
			local chainLength = MoveRegistry.M1_CHAIN_LENGTH

			it("resolves the first light attack from an empty chain", function()
				local record = { stage = 1, lastAdvanceTime = 0 }
				local moveId, newStage =
					InputResolver.ResolveComboMove("LightAttack", record, 0.1, 0.7, chainLength, "M1_1", nil)
				expect(moveId).to.equal("M1_1")
				expect(newStage).to.equal(2)
			end)

			it("follows combo rules from the previous move", function()
				local record = { stage = 2, lastAdvanceTime = 0.2, lastMoveId = "M1_1" }
				local moveId, newStage =
					InputResolver.ResolveComboMove("LightAttack", record, 0.3, 0.7, chainLength, "M1_1", rules)
				expect(moveId).to.equal("M1_2")
				expect(newStage).to.equal(3)
			end)

			it("resets the combo when the timing window elapses", function()
				local record = { stage = 5, lastAdvanceTime = 0, lastMoveId = "M1_4" }
				local moveId, newStage =
					InputResolver.ResolveComboMove("LightAttack", record, 0.9, 0.7, chainLength, "M1_1", rules)
				expect(moveId).to.equal("M1_1")
				expect(newStage).to.equal(2)
			end)

			it("wraps to stage 1 after the final move", function()
				local m1_4 = MoveRegistry.Get("M1_4")
				local m1_4Rules = if m1_4 and m1_4.comboRules then m1_4.comboRules else {}
				local record = { stage = 5, lastAdvanceTime = 0.2, lastMoveId = "M1_4" }
				local moveId, newStage =
					InputResolver.ResolveComboMove("LightAttack", record, 0.3, 0.7, chainLength, "M1_1", m1_4Rules)
				expect(moveId).to.equal("M1_5")
				expect(newStage).to.equal(1)
			end)

			it("returns nothing when the input does not continue the combo", function()
				local record = { stage = 2, lastAdvanceTime = 0.2, lastMoveId = "M1_1" }
				local moveId, newStage =
					InputResolver.ResolveComboMove("Dodge", record, 0.3, 0.7, chainLength, "M1_1", rules)
				expect(moveId).to.equal(nil)
				expect(newStage).to.equal(nil)
			end)
		end)

		describe("EvaluateCancel", function()
			local m1_1 = MoveRegistry.Get("M1_1")

			it("allows a cancel inside the legal window after a hit", function()
				if m1_1 and m1_1.cancelRules then
					local allowed, _reason = InputResolver.EvaluateCancel(m1_1, "Recovery", 0, 0.05, "Dodge", true)
					expect(allowed).to.equal(true)
				end
			end)

			it("rejects recovery cancels on a whiffed M1", function()
				if m1_1 and m1_1.cancelRules then
					local allowed, reason = InputResolver.EvaluateCancel(m1_1, "Recovery", 0, 0.05, "Dodge", false)
					expect(allowed).to.equal(false)
					expect(reason).to.equal("CancelWindowClosed")
				end
			end)

			it("rejects an input with no matching cancel rule", function()
				if m1_1 and m1_1.cancelRules then
					local allowed, reason = InputResolver.EvaluateCancel(m1_1, "Startup", 0, 0.05, "Dodge")
					expect(allowed).to.equal(false)
					expect(reason).to.equal(nil)
				end
			end)

			it("reports CancelWindowClosed for a matched rule that expired", function()
				local fakeDef: any = {
					cancelRules = {
						{ from = "Active", to = "Block", window = 0.1 },
					},
				}
				local allowed, reason = InputResolver.EvaluateCancel(fakeDef, "Active", 0, 0.15, "Block")
				expect(allowed).to.equal(false)
				expect(reason).to.equal("CancelWindowClosed")
			end)

			it("respects requiresHit and minDelay", function()
				local fakeDef: any = {
					cancelRules = {
						{ from = "Recovery", to = "LightAttack", window = 0, requiresHit = true, minDelay = 0.18 },
					},
				}
				local allowedBefore, _reason = InputResolver.EvaluateCancel(fakeDef, "Recovery", 0, 0.1, "LightAttack")
				expect(allowedBefore).to.equal(false)
				local allowedNoHit, _reason =
					InputResolver.EvaluateCancel(fakeDef, "Recovery", 0, 0.2, "LightAttack", false)
				expect(allowedNoHit).to.equal(false)
				local allowedHit, _reason =
					InputResolver.EvaluateCancel(fakeDef, "Recovery", 0, 0.2, "LightAttack", true)
				expect(allowedHit).to.equal(true)
			end)
		end)

		describe("ResolveChargeRatio", function()
			it("clamps charge ratio to [0, 1]", function()
				expect(InputResolver.ResolveChargeRatio(0, 0, 0.5)).to.equal(0)
				expect(InputResolver.ResolveChargeRatio(0, 0.25, 0.5)).to.equal(0.5)
				expect(InputResolver.ResolveChargeRatio(0, 0.6, 0.5)).to.equal(1)
			end)

			it("returns 1 when the threshold is zero or negative", function()
				expect(InputResolver.ResolveChargeRatio(0, 0.1, 0)).to.equal(1)
				expect(InputResolver.ResolveChargeRatio(0, 0.1, -0.5)).to.equal(1)
			end)
		end)
	end)
end
