--!strict

local FacingController = {}
FacingController.Name = "FacingController"
FacingController.Dependencies = { "StateController", "CameraController" }

local Loader = require(game.ReplicatedStorage.Shared.Framework.Loader)

local _stateController: any = nil
local _cameraController: any = nil
local _blockHandle: any = nil

local function releaseBlockFacing()
	if _blockHandle then
		_blockHandle:Cancel()
		_blockHandle = nil
	end
end

local function evaluate()
	if not _stateController or not _cameraController then
		return
	end
	if _stateController:GetActionState() == "Blocking" then
		if not _blockHandle then
			_blockHandle = _cameraController:RequestCameraRelativeFacing("Blocking")
		end
	else
		releaseBlockFacing()
	end
end

function FacingController:OnStart()
	_stateController = Loader.GetService("StateController") :: any
	_cameraController = Loader.GetService("CameraController") :: any

	_stateController.LocalStateChanged:Connect(function(attribute: string, _value: any)
		if attribute == "ActionState" then
			evaluate()
		end
	end)
	_stateController.LocalCharacterRemoving:Connect(releaseBlockFacing)

	evaluate()
end

return FacingController
