--!strict

--	ResourceSync wire protocol. The payload is `{ gen, resources }` where
--	`gen` is the server-owned CharacterGeneration of the combatant the
--	snapshot belongs to and `resources` maps replicated resource types to
--	{ current, max }. Generation stamping keeps an old-life snapshot from
--	overwriting new-life state on the client — a record rebuilt after
--	respawn carries a newer generation.
--
--	Client acceptance rule (Decide): an unversioned message (gen nil/0) or
--	an unknown local generation is accepted — it cannot be filtered. A
--	message whose generation is older than the local character's current
--	generation is a stale-life snapshot and is dropped.

local ResourceDefs = require(script.Parent.ResourceDefs)

export type Payload = {
	gen: number?,
	resources: ResourceDefs.ResourceSnapshot,
}

local function isFiniteNonNegative(v: any): boolean
	return typeof(v) == "number" and v == v and math.abs(v) ~= math.huge and v >= 0
end

local ResourceSyncProtocol = {}

function ResourceSyncProtocol.MakePayload(gen: number, snapshot: ResourceDefs.ResourceSnapshot): Payload
	return {
		gen = gen,
		resources = snapshot,
	}
end

-- Structural validation of an incoming ResourceSync message. Returns the
-- generation and a snapshot containing only known, well-shaped resource
-- entries (unknown types are dropped for forward-compatibility); returns
-- nil + reason when the envelope itself is malformed.
function ResourceSyncProtocol.Validate(v: any): (number?, ResourceDefs.ResourceSnapshot?, string?)
	if typeof(v) ~= "table" then
		return nil, nil, "payload must be a table"
	end
	local gen = v.gen
	if gen ~= nil and (typeof(gen) ~= "number" or gen % 1 ~= 0 or gen < 0) then
		return nil, nil, "payload.gen must be a non-negative integer"
	end
	if typeof(v.resources) ~= "table" then
		return nil, nil, "payload.resources must be a table"
	end
	local snapshot: ResourceDefs.ResourceSnapshot = {}
	for resourceType, entry in pairs(v.resources) do
		if not ResourceDefs.IsResource(resourceType) then
			continue
		end
		if typeof(entry) ~= "table" or not isFiniteNonNegative(entry.current) or not isFiniteNonNegative(entry.max) then
			return nil, nil, `payload.resources.{tostring(resourceType)} is malformed`
		end
		snapshot[resourceType] = { current = entry.current, max = entry.max }
	end
	return gen :: number?, snapshot, nil
end

-- Generation gate for an already-validated payload. `currentGen` is the
-- local character's replicated CharacterGeneration attribute (nil/0 while
-- it has not replicated yet). Returns true to install, false + reason to
-- drop.
function ResourceSyncProtocol.Decide(msgGen: number?, currentGen: number?): (boolean, string?)
	if msgGen == nil or msgGen <= 0 then
		return true, nil
	end
	if currentGen == nil or currentGen <= 0 then
		return true, nil
	end
	if msgGen < currentGen then
		return false, "staleGeneration"
	end
	return true, nil
end

table.freeze(ResourceSyncProtocol)

return ResourceSyncProtocol
