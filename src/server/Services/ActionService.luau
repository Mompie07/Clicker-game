--!strict

local ActionService = {}
ActionService.Name = "ActionService"
ActionService.Dependencies = {
	"PlayerService",
	"CombatantService",
	"StateService",
	"CooldownService",
	"ResourceService",
	"DataService",
}

local Signal = require(game.ReplicatedStorage.Packages.Signal)
local Loader = require(game.ReplicatedStorage.Shared.Framework.Loader)
local Log = require(game.ReplicatedStorage.Shared.Framework.Log)
local ActionStates = require(game.ReplicatedStorage.Shared.State.ActionStates)
local MoveRegistry = require(game.ReplicatedStorage.Shared.Combat.MoveRegistry)
local InputProtocol = require(game.ReplicatedStorage.Shared.Combat.InputProtocol)
local CombatantModule = require(game.ReplicatedStorage.Shared.Combat.Combatant)
local CombatTypes = require(game.ReplicatedStorage.Shared.Combat.Types)

export type Combatant = CombatantModule.Combatant
export type MoveDef = CombatTypes.MoveDef
export type DenialReason = InputProtocol.DenialReason

local PlayerService: any
local CombatantService: any
local StateService: any
local CooldownService: any
local ResourceService: any
local DataService: any

ActionService.ActionAccepted = Signal.new()
ActionService.ActionDenied = Signal.new()

local function deny(combatant: Combatant, reason: DenialReason, fields: { [string]: any }?): DenialReason
	local info = (fields or {}) :: { [string]: any }
	info.combatant = combatant.id
	info.reason = reason
	Log.Debug("ActionService", "legality denied", info)
	return reason
end

local function fail(
	combatant: Combatant,
	reason: DenialReason,
	fields: { [string]: any }?
): (boolean, DenialReason?, any?)
	return false, deny(combatant, reason, fields), nil
end

-- The single legality rule set shared by Authorize, CanReplace, and Precheck
-- so the three entry points can never drift apart. `transition` additionally
-- requires the begin-state transition to be legal right now; replacement
-- validation skips it because the running move still owns the action state
-- until Interrupt lands. `reserve` upgrades the affordability check into a
-- real ResourceService reservation — the only side effect any caller gets.
local function evaluateLegality(
	combatant: Combatant,
	def: MoveDef,
	transition: boolean,
	reserve: boolean
): (boolean, DenialReason?, any?)
	-- Stale objects (a previous generation under a reused id, or a deregistered
	-- fixture) are rejected before any state inspection: a stale life must
	-- never read as merely "dead" or "wrong state".
	if not CombatantService:IsCurrent(combatant) then
		return fail(combatant, "Stale", { moveId = def.id })
	end

	if combatant.player then
		if not PlayerService:IsReady(combatant.player) then
			return fail(combatant, "NotReady")
		end
	end

	if not CombatantService:IsAlive(combatant) then
		return fail(combatant, "Dead")
	end

	if def.kind == "Technique" or def.kind == "Ultimate" then
		if combatant.player then
			local abilities = DataService:Get(combatant.player, "Abilities")
			if not abilities.Unlocked[def.id] then
				return fail(combatant, "MoveUnavailable", { moveId = def.id, why = "locked" })
			end

			local equipped = abilities.Equipped
			local inLoadout = false
			if equipped then
				for _, moveId in pairs(equipped) do
					if moveId == def.id then
						inLoadout = true
						break
					end
				end
			end
			if not inLoadout then
				return fail(combatant, "MoveUnavailable", { moveId = def.id, why = "notEquipped" })
			end
		end
	end

	if not StateService:CanAct(combatant) then
		if StateService:HasStatusOf(combatant, "Stunned") or StateService:HasStatusOf(combatant, "Ragdolled") then
			return fail(combatant, "Stunned")
		end
		if StateService:HasStatusOf(combatant, "Blockstun") then
			return fail(combatant, "Blockstun")
		end
		return fail(combatant, "WrongState")
	end

	if def.kind == "Technique" or def.kind == "Ultimate" then
		if not StateService:CanUseAbility(combatant) then
			return fail(combatant, "Silenced", { moveId = def.id })
		end
	end

	if CooldownService:IsOnCooldown(combatant, def.id) then
		return fail(combatant, "Cooldown", { moveId = def.id })
	end

	if transition then
		local currentState = StateService:GetActionStateOf(combatant)
		if not ActionStates.CanTransition(currentState, def.actionState) then
			return fail(combatant, "WrongState", { moveId = def.id })
		end
	end

	if reserve then
		local reservation, reason = ResourceService:ReserveCosts(combatant, def.resourceCost, def.id)
		if not reservation then
			return fail(combatant, "InsufficientResource", { detail = reason })
		end
		return true, nil, reservation
	end

	if not ResourceService:CanAfford(combatant, def.resourceCost) then
		return fail(combatant, "InsufficientResource")
	end

	return true, nil, nil
end

function ActionService:Authorize(combatant: Combatant, def: MoveDef): (boolean, DenialReason?, any?)
	return evaluateLegality(combatant, def, true, true)
end

-- Legality check for replacing an active move via a cancel rule. Shares the
-- evaluator with Authorize but skips the transition check (the current move
-- is still running) and makes no reservation. CombatInputService calls this
-- BEFORE interrupting so a rejected replacement never erases the active
-- recovery.
function ActionService:CanReplace(combatant: Combatant, def: MoveDef): (boolean, DenialReason?)
	local ok: boolean, reason: DenialReason? = evaluateLegality(combatant, def, false, false)
	return ok, reason
end

-- Pure precheck for a begin that has not been submitted yet (charge start).
-- Runs the full evaluator minus the reservation side effect; the transition
-- check is read-only (CanTransition, not TryTransition).
function ActionService:Precheck(combatant: Combatant, moveId: string): (boolean, DenialReason?)
	local def = MoveRegistry.Get(moveId :: any)
	if not def then
		return false, "MoveUnavailable"
	end
	local ok: boolean, reason: DenialReason? = evaluateLegality(combatant, def, true, false)
	return ok, reason
end

function ActionService:OnInit()
	PlayerService = Loader.GetService("PlayerService") :: any
	CombatantService = Loader.GetService("CombatantService") :: any
	StateService = Loader.GetService("StateService") :: any
	CooldownService = Loader.GetService("CooldownService") :: any
	ResourceService = Loader.GetService("ResourceService") :: any
	DataService = Loader.GetService("DataService") :: any
end

return ActionService
