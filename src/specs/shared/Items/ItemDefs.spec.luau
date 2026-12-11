--# selene: allow(undefined_variable)
--!strict

local ItemDefs = require(game.ReplicatedStorage.Shared.Items.ItemDefs)
local ProgressionDefs = require(game.ReplicatedStorage.Shared.Progression.ProgressionDefs)
local StatDefs = require(game.ReplicatedStorage.Shared.Stats.StatDefs)

return function()
	describe("ItemDefs", function()
		it("every item has a valid type and positive stack size", function()
			for _, def in pairs(ItemDefs.Items) do
				local t = def.Type
				expect(t == "Consumable" or t == "Weapon" or t == "Material").to.equal(true)
				expect(typeof(def.MaxStack) == "number").to.equal(true)
				expect(def.MaxStack % 1).to.equal(0)
				expect(def.MaxStack > 0).to.equal(true)
				expect(typeof(def.DisplayName) == "string").to.equal(true)
			end
		end)

		it("stat requirement keys are valid stats", function()
			for _, def in pairs(ItemDefs.Items) do
				local reqs = def.StatRequirements
				if reqs then
					for statName, points in pairs(reqs) do
						expect(StatDefs.IsStat(statName)).to.equal(true)
						expect(typeof(points) == "number").to.equal(true)
						expect(points > 0).to.equal(true)
					end
				end
			end
		end)

		it("level requirements are within the level cap", function()
			for _, def in pairs(ItemDefs.Items) do
				if def.LevelRequirement then
					expect(typeof(def.LevelRequirement) == "number").to.equal(true)
					expect(def.LevelRequirement % 1).to.equal(0)
					expect(def.LevelRequirement > 0).to.equal(true)
					expect(def.LevelRequirement <= ProgressionDefs.MaxLevel).to.equal(true)
				end
			end
		end)

		it("module is deep-frozen", function()
			expect(function()
				(ItemDefs :: any).Items.TrainingPotion.MaxStack = 100
			end).to.throw()
		end)
	end)
end
