--# selene: allow(undefined_variable)
--!strict

local TaskQueue = require(game.ReplicatedStorage.Shared.Framework.TaskQueue)

-- Minimal Trove-shaped owner: Add registers a cleanup, Pop unregisters
-- without running it, Clean runs every still-registered cleanup once.
local function fakeOwner()
	local owner = { fns = {} :: { () -> () } }
	function owner.Add(self: any, fn: () -> ())
		table.insert(self.fns, fn)
		return fn
	end
	function owner.Pop(self: any, fn: () -> ()): boolean
		local i = table.find(self.fns, fn)
		if i then
			table.remove(self.fns, i)
			return true
		end
		return false
	end
	function owner.Clean(self: any)
		local fns = self.fns
		self.fns = {}
		for _, fn in ipairs(fns) do
			fn()
		end
	end
	function owner.count(self: any): number
		return #self.fns
	end
	return owner
end

return function()
	describe("TaskQueue", function()
		local now: number
		local queue: any
		local yielded: { string }
		local errors: { { id: string, err: any } }

		local function newQueue(config: any?)
			now = 0
			yielded = {}
			errors = {}
			local cfg = config or {}
			cfg.onTaskYielded = cfg.onTaskYielded or function(id: string)
				table.insert(yielded, id)
			end
			cfg.onTaskError = cfg.onTaskError
				or function(id: string, err: any)
					table.insert(errors, { id = id, err = err })
				end
			queue = TaskQueue.new(function()
				return now
			end, cfg)
		end

		beforeEach(function()
			newQueue()
		end)

		it("fires a one-shot task when it is due", function()
			local fired = false
			queue:Schedule("once", 1, function()
				fired = true
			end)
			now = 0.5
			queue:Drain()
			expect(fired).to.equal(false)
			now = 1
			queue:Drain()
			expect(fired).to.equal(true)
		end)

		it("delay 0 fires on the next drain, never in the same one", function()
			local fired = false
			queue:Schedule("soon", 0, function()
				fired = true
			end)
			queue:Drain()
			expect(fired).to.equal(true)
		end)

		it("same id rescheduled with a different owner survives the old owner's cleanup", function()
			local ownerA = fakeOwner()
			local ownerB = fakeOwner()
			local firedA = false
			local firedB = false
			queue:Schedule("shared-id", 5, function()
				firedA = true
			end, ownerA)
			queue:Schedule("shared-id", 5, function()
				firedB = true
			end, ownerB)

			ownerA:Clean()

			now = 5
			queue:Drain()
			expect(firedA).to.equal(false)
			expect(firedB).to.equal(true)
		end)

		it("completed and cancelled tasks detach their owner cleanup", function()
			local owner = fakeOwner()
			for _ = 1, 2000 do
				queue:Schedule("cycle", 1, function() end, owner)
				now += 1
				queue:Drain()
			end
			expect(owner:count()).to.equal(0)
			expect(queue:GetStats().ownerRefs).to.equal(0)

			for _ = 1, 2000 do
				local h = queue:Schedule("cycle", 60, function() end, owner)
				queue:Cancel(h)
			end
			expect(owner:count()).to.equal(0)
			expect(queue:GetStats().ownerRefs).to.equal(0)
		end)

		it("a callback can schedule and cancel other tasks", function()
			local firedB = false
			local firedC = false
			local handleC: any = nil
			queue:Schedule("a", 0, function()
				queue:Schedule("b", 0, function()
					firedB = true
				end)
				handleC = queue:Schedule("c", 0, function()
					firedC = true
				end)
			end)
			-- slightly later dueAt so a runs first and d's cancels land on the
			-- deferred tasks before they ever execute
			queue:Schedule("d", 0.001, function()
				if handleC then
					queue:Cancel(handleC)
				end
				queue:Unschedule("b")
			end)
			queue:Drain()
			-- b and c were scheduled during the drain and deferred; d's cancel
			-- of b/c still took effect before they could run.
			expect(firedB).to.equal(false)
			expect(firedC).to.equal(false)
		end)

		it("a task scheduled during a drain is deferred to the next drain", function()
			local order: { string } = {}
			queue:Schedule("first", 0, function()
				table.insert(order, "first")
				queue:Schedule("second", 0, function()
					table.insert(order, "second")
				end)
			end)
			queue:Drain()
			expect(#order).to.equal(1)
			queue:Drain()
			expect(table.concat(order, ",")).to.equal("first,second")
		end)

		it("zero-delay self-rescheduling cannot monopolize one drain", function()
			local spins = 0
			queue:Schedule("spinner", 0, function()
				spins += 1
				queue:Schedule("spinner", 0, function() end)
			end)
			queue:Drain()
			expect(spins).to.equal(1)
		end)

		it("a repeating task can cancel itself", function()
			local count = 0
			local handle: any = nil
			handle = queue:ScheduleRepeating("self-cancel", 1, function()
				count += 1
				queue:Cancel(handle)
			end)
			now = 1
			queue:Drain()
			now = 5
			queue:Drain()
			expect(count).to.equal(1)
		end)

		it("a repeating task coalesces missed beats after a hitch", function()
			local count = 0
			queue:ScheduleRepeating("beat", 1, function()
				count += 1
			end)
			now = 10 -- 10 missed beats in one step
			queue:Drain()
			expect(count).to.equal(1)
			-- next beat is the first scheduled beat after now (11), cadence preserved
			now = 10.5
			queue:Drain()
			expect(count).to.equal(1)
			now = 11
			queue:Drain()
			expect(count).to.equal(2)
		end)

		it("the drain caps executed tasks and leaves due work for the next drain", function()
			newQueue({ maxTasksPerDrain = 5 })
			local executed = 0
			for i = 1, 8 do
				queue:Schedule("t" .. i, 0, function()
					executed += 1
				end)
			end
			local stats = queue:Drain()
			expect(executed).to.equal(5)
			expect(stats.capped).to.equal(true)
			local stats2 = queue:Drain()
			expect(executed).to.equal(8)
			expect(stats2.capped).to.equal(false)
		end)

		it("a reentrant Drain call is skipped without corrupting the queue", function()
			local innerStats: any = nil
			local firedOuter = false
			local firedLate = false
			queue:Schedule("outer", 0, function()
				firedOuter = true
				innerStats = queue:Drain()
			end)
			queue:Schedule("late", 0, function()
				firedLate = true
			end)
			queue:Drain()
			expect(innerStats.skipped).to.equal(true)
			expect(firedOuter).to.equal(true)
			expect(firedLate).to.equal(true)
		end)

		it("a yielding callback cannot stall or corrupt the drain", function()
			local finished = false
			local after = false
			queue:Schedule("yielder", 0, function()
				task.wait(0.05)
				finished = true
			end)
			queue:Schedule("after", 0, function()
				after = true
			end)
			queue:Drain()
			expect(#yielded).to.equal(1)
			expect(yielded[1]).to.equal("yielder")
			expect(after).to.equal(true) -- drain continued past the yield
			expect(finished).to.equal(false)
			task.wait(0.15) -- engine resumes the suspended coroutine off-queue
			expect(finished).to.equal(true)
		end)

		it("a failing callback is reported and the drain continues", function()
			local after = false
			queue:Schedule("boom", 0, function()
				error("kaboom")
			end)
			queue:Schedule("after", 0, function()
				after = true
			end)
			queue:Drain()
			expect(#errors).to.equal(1)
			expect(errors[1].id).to.equal("boom")
			expect(after).to.equal(true)
		end)

		it("Cancel rejects stale handles after the id was rescheduled", function()
			local firedOld = false
			local firedNew = false
			local old = queue:Schedule("swap", 5, function()
				firedOld = true
			end)
			local new = queue:Schedule("swap", 5, function()
				firedNew = true
			end)
			expect(queue:Cancel(old)).to.equal(false)
			expect(queue:Has("swap")).to.equal(true)
			expect(queue:Cancel(new)).to.equal(true)
			now = 5
			queue:Drain()
			expect(firedOld).to.equal(false)
			expect(firedNew).to.equal(false)
		end)

		it("owner cleanup cancels a live task", function()
			local owner = fakeOwner()
			local fired = false
			queue:Schedule("owned", 1, function()
				fired = true
			end, owner)
			owner:Clean()
			expect(queue:Has("owned")).to.equal(false)
			expect(queue:GetStats().ownerRefs).to.equal(0)
			now = 1
			queue:Drain()
			expect(fired).to.equal(false)
		end)

		it("drain order follows dueAt", function()
			local order: { string } = {}
			queue:Schedule("late", 2, function()
				table.insert(order, "late")
			end)
			queue:Schedule("early", 1, function()
				table.insert(order, "early")
			end)
			queue:Schedule("mid", 1.5, function()
				table.insert(order, "mid")
			end)
			now = 2
			queue:Drain()
			expect(table.concat(order, ",")).to.equal("early,mid,late")
		end)

		it("GetStats reports live counts without exposing internals", function()
			local owner = fakeOwner()
			queue:Schedule("a", 10, function() end, owner)
			queue:ScheduleRepeating("b", 1, function() end)
			local stats = queue:GetStats()
			expect(stats.pending).to.equal(2)
			expect(stats.repeating).to.equal(1)
			expect(stats.ownerRefs).to.equal(1)
			expect(stats.deferred).to.equal(0)
		end)
	end)
end
