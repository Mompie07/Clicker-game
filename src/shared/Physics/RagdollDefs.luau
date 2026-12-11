--!strict

export type RagdollType = "Regular" | "True" | "Partial"

export type RagdollForce = {
	mode: "Velocity" | "Impulse",
	vector: Vector3,
}

export type JointLimit = {
	part0: string,
	part1: string,
	motorName: string,
	limitsEnabled: boolean,
	upperAngle: number,
	twistLower: number,
	twistUpper: number,
}

export type RagdollRequest = {
	ragdollType: RagdollType?,
	duration: number,
	force: RagdollForce?,
	jointMask: { [string]: boolean }?,
	source: string,
	recoveryImmunity: number?,
}

export type RagdollDef = {
	MinDuration: number,
	MaxDuration: number,
	DefaultDuration: number,
	MaxForceMagnitude: number,
	RecoveryImmunitySeconds: number,
	RecoveryRequiresGround: boolean,
	MaxGroundedRecoveryExtension: number,
	RagdollExemptionPaddingSeconds: number,
	CollidableLimbParts: { string },
	JOINTS: { [string]: JointLimit },
}

local JOINTS: { [string]: JointLimit } = {
	RootJoint = {
		part0 = "HumanoidRootPart",
		part1 = "Torso",
		motorName = "RootJoint",
		limitsEnabled = false,
		upperAngle = 0,
		twistLower = 0,
		twistUpper = 0,
	},
	Neck = {
		part0 = "Torso",
		part1 = "Head",
		motorName = "Neck",
		limitsEnabled = true,
		upperAngle = 30,
		twistLower = -40,
		twistUpper = 40,
	},
	LeftShoulder = {
		part0 = "Torso",
		part1 = "Left Arm",
		motorName = "Left Shoulder",
		limitsEnabled = true,
		upperAngle = 90,
		twistLower = -30,
		twistUpper = 30,
	},
	RightShoulder = {
		part0 = "Torso",
		part1 = "Right Arm",
		motorName = "Right Shoulder",
		limitsEnabled = true,
		upperAngle = 90,
		twistLower = -30,
		twistUpper = 30,
	},
	LeftHip = {
		part0 = "Torso",
		part1 = "Left Leg",
		motorName = "Left Hip",
		limitsEnabled = true,
		upperAngle = 60,
		twistLower = -20,
		twistUpper = 20,
	},
	RightHip = {
		part0 = "Torso",
		part1 = "Right Leg",
		motorName = "Right Hip",
		limitsEnabled = true,
		upperAngle = 60,
		twistLower = -20,
		twistUpper = 20,
	},
}

local RagdollDefs: RagdollDef = {
	MinDuration = 0.15,
	MaxDuration = 10,
	DefaultDuration = 1,
	MaxForceMagnitude = 300,
	RecoveryImmunitySeconds = 0,
	RecoveryRequiresGround = false,
	MaxGroundedRecoveryExtension = 1.5,
	RagdollExemptionPaddingSeconds = 0.75,
	CollidableLimbParts = { "Head", "Torso", "Left Arm", "Right Arm", "Left Leg", "Right Leg" },
	JOINTS = JOINTS,
}

local function deepFreeze(value: any): any
	if typeof(value) == "table" then
		for k, v in pairs(value) do
			value[k] = deepFreeze(v)
		end
		table.freeze(value)
	end
	return value
end

return deepFreeze(RagdollDefs)
