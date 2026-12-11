--!strict

local GameConfig = require(game.ReplicatedStorage.Shared.Config.GameConfig)
local UserInputDriver = require(script.Parent.UserInputDriver)
local IASDriver = require(script.Parent.IASDriver)

local InputDriver = {}

export type Driver = UserInputDriver.UserInputDriver

function InputDriver.new(): Driver
	if GameConfig.UseIAS and IASDriver.IsAvailable() then
		local ias = IASDriver.new()
		if ias then
			return ias
		end
	end

	return UserInputDriver.new()
end

return InputDriver
