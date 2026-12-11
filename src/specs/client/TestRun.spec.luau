--# selene: allow(undefined_variable)
--!strict

local Loader = require(game.ReplicatedStorage.Shared.Framework.Loader)

return function()
	local InputController = Loader.GetService("InputController") :: any

	describe("client test environment", function()
		it("mutes live input for the duration of the run", function()
			-- Run-scoped muting: ordinary Play leaves live input enabled; the
			-- runner must have muted it before any spec body executes.
			expect(InputController:IsLiveInputEnabled()).to.equal(false)
		end)
	end)
end
