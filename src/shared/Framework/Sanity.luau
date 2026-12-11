--!strict

local Sanity = {}

function Sanity.FiniteNumber(v: any): number
	if typeof(v) ~= "number" then
		error(`Sanity.FiniteNumber expected number, got {typeof(v)}`)
	end
	if v ~= v then
		error("Sanity.FiniteNumber rejected NaN")
	end
	if math.abs(v) == math.huge then
		error("Sanity.FiniteNumber rejected infinite")
	end
	return v
end

--[[
	FiniteVector3 only guarantees that a vector is a Vector3 and has finite
	components (not NaN or infinite). It does NOT guarantee the vector is safe
	for gameplay use. Remote handlers should choose the semantically correct
	validator: UnitVector3 for directions, Vector3WithinMagnitude for bounded
	positions/offsets, or CFrameNearPosition for world-space transforms.
--]]
function Sanity.FiniteVector3(v: any): Vector3
	if typeof(v) ~= "Vector3" then
		error(`Sanity.FiniteVector3 expected Vector3, got {typeof(v)}`)
	end
	Sanity.FiniteNumber(v.X)
	Sanity.FiniteNumber(v.Y)
	Sanity.FiniteNumber(v.Z)
	return v
end

function Sanity.Vector3WithinMagnitude(v: any, max: number): Vector3
	local vector = Sanity.FiniteVector3(v)
	local mag = vector.Magnitude
	Sanity.FiniteNumber(max)
	if mag > max then
		error(`Sanity.Vector3WithinMagnitude magnitude {mag} exceeds {max}`)
	end
	return vector
end

function Sanity.Vector2WithinMagnitude(v: any, max: number): Vector2
	if typeof(v) ~= "Vector2" then
		error(`Sanity.Vector2WithinMagnitude expected Vector2, got {typeof(v)}`)
	end
	Sanity.FiniteNumber(v.X)
	Sanity.FiniteNumber(v.Y)
	Sanity.FiniteNumber(max)
	local mag = v.Magnitude
	if mag > max then
		error(`Sanity.Vector2WithinMagnitude magnitude {mag} exceeds {max}`)
	end
	return v
end

function Sanity.UnitVector3(v: any): Vector3
	local vector = Sanity.FiniteVector3(v)
	local mag = vector.Magnitude
	if math.abs(mag - 1) > 0.01 then
		error(`Sanity.UnitVector3 magnitude {mag} is not ~1`)
	end
	return vector
end

function Sanity.CFrameNearPosition(cf: any, origin: Vector3, maxDistance: number): CFrame
	if typeof(cf) ~= "CFrame" then
		error(`Sanity.CFrameNearPosition expected CFrame, got {typeof(cf)}`)
	end
	local position = cf.Position
	Sanity.FiniteVector3(position)
	Sanity.FiniteVector3(origin)
	Sanity.FiniteNumber(maxDistance)
	local distance = (position - origin).Magnitude
	if distance > maxDistance then
		error(`Sanity.CFrameNearPosition distance {distance} exceeds {maxDistance}`)
	end
	return cf
end

return Sanity
