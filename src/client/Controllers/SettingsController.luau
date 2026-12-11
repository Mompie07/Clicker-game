--!strict

local SettingsController = {}
SettingsController.Name = "SettingsController"
SettingsController.Dependencies = { "DataController", "OperationController" }

local Signal = require(game.ReplicatedStorage.Packages.Signal)
local Loader = require(game.ReplicatedStorage.Shared.Framework.Loader)
local Log = require(game.ReplicatedStorage.Shared.Framework.Log)
local ActionDefs = require(game.ReplicatedStorage.Shared.Input.ActionDefs)
local ControlDefs = require(game.ReplicatedStorage.Shared.Input.ControlDefs)
local PlayerDataSchema = require(game.ReplicatedStorage.Shared.Data.PlayerDataSchema)

local _cache: any = nil
local _reverse: { [string]: { [string]: string } } = { kbm = {}, pad = {}, touch = {} }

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

local function onSettingsChanged(settings: any)
	_cache = if typeof(settings) == "table" then deepCopy(settings) else {}
	-- SanitizeControls produces a complete {kbm,pad,touch} binding per action;
	-- repairs stay in the local cache and are never sent back to the server as
	-- authoritative data.
	local controls, issues = ControlDefs.SanitizeControls(_cache.Controls)
	_cache.Controls = controls
	for _, issue in ipairs(issues) do
		Log.Warn("SettingsController", "controls sanitized", { issue = issue })
	end
	local reverse, conflicts = ControlDefs.BuildReverseMap(controls)
	_reverse = reverse
	for _, conflict in ipairs(conflicts) do
		Log.Warn("SettingsController", "binding conflict", conflict)
	end
	if typeof(_cache.Camera) ~= "table" then
		_cache.Camera = deepCopy(PlayerDataSchema.DEFAULT_DATA.Settings.Camera)
	else
		for key in pairs(PlayerDataSchema.CAMERA_SETTING_KEYS) do
			if _cache.Camera[key] == nil then
				_cache.Camera[key] = PlayerDataSchema.DEFAULT_DATA.Settings.Camera[key]
			end
		end
	end
	SettingsController.ControlsChanged:Fire()
	SettingsController.CameraChanged:Fire()
end

SettingsController.ControlsChanged = Signal.new()
SettingsController.CameraChanged = Signal.new()
-- (opId: number, accepted: boolean, reason: string?) — authoritative server
-- verdicts for requests that returned "sent". reason "unchanged" means the
-- server accepted a no-op write (the value was already current).
SettingsController.BindingResolved = Signal.new()
SettingsController.CameraResolved = Signal.new()

function SettingsController:OnInit()
	local OperationController = Loader.GetService("OperationController") :: any
	OperationController.Resolved:Connect(function(opId: number, op: string, accepted: boolean, reason: string?)
		if op == "SetControlBinding" then
			SettingsController.BindingResolved:Fire(opId, accepted, reason)
		elseif op == "SetCameraSetting" then
			SettingsController.CameraResolved:Fire(opId, accepted, reason)
		end
	end)
end

function SettingsController:OnStart()
	local DataController = Loader.GetService("DataController") :: any
	-- Observe already fires the callback immediately with the cached value;
	-- only seed the default view when nothing has been installed yet.
	DataController:Observe("Settings", onSettingsChanged)
	if DataController:Get("Settings") == nil then
		onSettingsChanged({ Controls = deepCopy(ControlDefs.DEFAULTS) })
	end
end

function SettingsController:GetControl(actionName: string, device: string): string?
	if not _cache or not _cache.Controls then
		return nil
	end
	local binding = _cache.Controls[actionName]
	if not binding then
		return nil
	end
	return binding[device]
end

function SettingsController:GetActionForKey(keyName: string, device: string): string?
	local deviceMap = _reverse[device]
	if not deviceMap then
		return nil
	end
	return deviceMap[keyName]
end

-- Returns ("sent", opId) once the request is tracked and on the wire,
-- ("noop", nil, "unchanged") when the value is already current and no
-- request is needed, ("denied", nil, reason) for local validation failures.
-- "sent" is not an outcome — the server verdict arrives on BindingResolved.
function SettingsController:SetBinding(actionName: string, device: string, keyName: string): (string, number?, string?)
	if device ~= "kbm" and device ~= "pad" and device ~= "touch" then
		return "denied", nil, "invalidDevice"
	end
	-- Touch buttons are fixed per-action UI: rebinding is explicitly
	-- unsupported, not silently persisted-and-ignored.
	if device == "touch" then
		return "denied", nil, "touchNotRebindable"
	end
	if not ActionDefs.Actions[actionName] then
		return "denied", nil, "unknownAction"
	end
	if not ControlDefs.IsAllowed(device, keyName) then
		return "denied", nil, "notAllowed"
	end
	if not _cache or not _cache.Controls then
		return "denied", nil, "notLoaded"
	end

	local current = _cache.Controls[actionName]
	if current and current[device] == keyName then
		return "noop", nil, "unchanged"
	end

	for otherAction, binding in pairs(_cache.Controls) do
		if otherAction ~= actionName and binding[device] == keyName then
			return "denied", nil, "conflict"
		end
	end

	local OperationController = Loader.GetService("OperationController") :: any
	local opId, sendErr = OperationController:Send("SetControlBinding", actionName, device, keyName)
	if not opId then
		return "denied", nil, sendErr
	end
	return "sent", opId
end

function SettingsController:GetCameraSetting(key: string): any?
	if not _cache or not _cache.Camera then
		return nil
	end
	return _cache.Camera[key]
end

-- Same receipt contract as SetBinding: "sent" | "noop" | "denied"; server
-- verdict arrives on CameraResolved.
function SettingsController:SetCameraSetting(key: string, value: any): (string, number?, string?)
	local expectedType = PlayerDataSchema.CAMERA_SETTING_KEYS[key]
	if expectedType == nil then
		return "denied", nil, "unknownKey"
	end
	if typeof(value) ~= expectedType then
		return "denied", nil, "badType"
	end
	if not _cache or not _cache.Camera then
		return "denied", nil, "notLoaded"
	end
	if _cache.Camera[key] == value then
		return "noop", nil, "unchanged"
	end

	local OperationController = Loader.GetService("OperationController") :: any
	local opId, sendErr = OperationController:Send("SetCameraSetting", key, value)
	if not opId then
		return "denied", nil, sendErr
	end
	return "sent", opId
end

return SettingsController
