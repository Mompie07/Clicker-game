--# selene: allow(undefined_variable)
--!strict

local Loader = require(game.ReplicatedStorage.Shared.Framework.Loader)
local CombatantModule = require(game.ReplicatedStorage.Shared.Combat.Combatant)
local RagdollRig = require(game.ReplicatedStorage.Shared.Physics.RagdollRig)

local FIXTURE_ORIGIN = CFrame.new(0, 0, 6000)
local combatants: { any } = {}
local container: Model?

local function makeR6(name: string): Model
	local model = Instance.new("Model")
	model.Name = name

	local function part(partName: string): BasePart
		local p = Instance.new("Part")
		p.Name = partName
		p.Size = Vector3.one
		p.CFrame = FIXTURE_ORIGIN
		p.Parent = model
		return p
	end

	local hrp = part("HumanoidRootPart")
	local torso = part("Torso")
	part("Head")
	part("Left Arm")
	part("Right Arm")
	part("Left Leg")
	part("Right Leg")

	local function motor(motorName: string, p0: BasePart, p1: BasePart)
		local m = Instance.new("Motor6D")
		m.Name = motorName
		m.Part0 = p0
		m.Part1 = p1
		m.C0 = CFrame.new(0, 0.5, 0)
		m.C1 = CFrame.new(0, -0.5, 0)
		m.Parent = if motorName == "RootJoint" then p0 else torso
	end

	motor("RootJoint", hrp, torso)
	motor("Neck", torso, model:FindFirstChild("Head") :: BasePart)
	motor("Left Shoulder", torso, model:FindFirstChild("Left Arm") :: BasePart)
	motor("Right Shoulder", torso, model:FindFirstChild("Right Arm") :: BasePart)
	motor("Left Hip", torso, model:FindFirstChild("Left Leg") :: BasePart)
	motor("Right Hip", torso, model:FindFirstChild("Right Leg") :: BasePart)

	local humanoid = Instance.new("Humanoid")
	humanoid.MaxHealth = 100
	humanoid.Health = 100
	humanoid.Parent = model

	model.PrimaryPart = hrp
	return model
end

return function()
	local RagdollService = Loader.GetService("RagdollService") :: any
	local CombatantService = Loader.GetService("CombatantService") :: any

	local function register(name: string)
		local model = makeR6(name)
		model.Parent = container :: Model
		local combatant = CombatantService:RegisterNpc(model, "dummy", "TestFaction", nil)
		table.insert(combatants, combatant)
		return combatant
	end

	describe("RagdollService", function()
		local subject: any

		beforeEach(function()
			local newContainer = Instance.new("Model")
			newContainer.Name = "RagdollServiceTestContainer"
			newContainer.Parent = game:GetService("Workspace")
			container = newContainer
			combatants = {}
			subject = register("Subject")
		end)

		afterEach(function()
			for _, c in ipairs(combatants) do
				RagdollService:ForceEnd(c, "test", true)
				CombatantService:Deregister(c)
			end
			combatants = {}
			if container then
				container:Destroy()
				container = nil :: any
			end
		end)

		it("prebuilds the rig on registration", function()
			expect(RagdollRig.IsPrebuilt(subject.model)).to.equal(true)
		end)

		it("starts a ragdoll and marks the combatant ragdolled", function()
			local ok = RagdollService:Request(subject, { duration = 0.5, source = "test" })
			expect(ok).to.equal(true)
			expect(RagdollService:IsRagdolled(subject)).to.equal(true)
			expect(subject.model:GetAttribute("RagdollType")).to.equal("Regular")
			expect(subject.humanoid.PlatformStand).to.equal(true)
		end)

		it("ends a ragdoll by ForceEnd", function()
			RagdollService:Request(subject, { duration = 5, source = "test" })
			expect(RagdollService:IsRagdolled(subject)).to.equal(true)
			local ended = RagdollService:ForceEnd(subject, "test", true)
			expect(ended).to.equal(true)
			expect(RagdollService:IsRagdolled(subject)).to.equal(false)
			expect(subject.model:GetAttribute("RagdollType")).to.equal(nil)
		end)

		it("rejects a request on a dead combatant", function()
			subject.humanoid.Health = 0
			local ok = RagdollService:Request(subject, { duration = 1, source = "test" })
			expect(ok).to.equal(false)
		end)

		it("extends the duration of an existing ragdoll", function()
			RagdollService:Request(subject, { duration = 0.5, source = "test" })
			local remaining1 = RagdollService:GetRemaining(subject)
			RagdollService:Request(subject, { duration = 0.5, source = "test" })
			local remaining2 = RagdollService:GetRemaining(subject)
			expect(remaining2 >= remaining1).to.equal(true)
		end)

		it("auto-ends after the configured duration", function()
			RagdollService:Request(subject, { duration = 0.15, source = "test" })
			expect(RagdollService:IsRagdolled(subject)).to.equal(true)
			task.wait(0.25)
			expect(RagdollService:IsRagdolled(subject)).to.equal(false)
		end)

		it("tags registered combatant models with the Combatant tag", function()
			expect(game:GetService("CollectionService"):HasTag(subject.model, CombatantModule.MODEL_TAG)).to.equal(true)
		end)

		it("keeps motors enabled and ragdoll constraints disabled on the server", function()
			RagdollService:Request(subject, { duration = 0.5, source = "test" })
			local motor = subject.model:FindFirstChild("Left Shoulder", true)
			expect((motor :: Motor6D).Enabled).to.equal(true)
			local ball = subject.model:FindFirstChild("Ragdoll_LeftShoulder", true)
			expect(ball).to.be.ok()
			expect((ball :: BallSocketConstraint).Enabled).to.equal(false)
		end)

		it("clears RagdollJointMask for non-partial ragdolls", function()
			RagdollService:Request(subject, { duration = 0.5, source = "test" })
			expect(subject.model:GetAttribute("RagdollJointMask")).to.equal(nil)
		end)

		it("publishes and clears RagdollJointMask for partial ragdolls", function()
			RagdollService:Request(subject, {
				ragdollType = "Partial",
				duration = 0.5,
				jointMask = { Neck = true, LeftShoulder = true, BogusJoint = true },
				source = "test",
			})
			expect(subject.model:GetAttribute("RagdollType")).to.equal("Partial")
			expect(subject.model:GetAttribute("RagdollJointMask")).to.equal("LeftShoulder,Neck")
			RagdollService:ForceEnd(subject, "test", true)
			expect(subject.model:GetAttribute("RagdollJointMask")).to.equal(nil)
		end)

		it("Partial is articulation-only: no physics, collision, or status changes", function()
			local StateService = Loader.GetService("StateService") :: any
			local root = subject.root :: BasePart
			local wasMassless = root.Massless
			local armCanCollide = (subject.model:FindFirstChild("Left Arm") :: BasePart).CanCollide
			local startCFrame = root.CFrame

			local ok = RagdollService:Request(subject, {
				ragdollType = "Partial",
				duration = 0.5,
				jointMask = { Neck = true, LeftShoulder = true },
				source = "test",
			})
			expect(ok).to.equal(true)
			expect(RagdollService:IsRagdolled(subject)).to.equal(true)
			expect(RagdollService:GetActiveType(subject)).to.equal("Partial")

			-- Locomotion stays live: no humanoid physics, massless, limb
			-- collision, or Ragdolled status changes.
			expect(subject.humanoid.PlatformStand).to.equal(false)
			expect(subject.humanoid.AutoRotate).to.equal(true)
			expect(root.Massless).to.equal(wasMassless)
			expect((subject.model:FindFirstChild("Left Arm") :: BasePart).CanCollide).to.equal(armCanCollide)
			expect(StateService:HasStatusOf(subject, "Ragdolled")).to.equal(false)
			expect(StateService:CanAct(subject)).to.equal(true)

			-- Ending clears attributes without touching humanoid state or
			-- teleporting a still-standing character.
			RagdollService:ForceEnd(subject, "test", true)
			expect(RagdollService:IsRagdolled(subject)).to.equal(false)
			expect(subject.humanoid.PlatformStand).to.equal(false)
			expect(root.CFrame).to.equal(startCFrame)
		end)

		it("extension reschedules the full remaining duration", function()
			RagdollService:Request(subject, { duration = 0.5, source = "test" })
			task.wait(0.3)
			RagdollService:Request(subject, { duration = 0.5, source = "test" })
			-- Correct end ≈ 0.8s after start. The old bug scheduled only the
			-- added interval (newEnd - oldEnd ≈ 0.3s), ending at ≈0.6s.
			task.wait(0.4)
			expect(RagdollService:IsRagdolled(subject)).to.equal(true)
			task.wait(0.3)
			expect(RagdollService:IsRagdolled(subject)).to.equal(false)
		end)

		it("repeated extensions do not accumulate obsolete timers", function()
			RagdollService:Request(subject, { duration = 0.3, source = "test" })
			task.wait(0.1)
			RagdollService:Request(subject, { duration = 0.3, source = "test" })
			task.wait(0.1)
			RagdollService:Request(subject, { duration = 0.3, source = "test" })
			-- end ≈ 0.5s after start; if stale timers survived, the earliest
			-- would end the session near t≈0.3.
			task.wait(0.25)
			expect(RagdollService:IsRagdolled(subject)).to.equal(true)
			task.wait(0.25)
			expect(RagdollService:IsRagdolled(subject)).to.equal(false)
		end)

		it("upgrades Partial -> Regular -> True in place and restores the pre-ragdoll snapshot", function()
			local StateService = Loader.GetService("StateService") :: any
			local arm = subject.model:FindFirstChild("Left Arm") :: BasePart
			local root = subject.root :: BasePart
			local armOrig = arm.CanCollide
			local rootOrig = root.Massless

			expect(RagdollService:Request(subject, {
				ragdollType = "Partial",
				duration = 5,
				jointMask = { Neck = true },
				source = "test",
			})).to.equal(true)
			expect(RagdollService:GetActiveType(subject)).to.equal("Partial")
			expect(subject.humanoid.PlatformStand).to.equal(false)
			expect(RagdollService:GetDiagnostics().activeSessions).to.equal(1)

			expect(RagdollService:Request(subject, { duration = 5, source = "test" })).to.equal(true)
			expect(RagdollService:GetActiveType(subject)).to.equal("Regular")
			expect(subject.model:GetAttribute("RagdollType")).to.equal("Regular")
			expect(subject.model:GetAttribute("RagdollJointMask")).to.equal(nil)
			expect(subject.humanoid.PlatformStand).to.equal(true)
			expect(arm.CanCollide).to.equal(true)
			expect(root.Massless).to.equal(true)
			expect(StateService:HasStatusOf(subject, "Ragdolled")).to.equal(true)
			expect(RagdollService:GetDiagnostics().activeSessions).to.equal(1)

			expect(RagdollService:Request(subject, { ragdollType = "True", duration = 5, source = "test" })).to.equal(
				true
			)
			expect(RagdollService:GetActiveType(subject)).to.equal("True")
			expect(subject.model:GetAttribute("RagdollType")).to.equal("True")
			expect(RagdollService:GetDiagnostics().activeSessions).to.equal(1)

			-- Ending restores the snapshot captured before the first ragdoll,
			-- not the already-ragdolled values.
			RagdollService:ForceEnd(subject, "test", true)
			expect(RagdollService:IsRagdolled(subject)).to.equal(false)
			expect(subject.humanoid.PlatformStand).to.equal(false)
			expect(arm.CanCollide).to.equal(armOrig)
			expect(root.Massless).to.equal(rootOrig)
			expect(subject.model:GetAttribute("RagdollType")).to.equal(nil)
			expect(RagdollService:GetDiagnostics().sessions).to.equal(0)
		end)

		it("weaker requests never downgrade a stronger active session", function()
			RagdollService:Request(subject, { ragdollType = "True", duration = 5, source = "test" })
			expect(RagdollService:GetActiveType(subject)).to.equal("True")

			RagdollService:Request(subject, { duration = 5, source = "test" })
			expect(RagdollService:GetActiveType(subject)).to.equal("True")

			RagdollService:Request(subject, {
				ragdollType = "Partial",
				duration = 5,
				jointMask = { Neck = true },
				source = "test",
			})
			expect(RagdollService:GetActiveType(subject)).to.equal("True")
			expect(subject.model:GetAttribute("RagdollJointMask")).to.equal(nil)
		end)

		it("normal expiry restores the live model's physics and collision", function()
			local arm = subject.model:FindFirstChild("Left Arm") :: BasePart
			local armOrig = arm.CanCollide

			RagdollService:Request(subject, { duration = 0.15, source = "test" })
			expect(subject.humanoid.PlatformStand).to.equal(true)
			expect(arm.CanCollide).to.equal(true)

			task.wait(0.3)
			expect(RagdollService:IsRagdolled(subject)).to.equal(false)
			expect(subject.humanoid.PlatformStand).to.equal(false)
			expect(subject.humanoid.AutoRotate).to.equal(true)
			expect(arm.CanCollide).to.equal(armOrig)
			expect(subject.model:GetAttribute("RagdollType")).to.equal(nil)
			expect(RagdollService:GetDiagnostics().sessions).to.equal(0)
		end)

		it("death keeps the corpse ragdolled and removal cleans the bookkeeping entry", function()
			RagdollService:Request(subject, { duration = 5, source = "test" })

			-- MarkDied -> CombatantDied -> endSessionNow("death"), all
			-- synchronous, so no wait is needed.
			CombatantService:MarkDied(subject, "test")

			expect(RagdollService:IsRagdolled(subject)).to.equal(false)
			-- Corpse presentation persists: the attribute stays so the client
			-- keeps articulating the ragdoll until the model is removed.
			expect(subject.model:GetAttribute("RagdollType")).to.equal("Regular")
			expect(RagdollService:GetDiagnostics().endedSessions).to.equal(1)

			CombatantService:Deregister(subject)
			expect(RagdollService:GetDiagnostics().sessions).to.equal(0)
		end)

		it("deregistration restores a still-live model and fires RagdollEnded once", function()
			local arm = subject.model:FindFirstChild("Left Arm") :: BasePart
			local armOrig = arm.CanCollide

			RagdollService:Request(subject, { duration = 5, source = "test" })
			expect(subject.humanoid.PlatformStand).to.equal(true)

			local ended = 0
			local lastReason: string? = nil
			local conn = RagdollService.RagdollEnded:Connect(function(_c: any, reason: string)
				ended += 1
				lastReason = reason
			end)

			CombatantService:Deregister(subject)

			expect(subject.humanoid.PlatformStand).to.equal(false)
			expect(arm.CanCollide).to.equal(armOrig)
			expect(subject.model:GetAttribute("RagdollType")).to.equal(nil)
			expect(ended).to.equal(1)
			expect(lastReason).to.equal("removed")
			expect(RagdollService:GetDiagnostics().sessions).to.equal(0)

			conn:Disconnect()
		end)

		it("a deregistered (stale) combatant cannot request a ragdoll", function()
			RagdollService:Request(subject, { duration = 0.5, source = "test" })
			expect(RagdollService:IsRagdolled(subject)).to.equal(true)
			CombatantService:Deregister(subject)
			expect(RagdollService:Request(subject, { duration = 0.5, source = "test" })).to.equal(false)
			expect(RagdollService:GetDiagnostics().sessions).to.equal(0)
		end)

		it("returns diagnostics to baseline after repeated ragdoll cycles", function()
			local before = RagdollService:GetDiagnostics()

			for _ = 1, 3 do
				RagdollService:Request(subject, { duration = 0.15, source = "test" })
				task.wait(0.3)
				expect(RagdollService:IsRagdolled(subject)).to.equal(false)
			end

			local after = RagdollService:GetDiagnostics()
			expect(after.sessions).to.equal(before.sessions)
			expect(after.activeSessions).to.equal(before.activeSessions)
			expect(after.endedSessions).to.equal(before.endedSessions)
		end)
	end)
end
