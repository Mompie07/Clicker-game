--# selene: allow(undefined_variable)
--!strict

local CameraCore = require(script.Parent.Parent.Controllers.Camera.CameraCore)

return function()
	local function makeMode(name: string, priority: number, owner: string?): any
		return {
			name = name,
			priority = priority,
			owner = owner or name,
			pose = function(_dt: number, _ctx: any)
				return { cframe = CFrame.new() }
			end,
		}
	end

	describe("CameraCore.Modes", function()
		it("highest priority wins; overridden modes stay on the stack", function()
			local modes = CameraCore.Modes.new()
			local a = modes:Push(makeMode("A", 10))
			local b = modes:Push(makeMode("B", 20))
			expect((modes:Winner() :: CameraCore.ModeEntry).mode.name).to.equal("B")
			expect(modes:Count()).to.equal(2)
			b:Cancel()
			expect((modes:Winner() :: CameraCore.ModeEntry).mode.name).to.equal("A")
			a:Cancel()
			expect(modes:Winner()).to.equal(nil)
		end)

		it("ties go to the most recently pushed", function()
			local modes = CameraCore.Modes.new()
			modes:Push(makeMode("First", 10))
			modes:Push(makeMode("Second", 10))
			expect((modes:Winner() :: CameraCore.ModeEntry).mode.name).to.equal("Second")
		end)

		it("cancelling an overridden mode does not disturb the winner", function()
			local modes = CameraCore.Modes.new()
			local a = modes:Push(makeMode("A", 10))
			modes:Push(makeMode("B", 20))
			a:Cancel()
			expect((modes:Winner() :: CameraCore.ModeEntry).mode.name).to.equal("B")
			expect(modes:Count()).to.equal(1)
		end)

		it("handles remove only their own entry", function()
			local modes = CameraCore.Modes.new()
			local h1 = modes:Push(makeMode("X", 10, "owner1"))
			modes:Push(makeMode("Y", 10, "owner1"))
			h1:Cancel()
			expect(h1:IsActive()).to.equal(false)
			expect((modes:Winner() :: CameraCore.ModeEntry).mode.name).to.equal("Y")
		end)

		it("CancelByOwner removes all of an owner's modes", function()
			local modes = CameraCore.Modes.new()
			modes:Push(makeMode("X", 10, "menu"))
			modes:Push(makeMode("Y", 20, "menu"))
			modes:Push(makeMode("Z", 30, "finisher"))
			modes:CancelByOwner("menu")
			expect((modes:Winner() :: CameraCore.ModeEntry).mode.name).to.equal("Z")
			expect(modes:Count()).to.equal(1)
		end)

		it("CancelNonPersistent keeps persistent modes", function()
			local modes = CameraCore.Modes.new()
			modes:Push(makeMode("Temp", 10))
			local persistent = makeMode("Keep", 5)
			persistent.persistent = true
			modes:Push(persistent)
			modes:CancelNonPersistent()
			expect((modes:Winner() :: CameraCore.ModeEntry).mode.name).to.equal("Keep")
		end)

		it("fills mode defaults", function()
			local modes = CameraCore.Modes.new()
			local h = modes:Push(makeMode("Defaults", 10))
			expect(h.mode.allowLookInput).to.equal(true)
			expect(h.mode.effectMask.shake).to.equal(true)
			expect(h.mode.blendIn > 0).to.equal(true)
			expect(h.mode.persistent).to.equal(false)
		end)
	end)
end
