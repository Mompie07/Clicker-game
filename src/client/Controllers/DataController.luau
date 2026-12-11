--!strict

--	Replicated-data cache for the owning player. All snapshot semantics —
--	atomic full installs, session/revision ordering, observer isolation,
--	loaded-until-valid-full — live in the pure shared/Data/ClientDataCache
--	module; this controller is the Net wrapper plus the bounded resync
--	policy.
--
--	Resync: an initial request, a short retry burst, then a slow fixed
--	cadence until a valid full snapshot installs — bounded frequency, never
--	a tight loop. After Loaded, stale-session or revision-gap patches
--	trigger a single throttled re-request each (server also rate-limits
--	RequestDataSync at 1/s).

local DataController = {}
DataController.Name = "DataController"

local Net = require(game.ReplicatedStorage.Shared.Framework.Net)
local Log = require(game.ReplicatedStorage.Shared.Framework.Log)
local Signal = require(game.ReplicatedStorage.Packages.Signal)
local DataSyncProtocol = require(game.ReplicatedStorage.Shared.Data.DataSyncProtocol)
local ClientDataCache = require(game.ReplicatedStorage.Shared.Data.ClientDataCache)

local _cache = ClientDataCache.new()
local _loaded = false
local _lastResyncAt = 0

-- The server's RequestDataSync window admits strictly more than one request
-- per second (Net.isOverLimit drops entries only once they are *older* than
-- 1s), so client-side spacing must exceed 1s plus scheduling jitter — an
-- exactly-1s retry can wake early and be eaten every cycle.
local RESYNC_MIN_INTERVAL = 1.25
local INITIAL_RETRY_COUNT = 3
local INITIAL_RETRY_INTERVAL = 1.25
local SLOW_RETRY_INTERVAL = 5

DataController.Loaded = Signal.new()

local function requestResync(reason: string?)
	local now = os.clock()
	if now - _lastResyncAt < RESYNC_MIN_INTERVAL then
		return
	end
	_lastResyncAt = now
	Log.Debug("DataController", "requesting data resync", { reason = reason })
	Net.FireServer("RequestDataSync")
end

function DataController:OnStart()
	Net.OnClientEvent("DataSync", function(msg: any)
		local kind, session, rev, arg1, arg2, err = DataSyncProtocol.Parse(msg)
		if not kind then
			Log.Warn("DataController", "malformed DataSync", { err = err })
			return
		end

		local outcome
		if kind == "full" then
			outcome = _cache:ApplyFull(session :: number, rev :: number, arg1 :: { [string]: any })
		else
			outcome = _cache:ApplyPatch(session :: number, rev :: number, arg1 :: string, arg2)
		end

		for _, obsErr in ipairs(outcome.observerErrors) do
			Log.Warn("DataController", "observer error", { section = obsErr.section, err = tostring(obsErr.err) })
		end
		if outcome.loadedNow then
			_loaded = true
			DataController.Loaded:Fire()
		end
		if not outcome.accepted then
			Log.Debug("DataController", "DataSync dropped", { reason = outcome.dropReason })
		end
		if outcome.resyncNeeded then
			requestResync(outcome.dropReason)
		end
	end)

	-- Bounded readiness: retry until a valid full snapshot installs. Three
	-- short retries cover transient drop, then a slow cadence — the loop
	-- exits permanently once Loaded.
	task.spawn(function()
		local attempts = 0
		while not _loaded do
			attempts += 1
			_lastResyncAt = os.clock()
			Net.FireServer("RequestDataSync")
			task.wait(if attempts <= INITIAL_RETRY_COUNT then INITIAL_RETRY_INTERVAL else SLOW_RETRY_INTERVAL)
		end
	end)
end

function DataController:IsLoaded(): boolean
	return _loaded
end

-- Detached copy: callers can never mutate cache state through the result.
function DataController:Get(section: string): any?
	return _cache:Get(section)
end

-- Calls back immediately with a private copy when the section is cached,
-- then on every installed change until the returned unsubscribe runs.
-- Observers are pcall-isolated; unsubscribing mid-notification takes
-- effect immediately.
function DataController:Observe(section: string, callback: (value: any) -> ()): () -> ()
	return _cache:Observe(section, callback)
end

return DataController
