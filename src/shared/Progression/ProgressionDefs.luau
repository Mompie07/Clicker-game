--!strict

local ProgressionDefs = {}

ProgressionDefs.MaxLevel = 20
ProgressionDefs.PointsPerLevel = 1
ProgressionDefs.StartingLevel = 1

function ProgressionDefs.XPForLevel(level: number): number
	return math.floor(100 * level ^ 1.5)
end

local function deepFreeze(t: any)
	table.freeze(t)
	for _, v in pairs(t) do
		if typeof(v) == "table" then
			deepFreeze(v)
		end
	end
end

deepFreeze(ProgressionDefs)

return ProgressionDefs
