--# selene: allow(undefined_variable)
--!strict

local ResourceSyncProtocol = require(game.ReplicatedStorage.Shared.Resources.ResourceSyncProtocol)

return function()
	describe("ResourceSyncProtocol.Validate", function()
		it("round-trips a gen-stamped payload", function()
			local payload = ResourceSyncProtocol.MakePayload(2, {
				Stamina = { current = 50, max = 100 },
			})
			local gen, snapshot = ResourceSyncProtocol.Validate(payload)
			expect(gen).to.equal(2)
			expect(snapshot).to.be.ok()
			expect((snapshot :: any).Stamina.current).to.equal(50)
			expect((snapshot :: any).Stamina.max).to.equal(100)
		end)

		it("drops unknown resource types but keeps known ones", function()
			local gen, snapshot = ResourceSyncProtocol.Validate({
				gen = 1,
				resources = {
					Stamina = { current = 1, max = 2 },
					NotAResource = { current = 9, max = 9 },
				},
			})
			expect(gen).to.equal(1)
			expect((snapshot :: any).Stamina).to.be.ok()
			expect((snapshot :: any).NotAResource).to.equal(nil)
		end)

		it("rejects malformed payloads", function()
			expect(ResourceSyncProtocol.Validate(nil)).to.equal(nil)
			expect(ResourceSyncProtocol.Validate({ gen = 1 })).to.equal(nil)
			expect(ResourceSyncProtocol.Validate({ gen = -1, resources = {} })).to.equal(nil)
			expect(ResourceSyncProtocol.Validate({ gen = 1.5, resources = {} })).to.equal(nil)
			expect(ResourceSyncProtocol.Validate({ gen = 1, resources = { Stamina = { current = -1, max = 10 } } })).to.equal(
				nil
			)
			expect(ResourceSyncProtocol.Validate({ gen = 1, resources = { Stamina = { current = "x", max = 10 } } })).to.equal(
				nil
			)
		end)
	end)

	describe("ResourceSyncProtocol.Decide", function()
		it("drops a snapshot from an older generation than the live character", function()
			local accept, reason = ResourceSyncProtocol.Decide(1, 2)
			expect(accept).to.equal(false)
			expect(reason).to.equal("staleGeneration")
		end)

		it("accepts current and future generations", function()
			expect(ResourceSyncProtocol.Decide(2, 2)).to.equal(true)
			expect(ResourceSyncProtocol.Decide(3, 2)).to.equal(true)
		end)

		it("accepts when either side lacks a usable generation", function()
			expect(ResourceSyncProtocol.Decide(nil, 2)).to.equal(true)
			expect(ResourceSyncProtocol.Decide(0, 2)).to.equal(true)
			expect(ResourceSyncProtocol.Decide(2, nil)).to.equal(true)
			expect(ResourceSyncProtocol.Decide(2, 0)).to.equal(true)
		end)
	end)
end
