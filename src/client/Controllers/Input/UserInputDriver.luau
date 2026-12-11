--!strict

local Signal = require(game.ReplicatedStorage.Packages.Signal)
local PlayerModuleAccess = require(script.Parent.PlayerModuleAccess)

type SignalLike = typeof(Signal.new())

export type UserInputDriver = {
	RawInputBegan: SignalLike,
	RawInputEnded: SignalLike,
	RawInputChanged: SignalLike,
	PreferredInputChanged: SignalLike,
	-- Fires when held physical input can no longer be trusted to produce a
	-- matching end event: window focus loss (all devices) or gamepad
	-- disconnect (carries "pad"). Consumers flush held press records.
	FocusReleased: SignalLike,
	DeviceDisconnected: SignalLike,
	GetMoveInput: (driver: UserInputDriver) -> Vector2,
	GetMoveDirection: (driver: UserInputDriver) -> Vector3,
	GetPreferredInput: (driver: UserInputDriver) -> "kbm" | "pad" | "touch",
	Destroy: (driver: UserInputDriver) -> (),
}

local UserInputService = game:GetService("UserInputService")

local GAMEPAD = Enum.UserInputType.Gamepad1
local THUMBSTICK_DEADZONE = 0.15

local kbmTypes = {
	[Enum.UserInputType.Keyboard] = true,
	[Enum.UserInputType.MouseButton1] = true,
	[Enum.UserInputType.MouseButton2] = true,
	[Enum.UserInputType.MouseButton3] = true,
	[Enum.UserInputType.MouseWheel] = true,
	[Enum.UserInputType.MouseMovement] = true,
}

local padTypes = {
	[Enum.UserInputType.Gamepad1] = true,
	[Enum.UserInputType.Gamepad2] = true,
	[Enum.UserInputType.Gamepad3] = true,
	[Enum.UserInputType.Gamepad4] = true,
	[Enum.UserInputType.Gamepad5] = true,
	[Enum.UserInputType.Gamepad6] = true,
	[Enum.UserInputType.Gamepad7] = true,
	[Enum.UserInputType.Gamepad8] = true,
}

local function deviceFromInputType(inputType: Enum.UserInputType): "kbm" | "pad" | "touch"?
	if kbmTypes[inputType] then
		return "kbm"
	end
	if padTypes[inputType] then
		return "pad"
	end
	if inputType == Enum.UserInputType.Touch then
		return "touch"
	end
	return nil
end

-- Maps an input event to the semantic key name used by ControlDefs bindings.
-- Keyboard and gamepad inputs carry a meaningful KeyCode (e.g. "Q", "ButtonR2");
-- mouse/touch inputs use their UserInputType name (e.g. "MouseButton2", "Touch").
local function KeyNameFor(userInputType: Enum.UserInputType, keyCode: Enum.KeyCode): string
	if padTypes[userInputType] or userInputType == Enum.UserInputType.Keyboard then
		if keyCode ~= Enum.KeyCode.None then
			return keyCode.Name
		end
	end
	return userInputType.Name
end

local function makeKeyName(input: InputObject): string
	return KeyNameFor(input.UserInputType, input.KeyCode)
end

-- Reads the documented PreferredInput property (the player's most recently
-- used input family), falling back to last-input detection.
local function getPreferredInput(): "kbm" | "pad" | "touch"
	local preferred = UserInputService.PreferredInput
	if preferred == Enum.PreferredInput.KeyboardAndMouse then
		return "kbm"
	elseif preferred == Enum.PreferredInput.Gamepad or preferred == Enum.PreferredInput.MicroGamepad then
		return "pad"
	elseif preferred == Enum.PreferredInput.Touch then
		return "touch"
	end
	return deviceFromInputType(UserInputService:GetLastInputType()) or "kbm"
end

-- Radial deadzone with rescale: inputs inside `deadzone` become zero, and the
-- remaining range is rescaled to [0, 1] so small tilts past the edge are smooth.
local function ApplyRadialDeadzone(v: Vector2, deadzone: number): Vector2
	local magnitude = v.Magnitude
	if magnitude <= deadzone then
		return Vector2.zero
	end
	local scaled = (magnitude - deadzone) / (1 - deadzone)
	return v.Unit * math.min(scaled, 1)
end

-- Pure keyboard move-intent computation (input space: X right, Y forward).
local function ComputeKbmMoveInput(isKeyDown: (key: Enum.KeyCode) -> boolean): Vector2
	local dir = Vector2.zero
	if isKeyDown(Enum.KeyCode.W) then
		dir += Vector2.new(0, 1)
	end
	if isKeyDown(Enum.KeyCode.S) then
		dir += Vector2.new(0, -1)
	end
	if isKeyDown(Enum.KeyCode.A) then
		dir += Vector2.new(-1, 0)
	end
	if isKeyDown(Enum.KeyCode.D) then
		dir += Vector2.new(1, 0)
	end
	if dir.Magnitude > 0 then
		return dir.Unit
	end
	return Vector2.zero
end

-- Reads the left thumbstick via the documented GetGamepadState API and applies
-- the radial deadzone (input space: X right, Y forward; stick up is forward).
local function pollGamepadMoveInput(): Vector2
	local state = UserInputService:GetGamepadState(GAMEPAD)
	for _, input in ipairs(state) do
		if input.KeyCode == Enum.KeyCode.Thumbstick1 then
			local stick = Vector2.new(input.Position.X, input.Position.Y)
			return ApplyRadialDeadzone(stick, THUMBSTICK_DEADZONE)
		end
	end
	return Vector2.zero
end

-- Unified movement intent. Primary source is the Roblox ControlModule move
-- vector (input space: X right, Z = -forward), which covers keyboard, gamepad,
-- and the touch thumbstick identically and respects ControlModule disable.
-- Falls back to project polling when PlayerModule is unavailable.
local function getMoveInput(): Vector2
	local controls = PlayerModuleAccess.GetControls()
	if controls and typeof(controls.GetMoveVector) == "function" then
		local v = controls:GetMoveVector()
		if typeof(v) == "Vector3" then
			return Vector2.new(v.X, -v.Z)
		end
	end
	local device = getPreferredInput()
	if device == "kbm" then
		return ComputeKbmMoveInput(function(key: Enum.KeyCode)
			return UserInputService:IsKeyDown(key)
		end)
	elseif device == "pad" then
		return pollGamepadMoveInput()
	end
	return Vector2.zero
end

local function new(): UserInputDriver
	local driver: any = {}
	driver.RawInputBegan = Signal.new()
	driver.RawInputEnded = Signal.new()
	driver.RawInputChanged = Signal.new()
	driver.PreferredInputChanged = Signal.new()
	driver.FocusReleased = Signal.new()
	driver.DeviceDisconnected = Signal.new()

	local _activeDevice: "kbm" | "pad" | "touch" = getPreferredInput()

	local function updateActiveDevice(device: "kbm" | "pad" | "touch")
		if device == _activeDevice then
			return
		end
		_activeDevice = device
		driver.PreferredInputChanged:Fire(device)
	end

	local function syncPreferredInput()
		local device: "kbm" | "pad" | "touch" = getPreferredInput()
		updateActiveDevice(device)
	end

	syncPreferredInput()

	local connections: { RBXScriptConnection } = {}

	table.insert(
		connections,
		UserInputService:GetPropertyChangedSignal("PreferredInput"):Connect(function()
			syncPreferredInput()
		end)
	)

	table.insert(
		connections,
		UserInputService.LastInputTypeChanged:Connect(function(_: Enum.UserInputType)
			syncPreferredInput()
		end)
	)

	table.insert(
		connections,
		UserInputService.WindowFocusReleased:Connect(function()
			driver.FocusReleased:Fire()
		end)
	)

	table.insert(
		connections,
		UserInputService.GamepadDisconnected:Connect(function(_gamepadNum: number)
			driver.DeviceDisconnected:Fire("pad")
		end)
	)

	table.insert(
		connections,
		UserInputService.InputBegan:Connect(function(input: InputObject, gameProcessed: boolean)
			if gameProcessed then
				return
			end
			local keyName = makeKeyName(input)
			local device = deviceFromInputType(input.UserInputType) or _activeDevice
			driver.RawInputBegan:Fire({
				rawToken = input,
				userInputType = input.UserInputType,
				keyCode = input.KeyCode,
				keyName = keyName,
				device = device,
				position = input.Position,
			})
		end)
	)

	table.insert(
		connections,
		UserInputService.InputEnded:Connect(function(input: InputObject, _: boolean)
			local keyName = makeKeyName(input)
			local device = deviceFromInputType(input.UserInputType) or _activeDevice
			driver.RawInputEnded:Fire({
				rawToken = input,
				userInputType = input.UserInputType,
				keyCode = input.KeyCode,
				keyName = keyName,
				device = device,
				position = input.Position,
			})
		end)
	)

	table.insert(
		connections,
		UserInputService.InputChanged:Connect(function(input: InputObject, _: boolean)
			local device = deviceFromInputType(input.UserInputType) or _activeDevice
			local keyName = makeKeyName(input)
			driver.RawInputChanged:Fire({
				rawToken = input,
				userInputType = input.UserInputType,
				keyCode = input.KeyCode,
				keyName = keyName,
				device = device,
				position = input.Position,
			})
		end)
	)

	function driver:GetMoveInput(): Vector2
		return getMoveInput()
	end

	-- Deprecated adapter kept for callers expecting the old input-space Vector3
	-- convention (X right, Z = -forward). Prefer GetMoveInput().
	function driver:GetMoveDirection(): Vector3
		local v = getMoveInput()
		return Vector3.new(v.X, 0, -v.Y)
	end

	function driver:GetPreferredInput(): "kbm" | "pad" | "touch"
		return _activeDevice
	end

	function driver:Destroy()
		for _, c in ipairs(connections) do
			c:Disconnect()
		end
		connections = {}
	end

	return (driver :: any) :: UserInputDriver
end

local UserInputDriverModule = {}

UserInputDriverModule.KeyNameFor = KeyNameFor
UserInputDriverModule.ApplyRadialDeadzone = ApplyRadialDeadzone
UserInputDriverModule.ComputeKbmMoveInput = ComputeKbmMoveInput
UserInputDriverModule.THUMBSTICK_DEADZONE = THUMBSTICK_DEADZONE

function UserInputDriverModule.new(): UserInputDriver
	return new()
end

return UserInputDriverModule
