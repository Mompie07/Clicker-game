--# selene: allow(undefined_variable)
--!strict

local Loader = require(game.ReplicatedStorage.Shared.Framework.Loader)
local GameConfig = require(game.ReplicatedStorage.Shared.Config.GameConfig)
local FakeProfileStore = require(game.ServerScriptService.Server.Specs.FakeProfileStore)
local ProfileFixtures = require(game.ReplicatedStorage.Shared.Specs.Data.ProfileFixtures)

local Players = game:GetService("Players")

return function()
	local PlayerService = Loader.GetService("PlayerService") :: any
	local CharacterService = Loader.GetService("CharacterService") :: any
	local DataService = Loader.GetService("DataService") :: any

	local nextUserId = -9500
	local fakePlayers: { any } = {}
	local spawnedModels: { Model } = {}
	local originalTimeout: number
	local originalRespawnDelay: number

	local function makeCharacterModel(name: string, rigType: Enum.HumanoidRigType?): Model
		local model: Model
		if rigType then
			model = Players:CreateHumanoidModelFromDescription(Instance.new("HumanoidDescription"), rigType)
		else
			-- Missing Humanoid + root: drives the bounded-wait failure paths.
			model = Instance.new("Model")
			model.Name = name
		end
		table.insert(spawnedModels, model)
		return model
	end

	local function makePlayer(name: string): any
		nextUserId -= 1
		local p = FakeProfileStore.makePlayer(name, nextUserId)
		table.insert(fakePlayers, p)
		return p
	end

	local function install()
		DataService:SetTestHooks({
			sessionStore = FakeProfileStore.new(ProfileFixtures.Current()),
			sendSync = function() end,
		})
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
		originalTimeout = CharacterService.SpawnStepTimeout
		originalRespawnDelay = GameConfig.RespawnDelay
		install()
	end)

	afterEach(function()
		CharacterService.SpawnStepTimeout = originalTimeout
		GameConfig.RespawnDelay = originalRespawnDelay
		for _, p in ipairs(fakePlayers) do
			cleanupPlayer(p)
		end
		fakePlayers = {}
		for _, m in ipairs(spawnedModels) do
			pcall(function()
				m:Destroy()
			end)
		end
		spawnedModels = {}
		DataService:SetTestHooks(nil)
	end)

	local function joinReady(name: string, factory: (() -> Model?)?): any
		local p = makePlayer(name)
		if factory then
			p.spawnFactory = factory
		end
		PlayerService:_join(p)
		expect(PlayerService:IsReady(p)).to.equal(true)
		return p
	end

	describe("CharacterService spawn pipeline", function()
		it("spawns a valid rig and stamps CharacterGeneration", function()
			local spawned: { any } = {}
			local conn = CharacterService.CharacterSpawned:Connect(function(player: any, character: Model)
				if player.UserId < -9000 then
					table.insert(spawned, { player = player, character = character })
				end
			end)

			local p = joinReady("spec_spawn_ok")
			task.wait(0.3)

			local character = CharacterService:GetCharacter(p)
			expect(character).to.be.ok()
			expect(character).to.equal(p.Character)
			expect(CharacterService:GetGeneration(p)).to.equal(1)
			expect((character :: Model):GetAttribute("CharacterGeneration")).to.equal(1)
			expect(character:FindFirstChildOfClass("Humanoid")).to.be.ok()
			expect(character:FindFirstChild("HumanoidRootPart")).to.be.ok()
			expect(#spawned).to.equal(1)
			conn:Disconnect()
		end)

		it("deduplicates overlapping spawn requests while one is in flight", function()
			CharacterService.SpawnStepTimeout = 0.3
			local p = joinReady("spec_spawn_overlap", function()
				return makeCharacterModel("NoHumanoid", nil)
			end)

			-- The first spawn is suspended in the bounded Humanoid wait.
			expect(p.loadCharacterCalls).to.equal(1)
			CharacterService:_requestSpawn(p)
			CharacterService:Respawn(p)
			expect(p.loadCharacterCalls).to.equal(1)

			PlayerService:_leave(p)
		end)

		it("retries once then kicks when the Humanoid never appears", function()
			CharacterService.SpawnStepTimeout = 0.05
			local spawned = 0
			local conn = CharacterService.CharacterSpawned:Connect(function(player: any)
				if player.UserId < -9000 then
					spawned += 1
				end
			end)

			local p = joinReady("spec_spawn_nohum", function()
				return makeCharacterModel("NoHumanoid", nil)
			end)
			task.wait(0.5)

			expect(p.loadCharacterCalls).to.equal(2)
			expect(p.kicked).to.be.ok()
			expect(spawned).to.equal(0)
			expect(CharacterService:GetCharacter(p)).to.equal(nil)
			conn:Disconnect()
		end)

		it("aborts without firing CharacterSpawned or kicking when the player leaves mid-construction", function()
			CharacterService.SpawnStepTimeout = 0.3
			local spawned = 0
			local conn = CharacterService.CharacterSpawned:Connect(function(player: any)
				if player.UserId < -9000 then
					spawned += 1
				end
			end)

			local p = joinReady("spec_spawn_leave", function()
				return makeCharacterModel("NoHumanoid", nil)
			end)
			expect(p.loadCharacterCalls).to.equal(1)

			PlayerService:_leave(p)
			task.wait(0.5)

			expect(spawned).to.equal(0)
			expect(p.kicked).to.equal(nil)
			expect(p.loadCharacterCalls).to.equal(1)
			expect(CharacterService:GetCharacter(p)).to.equal(nil)
			conn:Disconnect()
		end)

		it("rejects a character whose rig type does not match the configured rig", function()
			CharacterService.SpawnStepTimeout = 0.3
			local spawned = 0
			local conn = CharacterService.CharacterSpawned:Connect(function(player: any)
				if player.UserId < -9000 then
					spawned += 1
				end
			end)

			-- Config expects R6; factory hands back R15.
			local p = joinReady("spec_spawn_rig", function()
				return makeCharacterModel("WrongRig", Enum.HumanoidRigType.R15)
			end)
			task.wait(0.5)

			expect(spawned).to.equal(0)
			expect(p.loadCharacterCalls).to.equal(2)
			expect(p.kicked).to.be.ok()
			conn:Disconnect()
		end)

		it("a respawn scheduled by the old life does not fire under the replacement", function()
			GameConfig.RespawnDelay = 0.4

			local p = joinReady("spec_respawn_gen")
			task.wait(0.3)
			local charA = CharacterService:GetCharacter(p)
			expect(charA).to.be.ok()
			expect(CharacterService:GetGeneration(p)).to.equal(1)
			expect(p.loadCharacterCalls).to.equal(1)

			local died = 0
			local conn = CharacterService.CharacterDied:Connect(function(player: any)
				if player == p then
					died += 1
				end
			end)

			local humanoidA = (charA :: Model):FindFirstChildOfClass("Humanoid") :: Humanoid
			humanoidA.Health = 0
			local deadline = os.clock() + 2
			while died == 0 and os.clock() < deadline do
				task.wait(0.05)
			end
			expect(died).to.equal(1)

			-- Manual respawn lands generation 2 before the scheduled callback.
			CharacterService:Respawn(p)
			task.wait(0.3)
			expect(CharacterService:GetGeneration(p)).to.equal(2)
			expect(p.loadCharacterCalls).to.equal(2)

			-- The generation-1 scheduled callback must not trigger a third load.
			task.wait(0.5)
			expect(p.loadCharacterCalls).to.equal(2)
			conn:Disconnect()
		end)
	end)
end
