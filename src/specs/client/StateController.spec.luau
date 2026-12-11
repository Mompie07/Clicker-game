--# selene: allow(undefined_variable)
--!strict

local Players = game:GetService("Players")

local Loader = require(game.ReplicatedStorage.Shared.Framework.Loader)

return function()
	local StateController = Loader.GetService("StateController") :: any

	describe("StateController", function()
		it("publishes coherent state for the character that existed at client start", function()
			-- The local character spawns before client controllers finish
			-- starting; deferred wiring must have emitted LocalCharacterAdded
			-- and the initial LocalStateChanged sweep so current attribute
			-- reads are coherent for every consumer.
			local character = Players.LocalPlayer.Character
			expect(character).to.be.ok()
			expect(StateController:GetActionState()).to.be.ok()
			expect(StateController:HasStatus("Stunned")).to.equal(false)
			expect(StateController:HasStatus("Ragdolled")).to.equal(false)
		end)
	end)
end
