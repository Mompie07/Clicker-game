--!strict

-- Shared lazy lookup for Roblox's PlayerModule ControlModule controls object.
-- PlayerModule is a Roblox-generated LocalScript under PlayerScripts; it may not
-- exist yet when a controller first asks, so lookups are retried until found.
-- Once resolved, the controls object is cached for the session.

local Players = game:GetService("Players")
local _localPlayer = Players.LocalPlayer

local _controls: any?
local _playerModule: ModuleScript?

local function getPlayerModule(): ModuleScript?
	if _playerModule then
		return _playerModule
	end
	if not _localPlayer then
		return nil
	end
	local playerScripts = _localPlayer:FindFirstChild("PlayerScripts")
	if not playerScripts then
		return nil
	end
	local mod = playerScripts:FindFirstChild("PlayerModule")
	if mod and mod:IsA("ModuleScript") then
		_playerModule = mod
	end
	return _playerModule
end

local PlayerModuleAccess = {}

-- Returns the ControlModule "controls" object (has :GetMoveVector(), :Enable(),
-- :Disable()), or nil while PlayerModule is unavailable.
function PlayerModuleAccess.GetControls(): any?
	if _controls then
		return _controls
	end
	local mod = getPlayerModule()
	if not mod then
		return nil
	end
	-- require() of the Roblox module can fail while it is still initializing;
	-- this is the one place a failed require is an expected condition.
	local ok, playerModule = pcall(require, mod)
	if not ok or not playerModule then
		return nil
	end
	if typeof(playerModule.GetControls) ~= "function" then
		return nil
	end
	_controls = playerModule:GetControls()
	return _controls
end

return PlayerModuleAccess
