--!strict

local PlayerDataSchema = require(script.Parent.PlayerDataSchema)
local Migrations = require(script.Parent.Migrations)

local SessionData = {}

local function deepCopy(t: any): any
	if typeof(t) ~= "table" then
		return t
	end
	local c = {}
	for k, v in pairs(t) do
		c[k] = deepCopy(v)
	end
	return c
end

-- Mirrors ProfileStore's private ReconcileTable (the vendored module must not
-- change): fills missing string keys from the template, recursing only where
-- both sides are tables.
local function reconcile(target: any, template: any)
	for k, v in pairs(template) do
		if typeof(k) == "string" then
			if target[k] == nil then
				target[k] = if typeof(v) == "table" then deepCopy(v) else v
			elseif typeof(target[k]) == "table" and typeof(v) == "table" then
				reconcile(target[k], v)
			end
		end
	end
end

-- Transforms a raw loaded snapshot into session-ready data WITHOUT mutating
-- the input. Returns (true, preparedData) on success or (false, nil, reason)
-- on failure. `now` is injected so this function stays pure and testable.
function SessionData.Prepare(rawData: any, now: number): (boolean, any?, string?)
	if typeof(rawData) ~= "table" then
		return false, nil, "profile root is not a table"
	end

	-- Check the raw version BEFORE reconciling: a missing/corrupt SchemaVersion
	-- must reject, not be seeded to the current version from the template.
	local versionOk, versionErr = PlayerDataSchema.ValidateSchemaVersion(rawData.SchemaVersion)
	if not versionOk then
		return false, nil, `invalid schema version: {versionErr}`
	end

	local data = deepCopy(rawData)
	reconcile(data, PlayerDataSchema.DEFAULT_DATA)

	while data.SchemaVersion < PlayerDataSchema.SCHEMA_VERSION do
		local migrate = Migrations[data.SchemaVersion]
		if not migrate then
			return false, nil, `missing migration for schema version {data.SchemaVersion}`
		end
		local migOk, migErr = pcall(function()
			migrate(data)
		end)
		if not migOk then
			return false, nil, `migration v{data.SchemaVersion} errored: {migErr}`
		end
		data.SchemaVersion += 1
	end

	-- ValidateAll does not check SchemaVersion itself; a migration that wrote a
	-- wrong-but-numeric version must not slip through.
	local finalOk, finalErr = PlayerDataSchema.ValidateSchemaVersion(data.SchemaVersion)
	if not finalOk or data.SchemaVersion ~= PlayerDataSchema.SCHEMA_VERSION then
		return false, nil, `post-migration schema version invalid: {finalErr or data.SchemaVersion}`
	end

	local allOk, allErr = PlayerDataSchema.ValidateAll(data)
	if not allOk then
		return false, nil, `profile validation failed: {allErr}`
	end

	data.Meta.LastJoinTime = now
	if data.Meta.FirstJoinTime == 0 then
		data.Meta.FirstJoinTime = now
	end

	return true, data, nil
end

return SessionData
