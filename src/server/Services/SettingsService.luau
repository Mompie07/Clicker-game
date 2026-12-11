--!strict

local SettingsService = {}
SettingsService.Name = "SettingsService"
SettingsService.Dependencies = { "PlayerService", "DataService" }
SettingsService.LifecycleListeners = { "PlayerLeaving" }

local Signal = require(game.ReplicatedStorage.Packages.Signal)
local Loader = require(game.ReplicatedStorage.Shared.Framework.Loader)
local Log = require(game.ReplicatedStorage.Shared.Framework.Log)
local Net = require(game.ReplicatedStorage.Shared.Framework.Net)
local Guard = require(game.ReplicatedStorage.Shared.Framework.Guard)
local ActionDefs = require(game.ReplicatedStorage.Shared.Input.ActionDefs)
local ControlDefs = require(game.ReplicatedStorage.Shared.Input.ControlDefs)
local PlayerDataSchema = require(game.ReplicatedStorage.Shared.Data.PlayerDataSchema)
local OperationDefs = require(game.ReplicatedStorage.Shared.Net.OperationDefs)
local OperationLedger = require(game.ReplicatedStorage.Shared.Net.OperationLedger)

SettingsService.BindingChanged = Signal.new()
SettingsService.CameraSettingChanged = Signal.new()
-- Spec observability seam: fires once per produced or replayed result.
SettingsService.OperationResulted = Signal.new()

-- At-most-once execution per (player, opId) for the life of the session.
-- Bounded per player; entries die with the session on PlayerLeaving.
local OP_DEDUP_CAPACITY = 64
local _dedup = OperationLedger.newDedup(OP_DEDUP_CAPACITY)

local function sendOpResult(player: Player, result: OperationDefs.OpResult)
	Net.FireClient("OperationResult", player, result)
	SettingsService.OperationResulted:Fire(player, result)
	if not result.accepted then
		Log.Debug("SettingsService", "operation denied", {
			player = player.Name,
			op = result.op,
			opId = result.opId,
			reason = result.reason,
		})
	end
end

-- Shared dedup/result pipeline for opId-bearing requests: a replay of an
-- already-processed opId re-sends the recorded verdict (replayed = true)
-- without re-executing, a cross-op opId reuse is rejected "opIdReused", and
-- a throwing exec resolves as rejected "internalError" rather than silently
-- dropping the request. Returns the result and whether it was a replay.
local function dispatchOp(
	player: Player,
	opId: number,
	op: OperationDefs.OpName,
	exec: () -> (boolean, string?)
): (OperationDefs.OpResult, boolean)
	local result, replayed, execErr = _dedup:Resolve(player, opId, op, exec)
	if execErr ~= nil then
		Log.Error("SettingsService", "operation threw", {
			player = player.Name,
			op = op,
			opId = opId,
			err = tostring(execErr),
		})
	end
	sendOpResult(player, result)
	return result, replayed
end

local function isDevice(v: any): string
	local s = Guard.String(v)
	if s ~= "kbm" and s ~= "pad" and s ~= "touch" then
		error(`SettingsService: invalid device "{s}"`)
	end
	return s
end

function SettingsService:SetBinding(
	player: Player,
	actionName: string,
	device: string,
	keyName: string
): (boolean, string?)
	if not ActionDefs.Actions[actionName] then
		return false, "unknown action"
	end

	-- Touch buttons are fixed per-action UI, not remappable keys: reject
	-- rebinding explicitly rather than silently persisting a binding the
	-- touch controls never read.
	if device == "touch" then
		return false, "touchNotRebindable"
	end

	if ControlDefs.IsReserved(device, keyName) then
		return false, "reserved"
	end

	if not ControlDefs.IsAllowed(device, keyName) then
		return false, "not allowed"
	end

	local PlayerService = Loader.GetService("PlayerService") :: any
	if not PlayerService:IsReady(player) then
		return false, "not ready"
	end

	local DataService = Loader.GetService("DataService") :: any
	if not DataService:IsLoaded(player) then
		return false, "not loaded"
	end

	local settings = DataService:Get(player, "Settings")
	local currentBinding = settings.Controls[actionName]
	if currentBinding and currentBinding[device] == keyName then
		return true, "unchanged"
	end
	for otherAction, otherBinding in pairs(settings.Controls) do
		if otherAction ~= actionName and otherBinding[device] == keyName then
			return false, "conflict"
		end
	end

	DataService:Update(player, "Settings", function(s)
		s.Controls[actionName][device] = keyName
	end)

	SettingsService.BindingChanged:Fire(player, actionName, device, keyName)
	Log.Debug(
		"SettingsService",
		"bind changed",
		{ player = player.Name, actionName = actionName, device = device, keyName = keyName }
	)
	return true, nil
end

function SettingsService:SetCameraSetting(player: Player, key: string, value: boolean): (boolean, string?)
	local expectedType = PlayerDataSchema.CAMERA_SETTING_KEYS[key]
	if expectedType == nil then
		return false, "unknown key"
	end
	if typeof(value) ~= expectedType then
		return false, "bad type"
	end

	local PlayerService = Loader.GetService("PlayerService") :: any
	if not PlayerService:IsReady(player) then
		return false, "not ready"
	end

	local DataService = Loader.GetService("DataService") :: any
	if not DataService:IsLoaded(player) then
		return false, "not loaded"
	end

	local settings = DataService:Get(player, "Settings")
	if typeof(settings.Camera) == "table" and settings.Camera[key] == value then
		return true, "unchanged"
	end

	DataService:Update(player, "Settings", function(s)
		if typeof(s.Camera) ~= "table" then
			s.Camera = {}
		end
		s.Camera[key] = value
	end)

	SettingsService.CameraSettingChanged:Fire(player, key, value)
	Log.Debug("SettingsService", "camera setting changed", { player = player.Name, key = key, value = value })
	return true, nil
end

-- Request pipeline entry points (remote handlers and specs): run the full
-- dedup + result pipeline for one opId-bearing request. Direct callers that
-- do not need wire semantics keep using SetBinding/SetCameraSetting.
function SettingsService:HandleBindingRequest(
	player: Player,
	opId: number,
	actionName: string,
	device: string,
	keyName: string
): (OperationDefs.OpResult, boolean)
	return dispatchOp(player, opId, "SetControlBinding", function()
		return self:SetBinding(player, actionName, device, keyName)
	end)
end

function SettingsService:HandleCameraRequest(
	player: Player,
	opId: number,
	key: string,
	value: boolean
): (OperationDefs.OpResult, boolean)
	return dispatchOp(player, opId, "SetCameraSetting", function()
		return self:SetCameraSetting(player, key, value)
	end)
end

function SettingsService:OnInit()
	Loader.ConnectLifecycle("PlayerLeaving", function(player: Player)
		_dedup:Drop(player)
	end)

	Net.On("SetControlBinding", function(player: Player, actionArg: any, deviceArg: any, keyNameArg: any, opIdArg: any)
		local ok, actionName, device, keyName, opId = pcall(function()
			return Guard.String(actionArg),
				isDevice(deviceArg),
				Guard.String(keyNameArg),
				Guard.IntegerInRange(opIdArg, 1, OperationDefs.MaxOpId)
		end)
		if not ok then
			Log.Warn("SettingsService", "invalid SetControlBinding", { player = player.Name, err = actionName })
			return
		end

		self:HandleBindingRequest(player, opId, actionName, device, keyName)
	end)

	Net.On("SetCameraSetting", function(player: Player, keyArg: any, valueArg: any, opIdArg: any)
		local ok, key, value, opId = pcall(function()
			return Guard.String(keyArg),
				Guard.Boolean(valueArg),
				Guard.IntegerInRange(opIdArg, 1, OperationDefs.MaxOpId)
		end)
		if not ok then
			Log.Warn("SettingsService", "invalid SetCameraSetting", { player = player.Name, err = key })
			return
		end

		self:HandleCameraRequest(player, opId, key, value)
	end)
end

return SettingsService
