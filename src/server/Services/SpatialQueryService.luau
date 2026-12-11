--!strict

local SpatialQueryService = {}
SpatialQueryService.Name = "SpatialQueryService"
SpatialQueryService.Dependencies = {}

local Workspace = game:GetService("Workspace")

local Guard = require(game.ReplicatedStorage.Shared.Framework.Guard)
local Sanity = require(game.ReplicatedStorage.Shared.Framework.Sanity)

-- Sweep budget.  Blockcast is continuous, so these only control orientation
-- sampling and the maximum number of per-window engine calls.
local MAX_SWEEP_SAMPLES = 8
local MIN_TRANSLATION_STEP = 0.5
local MAX_ANGULAR_STEP = math.rad(45)
local MAX_BLOCKCAST_CALLS = 64

type BlockcastBudget = { remaining: number }

export type QueryFilter = {
	exclude: { Instance }?,
	include: { Instance }?,
	collisionGroup: string?,
	maxParts: number?,
}

local function resolveMaxParts(maxParts: number?): number?
	if not maxParts then
		return nil
	end
	if typeof(maxParts) ~= "number" or maxParts < 0 or math.floor(maxParts) ~= maxParts then
		error("SpatialQueryService: maxParts must be a non-negative integer")
	end
	if maxParts == 0 then
		return nil
	end
	return maxParts
end

local function applyResultLimit(out: { BasePart }, limit: number?)
	if not limit or #out <= limit then
		return
	end
	for i = #out, limit + 1, -1 do
		table.remove(out, i)
	end
end

local function validateFilter(filter: QueryFilter?)
	if not filter then
		return
	end
	if filter.include and filter.exclude then
		error("SpatialQueryService: cannot specify both include and exclude in a QueryFilter")
	end
	if filter.maxParts ~= nil then
		resolveMaxParts(filter.maxParts)
	end
end

local function validateCFrame(value: any, name: string): CFrame
	if typeof(value) ~= "CFrame" then
		error(`SpatialQueryService: {name} must be a CFrame`)
	end
	Sanity.FiniteVector3(value.Position)
	return value
end

local function validateVector3(value: any): Vector3
	return Sanity.FiniteVector3(value)
end

local function validatePositiveNumber(value: any, name: string): number
	local n = Guard.Number(value)
	if n <= 0 then
		error(`SpatialQueryService: {name} must be positive`)
	end
	return n
end

local function validateNonNegativeNumber(value: any, name: string): number
	local n = Guard.Number(value)
	if n < 0 then
		error(`SpatialQueryService: {name} must be non-negative`)
	end
	return n
end

local function validateBoxSize(value: any, name: string): Vector3
	local v = validateVector3(value)
	if v.X <= 0 or v.Y <= 0 or v.Z <= 0 then
		error(`SpatialQueryService: {name} components must be positive`)
	end
	return v
end

local function buildOverlapParams(filter: QueryFilter?): OverlapParams
	local params = OverlapParams.new()
	if filter then
		if filter.include then
			params.FilterDescendantsInstances = filter.include
			params.FilterType = Enum.RaycastFilterType.Include
		elseif filter.exclude then
			params.FilterDescendantsInstances = filter.exclude
			params.FilterType = Enum.RaycastFilterType.Exclude
		end

		local resolved = resolveMaxParts(filter.maxParts)
		if resolved then
			params.MaxParts = resolved
		end

		if filter.collisionGroup then
			params.CollisionGroup = filter.collisionGroup
		end
	end
	return params
end

local function buildRaycastParams(filter: QueryFilter?): RaycastParams
	local params = RaycastParams.new()
	if filter then
		if filter.include then
			params.FilterDescendantsInstances = filter.include
			params.FilterType = Enum.RaycastFilterType.Include
		elseif filter.exclude then
			params.FilterDescendantsInstances = filter.exclude
			params.FilterType = Enum.RaycastFilterType.Exclude
		end

		if filter.collisionGroup then
			params.CollisionGroup = filter.collisionGroup
		end
	end
	return params
end

-- Box and Sphere use Roblox bounding-box overlap semantics.
function SpatialQueryService:Box(worldCFrame: CFrame, size: Vector3, filter: QueryFilter?): { BasePart }
	validateCFrame(worldCFrame, "cframe")
	validateBoxSize(size, "size")
	validateFilter(filter)
	local params = buildOverlapParams(filter)

	local ok, result = pcall(Workspace.GetPartBoundsInBox, Workspace, worldCFrame, size, params)
	if not ok then
		error(`SpatialQueryService:Box failed: {result}`)
	end

	return result :: { BasePart }
end

function SpatialQueryService:Radius(position: Vector3, radius: number, filter: QueryFilter?): { BasePart }
	validateVector3(position)
	validateNonNegativeNumber(radius, "radius")
	validateFilter(filter)
	local params = buildOverlapParams(filter)

	local ok, result = pcall(Workspace.GetPartBoundsInRadius, Workspace, position, radius, params)
	if not ok then
		error(`SpatialQueryService:Radius failed: {result}`)
	end

	return result :: { BasePart }
end

function SpatialQueryService:Raycast(origin: Vector3, direction: Vector3, filter: QueryFilter?): RaycastResult?
	validateVector3(origin)
	validateVector3(direction)
	validateFilter(filter)
	local params = buildRaycastParams(filter)

	local ok, result = pcall(Workspace.Raycast, Workspace, origin, direction, params)
	if not ok then
		error(`SpatialQueryService:Raycast failed: {result}`)
	end

	return result :: RaycastResult?
end

-- Cylinder uses a conservative AABB test: each candidate's eight bounding-box
-- corners are transformed into cylinder-local space. If the local axis-aligned
-- bounds of those corners intersect the cylinder radius and height, the part is
-- included. This may produce false positives for rotated parts whose AABB
-- extends outside the true cylinder volume; the test is intentionally
-- conservative (soundsome false positives, no false negatives).
function SpatialQueryService:Cylinder(
	worldCFrame: CFrame,
	radius: number,
	height: number,
	filter: QueryFilter?
): { BasePart }
	validateCFrame(worldCFrame, "cframe")
	validatePositiveNumber(radius, "radius")
	validatePositiveNumber(height, "height")
	validateFilter(filter)

	local limit = resolveMaxParts(filter and filter.maxParts)

	local broadFilter: QueryFilter?
	if filter then
		broadFilter = {
			include = filter.include,
			exclude = filter.exclude,
			collisionGroup = filter.collisionGroup,
		}
	end

	local broadParts: { BasePart } = self:Box(worldCFrame, Vector3.new(2 * radius, height, 2 * radius), broadFilter)

	local out: { BasePart } = {}
	local radiusSquared = radius * radius
	local halfHeight = height / 2

	for _, part in ipairs(broadParts) do
		local cframe = part.CFrame
		local halfSize = part.Size / 2

		local minX, maxX = math.huge, -math.huge
		local minY, maxY = math.huge, -math.huge
		local minZ, maxZ = math.huge, -math.huge

		for x = -1, 1, 2 do
			for y = -1, 1, 2 do
				for z = -1, 1, 2 do
					local corner = cframe * Vector3.new(halfSize.X * x, halfSize.Y * y, halfSize.Z * z)
					local localPoint = worldCFrame:PointToObjectSpace(corner)
					if localPoint.X < minX then
						minX = localPoint.X
					end
					if localPoint.X > maxX then
						maxX = localPoint.X
					end
					if localPoint.Y < minY then
						minY = localPoint.Y
					end
					if localPoint.Y > maxY then
						maxY = localPoint.Y
					end
					if localPoint.Z < minZ then
						minZ = localPoint.Z
					end
					if localPoint.Z > maxZ then
						maxZ = localPoint.Z
					end
				end
			end
		end

		local closestX = math.clamp(0, minX, maxX)
		local closestZ = math.clamp(0, minZ, maxZ)
		local radial = closestX * closestX + closestZ * closestZ
		if radial <= radiusSquared and minY <= halfHeight and maxY >= -halfHeight then
			table.insert(out, part)
			if limit and #out >= limit then
				break
			end
		end
	end

	applyResultLimit(out, limit)
	return out
end

local function addToRaycastFilter(params: RaycastParams, inst: Instance)
	local add = (params :: any).AddToFilter
	if add and typeof(add) == "function" then
		add(params, inst)
	else
		local list = params.FilterDescendantsInstances
		table.insert(list, inst)
		params.FilterDescendantsInstances = list
	end
end

-- Returns true when collection stopped early (cast budget exhausted or result
-- cap reached), meaning further hits may exist that were not collected.
local function collectBlockcastHits(
	startCFrame: CFrame,
	endCFrame: CFrame,
	size: Vector3,
	params: RaycastParams,
	seen: { [BasePart]: boolean },
	out: { BasePart },
	limit: number?,
	budget: BlockcastBudget
): boolean
	-- Blockcast cannot enumerate through an include list: adding a found
	-- instance to the whitelist is a no-op, so the cast would repeatedly
	-- return the same part and burn the entire blockcast budget.
	if params.FilterType == Enum.RaycastFilterType.Include then
		return false
	end

	local direction = endCFrame.Position - startCFrame.Position
	if direction.Magnitude < 1e-4 then
		return false
	end

	while true do
		if budget.remaining <= 0 then
			return true
		end
		if limit and #out >= limit then
			return true
		end

		budget.remaining -= 1
		local ok, result = pcall(function()
			return (Workspace :: any):Blockcast(startCFrame, size, direction, params)
		end)
		if not ok or not result then
			if not ok then
				error(`SpatialQueryService:SweepBox Blockcast failed: {result}`)
			end
			return false
		end

		local inst = result.Instance
		if inst then
			addToRaycastFilter(params, inst)
			if inst:IsA("BasePart") and not seen[inst] then
				seen[inst] = true
				table.insert(out, inst)
				if limit and #out >= limit then
					return true
				end
			end
		end
	end
end

local function removeFromIncludeList(list: { Instance }, inst: Instance): { Instance }
	local remaining: { Instance } = {}
	for _, item in ipairs(list) do
		if item ~= inst then
			table.insert(remaining, item)
		end
	end
	return remaining
end

local function collectBaseParts(instances: { Instance }): { BasePart }
	local out: { BasePart } = {}
	for _, inst in ipairs(instances) do
		if inst:IsA("BasePart") then
			table.insert(out, inst)
		end
		for _, child in ipairs(inst:GetDescendants()) do
			if child:IsA("BasePart") then
				table.insert(out, child)
			end
		end
	end
	return out
end

-- Returns true when collection stopped early (cast budget exhausted or result
-- cap reached), meaning further hits may exist that were not collected.
local function collectBlockcastHitsInclude(
	startCFrame: CFrame,
	endCFrame: CFrame,
	size: Vector3,
	include: { Instance },
	collisionGroup: string?,
	seen: { [BasePart]: boolean },
	out: { BasePart },
	limit: number?,
	budget: BlockcastBudget
): boolean
	local direction = endCFrame.Position - startCFrame.Position
	if direction.Magnitude < 1e-4 then
		return false
	end

	local remaining = include
	while #remaining > 0 do
		if budget.remaining <= 0 then
			return true
		end
		if limit and #out >= limit then
			return true
		end

		budget.remaining -= 1
		local params = RaycastParams.new()
		params.FilterType = Enum.RaycastFilterType.Include
		params.FilterDescendantsInstances = remaining
		if collisionGroup then
			params.CollisionGroup = collisionGroup
		end

		local ok, result = pcall(function()
			return (Workspace :: any):Blockcast(startCFrame, size, direction, params)
		end)
		if not ok then
			error(`SpatialQueryService:SweepBox Blockcast include failed: {result}`)
		end
		if not result or not result.Instance then
			return false
		end

		local inst = result.Instance
		if inst:IsA("BasePart") and not seen[inst] then
			seen[inst] = true
			table.insert(out, inst)
			if limit and #out >= limit then
				return true
			end
		end
		remaining = removeFromIncludeList(remaining, inst)
	end
	return false
end

-- Returns true when the overlap result was cut short by the result cap.
local function collectBoxAt(
	worldCFrame: CFrame,
	size: Vector3,
	params: OverlapParams,
	seen: { [BasePart]: boolean },
	out: { BasePart },
	limit: number?
): boolean
	local ok, result = pcall(Workspace.GetPartBoundsInBox, Workspace, worldCFrame, size, params)
	if not ok then
		error(`SpatialQueryService:SweepBox overlap failed: {result}`)
	end

	for _, part in ipairs(result :: { BasePart }) do
		if limit and #out >= limit then
			return true
		end
		if not seen[part] then
			seen[part] = true
			table.insert(out, part)
		end
	end
	return false
end

-- SweepBox uses a bounded mix of Blockcast for translation and
-- GetPartBoundsInBox for orientation samples.  The result is the union of
-- all BaseParts whose bounding box overlaps the swept volume.
--
-- Returns (parts, truncated): truncated is true when the result may be
-- incomplete because a bound stopped collection — the result cap
-- (filter.maxParts) was reached or the per-call blockcast budget ran out.
-- The orientation sample cap is a documented conservative approximation and
-- does not by itself mark truncation.
function SpatialQueryService:SweepBox(
	fromCFrame: CFrame,
	toCFrame: CFrame,
	size: Vector3,
	filter: QueryFilter?
): ({ BasePart }, boolean)
	validateCFrame(fromCFrame, "fromCFrame")
	validateCFrame(toCFrame, "toCFrame")
	validateBoxSize(size, "size")
	validateFilter(filter)

	local limit = resolveMaxParts(filter and filter.maxParts)

	local broadFilter: QueryFilter?
	if filter then
		broadFilter = {
			include = filter.include,
			exclude = filter.exclude,
			collisionGroup = filter.collisionGroup,
		}
	end

	local overlapParams = buildOverlapParams(broadFilter)
	local raycastParams = buildRaycastParams(broadFilter)

	local translation = toCFrame.Position - fromCFrame.Position
	local distance = translation.Magnitude

	local fromRot = fromCFrame - fromCFrame.Position
	local toRot = toCFrame - toCFrame.Position
	local relative = fromRot:Inverse() * toRot
	local _, angle = (relative :: any):ToAxisAngle()

	local isInclude = filter ~= nil and filter.include ~= nil
	local includeParts: { Instance }? = nil
	local collisionGroup: string? = nil
	if filter then
		collisionGroup = filter.collisionGroup
		if filter.include then
			-- collectBaseParts returns { BasePart }, a subtype-compatible but
			-- not structurally-castable list; the helper only needs Instances.
			includeParts = collectBaseParts(filter.include) :: any
		end
	end
	local maxSamples = isInclude and 64 or MAX_SWEEP_SAMPLES
	local angularStep = isInclude and math.rad(10) or MAX_ANGULAR_STEP

	local steps = math.max(1, math.ceil(distance / MIN_TRANSLATION_STEP), math.ceil(math.abs(angle) / angularStep))
	steps = math.min(steps, maxSamples)

	local seen: { [BasePart]: boolean } = {}
	local out: { BasePart } = {}
	local blockcastBudget: BlockcastBudget = { remaining = MAX_BLOCKCAST_CALLS }
	local truncated = false

	-- Both paths interpolate intermediate frames with CFrame:Lerp so include
	-- and exclude sweeps cover identical geometry.
	local prevCFrame = fromCFrame
	truncated = collectBoxAt(prevCFrame, size, overlapParams, seen, out, limit) or truncated

	for i = 1, steps do
		if limit and #out >= limit then
			truncated = true
			break
		end
		if blockcastBudget.remaining <= 0 then
			truncated = true
			break
		end
		local currCFrame = fromCFrame:Lerp(toCFrame, i / steps)
		if includeParts then
			truncated = collectBlockcastHitsInclude(
				prevCFrame,
				currCFrame,
				size,
				includeParts,
				collisionGroup,
				seen,
				out,
				limit,
				blockcastBudget
			) or truncated
		else
			truncated = collectBlockcastHits(
				prevCFrame,
				currCFrame,
				size,
				raycastParams,
				seen,
				out,
				limit,
				blockcastBudget
			) or truncated
		end
		truncated = collectBoxAt(currCFrame, size, overlapParams, seen, out, limit) or truncated
		prevCFrame = currCFrame
	end

	applyResultLimit(out, limit)
	return out, truncated
end

return SpatialQueryService
