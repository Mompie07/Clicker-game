--!strict

--	Owns the client side of the OperationDefs protocol: allocates bounded
--	opIds, tracks in-flight requests, and dispatches OperationResult
--	verdicts to the owning controllers via the Resolved signal. "Request
--	sent" (Send returns an opId) and "server accepted" (Resolved fires with
--	accepted = true) are distinct states; an unanswered request resolves as
--	"timeout" after RESULT_TIMEOUT instead of leaking forever.

local OperationController = {}
OperationController.Name = "OperationController"

local Signal = require(game.ReplicatedStorage.Packages.Signal)
local Log = require(game.ReplicatedStorage.Shared.Framework.Log)
local Net = require(game.ReplicatedStorage.Shared.Framework.Net)
local OperationDefs = require(game.ReplicatedStorage.Shared.Net.OperationDefs)
local OperationLedger = require(game.ReplicatedStorage.Shared.Net.OperationLedger)

local PENDING_CAPACITY = 64
local RESULT_TIMEOUT = 10

local _pending = OperationLedger.newPending(PENDING_CAPACITY)
local _nextOpId = 0

-- (opId: number, op: string, accepted: boolean, reason: string?)
-- Owning controllers refire their own typed signals filtered by `op`.
OperationController.Resolved = Signal.new() :: any

local function resolveTimeout(opId: number, op: string)
	task.delay(RESULT_TIMEOUT, function()
		local entry = _pending:Resolve(opId)
		if entry then
			OperationController.Resolved:Fire(opId, op, false, "timeout")
		end
	end)
end

-- Allocates an opId, records the request as pending, and fires it on the
-- op's remote with the trailing opId argument. Returns (opId) on success,
-- (nil, reason) when the request could not be tracked — it is never sent.
function OperationController:Send(op: OperationDefs.OpName, ...: any): (number?, string?)
	if not OperationDefs.IsOp(op) then
		return nil, "unknownOp"
	end
	local opId = OperationDefs.NextOpId(_nextOpId)
	if not _pending:Track(opId, op, os.clock()) then
		return nil, "tooManyPending"
	end
	_nextOpId = opId
	-- Pack: `f(..., opId)` would collapse ... to its first value.
	local args = table.pack(...)
	args.n += 1
	args[args.n] = opId
	Net.FireServer(op, table.unpack(args, 1, args.n))
	resolveTimeout(opId, op)
	return opId, nil
end

function OperationController:PendingCount(): number
	return _pending:Count()
end

function OperationController:OnInit()
	Net.OnClientEvent("OperationResult", function(payload: any)
		local result, err = OperationDefs.ValidateResult(payload)
		if not result then
			Log.Warn("OperationController", "malformed OperationResult", { err = err })
			return
		end
		-- Unknown opId (never sent, timed out, or duplicate result): drop
		-- before any signal fires.
		local entry = _pending:Resolve(result.opId)
		if not entry then
			return
		end
		if entry.op ~= result.op then
			Log.Warn("OperationController", "op mismatch on result", {
				opId = result.opId,
				sent = entry.op,
				got = result.op,
			})
			return
		end
		OperationController.Resolved:Fire(result.opId, result.op, result.accepted, result.reason)
	end)
end

return OperationController
