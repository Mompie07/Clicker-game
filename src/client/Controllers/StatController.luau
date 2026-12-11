--!strict

local StatController = {}
StatController.Name = "StatController"
StatController.Dependencies = { "DataController", "OperationController" }

local Loader = require(game.ReplicatedStorage.Shared.Framework.Loader)
local Signal = require(game.ReplicatedStorage.Packages.Signal)
local StatDefs = require(game.ReplicatedStorage.Shared.Stats.StatDefs)

-- (opId: number, accepted: boolean, reason: string?) — the authoritative
-- server verdict for a request AllocatePoint returned "sent" for.
StatController.AllocateResolved = Signal.new()

-- Returns ("sent", opId) once the request is tracked and on the wire,
-- ("denied", nil, reason) for local validation failures. "sent" is not an
-- outcome — the server verdict arrives on AllocateResolved.
function StatController:AllocatePoint(statName: string): (string, number?, string?)
	if not StatDefs.IsStat(statName) then
		return "denied", nil, "unknownStat"
	end

	local DataController = Loader.GetService("DataController") :: any
	local stats = DataController:Get("Stats")
	if not stats then
		return "denied", nil, "notLoaded"
	end
	if (stats.UnspentPoints or 0) <= 0 then
		return "denied", nil, "noPoints"
	end

	local OperationController = Loader.GetService("OperationController") :: any
	local opId, sendErr = OperationController:Send("AllocateStatPoint", statName)
	if not opId then
		return "denied", nil, sendErr
	end
	return "sent", opId
end

function StatController:GetUnspentPoints(): number?
	local DataController = Loader.GetService("DataController") :: any
	local stats = DataController:Get("Stats")
	if not stats then
		return nil
	end
	return stats.UnspentPoints
end

function StatController:GetAllocatedPoints(): { [string]: number }?
	local DataController = Loader.GetService("DataController") :: any
	local stats = DataController:Get("Stats")
	if not stats then
		return nil
	end
	return stats.AllocatedPoints
end

function StatController:OnInit()
	local OperationController = Loader.GetService("OperationController") :: any
	OperationController.Resolved:Connect(function(opId: number, op: string, accepted: boolean, reason: string?)
		if op == "AllocateStatPoint" then
			StatController.AllocateResolved:Fire(opId, accepted, reason)
		end
	end)
end

return StatController
