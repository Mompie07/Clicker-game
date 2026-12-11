--!strict

local Log = require(game.ReplicatedStorage.Shared.Framework.Log)
local RagdollDefs = require(game.ReplicatedStorage.Shared.Physics.RagdollDefs)

type Set = { [any]: true }
local _loggedMissingCharacters: { [Model]: Set } = setmetatable({}, { __mode = "k" }) :: any

local RagdollRig = {}

RagdollRig.FOLDER_NAME = "RagdollConstraints"
RagdollRig.PREBUILT_ATTR = "RagdollPrebuilt"

local function ensureFolder(character: Model): Folder
	local torso = character:FindFirstChild("Torso")
	local parent = if torso then torso :: Instance else character

	local existing = parent:FindFirstChild(RagdollRig.FOLDER_NAME)
	if existing and existing:IsA("Folder") then
		return existing :: Folder
	end
	local folder = Instance.new("Folder")
	folder.Name = RagdollRig.FOLDER_NAME
	folder.Parent = parent
	return folder
end

local function findMotor(character: Model, motorName: string): Motor6D?
	local found = character:FindFirstChild(motorName, true)
	if found and found:IsA("Motor6D") then
		return found :: Motor6D
	end
	return nil
end

local function getPart(character: Model, partName: string): BasePart?
	local part = character:FindFirstChild(partName)
	if part and part:IsA("BasePart") then
		return part :: BasePart
	end
	return nil
end

local function createBallSocket(
	name: string,
	motor: Motor6D,
	part0: BasePart,
	part1: BasePart,
	limit: RagdollDefs.JointLimit,
	folder: Folder
): BallSocketConstraint
	local a0 = Instance.new("Attachment")
	a0.Name = "RagdollAttach_" .. name .. "0"
	a0.CFrame = motor.C0
	a0.Parent = part0

	local a1 = Instance.new("Attachment")
	a1.Name = "RagdollAttach_" .. name .. "1"
	a1.CFrame = motor.C1
	a1.Parent = part1

	local constraint = Instance.new("BallSocketConstraint")
	constraint.Name = "Ragdoll_" .. name
	constraint.Attachment0 = a0
	constraint.Attachment1 = a1
	constraint.LimitsEnabled = limit.limitsEnabled
	constraint.UpperAngle = limit.upperAngle
	constraint.TwistLimitsEnabled = limit.limitsEnabled
	constraint.TwistLowerAngle = limit.twistLower
	constraint.TwistUpperAngle = limit.twistUpper
	constraint.Enabled = false
	constraint.Parent = folder
	return constraint
end

function RagdollRig.IsPrebuilt(character: Model): boolean
	return character:GetAttribute(RagdollRig.PREBUILT_ATTR) == true
end

function RagdollRig.CanPrebuild(character: Model): boolean
	return getPart(character, "Torso") ~= nil
		and getPart(character, "HumanoidRootPart") ~= nil
		and character:FindFirstChildOfClass("Humanoid") ~= nil
end

local function shouldLogFor(character: Model, key: string): boolean
	local logged = _loggedMissingCharacters[character]
	if not logged then
		logged = {} :: Set
		_loggedMissingCharacters[character] = logged
	end
	if logged[key] then
		return false
	end
	logged[key] = true
	return true
end

function RagdollRig.Prebuild(character: Model): boolean
	if RagdollRig.IsPrebuilt(character) then
		return true
	end

	local torso = getPart(character, "Torso")
	if not torso then
		if shouldLogFor(character, "Torso") then
			Log.Trace("RagdollRig", "Prebuild missing Torso", { character = character.Name })
		end
		return false
	end

	local folder = ensureFolder(character)
	local prebuilt = 0
	local missingJoints: { string } = {}

	for name, limit in pairs(RagdollDefs.JOINTS) do
		local motor = findMotor(character, limit.motorName)
		if not motor then
			if shouldLogFor(character, name) then
				table.insert(missingJoints, name)
			end
			continue
		end

		local part0 = if motor.Part0 and motor.Part0:IsA("BasePart")
			then motor.Part0 :: BasePart
			else getPart(character, limit.part0)
		local part1 = if motor.Part1 and motor.Part1:IsA("BasePart")
			then motor.Part1 :: BasePart
			else getPart(character, limit.part1)

		if not part0 or not part1 then
			if shouldLogFor(character, name .. ":part") then
				table.insert(missingJoints, name .. "(part)")
			end
			continue
		end

		-- Skip if already created (e.g. partial re-prebuild after a respawn with same name)
		if folder:FindFirstChild("Ragdoll_" .. name) then
			continue
		end

		createBallSocket(name, motor, part0, part1, limit, folder)
		prebuilt += 1
	end

	if #missingJoints > 0 then
		Log.Debug(
			"RagdollRig",
			"Prebuild missing joints",
			{ character = character.Name, joints = table.concat(missingJoints, ",") }
		)
	end

	if prebuilt == 0 then
		if shouldLogFor(character, "zeroJoints") then
			Log.Debug("RagdollRig", "Prebuild built zero joints", { character = character.Name })
		end
		return false
	end

	character:SetAttribute(RagdollRig.PREBUILT_ATTR, true)
	return true
end

local function applyForJoint(character: Model, name: string, motorName: string, ragdollEnabled: boolean): boolean
	local motor = findMotor(character, motorName)
	local folder = character:FindFirstChild(RagdollRig.FOLDER_NAME, true)
	local ball = if folder then folder:FindFirstChild("Ragdoll_" .. name) else nil

	if not motor or not ball or not ball:IsA("BallSocketConstraint") then
		return false
	end

	motor.Enabled = not ragdollEnabled;
	(ball :: BallSocketConstraint).Enabled = ragdollEnabled
	return true
end

function RagdollRig.Enable(character: Model, jointMask: { [string]: boolean }?): boolean
	if not RagdollRig.IsPrebuilt(character) then
		if not RagdollRig.Prebuild(character) then
			return false
		end
	end

	for name, limit in pairs(RagdollDefs.JOINTS) do
		local shouldRagdoll = if jointMask then jointMask[name] == true else true
		applyForJoint(character, name, limit.motorName, shouldRagdoll)
	end
	return true
end

function RagdollRig.Restore(character: Model): boolean
	for name, limit in pairs(RagdollDefs.JOINTS) do
		applyForJoint(character, name, limit.motorName, false)
	end
	return true
end

function RagdollRig.EncodeMask(jointMask: { [string]: boolean }?): string?
	if not jointMask then
		return nil
	end
	local names = {}
	for name in pairs(RagdollDefs.JOINTS) do
		if jointMask[name] == true then
			table.insert(names, name)
		end
	end
	if #names == 0 then
		return nil
	end
	table.sort(names)
	return table.concat(names, ",")
end

function RagdollRig.DecodeMask(encoded: any): { [string]: boolean }?
	if typeof(encoded) ~= "string" or encoded == "" then
		return nil
	end
	local mask: { [string]: boolean } = {}
	for name in string.gmatch(encoded, "[^,]+") do
		if RagdollDefs.JOINTS[name] then
			mask[name] = true
		end
	end
	if next(mask) == nil then
		return nil
	end
	return mask
end

export type RagdollRig = typeof(RagdollRig)

return RagdollRig
