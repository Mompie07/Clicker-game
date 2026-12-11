--# selene: allow(undefined_variable)
--!strict

local DataSyncProtocol = require(game.ReplicatedStorage.Shared.Data.DataSyncProtocol)
local PlayerDataSchema = require(game.ReplicatedStorage.Shared.Data.PlayerDataSchema)

local function fullSections(): { [string]: any }
	local sections = {}
	for _, name in ipairs(PlayerDataSchema.REPLICATED_SECTIONS) do
		sections[name] = PlayerDataSchema.DEFAULT_DATA[name]
	end
	return sections
end

return function()
	describe("DataSyncProtocol", function()
		it("round-trips a full envelope", function()
			local env = DataSyncProtocol.MakeFull(3, 1, fullSections())
			local kind, session, rev, sections = DataSyncProtocol.Parse(env)
			expect(kind).to.equal("full")
			expect(session).to.equal(3)
			expect(rev).to.equal(1)
			expect(sections).to.equal(env.sections)
		end)

		it("round-trips a patch envelope", function()
			local env = DataSyncProtocol.MakePatch(3, 7, "Currency", { Yen = 5 })
			local kind, session, rev, section, value = DataSyncProtocol.Parse(env)
			expect(kind).to.equal("patch")
			expect(session).to.equal(3)
			expect(rev).to.equal(7)
			expect(section).to.equal("Currency")
			expect((value :: any).Yen).to.equal(5)
		end)

		it("rejects anything that is not a well-formed v2 envelope", function()
			expect(DataSyncProtocol.Parse(nil)).to.equal(nil)
			expect(DataSyncProtocol.Parse("string")).to.equal(nil)
			-- Legacy positional formats are not envelopes.
			expect(DataSyncProtocol.Parse({ Yen = 0 })).to.equal(nil)
			expect(DataSyncProtocol.Parse({ v = 1, kind = "full", session = 1, rev = 1, sections = {} })).to.equal(nil)
			expect(DataSyncProtocol.Parse({ v = 2, kind = "full", session = 1, rev = 1 })).to.equal(nil)
			expect(DataSyncProtocol.Parse({ v = 2, kind = "patch", session = 1, rev = 1, section = 4 })).to.equal(nil)
			expect(DataSyncProtocol.Parse({ v = 2, kind = "patch", session = 0, rev = 1, section = "Currency" })).to.equal(
				nil
			)
			expect(DataSyncProtocol.Parse({ v = 2, kind = "wat", session = 1, rev = 1 })).to.equal(nil)
		end)
	end)
end
