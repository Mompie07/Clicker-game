--# selene: allow(undefined_variable)
--!strict

local AnimationDefs = require(game.ReplicatedStorage.Shared.Animation.AnimationDefs)

return function()
	describe("AnimationDefs", function()
		it("returns a known animation definition", function()
			expect(AnimationDefs.Get("Punch")).to.never.equal(nil)
		end)

		it("returns nil for unknown animation keys", function()
			expect(AnimationDefs.Get("Unknown")).to.equal(nil)
		end)

		it("validates the built-in registry without error", function()
			expect(AnimationDefs.Validate()).to.equal(nil)
		end)

		it("module and entries are deep-frozen", function()
			expect(function()
				(AnimationDefs :: any).Animations.Punch.speed = 2
			end).to.throw()
		end)
	end)
end
