--!strict

--	Instance-based bounded input buffer. Also keeps a module-level default
--	buffer for the legacy client-side API until that path is removed.
--

local InputProtocol = require(game.ReplicatedStorage.Shared.Combat.InputProtocol)

export type Entry = InputProtocol.BufferedInput

local Buffer = {}
Buffer.__index = Buffer

export type InputBuffer = typeof(setmetatable({} :: any, Buffer))

function Buffer.new(maxSize: number): InputBuffer
	local self = setmetatable({}, Buffer)
	self._entries = {}
	self._maxSize = maxSize
	return self
end

-- Prunes expired entries before the capacity check so stale inputs never
-- starve fresh ones (held actions re-send faster than entries expire).
-- Returns (ok, reason, prunedEntries).
function Buffer:Push(entry: Entry): (boolean, string?, { Entry })
	local pruned = self:PruneExpired(entry.receivedAt)
	if #self._entries >= self._maxSize then
		return false, "BufferFull", pruned
	end
	table.insert(self._entries, entry)
	return true, nil, pruned
end

function Buffer:PopValid(now: number): Entry?
	local i = 1
	while i <= #self._entries do
		local entry = self._entries[i]
		if now > entry.expiresAt then
			table.remove(self._entries, i)
		else
			local result = table.remove(self._entries, i)
			return result
		end
	end
	return nil
end

-- Remove and return the entry carrying `seq`, or nil. Scheduled per-entry
-- expiry uses this so a popped/flushed entry can never expire twice.
function Buffer:TakeBySeq(seq: number): Entry?
	for i, entry in ipairs(self._entries) do
		if entry.seq == seq then
			return table.remove(self._entries, i)
		end
	end
	return nil
end

function Buffer:PruneExpired(now: number): { Entry }
	local expired: { Entry } = {}
	local i = 1
	while i <= #self._entries do
		local entry = self._entries[i]
		if now > entry.expiresAt then
			table.remove(self._entries, i)
			table.insert(expired, entry)
		else
			i += 1
		end
	end
	return expired
end

function Buffer:Clear()
	self._entries = {}
end

function Buffer:Size(): number
	return #self._entries
end

function Buffer:Peek(now: number): Entry?
	for i = 1, #self._entries do
		local entry = self._entries[i]
		if now <= entry.expiresAt then
			return entry
		end
	end
	return nil
end

--	Legacy module-level default buffer (client-side; deprecated once the server
--	authoritative buffer is live).
--
local ActionDefs = require(game.ReplicatedStorage.Shared.Input.ActionDefs)

local InputBuffer = {}

local _default = Buffer.new(InputProtocol.MaxBufferSize)

function InputBuffer.new(maxSize: number): InputBuffer
	return Buffer.new(maxSize)
end

function InputBuffer.Push(input: any): boolean
	local actionName: string = input.action or input.actionName
	local def = ActionDefs.Actions[actionName]
	if not def or not def.bufferable then
		return false
	end
	local ok: boolean, _err: string? = _default:Push(input :: Entry)
	return ok
end

function InputBuffer.Flush(now: number, predicate: ((Entry) -> boolean)?): { Entry }
	local valid: { Entry } = {}
	local i = 1
	while i <= #_default._entries do
		local entry = _default._entries[i]
		if now > entry.expiresAt then
			table.remove(_default._entries, i)
		elseif predicate == nil or predicate(entry) then
			table.insert(valid, entry)
			i += 1
		else
			i += 1
		end
	end

	table.sort(valid, function(a: Entry, b: Entry)
		return a.expiresAt < b.expiresAt
	end)

	return valid
end

function InputBuffer.TakeBest(now: number, predicate: ((Entry) -> boolean)?): Entry?
	local candidates = InputBuffer.Flush(now, predicate)
	if #candidates == 0 then
		return nil
	end

	for i = #_default._entries, 1, -1 do
		if _default._entries[i] == candidates[1] then
			return table.remove(_default._entries, i)
		end
	end
	return nil
end

function InputBuffer.Clear()
	_default:Clear()
end

function InputBuffer.GetAll(now: number): { Entry }
	return InputBuffer.Flush(now, nil)
end

return InputBuffer
