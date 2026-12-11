--# selene: allow(undefined_variable)
--!strict

local Players = game:GetService("Players")

local Loader = require(game.ReplicatedStorage.Shared.Framework.Loader)
local ProgressionDefs = require(game.ReplicatedStorage.Shared.Progression.ProgressionDefs)

return function()
	local ProgressionService = Loader.GetService("ProgressionService") :: any
	local StatService = Loader.GetService("StatService") :: any
	local DataService = Loader.GetService("DataService") :: any
	local PlayerService = Loader.GetService("PlayerService") :: any
	local player: Player

	local function readState(): { Level: number, XP: number, Unspent: number }
		local prog = DataService:Get(player, "Progression")
		local stats = DataService:Get(player, "Stats")
		return { Level = prog.Level, XP = prog.XP, Unspent = stats.UnspentPoints }
	end

	local snapshot: { Level: number, XP: number, Unspent: number }? = nil

	beforeEach(function()
		snapshot = readState()
	end)

	-- Restore the real player's progression through the public transaction
	-- API — never reset to fabricated values.
	afterEach(function()
		if snapshot then
			local snap = snapshot
			DataService:UpdateMulti(player, { "Progression", "Stats" }, function(view: any)
				view.Progression.Level = snap.Level
				view.Progression.XP = snap.XP
				view.Stats.UnspentPoints = snap.Unspent
			end)
		end
		snapshot = nil
	end)

	beforeAll(function()
		player = Players:GetPlayers()[1]
		expect(player).to.be.ok()
		local deadline = os.clock() + 10
		while not (DataService:IsLoaded(player) and PlayerService:IsReady(player)) and os.clock() < deadline do
			task.wait(0.1)
		end
		expect(DataService:IsLoaded(player)).to.equal(true)
		expect(PlayerService:IsReady(player)).to.equal(true)
	end)

	describe("ProgressionService:AddXP", function()
		it("commits level and awarded points in one transaction", function()
			local start = readState()
			if start.Level >= ProgressionDefs.MaxLevel - 1 then
				return -- needs headroom for a two-level grant
			end

			-- Exact XP to gain two levels.
			local need = ProgressionDefs.XPForLevel(start.Level)
				+ ProgressionDefs.XPForLevel(start.Level + 1)
				- start.XP

			local levelUps: { number } = {}
			local statChanges: { any } = {}
			-- Coherence: observers must already see the committed state.
			local coherent = true
			local connLevel = ProgressionService.LevelUp:Connect(function(p: any, newLevel: number)
				if p ~= player then
					return
				end
				table.insert(levelUps, newLevel)
				-- One transaction commits the final level, then one LevelUp
				-- fires per gained level: during the first fire the committed
				-- level is already ahead of the announced one. Coherence is
				-- "commit never behind the announcement" — a pre-commit fire
				-- would observe a smaller level.
				if DataService:Get(p, "Progression").Level < newLevel then
					coherent = false
				end
			end)
			local connStat = StatService.StatChanged:Connect(function(p: any, statName: string, value: number)
				if p ~= player then
					return
				end
				table.insert(statChanges, { statName = statName, value = value })
				if statName == "UnspentPoints" and DataService:Get(p, "Stats").UnspentPoints ~= value then
					coherent = false
				end
			end)

			local ok, reason = ProgressionService:AddXP(player, need)
			connLevel:Disconnect()
			connStat:Disconnect()

			expect(ok).to.equal(true)
			expect(reason).to.equal(nil)

			local after = readState()
			expect(after.Level).to.equal(start.Level + 2)
			expect(after.XP).to.equal(0)
			expect(after.Unspent).to.equal(start.Unspent + 2 * ProgressionDefs.PointsPerLevel)

			expect(#levelUps).to.equal(2)
			expect(levelUps[1]).to.equal(start.Level + 1)
			expect(levelUps[2]).to.equal(start.Level + 2)
			expect(#statChanges).to.equal(1)
			expect(statChanges[1].value).to.equal(after.Unspent)
			expect(coherent).to.equal(true)
		end)

		it("carries remainder XP past the level threshold", function()
			local start = readState()
			if start.Level >= ProgressionDefs.MaxLevel - 1 then
				return -- reaching MaxLevel clamps XP to 0
			end
			local need = ProgressionDefs.XPForLevel(start.Level) - start.XP

			expect(ProgressionService:AddXP(player, need + 7)).to.equal(true)
			local after = readState()
			expect(after.Level).to.equal(start.Level + 1)
			expect(after.XP).to.equal(7)
			expect(after.Unspent).to.equal(start.Unspent + ProgressionDefs.PointsPerLevel)
		end)

		it("awards each level's points exactly once across repeated calls", function()
			local start = readState()
			if start.Level >= ProgressionDefs.MaxLevel - 1 then
				return
			end
			local need = ProgressionDefs.XPForLevel(start.Level) - start.XP

			expect(ProgressionService:AddXP(player, need)).to.equal(true)
			expect(ProgressionService:AddXP(player, ProgressionDefs.XPForLevel(start.Level + 1))).to.equal(true)

			local after = readState()
			expect(after.Level).to.equal(start.Level + 2)
			expect(after.Unspent).to.equal(start.Unspent + 2 * ProgressionDefs.PointsPerLevel)
		end)

		it("clamps XP to zero at max level and grants nothing further", function()
			DataService:Update(player, "Progression", function(p: any)
				p.Level = ProgressionDefs.MaxLevel
				p.XP = 0
			end)
			local start = readState()

			local levelUps = 0
			local statChanges = 0
			local connLevel = ProgressionService.LevelUp:Connect(function(p: any)
				if p == player then
					levelUps += 1
				end
			end)
			local connStat = StatService.StatChanged:Connect(function(p: any)
				if p == player then
					statChanges += 1
				end
			end)

			expect(ProgressionService:AddXP(player, 10 ^ 6)).to.equal(true)
			connLevel:Disconnect()
			connStat:Disconnect()

			local after = readState()
			expect(after.Level).to.equal(ProgressionDefs.MaxLevel)
			expect(after.XP).to.equal(0)
			expect(after.Unspent).to.equal(start.Unspent)
			expect(levelUps).to.equal(0)
			expect(statChanges).to.equal(0)
		end)

		it("rejects non-positive and non-integer amounts without committing", function()
			local start = readState()
			expect(select(1, ProgressionService:AddXP(player, 0))).to.equal(false)
			expect(select(2, ProgressionService:AddXP(player, -5))).to.equal("invalidAmount")
			expect(select(2, ProgressionService:AddXP(player, 1.5))).to.equal("invalidAmount")
			expect(select(2, ProgressionService:AddXP(player, 0 / 0))).to.equal("invalidAmount")
			local after = readState()
			expect(after.Level).to.equal(start.Level)
			expect(after.XP).to.equal(start.XP)
			expect(after.Unspent).to.equal(start.Unspent)
		end)
	end)
end
