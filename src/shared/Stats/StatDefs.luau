--!strict

export type StatDef = {
	DisplayName: string,
	Order: number,
}

local StatDefs = {}

local STATS: { [string]: StatDef } = {
	Body = { DisplayName = "Body", Order = 1 },
	InnateTechnique = { DisplayName = "Innate Technique", Order = 2 },
	Endurance = { DisplayName = "Endurance", Order = 3 },
	BindingVows = { DisplayName = "Binding Vows", Order = 4 },
}

function StatDefs.IsStat(statName: string): boolean
	return STATS[statName] ~= nil
end

function StatDefs.GetStatNames(): { string }
	local names = {}
	for name in pairs(STATS) do
		table.insert(names, name)
	end
	return names
end

StatDefs.Stats = STATS

local function deepFreeze(t: any)
	table.freeze(t)
	for _, v in pairs(t) do
		if typeof(v) == "table" then
			deepFreeze(v)
		end
	end
end

deepFreeze(StatDefs)

return StatDefs
