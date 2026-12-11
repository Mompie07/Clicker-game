--# selene: allow(undefined_variable)
--!strict

local Assert = require(game.ReplicatedStorage.Shared.Framework.Assert)

return function()
	describe("Assert", function()
		it("IsTrue passes on true", function()
			expect(function()
				Assert.IsTrue(true, "should not fail")
			end).never.to.throw()
		end)

		it("IsTrue errors on false", function()
			expect(function()
				Assert.IsTrue(false, "value was %s", "false")
			end).to.throw()
		end)

		it("IsNotNil returns the value", function()
			expect(Assert.IsNotNil(42, "missing")).to.equal(42)
		end)

		it("IsNotNil errors on nil", function()
			expect(function()
				Assert.IsNotNil(nil, "was nil")
			end).to.throw()
		end)

		it("AreEqual passes on equal values", function()
			expect(function()
				Assert.AreEqual(5, 5, "not equal")
			end).never.to.throw()
		end)

		it("AreEqual errors on different values", function()
			expect(function()
				Assert.AreEqual(5, 6, "expected %d", 5)
			end).to.throw()
		end)

		it("IsInstance checks class", function()
			local part = Instance.new("Part")
			expect(Assert.IsInstance(part, "BasePart", "not a BasePart")).to.equal(part)
			part:Destroy()
		end)

		it("Fail always throws", function()
			expect(function()
				Assert.Fail("reason: %s", "boom")
			end).to.throw()
		end)
	end)
end
