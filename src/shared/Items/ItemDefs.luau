--!strict

--[[
	Item definitions are pure data. Use/equip logic lives in ItemService on the server.
	This keeps client-visible shared modules gameplay-authoritative and freeze-safe.
--]]

export type ItemDef = {
	DisplayName: string,
	Type: "Consumable" | "Weapon" | "Material",
	MaxStack: number,
	StatRequirements: { [string]: number }?,
	LevelRequirement: number?,
}

local ItemDefs = {}

ItemDefs.Items = {
	TrainingPotion = {
		DisplayName = "Training Potion",
		Type = "Consumable",
		MaxStack = 10,
	} :: ItemDef,

	Grade4CursedTool = {
		DisplayName = "Grade 4 Cursed Tool",
		Type = "Weapon",
		MaxStack = 1,
		StatRequirements = { Body = 5 },
		LevelRequirement = 5,
	} :: ItemDef,

	CursedShard = {
		DisplayName = "Cursed Shard",
		Type = "Material",
		MaxStack = 50,
	} :: ItemDef,
} :: { [string]: ItemDef }

function ItemDefs.IsItem(itemId: string): boolean
	return ItemDefs.Items[itemId] ~= nil
end

-- Item types eligible for an equip path today; extend as equipment types land.
ItemDefs.EQUIPPABLE_TYPES = { Weapon = true } :: { [string]: boolean }

function ItemDefs.IsEquippable(itemId: string): boolean
	local def = ItemDefs.Items[itemId]
	return def ~= nil and ItemDefs.EQUIPPABLE_TYPES[def.Type] == true
end

local function deepFreeze(t: any)
	table.freeze(t)
	for _, v in pairs(t) do
		if typeof(v) == "table" then
			deepFreeze(v)
		end
	end
end

deepFreeze(ItemDefs)

return ItemDefs
