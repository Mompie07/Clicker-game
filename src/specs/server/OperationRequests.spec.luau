--# selene: allow(undefined_variable)
--!strict

--	Operation result pipeline specs: explicit accepted/rejected verdicts,
--	per-session dedup (a retried opId replays the recorded result instead of
--	re-executing), and explicit no-op semantics. Runs against the live
--	player like ItemService.spec — Handle*Request is the same entry point
--	the remote handlers use.

local Players = game:GetService("Players")

local Loader = require(game.ReplicatedStorage.Shared.Framework.Loader)
local FakeProfileStore = require(game.ServerScriptService.Server.Specs.FakeProfileStore)

return function()
	local StatService = Loader.GetService("StatService") :: any
	local ItemService = Loader.GetService("ItemService") :: any
	local SettingsService = Loader.GetService("SettingsService") :: any
	local DataService = Loader.GetService("DataService") :: any
	local PlayerService = Loader.GetService("PlayerService") :: any

	local player: Player
	local opCounter = math.random(100000, 500000)

	local function nextOpId(): number
		opCounter += 1
		return opCounter
	end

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

	describe("denied operations produce explicit rejected results", function()
		it("rejects an unknown stat instead of failing silently", function()
			local result = StatService:HandleAllocateRequest(player, nextOpId(), "NoSuchStat")
			expect(result.accepted).to.equal(false)
			expect(result.op).to.equal("AllocateStatPoint")
			expect(result.reason).to.equal("unknownStat")
		end)

		it("rejects an unknown item instead of failing silently", function()
			local result = ItemService:HandleUseItemRequest(player, nextOpId(), "NoSuchItem")
			expect(result.accepted).to.equal(false)
			expect(result.op).to.equal("UseItem")
			expect(result.reason).to.equal("unknownItem")
		end)

		it("rejects an unknown action and an unknown camera key", function()
			local bind = SettingsService:HandleBindingRequest(player, nextOpId(), "NoSuchAction", "kbm", "Z")
			expect(bind.accepted).to.equal(false)
			expect(bind.op).to.equal("SetControlBinding")

			local camera = SettingsService:HandleCameraRequest(player, nextOpId(), "NoSuchKey", true)
			expect(camera.accepted).to.equal(false)
			expect(camera.op).to.equal("SetCameraSetting")
		end)

		it("reports the verdict on the OperationResulted signal", function()
			local seen: { any } = {}
			local conn = StatService.OperationResulted:Connect(function(p: any, result: any)
				if p == player then
					table.insert(seen, result)
				end
			end)
			local opId = nextOpId()
			StatService:HandleAllocateRequest(player, opId, "NoSuchStat")
			conn:Disconnect()
			expect(#seen).to.equal(1)
			expect(seen[1].opId).to.equal(opId)
			expect(seen[1].accepted).to.equal(false)
		end)

		it("scopes dedup to the player session — a foreign owner gets its own verdict", function()
			local fake = FakeProfileStore.makePlayer("spec_op_foreign", -42)
			local opId = nextOpId()

			-- Same opId, different owner: not a replay of the real player's
			-- entry — the fake fails readiness on its own merits.
			local realResult = ItemService:HandleUseItemRequest(player, opId, "TrainingPotion")
			local fakeResult = ItemService:HandleUseItemRequest(fake, opId, "TrainingPotion")
			expect(realResult.replayed).to.equal(nil)
			expect(fakeResult.replayed).to.equal(nil)
			expect(fakeResult.accepted).to.equal(false)
			expect(fakeResult.reason).to.equal("notReady")
			-- The real player's verdict is independent (not "notReady").
			expect(realResult.reason == "notOwned" or realResult.reason == "noHandler").to.equal(true)
		end)
	end)

	describe("retried operations do not execute twice", function()
		it("a retried AllocateStatPoint allocates exactly one point", function()
			StatService:GrantPoints(player, 2)
			local beforeAllocated = StatService:GetAllocatedPoints(player).Body or 0
			local beforeUnspent = StatService:GetUnspentPoints(player)

			local opId = nextOpId()
			local first, firstReplay = StatService:HandleAllocateRequest(player, opId, "Body")
			expect(first.accepted).to.equal(true)
			expect(firstReplay).to.equal(false)

			local second, secondReplay = StatService:HandleAllocateRequest(player, opId, "Body")
			expect(secondReplay).to.equal(true)
			expect(second.replayed).to.equal(true)
			expect(second.accepted).to.equal(true)
			expect(second.reason).to.equal(first.reason)

			expect(StatService:GetAllocatedPoints(player).Body or 0).to.equal(beforeAllocated + 1)
			expect(StatService:GetUnspentPoints(player)).to.equal(beforeUnspent - 1)
		end)

		it("a retried denial replays the recorded denial", function()
			local opId = nextOpId()
			local first = ItemService:HandleUseItemRequest(player, opId, "TrainingPotion")
			expect(first.accepted).to.equal(false)

			local second, replayed = ItemService:HandleUseItemRequest(player, opId, "TrainingPotion")
			expect(replayed).to.equal(true)
			expect(second.replayed).to.equal(true)
			expect(second.accepted).to.equal(first.accepted)
			expect(second.reason).to.equal(first.reason)
		end)

		it("a retried binding request replays without refiring BindingChanged", function()
			-- Rebind Dodge kbm to an allowed unbound key; restore afterwards.
			local settings = DataService:Get(player, "Settings")
			local original = settings.Controls.Dodge.kbm
			expect(original ~= "Z").to.equal(true)

			local changes = 0
			local conn = SettingsService.BindingChanged:Connect(function(p: any, action: string)
				if p == player and action == "Dodge" then
					changes += 1
				end
			end)

			local opId = nextOpId()
			local first = SettingsService:HandleBindingRequest(player, opId, "Dodge", "kbm", "Z")
			expect(first.accepted).to.equal(true)
			expect(first.reason).to.equal(nil)

			local second, replayed = SettingsService:HandleBindingRequest(player, opId, "Dodge", "kbm", "Z")
			expect(replayed).to.equal(true)
			expect(second.replayed).to.equal(true)
			expect(changes).to.equal(1)
			conn:Disconnect()

			SettingsService:SetBinding(player, "Dodge", "kbm", original)
		end)

		it("rejects an opId reused across ops instead of replaying an unrelated verdict", function()
			local original = (DataService:Get(player, "Settings") :: any).Controls.Dodge.kbm
			local opId = nextOpId()
			local bind = SettingsService:HandleBindingRequest(player, opId, "Dodge", "kbm", "Z")
			expect(bind.accepted).to.equal(true)

			-- Same opId on the sibling remote: must be an explicit rejection
			-- for THIS op, not a replayed SetControlBinding verdict (which the
			-- client would drop on op-mismatch and leave the request dangling).
			local camera = SettingsService:HandleCameraRequest(player, opId, "ShiftLockEnabled", true)
			expect(camera.accepted).to.equal(false)
			expect(camera.reason).to.equal("opIdReused")
			expect(camera.op).to.equal("SetCameraSetting")
			expect(camera.replayed).to.equal(nil)

			-- The rejection is not stored over the original entry: retrying
			-- the real op still replays its own verdict.
			local replay = SettingsService:HandleBindingRequest(player, opId, "Dodge", "kbm", "Z")
			expect(replay.replayed).to.equal(true)
			expect(replay.op).to.equal("SetControlBinding")
			expect(replay.accepted).to.equal(true)

			-- Restore Dodge's kbm binding.
			SettingsService:SetBinding(player, "Dodge", "kbm", original)
		end)

		it("a no-op write resolves as an explicit unchanged verdict", function()
			local settings = DataService:Get(player, "Settings")
			local current = settings.Controls.Dodge.kbm

			local result = SettingsService:HandleBindingRequest(player, nextOpId(), "Dodge", "kbm", current)
			expect(result.accepted).to.equal(true)
			expect(result.reason).to.equal("unchanged")
		end)
	end)
end
