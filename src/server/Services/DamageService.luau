--!strict

local DamageService = {}
DamageService.Name = "DamageService"
DamageService.Dependencies = { "CombatantService", "HealthService", "StateService", "StatService", "RagdollService" }

local Loader = require(game.ReplicatedStorage.Shared.Framework.Loader)
local Log = require(game.ReplicatedStorage.Shared.Framework.Log)
local Guard = require(game.ReplicatedStorage.Shared.Framework.Guard)
local Sanity = require(game.ReplicatedStorage.Shared.Framework.Sanity)
local ActionStates = require(game.ReplicatedStorage.Shared.State.ActionStates)
local CombatTypes = require(game.ReplicatedStorage.Shared.Combat.Types)
local CombatPolicy = require(game.ReplicatedStorage.Shared.Combat.CombatPolicy)
local DefenseDefs = require(game.ReplicatedStorage.Shared.Combat.DefenseDefs)
local DefenseMath = require(game.ReplicatedStorage.Shared.Combat.DefenseMath)

export type Combatant = CombatTypes.Combatant
export type DamageReport = CombatTypes.DamageReport
export type DamageOutcome = CombatTypes.DamageOutcome

local CombatantService: any
local HealthService: any
local StateService: any
local StatService: any
local RagdollService: any

local POSTURE_BREAK_STUN = DefenseDefs.PostureBreakStunSeconds

local function getAllocated(combatant: Combatant): { [string]: number }
	if not combatant.player then
		return { Body = 0, InnateTechnique = 0, Endurance = 0, BindingVows = 0 }
	end

	return StatService:GetAllocatedPoints(combatant.player)
end

local function computeDamageMultiplier(combatant: Combatant): number
	local allocated = getAllocated(combatant)
	local body = allocated.Body or 0
	local innate = allocated.InnateTechnique or 0
	return 1 + 0.03 * body + 0.04 * innate
end

local function computeDefenseMultiplier(combatant: Combatant): number
	local allocated = getAllocated(combatant)
	local body = allocated.Body or 0
	local endurance = allocated.Endurance or 0
	return 1 / (1 + 0.02 * endurance + 0.01 * body)
end

local function postureBreak(target: Combatant)
	StateService:ApplyStatusTo(target, "Stunned", { duration = POSTURE_BREAK_STUN, source = "postureBreak" })
	HealthService:ResetPosture(target)
end

function DamageService:CanDamage(attacker: Combatant, target: Combatant): (boolean, DamageOutcome?)
	if attacker.id == target.id then
		return false, "Invalid"
	end
	if not CombatantService:IsAlive(attacker) then
		return false, "Invalid"
	end
	if not CombatantService:IsAlive(target) then
		return false, "TargetDead"
	end
	return CombatPolicy.CanHarm(attacker, target)
end

function DamageService:Apply(request: {
	attacker: Combatant,
	target: Combatant,
	baseDamage: number,
	damageType: string,
	hitstun: number?,
	knockback: Vector3?,
	ragdoll: CombatTypes.RagdollSpec?,
	guardDamage: number?,
	postureDamage: number?,
	chipDamagePct: number?,
	canParry: boolean?,
	blockable: boolean?,
	guardBreak: boolean?,
	blockstun: number?,
}): DamageReport
	local attacker = request.attacker
	local target = request.target
	local baseDamage = Guard.Number(request.baseDamage)
	if baseDamage < 0 then
		error("DamageService: baseDamage cannot be negative")
	end

	-- Every optional numeric field is validated here at the public mutation
	-- boundary, not downstream: NaN/inf/negative values must never reach
	-- health, posture, status, or ragdoll writes.
	Guard.String(request.damageType)
	local function optionalNonNegative(v: number?, field: string): number?
		if v == nil then
			return nil
		end
		local n = Guard.Number(v)
		if n < 0 then
			error(`DamageService: {field} cannot be negative`)
		end
		return n
	end
	local hitstun = optionalNonNegative(request.hitstun, "hitstun")
	local guardDamage = optionalNonNegative(request.guardDamage, "guardDamage")
	local postureDamage = optionalNonNegative(request.postureDamage, "postureDamage")
	local blockstun = optionalNonNegative(request.blockstun, "blockstun")
	local chipDamagePct: number? = nil
	if request.chipDamagePct ~= nil then
		local n = Guard.Number(request.chipDamagePct)
		if n < 0 or n > 1 then
			error("DamageService: chipDamagePct must be within [0, 1]")
		end
		chipDamagePct = n
	end
	if request.knockback ~= nil then
		Sanity.FiniteVector3(request.knockback)
	end

	local canDamage, reason = self:CanDamage(attacker, target)
	if not canDamage then
		Log.Debug(
			"DamageService",
			"apply",
			{ attacker = attacker.id, target = target.id, outcome = reason, damage = 0 }
		)
		return {
			outcome = reason :: DamageOutcome,
			damage = 0,
			healthRemaining = HealthService:GetHealth(target),
			killed = false,
			attacker = attacker,
			target = target,
		} :: DamageReport
	end

	if StateService:HasStatusOf(target, "Invulnerable") then
		Log.Debug(
			"DamageService",
			"apply",
			{ attacker = attacker.id, target = target.id, outcome = "Invulnerable", damage = 0 }
		)
		return {
			outcome = "Invulnerable",
			damage = 0,
			healthRemaining = HealthService:GetHealth(target),
			killed = false,
			attacker = attacker,
			target = target,
		} :: DamageReport
	end

	-- Directional defense: the guarding cone is measured from the defender's
	-- root facing toward the attacker's root position. Missing roots (dummies,
	-- despawned characters) are treated as frontal.
	local frontal = true
	if attacker.root and target.root then
		frontal = DefenseMath.IsFrontal(target.root.CFrame, attacker.root.Position, DefenseDefs.BlockConeDeg)
	end

	local parrying = StateService:HasStatusOf(target, "Parrying")
	local failedParry = parrying and (request.canParry == false or not frontal)

	if parrying and not failedParry then
		StateService:ApplyStatusTo(
			attacker,
			"Stunned",
			{ duration = DefenseDefs.ParryStunSeconds, source = "parry:" .. target.id }
		)
		Log.Debug(
			"DamageService",
			"apply",
			{ attacker = attacker.id, target = target.id, outcome = "Parried", damage = 0 }
		)
		return {
			outcome = "Parried",
			damage = 0,
			healthRemaining = HealthService:GetHealth(target),
			killed = false,
			attacker = attacker,
			target = target,
		} :: DamageReport
	end

	local rear = not frontal
	if StateService:GetActionStateOf(target) == ActionStates.Blocking and not failedParry then
		if not frontal then
			-- Rear hits bypass the guard: the block is broken and the hit lands.
			StateService:ForceIdle(target, "rearHit")
		elseif request.blockable ~= false then
			if request.guardBreak then
				postureBreak(target)
				Log.Debug(
					"DamageService",
					"apply",
					{ attacker = attacker.id, target = target.id, outcome = "GuardBroken", damage = 0 }
				)
				return {
					outcome = "GuardBroken",
					damage = 0,
					healthRemaining = HealthService:GetHealth(target),
					killed = false,
					attacker = attacker,
					target = target,
				} :: DamageReport
			end

			HealthService:DamagePosture(target, guardDamage or 0)

			local chipPct = math.clamp(chipDamagePct or 0, 0, 1)
			local chip = math.floor(baseDamage * chipPct)
			local healthRemaining = HealthService:GetHealth(target)
			local killed = false
			if chip > 0 then
				healthRemaining, killed = HealthService:TakeDamage(target, chip, attacker.id)
			end

			if HealthService:GetPosture(target) == 0 then
				postureBreak(target)
				Log.Debug(
					"DamageService",
					"apply",
					{ attacker = attacker.id, target = target.id, outcome = "GuardBroken", damage = chip }
				)
				return {
					outcome = "GuardBroken",
					damage = chip,
					healthRemaining = healthRemaining,
					killed = killed,
					attacker = attacker,
					target = target,
				} :: DamageReport
			end

			local blockstunSeconds = blockstun or 0
			if blockstunSeconds > 0 then
				StateService:ApplyStatusTo(target, "Blockstun", { duration = blockstunSeconds, source = attacker.id })
			end

			Log.Debug(
				"DamageService",
				"apply",
				{ attacker = attacker.id, target = target.id, outcome = "Blocked", damage = chip }
			)
			return {
				outcome = "Blocked",
				damage = chip,
				healthRemaining = healthRemaining,
				killed = killed,
				attacker = attacker,
				target = target,
			} :: DamageReport
		end
	end

	local damageMult = computeDamageMultiplier(attacker)
	local defenseMult = computeDefenseMultiplier(target)
	local finalDamage = math.max(0, baseDamage * damageMult * defenseMult)

	HealthService:DamagePosture(target, postureDamage or 0)

	local newHealth, killed = HealthService:TakeDamage(target, finalDamage, attacker.id)

	if hitstun and hitstun > 0 then
		StateService:ApplyStatusTo(target, "Stunned", { duration = hitstun, source = attacker.id })
	end

	if (request.ragdoll or request.knockback) and attacker.root and target.root then
		local force = nil
		if request.knockback then
			local k = request.knockback
			local worldKb = attacker.root.CFrame:VectorToWorldSpace(Vector3.new(k.X, k.Y, -k.Z))
			force = { mode = (request.ragdoll and request.ragdoll.forceMode) or "Velocity", vector = worldKb }
		end
		local ragdollSpec: CombatTypes.RagdollSpec = request.ragdoll or { type = "Regular", duration = 0.5 }
		RagdollService:Request(target, {
			ragdollType = ragdollSpec.type,
			duration = ragdollSpec.duration,
			force = force,
			jointMask = ragdollSpec.jointMask,
			source = attacker.id,
		})
	end

	if HealthService:GetPosture(target) == 0 then
		postureBreak(target)
	end

	Log.Debug(
		"DamageService",
		"apply",
		{ attacker = attacker.id, target = target.id, outcome = "Hit", damage = finalDamage, killed = killed }
	)
	return {
		outcome = "Hit",
		damage = finalDamage,
		healthRemaining = newHealth,
		killed = killed,
		rear = rear,
		attacker = attacker,
		target = target,
	} :: DamageReport
end

function DamageService:OnInit()
	CombatantService = Loader.GetService("CombatantService") :: any
	HealthService = Loader.GetService("HealthService") :: any
	StateService = Loader.GetService("StateService") :: any
	StatService = Loader.GetService("StatService") :: any
	RagdollService = Loader.GetService("RagdollService") :: any
end

return DamageService
