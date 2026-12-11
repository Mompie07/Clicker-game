--!strict

local TimeService = {}
TimeService.Name = "TimeService"
TimeService.Dependencies = {}

local Signal = require(game.ReplicatedStorage.Packages.Signal)
local Guard = require(game.ReplicatedStorage.Shared.Framework.Guard)
local RunService = game:GetService("RunService")

local _gameTime: number = 0
local _lastScaledDt: number = 0
local _timeScale: number = 1
local _lastRaw: number = 0

TimeService.Heartbeat = Signal.new()

--[[
	Clock domains (docs/TIME_POLICY.md is the contract):
	- Gameplay / scaled (GetMonotonic, Heartbeat scaledDt): advances by
	  scaledDt. Use for statuses, cooldowns, resource regen, move phases,
	  hitbox windows, input buffer/charge/combo timing, respawn, and ragdoll
	  session durations.
	- Real / unscaled (GetUnscaled, Heartbeat rawDt): real wall-clock time.
	  Use for anything timing real physical motion (dash session
	  timing/bounds, impulse/knockback lifetimes), anti-cheat, rate limits,
	  debounces, playtime, and all client clocks.
	Never compare an os.clock() timestamp with a gameplay-clock timestamp.
	SetTimeScale is a dev/debug tool only — slow-mo is not a shipping feature.
--]]

export type ClockDomain = "Gameplay" | "Real"

TimeService.ClockDomains = {
	Gameplay = "Gameplay" :: ClockDomain,
	Real = "Real" :: ClockDomain,
}

function TimeService:GetMonotonic(): number
	-- Gameplay-scaled monotonic time.
	return _gameTime
end

function TimeService:GetUnscaled(): number
	-- Real wall-clock time; unaffected by time scale.
	return os.clock()
end

function TimeService:GetDeltaTime(): number
	return _lastScaledDt
end

function TimeService:GetTimeScale(): number
	return _timeScale
end

function TimeService:SetTimeScale(scale: number)
	Guard.Number(scale)
	if scale < 0 then
		error("TimeService: time scale cannot be negative")
	end
	_timeScale = scale
end

function TimeService:OnStart()
	_lastRaw = os.clock()

	RunService.Heartbeat:Connect(function(_: number)
		local now = os.clock()
		local rawDt = now - _lastRaw
		_lastRaw = now

		local scaledDt = rawDt * _timeScale
		_gameTime += scaledDt
		_lastScaledDt = scaledDt

		TimeService.Heartbeat:Fire(scaledDt, rawDt)
	end)
end

return TimeService
