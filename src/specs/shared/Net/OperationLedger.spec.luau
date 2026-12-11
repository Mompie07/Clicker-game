--# selene: allow(undefined_variable)
--!strict

local OperationDefs = require(game.ReplicatedStorage.Shared.Net.OperationDefs)
local OperationLedger = require(game.ReplicatedStorage.Shared.Net.OperationLedger)

return function()
	describe("OperationLedger DedupStore", function()
		it("records the first result and never overwrites it", function()
			local store = OperationLedger.newDedup(8)
			local owner = {}
			store:Store(owner, 7, "UseItem", true, nil)
			store:Store(owner, 7, "UseItem", false, "corrupted-second-write")
			local entry = store:Get(owner, 7)
			expect(entry).to.be.ok()
			expect((entry :: any).accepted).to.equal(true)
			expect((entry :: any).reason).to.equal(nil)
		end)

		it("scopes entries to the owner and drops them on session end", function()
			local store = OperationLedger.newDedup(8)
			local a, b = {}, {}
			store:Store(a, 1, "AllocateStatPoint", true, nil)
			expect(store:Get(b, 1)).to.equal(nil)
			expect(store:Get(a, 1)).to.be.ok()
			store:Drop(a)
			expect(store:Get(a, 1)).to.equal(nil)
			-- Drop of one owner never disturbs another's ledger.
			store:Store(b, 2, "UseItem", false, "notOwned")
			store:Drop(a)
			expect(store:Get(b, 2)).to.be.ok()
		end)

		it("evicts the oldest entry at capacity so memory stays bounded", function()
			local store = OperationLedger.newDedup(3)
			local owner = {}
			for opId = 1, 5 do
				store:Store(owner, opId, "UseItem", true, nil)
			end
			expect(store:Count(owner)).to.equal(3)
			expect(store:Get(owner, 1)).to.equal(nil)
			expect(store:Get(owner, 2)).to.equal(nil)
			expect(store:Get(owner, 3)).to.be.ok()
			expect(store:Get(owner, 5)).to.be.ok()
		end)
	end)

	describe("OperationLedger Resolve", function()
		it("executes a fresh opId once and replays the verdict on retry", function()
			local store = OperationLedger.newDedup(8)
			local owner = {}
			local executions = 0
			local function exec()
				executions += 1
				return true, nil
			end

			local first, firstReplay = store:Resolve(owner, 7, "UseItem", exec)
			expect(first.accepted).to.equal(true)
			expect(firstReplay).to.equal(false)

			local second, secondReplay = store:Resolve(owner, 7, "UseItem", exec)
			expect(secondReplay).to.equal(true)
			expect(second.replayed).to.equal(true)
			expect(second.accepted).to.equal(true)
			expect(executions).to.equal(1)
		end)

		it("rejects a cross-op opId reuse without disturbing the recorded verdict", function()
			local store = OperationLedger.newDedup(8)
			local owner = {}
			store:Resolve(owner, 5, "SetControlBinding", function()
				return true, nil
			end)

			local result, replayed = store:Resolve(owner, 5, "SetCameraSetting", function()
				error("must not execute")
			end)
			expect(replayed).to.equal(false)
			expect(result.accepted).to.equal(false)
			expect(result.reason).to.equal("opIdReused")
			expect(result.op).to.equal("SetCameraSetting")

			-- The original op still replays its own recorded verdict.
			local replay, wasReplay = store:Resolve(owner, 5, "SetControlBinding", function()
				error("must not execute")
			end)
			expect(wasReplay).to.equal(true)
			expect(replay.op).to.equal("SetControlBinding")
			expect(replay.accepted).to.equal(true)
		end)

		it("resolves a throwing exec as a stored internalError rejection", function()
			local store = OperationLedger.newDedup(8)
			local owner = {}
			local result, replayed, execErr = store:Resolve(owner, 9, "AllocateStatPoint", function()
				error("injected failure")
			end)
			expect(replayed).to.equal(false)
			expect(execErr).to.be.ok()
			expect(result.accepted).to.equal(false)
			expect(result.reason).to.equal("internalError")

			-- The rejection is recorded: a retry replays it rather than
			-- re-running the failing body.
			local retry, retryReplayed = store:Resolve(owner, 9, "AllocateStatPoint", function()
				return true, nil
			end)
			expect(retryReplayed).to.equal(true)
			expect(retry.accepted).to.equal(false)
			expect(retry.reason).to.equal("internalError")
		end)

		it("rejects a reentrant same-opId request without poisoning the recorded verdict", function()
			local store = OperationLedger.newDedup(8)
			local owner = {}
			local inner: OperationDefs.OpResult? = nil
			local innerRan = false

			local result = store:Resolve(owner, 7, "UseItem", function()
				-- Reentrant call for the SAME (owner, opId) while exec is in
				-- flight: nothing is stored yet, so this is not a replay.
				local innerResult = store:Resolve(owner, 7, "UseItem", function()
					innerRan = true
					return false, "innerMustNotRun"
				end)
				inner = innerResult
				return true, nil
			end)
			expect(result.accepted).to.equal(true)
			expect(innerRan).to.equal(false)
			expect(inner).to.be.ok()
			expect((inner :: any).accepted).to.equal(false)
			expect((inner :: any).reason).to.equal("opIdInFlight")

			-- The stored verdict is the outer execution's: a later retry
			-- replays accepted, not the reentrant rejection.
			local replay, replayed = store:Resolve(owner, 7, "UseItem", function()
				return false, "mustNotExecute"
			end)
			expect(replayed).to.equal(true)
			expect(replay.accepted).to.equal(true)
			expect(replay.replayed).to.equal(true)
		end)

		it("allows a nested request for a different opId during exec", function()
			local store = OperationLedger.newDedup(8)
			local owner = {}
			local inner: OperationDefs.OpResult? = nil
			store:Resolve(owner, 7, "UseItem", function()
				local innerResult = store:Resolve(owner, 8, "UseItem", function()
					return true, nil
				end)
				inner = innerResult
				return true, nil
			end)
			expect(inner).to.be.ok()
			expect((inner :: any).accepted).to.equal(true)
			expect(store:Count(owner)).to.equal(2)
		end)

		it("errors on an out-of-range opId", function()
			local store = OperationLedger.newDedup(8)
			expect(function()
				store:Resolve({}, 0, "UseItem", function()
					return true, nil
				end)
			end).to.throw()
		end)
	end)

	describe("OperationLedger PendingTracker", function()
		it("tracks, resolves once, and drops unknown ids", function()
			local pending = OperationLedger.newPending(8)
			expect(pending:Track(1, "UseItem", 100)).to.equal(true)
			expect(pending:Resolve(1)).to.be.ok()
			expect(pending:Resolve(1)).to.equal(nil) -- second resolve: already gone
			expect(pending:Resolve(99)).to.equal(nil) -- never tracked
		end)

		it("refuses duplicate ids and sends past capacity", function()
			local pending = OperationLedger.newPending(2)
			expect(pending:Track(1, "UseItem", 0)).to.equal(true)
			expect(pending:Track(1, "UseItem", 0)).to.equal(false) -- duplicate id
			expect(pending:Track(2, "UseItem", 0)).to.equal(true)
			expect(pending:Track(3, "UseItem", 0)).to.equal(false) -- at capacity
			expect(pending:Count()).to.equal(2)
		end)

		it("prunes only entries older than the timeout", function()
			local pending = OperationLedger.newPending(8)
			pending:Track(1, "UseItem", 10)
			pending:Track(2, "UseItem", 110)
			local expired = pending:Prune(115, 10)
			expect(#expired).to.equal(1)
			expect(expired[1].opId).to.equal(1)
			expect(pending:Get(1)).to.equal(nil)
			expect(pending:Get(2)).to.be.ok()
		end)
	end)
end
