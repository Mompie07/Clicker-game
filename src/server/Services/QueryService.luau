--!strict

local QueryService = {}
QueryService.Name = "QueryService"
QueryService.Dependencies = { "CombatantService", "SpatialQueryService", "TagService" }

local Loader = require(game.ReplicatedStorage.Shared.Framework.Loader)
local Guard = require(game.ReplicatedStorage.Shared.Framework.Guard)
local Sanity = require(game.ReplicatedStorage.Shared.Framework.Sanity)
local CombatantModule = require(game.ReplicatedStorage.Shared.Combat.Combatant)

export type Combatant = CombatantModule.Combatant

local CombatantService: any
local SpatialQueryService: any
local TagService: any

local Builder = {}
Builder.__index = Builder

export type QueryBuilder = typeof(setmetatable(
	{} :: {
		withTags: { string },
		withoutTags: { string },
		factions: { string },
		kinds: { string },
		mustBeAlive: boolean,
		inRange: { position: Vector3, radius: number }?,
		inBox: { cframe: CFrame, size: Vector3 }?,
		excludeIds: { [string]: boolean },
		limit: number?,
		sortPosition: Vector3?,
	},
	Builder
))

function Builder:WithTag(tag: string): QueryBuilder
	table.insert(self.withTags, tag)
	return self :: any
end

function Builder:WithoutTag(tag: string): QueryBuilder
	table.insert(self.withoutTags, tag)
	return self :: any
end

function Builder:WithFaction(faction: string): QueryBuilder
	table.insert(self.factions, faction)
	return self :: any
end

function Builder:OfKind(kind: "player" | "npc" | "summon" | "dummy"): QueryBuilder
	table.insert(self.kinds, kind)
	return self :: any
end

function Builder:Alive(): QueryBuilder
	self.mustBeAlive = true
	return self :: any
end

function Builder:InRange(position: Vector3, radius: number): QueryBuilder
	if self.inBox then
		error("QueryService: cannot combine InRange and InBox in the same query")
	end
	self.inRange = {
		position = Sanity.FiniteVector3(position),
		radius = Guard.Number(radius),
	}
	return self :: any
end

function Builder:InBox(cframe: CFrame, size: Vector3): QueryBuilder
	if self.inRange then
		error("QueryService: cannot combine InRange and InBox in the same query")
	end
	self.inBox = {
		cframe = cframe,
		size = size,
	}
	return self :: any
end

function Builder:ExcludeId(id: string): QueryBuilder
	self.excludeIds[id] = true
	return self :: any
end

function Builder:Limit(n: number): QueryBuilder
	local limit = Guard.IntegerInRange(n, 1, 100_000)
	self.limit = limit
	return self :: any
end

function Builder:SortByDistance(position: Vector3): QueryBuilder
	self.sortPosition = Sanity.FiniteVector3(position)
	return self :: any
end

local function matchesFilters(builder: QueryBuilder, combatant: Combatant): boolean
	if builder.mustBeAlive and not CombatantService:IsAlive(combatant) then
		return false
	end

	if builder.excludeIds[combatant.id] then
		return false
	end

	if #builder.factions > 0 then
		local ok = false
		for _, f in ipairs(builder.factions) do
			if combatant.faction == f then
				ok = true
				break
			end
		end
		if not ok then
			return false
		end
	end

	if #builder.kinds > 0 then
		local ok = false
		for _, k in ipairs(builder.kinds) do
			if combatant.kind == k then
				ok = true
				break
			end
		end
		if not ok then
			return false
		end
	end

	for _, tag in ipairs(builder.withTags) do
		if not TagService:Has(combatant, tag) then
			return false
		end
	end

	for _, tag in ipairs(builder.withoutTags) do
		if TagService:Has(combatant, tag) then
			return false
		end
	end

	return true
end

local function candidateList(builder: QueryBuilder): { Combatant }
	if #builder.kinds == 1 and #builder.factions == 0 then
		return CombatantService:GetByKind(builder.kinds[1])
	end
	if #builder.factions == 1 and #builder.kinds == 0 then
		return CombatantService:GetByFaction(builder.factions[1])
	end
	return CombatantService:GetAll()
end

local function distanceTo(position: Vector3, combatant: Combatant): number
	local root = CombatantService:GetRootPart(combatant)
	if not root then
		return math.huge
	end
	return (root.Position - position).Magnitude
end

local function applyLimitAndSort(builder: QueryBuilder, out: { Combatant })
	if builder.sortPosition then
		local distances: { [Combatant]: number } = {}
		for _, c in ipairs(out) do
			distances[c] = distanceTo(builder.sortPosition, c)
		end
		table.sort(out, function(a: Combatant, b: Combatant)
			return (distances[a] or math.huge) < (distances[b] or math.huge)
		end)
	end

	if builder.limit and #out > builder.limit then
		for i = #out, builder.limit + 1, -1 do
			table.remove(out, i)
		end
	end
end

function Builder:Execute(): { Combatant }
	local candidates: { Combatant }

	if self.inRange then
		local parts = SpatialQueryService:Radius(self.inRange.position, self.inRange.radius, nil)
		local seen: { [string]: boolean } = {}
		candidates = {}
		for _, part in ipairs(parts) do
			local combatant = CombatantService:GetByPart(part)
			if combatant and not seen[combatant.id] then
				seen[combatant.id] = true
				table.insert(candidates, combatant)
			end
		end
	elseif self.inBox then
		local parts = SpatialQueryService:Box(self.inBox.cframe, self.inBox.size, nil)
		local seen: { [string]: boolean } = {}
		candidates = {}
		for _, part in ipairs(parts) do
			local combatant = CombatantService:GetByPart(part)
			if combatant and not seen[combatant.id] then
				seen[combatant.id] = true
				table.insert(candidates, combatant)
			end
		end
	else
		candidates = candidateList(self :: any)
	end

	local out: { Combatant } = {}
	for _, combatant in ipairs(candidates) do
		if matchesFilters(self :: any, combatant) then
			table.insert(out, combatant)
		end
	end
	applyLimitAndSort(self :: any, out)
	return out
end

function QueryService:NewBuilder(): QueryBuilder
	return setmetatable({
		withTags = {},
		withoutTags = {},
		factions = {},
		kinds = {},
		mustBeAlive = false,
		inRange = nil,
		inBox = nil,
		excludeIds = {},
		limit = nil,
		sortPosition = nil,
	}, Builder) :: any
end

function QueryService:OnInit()
	CombatantService = Loader.GetService("CombatantService") :: any
	SpatialQueryService = Loader.GetService("SpatialQueryService") :: any
	TagService = Loader.GetService("TagService") :: any
end

return QueryService
