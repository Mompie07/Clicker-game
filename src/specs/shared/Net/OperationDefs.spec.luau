--# selene: allow(undefined_variable)
--!strict

local OperationDefs = require(game.ReplicatedStorage.Shared.Net.OperationDefs)

return function()
	describe("OperationDefs", function()
		it("accepts every declared operation and rejects unknowns", function()
			expect(OperationDefs.IsOp("SetControlBinding")).to.equal(true)
			expect(OperationDefs.IsOp("SetCameraSetting")).to.equal(true)
			expect(OperationDefs.IsOp("AllocateStatPoint")).to.equal(true)
			expect(OperationDefs.IsOp("UseItem")).to.equal(true)
			expect(OperationDefs.IsOp("CombatInput")).to.equal(false)
			expect(OperationDefs.IsOp(5)).to.equal(false)
		end)

		it("accepts only bounded positive integer opIds", function()
			expect(OperationDefs.IsValidOpId(1)).to.equal(true)
			expect(OperationDefs.IsValidOpId(OperationDefs.MaxOpId)).to.equal(true)
			expect(OperationDefs.IsValidOpId(0)).to.equal(false)
			expect(OperationDefs.IsValidOpId(-3)).to.equal(false)
			expect(OperationDefs.IsValidOpId(1.5)).to.equal(false)
			expect(OperationDefs.IsValidOpId(OperationDefs.MaxOpId + 1)).to.equal(false)
			expect(OperationDefs.IsValidOpId("7")).to.equal(false)
		end)

		it("wraps opIds to 1 only at MaxOpId", function()
			expect(OperationDefs.NextOpId(0)).to.equal(1)
			expect(OperationDefs.NextOpId(41)).to.equal(42)
			expect(OperationDefs.NextOpId(OperationDefs.MaxOpId)).to.equal(1)
		end)

		it("validates well-formed results and rejects malformed ones", function()
			local ok = OperationDefs.ValidateResult({
				opId = 3,
				op = "UseItem",
				accepted = true,
			})
			expect(ok).to.be.ok()
			expect((ok :: any).opId).to.equal(3)

			local withReason = OperationDefs.ValidateResult({
				opId = 4,
				op = "AllocateStatPoint",
				accepted = false,
				reason = "noPoints",
				replayed = true,
			})
			expect(withReason).to.be.ok()
			expect((withReason :: any).reason).to.equal("noPoints")

			expect(OperationDefs.ValidateResult(nil)).to.equal(nil)
			expect(OperationDefs.ValidateResult({ opId = 0, op = "UseItem", accepted = true })).to.equal(nil)
			expect(OperationDefs.ValidateResult({ opId = 1, op = "NoOp", accepted = true })).to.equal(nil)
			expect(OperationDefs.ValidateResult({ opId = 1, op = "UseItem", accepted = "yes" })).to.equal(nil)
			expect(OperationDefs.ValidateResult({ opId = 1, op = "UseItem", accepted = true, reason = 5 })).to.equal(
				nil
			)
		end)
	end)
end
