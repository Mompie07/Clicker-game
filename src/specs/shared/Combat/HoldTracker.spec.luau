--# selene: allow(undefined_variable)
--!strict

local HoldTracker = require(game.ReplicatedStorage.Shared.Combat.HoldTracker)

return function()
	describe("HoldTracker", function()
		it("starts disarmed and ignores every verdict", function()
			local tracker = HoldTracker.new()
			expect(tracker:IsArmed()).to.equal(false)
			expect(tracker:VerdictCancels(1)).to.equal(false)
			expect(tracker:VerdictCancels(100)).to.equal(false)
		end)

		it("is cancelled by the arming press's own verdict or a later chained press", function()
			local tracker = HoldTracker.new()
			tracker:Arm(10)
			expect(tracker:IsArmed()).to.equal(true)
			expect(tracker:VerdictCancels(10)).to.equal(true)
			expect(tracker:VerdictCancels(15)).to.equal(true)
		end)

		it("ignores verdicts for requests older than the arm boundary", function()
			local tracker = HoldTracker.new()
			-- A denial/timeout for an older request belongs to the previous
			-- chain and must not kill a hold re-armed after it was sent.
			tracker:Arm(10)
			expect(tracker:VerdictCancels(1)).to.equal(false)
			expect(tracker:VerdictCancels(9)).to.equal(false)
		end)

		it("re-arming moves the boundary so verdicts between the two arms are stale", function()
			local tracker = HoldTracker.new()
			tracker:Arm(10)
			tracker:Arm(20)
			expect(tracker:VerdictCancels(10)).to.equal(false)
			expect(tracker:VerdictCancels(19)).to.equal(false)
			expect(tracker:VerdictCancels(20)).to.equal(true)
		end)

		it("release disarms and forgets the boundary", function()
			local tracker = HoldTracker.new()
			tracker:Arm(10)
			tracker:Release()
			expect(tracker:IsArmed()).to.equal(false)
			expect(tracker:ArmSeq()).to.equal(nil)
			expect(tracker:VerdictCancels(10)).to.equal(false)
			expect(tracker:VerdictCancels(99)).to.equal(false)
		end)
	end)
end
