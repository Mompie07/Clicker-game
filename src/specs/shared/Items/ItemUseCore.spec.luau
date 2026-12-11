--# selene: allow(undefined_variable)
--!strict

local ItemUseCore = require(game.ReplicatedStorage.Shared.Items.ItemUseCore)

return function()
	describe("ItemUseCore.Execute", function()
		it("passes a consume failure through without applying or refunding", function()
			local calls: { string } = {}
			local ok, reason = ItemUseCore.Execute({
				consume = function()
					table.insert(calls, "consume")
					return false, "notOwned"
				end,
				apply = function()
					table.insert(calls, "apply")
					return true, nil
				end,
				refund = function()
					table.insert(calls, "refund")
					return true, nil
				end,
			})
			expect(ok).to.equal(false)
			expect(reason).to.equal("notOwned")
			expect(#calls).to.equal(1)
			expect(calls[1]).to.equal("consume")
		end)

		it("consumes before applying and commits on success", function()
			local calls: { string } = {}
			local ok, reason, detail = ItemUseCore.Execute({
				consume = function()
					table.insert(calls, "consume")
					return true, nil
				end,
				apply = function()
					table.insert(calls, "apply")
					return true, nil
				end,
				refund = function()
					table.insert(calls, "refund")
					return true, nil
				end,
			})
			expect(ok).to.equal(true)
			expect(reason).to.equal(nil)
			expect(detail).to.equal(nil)
			expect(#calls).to.equal(2)
			expect(calls[1]).to.equal("consume")
			expect(calls[2]).to.equal("apply")
		end)

		it("refunds when the handler returns false and surfaces its reason", function()
			local refunds = 0
			local ok, reason = ItemUseCore.Execute({
				consume = function()
					return true, nil
				end,
				apply = function()
					return false, "deniedByHandler"
				end,
				refund = function()
					refunds += 1
					return true, nil
				end,
			})
			expect(ok).to.equal(false)
			expect(reason).to.equal("deniedByHandler")
			expect(refunds).to.equal(1)
		end)

		it("refunds when the handler throws", function()
			local refunds = 0
			local ok, reason, detail = ItemUseCore.Execute({
				consume = function()
					return true, nil
				end,
				apply = function()
					error("injected handler failure")
				end,
				refund = function()
					refunds += 1
					return true, nil
				end,
			})
			expect(ok).to.equal(false)
			expect(reason).to.equal("useFailed")
			expect(detail).to.be.ok()
			expect(refunds).to.equal(1)
		end)

		it("treats a yielding handler as failure and refunds", function()
			local refunds = 0
			local ok, reason, detail = ItemUseCore.Execute({
				consume = function()
					return true, nil
				end,
				apply = function()
					coroutine.yield()
					return true, nil
				end,
				refund = function()
					refunds += 1
					return true, nil
				end,
			})
			expect(ok).to.equal(false)
			expect(reason).to.equal("useFailed")
			expect(detail).to.equal("handler yielded")
			expect(refunds).to.equal(1)
		end)

		it("reports refundFailed when the rollback itself fails", function()
			local ok, reason, detail = ItemUseCore.Execute({
				consume = function()
					return true, nil
				end,
				apply = function()
					return false, "denied"
				end,
				refund = function()
					return false, "sessionGone"
				end,
			})
			expect(ok).to.equal(false)
			expect(reason).to.equal("refundFailed")
			expect(typeof(detail)).to.equal("table")
			expect(detail.applyReason).to.equal("denied")
			expect(detail.refundReason).to.equal("sessionGone")
		end)

		it("a reentrant use inside the handler sees the reserved count", function()
			-- Scripted stack of one item: the outer consume commits first, so
			-- a nested Execute cannot double-use the same unit.
			local count = 1
			local innerOk, innerReason
			local ok, reason = ItemUseCore.Execute({
				consume = function()
					if count < 1 then
						return false, "notOwned"
					end
					count -= 1
					return true, nil
				end,
				apply = function()
					innerOk, innerReason = ItemUseCore.Execute({
						consume = function()
							if count < 1 then
								return false, "notOwned"
							end
							count -= 1
							return true, nil
						end,
						apply = function()
							return true, nil
						end,
						refund = function()
							count += 1
							return true, nil
						end,
					})
					return true, nil
				end,
				refund = function()
					count += 1
					return true, nil
				end,
			})
			expect(ok).to.equal(true)
			expect(reason).to.equal(nil)
			expect(innerOk).to.equal(false)
			expect(innerReason).to.equal("notOwned")
			expect(count).to.equal(0) -- exactly one unit consumed
		end)
	end)
end
