--# selene: allow(undefined_variable)
--!strict

local RagdollDefs = require(game.ReplicatedStorage.Shared.Physics.RagdollDefs)

return function()
	describe("RagdollDefs", function()
		it("is deep-frozen", function()
			expect(table.isfrozen(RagdollDefs)).to.equal(true)
			expect(table.isfrozen(RagdollDefs.JOINTS)).to.equal(true)
			expect(function()
				(RagdollDefs :: any).MinDuration = -1
			end).to.throw()
		end)

		it("has the six R6 joints", function()
			local expected = { "RootJoint", "Neck", "LeftShoulder", "RightShoulder", "LeftHip", "RightHip" }
			for _, name in ipairs(expected) do
				local def = RagdollDefs.JOINTS[name]
				expect(def).to.never.equal(nil)
				expect(typeof(def.part0)).to.equal("string")
				expect(typeof(def.part1)).to.equal("string")
				expect(typeof(def.limitsEnabled)).to.equal("boolean")
			end
		end)

		it("has realistic duration bounds", function()
			expect(RagdollDefs.MinDuration > 0).to.equal(true)
			expect(RagdollDefs.MaxDuration >= RagdollDefs.DefaultDuration).to.equal(true)
			expect(RagdollDefs.DefaultDuration >= RagdollDefs.MinDuration).to.equal(true)
		end)

		it("has non-negative config values", function()
			local numbers = {
				RagdollDefs.MaxForceMagnitude,
				RagdollDefs.RecoveryImmunitySeconds,
				RagdollDefs.MaxGroundedRecoveryExtension,
				RagdollDefs.RagdollExemptionPaddingSeconds,
			}
			for _, v in ipairs(numbers) do
				expect(typeof(v)).to.equal("number")
				expect(v == v).to.equal(true)
				expect(v >= 0).to.equal(true)
				expect(math.abs(v)).to.never.equal(math.huge)
			end
		end)

		it("lists all R6 limb parts as collidable during ragdoll", function()
			local set: { [string]: boolean } = {}
			for _, name in ipairs(RagdollDefs.CollidableLimbParts) do
				expect(typeof(name)).to.equal("string")
				expect(set[name]).to.equal(nil)
				set[name] = true
			end
			expect(set["Head"]).to.equal(true)
			expect(set["Torso"]).to.equal(true)
		end)
	end)
end
