--!strict

local RagdollController = {}
RagdollController.Name = "RagdollController"
RagdollController.Dependencies = { "StateController" }

local Loader = require(game.ReplicatedStorage.Shared.Framework.Loader)

local Players = game:GetService("Players")
local _localPlayer = Players.LocalPlayer

local function getHumanoid(): Humanoid?
	local character = _localPlayer and _localPlayer.Character
	if not character then
		return nil
	end
	local humanoid = character:FindFirstChildOfClass("Humanoid")
	return humanoid :: Humanoid?
end

local function isRagdolled(): boolean
	local character = _localPlayer and _localPlayer.Character
	if not character then
		return false
	end
	return character:GetAttribute("Ragdolled") == true
end

local function setRagdollPhysics(humanoid: Humanoid, enabled: boolean)
	if enabled then
		humanoid.PlatformStand = true
		humanoid.AutoRotate = false
		pcall(function()
			humanoid:SetStateEnabled(Enum.HumanoidStateType.GettingUp, false)
			humanoid:ChangeState(Enum.HumanoidStateType.Physics)
		end)
	else
		humanoid.PlatformStand = false
		humanoid.AutoRotate = true
		pcall(function()
			humanoid:SetStateEnabled(Enum.HumanoidStateType.GettingUp, true)
			humanoid:ChangeState(Enum.HumanoidStateType.GettingUp)
		end)
	end
end

local function evaluate()
	local humanoid = getHumanoid()
	if not humanoid then
		return
	end
	setRagdollPhysics(humanoid, isRagdolled())
end

function RagdollController:OnStart()
	local StateController = Loader.GetService("StateController") :: any

	StateController.LocalStateChanged:Connect(function(attribute: string, _value: any)
		if attribute == "Ragdolled" then
			evaluate()
		end
	end)

	StateController.LocalCharacterAdded:Connect(function()
		task.defer(function()
			evaluate()
		end)
	end)
	StateController.LocalCharacterRemoving:Connect(function()
		-- Ragdoll state resets with the character; nothing to restore.
	end)
end

return RagdollController
