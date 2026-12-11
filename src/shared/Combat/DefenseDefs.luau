--!strict

--	Shared directional-defense tuning. Pure constants; no services.
--	The guarding cone is measured from the defender's root LookVector toward
--	the attacker's root position in the horizontal plane.
--

local DefenseDefs = {
	BlockConeDeg = 120,
	ParryConeDeg = 120,
	GuardingSpeedMultiplier = 0.5,
	ParryStunSeconds = 0.3,
	PostureBreakStunSeconds = 1.0,
}

table.freeze(DefenseDefs)

return DefenseDefs
