--!strict

--[[
	Pure consume -> apply -> refund orchestration for consumable item use.
	Every side effect is injected by the caller (ItemService wires in
	DataService updates and the item's use handler); nothing here touches
	services, instances, or player data directly.

	Ordering contract:

	  1. consume() reserves AND commits the item decrement atomically. If it
	     fails the pipeline stops — no effect ran, nothing was consumed.
	  2. apply() runs on its own coroutine so a handler that violates the
	     non-yielding contract is detected instead of opening an
	     interleaving window. A suspended handler is abandoned (never
	     resumed) and treated as a failure — partial handler side effects
	     from a yielding handler are a bug in the handler, logged via
	     detail; there is no pretense that arbitrary external effects can
	     be rolled back.
	  3. A failed apply() triggers refund() — a compensating restore of the
	     reserved unit. If the refund itself fails the result is
	     "refundFailed": the item was consumed with no effect, which is only
	     reachable if the data session died mid-call.
	  4. Success returns after apply; nothing else can fail afterward, so
	     "effect executed + later failure" (a free duplicate effect) is
	     unreachable by construction.

	Returns (ok, reason, detail): detail carries the caught handler error or
	refund failure info for the caller to log; it is never part of a wire
	verdict.
]]

export type UseOps = {
	consume: () -> (boolean, string?),
	apply: () -> (boolean, string?),
	refund: () -> (boolean, string?),
}

local ItemUseCore = {}

function ItemUseCore.Execute(ops: UseOps): (boolean, string?, any?)
	local consumed, consumeReason = ops.consume()
	if consumed ~= true then
		return false, consumeReason or "consumeFailed", nil
	end

	local co = coroutine.create(ops.apply)
	local packed = table.pack(coroutine.resume(co))

	local applyReason: string? = nil
	local applyDetail: any = nil
	local applied = false
	if coroutine.status(co) ~= "dead" then
		applyReason = "useFailed"
		applyDetail = "handler yielded"
	elseif not packed[1] then
		applyReason = "useFailed"
		applyDetail = packed[2]
	elseif packed[2] ~= true then
		local handlerReason = packed[3]
		applyReason = if typeof(handlerReason) == "string" then handlerReason else "useFailed"
	else
		applied = true
	end

	if applied then
		return true, nil, nil
	end

	local refunded, refundReason = ops.refund()
	if refunded ~= true then
		return false,
			"refundFailed",
			{
				applyReason = applyReason,
				applyDetail = applyDetail,
				refundReason = refundReason,
			}
	end
	return false, applyReason, applyDetail
end

table.freeze(ItemUseCore)

return ItemUseCore
