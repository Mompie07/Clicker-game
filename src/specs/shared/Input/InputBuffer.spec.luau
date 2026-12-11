--# selene: allow(undefined_variable)
--!strict

local InputBuffer = require(game.ReplicatedStorage.Shared.Input.InputBuffer)

return function()
	describe("InputBuffer", function()
		local buffer: InputBuffer.InputBuffer

		local function entry(seq: number, action: string, now: number, expiresOffset: number)
			return {
				seq = seq,
				action = action,
				phase = "Began" :: any,
				direction = nil,
				receivedAt = now,
				expiresAt = now + expiresOffset,
			} :: InputBuffer.Entry
		end

		beforeEach(function()
			buffer = InputBuffer.new(3)
		end)

		afterEach(function()
			buffer:Clear()
		end)

		it("enqueues and consumes in order", function()
			local now = 0
			buffer:Push(entry(1, "LightAttack", now, 0.2))
			buffer:Push(entry(2, "Dodge", now, 0.2))

			expect(buffer:Size()).to.equal(2)
			local first = buffer:PopValid(now + 0.05)
			expect(first and first.seq).to.equal(1)
			local second = buffer:PopValid(now + 0.05)
			expect(second and second.seq).to.equal(2)
			expect(buffer:Size()).to.equal(0)
		end)

		it("drops expired entries when popping", function()
			local now = 0
			buffer:Push(entry(1, "LightAttack", now, 0.05))
			buffer:Push(entry(2, "Dodge", now, 0.2))

			local first = buffer:PopValid(now + 0.1)
			expect(first and first.seq).to.equal(2)
			expect(buffer:Size()).to.equal(0)
		end)

		it("prunes expired entries", function()
			local now = 0
			buffer:Push(entry(1, "LightAttack", now, 0.05))
			buffer:Push(entry(2, "Dodge", now, 0.2))
			buffer:Push(entry(3, "LightAttack", now, 0.05))

			local expired = buffer:PruneExpired(now + 0.1)
			expect(#expired).to.equal(2)
			expect(buffer:Size()).to.equal(1)
		end)

		it("rejects entries beyond the maximum size", function()
			local now = 0
			buffer:Push(entry(1, "LightAttack", now, 0.2))
			buffer:Push(entry(2, "Dodge", now, 0.2))
			buffer:Push(entry(3, "LightAttack", now, 0.2))
			local ok, reason = buffer:Push(entry(4, "Dodge", now, 0.2))
			expect(ok).to.equal(false)
			expect(reason).to.equal("BufferFull")
		end)

		it("prunes expired entries before the capacity check", function()
			buffer:Push(entry(1, "LightAttack", 0, 0.05))
			buffer:Push(entry(2, "Dodge", 0, 0.05))
			buffer:Push(entry(3, "LightAttack", 0, 0.05))

			local ok, reason, pruned = buffer:Push(entry(4, "Dodge", 0.1, 0.2))
			expect(ok).to.equal(true)
			expect(reason).to.equal(nil)
			expect(#pruned).to.equal(3)
			expect(buffer:Size()).to.equal(1)
		end)

		it("does not prune unexpired entries on push", function()
			buffer:Push(entry(1, "LightAttack", 0, 0.2))
			buffer:Push(entry(2, "Dodge", 0, 0.2))
			buffer:Push(entry(3, "LightAttack", 0, 0.2))

			local ok, reason, pruned = buffer:Push(entry(4, "Dodge", 0.1, 0.2))
			expect(ok).to.equal(false)
			expect(reason).to.equal("BufferFull")
			expect(#pruned).to.equal(0)
			expect(buffer:Size()).to.equal(3)
		end)

		it("removes entries by seq for scheduled expiry", function()
			buffer:Push(entry(1, "LightAttack", 0, 0.2))
			buffer:Push(entry(2, "Dodge", 0, 0.2))

			local taken = buffer:TakeBySeq(1)
			expect(taken and taken.seq).to.equal(1)
			expect(buffer:Size()).to.equal(1)
			expect(buffer:TakeBySeq(1)).to.equal(nil)
			expect(buffer:TakeBySeq(99)).to.equal(nil)
			expect((buffer:Peek(0)) and (buffer:Peek(0) :: any).seq).to.equal(2)
		end)

		it("clear removes all entries", function()
			local now = 0
			buffer:Push(entry(1, "LightAttack", now, 0.2))
			buffer:Clear()
			expect(buffer:Size()).to.equal(0)
			expect(buffer:PopValid(now + 0.05)).to.equal(nil)
		end)
	end)
end
