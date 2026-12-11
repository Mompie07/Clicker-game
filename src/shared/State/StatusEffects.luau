--!strict

export type StatusEffectDef = {
	blocksActions: boolean,
	blocksMovement: boolean,
	blocksJump: boolean?,
	forcesIdle: boolean,
	hasMagnitude: boolean?,
	affectsSpeed: boolean?,
	affectsJump: boolean?,
}

local StatusEffects: { [string]: StatusEffectDef } = {}

StatusEffects.Stunned = {
	blocksActions = true,
	blocksMovement = true,
	forcesIdle = true,
}

StatusEffects.Ragdolled = {
	blocksActions = true,
	blocksMovement = true,
	forcesIdle = true,
}

StatusEffects.Rooted = {
	blocksActions = false,
	blocksMovement = true,
	forcesIdle = false,
}

StatusEffects.Slowed = {
	blocksActions = false,
	blocksMovement = false,
	forcesIdle = false,
	hasMagnitude = true,
	affectsSpeed = true,
	affectsJump = false,
}

StatusEffects.Invulnerable = {
	blocksActions = false,
	blocksMovement = false,
	forcesIdle = false,
}

StatusEffects.Parrying = {
	blocksActions = false,
	blocksMovement = false,
	forcesIdle = false,
}

StatusEffects.Silenced = {
	blocksActions = false,
	blocksMovement = false,
	forcesIdle = false,
}

StatusEffects.Blockstun = {
	blocksActions = true,
	blocksMovement = false,
	forcesIdle = false,
}

StatusEffects.Guarding = {
	blocksActions = false,
	blocksMovement = false,
	blocksJump = true,
	forcesIdle = false,
	hasMagnitude = true,
	affectsSpeed = true,
	affectsJump = false,
}

StatusEffects.M1Slowed = {
	blocksActions = false,
	blocksMovement = false,
	blocksJump = true,
	forcesIdle = false,
	hasMagnitude = true,
	affectsSpeed = true,
	affectsJump = false,
}

return StatusEffects
