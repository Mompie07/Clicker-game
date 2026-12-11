--!strict

--	Wire contract for noncombat player operations (settings writes, stat
--	allocation, item use). Each client request carries a trailing `opId`
--	argument — a per-session bounded integer sequence — and the server
--	replies on the `OperationResult` remote with an explicit verdict:
--
--	  Request : (<op args...>, opId: number)   on the op's own remote
--	  Result  : { opId, op, accepted, reason?, replayed? }
--
--	"Request sent" and "server accepted" are therefore distinct states: the
--	client tracks pending opIds until a result (or local timeout) arrives.
--	The server deduplicates by opId so a retry never executes twice; a
--	duplicate of a completed request replays the recorded result verbatim
--	(`replayed = true`), never a fresh execution.

export type OpName = "SetControlBinding" | "SetCameraSetting" | "AllocateStatPoint" | "UseItem"

export type OpResult = {
	opId: number,
	op: OpName,
	accepted: boolean,
	reason: string?,
	replayed: boolean?,
}

-- Same bound as InputProtocol.MaxSeq: a wrap is only legal 1 after MaxOpId.
local MAX_OP_ID = 2147483647

local OPERATIONS: { [string]: boolean } = {
	SetControlBinding = true,
	SetCameraSetting = true,
	AllocateStatPoint = true,
	UseItem = true,
}

local OperationDefs = {}

OperationDefs.MaxOpId = MAX_OP_ID

function OperationDefs.IsOp(name: any): boolean
	return typeof(name) == "string" and OPERATIONS[name] == true
end

function OperationDefs.IsValidOpId(v: any): boolean
	return typeof(v) == "number" and v % 1 == 0 and v >= 1 and v <= MAX_OP_ID
end

-- Structural check for an incoming OperationResult payload. Returns the
-- typed result on success, nil + reason on any malformed field.
function OperationDefs.ValidateResult(v: any): (OpResult?, string?)
	if typeof(v) ~= "table" then
		return nil, "result must be a table"
	end
	if not OperationDefs.IsValidOpId(v.opId) then
		return nil, "result.opId out of range"
	end
	if not OperationDefs.IsOp(v.op) then
		return nil, "result.op is not a known operation"
	end
	if typeof(v.accepted) ~= "boolean" then
		return nil, "result.accepted must be a boolean"
	end
	if v.reason ~= nil and typeof(v.reason) ~= "string" then
		return nil, "result.reason must be a string"
	end
	if v.replayed ~= nil and typeof(v.replayed) ~= "boolean" then
		return nil, "result.replayed must be a boolean"
	end
	return v :: OpResult, nil
end

-- Next opId in the bounded sequence: wraps to 1 only at MaxOpId.
function OperationDefs.NextOpId(current: number): number
	return current % MAX_OP_ID + 1
end

table.freeze(OPERATIONS)
table.freeze(OperationDefs)

return OperationDefs
