--# selene: allow(undefined_variable)
--!strict

local Players = game:GetService("Players")

local Loader = require(game.ReplicatedStorage.Shared.Framework.Loader)

return function()
	local ItemService = Loader.GetService("ItemService") :: any
	local DataService = Loader.GetService("DataService") :: any
	local PlayerService = Loader.GetService("PlayerService") :: any
	local CombatantService = Loader.GetService("CombatantService") :: any
	local CharacterService = Loader.GetService("CharacterService") :: any
	local player: Player
	local opCounter = math.random(100000, 500000)

	local function nextOpId(): number
		opCounter += 1
		return opCounter
	end

	local function itemCount(itemId: string): number
		return ItemService:GetInventory(player)[itemId] or 0
	end

	local function setCount(itemId: string, n: number)
		local cur = itemCount(itemId)
		if cur < n then
			expect(ItemService:AddItem(player, itemId, n - cur)).to.equal(true)
		elseif cur > n then
			expect(ItemService:RemoveItem(player, itemId, cur - n)).to.equal(true)
		end
		expect(itemCount(itemId)).to.equal(n)
	end

	local function ensureAlive()
		local combatant = CombatantService:GetByPlayer(player)
		if combatant and CombatantService:IsAlive(combatant) then
			return
		end
		CharacterService:Respawn(player)
		local deadline = os.clock() + CharacterService.SpawnStepTimeout + 5
		while os.clock() < deadline do
			combatant = CombatantService:GetByPlayer(player)
			if combatant and CombatantService:IsAlive(combatant) then
				return
			end
			task.wait(0.1)
		end
	end

	local WATCHED_ITEMS = { "TrainingPotion", "Grade4CursedTool", "CursedShard" }
	local itemSnapshot: { [string]: number } = {}
	local progressionSnapshot: any = nil
	local statsSnapshot: any = nil

	beforeEach(function()
		for _, id in ipairs(WATCHED_ITEMS) do
			itemSnapshot[id] = itemCount(id)
		end
		local prog = DataService:Get(player, "Progression")
		local stats = DataService:Get(player, "Stats")
		progressionSnapshot = { Level = prog.Level, XP = prog.XP }
		statsSnapshot = { UnspentPoints = stats.UnspentPoints, AllocatedPoints = stats.AllocatedPoints }
	end)

	-- Restore through public APIs only: real player data is put back exactly,
	-- never reset or left mutated.
	afterEach(function()
		ItemService:UnregisterUseHandler("TrainingPotion")
		for id, n in pairs(itemSnapshot) do
			local cur = itemCount(id)
			if cur < n then
				ItemService:AddItem(player, id, n - cur)
			elseif cur > n then
				ItemService:RemoveItem(player, id, cur - n)
			end
		end
		if progressionSnapshot then
			DataService:UpdateMulti(player, { "Progression", "Stats" }, function(view: any)
				view.Progression.Level = progressionSnapshot.Level
				view.Progression.XP = progressionSnapshot.XP
				view.Stats.UnspentPoints = statsSnapshot.UnspentPoints
				view.Stats.AllocatedPoints = statsSnapshot.AllocatedPoints
			end)
		end
		ensureAlive()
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
		ensureAlive()
	end)

	describe("ItemService:UseItem", function()
		it("denies a consumable with no real handler without consuming it", function()
			-- Unfinished features are inert-deny: no handler -> "noHandler"
			-- and the item is preserved (previously a stub handler consumed
			-- the item for zero effect).
			setCount("TrainingPotion", 1)

			local used, reason = ItemService:UseItem(player, "TrainingPotion")
			expect(used).to.equal(false)
			expect(reason).to.equal("noHandler")
			expect(itemCount("TrainingPotion")).to.equal(1)
		end)

		it("denies items the player does not own", function()
			setCount("TrainingPotion", 0)
			local used, reason = ItemService:UseItem(player, "TrainingPotion")
			expect(used).to.equal(false)
			expect(reason == "notOwned" or reason == "noHandler").to.equal(true)
		end)
	end)

	describe("item use transactions", function()
		it("two requests against a single item consume exactly one unit", function()
			local runs = 0
			expect(ItemService:RegisterUseHandler("TrainingPotion", function()
				runs += 1
				return true, nil
			end)).to.equal(true)
			setCount("TrainingPotion", 1)

			local usedFires = 0
			local conn = ItemService.ItemUsed:Connect(function(p: any, id: string)
				if p == player and id == "TrainingPotion" then
					usedFires += 1
				end
			end)

			local first = ItemService:HandleUseItemRequest(player, nextOpId(), "TrainingPotion")
			local second = ItemService:HandleUseItemRequest(player, nextOpId(), "TrainingPotion")
			conn:Disconnect()

			expect(first.accepted).to.equal(true)
			expect(second.accepted).to.equal(false)
			expect(second.reason).to.equal("notOwned")
			expect(runs).to.equal(1)
			expect(usedFires).to.equal(1)
			expect(itemCount("TrainingPotion")).to.equal(0)
		end)

		it("a failed handler refunds the consumed item", function()
			local runs = 0
			expect(ItemService:RegisterUseHandler("TrainingPotion", function()
				runs += 1
				return false, "deniedBySpec"
			end)).to.equal(true)
			setCount("TrainingPotion", 2)

			local result = ItemService:HandleUseItemRequest(player, nextOpId(), "TrainingPotion")
			expect(result.accepted).to.equal(false)
			expect(result.reason).to.equal("deniedBySpec")
			expect(runs).to.equal(1)
			expect(itemCount("TrainingPotion")).to.equal(2)
		end)

		it("a throwing handler resolves as useFailed and refunds the item", function()
			expect(ItemService:RegisterUseHandler("TrainingPotion", function()
				error("injected handler failure")
			end)).to.equal(true)
			setCount("TrainingPotion", 1)

			local result = ItemService:HandleUseItemRequest(player, nextOpId(), "TrainingPotion")
			expect(result.accepted).to.equal(false)
			expect(result.reason).to.equal("useFailed")
			expect(itemCount("TrainingPotion")).to.equal(1)
		end)

		it("a retried opId replays the verdict without re-executing the handler", function()
			local runs = 0
			expect(ItemService:RegisterUseHandler("TrainingPotion", function()
				runs += 1
				return true, nil
			end)).to.equal(true)
			setCount("TrainingPotion", 1)

			local opId = nextOpId()
			local first = ItemService:HandleUseItemRequest(player, opId, "TrainingPotion")
			expect(first.accepted).to.equal(true)

			local second, replayed = ItemService:HandleUseItemRequest(player, opId, "TrainingPotion")
			expect(replayed).to.equal(true)
			expect(second.replayed).to.equal(true)
			expect(second.accepted).to.equal(true)
			expect(runs).to.equal(1)
			expect(itemCount("TrainingPotion")).to.equal(0)
		end)

		it("a reentrant use inside the handler cannot take the reserved unit", function()
			-- The decrement commits before the handler runs, so a nested
			-- UseItem sees the post-consume count.
			local innerUsed, innerReason
			local runs = 0
			expect(ItemService:RegisterUseHandler("TrainingPotion", function()
				runs += 1
				innerUsed, innerReason = ItemService:UseItem(player, "TrainingPotion")
				return true, nil
			end)).to.equal(true)
			setCount("TrainingPotion", 1)

			local result = ItemService:HandleUseItemRequest(player, nextOpId(), "TrainingPotion")
			expect(result.accepted).to.equal(true)
			expect(innerUsed).to.equal(false)
			expect(innerReason).to.equal("notOwned")
			expect(runs).to.equal(1)
			expect(itemCount("TrainingPotion")).to.equal(0)
		end)

		it("denies use while the combatant is dead and preserves the item", function()
			local runs = 0
			expect(ItemService:RegisterUseHandler("TrainingPotion", function()
				runs += 1
				return true, nil
			end)).to.equal(true)
			setCount("TrainingPotion", 1)

			local combatant = CombatantService:GetByPlayer(player)
			expect(combatant).to.be.ok()
			CombatantService:MarkDied(combatant, "spec")
			expect(CombatantService:IsAlive(combatant)).to.equal(false)

			local result = ItemService:HandleUseItemRequest(player, nextOpId(), "TrainingPotion")
			expect(result.accepted).to.equal(false)
			expect(result.reason).to.equal("notAlive")
			expect(runs).to.equal(0)
			expect(itemCount("TrainingPotion")).to.equal(1)
			-- ensureAlive() in afterEach respawns the character.
		end)
	end)

	describe("ItemService:CanEquip", function()
		it("denies an unowned equippable item", function()
			setCount("Grade4CursedTool", 0)
			local ok, reason = ItemService:CanEquip(player, "Grade4CursedTool")
			expect(ok).to.equal(false)
			expect(reason).to.equal("notOwned")
		end)

		it("denies a non-equippable item type even when owned", function()
			setCount("CursedShard", 1)
			local ok, reason = ItemService:CanEquip(player, "CursedShard")
			expect(ok).to.equal(false)
			expect(reason).to.equal("notEquippable")
		end)

		it("denies an unknown item", function()
			local ok, reason = ItemService:CanEquip(player, "NoSuchItem")
			expect(ok).to.equal(false)
			expect(reason).to.equal("unknownItem")
		end)

		it("enforces level and stat requirements on an owned equippable item", function()
			-- Grade4CursedTool requires Level 5 and Body 5. Drive the player's
			-- real progression through public writes; restored afterEach.
			setCount("Grade4CursedTool", 1)
			DataService:UpdateMulti(player, { "Progression", "Stats" }, function(view: any)
				view.Progression.Level = 1
				view.Progression.XP = 0
				view.Stats.AllocatedPoints.Body = 0
			end)

			local lowLevel, lowReason = ItemService:CanEquip(player, "Grade4CursedTool")
			expect(lowLevel).to.equal(false)
			expect(lowReason).to.equal("levelTooLow")

			DataService:Update(player, "Progression", function(p: any)
				p.Level = 5
			end)
			local lowStat, statReason = ItemService:CanEquip(player, "Grade4CursedTool")
			expect(lowStat).to.equal(false)
			expect(statReason).to.equal("stat:Body")

			DataService:Update(player, "Stats", function(s: any)
				s.AllocatedPoints.Body = 5
			end)
			expect(ItemService:CanEquip(player, "Grade4CursedTool")).to.equal(true)
		end)
	end)

	describe("ItemService:RegisterUseHandler", function()
		it("validates the item and refuses double registration", function()
			expect(select(
				1,
				ItemService:RegisterUseHandler("NoSuchItem", function()
					return true
				end)
			)).to.equal(false)

			local okType, reasonType = ItemService:RegisterUseHandler("CursedShard", function()
				return true
			end)
			expect(okType).to.equal(false)
			expect(reasonType).to.equal("notUsable")

			expect(ItemService:RegisterUseHandler("TrainingPotion", function()
				return true, nil
			end)).to.equal(true)
			local dup, dupReason = ItemService:RegisterUseHandler("TrainingPotion", function()
				return true, nil
			end)
			expect(dup).to.equal(false)
			expect(dupReason).to.equal("alreadyRegistered")
			expect(ItemService:UnregisterUseHandler("TrainingPotion")).to.equal(true)
			expect(ItemService:UnregisterUseHandler("TrainingPotion")).to.equal(false)
		end)
	end)
end
