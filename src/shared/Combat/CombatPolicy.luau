--!strict

--	Centralized combat relationship policy. Pure, no services, no side effects.
--	Called by DamageService:CanDamage to decide whether an attacker may harm a
--	target. Player-vs-player is free-for-all; owner/summon links and shared
--	factions protect non-player combatants.
--

local CombatantModule = require(script.Parent.Combatant)

export type Combatant = CombatantModule.Combatant
export type DamageOutcome =
	"Hit"
	| "Blocked"
	| "Parried"
	| "Invulnerable"
	| "Missed"
	| "Friendly"
	| "TargetDead"
	| "Invalid"

local CombatPolicy = {}

function CombatPolicy.CanHarm(attacker: Combatant, target: Combatant): (boolean, DamageOutcome?)
	if attacker.id == target.id then
		return false, "Invalid"
	end
	if attacker.owner == target or target.owner == attacker then
		return false, "Friendly"
	end
	if attacker.kind == "player" and target.kind == "player" then
		return true, nil
	end
	if attacker.faction == target.faction then
		return false, "Friendly"
	end
	return true, nil
end

table.freeze(CombatPolicy)

return CombatPolicy
