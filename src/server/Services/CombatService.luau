--!strict

local CombatService = {}
CombatService.Name = "CombatService"
CombatService.Dependencies = {
	"StateService",
	"CombatantService",
	"CooldownService",
	"HitboxService",
	"DamageService",
	"ResourceService",
	"MovementService",
	"DashService",
	"Scheduler",
	"AnimationService",
}

local Signal = require(game.ReplicatedStorage.Packages.Signal)
local Loader = require(game.ReplicatedStorage.Shared.Framework.Loader)
local Log = require(game.ReplicatedStorage.Shared.Framework.Log)
local ActionStates = require(game.ReplicatedStorage.Shared.State.ActionStates)
local ActionRunner = require(game.ReplicatedStorage.Shared.Combat.ActionRunner)
local MoveRegistry = require(game.ReplicatedStorage.Shared.Combat.MoveRegistry)
local CombatTypes = require(game.ReplicatedStorage.Shared.Combat.Types)
local DefenseDefs = require(game.ReplicatedStorage.Shared.Combat.DefenseDefs)
local DashDefs = require(game.ReplicatedStorage.Shared.Movement.DashDefs)
local CombatantModule = require(game.ReplicatedStorage.Shared.Combat.Combatant)

export type Combatant = CombatantModule.Combatant
export type ActiveMove = CombatTypes.ActiveMove

local StateService: any
local CombatantService: any
local CooldownService: any
local HitboxService: any
local DamageService: any
local ResourceService: any
local MovementService: any
local DashService: any
local Scheduler: any
local AnimationService: any

CombatService.MoveStarted = Signal.new()
CombatService.MovePhaseChanged = Signal.new()
CombatService.MoveEnded = Signal.new()
CombatService.HitDetected = Signal.new()

local function resolveDirection(combatant: Combatant, direction: Vector3?, def: any): Vector3?
	if not combatant.root then
		return nil
	end

	local real = combatant.root.CFrame.LookVector
	if not direction then
		return real
	end

	if def.dash then
		-- Dashes accept any planar direction: backdashing is intentional and
		-- keeps the character facing forward (camera-relative dodging).
		direction = Vector3.new(direction.X, 0, direction.Z)
		if direction.Magnitude == 0 then
			return real
		end
		return direction.Unit
	end

	if real:Dot(direction) < 0 then
		return real
	end

	return direction
end

function CombatService:Execute(
	combatant: Combatant,
	def: any,
	opts: { direction: Vector3?, holdRatio: number?, reservation: any, requestSeq: number? }
): (boolean, string?)
	local reservation = opts and opts.reservation
	if reservation == nil then
		return false, "noReservation"
	end

	-- Commit boundary: the reservation may have been prepared an arbitrary
	-- time ago — the combatant must still be the current live object and the
	-- reservation must have been issued for this combatant before its spend
	-- is taken.
	if not CombatantService:IsCurrent(combatant) or not CombatantService:IsAlive(combatant) then
		reservation:Rollback()
		Log.Debug("CombatService", "execute denied", { combatant = combatant.id, reason = "stale", moveId = def.id })
		return false, "stale"
	end
	if not reservation:IsFor(combatant) then
		reservation:Rollback()
		Log.Debug(
			"CombatService",
			"execute denied",
			{ combatant = combatant.id, reason = "reservationMismatch", moveId = def.id }
		)
		return false, "reservationMismatch"
	end

	-- Commit first: the reservation is validated at the spend boundary and no
	-- public state/action signal is published before the cost is confirmed.
	-- A failure at any later step rolls back every effect produced so far.
	local committed, commitReason = reservation:Commit()
	if not committed then
		Log.Debug(
			"CombatService",
			"execute denied",
			{ combatant = combatant.id, reason = commitReason or "resource", moveId = def.id }
		)
		return false, commitReason or "resource"
	end

	local direction = resolveDirection(combatant, opts.direction, def)
	local holdRatio = 1
	if opts.holdRatio ~= nil then
		holdRatio = math.clamp(opts.holdRatio, 0, 1)
	end
	local hitboxHandle: any = nil
	local hitThisMove = false
	local published = false
	local statusHandle: number? = nil
	local impulseIds: { string } = {}
	-- Whether this call's state transition landed. Hitbox cancellation is
	-- gated on it: before the transition a previous move's window may still
	-- be live and must not be cancelled by this call's rollback.
	local transitioned = false

	local function removeStatusIfAny()
		if statusHandle then
			StateService:RemoveStatus(statusHandle)
			statusHandle = nil
		end
	end

	local function finishMove(finishReason: string)
		if hitboxHandle then
			hitboxHandle:Cancel()
			hitboxHandle = nil
		else
			-- During the synchronous first query the handle has not been
			-- assigned back yet; cancel through the attacker's registry so a
			-- parry/stun/death inside a hit callback still kills the window.
			HitboxService:CancelActive(combatant)
		end
		if finishReason ~= "completed" then
			for _, id in ipairs(impulseIds) do
				MovementService:CancelImpulse(id)
			end
		end
		impulseIds = {}
		if def.dash then
			DashService:End(combatant, finishReason)
		end
		removeStatusIfAny()
		StateService:TryTransition(combatant, ActionStates.Idle)
		AnimationService:StopAll(combatant)
		-- Never announce the end of a move that was never announced: a failure
		-- or cancel during synchronous entry must not emit MoveEnded for a
		-- move whose MoveStarted was never published.
		if published then
			CombatService.MoveEnded:Fire(combatant, def.id, finishReason, hitThisMove)
		end
	end

	local function getM1Root(): BasePart?
		return combatant.root
	end

	local function applyM1ForwardStep()
		if not def.m1 or not def.m1.stepSpeed then
			return
		end
		local root = getM1Root()
		if not root then
			return
		end
		local flat = root.CFrame.LookVector
		flat = Vector3.new(flat.X, 0, flat.Z)
		if flat.Magnitude == 0 then
			return
		end
		local id = MovementService:ApplyImpulse(combatant, flat.Unit, def.m1.stepSpeed, def.m1.stepDuration)
		if id then
			table.insert(impulseIds, id)
		end
	end

	local function applyPullToward(target: any)
		if not def.m1 or not def.m1.pullSpeed then
			return
		end
		local attacker = getM1Root()
		local targetRoot = target.root
		if not attacker or not targetRoot then
			return
		end
		local toTarget = targetRoot.Position - attacker.Position
		local horizontal = Vector3.new(toTarget.X, 0, toTarget.Z)
		local distance = horizontal.Magnitude
		if distance < (def.m1.pullMinDistance or 0) then
			return
		end
		local id = MovementService:ApplyImpulse(combatant, horizontal.Unit, def.m1.pullSpeed, def.m1.pullDuration)
		if id then
			table.insert(impulseIds, id)
		end
	end

	local function onEnterActive(_active: ActiveMove)
		-- The finisher lockout starts at Active entry, not move end — first
		-- thing, so a later failure in this callback still leaves it armed.
		if def.m1 and def.m1.comboLockout then
			CooldownService:Start(combatant, "M1Combo", def.m1.comboLockout)
		end
		CombatService.MovePhaseChanged:Fire(combatant, def.id, "Active")
		applyM1ForwardStep()

		if def.dash then
			-- Player dashes are client-driven (predicted LinearVelocity);
			-- DashService authorizes the session, applies the authored
			-- invulnerability window, and bounds server-side displacement.
			-- requestSeq ties the session back to the client's predicted dash
			-- so an early end stops the matching local actuator.
			DashService:Begin(combatant, def, direction, opts.requestSeq)
			local variant = DashDefs.Variants[def.dash.variant]
			if variant and variant.invulnWindow > 0 then
				statusHandle = StateService:ApplyStatusTo(
					combatant,
					"Invulnerable",
					{ duration = variant.invulnWindow, source = def.id }
				)
			end
			return
		end

		if def.id == "Parry" then
			-- Active == 0 is a valid authored phase but not a valid status
			-- duration (statuses: nil = indefinite, 0 = error); the move's
			-- statusHandle cleanup removes it when the move ends.
			statusHandle = StateService:ApplyStatusTo(
				combatant,
				"Parrying",
				{ duration = if def.phases.active > 0 then def.phases.active else nil, source = "Parry" }
			)
			return
		end

		if def.id == "Block" then
			statusHandle = StateService:ApplyStatusTo(
				combatant,
				"Guarding",
				{ source = "Block", magnitude = DefenseDefs.GuardingSpeedMultiplier }
			)
		end

		if def.m1 then
			statusHandle = StateService:ApplyStatusTo(combatant, "M1Slowed", { source = def.id, magnitude = 0.5 })
		end

		if def.held then
			return
		end

		local profile = def.hitboxProfile
		local windowDuration = math.min(def.phases.active, profile.lifetime or def.phases.active)

		hitboxHandle = HitboxService:StartWindow(combatant, profile, {
			duration = windowDuration,
			onHit = function(target: any, _hitPart: BasePart)
				local underCharged = def.heavy ~= nil and holdRatio < def.heavy.minChargeRatio
				local report = DamageService:Apply({
					attacker = combatant,
					target = target,
					baseDamage = def.damageProfile.baseDamage * holdRatio,
					damageType = def.damageProfile.damageType,
					hitstun = if underCharged
						then (def.damageProfile.hitstun or 0) * holdRatio
						else def.damageProfile.hitstun,
					knockback = if underCharged then nil else def.damageProfile.knockback,
					ragdoll = if underCharged then nil else def.damageProfile.ragdoll,
					guardDamage = def.damageProfile.guardDamage,
					postureDamage = def.damageProfile.postureDamage,
					chipDamagePct = def.blockProperty and def.blockProperty.chipDamagePct or 0,
					canParry = if def.blockProperty then def.blockProperty.canParry else true,
					blockable = if def.blockProperty then def.blockProperty.blockable else nil,
					guardBreak = if def.blockProperty
							and def.blockProperty.guardBreak == true
							and (not def.heavy or holdRatio >= 1)
						then true
						else nil,
					blockstun = def.damageProfile.blockstun,
				})
				if report.outcome == "Hit" and not hitThisMove then
					hitThisMove = true
					ActionRunner.SetHit(combatant, true)
					applyPullToward(target)
				end
				CombatService.HitDetected:Fire(combatant, def.id, { target }, report.outcome)
			end,
			canHitTarget = function(target: any): boolean
				local ok, _ = DamageService:CanDamage(combatant, target)
				return ok
			end,
		})
	end

	local function onEnterRecovery(_active: ActiveMove)
		CombatService.MovePhaseChanged:Fire(combatant, def.id, "Recovery")
		if hitboxHandle then
			hitboxHandle:Cancel()
			hitboxHandle = nil
		end
	end

	local function getRecoveryDuration(_active: ActiveMove, didHit: boolean): number
		if def.m1 then
			return if didHit then def.phases.recovery else def.m1.whiffRecovery
		end
		return def.phases.recovery
	end

	local function onComplete(_active: ActiveMove, _reason: string, _didHit: boolean?)
		finishMove("completed")
	end

	local function onCancel(_active: ActiveMove, cancelReason: string, _didHit: boolean?)
		finishMove(cancelReason)
	end

	-- Undo every effect this call produced since the commit. Fields cleared by
	-- finishMove (hitboxHandle, statusHandle, impulseIds) make the cleanup
	-- idempotent after a runner-side cancel already ran it.
	local function rollback(reason: string)
		ResourceService:RestoreCosts(combatant, def.resourceCost, "executeFailed")
		CooldownService:Clear(combatant, def.id)
		removeStatusIfAny()
		for _, id in ipairs(impulseIds) do
			MovementService:CancelImpulse(id)
		end
		impulseIds = {}
		if transitioned then
			-- Only this call's window may be cancelled here; before the
			-- transition a previous move's hitbox can still be live.
			if hitboxHandle then
				hitboxHandle:Cancel()
				hitboxHandle = nil
			else
				HitboxService:CancelActive(combatant)
			end
		end
		if StateService:GetActionStateOf(combatant) == def.actionState then
			StateService:ForceIdle(combatant, "executeFailed")
		end
		Log.Debug("CombatService", "execute denied", { combatant = combatant.id, reason = reason, moveId = def.id })
	end

	local failReason = "runnerFailed"
	-- The whole post-commit setup runs guarded: a raise must land on the same
	-- deterministic rollback as an orderly runner failure, never on a
	-- half-committed move.
	local okRun, started = pcall(function(): boolean
		if not StateService:TryTransition(combatant, def.actionState) then
			failReason = "transition"
			return false
		end
		transitioned = true
		if def.cooldown and def.cooldown > 0 then
			CooldownService:Start(combatant, def.id, def.cooldown)
		end
		return ActionRunner.Start(combatant, def, {
			onEnterActive = onEnterActive,
			onEnterRecovery = onEnterRecovery,
			onComplete = onComplete,
			onCancel = onCancel,
			getRecoveryDuration = getRecoveryDuration,
		})
	end)

	if not okRun then
		-- A raise mid-setup can leave a half-registered runner move behind;
		-- cancel it (no-op if none) so the runner and this rollback agree.
		pcall(ActionRunner.Cancel, combatant, "executeFailed")
		rollback("runnerError")
		Log.Warn("CombatService", "execute raised during start; rolled back", {
			combatant = combatant.id,
			moveId = def.id,
			err = tostring(started),
		})
		return false, "runnerError"
	end
	if not started then
		-- The move never became a running action (entry cancelled or callback
		-- raised): undo the spend, cooldown, and state transition so the
		-- combatant is left exactly as before the call.
		rollback(failReason)
		return false, failReason
	end

	published = true
	CombatService.MoveStarted:Fire(combatant, def.id, ActionRunner.GetActive(combatant) :: ActiveMove)

	if def.animation then
		AnimationService:Play(combatant, def.animation)
	end

	return true, nil
end

function CombatService:Release(combatant: Combatant): boolean
	return ActionRunner.Release(combatant, "released")
end

function CombatService:Interrupt(combatant: Combatant, reason: string)
	ActionRunner.Cancel(combatant, reason)
end

local function onStateChanged(combatant: Combatant, _from: string, to: string)
	if to == ActionStates.Idle then
		if ActionRunner.GetActive(combatant) then
			ActionRunner.Cancel(combatant, "stateChanged")
		end
	end
end

local function onCombatantDied(combatant: Combatant, _source: string?)
	ActionRunner.Cancel(combatant, "died")
	AnimationService:StopAll(combatant)
end

local function onCombatantRemoved(combatant: Combatant)
	ActionRunner.Cancel(combatant, "removed")
end

function CombatService:OnInit()
	StateService = Loader.GetService("StateService") :: any
	CombatantService = Loader.GetService("CombatantService") :: any
	CooldownService = Loader.GetService("CooldownService") :: any
	HitboxService = Loader.GetService("HitboxService") :: any
	DamageService = Loader.GetService("DamageService") :: any
	ResourceService = Loader.GetService("ResourceService") :: any
	MovementService = Loader.GetService("MovementService") :: any
	DashService = Loader.GetService("DashService") :: any
	Scheduler = Loader.GetService("Scheduler") :: any
	AnimationService = Loader.GetService("AnimationService") :: any

	ActionRunner.SetTimeProvider(Scheduler)

	local validationError = MoveRegistry.Validate()
	if validationError then
		error(`CombatService: {validationError}`)
	end

	StateService.ActionStateChanged:Connect(onStateChanged)
	CombatantService.CombatantDied:Connect(onCombatantDied)
	CombatantService.CombatantRemoved:Connect(onCombatantRemoved)
	DashService.DashViolated:Connect(function(combatant: Combatant, _variant: string, _disp: number, _allowed: number)
		ActionRunner.Cancel(combatant, "dashViolation")
	end)
end

return CombatService
