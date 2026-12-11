--!strict

local ActionStates = {}

ActionStates.Idle = "Idle"
ActionStates.Attacking = "Attacking"
ActionStates.Blocking = "Blocking"
ActionStates.Dodging = "Dodging"
ActionStates.Casting = "Casting"
ActionStates.UsingAbility = "UsingAbility"

local allStates = {
	ActionStates.Idle,
	ActionStates.Attacking,
	ActionStates.Blocking,
	ActionStates.Dodging,
	ActionStates.Casting,
	ActionStates.UsingAbility,
}

local TransitionTable: { [string]: { string } } = {}

for _, from in ipairs(allStates) do
	TransitionTable[from] = { ActionStates.Idle }
end
TransitionTable[ActionStates.Idle] = allStates

function ActionStates.CanTransition(from: string, to: string): boolean
	local allowed = TransitionTable[from]
	if not allowed then
		return false
	end
	return table.find(allowed, to) ~= nil
end

return ActionStates
