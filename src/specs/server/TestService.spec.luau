--# selene: allow(undefined_variable)
--!strict

local Loader = require(game.ReplicatedStorage.Shared.Framework.Loader)

return function()
	local TestService = Loader.GetService("TestService") :: any

	describe("TestService run session", function()
		it("marks the run active while suites execute", function()
			-- This spec only runs inside a TestService-managed run, so the
			-- session flag must be set. Ordinary Play must never set it.
			expect(TestService:IsRunActive()).to.equal(true)
		end)

		it("queues a second request instead of overlapping", function()
			-- An empty-suite request is harmless: it drains after this run.
			expect(TestService:RequestRun({})).to.equal("Queued")
		end)

		it("refuses direct single-suite calls while a run is active", function()
			local result, reason = TestService:RunSharedTests()
			expect(result).never.to.be.ok()
			expect(reason).to.equal("Busy")
		end)
	end)
end
