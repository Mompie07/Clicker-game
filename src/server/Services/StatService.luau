--!strict

local StatService = {}
StatService.Name = "StatService"
StatService.Dependencies = { "PlayerService", "DataService" }
StatService.LifecycleListeners = { "PlayerLeaving" }

local Signal = require(game.ReplicatedStorage.Packages.Signal)
local Loader = require(game.ReplicatedStorage.Shared.Framework.Loader)
local Log = require(game.ReplicatedStorage.Shared.Framework.Log)
local Net = require(game.ReplicatedStorage.Shared.Framework.Net)
local Guard = require(game.ReplicatedStorage.Shared.Framework.Guard)
local StatDefs = require(game.ReplicatedStorage.Shared.Stats.StatDefs)
local ResourceDefs = require(game.ReplicatedStorage.Shared.Resources.ResourceDefs)
local OperationDefs = require(game.ReplicatedStorage.Shared.Net.OperationDefs)
local OperationLedger = require(game.ReplicatedStorage.Shared.Net.OperationLedger)

--[[
	StatChanged fires as (player: Player, statName: string, newValue: number).
	For point grants statName is "UnspentPoints".
	For allocations statName is the stat key that was increased.
--]]
StatService.StatChanged = Signal.new()
StatService.DerivedStatsChanged = Signal.new()
-- Spec observability seam: fires once per produced or replayed result.
StatService.OperationResulted = Signal.new()

-- At-most-once execution per (player, opId) for the life of the session.
-- Bounded per player; entries die with the session on PlayerLeaving.
local OP_DEDUP_CAPACITY = 64
local _dedup = OperationLedger.newDedup(OP_DEDUP_CAPACITY)

local function sendOpResult(player: Player, result: OperationDefs.OpResult)
	Net.FireClient("OperationResult", player, result)
	StatService.OperationResulted:Fire(player, result)
	if not result.accepted then
		Log.Debug("StatService", "operation denied", {
			player = player.Name,
			op = result.op,
			opId = result.opId,
			reason = result.reason,
		})
	end
end

local function isValidStat(statName: string): boolean
	return StatDefs.Stats[statName] ~= nil
end

local function normalizeAllocated(stats: any): { [string]: number }
	local allocated = {}
	for statName in pairs(StatDefs.Stats) do
		allocated[statName] = stats.AllocatedPoints[statName] or 0
	end
	return allocated
end

function StatService:AllocatePoint(player: Player, statName: string): (boolean, string?)
	if not isValidStat(statName) then
		return false, "unknownStat"
	end

	local PlayerService = Loader.GetService("PlayerService") :: any
	if not PlayerService:IsReady(player) then
		return false, "notReady"
	end

	local DataService = Loader.GetService("DataService") :: any
	if not DataService:IsLoaded(player) then
		return false, "notLoaded"
	end

	local stats = DataService:Get(player, "Stats")
	if (stats.UnspentPoints or 0) <= 0 then
		return false, "noPoints"
	end

	local newValue = 0
	DataService:Update(player, "Stats", function(s: any)
		local current = s.AllocatedPoints[statName] or 0
		newValue = current + 1
		s.UnspentPoints -= 1
		s.AllocatedPoints[statName] = newValue
	end)

	StatService.StatChanged:Fire(player, statName, newValue)
	StatService.DerivedStatsChanged:Fire(player)
	return true, nil
end

function StatService:GrantPoints(player: Player, amount: number)
	if typeof(amount) ~= "number" or amount % 1 ~= 0 or amount <= 0 then
		error(`StatService:GrantPoints expects a positive integer amount, got {amount}`)
	end

	local DataService = Loader.GetService("DataService") :: any
	if not DataService:IsLoaded(player) then
		return
	end

	local newValue = 0
	DataService:Update(player, "Stats", function(s: any)
		s.UnspentPoints += amount
		newValue = s.UnspentPoints
	end)

	StatService.StatChanged:Fire(player, "UnspentPoints", newValue)
end

-- Notification seam for stat changes committed inside another service's
-- transaction (ProgressionService:AddXP grants level-up points inside an
-- UpdateMulti spanning Progression + Stats). StatService stays the only
-- module that fires StatChanged; callers invoke this only AFTER their
-- commit has landed so observers always read post-commit state.
function StatService:PublishStatChanged(player: Player, statName: string, newValue: number)
	StatService.StatChanged:Fire(player, statName, newValue)
end

function StatService:GetAllocatedPoints(player: Player): { [string]: number }
	local DataService = Loader.GetService("DataService") :: any
	if not DataService:IsLoaded(player) then
		return normalizeAllocated({ AllocatedPoints = {} })
	end
	local stats = DataService:Get(player, "Stats")
	return normalizeAllocated(stats)
end

function StatService:GetUnspentPoints(player: Player): number
	local DataService = Loader.GetService("DataService") :: any
	if not DataService:IsLoaded(player) then
		return 0
	end
	local stats = DataService:Get(player, "Stats")
	return stats.UnspentPoints or 0
end

function StatService:GetDerivedMovementMultipliers(player: Player): { Speed: number, Jump: number }
	local DataService = Loader.GetService("DataService") :: any
	if not DataService:IsLoaded(player) then
		return { Speed = 1, Jump = 1 }
	end

	local allocated = self:GetAllocatedPoints(player)

	-- Placeholder formula; replace with the intended per-stat scaling when defined.
	local function perPoint(n: number): number
		return 1 + (n * 0.01)
	end

	return {
		Speed = perPoint(allocated.Body or 0),
		Jump = perPoint(allocated.Endurance or 0),
	}
end

function StatService:GetResourceMax(player: Player, resourceType: string): number
	local def = ResourceDefs.Get(resourceType)
	if not def then
		return 0
	end

	local allocated = self:GetAllocatedPoints(player)
	local stat = if resourceType == "Stamina" then "Endurance" else "InnateTechnique"
	local points = allocated[stat] or 0

	return math.floor(def.BaseMax * (1 + points * 0.05))
end

function StatService:GetResourceRegen(player: Player, resourceType: string): number
	local def = ResourceDefs.Get(resourceType)
	if not def then
		return 0
	end

	local allocated = self:GetAllocatedPoints(player)
	local stat = if resourceType == "Stamina" then "Endurance" else "InnateTechnique"
	local points = allocated[stat] or 0

	return def.BaseRegenPerSecond * (1 + points * 0.02)
end

-- Request pipeline entry point (remote handler and specs): runs the full
-- dedup + result pipeline for one opId-bearing request. A replay of an
-- already-processed opId re-sends the recorded verdict instead of
-- allocating a second point. Returns the result and whether it was a replay.
function StatService:HandleAllocateRequest(
	player: Player,
	opId: number,
	statName: string
): (OperationDefs.OpResult, boolean)
	local result, replayed, execErr = _dedup:Resolve(player, opId, "AllocateStatPoint", function()
		return self:AllocatePoint(player, statName)
	end)
	if execErr ~= nil then
		Log.Error("StatService", "operation threw", {
			player = player.Name,
			op = "AllocateStatPoint",
			opId = opId,
			err = tostring(execErr),
		})
	end
	sendOpResult(player, result)
	return result, replayed
end

function StatService:OnInit()
	Loader.ConnectLifecycle("PlayerLeaving", function(player: Player)
		_dedup:Drop(player)
	end)

	Net.On("AllocateStatPoint", function(player: Player, statArg: any, opIdArg: any)
		local ok, statName, opId = pcall(function()
			return Guard.String(statArg), Guard.IntegerInRange(opIdArg, 1, OperationDefs.MaxOpId)
		end)
		if not ok then
			Log.Warn("StatService", "invalid AllocateStatPoint", { player = player.Name, err = statName })
			return
		end

		self:HandleAllocateRequest(player, opId, statName)
	end)
end

return StatService
