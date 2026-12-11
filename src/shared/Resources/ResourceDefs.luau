--!strict

export type ResourceDef = {
	BaseMax: number,
	BaseRegenPerSecond: number,
	RegenDelayAfterSpend: number,
	ResetOnSpawn: boolean,
	ResetOnDeath: boolean,
	StartFull: boolean,
	ReplicateToOwner: boolean,
}

export type ResourceSnapshot = {
	[string]: { current: number, max: number }?,
}

local ResourceDefs = {}

local RESOURCES: { [string]: ResourceDef } = {
	CursedEnergy = {
		BaseMax = 100,
		BaseRegenPerSecond = 5,
		RegenDelayAfterSpend = 1.5,
		ResetOnSpawn = true,
		ResetOnDeath = false,
		StartFull = true,
		ReplicateToOwner = true,
	},
	Stamina = {
		BaseMax = 100,
		BaseRegenPerSecond = 15,
		RegenDelayAfterSpend = 0.5,
		ResetOnSpawn = true,
		ResetOnDeath = false,
		StartFull = true,
		ReplicateToOwner = true,
	},
}

function ResourceDefs.IsResource(resourceType: string): boolean
	return RESOURCES[resourceType] ~= nil
end

function ResourceDefs.Get(resourceType: string): ResourceDef?
	return RESOURCES[resourceType]
end

ResourceDefs.Resources = RESOURCES

local function deepFreeze(t: any)
	if table.isfrozen(t) then
		return
	end
	table.freeze(t)
	for _, v in pairs(t) do
		if typeof(v) == "table" then
			deepFreeze(v)
		end
	end
end

deepFreeze(ResourceDefs)

return ResourceDefs
