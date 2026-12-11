--!strict

local UserInputService = game:GetService("UserInputService")

local IASDriver = {}

-- IAS is not used in this foundation pass. This stub checks whether the
-- Roblox Input Action System is available and, if it is not, reports
-- unavailability so the InputDriver factory falls back to UserInputDriver.
function IASDriver.IsAvailable(): boolean
	local ok, _ = pcall(function()
		-- This API does not exist on the current Roblox runtime; a real
		-- implementation would check for a documented IAS feature method.
		return (UserInputService :: any).GetInputActions ~= nil
	end)
	return ok and (UserInputService :: any).GetInputActions ~= nil
end

function IASDriver.new(): nil
	return nil
end

return IASDriver
