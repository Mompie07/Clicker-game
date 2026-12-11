--# selene: allow(undefined_variable)
--!strict

local ControlDefs = require(game.ReplicatedStorage.Shared.Input.ControlDefs)
local PlayerDataSchema = require(game.ReplicatedStorage.Shared.Data.PlayerDataSchema)
local StatDefs = require(game.ReplicatedStorage.Shared.Stats.StatDefs)

local function isFrozen(t: any): boolean
	local ok = pcall(function()
		(t :: any).Foo = true
	end)
	return not ok
end

return function()
	describe("PlayerDataSchema", function()
		it("DEFAULT_DATA is frozen recursively", function()
			local data = PlayerDataSchema.DEFAULT_DATA
			expect(isFrozen(data)).to.equal(true)
			expect(isFrozen(data.Currency)).to.equal(true)
			expect(isFrozen(data.Meta)).to.equal(true)
		end)

		it("REPLICATED_SECTIONS all exist in DEFAULT_DATA", function()
			local data = PlayerDataSchema.DEFAULT_DATA
			for _, section in ipairs(PlayerDataSchema.REPLICATED_SECTIONS) do
				expect(data[section]).never.to.equal(nil)
			end
		end)

		it("Stats.AllocatedPoints contains every defined stat with value 0", function()
			local allocated = PlayerDataSchema.DEFAULT_DATA.Stats.AllocatedPoints
			for statName in pairs(StatDefs.Stats) do
				expect(allocated[statName]).to.equal(0)
			end
		end)

		it("Settings.Controls matches ControlDefs.DEFAULTS", function()
			expect(PlayerDataSchema.DEFAULT_DATA.Settings).to.be.ok()
			local controls = PlayerDataSchema.DEFAULT_DATA.Settings.Controls
			for actionName, binding in pairs(ControlDefs.DEFAULTS) do
				expect(controls[actionName]).to.be.ok()
				expect(controls[actionName].kbm).to.equal(binding.kbm)
				expect(controls[actionName].pad).to.equal(binding.pad)
			end
		end)

		it("Settings.Controls includes the LongDash defaults", function()
			local binding = PlayerDataSchema.DEFAULT_DATA.Settings.Controls.LongDash
			expect(binding).to.be.ok()
			expect(binding.kbm).to.equal("E")
			expect(binding.pad).to.equal("ButtonL1")
			expect(binding.touch).to.equal("CombatButton6")
			expect(ControlDefs.IsAllowed("touch", "CombatButton6")).to.equal(true)
		end)

		it("Settings.Controls is frozen recursively", function()
			local data = PlayerDataSchema.DEFAULT_DATA
			expect(isFrozen(data.Settings)).to.equal(true)
			expect(isFrozen(data.Settings.Controls)).to.equal(true)
			expect(isFrozen(data.Settings.Controls.LightAttack)).to.equal(true)
		end)

		it("Settings.Camera defaults to ShiftLockEnabled false and is frozen", function()
			local camera = PlayerDataSchema.DEFAULT_DATA.Settings.Camera
			expect(camera).to.be.ok()
			expect(camera.ShiftLockEnabled).to.equal(false)
			expect(isFrozen(camera)).to.equal(true)
		end)

		it("ValidateAll rejects a missing/extra/mistyped Settings.Camera", function()
			local function withCamera(camera: any)
				local corrupted = {}
				for k, v in pairs(PlayerDataSchema.DEFAULT_DATA) do
					(corrupted :: any)[k] = v
				end
				(corrupted :: any).Settings = {
					Controls = PlayerDataSchema.DEFAULT_DATA.Settings.Controls,
					Camera = camera,
				}
				return PlayerDataSchema.ValidateAll(corrupted)
			end

			expect(withCamera(nil)).to.equal(false)
			expect(withCamera({ ShiftLockEnabled = "yes" })).to.equal(false)
			expect(withCamera({ ShiftLockEnabled = true, Nope = 1 })).to.equal(false)
			expect(withCamera({ ShiftLockEnabled = true })).to.equal(true)
		end)

		it("DEFAULT_DATA SchemaVersion matches SCHEMA_VERSION", function()
			expect(PlayerDataSchema.DEFAULT_DATA.SchemaVersion).to.equal(PlayerDataSchema.SCHEMA_VERSION)
		end)

		it("ValidateSchemaVersion accepts current version", function()
			local ok, _ = PlayerDataSchema.ValidateSchemaVersion(PlayerDataSchema.SCHEMA_VERSION)
			expect(ok).to.equal(true)
		end)

		it("ValidateSchemaVersion rejects non-number versions", function()
			local ok, _ = PlayerDataSchema.ValidateSchemaVersion(nil)
			expect(ok).to.equal(false)
			ok, _ = PlayerDataSchema.ValidateSchemaVersion("1")
			expect(ok).to.equal(false)
		end)

		it("ValidateSchemaVersion rejects out-of-range versions", function()
			local ok, _ = PlayerDataSchema.ValidateSchemaVersion(0)
			expect(ok).to.equal(false)
			ok, _ = PlayerDataSchema.ValidateSchemaVersion(PlayerDataSchema.SCHEMA_VERSION + 1)
			expect(ok).to.equal(false)
		end)

		it("ValidateAll accepts DEFAULT_DATA", function()
			local ok, _ = PlayerDataSchema.ValidateAll(PlayerDataSchema.DEFAULT_DATA)
			expect(ok).to.equal(true)
		end)

		it("ValidateAll rejects a missing section", function()
			local corrupted = {}
			for k, v in pairs(PlayerDataSchema.DEFAULT_DATA) do
				(corrupted :: any)[k] = v
			end
			(corrupted :: any).Currency = nil
			local ok, err = PlayerDataSchema.ValidateAll(corrupted)
			expect(ok).to.equal(false)
			expect(tostring(err)).to.be.ok()
		end)

		it("ValidateAll rejects a corrupted section", function()
			local corrupted = {}
			for k, v in pairs(PlayerDataSchema.DEFAULT_DATA) do
				(corrupted :: any)[k] = v
			end
			(corrupted :: any).Currency = { Yen = "abc" }
			local ok, _ = PlayerDataSchema.ValidateAll(corrupted)
			expect(ok).to.equal(false)
		end)
	end)

	describe("ValidateSection domains", function()
		local function copyOf(section: string): any
			local source = (PlayerDataSchema.DEFAULT_DATA :: any)[section]
			local function cp(t: any): any
				if typeof(t) ~= "table" then
					return t
				end
				local c = {}
				for k, v in pairs(t) do
					c[k] = cp(v)
				end
				return c
			end
			return cp(source)
		end

		local function expectRejected(section: string, data: any)
			local ok, err = PlayerDataSchema.ValidateSection(section, data)
			expect(ok).to.equal(false)
			expect(err).to.be.ok()
		end

		it("rejects fractional, non-finite, and negative stat quantities", function()
			local stats = copyOf("Stats")
			stats.AllocatedPoints.Body = 1.5
			expectRejected("Stats", stats)

			stats = copyOf("Stats")
			stats.UnspentPoints = 0.5
			expectRejected("Stats", stats)

			stats = copyOf("Stats")
			stats.UnspentPoints = 0 / 0
			expectRejected("Stats", stats)

			stats = copyOf("Stats")
			stats.AllocatedPoints.Endurance = math.huge
			expectRejected("Stats", stats)

			stats = copyOf("Stats")
			stats.UnspentPoints = -1
			expectRejected("Stats", stats)
		end)

		it("rejects fractional Yen, XP, and Meta values", function()
			local currency = copyOf("Currency")
			currency.Yen = 2.5
			expectRejected("Currency", currency)

			local progression = copyOf("Progression")
			progression.XP = 9.5
			expectRejected("Progression", progression)

			local meta = copyOf("Meta")
			meta.TotalPlaytimeSeconds = 1.25
			expectRejected("Meta", meta)
		end)

		it("accepts whole-number countable fields", function()
			local stats = copyOf("Stats")
			stats.AllocatedPoints.Body = 12
			stats.UnspentPoints = 4
			expect(PlayerDataSchema.ValidateSection("Stats", stats)).to.equal(true)
		end)

		it("rejects equipped slots outside the supported range", function()
			for _, slot in ipairs({ 0, 5, 1.5, -2, 100 }) do
				local abilities = copyOf("Abilities")
				abilities.Equipped = { [slot] = "Technique1" }
				expectRejected("Abilities", abilities)
			end

			local stringSlot = copyOf("Abilities")
			stringSlot.Equipped = { ["1"] = "Technique1" } :: any
			expectRejected("Abilities", stringSlot)

			local missing = copyOf("Abilities")
			missing.Equipped = nil
			expectRejected("Abilities", missing)

			local ok = copyOf("Abilities")
			expect(PlayerDataSchema.ValidateSection("Abilities", ok)).to.equal(true)
		end)

		it("rejects over-length identifiers and oversized collections", function()
			local abilities = copyOf("Abilities")
			abilities.Equipped[1] = string.rep("y", PlayerDataSchema.MAX_ID_LENGTH + 1)
			expectRejected("Abilities", abilities)

			abilities = copyOf("Abilities")
			abilities.Unlocked[string.rep("x", PlayerDataSchema.MAX_ID_LENGTH + 1)] = true
			expectRejected("Abilities", abilities)

			local inventory = copyOf("Inventory")
			inventory.Items[string.rep("z", PlayerDataSchema.MAX_ID_LENGTH + 1)] = 1
			expectRejected("Inventory", inventory)

			inventory = copyOf("Inventory")
			for i = 1, PlayerDataSchema.MAX_COLLECTION_ENTRIES + 1 do
				inventory.Items[`item{i}`] = 1
			end
			expectRejected("Inventory", inventory)
		end)

		it("keeps unknown historical inventory/unlock ids", function()
			local inventory = copyOf("Inventory")
			inventory.Items["RemovedEventItem"] = 3
			expect(PlayerDataSchema.ValidateSection("Inventory", inventory)).to.equal(true)

			local abilities = copyOf("Abilities")
			abilities.Unlocked["RemovedTechnique"] = true
			expect(PlayerDataSchema.ValidateSection("Abilities", abilities)).to.equal(true)
		end)

		it("rejects a missing action and missing/extra binding fields", function()
			local controls = copyOf("Settings")
			controls.Controls.Dodge = nil
			expectRejected("Settings", controls)

			controls = copyOf("Settings")
			controls.Controls.Dodge = { kbm = "Q", pad = "ButtonB" }
			expectRejected("Settings", controls)

			controls = copyOf("Settings")
			controls.Controls.Dodge = { kbm = "Q", pad = "ButtonB", touch = "CombatButton3", xbox = "ButtonA" }
			expectRejected("Settings", controls)

			controls = copyOf("Settings")
			local badBinding = { kbm = "Q", pad = "ButtonB", touch = "CombatButton3" } :: any
			badBinding[1] = "Q"
			controls.Controls.Dodge = badBinding
			expectRejected("Settings", controls)

			controls = copyOf("Settings")
			controls.Controls.Dodge = "Q"
			expectRejected("Settings", controls)
		end)

		it("rejects per-device duplicate bindings", function()
			for _, device in ipairs({ "kbm", "pad", "touch" }) do
				local controls = copyOf("Settings")
				controls.Controls.Parry[device] = controls.Controls.Dodge[device]
				expectRejected("Settings", controls)
			end
		end)

		it("preserves a valid custom layout", function()
			local controls = copyOf("Settings")
			controls.Controls.Dodge.kbm = "T"
			controls.Controls.Parry.pad = "ButtonY"
			expect(PlayerDataSchema.ValidateSection("Settings", controls)).to.equal(true)
		end)
	end)
end
