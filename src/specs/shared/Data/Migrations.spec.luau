--# selene: allow(undefined_variable)
--!strict

local ControlDefs = require(game.ReplicatedStorage.Shared.Input.ControlDefs)
local Migrations = require(game.ReplicatedStorage.Shared.Data.Migrations)
local PlayerDataSchema = require(game.ReplicatedStorage.Shared.Data.PlayerDataSchema)
local ProfileFixtures = require(game.ReplicatedStorage.Shared.Specs.Data.ProfileFixtures)

return function()
	describe("Migrations runner", function()
		it("applies a fake migration to a scratch table", function()
			local fakeMigrations = table.clone(Migrations)
			fakeMigrations[1] = function(data: any)
				data.Value = 1
			end

			local data = { SchemaVersion = 1, Value = 0 }
			while data.SchemaVersion < 2 do
				local migrate = fakeMigrations[data.SchemaVersion]
				migrate(data)
				data.SchemaVersion += 1
			end

			expect(data.Value).to.equal(1)
			expect(data.SchemaVersion).to.equal(2)
		end)
	end)

	describe("Migrations[1] (v1 -> v2)", function()
		it("adds Settings.Camera with ShiftLockEnabled false", function()
			local data = ProfileFixtures.V1()
			Migrations[1](data)
			expect(data.Settings.Camera).to.be.ok()
			expect(data.Settings.Camera.ShiftLockEnabled).to.equal(false)
		end)

		it("swaps stock Block=F / Parry=MouseButton2 to Block=P / Parry=F", function()
			local data = ProfileFixtures.V1()
			Migrations[1](data)
			expect(data.Settings.Controls.Block.kbm).to.equal("P")
			expect(data.Settings.Controls.Parry.kbm).to.equal("F")
		end)

		it("resets actions bound to the now-reserved Shift keys", function()
			local data = ProfileFixtures.V1()
			data.Settings.Controls.Dodge.kbm = "LeftShift"
			Migrations[1](data)
			expect(data.Settings.Controls.Dodge.kbm).to.equal("Q")
		end)

		it("leaves customised Block/Parry bindings alone", function()
			local data = ProfileFixtures.V1()
			data.Settings.Controls.Block.kbm = "X"
			Migrations[1](data)
			expect(data.Settings.Controls.Block.kbm).to.equal("X")
			expect(data.Settings.Controls.Parry.kbm).to.equal("MouseButton2")
		end)

		it("produces a profile that passes ValidateAll after the full chain", function()
			-- ValidateAll checks the CURRENT (v4) shape, so the whole chain must run.
			local data = ProfileFixtures.V1Custom()
			data.Settings.Controls.Dodge.kbm = "RightShift"
			Migrations[1](data)
			data.SchemaVersion = 2
			Migrations[2](data)
			data.SchemaVersion = 3
			Migrations[3](data)
			data.SchemaVersion = 4
			local ok, err = PlayerDataSchema.ValidateAll(data)
			expect(ok).to.equal(true)
			if not ok then
				warn(err)
			end
		end)
	end)

	describe("Migrations[2] (v2 -> v3)", function()
		it("moves stock Block=P to MouseButton2", function()
			local data = ProfileFixtures.V2()
			Migrations[2](data)
			expect(data.Settings.Controls.Block.kbm).to.equal("MouseButton2")
			expect(data.Settings.Controls.Parry.kbm).to.equal("F")
		end)

		it("leaves customised Block bindings alone", function()
			local data = ProfileFixtures.V2()
			data.Settings.Controls.Block.kbm = "X"
			Migrations[2](data)
			expect(data.Settings.Controls.Block.kbm).to.equal("X")
		end)

		it("skips the move when another action already holds MouseButton2", function()
			local data = ProfileFixtures.V2()
			data.Settings.Controls.Parry.kbm = "MouseButton2"
			Migrations[2](data)
			expect(data.Settings.Controls.Block.kbm).to.equal("P")
			expect(data.Settings.Controls.Parry.kbm).to.equal("MouseButton2")
		end)

		it("leaves an already-correct Block=MouseButton2 alone", function()
			local data = ProfileFixtures.V2()
			data.Settings.Controls.Block.kbm = "MouseButton2"
			Migrations[2](data)
			expect(data.Settings.Controls.Block.kbm).to.equal("MouseButton2")
		end)

		it("chains v1 -> v4 to Block=MouseButton2 and passes ValidateAll", function()
			local data = ProfileFixtures.V1Custom()
			Migrations[1](data)
			data.SchemaVersion = 2
			Migrations[2](data)
			data.SchemaVersion = 3
			Migrations[3](data)
			data.SchemaVersion = 4
			expect(data.Settings.Controls.Block.kbm).to.equal("MouseButton2")
			expect(data.Settings.Controls.Parry.kbm).to.equal("F")
			local ok, err = PlayerDataSchema.ValidateAll(data)
			expect(ok).to.equal(true)
			if not ok then
				warn(err)
			end
		end)
	end)

	describe("Migrations[3] (v3 -> v4)", function()
		it("seeds the stock LongDash binding when the keys are free", function()
			local data = ProfileFixtures.V3()
			Migrations[3](data)
			expect(data.Settings.Controls.LongDash).to.be.ok()
			expect(data.Settings.Controls.LongDash.kbm).to.equal("E")
			expect(data.Settings.Controls.LongDash.pad).to.equal("ButtonL1")
			expect(data.Settings.Controls.LongDash.touch).to.equal("CombatButton6")
		end)

		it("moves kbm to the first free fallback when E is taken", function()
			local data = ProfileFixtures.V3()
			data.Settings.Controls.Block.kbm = "E"
			Migrations[3](data)
			expect(data.Settings.Controls.LongDash.kbm).to.equal("G")
		end)

		it("skips fallbacks that are already taken", function()
			local data = ProfileFixtures.V3()
			data.Settings.Controls.Block.kbm = "E"
			data.Settings.Controls.Parry.kbm = "G"
			Migrations[3](data)
			expect(data.Settings.Controls.LongDash.kbm).to.equal("H")
		end)

		it("falls through to the ordered allowed-key list when every curated fallback is taken", function()
			local data = ProfileFixtures.V3()
			data.Settings.Controls.LightAttack.kbm = "E"
			data.Settings.Controls.HeavyAttack.kbm = "G"
			data.Settings.Controls.Block.kbm = "H"
			data.Settings.Controls.Parry.kbm = "V"
			Migrations[3](data)
			-- Every curated fallback (G/H/V) is occupied, so the migration picks
			-- the first free key in ControlDefs.OrderedAllowedKeys order.
			local taken: { [string]: boolean } = {}
			for action, binding in pairs(data.Settings.Controls) do
				if action ~= "LongDash" then
					taken[binding.kbm] = true
				end
			end
			local result = data.Settings.Controls.LongDash.kbm
			expect(taken[result]).to.equal(nil)
			expect(ControlDefs.IsAllowed("kbm", result)).to.equal(true)
		end)

		it("keeps the conflicting key deterministically when no allowed key is free", function()
			-- Only reachable with entries beyond the real action set: 10 actions
			-- can never occupy every allowed key on any device. The conflict is
			-- left in place so ValidateAll reports it instead of silently
			-- rewriting corrupt data.
			local data = ProfileFixtures.V3()
			local padKeys = ControlDefs.OrderedAllowedKeys.pad
			local i = 1
			for _, binding in pairs(data.Settings.Controls) do
				if i <= #padKeys then
					binding.pad = padKeys[i]
					i += 1
				end
			end
			for n = i, #padKeys do
				data.Settings.Controls[`Fake{n}`] = { kbm = "B", pad = padKeys[n], touch = "Tap" }
			end
			Migrations[3](data)
			expect(data.Settings.Controls.LongDash.pad).to.equal("ButtonL1")
		end)

		it("moves pad to the first free fallback when ButtonL1 is taken", function()
			local data = ProfileFixtures.V3PadConflict()
			Migrations[3](data)
			expect(data.Settings.Controls.LongDash.pad).to.equal("ButtonY")
		end)

		it("resets an invalid stored binding to the stock default", function()
			local data = ProfileFixtures.V3()
			data.Settings.Controls.LongDash = { kbm = "LeftShift", pad = "ButtonL1", touch = "CombatButton6" }
			Migrations[3](data)
			expect(data.Settings.Controls.LongDash.kbm).to.equal("E")
		end)

		it("chains v1 -> v4 and passes ValidateAll", function()
			-- A bare v1 save predates additive sections; a resaved profile (which is
			-- what persisted data looks like) carries them, so use V1Custom.
			local data = ProfileFixtures.V1Custom()
			Migrations[1](data)
			data.SchemaVersion = 2
			Migrations[2](data)
			data.SchemaVersion = 3
			Migrations[3](data)
			data.SchemaVersion = 4
			expect(data.Settings.Controls.LongDash.kbm).to.equal("E")
			local ok, err = PlayerDataSchema.ValidateAll(data)
			expect(ok).to.equal(true)
			if not ok then
				warn(err)
			end
		end)

		it("produces a valid profile from a bare v3 save", function()
			local data = ProfileFixtures.V3()
			Migrations[3](data)
			data.SchemaVersion = 4
			local ok, err = PlayerDataSchema.ValidateAll(data)
			expect(ok).to.equal(true)
			if not ok then
				warn(err)
			end
		end)
	end)
end
