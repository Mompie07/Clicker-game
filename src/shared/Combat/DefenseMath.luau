--!strict

--	Pure directional-defense math. No services, no side effects.
--

local DefenseMath = {}

-- True when `attackerPosition` sits inside the horizontal facing cone centered
-- on the defender's root LookVector. A zero-length horizontal offset counts as
-- frontal (attacker directly on top of the defender).
function DefenseMath.IsFrontal(defenderCFrame: CFrame, attackerPosition: Vector3, coneDeg: number): boolean
	local look = defenderCFrame.LookVector
	local lookFlat = Vector3.new(look.X, 0, look.Z)
	if lookFlat.Magnitude < 1e-4 then
		return true
	end

	local toAttacker = attackerPosition - defenderCFrame.Position
	local toAttackerFlat = Vector3.new(toAttacker.X, 0, toAttacker.Z)
	if toAttackerFlat.Magnitude < 1e-4 then
		return true
	end

	local dot = lookFlat.Unit:Dot(toAttackerFlat.Unit)
	return dot >= math.cos(math.rad(coneDeg / 2))
end

table.freeze(DefenseMath)

return DefenseMath
