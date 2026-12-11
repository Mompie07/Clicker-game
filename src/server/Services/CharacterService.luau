--!strict

local CharacterService = {}
CharacterService.Name = "CharacterService"
CharacterService.Dependencies = { "PlayerService", "Scheduler" }
CharacterService.LifecycleListeners = { "PlayerReady", "PlayerLeaving" }
CharacterService.Critical = true

local Signal = require(game.ReplicatedStorage.Packages.Signal)
local Trove = require(game.ReplicatedStorage.Packages.Trove)
local GameConfig = require(game.ReplicatedStorage.Shared.Config.GameConfig)
local Loader = require(game.ReplicatedStorage.Shared.Framework.Loader)
local Log = require(game.ReplicatedStorage.Shared.Framework.Log)

-- Public tunable: per-step bound on Humanoid/HumanoidRootPart appearance.
-- Specs shorten this; production keeps a generous bound for slow replication.
CharacterService.SpawnStepTimeout = 8

-- Initial spawn plus exactly one retry; a second failure kicks the player
-- rather than looping forever.
local MAX_SPAWN_ATTEMPTS = 2

local _characters: { [Player]: Model } = {}
local _characterTroves: { [Player]: any } = {}
local _playerTroves: { [Player]: any } = {}
-- Generations are never reset on leave: a stale respawn/death callback from
-- an earlier session must never match a new life's generation. Weak keys keep
-- the table from retaining departed Player objects.
local _generations: { [Player]: number } = setmetatable({}, { __mode = "k" }) :: any
local _spawnInFlight: { [Player]: boolean } = {}
local _spawnAttempts: { [Player]: number } = {}

local PlayerService: any
local Scheduler: any
local _expectedRig: Enum.HumanoidRigType

CharacterService.CharacterSpawned = Signal.new()
CharacterService.CharacterDied = Signal.new()

local function respawnId(player: Player): string
	return `Respawn:{player.UserId}`
end

local function onDied(player: Player, character: Model, gen: number)
	-- A stale death (character A already replaced by B, or the player left)
	-- must never fire CharacterDied or schedule a respawn for the new life.
	if _characters[player] ~= character or _generations[player] ~= gen then
		return
	end
	CharacterService.CharacterDied:Fire(player, character)
	Scheduler:Unschedule(respawnId(player))
	Scheduler:Schedule(respawnId(player), GameConfig.RespawnDelay, function()
		-- Spawning involves engine-async steps; timing callbacks must not yield
		-- (invariant 17), so the respawn is dispatched off the timing queue.
		task.spawn(function()
			if PlayerService:GetLifecycleState(player) == "Ready" and _generations[player] == gen then
				CharacterService:_requestSpawn(player)
			end
		end)
	end)
end

-- False when the spawn is stale — the player departed or a newer spawn
-- replaced this character; the current life owns cleanup in both cases.
-- Revalidated after every yield. A destroyed character still counts as ours
-- (identity/generation intact) so it routes into _failSpawn instead of
-- silently leaving the in-flight flag stuck.
local function stillOurs(player: Player, character: Model, gen: number): boolean
	return PlayerService:GetLifecycleState(player) == "Ready"
		and player:IsDescendantOf(game)
		and _characters[player] == character
		and _generations[player] == gen
end

function CharacterService:_failSpawn(player: Player, character: Model?, reason: string)
	Log.Error("CharacterService", "spawn failed", { player = player.Name, reason = reason })
	_spawnInFlight[player] = nil

	if character and _characters[player] == character then
		_characters[player] = nil
		local trove = _characterTroves[player]
		if trove then
			trove:Clean()
			_characterTroves[player] = nil
		end
		pcall(function()
			(character :: Model):Destroy()
		end)
	end

	if PlayerService:GetLifecycleState(player) ~= "Ready" then
		_spawnAttempts[player] = nil
		return
	end

	_spawnAttempts[player] = (_spawnAttempts[player] or 0) + 1
	if _spawnAttempts[player] < MAX_SPAWN_ATTEMPTS then
		CharacterService:_requestSpawn(player)
	else
		_spawnAttempts[player] = nil
		pcall(function()
			player:Kick("Character failed to spawn; please rejoin.")
		end)
	end
end

function CharacterService:_setupCharacter(player: Player, character: Model)
	if not _spawnInFlight[player] then
		-- Not ours: a character appeared without a tracked request (e.g. one
		-- arriving after leave cleared the in-flight flag). Leave it alone.
		Log.Debug("CharacterService", "untracked CharacterAdded ignored", { player = player.Name })
		return
	end
	if _characters[player] == character then
		-- Already set up this exact character.
		return
	end

	local oldTrove = _characterTroves[player]
	if oldTrove then
		oldTrove:Clean()
	end

	local gen = (_generations[player] or 0) + 1
	_generations[player] = gen
	local trove = Trove.new()
	_characterTroves[player] = trove
	_characters[player] = character

	local humanoid = character:WaitForChild("Humanoid", CharacterService.SpawnStepTimeout) :: Humanoid?
	if not stillOurs(player, character, gen) then
		return
	end
	if not humanoid or character.Parent == nil then
		CharacterService:_failSpawn(player, character, "Humanoid did not appear")
		return
	end
	if humanoid.RigType ~= _expectedRig then
		CharacterService:_failSpawn(player, character, `unsupported rig {humanoid.RigType}`)
		return
	end

	local root = character:WaitForChild("HumanoidRootPart", CharacterService.SpawnStepTimeout) :: BasePart?
	if not stillOurs(player, character, gen) then
		return
	end
	if not root or not character:IsDescendantOf(game) then
		CharacterService:_failSpawn(player, character, "HumanoidRootPart did not appear")
		return
	end

	character:SetAttribute("CharacterGeneration", gen)
	trove:Connect(humanoid.Died, function()
		onDied(player, character, gen)
	end)

	_spawnInFlight[player] = nil
	_spawnAttempts[player] = nil
	CharacterService.CharacterSpawned:Fire(player, character)
end

function CharacterService:_requestSpawn(player: Player)
	if _spawnInFlight[player] then
		return
	end
	if PlayerService:GetLifecycleState(player) ~= "Ready" then
		return
	end
	_spawnInFlight[player] = true
	task.spawn(function()
		local ok, err = pcall(function()
			player:LoadCharacterAsync()
		end)
		if not ok then
			CharacterService:_failSpawn(player, nil, `LoadCharacterAsync failed: {err}`)
		end
	end)
end

local function onPlayerReady(player: Player)
	if _playerTroves[player] then
		return
	end
	local playerTrove = Trove.new()
	_playerTroves[player] = playerTrove

	playerTrove:Connect(player.CharacterAdded, function(character: Model)
		CharacterService:_setupCharacter(player, character)
	end)

	if not _characters[player] then
		CharacterService:_requestSpawn(player)
	end
end

local function onPlayerLeaving(player: Player)
	Scheduler:Unschedule(respawnId(player))
	_characters[player] = nil
	_spawnInFlight[player] = nil
	_spawnAttempts[player] = nil
	-- _generations intentionally survives leave: monotonic across sessions.

	local charTrove = _characterTroves[player]
	if charTrove then
		charTrove:Clean()
		_characterTroves[player] = nil
	end

	local playerTrove = _playerTroves[player]
	if playerTrove then
		playerTrove:Clean()
		_playerTroves[player] = nil
	end
end

function CharacterService:GetCharacter(player: Player): Model?
	return _characters[player]
end

-- Server-owned per-session life counter; bumped for every accepted spawn and
-- stamped on the model as the replicated CharacterGeneration attribute.
function CharacterService:GetGeneration(player: Player): number
	return _generations[player] or 0
end

function CharacterService:Respawn(player: Player)
	CharacterService:_requestSpawn(player)
end

function CharacterService:OnInit()
	game:GetService("Players").CharacterAutoLoads = false

	-- The configured rig is resolved to an enum at startup: a bad config
	-- string fails this critical service's init instead of silently passing
	-- validation at runtime.
	local rig = (Enum.HumanoidRigType :: any)[GameConfig.RigType]
	if typeof(rig) ~= "EnumItem" then
		error(`CharacterService: GameConfig.RigType "{tostring(GameConfig.RigType)}" is not a valid HumanoidRigType`)
	end
	_expectedRig = rig :: Enum.HumanoidRigType

	PlayerService = Loader.GetService("PlayerService") :: any
	Scheduler = Loader.GetService("Scheduler") :: any

	Loader.ConnectLifecycle("PlayerReady", onPlayerReady)
	Loader.ConnectLifecycle("PlayerLeaving", onPlayerLeaving)
end

function CharacterService:OnStart()
	for _, player in ipairs(game:GetService("Players"):GetPlayers()) do
		if PlayerService:IsReady(player) then
			task.spawn(onPlayerReady, player)
		end
	end
end

return CharacterService
