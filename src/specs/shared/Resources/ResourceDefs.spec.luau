--# selene: allow(undefined_variable)
--!strict

local ResourceDefs = require(game.ReplicatedStorage.Shared.Resources.ResourceDefs)

return function()
	describe("ResourceDefs", function()
		it("contains CursedEnergy and Stamina", function()
			expect(ResourceDefs.IsResource("CursedEnergy")).to.equal(true)
			expect(ResourceDefs.IsResource("Stamina")).to.equal(true)
			expect(ResourceDefs.Get("CursedEnergy")).to.be.ok()
			expect(ResourceDefs.Get("Stamina")).to.be.ok()
		end)

		it("rejects unknown resource types", function()
			expect(ResourceDefs.IsResource("Magic")).to.equal(false)
			expect(ResourceDefs.IsResource("CursedEnergy ")).to.equal(false)
			expect(ResourceDefs.IsResource("")).to.equal(false)
		end)

		it("has valid CursedEnergy definition", function()
			local def = ResourceDefs.Get("CursedEnergy") :: any
			expect(typeof(def.BaseMax)).to.equal("number")
			expect(typeof(def.BaseRegenPerSecond)).to.equal("number")
			expect(typeof(def.RegenDelayAfterSpend)).to.equal("number")
			expect(typeof(def.ResetOnSpawn)).to.equal("boolean")
			expect(typeof(def.ResetOnDeath)).to.equal("boolean")
			expect(typeof(def.StartFull)).to.equal("boolean")
			expect(typeof(def.ReplicateToOwner)).to.equal("boolean")
			expect(def.BaseMax >= 0).to.equal(true)
			expect(def.BaseRegenPerSecond >= 0).to.equal(true)
			expect(def.RegenDelayAfterSpend >= 0).to.equal(true)
		end)

		it("has valid Stamina definition", function()
			local def = ResourceDefs.Get("Stamina") :: any
			expect(typeof(def.BaseMax)).to.equal("number")
			expect(typeof(def.BaseRegenPerSecond)).to.equal("number")
			expect(typeof(def.RegenDelayAfterSpend)).to.equal("number")
			expect(typeof(def.ResetOnSpawn)).to.equal("boolean")
			expect(typeof(def.ResetOnDeath)).to.equal("boolean")
			expect(typeof(def.StartFull)).to.equal("boolean")
			expect(typeof(def.ReplicateToOwner)).to.equal("boolean")
			expect(def.BaseMax >= 0).to.equal(true)
			expect(def.BaseRegenPerSecond >= 0).to.equal(true)
			expect(def.RegenDelayAfterSpend >= 0).to.equal(true)
		end)

		it("module is deep-frozen", function()
			expect(function()
				(ResourceDefs :: any).Resources.CursedEnergy.BaseMax = 0
			end).to.throw()
		end)
	end)
end
