--!strict

local ProgressionService = {}
ProgressionService.Name = "ProgressionService"
ProgressionService.Dependencies = { "PlayerService", "DataService", "StatService" }

local Signal = require(game.ReplicatedStorage.Packages.Signal)
local Loader = require(game.ReplicatedStorage.Shared.Framework.Loader)
local Log = require(game.ReplicatedStorage.Shared.Framework.Log)
local ProgressionDefs = require(game.ReplicatedStorage.Shared.Progression.ProgressionDefs)

ProgressionService.LevelUp = Signal.new()

function ProgressionService:AddXP(player: Player, amount: number): (boolean, string?)
	if typeof(amount) ~= "number" or amount % 1 ~= 0 or amount <= 0 then
		Log.Warn("ProgressionService", "AddXP expects positive integer", { player = player.Name, amount = amount })
		return false, "invalidAmount"
	end

	local PlayerService = Loader.GetService("PlayerService") :: any
	if not PlayerService:IsReady(player) then
		Log.Debug("ProgressionService", "AddXP not-ready", { player = player.Name })
		return false, "notReady"
	end

	local DataService = Loader.GetService("DataService") :: any
	if not DataService:IsLoaded(player) then
		Log.Debug("ProgressionService", "AddXP not-loaded", { player = player.Name })
		return false, "notLoaded"
	end

	local progression = DataService:Get(player, "Progression")
	local startLevel = progression.Level
	local level = startLevel
	local xp = progression.XP + amount

	while level < ProgressionDefs.MaxLevel and xp >= ProgressionDefs.XPForLevel(level) do
		xp -= ProgressionDefs.XPForLevel(level)
		level += 1
	end

	if level == ProgressionDefs.MaxLevel then
		xp = 0
	end

	local levelsGained = level - startLevel
	if levelsGained == 0 and xp == progression.XP then
		return true, nil
	end

	if levelsGained > 0 then
		-- Level/XP and the awarded stat points commit in one transaction:
		-- a validation or commit failure leaves BOTH untouched, so a level
		-- can never advance without its points (and a retry recomputes the
		-- whole grant from committed state instead of double-awarding).
		local award = levelsGained * ProgressionDefs.PointsPerLevel
		local newUnspent = 0
		local ok, err = pcall(function()
			DataService:UpdateMulti(player, { "Progression", "Stats" }, function(view: any)
				view.Progression.Level = level
				view.Progression.XP = xp
				view.Stats.UnspentPoints += award
				newUnspent = view.Stats.UnspentPoints
			end)
		end)
		if not ok then
			Log.Error("ProgressionService", "AddXP commit failed", {
				player = player.Name,
				amount = amount,
				err = tostring(err),
			})
			return false, "internalError"
		end

		-- Notifications fire only after the commit has landed; observers
		-- always read the post-transaction state.
		local StatService = Loader.GetService("StatService") :: any
		StatService:PublishStatChanged(player, "UnspentPoints", newUnspent)
		for newLevel = startLevel + 1, level do
			ProgressionService.LevelUp:Fire(player, newLevel)
		end
	else
		local ok, err = pcall(function()
			DataService:Update(player, "Progression", function(p: any)
				p.XP = xp
			end)
		end)
		if not ok then
			Log.Error("ProgressionService", "AddXP commit failed", {
				player = player.Name,
				amount = amount,
				err = tostring(err),
			})
			return false, "internalError"
		end
	end

	Log.Debug(
		"ProgressionService",
		"AddXP",
		{ player = player.Name, amount = amount, level = level, xp = xp, levelsGained = levelsGained }
	)
	return true, nil
end

function ProgressionService:GetLevel(player: Player): number
	local DataService = Loader.GetService("DataService") :: any
	local progression = DataService:Get(player, "Progression")
	return progression.Level
end

function ProgressionService:GetXP(player: Player): number
	local DataService = Loader.GetService("DataService") :: any
	local progression = DataService:Get(player, "Progression")
	return progression.XP
end

function ProgressionService:XPForNextLevel(player: Player): number
	local DataService = Loader.GetService("DataService") :: any
	local progression = DataService:Get(player, "Progression")
	if progression.Level >= ProgressionDefs.MaxLevel then
		return 0
	end
	return ProgressionDefs.XPForLevel(progression.Level) - progression.XP
end

return ProgressionService
