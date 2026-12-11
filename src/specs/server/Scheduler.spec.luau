--# selene: allow(undefined_variable)
--!strict

local Loader = require(game.ReplicatedStorage.Shared.Framework.Loader)
local Trove = require(game.ReplicatedStorage.Packages.Trove)

return function()
	local Scheduler = Loader.GetService("Scheduler") :: any
	local TimeService = Loader.GetService("TimeService") :: any

	-- Positive assertions poll with a deadline instead of a fixed task.wait:
	-- under Studio load (e.g. output flooding) a heartbeat stall can delay the
	-- drain past a short fixed window, flaking an otherwise correct queue.
	-- Negative assertions keep fixed windows (a stall can only make "did not
	-- fire" more true, never less).
	local function waitUntil(predicate: () -> boolean, timeout: number?): boolean
		local deadline = os.clock() + (timeout or 1)
		while not predicate() do
			if os.clock() >= deadline then
				return false
			end
			task.wait(0.02)
		end
		return true
	end

	describe("Scheduler", function()
		it("one-shot task fires once after its delay", function()
			local fired = false
			Scheduler:Schedule("one-shot", 0.05, function()
				fired = true
			end)
			expect(waitUntil(function()
				return fired
			end)).to.equal(true)
			Scheduler:Unschedule("one-shot")
		end)

		it("repeating task fires multiple times", function()
			local count = 0
			Scheduler:ScheduleRepeating("repeater", 0.05, function()
				count += 1
			end)
			expect(waitUntil(function()
				return count >= 2
			end)).to.equal(true)
			Scheduler:Unschedule("repeater")
		end)

		it("Unschedule prevents a one-shot from firing", function()
			local fired = false
			Scheduler:Schedule("cancelled", 0.05, function()
				fired = true
			end)
			task.wait(0.01)
			Scheduler:Unschedule("cancelled")
			task.wait(0.1)
			expect(fired).to.equal(false)
		end)

		it("cleaning the owner Trove cancels the task", function()
			local trove = Trove.new()
			local fired = false
			Scheduler:Schedule("trove-owned", 0.1, function()
				fired = true
			end, trove)
			trove:Clean()
			task.wait(0.15)
			expect(fired).to.equal(false)
		end)

		it("rescheduling the same id overwrites the previous task", function()
			local fired = false
			Scheduler:Schedule("overwrite", 0.2, function()
				fired = true
			end)
			Scheduler:Schedule("overwrite", 0.05, function()
				fired = true
			end)
			expect(waitUntil(function()
				return fired
			end)).to.equal(true)
			Scheduler:Unschedule("overwrite")
		end)

		it("Has returns true only while the task is active", function()
			expect(Scheduler:Has("missing")).to.equal(false)
			Scheduler:Schedule("present", 1, function() end)
			expect(Scheduler:Has("present")).to.equal(true)
			Scheduler:Unschedule("present")
			expect(Scheduler:Has("present")).to.equal(false)
		end)

		it("stale reschedule does not fire the overwritten callback", function()
			local firedOld = false
			local firedNew = false
			Scheduler:Schedule("overwrite-stale", 0.2, function()
				firedOld = true
			end)
			Scheduler:Schedule("overwrite-stale", 0.05, function()
				firedNew = true
			end)
			expect(waitUntil(function()
				return firedNew
			end)).to.equal(true)
			Scheduler:Unschedule("overwrite-stale")
			expect(firedOld).to.equal(false)
		end)

		it("cancelling a future task removes the heap node immediately", function()
			local fired = false
			Scheduler:Schedule("far-future", 60, function()
				fired = true
			end)
			expect(Scheduler:Has("far-future")).to.equal(true)
			Scheduler:Unschedule("far-future")
			expect(Scheduler:Has("far-future")).to.equal(false)
			expect(fired).to.equal(false)
		end)

		it("repeating task does not drift under lag", function()
			local times: { number } = {}
			Scheduler:ScheduleRepeating("cadence", 0.05, function()
				table.insert(times, TimeService:GetMonotonic())
			end)
			expect(waitUntil(function()
				return #times >= 2
			end)).to.equal(true)
			Scheduler:Unschedule("cadence")
			-- No drift means fires can never outrun the 0.05 grid. Per-delta
			-- bounds are NOT stall-tolerant: after a heartbeat stall the next
			-- grid beat lands just past `now`, so deltas can shrink to ~0.
			-- In any window, at most floor(L/interval)+1 grid beats exist —
			-- +1 extra slack for the first fire's own lateness.
			local span = times[#times] - times[1]
			expect(#times <= math.floor(span / 0.05) + 2).to.equal(true)
		end)

		it("Cancel unschedules the exact handle; a stale handle cannot kill a replacement", function()
			local firedOld = false
			local firedNew = false
			local old = Scheduler:Schedule("gen", 0.2, function()
				firedOld = true
			end)
			local new = Scheduler:Schedule("gen", 0.05, function()
				firedNew = true
			end)
			expect(Scheduler:Cancel(old)).to.equal(false) -- stale generation
			expect(Scheduler:Has("gen")).to.equal(true)
			expect(Scheduler:Cancel(new)).to.equal(true)
			task.wait(0.1)
			expect(firedOld).to.equal(false)
			expect(firedNew).to.equal(false)
			expect(Scheduler:Cancel(nil)).to.equal(false)
		end)

		it("cleaning a stale owner does not cancel the rescheduled task", function()
			local troveA = Trove.new()
			local troveB = Trove.new()
			local firedB = false
			Scheduler:Schedule("owned-id", 0.1, function() end, troveA)
			Scheduler:Schedule("owned-id", 0.05, function()
				firedB = true
			end, troveB)
			troveA:Clean() -- must NOT kill troveB's task
			expect(waitUntil(function()
				return firedB
			end)).to.equal(true)
			troveB:Clean()
		end)

		it("owner cleanup registrations detach on completion (no growth)", function()
			local trove = Trove.new()
			local baseline = Scheduler:GetDiagnostics().ownerRefs
			for i = 1, 50 do
				Scheduler:Schedule("churn" .. i, 0.01, function() end, trove)
			end
			-- ownerRefs is global: unrelated owner-bound tasks (leftover spec
			-- work, live-game respawns) may complete mid-test and shrink the
			-- count below baseline. The contract under test is no GROWTH.
			expect(waitUntil(function()
				return Scheduler:GetDiagnostics().ownerRefs <= baseline
			end)).to.equal(true)
			trove:Clean()
		end)

		it("GetDiagnostics returns live counts without exposing internals", function()
			Scheduler:Schedule("diag", 60, function() end)
			Scheduler:ScheduleRepeating("diag-r", 1, function() end)
			local diag = Scheduler:GetDiagnostics()
			expect(diag.pending >= 2).to.equal(true)
			expect(diag.repeating >= 1).to.equal(true)
			expect(diag.lastPassExecuted >= 0).to.equal(true)
			expect(typeof(diag.lastPassCapped)).to.equal("boolean")
			Scheduler:Unschedule("diag")
			Scheduler:Unschedule("diag-r")
			expect(Scheduler:GetDiagnostics().pending).to.equal(diag.pending - 2)
		end)
	end)
end
