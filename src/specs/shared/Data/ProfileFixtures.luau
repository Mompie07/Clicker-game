--!strict

--[[
	Hand-authored historical profile snapshots, one per supported schema
	version. These are literal tables — deliberately NOT derived from
	PlayerDataSchema.DEFAULT_DATA — so a change to current defaults can never
	silently rewrite what a v1/v2/v3 save actually looked like.

	Version differences exercised here:
	  v1: no Settings.Camera; stock kbm bindings Block=F / Parry=MouseButton2;
	      no LongDash action; Stats/Inventory/Abilities may be absent (they were
	      added later as additive reconciles, no version bump).
	  v2: Settings.Camera present; Block=P / Parry=F (post-swap).
	  v3: Block=MouseButton2 (RMB); still no LongDash.
	  v4: current shape (see PlayerDataSchema.DEFAULT_DATA).
]]

local PlayerDataSchema = require(game.ReplicatedStorage.Shared.Data.PlayerDataSchema)

local ProfileFixtures = {}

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

-- The nine pre-v4 semantic actions, at the released v1 kbm/pad/touch layout
-- (Block=F, Parry=MouseButton2 — the pre-swap stock layout).
local function v1Controls(): { [string]: { [string]: string } }
	return {
		LightAttack = { kbm = "MouseButton1", pad = "ButtonR2", touch = "CombatButton1" },
		HeavyAttack = { kbm = "R", pad = "ButtonX", touch = "CombatButton5" },
		Block = { kbm = "F", pad = "ButtonL2", touch = "CombatButton2" },
		Dodge = { kbm = "Q", pad = "ButtonB", touch = "CombatButton3" },
		Parry = { kbm = "MouseButton2", pad = "ButtonR3", touch = "CombatButton4" },
		TechniqueSlot1 = { kbm = "One", pad = "DPadUp", touch = "TechniqueButton1" },
		TechniqueSlot2 = { kbm = "Two", pad = "DPadRight", touch = "TechniqueButton2" },
		TechniqueSlot3 = { kbm = "Three", pad = "DPadDown", touch = "TechniqueButton3" },
		TechniqueSlot4 = { kbm = "Four", pad = "DPadLeft", touch = "TechniqueButton4" },
	}
end

local function v2Controls(): { [string]: { [string]: string } }
	local controls = v1Controls()
	controls.Block.kbm = "P"
	controls.Parry.kbm = "F"
	return controls
end

local function v3Controls(): { [string]: { [string]: string } }
	local controls = v2Controls()
	controls.Block.kbm = "MouseButton2"
	return controls
end

local function baseMeta(): { [string]: number }
	return { FirstJoinTime = 1700000000, LastJoinTime = 1700000100, TotalPlaytimeSeconds = 300 }
end

local function baseStats(): { [string]: any }
	return {
		AllocatedPoints = { Body = 0, InnateTechnique = 0, Endurance = 0, BindingVows = 0 },
		UnspentPoints = 0,
	}
end

local function baseAbilities(): { [string]: any }
	return {
		Unlocked = { Technique1 = true, Technique2 = true, Technique3 = true, Technique4 = true },
		Equipped = { [1] = "Technique1", [2] = "Technique2", [3] = "Technique3", [4] = "Technique4" },
	}
end

-- Minimal v1 save: the sections that existed at v1 only. Stats, Inventory,
-- and Abilities were additive reconciles — a genuinely old save may lack them
-- entirely and must be filled, not rejected.
function ProfileFixtures.V1(): any
	return {
		SchemaVersion = 1,
		Currency = { Yen = 0 },
		Progression = { Level = 1, XP = 0 },
		Settings = {
			Controls = v1Controls(),
		},
		Meta = baseMeta(),
	}
end

-- v1 save from a profile that had already been reconciled with the additive
-- sections and resaved (so every section is fully populated), plus a
-- legitimate custom binding (Dodge on T).
function ProfileFixtures.V1Custom(): any
	return {
		SchemaVersion = 1,
		Currency = { Yen = 1500 },
		Progression = { Level = 8, XP = 120 },
		Stats = {
			AllocatedPoints = { Body = 4, InnateTechnique = 2, Endurance = 1, BindingVows = 0 },
			UnspentPoints = 3,
		},
		Abilities = baseAbilities(),
		Inventory = { Items = { TrainingPotion = 2 } },
		Settings = {
			Controls = (function()
				local controls = v1Controls()
				controls.Dodge.kbm = "T"
				return controls
			end)(),
		},
		Meta = baseMeta(),
	}
end

-- v2 save: Settings.Camera exists; kbm layout is post-swap (Block=P, Parry=F).
function ProfileFixtures.V2(): any
	return {
		SchemaVersion = 2,
		Currency = { Yen = 250 },
		Progression = { Level = 3, XP = 40 },
		Stats = baseStats(),
		Abilities = baseAbilities(),
		Inventory = { Items = {} },
		Settings = {
			Controls = v2Controls(),
			Camera = { ShiftLockEnabled = false },
		},
		Meta = baseMeta(),
	}
end

-- v3 save: Block on MouseButton2; LongDash does not exist yet.
function ProfileFixtures.V3(): any
	return {
		SchemaVersion = 3,
		Currency = { Yen = 0 },
		Progression = { Level = 5, XP = 0 },
		Stats = baseStats(),
		Abilities = baseAbilities(),
		Inventory = { Items = {} },
		Settings = {
			Controls = v3Controls(),
			Camera = { ShiftLockEnabled = true },
		},
		Meta = baseMeta(),
	}
end

-- v3 save where a custom kbm binding already holds LongDash's default key (E).
-- Migrations[3] must move LongDash to the first free fallback, not the action.
function ProfileFixtures.V3KbmConflict(): any
	local data = ProfileFixtures.V3()
	data.Settings.Controls.Dodge.kbm = "E"
	return data
end

-- v3 save where a custom pad binding already holds ButtonL1.
function ProfileFixtures.V3PadConflict(): any
	local data = ProfileFixtures.V3()
	data.Settings.Controls.Parry.pad = "ButtonL1"
	return data
end

-- Corrupt v3 save: two actions share a pad key. Under per-device uniqueness
-- the load must be rejected with a named reason — reported, never silently
-- repaired, deleted, or reset.
function ProfileFixtures.V3DuplicateBinding(): any
	local data = ProfileFixtures.V3()
	data.Settings.Controls.LightAttack.pad = data.Settings.Controls.Dodge.pad
	return data
end

-- A valid current-version profile (identity case for SessionData.Prepare).
function ProfileFixtures.Current(): any
	return deepCopy(PlayerDataSchema.DEFAULT_DATA)
end

return ProfileFixtures
