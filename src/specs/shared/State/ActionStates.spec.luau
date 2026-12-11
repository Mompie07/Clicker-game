--# selene: allow(undefined_variable)
--!strict

local ActionStates = require(game.ReplicatedStorage.Shared.State.ActionStates)

return function()
	describe("ActionStates", function()
		it("all enum values are non-nil strings", function()
			local states = {
				ActionStates.Idle,
				ActionStates.Attacking,
				ActionStates.Blocking,
				ActionStates.Dodging,
				ActionStates.Casting,
				ActionStates.UsingAbility,
			}
			for _, state in ipairs(states) do
				expect(typeof(state)).to.equal("string")
				expect(state).never.to.equal(nil)
			end
		end)

		it("Idle is reachable from every state", function()
			local states = {
				ActionStates.Attacking,
				ActionStates.Blocking,
				ActionStates.Dodging,
				ActionStates.Casting,
				ActionStates.UsingAbility,
			}
			for _, from in ipairs(states) do
				expect(ActionStates.CanTransition(from, ActionStates.Idle)).to.equal(true)
			end
		end)

		it("every state is reachable from Idle", function()
			local states = {
				ActionStates.Attacking,
				ActionStates.Blocking,
				ActionStates.Dodging,
				ActionStates.Casting,
				ActionStates.UsingAbility,
			}
			for _, to in ipairs(states) do
				expect(ActionStates.CanTransition(ActionStates.Idle, to)).to.equal(true)
			end
		end)

		it("direct non-Idle transitions are disallowed", function()
			local states = {
				ActionStates.Attacking,
				ActionStates.Blocking,
				ActionStates.Dodging,
				ActionStates.Casting,
				ActionStates.UsingAbility,
			}
			for _, from in ipairs(states) do
				for _, to in ipairs(states) do
					if from ~= to then
						expect(ActionStates.CanTransition(from, to)).to.equal(false)
					end
				end
			end
		end)
	end)
end
