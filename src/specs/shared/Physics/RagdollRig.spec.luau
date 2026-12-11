--# selene: allow(undefined_variable)
--!strict

local RagdollRig = require(game.ReplicatedStorage.Shared.Physics.RagdollRig)
local RagdollDefs = require(game.ReplicatedStorage.Shared.Physics.RagdollDefs)

local function makeR6Character(): Model
	local model = Instance.new("Model")
	model.Name = "RagdollRigTest"

	local parts = {}
	local function part(name: string)
		local p = Instance.new("Part")
		p.Name = name
		p.Size = Vector3.one
		p.Parent = model
		parts[name] = p
		return p
	end

	part("HumanoidRootPart")
	part("Torso")
	part("Head")
	part("Left Arm")
	part("Right Arm")
	part("Left Leg")
	part("Right Leg")

	local function motor(name: string, p0: BasePart, p1: BasePart)
		local m = Instance.new("Motor6D")
		m.Name = name
		m.Part0 = p0
		m.Part1 = p1
		m.C0 = CFrame.new(0, 0.5, 0)
		m.C1 = CFrame.new(0, -0.5, 0)
		m.Parent = if p0.Name == "HumanoidRootPart" then p0 else parts["Torso"]
		return m
	end

	motor("RootJoint", parts["HumanoidRootPart"], parts["Torso"])
	motor("Neck", parts["Torso"], parts["Head"])
	motor("Left Shoulder", parts["Torso"], parts["Left Arm"])
	motor("Right Shoulder", parts["Torso"], parts["Right Arm"])
	motor("Left Hip", parts["Torso"], parts["Left Leg"])
	motor("Right Hip", parts["Torso"], parts["Right Leg"])

	return model
end

local function findBallSocket(character: Model, name: string): BallSocketConstraint?
	local folder = character:FindFirstChild(RagdollRig.FOLDER_NAME, true)
	if not folder then
		return nil
	end
	local found = folder:FindFirstChild("Ragdoll_" .. name)
	if found and found:IsA("BallSocketConstraint") then
		return found :: BallSocketConstraint
	end
	return nil
end

local function findMotor(character: Model, name: string): Motor6D?
	local found = character:FindFirstChild(name, true)
	if found and found:IsA("Motor6D") then
		return found :: Motor6D
	end
	return nil
end

return function()
	describe("RagdollRig", function()
		it("prebuilds exactly once and does not duplicate", function()
			local character = makeR6Character()

			expect(RagdollRig.Prebuild(character)).to.equal(true)
			local folder = character:FindFirstChild(RagdollRig.FOLDER_NAME, true)
			expect(folder).to.never.equal(nil)
			expect(RagdollRig.IsPrebuilt(character)).to.equal(true)

			local ballSockets = 0
			local attachments = 0
			for _, child in (folder :: Instance):GetDescendants() do
				if child:IsA("BallSocketConstraint") then
					ballSockets += 1
					expect(child.Attachment0).to.never.equal(nil)
					expect(child.Attachment1).to.never.equal(nil)
				end
			end
			for _, child in character:GetDescendants() do
				if child:IsA("Attachment") and string.sub(child.Name, 1, 13) == "RagdollAttach" then
					attachments += 1
				end
			end
			expect(ballSockets).to.equal(6)
			expect(attachments).to.equal(12)

			expect(RagdollRig.Prebuild(character)).to.equal(true)
			local ballSockets2 = 0
			local attachments2 = 0
			for _, child in (folder :: Instance):GetDescendants() do
				if child:IsA("BallSocketConstraint") then
					ballSockets2 += 1
				end
			end
			for _, child in character:GetDescendants() do
				if child:IsA("Attachment") and string.sub(child.Name, 1, 13) == "RagdollAttach" then
					attachments2 += 1
				end
			end
			expect(ballSockets2).to.equal(6)
			expect(attachments2).to.equal(12)

			character:Destroy()
		end)

		it("enable and restore toggle motors and constraints correctly", function()
			local character = makeR6Character()
			RagdollRig.Prebuild(character)

			expect(RagdollRig.Enable(character)).to.equal(true)

			for name, _ in pairs(RagdollDefs.JOINTS) do
				local motor = findMotor(character, RagdollDefs.JOINTS[name].motorName)
				local ball = findBallSocket(character, name)
				expect(motor).to.never.equal(nil)
				expect(ball).to.never.equal(nil)
				expect((motor :: Motor6D).Enabled).to.equal(false)
				expect((ball :: BallSocketConstraint).Enabled).to.equal(true)
			end

			expect(RagdollRig.Restore(character)).to.equal(true)

			for name, _ in pairs(RagdollDefs.JOINTS) do
				local motor = findMotor(character, RagdollDefs.JOINTS[name].motorName)
				local ball = findBallSocket(character, name)
				expect((motor :: Motor6D).Enabled).to.equal(true)
				expect((ball :: BallSocketConstraint).Enabled).to.equal(false)
			end

			character:Destroy()
		end)

		it("supports repeated cycles without corruption", function()
			local character = makeR6Character()
			RagdollRig.Prebuild(character)

			local initialCount = #character:GetDescendants()
			for _ = 1, 50 do
				RagdollRig.Enable(character)
				RagdollRig.Restore(character)
			end

			expect(#character:GetDescendants()).to.equal(initialCount)

			for name, _ in pairs(RagdollDefs.JOINTS) do
				local motor = findMotor(character, RagdollDefs.JOINTS[name].motorName)
				expect((motor :: Motor6D).Enabled).to.equal(true)
			end

			character:Destroy()
		end)

		it("partial enable respects the joint mask", function()
			local character = makeR6Character()
			RagdollRig.Prebuild(character)

			local mask = { LeftShoulder = true, RightShoulder = true }
			RagdollRig.Enable(character, mask)

			local function expectState(name: string, ragdolled: boolean)
				local motor = findMotor(character, RagdollDefs.JOINTS[name].motorName)
				local ball = findBallSocket(character, name)
				expect((motor :: Motor6D).Enabled).to.equal(not ragdolled)
				expect((ball :: BallSocketConstraint).Enabled).to.equal(ragdolled)
			end

			expectState("LeftShoulder", true)
			expectState("RightShoulder", true)
			expectState("LeftHip", false)
			expectState("RightHip", false)
			expectState("Neck", false)
			expectState("RootJoint", false)

			character:Destroy()
		end)

		it("returns false for a rig with no Torso", function()
			local bad = Instance.new("Model")
			expect(RagdollRig.Prebuild(bad)).to.equal(false)
			bad:Destroy()
		end)
	end)
end
