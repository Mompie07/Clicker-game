--# selene: allow(undefined_variable)
--!strict

local SessionData = require(game.ReplicatedStorage.Shared.Data.SessionData)
local PlayerDataSchema = require(game.ReplicatedStorage.Shared.Data.PlayerDataSchema)
local Migrations = require(game.ReplicatedStorage.Shared.Data.Migrations)
local ProfileFixtures = require(game.ReplicatedStorage.Shared.Specs.Data.ProfileFixtures)
local Expectation: any = (require(game.ReplicatedStorage.DevPackages.TestEZ) :: any).Expectation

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

local function deepEqual(a: any, b: any): boolean
	if typeof(a) ~= "table" or typeof(b) ~= "table" then
		-- NaN ~= NaN, but a copied NaN is still the same value.
		if a ~= a and b ~= b then
			return true
		end
		return a == b
	end
	for k, v in pairs(a) do
		if not deepEqual(v, b[k]) then
			return false
		end
	end
	for k in pairs(b) do
		if a[k] == nil then
			return false
		end
	end
	return true
end

-- TestEZ injects `expect` only into each `it` callback's environment; these
-- module-level helpers use the same vendored Expectation implementation.
local function expectValue(value: any): any
	return Expectation.new(value)
end

local function expectRejected(raw: any)
	local before = deepCopy(raw)
	local ok, prepared, reason = SessionData.Prepare(raw, 1000)
	expectValue(ok).to.equal(false)
	expectValue(prepared).to.equal(nil)
	expectValue(reason).to.be.ok()
	expectValue(deepEqual(raw, before)).to.equal(true)
end

local function expectUpgraded(raw: any): any
	local before = deepCopy(raw)
	local ok, prepared, reason = SessionData.Prepare(raw, 1000)
	expectValue(ok).to.equal(true)
	if not ok then
		warn(reason)
		return nil
	end
	expectValue(prepared.SchemaVersion).to.equal(PlayerDataSchema.SCHEMA_VERSION)
	expectValue(deepEqual(raw, before)).to.equal(true)
	local valid, err = PlayerDataSchema.ValidateAll(prepared)
	expectValue(valid).to.equal(true)
	if not valid then
		warn(err)
	end
	return prepared
end

return function()
	describe("SessionData.Prepare", function()
		it("accepts a valid current-version snapshot and returns a detached copy", function()
			local raw = ProfileFixtures.Current()
			local ok, prepared, reason = SessionData.Prepare(raw, 1000)
			expect(ok).to.equal(true)
			expect(reason).to.equal(nil)
			expect(prepared).to.be.ok()
			expect(prepared).never.to.equal(raw)
		end)

		it("leaves a valid current profile unchanged apart from Meta stamps", function()
			local raw = ProfileFixtures.Current()
			raw.Meta.FirstJoinTime = 500
			raw.Meta.LastJoinTime = 700
			raw.Meta.TotalPlaytimeSeconds = 42
			local ok, prepared = SessionData.Prepare(raw, 1234)
			expect(ok).to.equal(true)
			local expected = deepCopy(raw)
			expected.Meta.LastJoinTime = 1234
			expect(deepEqual(prepared, expected)).to.equal(true)
		end)

		it("never mutates its input", function()
			local raw = ProfileFixtures.V1()
			local before = deepCopy(raw)
			SessionData.Prepare(raw, 1000)
			expect(deepEqual(raw, before)).to.equal(true)
		end)

		it("upgrades a bare v1 fixture through the real migration chain", function()
			local prepared = expectUpgraded(ProfileFixtures.V1())
			expect(prepared.Settings.Camera.ShiftLockEnabled).to.equal(false)
			expect(prepared.Settings.Controls.Block.kbm).to.equal("MouseButton2")
			expect(prepared.Settings.Controls.Parry.kbm).to.equal("F")
			expect(prepared.Settings.Controls.LongDash.kbm).to.equal("E")
			-- Additive sections absent from the v1 save are reconciled in.
			expect(prepared.Stats.AllocatedPoints.Body).to.equal(0)
			expect(prepared.Inventory.Items).to.be.ok()
			expect(prepared.Abilities.Equipped[1]).to.equal("Technique1")
		end)

		it("upgrades a v1 fixture with custom bindings and partial stats", function()
			local raw = ProfileFixtures.V1Custom()
			-- A stat added after the save was written: reconcile fills it in.
			raw.Stats.AllocatedPoints.Endurance = nil
			local prepared = expectUpgraded(raw)
			-- Custom binding survives every migration untouched.
			expect(prepared.Settings.Controls.Dodge.kbm).to.equal("T")
			expect(prepared.Stats.AllocatedPoints.Endurance).to.equal(0)
			expect(prepared.Stats.AllocatedPoints.Body).to.equal(4)
			expect(prepared.Stats.UnspentPoints).to.equal(3)
			expect(prepared.Inventory.Items.TrainingPotion).to.equal(2)
		end)

		it("upgrades a v2 fixture", function()
			local prepared = expectUpgraded(ProfileFixtures.V2())
			expect(prepared.Settings.Controls.Block.kbm).to.equal("MouseButton2")
			expect(prepared.Settings.Controls.LongDash.kbm).to.equal("E")
		end)

		it("upgrades a v3 fixture and seeds LongDash", function()
			local prepared = expectUpgraded(ProfileFixtures.V3())
			expect(prepared.Settings.Controls.LongDash.kbm).to.equal("E")
			expect(prepared.Settings.Controls.LongDash.pad).to.equal("ButtonL1")
			expect(prepared.Settings.Camera.ShiftLockEnabled).to.equal(true)
		end)

		it("upgrades a v3 fixture with a kbm conflict to the first free fallback", function()
			local prepared = expectUpgraded(ProfileFixtures.V3KbmConflict())
			expect(prepared.Settings.Controls.Dodge.kbm).to.equal("E")
			expect(prepared.Settings.Controls.LongDash.kbm).to.equal("G")
		end)

		it("rejects a v3 fixture with a pre-existing duplicate binding without mutating it", function()
			expectRejected(ProfileFixtures.V3DuplicateBinding())
		end)

		it("rejects fractional, non-finite, and negative stat quantities", function()
			local fractional = ProfileFixtures.Current()
			fractional.Stats.AllocatedPoints.Body = 1.5
			expectRejected(fractional)

			local fractionalUnspent = ProfileFixtures.Current()
			fractionalUnspent.Stats.UnspentPoints = 0.5
			expectRejected(fractionalUnspent)

			local nan = ProfileFixtures.Current()
			nan.Stats.UnspentPoints = 0 / 0
			expectRejected(nan)

			local infinite = ProfileFixtures.Current()
			infinite.Stats.AllocatedPoints.Body = math.huge
			expectRejected(infinite)

			local negative = ProfileFixtures.Current()
			negative.Stats.UnspentPoints = -1
			expectRejected(negative)
		end)

		it("rejects fractional countable fields outside Stats", function()
			local yen = ProfileFixtures.Current()
			yen.Currency.Yen = 2.5
			expectRejected(yen)

			local xp = ProfileFixtures.Current()
			xp.Progression.XP = 1.5
			expectRejected(xp)

			local meta = ProfileFixtures.Current()
			meta.Meta.TotalPlaytimeSeconds = 10.5
			expectRejected(meta)
		end)

		it("rejects equipped slots outside the supported range", function()
			local slotZero = ProfileFixtures.Current()
			slotZero.Abilities.Equipped = { [0] = "Technique1" }
			expectRejected(slotZero)

			local slotFive = ProfileFixtures.Current()
			slotFive.Abilities.Equipped = { [1] = "Technique1", [5] = "Technique2" }
			expectRejected(slotFive)

			local slotFractional = ProfileFixtures.Current()
			slotFractional.Abilities.Equipped = { [1.5] = "Technique1" }
			expectRejected(slotFractional)

			local slotString = ProfileFixtures.Current()
			slotString.Abilities.Equipped = { ["1"] = "Technique1" } :: any
			expectRejected(slotString)
		end)

		it("rejects oversized identifiers and collections", function()
			local longItem = ProfileFixtures.Current()
			longItem.Inventory.Items[string.rep("x", PlayerDataSchema.MAX_ID_LENGTH + 1)] = 1
			expectRejected(longItem)

			local longMove = ProfileFixtures.Current()
			longMove.Abilities.Equipped[1] = string.rep("y", PlayerDataSchema.MAX_ID_LENGTH + 1)
			expectRejected(longMove)

			local crowded = ProfileFixtures.Current()
			for i = 1, PlayerDataSchema.MAX_COLLECTION_ENTRIES + 1 do
				crowded.Inventory.Items[`item{i}`] = 1
			end
			expectRejected(crowded)
		end)

		it("reconciles missing additive fields instead of rejecting", function()
			-- Missing string keys are filled from the template before validation:
			-- a dropped action or a dropped device key is healed, not rejected.
			local missingAction = ProfileFixtures.Current()
			missingAction.Settings.Controls.Dodge = nil
			local prepared = expectUpgraded(missingAction)
			expect(prepared.Settings.Controls.Dodge.kbm).to.equal("Q")

			local missingDevice = ProfileFixtures.Current()
			missingDevice.Settings.Controls.Dodge = { kbm = "Q", pad = "ButtonB" } :: any
			prepared = expectUpgraded(missingDevice)
			expect(prepared.Settings.Controls.Dodge.touch).to.equal("CombatButton3")

			-- A dropped additive table is refilled from defaults, not rejected.
			local missingEquipped = ProfileFixtures.Current()
			missingEquipped.Abilities.Equipped = nil
			prepared = expectUpgraded(missingEquipped)
			expect(prepared.Abilities.Equipped[1]).to.equal("Technique1")
		end)

		it("rejects extra nested binding fields that reconcile cannot heal", function()
			local extraField = ProfileFixtures.Current()
			extraField.Settings.Controls.Dodge =
				{ kbm = "Q", pad = "ButtonB", touch = "CombatButton3", xbox = "ButtonA" } :: any
			expectRejected(extraField)

			local numericField = ProfileFixtures.Current()
			local badBinding = { kbm = "Q", pad = "ButtonB", touch = "CombatButton3" } :: any
			badBinding[1] = "Q"
			numericField.Settings.Controls.Dodge = badBinding
			expectRejected(numericField)
		end)

		it("rejects per-device duplicate bindings on kbm, pad, and touch", function()
			local kbm = ProfileFixtures.Current()
			kbm.Settings.Controls.Parry.kbm = "Q"
			expectRejected(kbm)

			local pad = ProfileFixtures.Current()
			pad.Settings.Controls.Parry.pad = "ButtonB"
			expectRejected(pad)

			local touch = ProfileFixtures.Current()
			touch.Settings.Controls.Parry.touch = "CombatButton3"
			expectRejected(touch)
		end)

		it("rejects a non-table root", function()
			local ok, _, reason = SessionData.Prepare("not a table", 1000)
			expect(ok).to.equal(false)
			expect(reason).to.be.ok()
		end)

		it("rejects a corrupt SchemaVersion", function()
			local ok = SessionData.Prepare({ SchemaVersion = "x" }, 1000)
			expect(ok).to.equal(false)
		end)

		it("rejects a SchemaVersion newer than the server supports", function()
			local raw = ProfileFixtures.Current()
			raw.SchemaVersion = PlayerDataSchema.SCHEMA_VERSION + 1
			local ok = SessionData.Prepare(raw, 1000)
			expect(ok).to.equal(false)
			expect(raw.SchemaVersion).to.equal(PlayerDataSchema.SCHEMA_VERSION + 1)
		end)

		it("rejects data that fails ValidateAll", function()
			local raw = ProfileFixtures.Current()
			raw.Currency.Yen = -1
			local ok, _, reason = SessionData.Prepare(raw, 1000)
			expect(ok).to.equal(false)
			expect(reason).to.be.ok()
			expect(raw.Currency.Yen).to.equal(-1)
		end)

		it("reports a migration that errors instead of throwing", function()
			local real = Migrations[1]
			local ok, _, reason
			local ran = pcall(function()
				Migrations[1] = function()
					error("boom")
				end
				ok, _, reason = SessionData.Prepare(ProfileFixtures.V1(), 1000)
			end)
			Migrations[1] = real
			expect(ran).to.equal(true)
			expect(ok).to.equal(false)
			expect(reason).to.be.ok()
		end)

		it("stamps Meta with the injected time", function()
			local raw = ProfileFixtures.Current()
			raw.Meta.FirstJoinTime = 0
			raw.Meta.LastJoinTime = 0
			local ok, prepared = SessionData.Prepare(raw, 1234)
			expect(ok).to.equal(true)
			expect(prepared.Meta.FirstJoinTime).to.equal(1234)
			expect(prepared.Meta.LastJoinTime).to.equal(1234)
			expect(raw.Meta.FirstJoinTime).to.equal(0)
		end)

		it("preserves an existing FirstJoinTime", function()
			local raw = ProfileFixtures.Current()
			raw.Meta.FirstJoinTime = 500
			local ok, prepared = SessionData.Prepare(raw, 1234)
			expect(ok).to.equal(true)
			expect(prepared.Meta.FirstJoinTime).to.equal(500)
			expect(prepared.Meta.LastJoinTime).to.equal(1234)
		end)
	end)
end
