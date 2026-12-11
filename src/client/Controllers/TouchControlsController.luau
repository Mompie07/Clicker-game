--!strict

local TouchControlsController = {}
TouchControlsController.Name = "TouchControlsController"
TouchControlsController.Dependencies = { "InputController" }

local Loader = require(game.ReplicatedStorage.Shared.Framework.Loader)
local ControlDefs = require(game.ReplicatedStorage.Shared.Input.ControlDefs)

local Players = game:GetService("Players")
local _localPlayer = Players.LocalPlayer

local _gui: ScreenGui?
local _buttons: { [TextButton]: string } = {}

local function createButton(actionName: string, _binding: string, index: number): TextButton
	local button = Instance.new("TextButton")
	button.Name = actionName
	button.Text = actionName
	button.Size = UDim2.fromOffset(80, 80)
	button.Position = UDim2.new(0, 20 + (index - 1) * 90, 1, -110)
	button.BackgroundColor3 = Color3.fromRGB(40, 40, 40)
	button.TextColor3 = Color3.new(1, 1, 1)
	button.TextScaled = true
	button.AutoButtonColor = true
	button.BackgroundTransparency = 0.2
	return button
end

local function setVisible(visible: boolean)
	if _gui then
		_gui.Enabled = visible
	end
end

local function refreshVisibility(InputController: any)
	setVisible(InputController:GetActiveDevice() == "touch")
end

local function onInputBegan(InputController: any, button: TextButton, actionName: string, input: InputObject)
	if input.UserInputType ~= Enum.UserInputType.Touch and input.UserInputType ~= Enum.UserInputType.MouseButton1 then
		return
	end
	local moveInput = InputController:GetMoveInput()
	InputController:InjectPhysicalAction(button, actionName, "Began", moveInput)
end

local function onInputEnded(InputController: any, button: TextButton, actionName: string, input: InputObject)
	if input.UserInputType ~= Enum.UserInputType.Touch and input.UserInputType ~= Enum.UserInputType.MouseButton1 then
		return
	end
	InputController:InjectPhysicalAction(button, actionName, "Ended", nil)
end

function TouchControlsController:OnStart()
	local InputController = Loader.GetService("InputController") :: any

	if not _localPlayer then
		return
	end

	local playerGui = _localPlayer:WaitForChild("PlayerGui") :: PlayerGui
	local screenGui = Instance.new("ScreenGui")
	screenGui.Name = "JJKTouchControls"
	screenGui.ResetOnSpawn = false
	screenGui.ZIndexBehavior = Enum.ZIndexBehavior.Sibling
	screenGui.Parent = playerGui
	_gui = screenGui

	local index = 0
	for actionName, binding in pairs(ControlDefs.DEFAULTS) do
		if not ControlDefs.IsReserved("touch", binding.touch) and ControlDefs.IsAllowed("touch", binding.touch) then
			index += 1
			local button = createButton(actionName, binding.touch, index)
			button.Parent = screenGui
			_buttons[button] = actionName

			button.InputBegan:Connect(function(input: InputObject)
				onInputBegan(InputController, button, actionName, input)
			end)
			button.InputEnded:Connect(function(input: InputObject)
				onInputEnded(InputController, button, actionName, input)
			end)
		end
	end

	refreshVisibility(InputController)
	InputController.PreferredInputChanged:Connect(function()
		refreshVisibility(InputController)
	end)
end

return TouchControlsController
