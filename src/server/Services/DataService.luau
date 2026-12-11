--!strict

local DataService = {}
DataService.Name = "DataService"
DataService.Critical = true

local RunService = game:GetService("RunService")

local ProfileStore = require(script.Parent.Parent.Vendor.ProfileStore)
local PlayerDataSchema = require(game.ReplicatedStorage.Shared.Data.PlayerDataSchema)
local SessionData = require(game.ReplicatedStorage.Shared.Data.SessionData)
local DataSyncProtocol = require(game.ReplicatedStorage.Shared.Data.DataSyncProtocol)
local Net = require(game.ReplicatedStorage.Shared.Framework.Net)
local Log = require(game.ReplicatedStorage.Shared.Framework.Log)
local Signal = require(game.ReplicatedStorage.Packages.Signal)

-- Fresh dev store for v1; the old "PlayerData" key has an unsupported
-- SchemaVersion=2 save and is left untouched.
local _defaultStore = ProfileStore.New("PlayerData_v1", PlayerDataSchema.DEFAULT_DATA)
local _sessionStore: any = _defaultStore

local _profiles: { [Player]: any } = {}
local _loaded: { [Player]: boolean } = {}
local _loading: { [Player]: { cancelled: boolean } } = {}
local _updating: { [Player]: boolean } = {}

-- DataSync envelope identity: `session` is a fresh id per successful load,
-- `rev` increments on every envelope sent within that session. Both are
-- cleared on release/session end so a stale life can never extend a dead
-- session's revision stream.
local _sessions: { [Player]: number } = {}
local _revisions: { [Player]: number } = {}
local _sessionCounter = 0

-- Mirrors ProfileStore's START_SESSION_TIMEOUT: supplying params.Cancel to
-- StartSessionAsync disables the built-in timeout, so the Cancel closure must
-- enforce its own or a DataStore outage leaves a joiner waiting forever.
local LOAD_CANCEL_TIMEOUT = 120

local _counters = {
	loads = 0,
	loadFailures = 0,
	sessionLosses = 0,
	releases = 0,
}

local function defaultSendSync(player: Player, ...: any)
	Net.FireClient("DataSync", player, ...)
end
local _sendSync: (player: Player, ...any) -> () = defaultSendSync

DataService.DataChanged = Signal.new()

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

local function buildSectionMap(data: any): { [string]: any }
	local map = {}
	for _, section in ipairs(PlayerDataSchema.REPLICATED_SECTIONS) do
		map[section] = deepCopy(data[section])
	end
	return map
end

local function nextRevision(player: Player): number
	local rev = (_revisions[player] or 0) + 1
	_revisions[player] = rev
	return rev
end

local function sendFull(player: Player, data: any)
	local session = _sessions[player]
	if session == nil then
		return
	end
	local syncOk, syncErr = pcall(function()
		_sendSync(player, DataSyncProtocol.MakeFull(session, nextRevision(player), buildSectionMap(data)))
	end)
	if not syncOk then
		Log.Warn("DataService", "full DataSync failed", { player = player.Name, error = syncErr })
	end
end

local function sendPatch(player: Player, section: string, value: any)
	local session = _sessions[player]
	if session == nil then
		return
	end
	local syncOk, syncErr = pcall(function()
		_sendSync(player, DataSyncProtocol.MakePatch(session, nextRevision(player), section, value))
	end)
	if not syncOk then
		Log.Warn("DataService", "patch DataSync failed", { player = player.Name, section = section, error = syncErr })
	end
end

-- Post-acquire workflow, run inside LoadProfileAsync's error boundary.
-- Returns false on expected failures (logged here); unexpected problems throw.
local function finalizeLoad(player: Player, profile: any, token: { cancelled: boolean }): boolean
	if token.cancelled or not player:IsDescendantOf(game) then
		Log.Debug("DataService", "load aborted: player departed", { player = player.Name })
		return false
	end

	local ok, prepared, reason = SessionData.Prepare(profile.Data, os.time())
	if not ok then
		Log.Error("DataService", "profile load failed", { player = player.Name, stage = "prepare", reason = reason })
		return false
	end

	-- Commit: swap in the validated working copy. Until this line the loaded
	-- profile.Data is untouched, so an EndSession below persists nothing new.
	profile.Data = prepared
	profile:AddUserId(player.UserId)

	_profiles[player] = profile
	_loaded[player] = true

	profile.OnSessionEnd:Connect(function()
		if _profiles[player] ~= profile then
			-- Stale callback from a replaced or already-released session; the
			-- newer session (if any) is authoritative and must not be kicked.
			return
		end
		_profiles[player] = nil
		_loaded[player] = nil
		_sessions[player] = nil
		_revisions[player] = nil
		_counters.sessionLosses += 1
		Log.Warn("DataService", "session ended while active", { player = player.Name })
		if player:IsDescendantOf(game) then
			player:Kick("Data session ended; please rejoin.")
		end
	end)

	profile.OnLastSave:Connect(function(saveReason: string)
		Log.Debug("DataService", "final save", { player = player.Name, reason = tostring(saveReason) })
	end)

	_counters.loads += 1
	-- A fresh sync session per load: stale packets from an earlier session
	-- can never be ordered into this one's revision stream.
	_sessionCounter += 1
	_sessions[player] = _sessionCounter
	_revisions[player] = 0
	-- Initial sync is post-commit notification: a transport failure must not
	-- fail an otherwise successful load.
	sendFull(player, profile.Data)
	return true
end

function DataService:LoadProfileAsync(player: Player): boolean
	if _loaded[player] or _profiles[player] then
		return true
	end
	if _loading[player] ~= nil then
		error(`DataService:LoadProfileAsync already in progress for {player.Name}`)
	end

	local token = { cancelled = false }
	_loading[player] = token
	local startedAt = os.clock()

	local profile: any = nil
	local ok, result = xpcall(function(): boolean
		profile = _sessionStore:StartSessionAsync("Player_" .. tostring(player.UserId), {
			Cancel = function()
				return token.cancelled
					or not player:IsDescendantOf(game)
					or os.clock() - startedAt >= LOAD_CANCEL_TIMEOUT
			end,
		})
		if profile == nil then
			Log.Warn("DataService", "profile acquire failed or cancelled", { player = player.Name, stage = "acquire" })
			return false
		end
		return finalizeLoad(player, profile, token)
	end, debug.traceback)

	if _loading[player] == token then
		_loading[player] = nil
	end

	if not ok then
		Log.Error("DataService", "profile load exception", { player = player.Name, error = result })
	end

	if ok and result == true then
		return true
	end

	_counters.loadFailures += 1

	-- Guaranteed session release on every failure path. The original
	-- profile.Data was never mutated, so EndSession persists nothing new; a
	-- failed load is never replaced with fresh defaults.
	if profile ~= nil then
		if _profiles[player] == profile then
			_profiles[player] = nil
			_loaded[player] = nil
		end
		local endOk, endErr = pcall(function()
			profile:EndSession()
		end)
		if not endOk then
			Log.Error("DataService", "EndSession failed during load cleanup", { player = player.Name, error = endErr })
		end
	end
	return false
end

function DataService:ReleaseProfile(player: Player)
	local token = _loading[player]
	if token ~= nil then
		token.cancelled = true
	end
	local profile = _profiles[player]
	if not profile then
		return
	end
	_loaded[player] = nil
	_profiles[player] = nil
	_sessions[player] = nil
	_revisions[player] = nil
	_counters.releases += 1
	local ok, err = pcall(function()
		profile:EndSession()
	end)
	if not ok then
		Log.Error("DataService", "EndSession failed on release", { player = player.Name, error = err })
	end
end

function DataService:IsLoaded(player: Player): boolean
	return _loaded[player] == true
end

function DataService:Get(player: Player, section: string): any
	if not _loaded[player] then
		error(`DataService:Get called for unloaded player {player.Name}`)
	end
	local data = _profiles[player].Data
	local value = data[section]
	if value == nil then
		error(`DataService:Get unknown section {section}`)
	end
	return deepCopy(value)
end

-- Shared transaction core for Update/UpdateMulti: clone the listed sections
-- into a detached view, run the mutator on its own coroutine, verify the same
-- session still owns the transaction, validate EVERY touched section, commit
-- detached snapshots for all of them, then notify. A failure anywhere before
-- the commit loop leaves every section untouched.
local function runTransaction(player: Player, sections: { string }, apply: (view: { [string]: any }) -> ())
	local profile = _profiles[player]
	if not _loaded[player] or profile == nil then
		error(`DataService:Update called for unloaded player {player.Name}`)
	end
	if _updating[player] == true then
		error(`DataService:Update reentrant call for player {player.Name}`)
	end

	local data = profile.Data
	local view: { [string]: any } = {}
	for _, section in ipairs(sections) do
		local original = data[section]
		if original == nil then
			error(`DataService:Update unknown section {section}`)
		end
		if typeof(original) ~= "table" then
			error(`DataService:Update section {section} is not a table`)
		end
		view[section] = deepCopy(original)
	end

	_updating[player] = true
	local co = coroutine.create(apply)
	local applyOk, applyErr = coroutine.resume(co, view)
	local status = coroutine.status(co)
	_updating[player] = nil

	local label = table.concat(sections, ",")
	if not applyOk then
		error(`DataService:Update mutator errored for {label}: {applyErr}`)
	end
	if status ~= "dead" then
		error(`DataService:Update mutator for {label} must not yield`)
	end
	if _profiles[player] ~= profile or not profile:IsActive() then
		error(`DataService:Update session changed during mutation for {player.Name}`)
	end

	-- Validate every touched section before committing any of them.
	for _, section in ipairs(sections) do
		local candidate = view[section]
		if typeof(candidate) ~= "table" then
			error(`DataService:Update mutator must keep {section} as a table`)
		end
		local valid, reason = PlayerDataSchema.ValidateSection(section, candidate)
		if not valid then
			error(`DataService:Update invalid section {section}: {reason}`)
		end
	end

	-- Commit a detached validated snapshot per section: the tables the mutator
	-- touched are discarded, so a caller retaining them cannot bypass
	-- validation afterward.
	for _, section in ipairs(sections) do
		data[section] = deepCopy(view[section])
	end

	for _, section in ipairs(sections) do
		DataService.DataChanged:Fire(player, section)
		if table.find(PlayerDataSchema.REPLICATED_SECTIONS, section) then
			-- The commit already landed; a sync transport failure is an
			-- operational problem, never a reason to report this transaction
			-- as failed or rolled back.
			sendPatch(player, section, deepCopy(data[section]))
		end
	end
end

function DataService:Update(player: Player, section: string, mutator: (sectionData: any) -> ())
	if typeof(mutator) ~= "function" then
		error(`DataService:Update mutator for section {section} must be a function`)
	end
	runTransaction(player, { section }, function(view)
		mutator(view[section])
	end)
end

-- Atomic multi-section variant of Update: the mutator receives a
-- { [sectionName] = clonedSection } view. Every listed section is validated
-- before any is committed; all commits land before change notifications.
function DataService:UpdateMulti(player: Player, sections: { string }, mutator: (view: { [string]: any }) -> ())
	if typeof(mutator) ~= "function" then
		error("DataService:UpdateMulti mutator must be a function")
	end
	if typeof(sections) ~= "table" or #sections == 0 then
		error("DataService:UpdateMulti requires a non-empty section list")
	end
	local seen: { [string]: boolean } = {}
	local list: { string } = {}
	for _, section in ipairs(sections) do
		if typeof(section) ~= "string" then
			error("DataService:UpdateMulti sections must be strings")
		end
		if seen[section] then
			error(`DataService:UpdateMulti duplicate section "{section}"`)
		end
		seen[section] = true
		table.insert(list, section)
	end
	runTransaction(player, list, mutator)
end

-- Read-only operational snapshot for diagnostics and specs. Counts only —
-- never exposes profile data or internals.
function DataService:GetDiagnostics(): { [string]: any }
	local profilesActive, loadsInFlight = 0, 0
	for _ in pairs(_profiles) do
		profilesActive += 1
	end
	for _ in pairs(_loading) do
		loadsInFlight += 1
	end
	return {
		profilesActive = profilesActive,
		loadsInFlight = loadsInFlight,
		storeName = _sessionStore.Name,
		isClosing = ProfileStore.IsClosing,
		isCritical = ProfileStore.IsCriticalState,
		testHooksActive = _sessionStore ~= _defaultStore or _sendSync ~= defaultSendSync,
		counters = table.clone(_counters),
	}
end

-- Studio-only test seam: injects a fake persistence adapter and/or DataSync
-- transport so specs can exercise acquire/migration/session-loss paths without
-- a real DataStore or Player. Passing nil restores production wiring.
function DataService:SetTestHooks(hooks: { sessionStore: any?, sendSync: ((player: Player, ...any) -> ())? }?)
	if not RunService:IsStudio() then
		error("DataService:SetTestHooks is Studio-only")
	end
	_sessionStore = if hooks and hooks.sessionStore then hooks.sessionStore else _defaultStore
	_sendSync = if hooks and hooks.sendSync then hooks.sendSync else defaultSendSync
end

function DataService:OnInit()
	-- Operational signals: sanitized context only — store name + key + message,
	-- never profile data.
	ProfileStore.OnError:Connect(function(message: string, storeName: string, profileKey: string)
		Log.Error("DataService", "store error", { store = storeName, key = profileKey, message = message })
	end)
	ProfileStore.OnOverwrite:Connect(function(storeName: string, profileKey: string)
		Log.Warn("DataService", "profile overwrite detected", { store = storeName, key = profileKey })
	end)
	ProfileStore.OnCriticalToggle:Connect(function(isCritical: boolean)
		Log.Warn("DataService", "store critical state", { critical = isCritical })
	end)

	Net.On("RequestDataSync", function(player: Player)
		if _loaded[player] then
			sendFull(player, _profiles[player].Data)
		end
	end)
end

return DataService
