--!strict

local CombatantModule = require(script.Parent.Combatant)
local TaskQueue = require(game.ReplicatedStorage.Shared.Framework.TaskQueue)

export type Combatant = CombatantModule.Combatant

-- Gameplay-clock scheduling surface injected into ActionRunner via
-- SetTimeProvider. Implemented by the server Scheduler and backed by
-- TimeService:GetMonotonic() — the same domain every other gameplay
-- deadline uses (docs/TIME_POLICY.md). Schedule returns an opaque
-- generation handle.
export type GameplayTimeProvider = {
	Now: (self: GameplayTimeProvider) -> number,
	Schedule: (self: GameplayTimeProvider, id: string, delay: number, callback: () -> ()) -> TaskQueue.Handle?,
	Unschedule: (self: GameplayTimeProvider, id: string) -> boolean,
}

export type ActionPhase = "Startup" | "Active" | "Recovery" | "Completed"

export type ActionCancellationReason =
	"completed"
	| "interrupted"
	| "cancelled"
	| "feinted"
	| "parried"
	| "died"
	| "resourceFailed"
	| "stateChanged"

export type ResourceCost = { type: string, amount: number }

export type ActiveAction = {
	actionId: string,
	actionName: string,
	startTime: number,
	phase: ActionPhase,
	cancellationToken: number,
	cleanup: any,
	hitTargets: { [string]: boolean },
	result: any?,
}

export type ActiveMove = {
	moveId: MoveId,
	def: MoveDef,
	startTime: number,
	phase: MoveState,
	token: number,
}

export type HitRequest = { attacker: Combatant, target: Combatant, part: BasePart? }
export type HitResult = { hit: boolean, target: Combatant, damage: DamageResult? }

export type DamageRequest = { attacker: Combatant, target: Combatant, amount: number, type: string }
export type DamageResult = { target: Combatant, amount: number, killed: boolean }

export type CombatEvent =
	{ kind: "Hit", request: HitRequest, result: HitResult }
	| { kind: "Damage", request: DamageRequest, result: DamageResult }
	| { kind: "ActionStarted", combatant: Combatant, action: ActiveAction }
	| { kind: "ActionPhaseChanged", combatant: Combatant, action: ActiveAction, phase: ActionPhase }
	| { kind: "ActionEnded", combatant: Combatant, action: ActiveAction, reason: ActionCancellationReason }

export type StatusPolicy = {
	canStack: boolean,
	refreshDuration: boolean,
	strongestWins: boolean,
	magnitudesMultiply: boolean,
	maxStackCount: number,
	deathRemoves: boolean,
	dispellable: boolean,
	visible: boolean,
	interruptsAction: boolean,
}

export type StatusEffectDef = {
	blocksActions: boolean,
	blocksMovement: boolean,
	hasMagnitude: boolean,
	forcesIdle: boolean,
	policy: StatusPolicy,
}

export type StatusConfig = {
	duration: number?,
	source: string,
	magnitude: number?,
}

export type MoveKind = "M1" | "Heavy" | "Defensive" | "Technique" | "Ultimate"
export type MoveId = string
export type MoveState = "Startup" | "Active" | "Recovery" | "Completed"

export type HitboxShape = "Box" | "Sphere" | "Cylinder" | "Sweep"

export type BaseHitbox = {
	offset: CFrame,
	lifetime: number?,
}

export type BoxHitbox = BaseHitbox & {
	shape: "Box",
	size: Vector3,
}

export type SphereHitbox = BaseHitbox & {
	shape: "Sphere",
	radius: number,
}

export type CylinderHitbox = BaseHitbox & {
	shape: "Cylinder",
	radius: number,
	height: number,
}

export type SweepHitbox = BaseHitbox & {
	shape: "Sweep",
	size: Vector3,
}

export type HitboxProfile = BoxHitbox | SphereHitbox | CylinderHitbox | SweepHitbox

export type RagdollSpec = {
	type: "Regular" | "True" | "Partial",
	duration: number,
	forceMode: "Velocity" | "Impulse"?,
	jointMask: { [string]: boolean }?,
}

export type DamageProfile = {
	baseDamage: number,
	damageType: string,
	hitstun: number?,
	knockback: Vector3?,
	ragdoll: RagdollSpec?,
	guardDamage: number?,
	postureDamage: number?,
	blockstun: number?,
}

export type CancelRule = { from: string, to: string, window: number, requiresHit: boolean?, minDelay: number? }
export type ComboRule = { input: string, count: number, into: MoveId }

export type M1Spec = {
	whiffRecovery: number,
	chainDelay: number?,
	stepSpeed: number?,
	stepDuration: number?,
	pullSpeed: number?,
	pullDuration: number?,
	pullMinDistance: number?,
	comboLockout: number?,
}

export type HeavySpec = {
	minChargeRatio: number,
}

export type MoveDef = {
	id: MoveId,
	kind: MoveKind,
	actionState: string,
	held: boolean?,
	phases: { startup: number, active: number, recovery: number },
	cooldown: number?,
	resourceCost: { ResourceCost }?,
	animation: string,
	hitboxProfile: HitboxProfile,
	damageProfile: DamageProfile,
	cancelRules: { CancelRule }?,
	comboRules: { ComboRule }?,
	blockProperty: { canParry: boolean, chipDamagePct: number, blockable: boolean?, guardBreak: boolean? }?,
	m1: M1Spec?,
	heavy: HeavySpec?,
	dash: { variant: string }?,
}

export type MoveRequest = { moveId: MoveId, direction: Vector3?, holdRatio: number? }

export type DamageOutcome =
	"Hit"
	| "Blocked"
	| "GuardBroken"
	| "Parried"
	| "Invulnerable"
	| "Missed"
	| "Friendly"
	| "TargetDead"
	| "Invalid"

export type DamageReport = {
	outcome: DamageOutcome,
	damage: number,
	healthRemaining: number,
	killed: boolean,
	rear: boolean?,
	attacker: Combatant,
	target: Combatant,
}

return {}
