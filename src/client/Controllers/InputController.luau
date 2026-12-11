--!strict

local InputController = {}
InputController.Name = "InputController"
InputController.Dependencies = { "SettingsController", "StateController" }

local RunService = game:GetService("RunService")
local Signal = require(game.ReplicatedStorage.Packages.Signal)
local Loader = require(game.ReplicatedStorage.Shared.Framework.Loader)
local InputDriver = require(script.Parent.Input.InputDriver)

export type PressRecord = {
	actionName: string,
	device: string,
}

local _inputDriver: InputDriver.Driver?
local _pressRecords: { [any]: PressRecord } = {}
local _activeDevice: "kbm" | "pad" | "touch" = "kbm"
local _suppressReasons: { [any]: string } = {}
local _testSuppressHandle: any = nil

InputController.InputBegan = Signal.new()
InputController.InputEnded = Signal.new()
InputController.PreferredInputChanged = Signal.new()

local function isSuppressed(): boolean
	return next(_suppressReasons) ~= nil
end

-- Coherent release: fires InputEnded for every held press record so the
-- matching semantic release reaches CombatInputController. Called on
-- character teardown, focus loss, and suppression activation.
local function endAllPresses()
	for token, record in pairs(_pressRecords) do
		_pressRecords[token] = nil
		InputController.InputEnded:Fire(token, record.actionName, record.device)
	end
end

local function releaseDevicePresses(device: string)
	for token, record in pairs(_pressRecords) do
		if record.device == device then
			_pressRecords[token] = nil
			InputController.InputEnded:Fire(token, record.actionName, record.device)
		end
	end
end

local function getMoveDirection(): Vector3
	if _inputDriver then
		return _inputDriver:GetMoveDirection()
	end
	return Vector3.zero
end

local function getMoveInput(): Vector2
	if _inputDriver then
		return _inputDriver:GetMoveInput()
	end
	return Vector2.zero
end

function InputController:OnStart()
	local SettingsController = Loader.GetService("SettingsController") :: any
	local StateController = Loader.GetService("StateController") :: any

	local driver = InputDriver.new()
	_inputDriver = driver
	_activeDevice = driver:GetPreferredInput()
	InputController.PreferredInputChanged:Fire(_activeDevice)

	driver.PreferredInputChanged:Connect(function(device: "kbm" | "pad" | "touch")
		if device == _activeDevice then
			return
		end
		local oldDevice = _activeDevice
		_activeDevice = device
		-- Presses bound to the previous device may never see a matching
		-- InputEnded on the new mapping — release them coherently.
		releaseDevicePresses(oldDevice)
		InputController.PreferredInputChanged:Fire(device)
	end)

	if (driver :: any).FocusReleased then
		(driver :: any).FocusReleased:Connect(function()
			endAllPresses()
		end)
	end

	if (driver :: any).DeviceDisconnected then
		(driver :: any).DeviceDisconnected:Connect(function(device: string)
			releaseDevicePresses(device)
		end)
	end

	StateController.LocalCharacterRemoving:Connect(function()
		endAllPresses()
	end)

	StateController.LocalCharacterDied:Connect(function()
		endAllPresses()
	end)

	driver.RawInputBegan:Connect(function(raw: any)
		if isSuppressed() then
			return
		end

		local keyName: string = raw.keyName
		local device: "kbm" | "pad" | "touch" = raw.device

		local actionName = SettingsController:GetActionForKey(keyName, device)
		if not actionName then
			return
		end

		_pressRecords[raw.rawToken] = {
			actionName = actionName,
			device = device,
		}

		-- Movement intent is sampled for every device (input space Vector2:
		-- X right, Y forward). Touch combat buttons flow through InjectAction.
		local moveInput = getMoveInput()
		InputController.InputBegan:Fire(raw.rawToken, actionName, device, moveInput)
	end)

	driver.RawInputEnded:Connect(function(raw: any)
		local record = _pressRecords[raw.rawToken]
		if not record then
			return
		end
		_pressRecords[raw.rawToken] = nil
		InputController.InputEnded:Fire(raw.rawToken, record.actionName, record.device)
	end)

	driver.RawInputChanged:Connect(function(_: any)
		-- Movement direction is sampled on demand, so no per-frame action mapping needed.
	end)
end

-- Arms a suppression reason and returns a handle. While any reason is armed,
-- all physical input is dropped at the driver gate — used by menus, test
-- runs, and any approved non-combat context. Arming ends every held press
-- coherently (InputEnded fires, carrying the semantic release downstream).
function InputController:SuppressInput(reason: string)
	local handle = {}
	_suppressReasons[handle] = reason
	endAllPresses()
	function handle.Cancel()
		_suppressReasons[handle] = nil
	end
	function handle.IsActive(): boolean
		return _suppressReasons[handle] ~= nil
	end
	return handle
end

-- Legacy test gate, implemented on top of suppression handles. Disabling is
-- Studio-only (it is the client test runner's mute); enabling disarms it.
function InputController:SetLiveInputEnabled(enabled: boolean)
	if not enabled and not RunService:IsStudio() then
		return
	end
	if enabled then
		if _testSuppressHandle then
			_testSuppressHandle:Cancel()
			_testSuppressHandle = nil
		end
		return
	end
	if not _testSuppressHandle then
		_testSuppressHandle = InputController:SuppressInput("testRun")
	end
end

function InputController:IsLiveInputEnabled(): boolean
	return not isSuppressed()
end

-- Coherently releases every held press record (fires InputEnded for each).
-- The shared mechanism behind focus loss, device change/disconnect,
-- character teardown, and menu/test suppression.
function InputController:EndAllPresses(_reason: string?)
	endAllPresses()
end

function InputController:GetActiveDevice(): "kbm" | "pad" | "touch"
	return _activeDevice
end

function InputController:GetMoveDirection(): Vector3
	return getMoveDirection()
end

-- Unified movement intent (input space: X right, Y forward; analog magnitude
-- 0..1; zero = no input). Shared by combat direction resolution on all devices.
function InputController:GetMoveInput(): Vector2
	return getMoveInput()
end

local function inject(rawToken: any, actionName: string, phase: string, moveInput: Vector2?)
	if phase == "Began" then
		_pressRecords[rawToken] = {
			actionName = actionName,
			device = "touch",
		}
		InputController.InputBegan:Fire(rawToken, actionName, "touch", moveInput or Vector2.zero)
	elseif phase == "Ended" then
		local record = _pressRecords[rawToken]
		_pressRecords[rawToken] = nil
		if record then
			InputController.InputEnded:Fire(rawToken, record.actionName, record.device)
		else
			InputController.InputEnded:Fire(rawToken, actionName, "touch")
		end
	end
end

-- Synthetic seam for specs, the client test runner, and scripted
-- integrations: dispatches regardless of suppression, deliberately — it is
-- the sanctioned way to drive input while live input is muted.
function InputController:InjectAction(rawToken: any, actionName: string, phase: string, moveInput: Vector2?)
	inject(rawToken, actionName, phase, moveInput)
end

-- Physical-UI seam (on-screen touch buttons): behaves like real device input
-- and is dropped while input is suppressed.
function InputController:InjectPhysicalAction(rawToken: any, actionName: string, phase: string, moveInput: Vector2?)
	if isSuppressed() then
		return
	end
	inject(rawToken, actionName, phase, moveInput)
end

function InputController:GetHeldAction(rawToken: any): string?
	local record = _pressRecords[rawToken]
	return record and record.actionName or nil
end

return InputController
