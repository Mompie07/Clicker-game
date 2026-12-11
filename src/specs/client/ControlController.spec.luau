--# selene: allow(undefined_variable)
--!strict

local Loader = require(game.ReplicatedStorage.Shared.Framework.Loader)

return function()
	local ControlController = Loader.GetService("ControlController") :: any

	describe("ControlController.SuppressMovement", function()
		it("suppresses and restores on cancel", function()
			expect(ControlController:IsMovementSuppressed()).to.equal(false)
			local handle = ControlController:SuppressMovement("spec")
			expect(ControlController:IsMovementSuppressed()).to.equal(true)
			handle:Cancel()
			expect(ControlController:IsMovementSuppressed()).to.equal(false)
		end)

		it("counts multiple reasons; all must cancel", function()
			local h1 = ControlController:SuppressMovement("a")
			local h2 = ControlController:SuppressMovement("b")
			h1:Cancel()
			expect(ControlController:IsMovementSuppressed()).to.equal(true)
			h2:Cancel()
			expect(ControlController:IsMovementSuppressed()).to.equal(false)
		end)

		it("cancel is idempotent", function()
			local handle = ControlController:SuppressMovement("spec")
			handle:Cancel()
			handle:Cancel()
			expect(ControlController:IsMovementSuppressed()).to.equal(false)
			expect(handle:IsActive()).to.equal(false)
		end)
	end)
end
