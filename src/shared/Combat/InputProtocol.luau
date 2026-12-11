--!strict

--	Shared authoritative combat input protocol. No gameplay logic, no services.
--	Types, verdicts, denial reasons, and wire validation.
--
--	Requests express intent only — never damage, cooldown completion, resource
--	amounts, or hit results. `gen` is the server-owned CharacterGeneration
--	stamped by the client at send time and echoed in the result; a request or
--	result whose generation no longer matches the server's is obsolete.
--
--	`seq` is a bounded safe integer so one crafted request can never poison
--	record.lastSeq and stale the rest of the session. The exact wrap rule:
--	once lastSeq reaches MaxSeq the only valid next seq is 1.

local Sanity = require(game.ReplicatedStorage.Shared.Framework.Sanity)

export type InputPhase = "Began" | "Released"
export type Verdict = "Accepted" | "Denied" | "Stale" | "Buffered"

export type DenialReason =
	"NotReady"
	| "Dead"
	| "Stale"
	| "WrongState"
	| "Stunned"
	| "Silenced"
	| "Cooldown"
	| "InsufficientResource"
	| "MoveUnavailable"
	| "InvalidCombo"
	| "InvalidSequence"
	| "BufferExpired"
	| "BufferFull"
	| "CancelWindowClosed"
	| "AlreadyCharging"
	| "InvalidRelease"
	| "Blockstun"
	| "AirDashExhausted"
	| "ExecutionFailed"

export type InputRequest = {
	seq: number,
	action: string,
	phase: InputPhase,
	direction: Vector3?,
	moveInput: Vector2?,
	gen: number?,
}

export type InputResult = {
	seq: number,
	action: string?,
	verdict: Verdict,
	reason: DenialReason?,
	moveId: string?,
	comboStage: number?,
	chargeDuration: number?,
	gen: number?,
}

export type BufferedInput = {
	seq: number,
	action: string,
	phase: InputPhase,
	direction: Vector3?,
	moveInput: Vector2?,
	gen: number?,
	receivedAt: number,
	expiresAt: number,
}

local InputProtocol = {}

InputProtocol.MaxBufferSize = 3
InputProtocol.ResultTimeoutSeconds = 5
InputProtocol.MaxSeq = 2147483647

InputProtocol.SemanticActions = {
	LightAttack = true,
	HeavyAttack = true,
	Block = true,
	Dodge = true,
	LongDash = true,
	Parry = true,
	TechniqueSlot1 = true,
	TechniqueSlot2 = true,
	TechniqueSlot3 = true,
	TechniqueSlot4 = true,
} :: { [string]: boolean }

-- Strict wire whitelist: a request carrying any other key is malformed.
InputProtocol.RequestFields = {
	seq = true,
	action = true,
	phase = true,
	direction = true,
	moveInput = true,
	gen = true,
} :: { [any]: boolean }

function InputProtocol.IsSemanticAction(action: string): boolean
	return InputProtocol.SemanticActions[action] == true
end

function InputProtocol.IsPhase(phase: string): boolean
	return phase == "Began" or phase == "Released"
end

function InputProtocol.IsPositiveInteger(seq: number): boolean
	return typeof(seq) == "number" and seq == seq and math.abs(seq) ~= math.huge and seq >= 1 and seq % 1 == 0
end

function InputProtocol.IsBoundedSeq(seq: any): boolean
	return typeof(seq) == "number"
		and seq == seq
		and math.abs(seq) ~= math.huge
		and seq % 1 == 0
		and seq >= 1
		and seq <= InputProtocol.MaxSeq
end

function InputProtocol.IsGeneration(gen: any): boolean
	return typeof(gen) == "number"
		and gen == gen
		and math.abs(gen) ~= math.huge
		and gen % 1 == 0
		and gen >= 0
		and gen <= InputProtocol.MaxSeq
end

-- Validates the outer request before any field is used. Unknown keys, unsafe
-- integers, non-whitelisted actions/phases, and out-of-range vectors all fail.
-- Returns (true, sanitized Request) or (false, nil, machine-readable reason).
function InputProtocol.ValidateRequest(payload: any): (boolean, InputRequest?, string?)
	if typeof(payload) ~= "table" then
		return false, nil, "notTable"
	end
	local t = payload :: { [any]: any }
	for key in pairs(t) do
		if InputProtocol.RequestFields[key] ~= true then
			return false, nil, "unknownField"
		end
	end
	if not InputProtocol.IsBoundedSeq(t.seq) then
		return false, nil, "seq"
	end
	if typeof(t.action) ~= "string" or not InputProtocol.IsSemanticAction(t.action) then
		return false, nil, "action"
	end
	if not InputProtocol.IsPhase(t.phase) then
		return false, nil, "phase"
	end
	local direction: Vector3? = nil
	if t.direction ~= nil then
		local ok, v = pcall(Sanity.Vector3WithinMagnitude, t.direction, 10)
		if not ok then
			return false, nil, "direction"
		end
		direction = v
	end
	local moveInput: Vector2? = nil
	if t.moveInput ~= nil then
		local ok, v = pcall(Sanity.Vector2WithinMagnitude, t.moveInput, 1.5)
		if not ok then
			return false, nil, "moveInput"
		end
		moveInput = v
	end
	local gen: number? = nil
	if t.gen ~= nil then
		if not InputProtocol.IsGeneration(t.gen) then
			return false, nil, "gen"
		end
		gen = t.gen
	end
	return true,
		{
			seq = t.seq,
			action = t.action,
			phase = t.phase,
			direction = direction,
			moveInput = moveInput,
			gen = gen,
		},
		nil
end

local function deepFreeze(t: any)
	table.freeze(t)
	for _, v in pairs(t) do
		if typeof(v) == "table" then
			deepFreeze(v)
		end
	end
end

deepFreeze(InputProtocol)

return InputProtocol
