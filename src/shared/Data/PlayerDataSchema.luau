--!strict

local ControlDefs = require(script.Parent.Parent.Input.ControlDefs)
local ProgressionDefs = require(script.Parent.Parent.Progression.ProgressionDefs)
local StatDefs = require(script.Parent.Parent.Stats.StatDefs)

local PlayerDataSchema = {}

PlayerDataSchema.SCHEMA_VERSION = 4

-- Domain bounds enforced by ValidateSection/ValidateAll. Identifiers are
-- length-capped and collections entry-capped to bound persisted payload size;
-- unknown historical ids are still accepted (never whitelisted against current
-- ItemDefs/MoveRegistry — that is gameplay authorization, not schema shape).
local MAX_ABILITY_SLOTS = 4
local MAX_ID_LENGTH = 64
local MAX_COLLECTION_ENTRIES = 512
PlayerDataSchema.MAX_ABILITY_SLOTS = MAX_ABILITY_SLOTS
PlayerDataSchema.MAX_ID_LENGTH = MAX_ID_LENGTH
PlayerDataSchema.MAX_COLLECTION_ENTRIES = MAX_COLLECTION_ENTRIES

export type PlayerData = {
	SchemaVersion: number,
	Currency: { Yen: number },
	Progression: { Level: number, XP: number },
	Stats: { AllocatedPoints: { [string]: number }, UnspentPoints: number },
	Abilities: { Unlocked: { [string]: boolean }, Equipped: { [number]: string } },
	Inventory: { Items: { [string]: number } },
	Settings: {
		Controls: { [string]: { kbm: string, pad: string, touch: string } },
		Camera: { ShiftLockEnabled: boolean },
	},
	Meta: { FirstJoinTime: number, LastJoinTime: number, TotalPlaytimeSeconds: number },
}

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

local function buildDefaultAllocatedPoints(): { [string]: number }
	local allocated = {}
	for statName in pairs(StatDefs.Stats) do
		allocated[statName] = 0
	end
	return allocated
end

local function buildDefaultUnlockedAbilities(): { [string]: boolean }
	return {
		Technique1 = true,
		Technique2 = true,
		Technique3 = true,
		Technique4 = true,
	}
end

local function buildDefaultEquippedAbilities(): { [number]: string }
	return {
		[1] = "Technique1",
		[2] = "Technique2",
		[3] = "Technique3",
		[4] = "Technique4",
	}
end

local DEFAULT_DATA: PlayerData = {
	SchemaVersion = 4,
	Currency = { Yen = 0 },
	Progression = { Level = 1, XP = 0 },
	Stats = { AllocatedPoints = buildDefaultAllocatedPoints(), UnspentPoints = 0 },
	Abilities = { Unlocked = buildDefaultUnlockedAbilities(), Equipped = buildDefaultEquippedAbilities() },
	Inventory = { Items = {} },
	Settings = { Controls = deepCopy(ControlDefs.DEFAULTS), Camera = { ShiftLockEnabled = false } },
	Meta = { FirstJoinTime = 0, LastJoinTime = 0, TotalPlaytimeSeconds = 0 },
}

local function deepFreeze(t: any)
	table.freeze(t)
	for _, v in pairs(t) do
		if typeof(v) == "table" then
			deepFreeze(v)
		end
	end
end

deepFreeze(DEFAULT_DATA)

PlayerDataSchema.DEFAULT_DATA = DEFAULT_DATA

-- Whitelisted client-writable camera settings: key -> expected typeof.
PlayerDataSchema.CAMERA_SETTING_KEYS = table.freeze({ ShiftLockEnabled = "boolean" })

PlayerDataSchema.REPLICATED_SECTIONS = { "Currency", "Progression", "Stats", "Abilities", "Inventory", "Settings" }

local function isFiniteNumber(v: any): boolean
	return typeof(v) == "number" and v == v and math.abs(v) ~= math.huge
end

local function isWholeNumber(v: any): boolean
	return isFiniteNumber(v) and v % 1 == 0
end

local function sortedKeys(t: { [string]: any }): { string }
	local keys = {}
	for k in pairs(t) do
		table.insert(keys, k)
	end
	table.sort(keys)
	return keys
end

local function validateExactKeys(data: any, allowed: { string }, context: string): (boolean, string?)
	if typeof(data) ~= "table" then
		return false, `{context} must be a table`
	end
	local allowedSet: { [string]: boolean } = {}
	for _, k in ipairs(allowed) do
		allowedSet[k] = true
	end
	for k in pairs(data) do
		if typeof(k) ~= "string" then
			return false, `{context} has a non-string key`
		end
		if not allowedSet[k] then
			return false, `{context} has unknown key "{k}"`
		end
	end
	return true, nil
end

local function validateCurrency(data: any): (boolean, string?)
	local ok, err = validateExactKeys(data, { "Yen" }, "Currency")
	if not ok then
		return ok, err
	end
	if not isWholeNumber(data.Yen) or data.Yen < 0 then
		return false, "Currency.Yen must be a non-negative integer"
	end
	return true, nil
end

local function validateProgression(data: any): (boolean, string?)
	local ok, err = validateExactKeys(data, { "Level", "XP" }, "Progression")
	if not ok then
		return ok, err
	end
	if
		not isWholeNumber(data.Level)
		or data.Level < ProgressionDefs.StartingLevel
		or data.Level > ProgressionDefs.MaxLevel
	then
		return false,
			`Progression.Level must be an integer from {ProgressionDefs.StartingLevel} to {ProgressionDefs.MaxLevel}`
	end
	if not isWholeNumber(data.XP) or data.XP < 0 then
		return false, "Progression.XP must be a non-negative integer"
	end
	return true, nil
end

local function validateStats(data: any): (boolean, string?)
	local ok, err = validateExactKeys(data, { "AllocatedPoints", "UnspentPoints" }, "Stats")
	if not ok then
		return ok, err
	end
	if typeof(data.AllocatedPoints) ~= "table" then
		return false, "Stats.AllocatedPoints must be a table"
	end
	for stat in pairs(StatDefs.Stats) do
		if data.AllocatedPoints[stat] == nil then
			return false, `Stats.AllocatedPoints is missing key "{stat}"`
		end
	end
	for stat, value in pairs(data.AllocatedPoints) do
		if not StatDefs.Stats[stat] then
			return false, `Stats.AllocatedPoints has unknown stat "{stat}"`
		end
		if not isWholeNumber(value) or value < 0 then
			return false, `Stats.AllocatedPoints.{stat} must be a non-negative integer`
		end
	end
	if not isWholeNumber(data.UnspentPoints) or data.UnspentPoints < 0 then
		return false, "Stats.UnspentPoints must be a non-negative integer"
	end
	return true, nil
end

local function validateInventory(data: any): (boolean, string?)
	local ok, err = validateExactKeys(data, { "Items" }, "Inventory")
	if not ok then
		return ok, err
	end
	if typeof(data.Items) ~= "table" then
		return false, "Inventory.Items must be a table"
	end
	local itemCount = 0
	for item, count in pairs(data.Items) do
		if typeof(item) ~= "string" then
			return false, "Inventory.Items has a non-string key"
		end
		if #item == 0 or #item > MAX_ID_LENGTH then
			return false, `Inventory.Items key "{item}" violates the identifier length limit`
		end
		if not isWholeNumber(count) or count < 0 then
			return false, `Inventory.Items["{item}"] must be a non-negative integer`
		end
		itemCount += 1
		if itemCount > MAX_COLLECTION_ENTRIES then
			return false, "Inventory.Items exceeds the entry limit"
		end
	end
	return true, nil
end

local function validateAbilities(data: any): (boolean, string?)
	local ok, err = validateExactKeys(data, { "Unlocked", "Equipped" }, "Abilities")
	if not ok then
		return ok, err
	end
	if typeof(data.Unlocked) ~= "table" then
		return false, "Abilities.Unlocked must be a table"
	end
	local unlockedCount = 0
	for k, v in pairs(data.Unlocked) do
		if typeof(k) ~= "string" then
			return false, "Abilities.Unlocked has a non-string key"
		end
		if #k == 0 or #k > MAX_ID_LENGTH then
			return false, `Abilities.Unlocked key "{k}" violates the identifier length limit`
		end
		if typeof(v) ~= "boolean" then
			return false, `Abilities.Unlocked["{k}"] must be a boolean`
		end
		unlockedCount += 1
		if unlockedCount > MAX_COLLECTION_ENTRIES then
			return false, "Abilities.Unlocked exceeds the entry limit"
		end
	end
	if typeof(data.Equipped) ~= "table" then
		return false, "Abilities.Equipped must be a table"
	end
	for slot, moveId in pairs(data.Equipped) do
		if typeof(slot) ~= "number" or slot % 1 ~= 0 or slot < 1 or slot > MAX_ABILITY_SLOTS then
			return false, `Abilities.Equipped has an invalid slot key (expected an integer 1-{MAX_ABILITY_SLOTS})`
		end
		if typeof(moveId) ~= "string" or #moveId == 0 or #moveId > MAX_ID_LENGTH then
			return false, `Abilities.Equipped[{slot}] must be a non-empty string within the identifier length limit`
		end
	end
	return true, nil
end

local BINDING_DEVICES: { [string]: boolean } = { kbm = true, pad = true, touch = true }

local function validateSettingsControls(controls: any): (boolean, string?)
	if typeof(controls) ~= "table" then
		return false, "Settings.Controls must be a table"
	end
	for action in pairs(controls) do
		if typeof(action) ~= "string" then
			return false, "Settings.Controls has a non-string key"
		end
		if not ControlDefs.DEFAULTS[action] then
			return false, `Settings.Controls has unknown action "{action}"`
		end
	end
	-- Completeness: every supported action must be present (reconcile normally
	-- fills missing actions at load; this catches a mutator removing one).
	for _, action in ipairs(sortedKeys(ControlDefs.DEFAULTS)) do
		if controls[action] == nil then
			return false, `Settings.Controls is missing action "{action}"`
		end
	end
	local seen: { [string]: { [string]: string } } = { kbm = {}, pad = {}, touch = {} }
	for _, action in ipairs(sortedKeys(controls)) do
		local binding = controls[action]
		if typeof(binding) ~= "table" then
			return false, `Settings.Controls["{action}"] must be a table`
		end
		for field in pairs(binding) do
			if not BINDING_DEVICES[field] then
				return false, `Settings.Controls["{action}"] has unexpected field "{tostring(field)}"`
			end
		end
		for _, device in ipairs({ "kbm", "pad", "touch" }) do
			local key = binding[device]
			if typeof(key) ~= "string" then
				return false, `Settings.Controls["{action}"].{device} must be a string`
			end
			if not ControlDefs.IsAllowed(device, key) then
				return false, `Settings.Controls["{action}"].{device} = "{key}" is not allowed`
			end
			local holder = seen[device][key]
			if holder ~= nil then
				return false, `Settings.Controls.{device} key "{key}" is bound to both "{holder}" and "{action}"`
			end
			seen[device][key] = action
		end
	end
	return true, nil
end

local function validateSettingsCamera(camera: any): (boolean, string?)
	local ok, err = validateExactKeys(camera, { "ShiftLockEnabled" }, "Settings.Camera")
	if not ok then
		return ok, err
	end
	for key, expectedType in pairs(PlayerDataSchema.CAMERA_SETTING_KEYS) do
		if typeof(camera[key]) ~= expectedType then
			return false, `Settings.Camera.{key} must be a {expectedType}`
		end
	end
	return true, nil
end

local function validateSettings(data: any): (boolean, string?)
	local ok, err = validateExactKeys(data, { "Controls", "Camera" }, "Settings")
	if not ok then
		return ok, err
	end
	ok, err = validateSettingsControls(data.Controls)
	if not ok then
		return ok, err
	end
	return validateSettingsCamera(data.Camera)
end

local function validateMeta(data: any): (boolean, string?)
	local ok, err = validateExactKeys(data, { "FirstJoinTime", "LastJoinTime", "TotalPlaytimeSeconds" }, "Meta")
	if not ok then
		return ok, err
	end
	for _, key in ipairs({ "FirstJoinTime", "LastJoinTime", "TotalPlaytimeSeconds" }) do
		if not isWholeNumber(data[key]) or data[key] < 0 then
			return false, `Meta.{key} must be a non-negative integer`
		end
	end
	return true, nil
end

local SECTION_VALIDATORS: { [string]: (any) -> (boolean, string?) } = {
	Currency = validateCurrency,
	Progression = validateProgression,
	Stats = validateStats,
	Inventory = validateInventory,
	Abilities = validateAbilities,
	Settings = validateSettings,
	Meta = validateMeta,
}

function PlayerDataSchema.ValidateSection(section: string, data: any): (boolean, string?)
	local validator = SECTION_VALIDATORS[section]
	if not validator then
		return false, `unknown section "{section}"`
	end
	return validator(data)
end

function PlayerDataSchema.ValidateSchemaVersion(v: any): (boolean, string?)
	if not isWholeNumber(v) then
		return false, `SchemaVersion must be a whole number, got {typeof(v)}={tostring(v)}`
	end
	if v < 1 then
		return false, `SchemaVersion {v} is below 1`
	end
	if v > PlayerDataSchema.SCHEMA_VERSION then
		return false, `SchemaVersion {v} is newer than the server supports ({PlayerDataSchema.SCHEMA_VERSION})`
	end
	return true, nil
end

function PlayerDataSchema.ValidateAll(data: any): (boolean, string?)
	if typeof(data) ~= "table" then
		return false, "profile root is not a table"
	end
	for section in pairs(SECTION_VALIDATORS) do
		local ok, err = PlayerDataSchema.ValidateSection(section, data[section])
		if not ok then
			return false, `{section}: {err}`
		end
	end
	return true, nil
end

return PlayerDataSchema
