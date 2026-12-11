--# selene: allow(undefined_variable)
--!strict

local Loader = require(game.ReplicatedStorage.Shared.Framework.Loader)
local FakeProfileStore = require(game.ServerScriptService.Server.Specs.FakeProfileStore)
local ProfileFixtures = require(game.ReplicatedStorage.Shared.Specs.Data.ProfileFixtures)

local FIXTURE_ORIGIN = CFrame.new(0, 0, 7000)
local combatants: { any } = {}
local container: Model?

local function makeModel(name: string, position: Vector3): (Model, Humanoid, Part)
	local model = Instance.new("Model")
	model.Name = name

	local humanoid = Instance.new("Humanoid")
	humanoid.MaxHealth = 100
	humanoid.Health = 100
	humanoid.Parent = model

	local hrp = Instance.new("Part")
	hrp.Name = "HumanoidRootPart"
	hrp.Size = Vector3.new(2, 4, 2)
	hrp.CFrame = FIXTURE_ORIGIN * CFrame.new(position)
	hrp.Anchored = true
	hrp.CanCollide = false
	hrp.Parent = model
	model.PrimaryPart = hrp

	return model, humanoid, hrp
end

return function()
	local AuditService = Loader.GetService("AuditService") :: any
	local StateService = Loader.GetService("StateService") :: any
	local CombatantService = Loader.GetService("CombatantService") :: any

	local function register(name: string, position: Vector3)
		local model = makeModel(name, position)
		model.Parent = container :: Model
		local combatant = CombatantService:RegisterNpc(model, "dummy", "TestFaction", nil)
		table.insert(combatants, combatant)
		return combatant
	end

	describe("AuditService", function()
		local combatant: any
		local mockPlayer: any

		beforeEach(function()
			local newContainer = Instance.new("Model")
			newContainer.Name = "AuditServiceTestContainer"
			newContainer.Parent = game:GetService("Workspace")
			container = newContainer

			combatants = {}
			combatant = register("Subject", Vector3.new(0, 0, 0))
			mockPlayer = { Name = "MockPlayer", UserId = 1 }
		end)

		afterEach(function()
			for _, c in ipairs(combatants) do
				CombatantService:Deregister(c)
			end
			combatants = {}
			if container then
				container:Destroy()
				container = nil :: any
			end
			combatant = nil :: any
			mockPlayer = nil :: any
		end)

		it("records player state changes under the player key", function()
			combatant.player = mockPlayer
			StateService.ActionStateChanged:Fire(combatant, "Idle", "Attacking")

			local log = AuditService:GetLog(mockPlayer)
			expect(#log).to.equal(1)
			expect(log[1].category).to.equal("State")
			expect(log[1].detail).to.equal("Idle -> Attacking")
		end)

		it("records player status changes under the player key", function()
			combatant.player = mockPlayer
			StateService.StatusApplied:Fire(combatant, "Stunned", 123)

			local log = AuditService:GetLog(mockPlayer)
			expect(#log).to.equal(1)
			expect(log[1].category).to.equal("Status")
			expect(log[1].detail).to.equal("+Stunned")
		end)

		it("does not throw or log for NPC-only state changes", function()
			combatant.player = nil
			local ok = pcall(function()
				StateService.ActionStateChanged:Fire(combatant, "Idle", "Attacking")
				StateService.StatusApplied:Fire(combatant, "Stunned", 123)
				StateService.StatusRemoved:Fire(combatant, "Stunned", 123)
			end)
			expect(ok).to.equal(true)

			local log = AuditService:GetLog(mockPlayer)
			expect(#log).to.equal(0)
		end)
	end)

	describe("AuditService finalization policy", function()
		local PlayerService = Loader.GetService("PlayerService") :: any
		local DataService = Loader.GetService("DataService") :: any

		local nextUserId = -9900
		local fakePlayers: { any } = {}

		local function makePlayer(name: string): any
			nextUserId -= 1
			local p = FakeProfileStore.makePlayer(name, nextUserId)
			table.insert(fakePlayers, p)
			return p
		end

		beforeEach(function()
			DataService:SetTestHooks({
				sessionStore = FakeProfileStore.new(ProfileFixtures.Current()),
				sendSync = function() end,
			})
		end)

		afterEach(function()
			for _, p in ipairs(fakePlayers) do
				if PlayerService:GetLifecycleState(p) ~= nil then
					PlayerService:_leave(p)
				end
				if p.Character then
					pcall(function()
						(p.Character :: Model):Destroy()
					end)
					p.Character = nil
				end
			end
			fakePlayers = {}
			DataService:SetTestHooks(nil)
		end)

		it("records events during leave teardown and drops post-finalized events", function()
			local p = makePlayer("spec_audit_final")
			PlayerService:_join(p)
			expect(PlayerService:IsReady(p)).to.equal(true)

			-- A record made while the player is Leaving must land in the still-
			-- open log; a DataService:Update inside the window emits DataChanged
			-- into the same log.
			local sawFinal = false
			local sawData = false
			local conn = PlayerService.PlayerLeaving:Connect(function(leaving: any)
				if leaving ~= p then
					return
				end
				DataService:Update(p, "Meta", function(meta: any)
					meta.TotalPlaytimeSeconds += 0
				end)
				local log = AuditService:GetLog(p)
				for _, entry in ipairs(log) do
					if entry.detail == "during-leave" then
						sawFinal = true
					end
					if entry.category == "Data" and entry.detail == "Meta" then
						sawData = true
					end
				end
				AuditService.Record(p, "Spec", "during-leave")
				log = AuditService:GetLog(p)
				for _, entry in ipairs(log) do
					if entry.detail == "during-leave" then
						sawFinal = true
					end
				end
			end)

			local baseline = AuditService:GetLogCount()
			PlayerService:_leave(p)
			conn:Disconnect()

			expect(sawFinal).to.equal(true)
			expect(sawData).to.equal(true)
			-- The log was removed at finalization — not leaked. Baseline
			-- includes p's own open log, so removal lands one below it.
			expect(AuditService:GetLogCount()).to.equal(baseline - 1)
			expect(#AuditService:GetLog(p)).to.equal(0)

			-- Post-finalized events are dropped, never recreating the log.
			AuditService.Record(p, "Spec", "post-finalized")
			expect(AuditService:GetLogCount()).to.equal(baseline - 1)
			expect(#AuditService:GetLog(p)).to.equal(0)
		end)
	end)
end
