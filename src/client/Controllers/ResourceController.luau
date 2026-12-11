--!strict

local ResourceController = {}
ResourceController.Name = "ResourceController"

local Net = require(game.ReplicatedStorage.Shared.Framework.Net)
local Log = require(game.ReplicatedStorage.Shared.Framework.Log)
local Signal = require(game.ReplicatedStorage.Packages.Signal)
local ResourceDefs = require(game.ReplicatedStorage.Shared.Resources.ResourceDefs)
local ResourceSyncProtocol = require(game.ReplicatedStorage.Shared.Resources.ResourceSyncProtocol)

local RunService = game:GetService("RunService")
local Players = game:GetService("Players")

-- Display entries carry the smoothing-internal `_current`/`_max` (value at the
-- moment the last snapshot landed) alongside the lerped visible values.
type DisplayEntry = { current: number, max: number, _current: number?, _max: number? }

local _target: ResourceDefs.ResourceSnapshot = {}
local _display: { [string]: DisplayEntry } = {}
local _observers: { [string]: { [number]: (current: number, max: number) -> () } } = {}
local _nextObserverId = 0
local _loaded = false
local _syncAt = 0
local _appliedGen = 0
local _REPLICATION_INTERVAL = 0.1

local function lerp(a: number, b: number, t: number): number
	return a + (b - a) * t
end

ResourceController.Changed = Signal.new()
ResourceController.Loaded = Signal.new()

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

-- Each observer runs under pcall and sees the notification once; a throw is
-- logged, never propagated — it cannot block the rest of the snapshot or the
-- other observers. The callback list is captured up front and live membership
-- is checked at call time: unsubscribing mid-notification takes effect
-- immediately, subscribing mid-notification does not fire for it.
local function fireObservers(resourceType: string, current: number, max: number)
	local callbacks = _observers[resourceType]
	if not callbacks then
		return
	end
	local captured: { { id: number, cb: (current: number, max: number) -> () } } = {}
	for id, cb in pairs(callbacks) do
		table.insert(captured, { id = id, cb = cb })
	end
	table.sort(captured, function(a, b)
		return a.id < b.id
	end)
	for _, entry in ipairs(captured) do
		local live = _observers[resourceType]
		if live and live[entry.id] ~= nil then
			local ok, err = pcall(function()
				entry.cb(current, max)
			end)
			if not ok then
				Log.Warn("ResourceController", "observer error", { resource = resourceType, err = tostring(err) })
			end
		end
	end
end

local function updateDisplay()
	local now = os.clock()
	local alpha = math.clamp((now - _syncAt) / _REPLICATION_INTERVAL, 0, 1)
	local changed = false

	for resourceType, target in pairs(_target) do
		if target == nil then
			continue
		end
		local prev = _display[resourceType]
		if not prev then
			prev = { current = target.current, max = target.max }
			_display[resourceType] = prev
		end
		local newCurrent = lerp(prev.current, target.current, alpha)
		local newMax = lerp(prev.max, target.max, alpha)
		if math.abs(newCurrent - (prev._current or prev.current)) > 0.001 then
			prev.current = newCurrent
			changed = true
		end
		if math.abs(newMax - (prev._max or prev.max)) > 0.001 then
			prev.max = newMax
			changed = true
		end
	end

	return changed
end

-- The server-owned CharacterGeneration of the live character, or nil while
-- none is readable — same rule as combat input: when we cannot know the
-- generation we cannot filter on it.
local function currentGen(): number?
	local character = Players.LocalPlayer and Players.LocalPlayer.Character
	if not character then
		return nil
	end
	local gen = character:GetAttribute("CharacterGeneration")
	if typeof(gen) == "number" and gen > 0 then
		return gen
	end
	return nil
end

function ResourceController:OnInit()
	Net.OnClientEvent("ResourceSync", function(payload: any)
		local gen, snapshot, err = ResourceSyncProtocol.Validate(payload)
		if not snapshot then
			Log.Warn("ResourceController", "malformed ResourceSync", { err = err })
			return
		end

		local accept, dropReason = ResourceSyncProtocol.Decide(gen, currentGen())
		if not accept then
			Log.Debug("ResourceController", "ResourceSync dropped", { reason = dropReason, gen = gen })
			return
		end

		local now = os.clock()
		_target = deepCopy(snapshot) :: ResourceDefs.ResourceSnapshot
		_syncAt = now

		-- A new generation is a new life: display snaps to the fresh target
		-- instead of lerping from the dead life's values.
		if gen ~= nil and gen ~= _appliedGen then
			_appliedGen = gen
			_display = {}
		end

		for resourceType, data in pairs(_target) do
			if data then
				local prev = _display[resourceType]
				if prev then
					prev._current = prev.current
					prev._max = prev.max
				else
					_display[resourceType] = {
						current = data.current,
						max = data.max,
					}
				end
			end
		end

		if not _loaded then
			_loaded = true
			ResourceController.Loaded:Fire()
		end

		for resourceType, data in pairs(_target) do
			if data then
				fireObservers(resourceType, data.current, data.max)
				ResourceController.Changed:Fire(resourceType, data.current, data.max)
			end
		end
	end)

	RunService.Heartbeat:Connect(updateDisplay)
end

function ResourceController:Get(resourceType: string): number?
	local data = _display[resourceType]
	if not data then
		return nil
	end
	return data.current
end

function ResourceController:GetMax(resourceType: string): number?
	local data = _display[resourceType]
	if not data then
		return nil
	end
	return data.max
end

function ResourceController:GetSnapshot(): ResourceDefs.ResourceSnapshot
	return deepCopy(_display) :: ResourceDefs.ResourceSnapshot
end

function ResourceController:GetTarget(resourceType: string): number?
	local data = _target[resourceType]
	if not data then
		return nil
	end
	return data.current
end

function ResourceController:GetTargetMax(resourceType: string): number?
	local data = _target[resourceType]
	if not data then
		return nil
	end
	return data.max
end

function ResourceController:Observe(resourceType: string, callback: (current: number, max: number) -> ()): () -> ()
	_observers[resourceType] = _observers[resourceType] or {}
	_nextObserverId += 1
	local id = _nextObserverId
	_observers[resourceType][id] = callback
	local data = _target[resourceType]
	if data then
		callback(data.current, data.max)
	end
	return function()
		local callbacks = _observers[resourceType]
		if callbacks then
			callbacks[id] = nil
		end
	end
end

return ResourceController
