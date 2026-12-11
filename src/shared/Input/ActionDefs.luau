--!strict

local ActionStates = require(game.ReplicatedStorage.Shared.State.ActionStates)

export type ActionKind = "Tap" | "Hold" | "Charge"

export type ActionDef = {
	state: string,
	kind: ActionKind,
	held: boolean,
	directional: boolean,
	bufferable: boolean,
	comboWindow: number?,
}

--[[
	ActionDefs maps a semantic action name to the state it requests plus
	input classification. All real timing now lives in the move definition
	and is owned by CombatService / ActionRunner.
--]]

local ActionDefs = {
	Actions = {
		LightAttack = {
			state = ActionStates.Attacking,
			kind = "Tap" :: ActionKind,
			held = false,
			directional = true,
			bufferable = true,
			comboWindow = 0.7,
		} :: ActionDef,
		HeavyAttack = {
			state = ActionStates.Attacking,
			kind = "Charge" :: ActionKind,
			held = false,
			directional = true,
			bufferable = false,
		} :: ActionDef,
		Block = {
			state = ActionStates.Blocking,
			kind = "Hold" :: ActionKind,
			held = true,
			directional = false,
			bufferable = false,
		} :: ActionDef,
		Dodge = {
			state = ActionStates.Dodging,
			kind = "Tap" :: ActionKind,
			held = false,
			directional = true,
			bufferable = true,
		} :: ActionDef,
		LongDash = {
			state = ActionStates.Dodging,
			kind = "Tap" :: ActionKind,
			held = false,
			directional = true,
			bufferable = true,
		} :: ActionDef,
		Parry = {
			state = ActionStates.Blocking,
			kind = "Tap" :: ActionKind,
			held = false,
			directional = false,
			bufferable = false,
		} :: ActionDef,
		TechniqueSlot1 = {
			state = ActionStates.UsingAbility,
			kind = "Tap" :: ActionKind,
			held = false,
			directional = true,
			bufferable = false,
		} :: ActionDef,
		TechniqueSlot2 = {
			state = ActionStates.UsingAbility,
			kind = "Tap" :: ActionKind,
			held = false,
			directional = true,
			bufferable = false,
		} :: ActionDef,
		TechniqueSlot3 = {
			state = ActionStates.UsingAbility,
			kind = "Tap" :: ActionKind,
			held = false,
			directional = true,
			bufferable = false,
		} :: ActionDef,
		TechniqueSlot4 = {
			state = ActionStates.UsingAbility,
			kind = "Tap" :: ActionKind,
			held = false,
			directional = true,
			bufferable = false,
		} :: ActionDef,
	} :: { [string]: ActionDef },

	BufferWindowSeconds = 0.3,
	SendDebounceSeconds = 0.1,
	DefaultHoldThreshold = 0.25,
	ChargeHoldThreshold = 0.5,
}

local function deepFreeze(t: any)
	table.freeze(t)
	for _, v in pairs(t) do
		if typeof(v) == "table" then
			deepFreeze(v)
		end
	end
end

deepFreeze(ActionDefs)

return ActionDefs
