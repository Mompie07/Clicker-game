--# selene: allow(undefined_variable)
--!strict

local StatDefs = require(game.ReplicatedStorage.Shared.Stats.StatDefs)

return function()
	describe("StatDefs", function()
		it("contains the four expected stats", function()
			local expected = { "Body", "InnateTechnique", "Endurance", "BindingVows" }
			for _, name in ipairs(expected) do
				local def = StatDefs.Stats[name]
				expect(def).to.be.ok()
				expect(typeof(def.DisplayName)).to.equal("string")
				expect(typeof(def.Order)).to.equal("number")
				expect(StatDefs.IsStat(name)).to.equal(true)
			end
		end)

		it("has unique, contiguous ordering", function()
			local byOrder = {}
			for name, def in pairs(StatDefs.Stats) do
				expect(byOrder[def.Order]).to.equal(nil)
				byOrder[def.Order] = name
			end
			for i = 1, #byOrder do
				expect(byOrder[i]).never.to.equal(nil)
			end
		end)

		it("rejects unknown stat names", function()
			expect(StatDefs.IsStat("Magic")).to.equal(false)
			expect(StatDefs.IsStat("Body ")).to.equal(false)
			expect(StatDefs.IsStat("")).to.equal(false)
		end)

		it("module is deep-frozen", function()
			expect(function()
				(StatDefs :: any).Stats.Body.DisplayName = "Strength"
			end).to.throw()
		end)
	end)
end
