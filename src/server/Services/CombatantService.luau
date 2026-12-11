--!strict

local CombatantService = {}
CombatantService.Name = "CombatantService"
CombatantService.Dependencies = { "PlayerService", "CharacterService" }
CombatantService.LifecycleListeners = { "CharacterSpawned", "CharacterDied", "PlayerLeaving" }
CombatantService.Critical = true

local CollectionService = game:GetService("CollectionService")

local Signal = require(game.ReplicatedStorage.Packages.Signal)
local Loader = require(game.ReplicatedStorage.Shared.Framework.Loader)
local Log = require(game.ReplicatedStorage.Shared.Framework.Log)
local CombatantModule = require(game.ReplicatedStorage.Shared.Combat.Combatant)

export type Combatant = CombatantModule.Combatant

local _registry: { [string]: Combatant } = {}
local _byModel: { [Model]: Combatant } = {}
local _byPlayer: { [Player]: Combatant } = {}
local _byFaction: { [string]: { [string]: Combatant } } = {}
local _byKind: { [string]: { [string]: Combatant } } = {}
local _dead: { [string]: boolean } = {}
local _deathSource: { [string]: string? } = {}
local _npcConns: { [string]: { RBXScriptConnection } } = {}

CombatantService.CombatantRegistered = Signal.new()
CombatantService.CombatantDied = Signal.new()
CombatantService.CombatantRemoved = Signal.new()

local CharacterService: any

local function addToIndex(index: { [string]: { [string]: Combatant } }, key: string, combatant: Combatant)
	local bucket = index[key]
	if not bucket then
		bucket = {}
		index[key] = bucket
	end
	bucket[combatant.id] = combatant
end

local function removeFromIndex(index: { [string]: { [string]: Combatant } }, key: string, id: string)
	local bucket = index[key]
	if not bucket then
		return
	end
	bucket[id] = nil
	if next(bucket) == nil then
		index[key] = nil
	end
end

function CombatantService:RegisterPlayer(player: Player, faction: string?)
	local combatant = CombatantModule.fromPlayer(player, faction, CharacterService:GetGeneration(player))
	self:_store(combatant)
	_dead[combatant.id] = nil
	_deathSource[combatant.id] = nil
	CombatantService.CombatantRegistered:Fire(combatant)
end

function CombatantService:RegisterNpc(
	model: Model,
	kind: "npc" | "summon" | "dummy",
	faction: string,
	owner: Combatant?
): Combatant
	local combatant = CombatantModule.fromModel(model, kind, faction, owner)
	self:_store(combatant)
	_dead[combatant.id] = nil
	_deathSource[combatant.id] = nil
	-- Non-player combatants have no CharacterService lifecycle, so this
	-- service owns their engine death signal and routes it through the same
	-- funnel as player deaths (invariant 3). It also owns cleanup when the
	-- model is removed: a destroyed NPC model deregisters its combatant,
	-- which clears the id-keyed health/resource records via CombatantRemoved.
	local conns: { RBXScriptConnection } = {}
	local humanoid = combatant.humanoid
	if humanoid then
		table.insert(
			conns,
			humanoid.Died:Connect(function()
				CombatantService:MarkDied(combatant, nil)
			end)
		)
	end
	table.insert(
		conns,
		model.Destroying:Connect(function()
			CombatantService:Deregister(combatant)
		end)
	)
	_npcConns[combatant.id] = conns
	CombatantService.CombatantRegistered:Fire(combatant)
	return combatant
end

function CombatantService:_store(combatant: Combatant)
	local existing = _registry[combatant.id]
	if existing then
		_byModel[existing.model :: Model] = nil
		if existing.model and existing.model ~= combatant.model then
			pcall(function()
				CollectionService:RemoveTag(existing.model :: Model, CombatantModule.MODEL_TAG)
			end)
		end
		if existing.player then
			_byPlayer[existing.player] = nil
		end
		removeFromIndex(_byFaction, existing.faction, existing.id)
		removeFromIndex(_byKind, existing.kind, existing.id)
		local conns = _npcConns[existing.id]
		if conns then
			for _, conn in ipairs(conns) do
				conn:Disconnect()
			end
			_npcConns[existing.id] = nil
		end
	end

	_registry[combatant.id] = combatant
	if combatant.model then
		_byModel[combatant.model :: Model] = combatant
		CollectionService:AddTag(combatant.model :: Model, CombatantModule.MODEL_TAG)
	end
	if combatant.player then
		_byPlayer[combatant.player] = combatant
	end
	addToIndex(_byFaction, combatant.faction, combatant)
	addToIndex(_byKind, combatant.kind, combatant)

	-- Replacement teardown order is explicit: the new combatant is fully
	-- indexed, then CombatantRemoved(old) fires, and Registered(new) fires in
	-- RegisterPlayer/RegisterNpc after _store returns. Player ids collide
	-- across generations, so Removed listeners must stay synchronous and
	-- non-yielding — deferred cleanup would run after Registered(new) and
	-- wipe the replacement's id-keyed state.
	if existing then
		CombatantService.CombatantRemoved:Fire(existing)
	end
end

-- Deregister only removes the *currently registered* object: a stale
-- combatant (e.g. character A's record after B spawned) is a no-op with a
-- debug log, never a hard error. Returns true when a removal happened.
function CombatantService:Deregister(combatant: Combatant): boolean
	if _registry[combatant.id] ~= combatant then
		Log.Debug("CombatantService", "stale Deregister ignored", { id = combatant.id })
		return false
	end
	_registry[combatant.id] = nil
	if combatant.model then
		_byModel[combatant.model :: Model] = nil
		pcall(function()
			CollectionService:RemoveTag(combatant.model :: Model, CombatantModule.MODEL_TAG)
		end)
	end
	if combatant.player then
		_byPlayer[combatant.player] = nil
	end
	removeFromIndex(_byFaction, combatant.faction, combatant.id)
	removeFromIndex(_byKind, combatant.kind, combatant.id)
	_dead[combatant.id] = nil
	_deathSource[combatant.id] = nil
	local conns = _npcConns[combatant.id]
	if conns then
		for _, conn in ipairs(conns) do
			conn:Disconnect()
		end
		_npcConns[combatant.id] = nil
	end
	CombatantService.CombatantRemoved:Fire(combatant)
	return true
end

function CombatantService:Get(id: string): Combatant?
	return _registry[id]
end

function CombatantService:GetAll(): { Combatant }
	local out: { Combatant } = {}
	for _, combatant in pairs(_registry) do
		table.insert(out, combatant)
	end
	return out
end

function CombatantService:GetByKind(kind: string): { Combatant }
	local out: { Combatant } = {}
	local bucket = _byKind[kind]
	if not bucket then
		return out
	end
	for _, combatant in pairs(bucket) do
		table.insert(out, combatant)
	end
	return out
end

function CombatantService:GetByFaction(faction: string): { Combatant }
	local out: { Combatant } = {}
	local bucket = _byFaction[faction]
	if not bucket then
		return out
	end
	for _, combatant in pairs(bucket) do
		table.insert(out, combatant)
	end
	return out
end

function CombatantService:GetByModel(model: Model): Combatant?
	return _byModel[model]
end

function CombatantService:GetByPart(part: BasePart): Combatant?
	local current: Instance? = part
	while current do
		if current:IsA("Model") then
			local combatant = _byModel[current :: Model]
			if combatant then
				return combatant
			end
		end
		current = current.Parent
	end
	return nil
end

function CombatantService:GetByPlayer(player: Player): Combatant?
	return _byPlayer[player]
end

-- True when `combatant` is the exact object currently registered under its
-- id — the stale-reference check for identity-sensitive callers.
function CombatantService:IsCurrent(combatant: Combatant): boolean
	return _registry[combatant.id] == combatant
end

-- Canonical id for a player's combatant (stable across generations). Prefer
-- this over hand-building "player_..UserId" or manufacturing combatants.
function CombatantService:GetPlayerCombatantId(player: Player): string
	return "player_" .. tostring(player.UserId)
end

-- A combatant that has been marked dead is never alive, even if its humanoid
-- mirror still reads positive (external MarkDied, pre-mirror window): liveness
-- must never report both alive and dead (invariant 16).
function CombatantService:IsAlive(combatant: Combatant): boolean
	return not _dead[combatant.id] and CombatantModule.isAlive(combatant)
end

function CombatantService:IsDead(combatant: Combatant): boolean
	return _dead[combatant.id] == true
end

function CombatantService:GetRootPart(combatant: Combatant): BasePart?
	return CombatantModule.getRootPart(combatant)
end

function CombatantService:GetHumanoid(combatant: Combatant): Humanoid?
	return combatant.humanoid
end

function CombatantService:GetPlayer(combatant: Combatant): Player?
	return combatant.player
end

function CombatantService:GetFaction(combatant: Combatant): string
	return combatant.faction
end

function CombatantService:GetOwner(combatant: Combatant): Combatant?
	return combatant.owner
end

function CombatantService:MarkDied(combatant: Combatant, source: string?)
	-- A stale combatant (previous generation object under a colliding id)
	-- must not mark the current registration dead.
	local current = _registry[combatant.id]
	if current ~= nil and current ~= combatant then
		Log.Debug("CombatantService", "stale MarkDied ignored", { id = combatant.id })
		return
	end
	-- Strict first-source-wins: a second MarkDied never changes the
	-- recorded attribution nor refires the notification.
	if _dead[combatant.id] then
		return
	end

	_dead[combatant.id] = true
	_deathSource[combatant.id] = source
	CombatantService.CombatantDied:Fire(combatant, source)
end

local function onCharacterSpawned(player: Player, _character: Model)
	CombatantService:RegisterPlayer(player)
end

local function onCharacterDied(_player: Player, character: Model)
	-- Resolve by the dying model, not the player: a late CharacterDied for
	-- life A must not mark replacement life B dead.
	local combatant = _byModel[character]
	if not combatant then
		return
	end
	CombatantService:MarkDied(combatant, nil)
end

local function onPlayerLeaving(player: Player)
	local combatant = _byPlayer[player]
	if combatant then
		CombatantService:Deregister(combatant)
	end
end

function CombatantService:OnInit()
	CharacterService = Loader.GetService("CharacterService") :: any

	Loader.ConnectLifecycle("CharacterSpawned", onCharacterSpawned)
	Loader.ConnectLifecycle("CharacterDied", onCharacterDied)
	Loader.ConnectLifecycle("PlayerLeaving", onPlayerLeaving)
end

return CombatantService
