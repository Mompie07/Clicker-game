--# selene: allow(undefined_variable)
--!strict

local Loader = require(game.ReplicatedStorage.Shared.Framework.Loader)
local CollisionDefs = require(game.ReplicatedStorage.Shared.Physics.CollisionDefs)
local Trove = require(game.ReplicatedStorage.Packages.Trove)

local PhysicsService = game:GetService("PhysicsService")

local function makeModel(name: string): Model
	local model = Instance.new("Model")
	model.Name = name

	local hrp = Instance.new("Part")
	hrp.Name = "HumanoidRootPart"
	hrp.Size = Vector3.one
	hrp.Parent = model

	local torso = Instance.new("Part")
	torso.Name = "Torso"
	torso.Size = Vector3.one
	torso.Parent = model

	local head = Instance.new("Part")
	head.Name = "Head"
	head.Size = Vector3.one
	head.Parent = model

	model.PrimaryPart = hrp
	return model
end

local function countPartsWithGroup(model: Model, group: string): (number, number)
	local total = 0
	local matching = 0
	for _, child in ipairs(model:GetDescendants()) do
		if child:IsA("BasePart") then
			total += 1
			if child.CollisionGroup == group then
				matching += 1
			end
		end
	end
	return matching, total
end

return function()
	local CollisionService = Loader.GetService("CollisionService") :: any
	local CombatantService = Loader.GetService("CombatantService") :: any

	describe("CollisionService", function()
		it("registers all defined collision groups", function()
			for _, name in ipairs(CollisionDefs.GROUPS) do
				if name ~= "Default" then
					expect(PhysicsService:IsCollisionGroupRegistered(name)).to.equal(true)
				end
			end
		end)

		it("sets the collision matrix to match CollisionDefs.DEFAULT_MATRIX", function()
			local sample: { { any } } = {
				{ "PlayerCharacter", "PlayerCharacter", false },
				{ "PlayerCharacter", "NPCCharacter", true },
				{ "NPCCharacter", "NPCCharacter", false },
				{ "Ragdoll", "PlayerCharacter", false },
				{ "Projectile", "Projectile", false },
				{ "Hitbox", "WorldGeometry", false },
				{ "NoCollision", "NPCCharacter", false },
			}

			for _, row in ipairs(sample) do
				local a = row[1]
				local b = row[2]
				local expected = row[3]
				if typeof(a) == "string" and typeof(b) == "string" and typeof(expected) == "boolean" then
					expect(PhysicsService:CollisionGroupsAreCollidable(a :: string, b :: string)).to.equal(expected)
				end
			end
		end)

		it("sets the baseplate to WorldGeometry when present", function()
			local baseplate = game.Workspace:FindFirstChild("Baseplate")
			if baseplate and baseplate:IsA("BasePart") then
				expect(baseplate.CollisionGroup).to.equal("WorldGeometry")
			end
		end)

		describe("ApplyPart", function()
			it("sets the collision group of a BasePart", function()
				local part = Instance.new("Part")
				CollisionService:ApplyPart(part, "NoCollision")
				expect(part.CollisionGroup).to.equal("NoCollision")
				part:Destroy()
			end)

			it("errors on an undefined group", function()
				local part = Instance.new("Part")
				local ok = pcall(function()
					CollisionService:ApplyPart(part, "NotAGroup")
				end)
				expect(ok).to.equal(false)
				part:Destroy()
			end)
		end)

		describe("ApplyModel", function()
			it("applies a group to existing and newly added BaseParts", function()
				local trove = Trove.new()
				local model = makeModel("ApplyModelTest")

				CollisionService:ApplyModel(model, "Projectile", trove)

				local matching, total = countPartsWithGroup(model, "Projectile")
				expect(matching).to.equal(total)
				expect(total).to.equal(3)

				local extra = Instance.new("Part")
				extra.Name = "Extra"
				extra.Parent = model
				task.wait(0.1)
				expect(extra.CollisionGroup).to.equal("Projectile")

				trove:Clean()
				model:Destroy()
			end)

			it("reconnects a model whose owner trove has been cleaned", function()
				local troveA = Trove.new()
				local troveB = Trove.new()
				local model = makeModel("ReuseOwnerTest")

				CollisionService:ApplyModel(model, "Projectile", troveA)
				troveA:Clean()
				task.wait(0.1)

				CollisionService:ApplyModel(model, "Projectile", troveB)

				local matching, total = countPartsWithGroup(model, "Projectile")
				expect(matching).to.equal(total)
				expect(total).to.equal(3)

				local extra = Instance.new("Part")
				extra.Name = "Extra"
				extra.Parent = model
				task.wait(0.1)
				expect(extra.CollisionGroup).to.equal("Projectile")

				troveB:Clean()
				model:Destroy()
			end)

			it("non-LIFO base removal keeps the newest remaining layer active", function()
				local troveA = Trove.new()
				local troveB = Trove.new()
				local troveC = Trove.new()
				local model = makeModel("BaseOrderTest")

				CollisionService:ApplyModel(model, "Ragdoll", troveA)
				CollisionService:ApplyModel(model, "NoCollision", troveB)
				CollisionService:ApplyModel(model, "Projectile", troveC)

				local newest, total = countPartsWithGroup(model, "Projectile")
				expect(newest).to.equal(total)

				troveA:Clean()
				task.wait(0.1)

				newest, total = countPartsWithGroup(model, "Projectile")
				expect(newest).to.equal(total)

				troveC:Clean()
				task.wait(0.1)

				local mid, _ = countPartsWithGroup(model, "NoCollision")
				expect(mid).to.equal(total)

				troveB:Clean()
				task.wait(0.1)

				local base, _ = countPartsWithGroup(model, "Default")
				expect(base).to.equal(total)

				model:Destroy()
			end)
		end)

		describe("ApplyCombatant", function()
			local dummy: any
			local model: Model
			local trove: any

			beforeEach(function()
				trove = Trove.new()
				model = makeModel("Dummy")
				dummy = CombatantService:RegisterNpc(model, "dummy", "Test", nil)
			end)

			afterEach(function()
				CombatantService:Deregister(dummy)
				model:Destroy()
				trove:Clean()
			end)

			it("assigns the correct group for each combatant kind", function()
				local matching, total = countPartsWithGroup(model, "NPCCharacter")
				expect(matching).to.equal(total)
			end)

			it("is a no-op when the same model is already applied", function()
				local ok, _ = pcall(function()
					CollisionService:ApplyCombatant(dummy)
				end)
				expect(ok).to.equal(true)
				local matching, total = countPartsWithGroup(model, "NPCCharacter")
				expect(matching).to.equal(total)
			end)

			it("replaces a combatant's model and cleans up the old one", function()
				local newModel = makeModel("Dummy2")
				local oldModel = dummy.model

				dummy.model = newModel
				CollisionService:ApplyCombatant(dummy)

				local newMatching, newTotal = countPartsWithGroup(newModel, "NPCCharacter")
				expect(newMatching).to.equal(newTotal)

				local oldMatching, _ = countPartsWithGroup(oldModel :: Model, "Default")
				local _, oldTotal = countPartsWithGroup(oldModel :: Model, "Default")
				expect(oldMatching).to.equal(oldTotal)

				newModel:Destroy()
			end)
		end)

		describe("temporary groups", function()
			local model: Model
			local baseTrove: any
			local combatant: any

			beforeEach(function()
				baseTrove = Trove.new()
				model = makeModel("TempTest")
				combatant = CombatantService:RegisterNpc(model, "dummy", "Test", nil)
			end)

			afterEach(function()
				CombatantService:Deregister(combatant)
				model:Destroy()
				baseTrove:Clean()
			end)

			it("applies and restores a single temporary group", function()
				local tempTrove = Trove.new()
				CollisionService:SetTemporaryGroup(model, "Ragdoll", tempTrove)

				local matching, total = countPartsWithGroup(model, "Ragdoll")
				expect(matching).to.equal(total)

				tempTrove:Clean()
				task.wait(0.1)

				local base, _ = countPartsWithGroup(model, "NPCCharacter")
				expect(base).to.equal(total)
			end)

			it("follows LIFO for overlapping temporaries", function()
				local ragdollTrove = Trove.new()
				local noCollideTrove = Trove.new()

				CollisionService:SetTemporaryGroup(model, "Ragdoll", ragdollTrove)
				CollisionService:SetTemporaryGroup(model, "NoCollision", noCollideTrove)

				local _, total = countPartsWithGroup(model, "NoCollision")
				expect(total).to.equal(3)

				noCollideTrove:Clean()
				task.wait(0.1)

				local ragdoll, _ = countPartsWithGroup(model, "Ragdoll")
				expect(ragdoll).to.equal(3)

				ragdollTrove:Clean()
				task.wait(0.1)

				local base, _ = countPartsWithGroup(model, "NPCCharacter")
				expect(base).to.equal(3)
			end)

			it("non-LIFO removal preserves newer overrides", function()
				local ragdollTrove = Trove.new()
				local noCollideTrove = Trove.new()

				CollisionService:SetTemporaryGroup(model, "Ragdoll", ragdollTrove)
				CollisionService:SetTemporaryGroup(model, "NoCollision", noCollideTrove)

				local noCollision, total = countPartsWithGroup(model, "NoCollision")
				expect(noCollision).to.equal(total)
				expect(total).to.equal(3)

				ragdollTrove:Clean()
				task.wait(0.1)

				noCollision, total = countPartsWithGroup(model, "NoCollision")
				expect(noCollision).to.equal(total)

				noCollideTrove:Clean()
				task.wait(0.1)

				local base, _ = countPartsWithGroup(model, "NPCCharacter")
				expect(base).to.equal(3)
			end)

			it("applies the active temporary group to new descendants", function()
				local tempTrove = Trove.new()
				CollisionService:SetTemporaryGroup(model, "Ragdoll", tempTrove)

				local extra = Instance.new("Part")
				extra.Name = "Extra"
				extra.Parent = model
				task.wait(0.1)

				expect(extra.CollisionGroup).to.equal("Ragdoll")

				tempTrove:Clean()
				task.wait(0.1)

				expect(extra.CollisionGroup).to.equal("NPCCharacter")
			end)

			it("tracks new descendants when SetTemporaryGroup is the first operation", function()
				local tempTrove = Trove.new()

				local firstModel = makeModel("FirstTemp")
				CollisionService:SetTemporaryGroup(firstModel, "NoCollision", tempTrove)

				local extra = Instance.new("Part")
				extra.Name = "Extra"
				extra.Parent = firstModel
				task.wait(0.1)

				expect(extra.CollisionGroup).to.equal("NoCollision")

				tempTrove:Clean()
				task.wait(0.1)

				firstModel:Destroy()
			end)
		end)

		describe("RestoreCombatant", function()
			it("clears active overrides and re-applies the base group", function()
				local model = makeModel("RestoreTest")
				local combatant = CombatantService:RegisterNpc(model, "dummy", "Test", nil)
				local tempTrove = Trove.new()

				CollisionService:SetTemporaryGroup(model, "Ragdoll", tempTrove)

				local ragdoll, _ = countPartsWithGroup(model, "Ragdoll")
				expect(ragdoll).to.equal(3)

				CollisionService:RestoreCombatant(combatant)

				local base, _ = countPartsWithGroup(model, "NPCCharacter")
				expect(base).to.equal(3)

				CombatantService:Deregister(combatant)
				tempTrove:Clean()
				model:Destroy()
			end)
		end)

		describe("combatant removal", function()
			it("resets all parts to Default and removes tracking", function()
				local model = makeModel("RemovalTest")
				local combatant = CombatantService:RegisterNpc(model, "dummy", "Test", nil)

				CombatantService:Deregister(combatant)

				local default, total = countPartsWithGroup(model, "Default")
				expect(default).to.equal(total)
				expect(total).to.equal(3)

				model:Destroy()
			end)
		end)

		describe("explicit part ownership", function()
			local container: Model

			beforeEach(function()
				container = Instance.new("Model")
				container.Name = "OwnershipTestContainer"
				container.Parent = game:GetService("Workspace")
			end)

			afterEach(function()
				if container then
					container:Destroy()
					container = nil :: any
				end
			end)

			it("keeps an ApplyPart claim when the part enters Workspace", function()
				local part = Instance.new("Part")
				CollisionService:ApplyPart(part, "Projectile")
				part.Parent = container
				task.wait(0.1)
				expect(part.CollisionGroup).to.equal("Projectile")
				part:Destroy()
			end)

			it("classifies unclaimed parts entering Workspace as WorldGeometry", function()
				local part = Instance.new("Part")
				part.Parent = container
				task.wait(0.1)
				expect(part.CollisionGroup).to.equal("WorldGeometry")
				part:Destroy()
			end)

			it("a tracked model's group governs a claimed part inside it, and the claim resumes on exit", function()
				local model = makeModel("TrackedHost")
				model.Parent = container
				local combatant = CombatantService:RegisterNpc(model, "dummy", "Test", nil)

				local part = Instance.new("Part")
				CollisionService:ApplyPart(part, "Projectile")

				part.Parent = model
				task.wait(0.1)
				expect(part.CollisionGroup).to.equal("NPCCharacter")

				part.Parent = container
				task.wait(0.1)
				expect(part.CollisionGroup).to.equal("Projectile")

				CombatantService:Deregister(combatant)
				part:Destroy()
				model:Destroy()
			end)

			it("ApplyPart on a part already inside a tracked model defers to the model's group", function()
				local model = makeModel("TrackedHost2")
				model.Parent = container
				local combatant = CombatantService:RegisterNpc(model, "dummy", "Test", nil)

				local part = Instance.new("Part")
				part.Parent = model
				task.wait(0.1)

				CollisionService:ApplyPart(part, "Projectile")
				expect(part.CollisionGroup).to.equal("NPCCharacter")

				part.Parent = container
				task.wait(0.1)
				expect(part.CollisionGroup).to.equal("Projectile")

				CombatantService:Deregister(combatant)
				part:Destroy()
				model:Destroy()
			end)

			it("ReleasePart returns the part to default world classification", function()
				local part = Instance.new("Part")
				CollisionService:ApplyPart(part, "Projectile")
				part.Parent = container
				task.wait(0.1)
				expect(part.CollisionGroup).to.equal("Projectile")

				CollisionService:ReleasePart(part)
				part.Parent = nil
				part.Parent = container
				task.wait(0.1)
				expect(part.CollisionGroup).to.equal("WorldGeometry")

				part:Destroy()
			end)

			it("auto-releases the claim when the part leaves the DataModel", function()
				local before = CollisionService:GetDiagnostics().explicitParts

				local part = Instance.new("Part")
				CollisionService:ApplyPart(part, "Projectile")
				part.Parent = container
				expect(CollisionService:GetDiagnostics().explicitParts).to.equal(before + 1)

				part:Destroy()
				task.wait(0.1)
				expect(CollisionService:GetDiagnostics().explicitParts).to.equal(before)
			end)

			it("stale owner cleanup does not revoke a newer base assignment", function()
				local model = makeModel("StaleOwnerTest")
				model.Parent = container
				local troveA = Trove.new()
				local troveB = Trove.new()

				CollisionService:ApplyModel(model, "Projectile", troveA)
				CollisionService:ApplyModel(model, "NoCollision", troveB)

				troveA:Clean()
				task.wait(0.1)

				local matching, total = countPartsWithGroup(model, "NoCollision")
				expect(matching).to.equal(total)

				troveB:Clean()
				task.wait(0.1)
				model:Destroy()
			end)

			it("drops model tracking when a tracked model leaves the DataModel", function()
				local model = makeModel("LeavingModel")
				model.Parent = container
				local combatant = CombatantService:RegisterNpc(model, "dummy", "Test", nil)

				local tracked = CollisionService:GetDiagnostics().trackedModels
				model.Parent = nil
				task.wait(0.1)

				expect(CollisionService:GetDiagnostics().trackedModels).to.equal(tracked - 1)

				CombatantService:Deregister(combatant)
				model:Destroy()
			end)

			it("returns diagnostics to baseline after repeated claim cycles", function()
				local before = CollisionService:GetDiagnostics()

				for _ = 1, 3 do
					local part = Instance.new("Part")
					CollisionService:ApplyPart(part, "Projectile")
					part.Parent = container
					task.wait(0.05)
					part:Destroy()
					task.wait(0.05)
				end

				local after = CollisionService:GetDiagnostics()
				expect(after.explicitParts).to.equal(before.explicitParts)
				expect(after.trackedModels).to.equal(before.trackedModels)
				expect(after.baseTokens).to.equal(before.baseTokens)
				expect(after.overrideTokens).to.equal(before.overrideTokens)
				expect(after.combatantModels).to.equal(before.combatantModels)
			end)
		end)

		describe("ApplyProjectile", function()
			it("applies the Projectile group and new descendants", function()
				local model = makeModel("ProjectileTest")
				local trove = Trove.new()

				CollisionService:ApplyProjectile(model, trove)

				local matching, total = countPartsWithGroup(model, "Projectile")
				expect(matching).to.equal(total)

				local extra = Instance.new("Part")
				extra.Name = "Extra"
				extra.Parent = model
				task.wait(0.1)
				expect(extra.CollisionGroup).to.equal("Projectile")

				trove:Clean()
				model:Destroy()
			end)
		end)
	end)
end
