--!strict

--	Pure client-side replicated-data cache. No services, no instances — the
--	DataController is a thin Net wrapper over this module.
--
--	Contract:
--	  - "full" installs are atomic: every included section is whitelisted
--	    and validated, staged, and all of them land before any observer is
--	    invoked. A full snapshot that misses a replicated section or fails
--	    validation is dropped whole — nothing installs, nothing fires.
--	  - "patch" installs replace one whitelisted validated section.
--	  - Session/revision ordering: a patch must match the installed session
--	    and be exactly the next revision; stale or gapped patches are
--	    dropped with `resyncNeeded` so the caller can re-request a full.
--	  - `loaded` means a complete valid full snapshot was installed — never
--	    merely that some packet arrived.
--	  - Notification observers are isolated: each runs under pcall (errors
--	    are reported, never propagated) and sees a private deep copy.
--	    Unsubscribing during a notification takes effect immediately — a
--	    removed observer is not invoked for the rest of that notification;
--	    subscribing during one does not fire for it (the new observer already
--	    received the current value via Observe's immediate call, which runs
--	    un-pcall'd — a subscribe-time error is the subscriber's own).

local PlayerDataSchema = require(script.Parent.PlayerDataSchema)

export type ObserverError = {
	section: string,
	err: any,
}

export type ApplyOutcome = {
	accepted: boolean,
	loadedNow: boolean,
	dropReason: string?,
	resyncNeeded: boolean,
	observerErrors: { ObserverError },
}

export type Cache = {
	_notify: (self: Cache, section: string, value: any, errors: { ObserverError }) -> (),
	ApplyFull: (self: Cache, session: number, rev: number, sections: { [string]: any }) -> ApplyOutcome,
	ApplyPatch: (self: Cache, session: number, rev: number, section: string, value: any) -> ApplyOutcome,
	Get: (self: Cache, section: string) -> any?,
	Observe: (self: Cache, section: string, callback: (value: any) -> ()) -> () -> (),
	IsLoaded: (self: Cache) -> boolean,
	GetSession: (self: Cache) -> number?,
	GetRev: (self: Cache) -> number,
	_cache: { [string]: any },
	_observers: { [string]: { [number]: (value: any) -> () } },
	_nextObserverId: number,
	_loaded: boolean,
	_session: number?,
	_rev: number,
}

local function deepCopy(t: any): any
	if typeof(t) ~= "table" then
		return t
	end
	local c = {}
	for k, v in pairs(t) do
		c[k] = deepCopy(v)
	end
	return c
end

local function isReplicatedSection(section: any): boolean
	if typeof(section) ~= "string" then
		return false
	end
	return table.find(PlayerDataSchema.REPLICATED_SECTIONS, section) ~= nil
end

local function sortedKeys(t: { [string]: any }): { string }
	local keys = {}
	for k in pairs(t) do
		table.insert(keys, k)
	end
	table.sort(keys)
	return keys
end

local CacheImpl = {}
CacheImpl.__index = CacheImpl

local function outcome(
	accepted: boolean,
	dropReason: string?,
	resyncNeeded: boolean?,
	loadedNow: boolean?
): ApplyOutcome
	return {
		accepted = accepted,
		loadedNow = loadedNow == true,
		dropReason = dropReason,
		resyncNeeded = resyncNeeded == true,
		observerErrors = {},
	}
end

-- Invokes a section's observers on a private deep copy each. Iterates a
-- captured list and checks live membership at call time: an observer
-- removed mid-notification is skipped; one added mid-notification is not
-- called for it. A throwing observer is recorded and the rest continue.
function CacheImpl._notify(self: Cache, section: string, value: any, errors: { ObserverError })
	local callbacks = self._observers[section]
	if not callbacks then
		return
	end
	local captured: { { id: number, cb: (value: any) -> () } } = {}
	for id, cb in pairs(callbacks) do
		table.insert(captured, { id = id, cb = cb })
	end
	table.sort(captured, function(a, b)
		return a.id < b.id
	end)
	for _, entry in ipairs(captured) do
		local live = self._observers[section]
		if not live or live[entry.id] == nil then
			continue
		end
		local ok, err = pcall(function()
			entry.cb(deepCopy(value))
		end)
		if not ok then
			table.insert(errors, { section = section, err = err })
		end
	end
end

function CacheImpl.ApplyFull(self: Cache, session: number, rev: number, sections: { [string]: any }): ApplyOutcome
	-- Stale identity drops quietly: a full from an older session, or one at a
	-- revision already installed, carries nothing newer than what we have —
	-- our state is authoritative here, so no resync is needed.
	if self._session ~= nil and (session < self._session or (session == self._session and rev <= self._rev)) then
		return outcome(false, "stale full snapshot", false)
	end

	-- Stage: the whole payload must be exactly the replicated whitelist —
	-- complete, known, and valid — before anything installs.
	for key in pairs(sections) do
		if not isReplicatedSection(key) then
			return outcome(false, `full snapshot carries non-replicated section "{tostring(key)}"`, true)
		end
	end
	for _, section in ipairs(PlayerDataSchema.REPLICATED_SECTIONS) do
		if sections[section] == nil then
			return outcome(false, `full snapshot missing section "{section}"`, true)
		end
		local valid, reason = PlayerDataSchema.ValidateSection(section, sections[section])
		if not valid then
			return outcome(false, `full snapshot section "{section}" invalid: {reason}`, true)
		end
	end

	-- Commit: every section installs before a single observer runs.
	local staged: { [string]: any } = {}
	for section, value in pairs(sections) do
		staged[section] = deepCopy(value)
	end
	self._cache = staged
	self._session = session
	self._rev = rev

	local result = outcome(true, nil, false, not self._loaded)
	self._loaded = true
	for _, section in ipairs(sortedKeys(staged)) do
		self:_notify(section, staged[section], result.observerErrors)
	end
	return result
end

function CacheImpl.ApplyPatch(self: Cache, session: number, rev: number, section: string, value: any): ApplyOutcome
	if not self._loaded then
		return outcome(false, "patch arrived before initial full snapshot", true)
	end
	if session ~= self._session then
		return outcome(false, "patch from a stale session", true)
	end
	if rev <= self._rev then
		return outcome(false, "stale patch revision", false)
	end
	if rev > self._rev + 1 then
		return outcome(false, "patch revision gap", true)
	end
	if not isReplicatedSection(section) then
		return outcome(false, `patch carries non-replicated section "{section}"`, true)
	end
	local valid, reason = PlayerDataSchema.ValidateSection(section, value)
	if not valid then
		return outcome(false, `patch section "{section}" invalid: {reason}`, true)
	end

	self._cache[section] = deepCopy(value)
	self._rev = rev

	local result = outcome(true, nil, false, false)
	self:_notify(section, self._cache[section], result.observerErrors)
	return result
end

function CacheImpl.Get(self: Cache, section: string): any?
	local value = self._cache[section]
	if value == nil then
		return nil
	end
	return deepCopy(value)
end

-- Calls back immediately with a private copy of the current value when the
-- section is cached, then on every installed change until the returned
-- unsubscribe runs.
function CacheImpl.Observe(self: Cache, section: string, callback: (value: any) -> ()): () -> ()
	self._observers[section] = self._observers[section] or {}
	self._nextObserverId += 1
	local id = self._nextObserverId
	self._observers[section][id] = callback
	if self._cache[section] ~= nil then
		callback(deepCopy(self._cache[section]))
	end
	return function()
		local callbacks = self._observers[section]
		if callbacks then
			callbacks[id] = nil
		end
	end
end

function CacheImpl.IsLoaded(self: Cache): boolean
	return self._loaded
end

function CacheImpl.GetSession(self: Cache): number?
	return self._session
end

function CacheImpl.GetRev(self: Cache): number
	return self._rev
end

local ClientDataCache = {}

function ClientDataCache.new(): Cache
	return (
		setmetatable({
			_cache = {},
			_observers = {},
			_nextObserverId = 0,
			_loaded = false,
			_session = nil,
			_rev = 0,
		}, CacheImpl) :: any
	) :: Cache
end

table.freeze(ClientDataCache)

return ClientDataCache
