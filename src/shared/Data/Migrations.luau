--!strict

--[[
	Migrations[n] upgrades a profile from schema version n to n+1.
	Each migration MUTATES `data` IN PLACE and returns nothing.
	`data` is always a detached working copy prepared by SessionData —
	the live profile is committed only after the whole chain validates.
	Never replace the data table; never set SchemaVersion yourself —
	the runner increments it after each migration.
	Example:
	Migrations[1] = function(data: any)
		data.NewField = 0
	end
--]]

local ControlDefs = require(script.Parent.Parent.Input.ControlDefs)

local Migrations = {} :: { (data: any) -> () }

-- v1 -> v2: adds Settings.Camera, applies the Parry F / Block P binding swap
-- to untouched stock layouts, and resets any action bound to the now-reserved
-- Shift keys (a reserved binding fails ValidateAll and ends the session).
Migrations[1] = function(data: any)
	local settings = data.Settings
	if typeof(settings) ~= "table" then
		return
	end
	if typeof(settings.Camera) ~= "table" then
		settings.Camera = { ShiftLockEnabled = false }
	end

	local controls = settings.Controls
	if typeof(controls) ~= "table" then
		return
	end

	for action, binding in pairs(controls) do
		local default = ControlDefs.DEFAULTS[action]
		if default and typeof(binding) == "table" and (binding.kbm == "LeftShift" or binding.kbm == "RightShift") then
			binding.kbm = default.kbm
		end
	end

	local block = controls.Block
	local parry = controls.Parry
	if typeof(block) == "table" and block.kbm == "F" and typeof(parry) == "table" and parry.kbm == "MouseButton2" then
		block.kbm = "P"
		parry.kbm = "F"
	end
end

-- v2 -> v3: moves the stock kbm Block binding P -> MouseButton2 for untouched
-- stock layouts. Customized bindings, and layouts where another action already
-- holds MouseButton2, are left alone (never create a key conflict).
Migrations[2] = function(data: any)
	local settings = data.Settings
	if typeof(settings) ~= "table" then
		return
	end

	local controls = settings.Controls
	if typeof(controls) ~= "table" then
		return
	end

	local block = controls.Block
	if typeof(block) ~= "table" or block.kbm ~= "P" then
		return
	end

	for action, binding in pairs(controls) do
		if action ~= "Block" and typeof(binding) == "table" and binding.kbm == "MouseButton2" then
			return
		end
	end

	block.kbm = "MouseButton2"
end

-- v3 -> v4: adds the LongDash action. Reconcile has already seeded
-- Settings.Controls.LongDash with the stock binding (kbm E, pad ButtonL1,
-- touch CombatButton6); this migration only resolves conflicts — if another
-- action already holds LongDash's key on a device, LongDash takes the first
-- free key: the curated fallback list first, then the full ordered allowed-key
-- list (never create a key conflict). If no allowed key is free — only possible
-- when the stored layout already contained duplicate bindings — the conflict is
-- left in place: ValidateAll rejects the load with a named reason and the
-- persisted data is untouched.
Migrations[3] = function(data: any)
	local settings = data.Settings
	if typeof(settings) ~= "table" then
		return
	end

	local controls = settings.Controls
	if typeof(controls) ~= "table" then
		return
	end

	local default = ControlDefs.DEFAULTS.LongDash
	if typeof(controls.LongDash) ~= "table" then
		controls.LongDash = { kbm = default.kbm, pad = default.pad, touch = default.touch }
	end
	local binding = controls.LongDash

	-- A corrupt or no-longer-allowed binding falls back to the stock default;
	-- anything invalid would fail ValidateAll and end the session.
	for _, device in ipairs(ControlDefs.Devices) do
		if typeof(binding[device]) ~= "string" or not ControlDefs.IsAllowed(device, binding[device] :: string) then
			binding[device] = default[device]
		end
	end

	local preferredFallbacks: { [string]: { string } } = {
		kbm = { "G", "H", "V" },
		pad = { "ButtonY", "ButtonR1", "ButtonA" },
	}

	for _, device in ipairs(ControlDefs.Devices) do
		local taken: { [string]: boolean } = {}
		for action, other in pairs(controls) do
			if action ~= "LongDash" and typeof(other) == "table" and typeof(other[device]) == "string" then
				taken[other[device]] = true
			end
		end
		if taken[binding[device]] then
			for _, key in ipairs(preferredFallbacks[device] or {}) do
				if not taken[key] then
					binding[device] = key
					break
				end
			end
			if taken[binding[device]] then
				for _, key in ipairs(ControlDefs.OrderedAllowedKeys[device]) do
					if not taken[key] then
						binding[device] = key
						break
					end
				end
			end
			-- No free key at all: keep the conflicting key; ValidateAll rejects
			-- the load so corrupt data is reported, never silently rewritten.
		end
	end
end

return Migrations
