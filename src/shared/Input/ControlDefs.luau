--!strict

export type Device = "kbm" | "pad" | "touch"

export type ControlBinding = {
	kbm: string,
	pad: string,
	touch: string,
}

local ControlDefs = {}

ControlDefs.Devices = { "kbm", "pad", "touch" } :: { Device }

local DEFAULTS: { [string]: ControlBinding } = {
	LightAttack = { kbm = "MouseButton1", pad = "ButtonR2", touch = "CombatButton1" },
	HeavyAttack = { kbm = "R", pad = "ButtonX", touch = "CombatButton5" },
	Block = { kbm = "MouseButton2", pad = "ButtonL2", touch = "CombatButton2" },
	Dodge = { kbm = "Q", pad = "ButtonB", touch = "CombatButton3" },
	LongDash = { kbm = "E", pad = "ButtonL1", touch = "CombatButton6" },
	Parry = { kbm = "F", pad = "ButtonR3", touch = "CombatButton4" },
	TechniqueSlot1 = { kbm = "One", pad = "DPadUp", touch = "TechniqueButton1" },
	TechniqueSlot2 = { kbm = "Two", pad = "DPadRight", touch = "TechniqueButton2" },
	TechniqueSlot3 = { kbm = "Three", pad = "DPadDown", touch = "TechniqueButton3" },
	TechniqueSlot4 = { kbm = "Four", pad = "DPadLeft", touch = "TechniqueButton4" },
}

local AllowedKbm: { [string]: boolean } = {}
local AllowedPad: { [string]: boolean } = {}
local AllowedTouch: { [string]: boolean } = {}

for c = string.byte("A"), string.byte("Z") do
	AllowedKbm[string.char(c)] = true
end

local digitKeyNames = { "Zero", "One", "Two", "Three", "Four", "Five", "Six", "Seven", "Eight", "Nine" }
for _, name in ipairs(digitKeyNames) do
	AllowedKbm[name] = true
end

local specialKbm = {
	"MouseButton1",
	"MouseButton2",
	"MouseButton3",
	"Space",
	"LeftShift",
	"RightShift",
	"LeftControl",
	"LeftAlt",
	"Tab",
	"Backspace",
	"Return",
	"Escape",
}
for _, name in ipairs(specialKbm) do
	AllowedKbm[name] = true
end

for i = 1, 12 do
	AllowedKbm["F" .. tostring(i)] = true
end

local specialPad = {
	"ButtonA",
	"ButtonB",
	"ButtonX",
	"ButtonY",
	"ButtonL1",
	"ButtonL2",
	"ButtonL3",
	"ButtonR1",
	"ButtonR2",
	"ButtonR3",
	"DPadUp",
	"DPadDown",
	"DPadLeft",
	"DPadRight",
}
for _, name in ipairs(specialPad) do
	AllowedPad[name] = true
end

local touchButtons = {
	"CombatButton1",
	"CombatButton2",
	"CombatButton3",
	"CombatButton4",
	"CombatButton5",
	"CombatButton6",
	"TechniqueButton1",
	"TechniqueButton2",
	"TechniqueButton3",
	"TechniqueButton4",
	"Thumbstick",
	"Tap",
}
for _, name in ipairs(touchButtons) do
	AllowedTouch[name] = true
end

local RESERVED: { [string]: { [string]: boolean } } = {
	kbm = {
		W = true,
		A = true,
		S = true,
		D = true,
		Up = true,
		Down = true,
		Left = true,
		Right = true,
		Space = true,
		Escape = true,
		LeftShift = true,
		RightShift = true,
		F9 = true,
		F11 = true,
		F12 = true,
	},
	pad = {},
	touch = {
		Thumbstick = true,
		Tap = true,
	},
}

function ControlDefs.IsReserved(device: string, keyName: string): boolean
	local deviceSet = RESERVED[device]
	if not deviceSet then
		return false
	end
	return deviceSet[keyName] == true
end

function ControlDefs.IsAllowed(device: string, keyName: string): boolean
	if ControlDefs.IsReserved(device, keyName) then
		return false
	end
	if device == "kbm" then
		return AllowedKbm[keyName] == true
	elseif device == "pad" then
		return AllowedPad[keyName] == true
	elseif device == "touch" then
		return AllowedTouch[keyName] == true
	end
	return false
end

ControlDefs.DEFAULTS = DEFAULTS
ControlDefs.RESERVED = RESERVED
ControlDefs.AllowedKbm = AllowedKbm
ControlDefs.AllowedPad = AllowedPad
ControlDefs.AllowedTouch = AllowedTouch

-- Deterministic total order of the bindable keys per device (whitelist minus
-- reserved), sorted once. Migrations use it as the exhaustive fallback order
-- so a displaced action always picks the same first-free key.
local OrderedAllowedKeys: { [string]: { string } } = { kbm = {}, pad = {}, touch = {} }
for key in pairs(AllowedKbm) do
	if ControlDefs.IsAllowed("kbm", key) then
		table.insert(OrderedAllowedKeys.kbm, key)
	end
end
for key in pairs(AllowedPad) do
	if ControlDefs.IsAllowed("pad", key) then
		table.insert(OrderedAllowedKeys.pad, key)
	end
end
for key in pairs(AllowedTouch) do
	if ControlDefs.IsAllowed("touch", key) then
		table.insert(OrderedAllowedKeys.touch, key)
	end
end
for _, keys in pairs(OrderedAllowedKeys) do
	table.sort(keys)
end
ControlDefs.OrderedAllowedKeys = OrderedAllowedKeys

export type ReverseMapConflict = {
	device: string,
	key: string,
	kept: string,
	dropped: string,
}

local function sortedActions(t: { [string]: any }): { string }
	local actions = {}
	for action in pairs(t) do
		if typeof(action) == "string" then
			table.insert(actions, action)
		end
	end
	table.sort(actions)
	return actions
end

-- Builds the device key -> action lookup from a controls table. Iteration is
-- sorted so a duplicate key resolves deterministically: the alphabetically
-- first action wins, losers are reported in `conflicts` — never silently
-- dropped. Non-table bindings and unknown device fields are skipped.
function ControlDefs.BuildReverseMap(
	controls: { [string]: any }
): ({ [string]: { [string]: string } }, { ReverseMapConflict })
	local reverse: { [string]: { [string]: string } } = { kbm = {}, pad = {}, touch = {} }
	local conflicts: { ReverseMapConflict } = {}
	for _, action in ipairs(sortedActions(controls)) do
		local binding = controls[action]
		if typeof(binding) == "table" then
			for _, device in ipairs(ControlDefs.Devices) do
				local key = binding[device]
				if typeof(key) == "string" then
					local holder = reverse[device][key]
					if holder == nil then
						reverse[device][key] = action
					else
						table.insert(conflicts, {
							device = device,
							key = key,
							kept = holder,
							dropped = action,
						})
					end
				end
			end
		end
	end
	return reverse, conflicts
end

-- Normalizes a replicated/persisted controls table into a complete, well-shaped
-- copy: every DEFAULTS action present with exactly {kbm, pad, touch}. Valid
-- custom keys are preserved; missing actions, missing/invalid keys, and
-- non-table bindings fall back to the default. Unknown actions and extra
-- binding fields are dropped. Every substitution appends an issue string for
-- diagnostics. The input is never mutated.
function ControlDefs.SanitizeControls(raw: any): ({ [string]: ControlBinding }, { string })
	local issues: { string } = {}
	local controls: { [string]: ControlBinding } = {}
	local source = if typeof(raw) == "table" then raw else {}
	for _, action in ipairs(sortedActions(DEFAULTS)) do
		local default = DEFAULTS[action]
		local binding: any = source[action]
		local clean: { [string]: string } = {}
		if typeof(binding) == "table" then
			for field in pairs(binding) do
				if field ~= "kbm" and field ~= "pad" and field ~= "touch" then
					table.insert(issues, `{action}: unexpected field {tostring(field)} dropped`)
				end
			end
			for _, device in ipairs(ControlDefs.Devices) do
				local key = binding[device]
				if typeof(key) == "string" and ControlDefs.IsAllowed(device, key) then
					clean[device] = key
				else
					table.insert(
						issues,
						`{action}.{device}: invalid key {tostring(key)} replaced with {default[device]}`
					)
					clean[device] = default[device]
				end
			end
		else
			if binding == nil then
				table.insert(issues, `{action}: missing binding filled with default`)
			else
				table.insert(issues, `{action}: non-table binding replaced with default`)
			end
			for _, device in ipairs(ControlDefs.Devices) do
				clean[device] = default[device]
			end
		end
		controls[action] = clean :: ControlBinding
	end
	if typeof(raw) == "table" then
		for action in pairs(raw) do
			if DEFAULTS[action] == nil then
				table.insert(issues, `unknown action {tostring(action)} dropped`)
			end
		end
	end
	return controls, issues
end

local function deepFreeze(t: any)
	table.freeze(t)
	for _, v in pairs(t) do
		if typeof(v) == "table" then
			deepFreeze(v)
		end
	end
end

deepFreeze(ControlDefs)

return ControlDefs
