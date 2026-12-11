--# selene: allow(undefined_variable)
--!strict

local InputProtocol = require(game.ReplicatedStorage.Shared.Combat.InputProtocol)

return function()
	describe("InputProtocol", function()
		it("rejects non-semantic action names", function()
			expect(InputProtocol.IsSemanticAction("LightAttack")).to.equal(true)
			expect(InputProtocol.IsSemanticAction("TechniqueSlot1")).to.equal(true)
			expect(InputProtocol.IsSemanticAction("Light")).to.equal(false)
			expect(InputProtocol.IsSemanticAction("")).to.equal(false)
		end)

		it("rejects invalid phases", function()
			expect(InputProtocol.IsPhase("Began")).to.equal(true)
			expect(InputProtocol.IsPhase("Released")).to.equal(true)
			expect(InputProtocol.IsPhase("Ended")).to.equal(false)
			expect(InputProtocol.IsPhase("HoldBegan")).to.equal(false)
		end)

		it("validates positive integer sequence numbers", function()
			expect(InputProtocol.IsPositiveInteger(1)).to.equal(true)
			expect(InputProtocol.IsPositiveInteger(5)).to.equal(true)
			expect(InputProtocol.IsPositiveInteger(0)).to.equal(false)
			expect(InputProtocol.IsPositiveInteger(-1)).to.equal(false)
			expect(InputProtocol.IsPositiveInteger(1.5)).to.equal(false)
			expect(InputProtocol.IsPositiveInteger(0 / 0)).to.equal(false)
			expect(InputProtocol.IsPositiveInteger(math.huge)).to.equal(false)
		end)

		it("constants are positive", function()
			expect(InputProtocol.MaxBufferSize > 0).to.equal(true)
			expect(InputProtocol.ResultTimeoutSeconds > 0).to.equal(true)
			expect(InputProtocol.MaxSeq).to.equal(2147483647)
		end)

		describe("ValidateRequest", function()
			local function validReq(overrides: { [any]: any }?)
				local req: { [string]: any } = {
					seq = 1,
					action = "LightAttack",
					phase = "Began",
				}
				if overrides then
					for k, v in pairs(overrides) do
						req[k] = v
					end
				end
				return req
			end

			it("rejects non-table payloads before reading fields", function()
				local okNil, reqNil = InputProtocol.ValidateRequest(nil)
				expect(okNil).to.equal(false)
				expect(reqNil).to.equal(nil)
				for _, payload in { "x", 5, true } :: { any } do
					local ok, req = InputProtocol.ValidateRequest(payload)
					expect(ok).to.equal(false)
					expect(req).to.equal(nil)
				end
			end)

			it("rejects requests with unknown fields strictly", function()
				local ok, _req, reason = InputProtocol.ValidateRequest(validReq({ damage = 999 }))
				expect(ok).to.equal(false)
				expect(reason).to.equal("unknownField")
				local okArr = InputProtocol.ValidateRequest(validReq({ [1] = "x" }))
				expect(okArr).to.equal(false)
			end)

			it("rejects unsafe sequence values without poisoning state", function()
				for _, seq in { 0, -1, 1.5, 1e300, 2147483648, math.huge, 0 / 0, "1" } :: { any } do
					local ok, req = InputProtocol.ValidateRequest(validReq({ seq = seq }))
					expect(ok).to.equal(false)
					expect(req).to.equal(nil)
				end
				expect(InputProtocol.ValidateRequest(validReq({ seq = InputProtocol.MaxSeq }))).to.equal(true)
			end)

			it("rejects invalid actions and phases", function()
				expect((InputProtocol.ValidateRequest(validReq({ action = "Nuke" })))).to.equal(false)
				expect((InputProtocol.ValidateRequest(validReq({ action = 5 })))).to.equal(false)
				expect((InputProtocol.ValidateRequest(validReq({ phase = "Ended" })))).to.equal(false)
			end)

			it("bounds optional vectors", function()
				local okBadDir = InputProtocol.ValidateRequest(validReq({ direction = Vector3.new(100, 0, 0) }))
				expect(okBadDir).to.equal(false)
				local okBadMove = InputProtocol.ValidateRequest(validReq({ moveInput = Vector2.new(5, 0) }))
				expect(okBadMove).to.equal(false)
				local okStrDir = InputProtocol.ValidateRequest(validReq({ direction = "north" }))
				expect(okStrDir).to.equal(false)
				local okDir = InputProtocol.ValidateRequest(validReq({ direction = Vector3.new(1, 0, 0) }))
				expect(okDir).to.equal(true)
				local okMove = InputProtocol.ValidateRequest(validReq({ moveInput = Vector2.new(0.5, -0.5) }))
				expect(okMove).to.equal(true)
			end)

			it("validates optional generation", function()
				for _, gen in { -1, 0.5, 1e300, "3" } :: { any } do
					expect((InputProtocol.ValidateRequest(validReq({ gen = gen })))).to.equal(false)
				end
				expect((InputProtocol.ValidateRequest(validReq({ gen = 0 })))).to.equal(true)
				expect((InputProtocol.ValidateRequest(validReq({ gen = InputProtocol.MaxSeq })))).to.equal(true)
			end)

			it("sanitizes a fully valid request", function()
				local ok, req =
					InputProtocol.ValidateRequest(validReq({ seq = 7, action = "Block", phase = "Released", gen = 4 }))
				expect(ok).to.equal(true)
				expect(req).to.never.equal(nil)
				if req then
					expect(req.seq).to.equal(7)
					expect(req.action).to.equal("Block")
					expect(req.phase).to.equal("Released")
					expect(req.gen).to.equal(4)
				end
			end)
		end)

		it("module is deep-frozen", function()
			expect(function()
				(InputProtocol :: any).MaxBufferSize = 5
			end).to.throw()
		end)
	end)
end
