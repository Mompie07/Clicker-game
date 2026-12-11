--!strict

local AnimationService = {}
AnimationService.Name = "AnimationService"
AnimationService.Dependencies = { "CombatantService", "CharacterService" }

local Trove = require(game.ReplicatedStorage.Packages.Trove)
local Signal = require(game.ReplicatedStorage.Packages.Signal)
local Loader = require(game.ReplicatedStorage.Shared.Framework.Loader)
local Log = require(game.ReplicatedStorage.Shared.Framework.Log)
local AnimationDefs = require(game.ReplicatedStorage.Shared.Animation.AnimationDefs)
local CombatantModule = require(game.ReplicatedStorage.Shared.Combat.Combatant)

export type Combatant = CombatantModule.Combatant
export type AnimationOverrides = AnimationDefs.AnimationOverrides

export type AnimationCache = {
	trove: any,
	tracks: { [string]: AnimationTrack },
	humanoid: Humanoid?,
	animator: Animator?,
	combatantId: string,
}

type TrackRecord = {
	combatant: Combatant,
	track: AnimationTrack,
	key: string,
}

local _caches: { [string]: AnimationCache } = {}
local _lastTrack: { [string]: TrackRecord } = {}

AnimationService.TrackPlayed = Signal.new()

local function parsePriority(name: string): Enum.AnimationPriority?
	return (Enum.AnimationPriority :: any)[name]
end

local function normalizeId(raw: string): string
	if string.sub(raw, 1, 13) == "rbxassetid://" then
		return raw
	end
	local digits = string.match(raw, "^%s*(%d+)%s*$")
	if digits then
		return "rbxassetid://" .. digits
	end
	return raw
end

local function getAnimator(humanoid: Humanoid?): Animator?
	if not humanoid then
		return nil
	end
	local animator = humanoid:FindFirstChildOfClass("Animator") :: Animator?
	if not animator then
		local created = Instance.new("Animator")
		created.Parent = humanoid
		animator = created
	end
	return animator
end

local function ensureCache(combatant: Combatant): AnimationCache?
	local id = combatant.id
	local existing = _caches[id]
	if existing then
		return existing
	end

	local humanoid = combatant.humanoid
	if not humanoid then
		return nil
	end

	local trove = Trove.new()
	local cache: AnimationCache = {
		trove = trove,
		tracks = {},
		humanoid = humanoid,
		animator = getAnimator(humanoid),
		combatantId = id,
	}

	_caches[id] = cache
	return cache
end

local function getDef(key: string): AnimationDefs.AnimationDef?
	if typeof(key) ~= "string" or #key == 0 then
		Log.Warn("AnimationService", "invalid animation key", { key = tostring(key) })
		return nil
	end
	local def = AnimationDefs.Get(key)
	if not def then
		Log.Warn("AnimationService", "unknown animation key", { key = key })
		return nil
	end
	return def
end

local function refreshAnimator(cache: AnimationCache): Animator?
	if not cache.humanoid or not cache.humanoid.Parent then
		return nil
	end
	local animator = getAnimator(cache.humanoid)
	cache.animator = animator
	return animator
end

local function loadTrack(cache: AnimationCache, key: string, def: AnimationDefs.AnimationDef): AnimationTrack?
	local animator = cache.animator
	if not animator or not animator.Parent then
		animator = refreshAnimator(cache)
	end
	if not animator then
		Log.Debug("AnimationService", "cannot load track without Animator", { combatantId = cache.combatantId })
		return nil
	end

	if def.id == "0" then
		Log.Trace("AnimationService", "placeholder animation skipped", { key = key })
		return nil
	end

	local anim = Instance.new("Animation")
	anim.AnimationId = normalizeId(def.id)
	cache.trove:Add(anim)

	local liveAnimator = animator
	local ok, track = pcall(function(): AnimationTrack
		return liveAnimator:LoadAnimation(anim)
	end)
	if not ok or not track then
		Log.Warn("AnimationService", "failed to load animation", { key = key, defId = def.id })
		return nil
	end

	local priority = parsePriority(def.priority)
	if priority then
		track.Priority = priority
	end
	track.Looped = def.loop

	cache.tracks[key] = track
	return track
end

local function applyOverrides(track: AnimationTrack, def: AnimationDefs.AnimationDef, overrides: AnimationOverrides?)
	local speed = if overrides and overrides.speed ~= nil then overrides.speed :: number else def.speed
	local weight = if overrides and overrides.weight ~= nil then overrides.weight :: number else def.weight
	local fadeTime = if overrides and overrides.fadeTime ~= nil then overrides.fadeTime :: number else def.fadeTime
	local loop = if overrides and overrides.loop ~= nil then overrides.loop :: boolean else def.loop
	local priorityName = if overrides and overrides.priority ~= nil then overrides.priority :: string else def.priority

	local priority = parsePriority(priorityName)
	if priority then
		track.Priority = priority
	end
	track.Looped = loop
	track:AdjustSpeed(speed)
	track:AdjustWeight(weight, fadeTime)

	return fadeTime, weight, speed
end

function AnimationService:Play(combatant: Combatant, key: string, overrides: AnimationOverrides?): AnimationTrack?
	if not combatant or not combatant.id then
		Log.Debug("AnimationService", "invalid combatant", { key = key })
		return nil
	end

	local def = getDef(key)
	if not def then
		return nil
	end

	if not combatant.humanoid or combatant.humanoid.Health <= 0 then
		Log.Debug("AnimationService", "combatant is not alive", { combatant = combatant.id, key = key })
		return nil
	end

	local cache = ensureCache(combatant)
	if not cache then
		Log.Debug("AnimationService", "could not create animation cache", { combatant = combatant.id })
		return nil
	end

	local track: AnimationTrack? = cache.tracks[key]
	if not track then
		track = loadTrack(cache, key, def)
	end
	if not track then
		return nil
	end

	local fadeTime, weight, speed = applyOverrides(track, def, overrides)
	track:Play(fadeTime, weight, speed)

	_lastTrack[combatant.id] = { combatant = combatant, track = track, key = key }
	AnimationService.TrackPlayed:Fire(combatant, key, track)
	Log.Debug("AnimationService", "play", { combatant = combatant.id, key = key })
	return track
end

function AnimationService:Stop(combatant: Combatant, key: string?, fadeTime: number?)
	if not combatant or not combatant.id then
		return
	end

	local cache = _caches[combatant.id]
	if not cache then
		return
	end

	fadeTime = fadeTime or 0.1

	if key then
		local track = cache.tracks[key]
		if track then
			track:Stop(fadeTime)
			Log.Debug("AnimationService", "stop", { combatant = combatant.id, key = key })
		end
		return
	end

	for _, track in pairs(cache.tracks) do
		track:Stop(fadeTime)
	end
end

function AnimationService:StopAll(combatant: Combatant)
	if not combatant or not combatant.id then
		return
	end
	self:Stop(combatant, nil, 0.1)
	_lastTrack[combatant.id] = nil
end

function AnimationService:GetTrack(combatant: Combatant, key: string): AnimationTrack?
	if not combatant or not combatant.id then
		return nil
	end
	local cache = _caches[combatant.id]
	if not cache then
		return nil
	end
	return cache.tracks[key]
end

function AnimationService:GetLastTrack(combatant: Combatant): AnimationTrack?
	if not combatant or not combatant.id then
		return nil
	end
	local record = _lastTrack[combatant.id]
	if not record then
		return nil
	end
	return record.track
end

local function onCombatantRegistered(combatant: Combatant)
	ensureCache(combatant)
end

local function onCombatantDied(combatant: Combatant)
	AnimationService:StopAll(combatant)
end

local function onCombatantRemoved(combatant: Combatant)
	local id = combatant.id
	local cache = _caches[id]
	if cache then
		for _, track in pairs(cache.tracks) do
			track:Stop(0)
		end
		cache.trove:Clean()
		_caches[id] = nil
	end
	_lastTrack[id] = nil
end

function AnimationService:OnInit()
	local validationError = AnimationDefs.Validate()
	if validationError then
		error(`AnimationService: {validationError}`)
	end

	local CombatantService = Loader.GetService("CombatantService") :: any

	CombatantService.CombatantRegistered:Connect(onCombatantRegistered)
	CombatantService.CombatantDied:Connect(onCombatantDied)
	CombatantService.CombatantRemoved:Connect(onCombatantRemoved)
end

function AnimationService:OnStart()
	local CombatantService = Loader.GetService("CombatantService") :: any

	for _, combatant in ipairs(CombatantService:GetAll()) do
		onCombatantRegistered(combatant)
	end
end

return AnimationService
