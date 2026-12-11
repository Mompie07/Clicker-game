--!strict

local ActionStates = require(game.ReplicatedStorage.Shared.State.ActionStates)
local ActionDefs = require(game.ReplicatedStorage.Shared.Input.ActionDefs)
local AnimationDefs = require(game.ReplicatedStorage.Shared.Animation.AnimationDefs)
local DashDefs = require(game.ReplicatedStorage.Shared.Movement.DashDefs)
local DashMath = require(game.ReplicatedStorage.Shared.Movement.DashMath)
local CombatTypes = require(script.Parent.Types)

export type MoveDef = CombatTypes.MoveDef
export type MoveId = CombatTypes.MoveId
export type MoveKind = CombatTypes.MoveKind

local MoveRegistry = {}

local M1_CHAIN_LENGTH = 5

local Moves: { [MoveId]: MoveDef } = {
	M1_1 = {
		id = "M1_1",
		kind = "M1" :: MoveKind,
		actionState = ActionStates.Attacking,
		phases = { startup = 0.18, active = 0.14, recovery = 0.30 },
		cooldown = 0.0,
		resourceCost = nil,
		animation = "M1_Punch",
		hitboxProfile = {
			shape = "Box" :: "Box",
			size = Vector3.new(3, 4, 3),
			offset = CFrame.new(0, 0, -2.5),
			lifetime = 0.1,
		},
		damageProfile = {
			baseDamage = 4,
			damageType = "Physical",
			hitstun = 0.65,
			knockback = nil,
			guardDamage = 3,
			postureDamage = 2,
			blockstun = 0.25,
		},
		cancelRules = {
			{ from = "Recovery", to = "Dodge", window = 0, requiresHit = true },
			{ from = "Recovery", to = "LongDash", window = 0, requiresHit = true },
			{ from = "Recovery", to = "Block", window = 0, requiresHit = true },
			{ from = "Recovery", to = "LightAttack", window = 0, requiresHit = true, minDelay = 0.18 },
		},
		comboRules = { { input = "LightAttack", count = 2, into = "M1_2" } },
		blockProperty = { canParry = true, chipDamagePct = 0.0 },
		m1 = {
			whiffRecovery = 0.50,
			chainDelay = 0.18,
			stepSpeed = 10,
			stepDuration = 0.10,
			pullSpeed = 14,
			pullDuration = 0.08,
			pullMinDistance = 3,
		},
	} :: MoveDef,

	M1_2 = {
		id = "M1_2",
		kind = "M1" :: MoveKind,
		actionState = ActionStates.Attacking,
		phases = { startup = 0.18, active = 0.14, recovery = 0.30 },
		cooldown = 0.0,
		resourceCost = nil,
		animation = "M1_Punch",
		hitboxProfile = {
			shape = "Box" :: "Box",
			size = Vector3.new(3, 4, 3),
			offset = CFrame.new(0, 0, -2.5),
			lifetime = 0.1,
		},
		damageProfile = {
			baseDamage = 4,
			damageType = "Physical",
			hitstun = 0.65,
			knockback = nil,
			guardDamage = 3,
			postureDamage = 2,
			blockstun = 0.25,
		},
		cancelRules = {
			{ from = "Recovery", to = "Dodge", window = 0, requiresHit = true },
			{ from = "Recovery", to = "LongDash", window = 0, requiresHit = true },
			{ from = "Recovery", to = "Block", window = 0, requiresHit = true },
			{ from = "Recovery", to = "LightAttack", window = 0, requiresHit = true, minDelay = 0.18 },
		},
		comboRules = { { input = "LightAttack", count = 3, into = "M1_3" } },
		blockProperty = { canParry = true, chipDamagePct = 0.0 },
		m1 = {
			whiffRecovery = 0.50,
			chainDelay = 0.18,
			stepSpeed = 10,
			stepDuration = 0.10,
			pullSpeed = 14,
			pullDuration = 0.08,
			pullMinDistance = 3,
		},
	} :: MoveDef,

	M1_3 = {
		id = "M1_3",
		kind = "M1" :: MoveKind,
		actionState = ActionStates.Attacking,
		phases = { startup = 0.18, active = 0.14, recovery = 0.30 },
		cooldown = 0.0,
		resourceCost = nil,
		animation = "M1_Punch",
		hitboxProfile = {
			shape = "Box" :: "Box",
			size = Vector3.new(3, 4, 3),
			offset = CFrame.new(0, 0, -2.5),
			lifetime = 0.1,
		},
		damageProfile = {
			baseDamage = 4,
			damageType = "Physical",
			hitstun = 0.65,
			knockback = nil,
			guardDamage = 3,
			postureDamage = 2,
			blockstun = 0.25,
		},
		cancelRules = {
			{ from = "Recovery", to = "Dodge", window = 0, requiresHit = true },
			{ from = "Recovery", to = "LongDash", window = 0, requiresHit = true },
			{ from = "Recovery", to = "Block", window = 0, requiresHit = true },
			{ from = "Recovery", to = "LightAttack", window = 0, requiresHit = true, minDelay = 0.18 },
		},
		comboRules = { { input = "LightAttack", count = 4, into = "M1_4" } },
		blockProperty = { canParry = true, chipDamagePct = 0.0 },
		m1 = {
			whiffRecovery = 0.50,
			chainDelay = 0.18,
			stepSpeed = 10,
			stepDuration = 0.10,
			pullSpeed = 14,
			pullDuration = 0.08,
			pullMinDistance = 3,
		},
	} :: MoveDef,

	M1_4 = {
		id = "M1_4",
		kind = "M1" :: MoveKind,
		actionState = ActionStates.Attacking,
		phases = { startup = 0.18, active = 0.14, recovery = 0.30 },
		cooldown = 0.0,
		resourceCost = nil,
		animation = "M1_Punch",
		hitboxProfile = {
			shape = "Box" :: "Box",
			size = Vector3.new(3, 4, 3),
			offset = CFrame.new(0, 0, -2.5),
			lifetime = 0.1,
		},
		damageProfile = {
			baseDamage = 4,
			damageType = "Physical",
			hitstun = 0.65,
			knockback = nil,
			guardDamage = 3,
			postureDamage = 2,
			blockstun = 0.25,
		},
		cancelRules = {
			{ from = "Recovery", to = "Dodge", window = 0, requiresHit = true },
			{ from = "Recovery", to = "LongDash", window = 0, requiresHit = true },
			{ from = "Recovery", to = "Block", window = 0, requiresHit = true },
			{ from = "Recovery", to = "LightAttack", window = 0, requiresHit = true, minDelay = 0.18 },
		},
		comboRules = { { input = "LightAttack", count = 5, into = "M1_5" } },
		blockProperty = { canParry = true, chipDamagePct = 0.0 },
		m1 = {
			whiffRecovery = 0.50,
			chainDelay = 0.18,
			stepSpeed = 10,
			stepDuration = 0.10,
			pullSpeed = 14,
			pullDuration = 0.08,
			pullMinDistance = 3,
		},
	} :: MoveDef,

	M1_5 = {
		id = "M1_5",
		kind = "M1" :: MoveKind,
		actionState = ActionStates.Attacking,
		phases = { startup = 0.25, active = 0.15, recovery = 0.55 },
		cooldown = 0.0,
		resourceCost = nil,
		animation = "M1_Punch",
		hitboxProfile = {
			shape = "Box" :: "Box",
			size = Vector3.new(4, 4, 4),
			offset = CFrame.new(0, 0, -3),
			lifetime = 0.15,
		},
		damageProfile = {
			baseDamage = 6,
			damageType = "Physical",
			hitstun = 0.8,
			knockback = Vector3.new(0, 5, 12),
			ragdoll = { type = "Regular", duration = 0.5 },
			guardDamage = 8,
			postureDamage = 6,
			blockstun = 0.25,
		},
		cancelRules = {
			{ from = "Recovery", to = "Dodge", window = 0, requiresHit = true },
			{ from = "Recovery", to = "LongDash", window = 0, requiresHit = true },
			{ from = "Recovery", to = "Block", window = 0, requiresHit = true },
		},
		comboRules = { { input = "LightAttack", count = 1, into = "M1_1" } },
		blockProperty = { canParry = true, chipDamagePct = 0.0 },
		m1 = {
			whiffRecovery = 0.55,
			stepSpeed = 14,
			stepDuration = 0.10,
			pullSpeed = 18,
			pullDuration = 0.10,
			pullMinDistance = 3,
			comboLockout = 0.75,
		},
	} :: MoveDef,

	Heavy = {
		id = "Heavy",
		kind = "Heavy" :: MoveKind,
		actionState = ActionStates.Attacking,
		phases = { startup = 0.3, active = 0.25, recovery = 0.5 },
		cooldown = 0.5,
		resourceCost = nil,
		animation = "Heavy",
		hitboxProfile = {
			shape = "Box" :: "Box",
			size = Vector3.new(4, 5, 4),
			offset = CFrame.new(0, 0, -3.5),
			lifetime = 0.2,
		},
		damageProfile = {
			baseDamage = 35,
			damageType = "Physical",
			hitstun = 0.6,
			knockback = Vector3.new(0, 8, 15),
			ragdoll = { type = "Regular", duration = 0.5 },
			guardDamage = 20,
			postureDamage = 15,
			blockstun = 0.45,
		},
		cancelRules = nil,
		comboRules = nil,
		blockProperty = { canParry = true, chipDamagePct = 0.1, guardBreak = true },
		heavy = { minChargeRatio = 0.5 },
	} :: MoveDef,

	Block = {
		id = "Block",
		kind = "Defensive" :: MoveKind,
		actionState = ActionStates.Blocking,
		held = true,
		phases = { startup = 0, active = 0, recovery = 0 },
		cooldown = 0.0,
		resourceCost = nil,
		animation = "Block",
		hitboxProfile = {
			shape = "Box" :: "Box",
			size = Vector3.new(1, 1, 1),
			offset = CFrame.identity,
			lifetime = 0,
		},
		damageProfile = {
			baseDamage = 0,
			damageType = "None",
		},
		cancelRules = {
			{ from = "Active", to = "Dodge", window = 0 },
			{ from = "Active", to = "LongDash", window = 0 },
		},
		comboRules = nil,
		blockProperty = { canParry = true, chipDamagePct = 0.0 },
	} :: MoveDef,

	Dash_Forward = {
		id = "Dash_Forward",
		kind = "Defensive" :: MoveKind,
		actionState = ActionStates.Dodging,
		phases = {
			startup = DashDefs.Variants.Forward.startup,
			active = DashDefs.Variants.Forward.duration,
			recovery = DashDefs.Recovery,
		},
		cooldown = DashDefs.Variants.Forward.cooldown,
		resourceCost = nil,
		animation = "Dodge",
		hitboxProfile = {
			shape = "Sphere" :: "Sphere",
			radius = 0,
			offset = CFrame.identity,
			lifetime = 0,
		},
		damageProfile = {
			baseDamage = 0,
			damageType = "None",
		},
		cancelRules = {
			{ from = "Active", to = "LightAttack", window = 0 },
			{ from = "Recovery", to = "LightAttack", window = 0 },
			{ from = "Recovery", to = "Block", window = 0 },
			{ from = "Recovery", to = "HeavyAttack", window = 0 },
		},
		comboRules = nil,
		blockProperty = nil,
		dash = { variant = "Forward" },
	} :: MoveDef,

	Dash_Side = {
		id = "Dash_Side",
		kind = "Defensive" :: MoveKind,
		actionState = ActionStates.Dodging,
		phases = {
			startup = DashDefs.Variants.Side.startup,
			active = DashDefs.Variants.Side.duration,
			recovery = DashDefs.Recovery,
		},
		cooldown = DashDefs.Variants.Side.cooldown,
		resourceCost = nil,
		animation = "Dodge",
		hitboxProfile = {
			shape = "Sphere" :: "Sphere",
			radius = 0,
			offset = CFrame.identity,
			lifetime = 0,
		},
		damageProfile = {
			baseDamage = 0,
			damageType = "None",
		},
		cancelRules = {
			{ from = "Active", to = "LightAttack", window = 0 },
			{ from = "Recovery", to = "LightAttack", window = 0 },
			{ from = "Recovery", to = "Block", window = 0 },
			{ from = "Recovery", to = "HeavyAttack", window = 0 },
		},
		comboRules = nil,
		blockProperty = nil,
		dash = { variant = "Side" },
	} :: MoveDef,

	Dash_Back = {
		id = "Dash_Back",
		kind = "Defensive" :: MoveKind,
		actionState = ActionStates.Dodging,
		phases = {
			startup = DashDefs.Variants.Back.startup,
			active = DashDefs.Variants.Back.duration,
			recovery = DashDefs.Recovery,
		},
		cooldown = DashDefs.Variants.Back.cooldown,
		resourceCost = nil,
		animation = "Dodge",
		hitboxProfile = {
			shape = "Sphere" :: "Sphere",
			radius = 0,
			offset = CFrame.identity,
			lifetime = 0,
		},
		damageProfile = {
			baseDamage = 0,
			damageType = "None",
		},
		cancelRules = {
			{ from = "Active", to = "LightAttack", window = 0 },
			{ from = "Recovery", to = "LightAttack", window = 0 },
			{ from = "Recovery", to = "Block", window = 0 },
			{ from = "Recovery", to = "HeavyAttack", window = 0 },
		},
		comboRules = nil,
		blockProperty = nil,
		dash = { variant = "Back" },
	} :: MoveDef,

	LongDash_Forward = {
		id = "LongDash_Forward",
		kind = "Defensive" :: MoveKind,
		actionState = ActionStates.Dodging,
		phases = {
			startup = DashDefs.Variants.LongForward.startup,
			active = DashDefs.Variants.LongForward.duration,
			recovery = DashDefs.Recovery,
		},
		cooldown = DashDefs.Variants.LongForward.cooldown,
		resourceCost = nil,
		animation = "LongDash",
		hitboxProfile = {
			shape = "Sphere" :: "Sphere",
			radius = 0,
			offset = CFrame.identity,
			lifetime = 0,
		},
		damageProfile = {
			baseDamage = 0,
			damageType = "None",
		},
		cancelRules = {
			{ from = "Active", to = "LightAttack", window = 0 },
			{ from = "Recovery", to = "LightAttack", window = 0 },
			{ from = "Recovery", to = "Block", window = 0 },
			{ from = "Recovery", to = "HeavyAttack", window = 0 },
		},
		comboRules = nil,
		blockProperty = nil,
		dash = { variant = "LongForward" },
	} :: MoveDef,

	LongDash_Side = {
		id = "LongDash_Side",
		kind = "Defensive" :: MoveKind,
		actionState = ActionStates.Dodging,
		phases = {
			startup = DashDefs.Variants.LongSide.startup,
			active = DashDefs.Variants.LongSide.duration,
			recovery = DashDefs.Recovery,
		},
		cooldown = DashDefs.Variants.LongSide.cooldown,
		resourceCost = nil,
		animation = "LongDash",
		hitboxProfile = {
			shape = "Sphere" :: "Sphere",
			radius = 0,
			offset = CFrame.identity,
			lifetime = 0,
		},
		damageProfile = {
			baseDamage = 0,
			damageType = "None",
		},
		cancelRules = {
			{ from = "Active", to = "LightAttack", window = 0 },
			{ from = "Recovery", to = "LightAttack", window = 0 },
			{ from = "Recovery", to = "Block", window = 0 },
			{ from = "Recovery", to = "HeavyAttack", window = 0 },
		},
		comboRules = nil,
		blockProperty = nil,
		dash = { variant = "LongSide" },
	} :: MoveDef,

	LongDash_Back = {
		id = "LongDash_Back",
		kind = "Defensive" :: MoveKind,
		actionState = ActionStates.Dodging,
		phases = {
			startup = DashDefs.Variants.LongBack.startup,
			active = DashDefs.Variants.LongBack.duration,
			recovery = DashDefs.Recovery,
		},
		cooldown = DashDefs.Variants.LongBack.cooldown,
		resourceCost = nil,
		animation = "LongDash",
		hitboxProfile = {
			shape = "Sphere" :: "Sphere",
			radius = 0,
			offset = CFrame.identity,
			lifetime = 0,
		},
		damageProfile = {
			baseDamage = 0,
			damageType = "None",
		},
		cancelRules = {
			{ from = "Active", to = "LightAttack", window = 0 },
			{ from = "Recovery", to = "LightAttack", window = 0 },
			{ from = "Recovery", to = "Block", window = 0 },
			{ from = "Recovery", to = "HeavyAttack", window = 0 },
		},
		comboRules = nil,
		blockProperty = nil,
		dash = { variant = "LongBack" },
	} :: MoveDef,

	Parry = {
		id = "Parry",
		kind = "Defensive" :: MoveKind,
		actionState = ActionStates.Blocking,
		held = false,
		phases = { startup = 0, active = 0.1, recovery = 0 },
		cooldown = 0.3,
		resourceCost = nil,
		animation = "Parry",
		hitboxProfile = {
			shape = "Sphere" :: "Sphere",
			radius = 0,
			offset = CFrame.identity,
			lifetime = 0,
		},
		damageProfile = {
			baseDamage = 0,
			damageType = "None",
		},
		cancelRules = nil,
		comboRules = nil,
		blockProperty = nil,
	} :: MoveDef,

	Technique1 = {
		id = "Technique1",
		kind = "Technique" :: MoveKind,
		actionState = ActionStates.UsingAbility,
		phases = { startup = 0.4, active = 0.3, recovery = 0.6 },
		cooldown = 8.0,
		resourceCost = { { type = "CursedEnergy", amount = 20 } },
		animation = "Technique1",
		hitboxProfile = {
			shape = "Sphere" :: "Sphere",
			radius = 5,
			offset = CFrame.new(0, 0, -8),
			lifetime = 0.2,
		},
		damageProfile = {
			baseDamage = 45,
			damageType = "CursedEnergy",
			hitstun = 0.8,
			knockback = Vector3.new(0, 10, 20),
			ragdoll = { type = "Regular", duration = 0.5 },
			guardDamage = 15,
			postureDamage = 12,
			blockstun = 0.5,
		},
		cancelRules = nil,
		comboRules = nil,
		blockProperty = { canParry = false, chipDamagePct = 0.2 },
	} :: MoveDef,

	Technique2 = {
		id = "Technique2",
		kind = "Technique" :: MoveKind,
		actionState = ActionStates.UsingAbility,
		phases = { startup = 0.5, active = 0.4, recovery = 0.7 },
		cooldown = 10.0,
		resourceCost = { { type = "CursedEnergy", amount = 30 } },
		animation = "Technique2",
		hitboxProfile = {
			shape = "Cylinder" :: "Cylinder",
			radius = 2,
			height = 12,
			offset = CFrame.new(0, 0, -10),
			lifetime = 0.25,
		},
		damageProfile = {
			baseDamage = 60,
			damageType = "CursedEnergy",
			hitstun = 1.0,
			knockback = Vector3.new(0, 12, 25),
			ragdoll = { type = "Regular", duration = 0.5 },
			guardDamage = 20,
			postureDamage = 18,
			blockstun = 0.5,
		},
		cancelRules = nil,
		comboRules = nil,
		blockProperty = { canParry = false, chipDamagePct = 0.25 },
	} :: MoveDef,

	Technique3 = {
		id = "Technique3",
		kind = "Technique" :: MoveKind,
		actionState = ActionStates.UsingAbility,
		phases = { startup = 0.6, active = 0.5, recovery = 0.8 },
		cooldown = 12.0,
		resourceCost = { { type = "CursedEnergy", amount = 40 } },
		animation = "Technique3",
		hitboxProfile = {
			shape = "Box" :: "Box",
			size = Vector3.new(6, 6, 12),
			offset = CFrame.new(0, 0, -10),
			lifetime = 0.3,
		},
		damageProfile = {
			baseDamage = 75,
			damageType = "CursedEnergy",
			hitstun = 1.2,
			knockback = Vector3.new(0, 15, 30),
			ragdoll = { type = "Regular", duration = 0.5 },
			guardDamage = 25,
			postureDamage = 25,
			blockstun = 0.5,
		},
		cancelRules = nil,
		comboRules = nil,
		blockProperty = { canParry = false, chipDamagePct = 0.3 },
	} :: MoveDef,

	Technique4 = {
		id = "Technique4",
		kind = "Ultimate" :: MoveKind,
		actionState = ActionStates.UsingAbility,
		phases = { startup = 1.0, active = 0.8, recovery = 1.2 },
		cooldown = 30.0,
		resourceCost = { { type = "CursedEnergy", amount = 80 } },
		animation = "Technique4",
		hitboxProfile = {
			shape = "Sphere" :: "Sphere",
			radius = 10,
			offset = CFrame.new(0, 0, -10),
			lifetime = 0.4,
		},
		damageProfile = {
			baseDamage = 120,
			damageType = "CursedEnergy",
			hitstun = 2.0,
			knockback = Vector3.new(0, 20, 40),
			ragdoll = { type = "Regular", duration = 0.5 },
			guardDamage = 40,
			postureDamage = 40,
			blockstun = 0.5,
		},
		cancelRules = nil,
		comboRules = nil,
		blockProperty = { canParry = false, chipDamagePct = 0.5, blockable = false },
	} :: MoveDef,
}

local DEFAULT_EQUIPPED: { [number]: MoveId } = {
	[1] = "Technique1",
	[2] = "Technique2",
	[3] = "Technique3",
	[4] = "Technique4",
}

function MoveRegistry.Get(id: MoveId): MoveDef?
	return Moves[id]
end

function MoveRegistry.ResolveBasic(actionName: string): MoveId?
	if actionName == "HeavyAttack" then
		return "Heavy"
	elseif actionName == "Block" then
		return "Block"
	elseif actionName == "Parry" then
		return "Parry"
	end
	return nil
end

-- A dash semantic action (Dodge, LongDash) resolves to one of its three
-- directional move defs from the input-space move intent sent with the
-- request. Defaults to the Dodge family.
function MoveRegistry.ResolveDash(moveInput: Vector2?, action: string?): MoveId
	return DashDefs.Variants[DashMath.ResolveVariant(moveInput, action)].moveId
end

function MoveRegistry.ResolveSlot(slot: number, equipped: { [number]: MoveId }?): MoveId?
	local loadout = equipped or DEFAULT_EQUIPPED
	return loadout[slot]
end

function MoveRegistry.ListByKind(kind: MoveKind): { MoveId }
	local list = {}
	for id, def in pairs(Moves) do
		if def.kind == kind then
			table.insert(list, id)
		end
	end
	return list
end

function MoveRegistry.Validate(): string?
	local validStates: { [string]: boolean } = {
		[ActionStates.Idle] = true,
		[ActionStates.Attacking] = true,
		[ActionStates.Blocking] = true,
		[ActionStates.Dodging] = true,
		[ActionStates.Casting] = true,
		[ActionStates.UsingAbility] = true,
	}

	local validShapes: { [string]: boolean } = {
		Box = true,
		Sphere = true,
		Cylinder = true,
		Sweep = true,
	}

	local validKinds: { [string]: boolean } = {
		M1 = true,
		Heavy = true,
		Defensive = true,
		Technique = true,
		Ultimate = true,
	}

	for id, def in pairs(Moves) do
		if def.id ~= id then
			return `MoveRegistry: move id mismatch at "{id}"`
		end
		if not validKinds[def.kind] then
			return `MoveRegistry: unknown kind "{def.kind}" in "{id}"`
		end
		if not validStates[def.actionState] then
			return `MoveRegistry: invalid actionState "{def.actionState}" in "{id}"`
		end
		if not def.phases or typeof(def.phases) ~= "table" then
			return `MoveRegistry: missing phases in "{id}"`
		end
		for _, phase in ipairs({ "startup", "active", "recovery" }) do
			local v = (def.phases :: any)[phase]
			if typeof(v) ~= "number" or v < 0 then
				return `MoveRegistry: phase "{phase}" must be a non-negative number in "{id}"`
			end
		end
		if not def.hitboxProfile or typeof(def.hitboxProfile) ~= "table" then
			return `MoveRegistry: missing hitboxProfile in "{id}"`
		end

		local profile = def.hitboxProfile
		if not validShapes[profile.shape] then
			return `MoveRegistry: invalid hitbox shape "{profile.shape}" in "{id}"`
		end
		if typeof(profile.offset) ~= "CFrame" then
			return `MoveRegistry: hitbox offset must be a CFrame in "{id}"`
		end
		if profile.lifetime ~= nil and (typeof(profile.lifetime) ~= "number" or profile.lifetime < 0) then
			return `MoveRegistry: invalid lifetime in "{id}"`
		end
		if profile.shape == "Box" or profile.shape == "Sweep" then
			if typeof(profile.size) ~= "Vector3" then
				return `MoveRegistry: {profile.shape} hitbox requires a Vector3 size in "{id}"`
			end
			if profile.size.X < 0 or profile.size.Y < 0 or profile.size.Z < 0 then
				return `MoveRegistry: {profile.shape} hitbox size must be non-negative in "{id}"`
			end
		elseif profile.shape == "Sphere" then
			if typeof(profile.radius) ~= "number" or profile.radius < 0 then
				return `MoveRegistry: Sphere hitbox requires a non-negative radius in "{id}"`
			end
		elseif profile.shape == "Cylinder" then
			if typeof(profile.radius) ~= "number" or profile.radius < 0 then
				return `MoveRegistry: Cylinder hitbox requires a non-negative radius in "{id}"`
			end
			if typeof(profile.height) ~= "number" or profile.height < 0 then
				return `MoveRegistry: Cylinder hitbox requires a non-negative height in "{id}"`
			end
		end

		if not def.damageProfile or typeof(def.damageProfile) ~= "table" then
			return `MoveRegistry: missing damageProfile in "{id}"`
		end
		local damageProfile = def.damageProfile
		if
			typeof(damageProfile.baseDamage) ~= "number"
			or damageProfile.baseDamage ~= damageProfile.baseDamage
			or damageProfile.baseDamage < 0
		then
			return `MoveRegistry: baseDamage must be a finite non-negative number in "{id}"`
		end
		if typeof(damageProfile.damageType) ~= "string" or #damageProfile.damageType == 0 then
			return `MoveRegistry: damageProfile.damageType must be a non-empty string in "{id}"`
		end
		if
			damageProfile.blockstun ~= nil
			and (typeof(damageProfile.blockstun) ~= "number" or damageProfile.blockstun < 0)
		then
			return `MoveRegistry: damageProfile.blockstun must be a non-negative number in "{id}"`
		end

		if typeof(def.animation) ~= "string" or #def.animation == 0 then
			return `MoveRegistry: missing or invalid animation in "{id}"`
		end
		if not AnimationDefs.Get(def.animation) then
			return `MoveRegistry: animation "{def.animation}" in "{id}" is not defined in AnimationDefs`
		end

		if def.cooldown and (typeof(def.cooldown) ~= "number" or def.cooldown < 0) then
			return `MoveRegistry: invalid cooldown in "{id}"`
		end

		if def.m1 then
			local spec = def.m1
			if typeof(spec.whiffRecovery) ~= "number" or spec.whiffRecovery < 0 then
				return `MoveRegistry: m1.whiffRecovery must be a non-negative number in "{id}"`
			end
			if spec.chainDelay ~= nil and (typeof(spec.chainDelay) ~= "number" or spec.chainDelay < 0) then
				return `MoveRegistry: m1.chainDelay must be a non-negative number when provided in "{id}"`
			end
			if spec.stepSpeed and (typeof(spec.stepSpeed) ~= "number" or spec.stepSpeed < 0) then
				return `MoveRegistry: invalid m1.stepSpeed in "{id}"`
			end
			if spec.stepDuration and (typeof(spec.stepDuration) ~= "number" or spec.stepDuration < 0) then
				return `MoveRegistry: invalid m1.stepDuration in "{id}"`
			end
			if spec.pullSpeed and (typeof(spec.pullSpeed) ~= "number" or spec.pullSpeed < 0) then
				return `MoveRegistry: invalid m1.pullSpeed in "{id}"`
			end
			if spec.pullDuration and (typeof(spec.pullDuration) ~= "number" or spec.pullDuration < 0) then
				return `MoveRegistry: invalid m1.pullDuration in "{id}"`
			end
			if spec.pullMinDistance and (typeof(spec.pullMinDistance) ~= "number" or spec.pullMinDistance < 0) then
				return `MoveRegistry: invalid m1.pullMinDistance in "{id}"`
			end
			if spec.comboLockout and (typeof(spec.comboLockout) ~= "number" or spec.comboLockout < 0) then
				return `MoveRegistry: invalid m1.comboLockout in "{id}"`
			end
		end

		if def.blockProperty then
			if def.blockProperty.blockable ~= nil and typeof(def.blockProperty.blockable) ~= "boolean" then
				return `MoveRegistry: blockProperty.blockable must be a boolean in "{id}"`
			end
			if def.blockProperty.guardBreak ~= nil and typeof(def.blockProperty.guardBreak) ~= "boolean" then
				return `MoveRegistry: blockProperty.guardBreak must be a boolean in "{id}"`
			end
		end

		if def.heavy then
			local spec = def.heavy
			if typeof(spec.minChargeRatio) ~= "number" or spec.minChargeRatio < 0 or spec.minChargeRatio > 1 then
				return `MoveRegistry: heavy.minChargeRatio must be a number in [0, 1] in "{id}"`
			end
		end

		if def.dash then
			local variant = DashDefs.Variants[def.dash.variant]
			if not variant then
				return `MoveRegistry: unknown dash variant "{def.dash.variant}" in "{id}"`
			end
			if variant.moveId ~= id then
				return `MoveRegistry: dash variant "{def.dash.variant}" moveId mismatch in "{id}"`
			end
			if math.abs(def.phases.active - variant.duration) > 1e-4 then
				return `MoveRegistry: dash active phase must equal variant duration in "{id}"`
			end
			if math.abs(def.phases.startup - variant.startup) > 1e-4 then
				return `MoveRegistry: dash startup phase must equal variant startup in "{id}"`
			end
			if variant.invulnWindow > variant.duration then
				return `MoveRegistry: dash invulnWindow exceeds duration for "{id}"`
			end
		end

		if def.cancelRules then
			for _, rule in ipairs(def.cancelRules) do
				local validPhases: { [string]: boolean } = { Startup = true, Active = true, Recovery = true }
				if not validPhases[rule.from] then
					return `MoveRegistry: cancelRule.from "{rule.from}" in "{id}" is not a valid phase`
				end
				if typeof(rule.to) ~= "string" or #rule.to == 0 then
					return `MoveRegistry: cancelRule.to must be a non-empty string in "{id}"`
				end
				if not ActionDefs.Actions[rule.to] then
					return `MoveRegistry: cancelRule.to "{rule.to}" in "{id}" is not a known semantic action`
				end
				if typeof(rule.window) ~= "number" or rule.window < 0 or rule.window ~= rule.window then
					return `MoveRegistry: cancelRule.window must be a non-negative number in "{id}"`
				end
				if rule.requiresHit ~= nil and typeof(rule.requiresHit) ~= "boolean" then
					return `MoveRegistry: cancelRule.requiresHit must be a boolean in "{id}"`
				end
				if rule.minDelay ~= nil and (typeof(rule.minDelay) ~= "number" or rule.minDelay < 0) then
					return `MoveRegistry: cancelRule.minDelay must be a non-negative number in "{id}"`
				end
			end
		end

		if def.comboRules then
			for _, rule in ipairs(def.comboRules) do
				if typeof(rule.input) ~= "string" or #rule.input == 0 then
					return `MoveRegistry: comboRule.input must be a non-empty string in "{id}"`
				end
				if not ActionDefs.Actions[rule.input] then
					return `MoveRegistry: comboRule.input "{rule.input}" in "{id}" is not a known semantic action`
				end
				if typeof(rule.count) ~= "number" or rule.count < 1 or rule.count % 1 ~= 0 then
					return `MoveRegistry: comboRule.count must be a positive integer in "{id}"`
				end
				if typeof(rule.into) ~= "string" or #rule.into == 0 then
					return `MoveRegistry: comboRule.into must be a non-empty string in "{id}"`
				end
				if not Moves[rule.into] then
					return `MoveRegistry: comboRule.into "{rule.into}" in "{id}" is not a known move`
				end
			end
		end
	end

	return nil
end

local function deepFreeze(t: any)
	table.freeze(t)
	for _, v in pairs(t) do
		if typeof(v) == "table" then
			deepFreeze(v)
		end
	end
end

deepFreeze(Moves)
deepFreeze(DEFAULT_EQUIPPED)

MoveRegistry.Moves = Moves
MoveRegistry.DEFAULT_EQUIPPED = DEFAULT_EQUIPPED
MoveRegistry.M1_CHAIN_LENGTH = M1_CHAIN_LENGTH

return MoveRegistry
