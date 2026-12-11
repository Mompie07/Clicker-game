--# selene: allow(undefined_variable)
--!strict

local Loader = require(game.ReplicatedStorage.Shared.Framework.Loader)
local FakeProfileStore = require(game.ServerScriptService.Server.Specs.FakeProfileStore)
local ProfileFixtures = require(game.ReplicatedStorage.Shared.Specs.Data.ProfileFixtures)

local Workspace = game:GetService("Workspace")

local FIXTURE_ORIGIN = CFrame.new(0, 0, 9000)

local function makeNpcModel(name: string): Model
	local model = Instance.new("Model")
	model.Name = name
	local humanoid = Instance.new("Humanoid")
	humanoid.Parent = model
	local root = Instance.new("Part")
	root.Name = "HumanoidRootPart"
	root.Anchored = true
	root.CFrame = FIXTURE_ORIGIN
	root.Parent = model
	model.PrimaryPart = root
	model.Parent = Workspace
	return model
end

return function()
	local PlayerService = Loader.GetService("PlayerService") :: any
	local CharacterService = Loader.GetService("CharacterService") :: any
	local CombatantService = Loader.GetService("CombatantService") :: any
	local DataService = Loader.GetService("DataService") :: any

	local nextUserId = -9700
	local fakePlayers: { any } = {}
	local models: { Model } = {}

	local function makePlayer(name: string): any
		nextUserId -= 1
		local p = FakeProfileStore.makePlayer(name, nextUserId)
		table.insert(fakePlayers, p)
		return p
	end

	local function joinSpawned(name: string): any
		local p = makePlayer(name)
		PlayerService:_join(p)
		expect(PlayerService:IsReady(p)).to.equal(true)
		-- Default factory produces a valid R6 rig; wait for the spawn to land.
		local deadline = os.clock() + 5
		while not p.Character and os.clock() < deadline do
			task.wait(0.05)
		end
		expect(p.Character).to.be.ok()
		table.insert(models, p.Character)
		return p
	end

	local function cleanupPlayer(p: any)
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

	beforeEach(function()
		DataService:SetTestHooks({
			sessionStore = FakeProfileStore.new(ProfileFixtures.Current()),
			sendSync = function() end,
		})
	end)

	afterEach(function()
		for _, p in ipairs(fakePlayers) do
			cleanupPlayer(p)
		end
		fakePlayers = {}
		for _, m in ipairs(models) do
			pcall(function()
				m:Destroy()
			end)
		end
		models = {}
		DataService:SetTestHooks(nil)
	end)

	describe("CombatantService identity", function()
		it("registers a player combatant carrying the spawn generation", function()
			local p = joinSpawned("spec_combatant_gen")
			local combatant = CombatantService:GetByPlayer(p)
			expect(combatant).to.be.ok()
			expect(combatant.generation).to.equal(CharacterService:GetGeneration(p))
			expect(combatant.generation).to.equal(1)
			expect(CombatantService:IsCurrent(combatant)).to.equal(true)
		end)

		it("a stale combatant's Deregister is a no-op after replacement", function()
			local p = joinSpawned("spec_combatant_stale")
			local combatantA = CombatantService:GetByPlayer(p)
			expect(combatantA).to.be.ok()

			CharacterService:Respawn(p)
			task.wait(0.3)
			local combatantB = CombatantService:GetByPlayer(p)
			expect(combatantB).to.be.ok()
			expect(combatantB).never.to.equal(combatantA)
			expect(combatantB.generation).to.equal(2)
			if p.Character then
				table.insert(models, p.Character)
			end

			expect(CombatantService:Deregister(combatantA)).to.equal(false)
			expect(CombatantService:IsCurrent(combatantB)).to.equal(true)
			expect(CombatantService:GetByPlayer(p)).to.equal(combatantB)
		end)

		it("a stale combatant's MarkDied does not kill the replacement", function()
			local p = joinSpawned("spec_combatant_die")
			local combatantA = CombatantService:GetByPlayer(p)
			expect(combatantA).to.be.ok()

			CharacterService:Respawn(p)
			task.wait(0.3)
			local combatantB = CombatantService:GetByPlayer(p)
			expect(combatantB).to.be.ok()
			if p.Character then
				table.insert(models, p.Character)
			end

			local died = 0
			local conn = CombatantService.CombatantDied:Connect(function(combatant: any)
				if combatant.id == combatantB.id then
					died += 1
				end
			end)

			CombatantService:MarkDied(combatantA, "spec-stale")
			expect(died).to.equal(0)
			expect(CombatantService:IsDead(combatantB)).to.equal(false)

			conn:Disconnect()
		end)

		it("a late CharacterDied for the old model does not kill the replacement", function()
			local p = joinSpawned("spec_combatant_latedeath")
			local combatantA = CombatantService:GetByPlayer(p)
			local modelA = p.Character
			expect(combatantA).to.be.ok()

			CharacterService:Respawn(p)
			task.wait(0.3)
			local combatantB = CombatantService:GetByPlayer(p)
			expect(combatantB).to.be.ok()
			if p.Character then
				table.insert(models, p.Character)
			end

			-- Simulate the delayed death signal for the replaced model.
			CharacterService.CharacterDied:Fire(p, modelA)
			expect(CombatantService:IsDead(combatantB)).to.equal(false)
			expect(CombatantService:IsCurrent(combatantB)).to.equal(true)
		end)

		it("Deregister removes the current object exactly once", function()
			local model = makeNpcModel("spec_npc_once")
			table.insert(models, model)
			local npc = CombatantService:RegisterNpc(model, "dummy", "TestFaction", nil)

			expect(CombatantService:Deregister(npc)).to.equal(true)
			expect(CombatantService:Get(npc.id)).to.equal(nil)
			-- Second deregister of the same object is a stale no-op.
			expect(CombatantService:Deregister(npc)).to.equal(false)
		end)

		it("destroying an NPC model deregisters its combatant", function()
			-- Cleanup responsibility for NPC model removal lives here: the
			-- Destroying connection deregisters, so no registration, index,
			-- or connection entries leak.
			local model = makeNpcModel("spec_npc_destroy")
			local npc = CombatantService:RegisterNpc(model, "dummy", "TestFaction", nil)

			local removed = 0
			local conn = CombatantService.CombatantRemoved:Connect(function(combatant: any)
				if combatant == npc then
					removed += 1
				end
			end)

			model:Destroy()
			-- Destroying handlers run at the end-of-frame deferred point, so
			-- the deregistration lands one yield later.
			task.wait()
			conn:Disconnect()

			expect(removed).to.equal(1)
			expect(CombatantService:Get(npc.id)).to.equal(nil)
			expect(CombatantService:GetByModel(model)).to.equal(nil)
		end)

		it("MarkDied emits once and keeps the first source", function()
			local model = makeNpcModel("spec_npc_source")
			table.insert(models, model)
			local npc = CombatantService:RegisterNpc(model, "dummy", "TestFaction", nil)

			local sources: { string? } = {}
			local conn = CombatantService.CombatantDied:Connect(function(combatant: any, source: string?)
				if combatant == npc then
					table.insert(sources, source)
				end
			end)

			CombatantService:MarkDied(npc, "first")
			CombatantService:MarkDied(npc, "second")
			conn:Disconnect()

			expect(#sources).to.equal(1)
			expect(sources[1]).to.equal("first")
		end)
	end)
end
