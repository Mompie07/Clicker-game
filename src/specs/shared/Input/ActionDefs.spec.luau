--# selene: allow(undefined_variable)
--!strict

local ActionDefs = require(game.ReplicatedStorage.Shared.Input.ActionDefs)
local ActionStates = require(game.ReplicatedStorage.Shared.State.ActionStates)

return function()
	describe("ActionDefs", function()
		it("every action maps to a valid ActionState", function()
			for _, def in pairs(ActionDefs.Actions) do
				expect(ActionStates[def.state]).to.equal(def.state)
			end
		end)

		it("every action has required classification fields", function()
			for _, def in pairs(ActionDefs.Actions) do
				expect(typeof(def.held)).to.equal("boolean")
				expect(typeof(def.directional)).to.equal("boolean")
				expect(typeof(def.bufferable)).to.equal("boolean")
				expect(def.kind == "Tap" or def.kind == "Hold" or def.kind == "Charge").to.equal(true)
				if def.comboWindow ~= nil then
					expect(def.comboWindow > 0).to.equal(true)
				end
			end
		end)

		it("buffer and debounce windows are positive", function()
			expect(ActionDefs.BufferWindowSeconds > 0).to.equal(true)
			expect(ActionDefs.SendDebounceSeconds > 0).to.equal(true)
		end)

		it("module is deep-frozen", function()
			expect(function()
				(ActionDefs :: any).Actions.LightAttack.bufferable = false
			end).to.throw()
		end)
	end)
end
