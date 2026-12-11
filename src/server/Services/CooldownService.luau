--!strict

local CooldownService = {}
CooldownService.Name = "CooldownService"
CooldownService.Dependencies = { "TimeService", "PlayerService", "CombatantService" }

local Signal = require(game.ReplicatedStorage.Packages.Signal)
local Guard = require(game.ReplicatedStorage.Shared.Framework.Guard)
local Loader = require(game.ReplicatedStorage.Shared.Framework.Loader)
local Log = require(game.ReplicatedStorage.Shared.Framework.Log)
local CombatantModule = require(game.ReplicatedStorage.Shared.Combat.Combatant)

export type Combatant = CombatantModule.Combatant

type CooldownEntry = {
	startTime: number,
	duration: number,
	endedFired: boolean,
}

type CooldownMap = { [string]: CooldownEntry }

local _cooldowns: { [string]: CooldownMap } = {}
local TimeService: any

CooldownService.CooldownEnded = Signal.new()

local function getId(combatant: Combatant): string
	return combatant.id
end

-- Duration semantics (docs/TIME_POLICY.md): positive = timed lockout on the
-- gameplay clock; 0 = explicit no-lockout (clears any existing entry for the
-- key, never fires CooldownEnded); negative = error.
function CooldownService:Start(combatant: Combatant, key: string, duration: number)
	local k = Guard.String(key)
	local d = Guard.Number(duration)
	if d < 0 then
		error("CooldownService: duration cannot be negative")
	end

	local id = getId(combatant)
	if d == 0 then
		local combatantCooldowns = _cooldowns[id]
		if combatantCooldowns then
			combatantCooldowns[k] = nil
			if next(combatantCooldowns) == nil then
				_cooldowns[id] = nil
			end
		end
		Log.Debug("CooldownService", "Start", { combatant = id, key = k, duration = d })
		return
	end

	if not _cooldowns[id] then
		_cooldowns[id] = {}
	end

	_cooldowns[id][k] = {
		startTime = TimeService:GetMonotonic(),
		duration = d,
		endedFired = false,
	}
	Log.Debug("CooldownService", "Start", { combatant = id, key = k, duration = d })
end

function CooldownService:IsOnCooldown(combatant: Combatant, key: string): boolean
	local id = getId(combatant)
	local combatantCooldowns = _cooldowns[id]
	if not combatantCooldowns then
		return false
	end
	local entry = combatantCooldowns[key]
	if not entry then
		return false
	end
	return TimeService:GetMonotonic() - entry.startTime < entry.duration
end

function CooldownService:Remaining(combatant: Combatant, key: string): number
	local id = getId(combatant)
	local combatantCooldowns = _cooldowns[id]
	if not combatantCooldowns then
		return 0
	end
	local entry = combatantCooldowns[key]
	if not entry then
		return 0
	end

	local elapsed = TimeService:GetMonotonic() - entry.startTime
	local left = entry.duration - elapsed
	return math.max(0, left)
end

function CooldownService:Clear(combatant: Combatant, key: string)
	local id = getId(combatant)
	local combatantCooldowns = _cooldowns[id]
	if combatantCooldowns then
		combatantCooldowns[key] = nil
	end
end

local function expireCooldowns()
	local now = TimeService:GetMonotonic()
	for id, combatantCooldowns in pairs(_cooldowns) do
		for key, entry in pairs(combatantCooldowns) do
			if now - entry.startTime >= entry.duration then
				if not entry.endedFired then
					entry.endedFired = true
					CooldownService.CooldownEnded:Fire(id, key)
					Log.Debug("CooldownService", "expired", { combatant = id, key = key })
				end
				combatantCooldowns[key] = nil
			end
		end
		if next(combatantCooldowns) == nil then
			_cooldowns[id] = nil
		end
	end
end

function CooldownService:OnInit()
	TimeService = Loader.GetService("TimeService") :: any
	local CombatantService = Loader.GetService("CombatantService") :: any
	CombatantService.CombatantRemoved:Connect(function(combatant: Combatant)
		_cooldowns[combatant.id] = nil
	end)
end

function CooldownService:OnStart()
	TimeService.Heartbeat:Connect(expireCooldowns)
end

return CooldownService
