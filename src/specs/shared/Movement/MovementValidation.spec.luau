--# selene: allow(undefined_variable)
--!strict

local MovementDefs = require(game.ReplicatedStorage.Shared.Movement.MovementDefs)
local MovementValidation = require(game.ReplicatedStorage.Shared.Movement.MovementValidation)

return function()
	describe("MovementValidation.Evaluate", function()
		it("normal walking produces no anomaly", function()
			local result = MovementValidation.Evaluate({
				expected = 16,
				actualSpeed = 15,
				displacement = 14,
				timeDelta = 1,
			})
			expect(result.impossible).to.equal(false)
			expect(result.anomaly).to.equal(0)
		end)

		it("zero expected speed with residual velocity yields a finite anomaly, not infinity", function()
			-- Regression: scoring divided by `expected` — an expected speed of
			-- zero (rooted / blocks modifier, no exemption) produced +inf
			-- anomaly and an instant threshold breach on any residual motion.
			local result = MovementValidation.Evaluate({
				expected = 0,
				actualSpeed = 10,
				displacement = 8,
				timeDelta = 1,
			})
			expect(result.impossible).to.equal(false)
			expect(result.anomaly == result.anomaly).to.equal(true)
			expect(math.abs(result.anomaly)).to.never.equal(math.huge)
			expect(result.anomaly > 0).to.equal(true)
		end)

		it("zero expected speed with no motion produces no anomaly", function()
			local result = MovementValidation.Evaluate({
				expected = 0,
				actualSpeed = 0,
				displacement = 0,
				timeDelta = 1,
			})
			expect(result.anomaly).to.equal(0)
			expect(result.impossible).to.equal(false)
		end)

		it("small residual drift while rooted stays under the impossible bound", function()
			-- Rooting must not teleport-correct normal slide: below the
			-- ImpossibleDisplacementThreshold the flag stays clear even though
			-- sustained motion may still accrue a finite anomaly.
			local result = MovementValidation.Evaluate({
				expected = 0,
				actualSpeed = 3,
				displacement = MovementDefs.ImpossibleDisplacementThreshold - 1,
				timeDelta = 1,
			})
			expect(result.impossible).to.equal(false)
		end)

		it("displacement past the impossible bound is flagged", function()
			local result = MovementValidation.Evaluate({
				expected = 16,
				actualSpeed = 500,
				displacement = 16 * 1 + MovementDefs.ImpossibleDisplacementThreshold + 1,
				timeDelta = 1,
			})
			expect(result.impossible).to.equal(true)
			expect(result.anomaly > 0).to.equal(true)
		end)

		it("sustained overspeed scores but does not flag impossible", function()
			local result = MovementValidation.Evaluate({
				expected = 16,
				actualSpeed = 40,
				displacement = 30, -- 30 studs/s over a 1s window, limit 16*1.35 = 21.6
				timeDelta = 1,
			})
			expect(result.impossible).to.equal(false)
			expect(result.anomaly > 0).to.equal(true)
		end)

		it("windows shorter than MinSustainedWindowSeconds skip sustained scoring", function()
			local result = MovementValidation.Evaluate({
				expected = 16,
				actualSpeed = 40,
				displacement = 8, -- avgSpeed 40 over a 0.2s window
				timeDelta = 0.2,
			})
			expect(result.impossible).to.equal(false)
			expect(result.anomaly).to.equal(0)
		end)

		it("requires both high average and high current speed to score sustained", function()
			-- Decelerating after an exempted dash: displacement still high but
			-- the live velocity already normal — no sustained anomaly.
			local result = MovementValidation.Evaluate({
				expected = 16,
				actualSpeed = 10,
				displacement = 30,
				timeDelta = 1,
			})
			expect(result.anomaly).to.equal(0)
		end)

		it("a negative expected speed behaves like zero without NaN", function()
			local result = MovementValidation.Evaluate({
				expected = -5,
				actualSpeed = 10,
				displacement = 10,
				timeDelta = 1,
			})
			expect(result.anomaly == result.anomaly).to.equal(true)
			expect(math.abs(result.anomaly)).to.never.equal(math.huge)
		end)
	end)

	describe("MovementValidation.EvaluateAnchor", function()
		local function anchorInput(overrides: { [string]: any }): MovementValidation.AnchorInput
			local input: { [string]: any } = {
				now = 0.1,
				dtSinceEval = 0.016,
				trustedT = 0,
				trustedPos = Vector3.zero,
				currentPos = Vector3.new(1, 0, 0),
				expected = 16,
				evalImpossible = false,
				evalAnomaly = 0,
				lastCorrectionAt = 0,
				frozenSince = nil,
			}
			for key, value in pairs(overrides) do
				input[key] = value
			end
			return input :: any
		end

		it("a plausible walking step promotes the anchor and clears any freeze", function()
			local result = MovementValidation.EvaluateAnchor(anchorInput({
				frozenSince = 0.05,
			}))
			expect(result.plausibleStep).to.equal(true)
			expect(result.promote).to.equal(true)
			expect(result.frozenSince).to.equal(nil)
			expect(result.impossible).to.equal(false)
		end)

		it("a step past the impossible bound triggers a correction, never a promotion", function()
			local result = MovementValidation.EvaluateAnchor(anchorInput({
				currentPos = Vector3.new(100, 0, 0),
			}))
			expect(result.impossible).to.equal(true)
			expect(result.promote).to.equal(false)
		end)

		it("an implausible step under the impossible bound freezes without violating", function()
			-- 15 studs in 0.1s: implied speed 150 is far over the bound, but
			-- the gap is under stepLimit — frozen, not yet impossible.
			local result = MovementValidation.EvaluateAnchor(anchorInput({
				currentPos = Vector3.new(15, 0, 0),
			}))
			expect(result.plausibleStep).to.equal(false)
			expect(result.impossible).to.equal(false)
			expect(result.promote).to.equal(false)
			expect(result.frozenSince).to.equal(0.1)
		end)

		it("a frozen gap persisting past FrozenAnchorViolationSeconds is itself a violation", function()
			local result = MovementValidation.EvaluateAnchor(anchorInput({
				now = 2.0,
				currentPos = Vector3.new(15, 0, 0),
				frozenSince = 0.1,
			}))
			expect(result.impossible).to.equal(true)
			expect(result.promote).to.equal(false)
		end)

		it("a plausible step inside the correction-settle window stays frozen, never promoted", function()
			local result = MovementValidation.EvaluateAnchor(anchorInput({
				now = 1.0,
				trustedT = 0.9,
				lastCorrectionAt = 0.7,
			}))
			expect(result.correcting).to.equal(true)
			expect(result.promote).to.equal(false)
			expect(result.frozenSince).to.equal(1.0)
		end)

		it("an actively scoring sample is never promoted even when the step is plausible", function()
			local result = MovementValidation.EvaluateAnchor(anchorInput({
				evalAnomaly = 0.5,
			}))
			expect(result.plausibleStep).to.equal(true)
			expect(result.promote).to.equal(false)
		end)

		it("an impossible window evaluation triggers a correction regardless of the step", function()
			local result = MovementValidation.EvaluateAnchor(anchorInput({
				evalImpossible = true,
			}))
			expect(result.impossible).to.equal(true)
			expect(result.promote).to.equal(false)
		end)

		it("zero expected speed: small residual freezes, a large residual is impossible", function()
			local small = MovementValidation.EvaluateAnchor(anchorInput({
				expected = 0,
				currentPos = Vector3.new(5, 0, 0),
			}))
			expect(small.plausibleStep).to.equal(false)
			expect(small.impossible).to.equal(false)
			expect(small.frozenSince).to.equal(0.1)

			local large = MovementValidation.EvaluateAnchor(anchorInput({
				expected = 0,
				currentPos = Vector3.new(30, 0, 0),
			}))
			expect(large.impossible).to.equal(true)
		end)

		it("normal walking at low frame rates still promotes", function()
			-- 4 studs over 0.25s is walking speed — bounded jitter must not
			-- freeze or violate.
			local result = MovementValidation.EvaluateAnchor(anchorInput({
				now = 0.25,
				trustedT = 0,
				currentPos = Vector3.new(4, 0, 0),
				dtSinceEval = 0.25,
			}))
			expect(result.promote).to.equal(true)
			expect(result.impossible).to.equal(false)
		end)

		it("a heartbeat stall re-anchors walk-plausible motion instead of violating", function()
			-- Regression: after a ~2s server hitch a walking player stood ~30
			-- studs from a stale anchor — the gap cap failed every later eval,
			-- the freeze escalated, and the correction teleported them back.
			local result = MovementValidation.EvaluateAnchor(anchorInput({
				now = 2.0,
				dtSinceEval = 2.0,
				currentPos = Vector3.new(30, 0, 0),
			}))
			expect(result.stallReanchor).to.equal(true)
			expect(result.promote).to.equal(true)
			expect(result.impossible).to.equal(false)
		end)

		it("a stall does not ratify a gap no duration explains", function()
			local result = MovementValidation.EvaluateAnchor(anchorInput({
				now = 2.0,
				dtSinceEval = 2.0,
				currentPos = Vector3.new(200, 0, 0),
			}))
			expect(result.stallReanchor).to.equal(false)
			expect(result.impossible).to.equal(true)
		end)

		it("a stall during correction-settle never re-anchors contested motion", function()
			local result = MovementValidation.EvaluateAnchor(anchorInput({
				now = 2.0,
				dtSinceEval = 2.0,
				trustedT = 1.9,
				lastCorrectionAt = 1.8,
				currentPos = Vector3.new(2, 0, 0),
			}))
			expect(result.correcting).to.equal(true)
			expect(result.stallReanchor).to.equal(false)
			expect(result.promote).to.equal(false)
		end)
	end)
end
