--# selene: allow(undefined_variable)
--!strict

local ProgressionDefs = require(game.ReplicatedStorage.Shared.Progression.ProgressionDefs)

return function()
	describe("ProgressionDefs", function()
		it("has positive integer configuration", function()
			expect(typeof(ProgressionDefs.MaxLevel) == "number").to.equal(true)
			expect(ProgressionDefs.MaxLevel % 1).to.equal(0)
			expect(ProgressionDefs.MaxLevel > 0).to.equal(true)

			expect(typeof(ProgressionDefs.PointsPerLevel) == "number").to.equal(true)
			expect(ProgressionDefs.PointsPerLevel % 1).to.equal(0)
			expect(ProgressionDefs.PointsPerLevel > 0).to.equal(true)
		end)

		it("XP curve is positive and strictly increasing", function()
			local prev = 0
			for level = 1, ProgressionDefs.MaxLevel do
				local needed = ProgressionDefs.XPForLevel(level)
				expect(typeof(needed) == "number").to.equal(true)
				expect(needed > prev).to.equal(true)
				prev = needed
			end
		end)

		it("module is deep-frozen", function()
			expect(function()
				(ProgressionDefs :: any).MaxLevel = 100
			end).to.throw()
		end)
	end)
end
