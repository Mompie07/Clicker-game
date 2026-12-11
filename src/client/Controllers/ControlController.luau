--!strict

local ControlController = {}
ControlController.Name = "ControlController"
ControlController.Dependencies = { "StateController" }

local Loader = require(game.ReplicatedStorage.Shared.Framework.Loader)
local PlayerModuleAccess = require(script.Parent.Input.PlayerModuleAccess)

local Players = game:GetService("Players")
local _localPlayer = Players.LocalPlayer

local _disabled = false
local _stateController: any = nil
local _suppressReasons: { [any]: string } = {}

local function getControls(): any?
	return PlayerModuleAccess.GetControls()
end

local function isSuppressed(): boolean
	return next(_suppressReasons) ~= nil
end

local function shouldDisable(StateController: any): boolean
	return StateController:HasStatus("Stunned")
		or StateController:HasStatus("Ragdolled")
		or StateController:HasStatus("Rooted")
		or isSuppressed()
end

local function evaluate(StateController: any)
	local controls = getControls()
	if not controls then
		return
	end

	local wantsDisabled = shouldDisable(StateController)
	if wantsDisabled == _disabled then
		return
	end

	if wantsDisabled then
		controls:Disable()
		_disabled = true
	else
		controls:Enable()
		_disabled = false
	end
end

-- Pushes a reason-based movement suppression (menus, cinematics). Composes with
-- status-based gating: cancelling a reason cannot re-enable movement while the
-- player is Stunned/Ragdolled/Rooted.
function ControlController:SuppressMovement(
	reason: string
): { Cancel: (self: any) -> (), IsActive: (self: any) -> boolean }
	local handle: any = {}
	_suppressReasons[handle] = reason
	if _stateController then
		evaluate(_stateController)
	end
	function handle.Cancel()
		if _suppressReasons[handle] == nil then
			return
		end
		_suppressReasons[handle] = nil
		if _stateController then
			evaluate(_stateController)
		end
	end
	function handle.IsActive(): boolean
		return _suppressReasons[handle] ~= nil
	end
	return handle
end

function ControlController:IsMovementSuppressed(): boolean
	return isSuppressed()
end

function ControlController:OnStart()
	local StateController = Loader.GetService("StateController") :: any
	_stateController = StateController

	StateController.LocalStateChanged:Connect(function(_attribute: string, _value: any)
		evaluate(StateController)
	end)

	StateController.LocalCharacterAdded:Connect(function()
		-- PlayerModule may enable controls on respawn; re-apply the desired state.
		_disabled = false
		task.defer(function()
			evaluate(StateController)
		end)
	end)
	StateController.LocalCharacterRemoving:Connect(function()
		_disabled = false
	end)

	if _localPlayer and _localPlayer.Character then
		evaluate(StateController)
	end
end

return ControlController
