--!strict

local PlayerService = {}
PlayerService.Name = "PlayerService"
PlayerService.Dependencies = { "DataService" }
PlayerService.Critical = true

local Signal = require(game.ReplicatedStorage.Packages.Signal)
local Trove = require(game.ReplicatedStorage.Packages.Trove)
local Loader = require(game.ReplicatedStorage.Shared.Framework.Loader)
local Net = require(game.ReplicatedStorage.Shared.Framework.Net)
local Log = require(game.ReplicatedStorage.Shared.Framework.Log)

-- How long a joiner waits for critical services before being kicked. Startup
-- normally completes in well under a second; this only bites when a critical
-- OnStart hangs or never signals readiness.
local READY_WAIT_SECONDS = 15

local _status: { [Player]: string } = {}
local _troves: { [Player]: any } = {}
local _ready: { [Player]: boolean } = {}
local _sessionStart: { [Player]: number } = {}

PlayerService.PlayerReady = Signal.new()
PlayerService.PlayerLeaving = Signal.new()
-- Fires once per departure after the profile is released and networking state
-- is cleared — the boundary where per-player state must be fully torn down.
PlayerService.PlayerFinalized = Signal.new()

function PlayerService:IsReady(player: Player): boolean
	return _ready[player] == true
end

-- "Joining" | "Ready" | "Leaving"; nil for never-joined and finalized
-- players (finalization itself is observable via PlayerFinalized).
function PlayerService:GetLifecycleState(player: Player): string?
	return _status[player]
end

function PlayerService:GetReadyPlayers(): { Player }
	local list = {}
	for player, isReady in pairs(_ready) do
		if isReady then
			table.insert(list, player)
		end
	end
	return list
end

local function persistPlaytime(player: Player, DataService: any)
	local startTime = _sessionStart[player]
	if not startTime then
		return
	end
	_sessionStart[player] = nil

	if not DataService:IsLoaded(player) then
		return
	end

	local elapsed = math.floor(os.clock() - startTime)
	DataService:Update(player, "Meta", function(meta: any)
		meta.TotalPlaytimeSeconds += elapsed
	end)
end

-- Single synchronous teardown tail, entered only while _status[player] is
-- non-nil so PlayerFinalized fires exactly once per departure. Every step is
-- independently fault-isolated: a throwing cleanup must not skip release.
local function teardown(player: Player, DataService: any)
	local trove = _troves[player]
	_troves[player] = nil
	if trove then
		local ok, err = pcall(function()
			trove:Clean()
		end)
		if not ok then
			Log.Error("PlayerService", "trove cleanup error", { player = player.Name, error = err })
		end
	end

	local ok, err = pcall(function()
		persistPlaytime(player, DataService)
	end)
	if not ok then
		Log.Error("PlayerService", "playtime persist error", { player = player.Name, error = err })
	end
	_sessionStart[player] = nil

	DataService:ReleaseProfile(player)

	Net.ClearPlayer(player)

	_status[player] = nil
	PlayerService.PlayerFinalized:Fire(player)
end

-- Ends a join that cannot proceed (startup failure, load failure, or the
-- player leaving mid-load). Kicks only when the player is still present and
-- the join was aborted for a server-side reason.
function PlayerService:_failJoin(player: Player, kickMessage: string?)
	if kickMessage and player:IsDescendantOf(game) and _status[player] ~= nil then
		-- Kick may synchronously fire PlayerRemoving; _leave then owns
		-- teardown. Guarded pcall so a stubbed Kick can't abort the flow.
		pcall(function()
			player:Kick(kickMessage)
		end)
	end
	if _status[player] == "Joining" then
		_status[player] = "Leaving"
		teardown(player, Loader.GetService("DataService") :: any)
	else
		-- _leave already finalized this departure; the release is idempotent
		-- and also arms the in-flight load cancellation token.
		(Loader.GetService("DataService") :: any):ReleaseProfile(player)
	end
end

function PlayerService:_join(player: Player)
	if _status[player] then
		return
	end
	_status[player] = "Joining"
	_troves[player] = Trove.new()

	-- Gameplay readiness requires every critical service Ready; a critical
	-- failure or startup stall kicks the joiner instead of letting them into
	-- a half-initialized world.
	local readiness = Loader.WaitForCriticalReady(READY_WAIT_SECONDS)
	if _status[player] ~= "Joining" then
		-- PlayerRemoving ran during the wait; _leave already finalized.
		return
	end
	if readiness ~= "ready" or not player:IsDescendantOf(game) then
		PlayerService:_failJoin(player, "Server failed to start; please rejoin.")
		return
	end

	local DataService = Loader.GetService("DataService") :: any
	local loaded = DataService:LoadProfileAsync(player)

	if _status[player] ~= "Joining" or not player:IsDescendantOf(game) then
		-- Departed mid-load (or a Kick fired PlayerRemoving): _leave owns the
		-- teardown; ReleaseProfile additionally cancels the in-flight token.
		DataService:ReleaseProfile(player)
		if _status[player] == "Joining" then
			_status[player] = "Leaving"
			teardown(player, DataService)
		end
		return
	end

	if not loaded then
		PlayerService:_failJoin(player, "Data could not be loaded, please rejoin.")
		return
	end

	_status[player] = "Ready"
	_ready[player] = true
	_sessionStart[player] = os.clock()
	-- A throwing ready-listener must not strand the join mid-transition: the
	-- player is already Ready, so errors are logged and the join completes.
	local ok, err = pcall(function()
		PlayerService.PlayerReady:Fire(player)
	end)
	if not ok then
		Log.Error("PlayerService", "PlayerReady listener error", { player = player.Name, error = err })
	end
end

function PlayerService:_leave(player: Player)
	local status = _status[player]
	if status == nil or status == "Leaving" then
		return
	end
	-- Readiness ends the instant removal is observed: every readiness-gated
	-- system (Authorize, CanAct, remote handlers) denies new work from here.
	local wasReady = _ready[player] == true
	_status[player] = "Leaving"
	_ready[player] = nil

	-- PlayerLeaving is a synchronous teardown signal. Listeners must not
	-- yield: Signal:Fire runs each listener only until its first yield, so a
	-- yielding listener forfeits ordering and its final-write window. A
	-- listener that errors is logged but never aborts teardown — profile
	-- release and finalization still run. Final writes are DataService:Update
	-- calls made while IsLoaded is still true.
	if wasReady then
		local ok, err = pcall(function()
			PlayerService.PlayerLeaving:Fire(player)
		end)
		if not ok then
			Log.Error("PlayerService", "PlayerLeaving listener error", { player = player.Name, error = err })
		end
	end

	teardown(player, Loader.GetService("DataService") :: any)
end

function PlayerService:OnStart()
	local Players = game:GetService("Players")
	Players.PlayerAdded:Connect(function(player: Player)
		PlayerService:_join(player)
	end)
	Players.PlayerRemoving:Connect(function(player: Player)
		PlayerService:_leave(player)
	end)

	for _, player in ipairs(Players:GetPlayers()) do
		task.spawn(function()
			PlayerService:_join(player)
		end)
	end
end

return PlayerService
