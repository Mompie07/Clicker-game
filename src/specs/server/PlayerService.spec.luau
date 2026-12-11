--# selene: allow(undefined_variable)
--!strict

local Loader = require(game.ReplicatedStorage.Shared.Framework.Loader)
local FakeProfileStore = require(game.ServerScriptService.Server.Specs.FakeProfileStore)
local ProfileFixtures = require(game.ReplicatedStorage.Shared.Specs.Data.ProfileFixtures)

return function()
	local PlayerService = Loader.GetService("PlayerService") :: any
	local DataService = Loader.GetService("DataService") :: any

	describe("PlayerService join/leave lifecycle (fake players)", function()
		local AuditService = Loader.GetService("AuditService") :: any
		local CombatantService = Loader.GetService("CombatantService") :: any

		local nextUserId = -9000
		local fakePlayers: { any } = {}
		local spawnedModels: { Model } = {}

		local function makePlayer(name: string): any
			nextUserId -= 1
			local p = FakeProfileStore.makePlayer(name, nextUserId)
			table.insert(fakePlayers, p)
			return p
		end

		local function install(store: any)
			DataService:SetTestHooks({
				sessionStore = store,
				sendSync = function() end,
			})
		end

		local function joinReady(name: string): any
			local p = makePlayer(name)
			PlayerService:_join(p)
			expect(PlayerService:IsReady(p)).to.equal(true)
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

		afterEach(function()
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

		it("reports critical-ready startup in this session", function()
			expect(Loader.IsCriticalReady()).to.equal(true)
			expect(Loader.HasCriticalFailure()).to.equal(false)
			expect(Loader.GetServiceState("PlayerService")).to.equal("Ready")
			expect(Loader.GetServiceState("CharacterService")).to.equal("Ready")
			expect(Loader.GetServiceState("CombatantService")).to.equal("Ready")
			expect(Loader.GetServiceState("DataService")).to.equal("Ready")
			expect(Loader.GetServiceState("Scheduler")).to.equal("Ready")
		end)

		it("joins through the fake store and reaches Ready", function()
			install(FakeProfileStore.new(ProfileFixtures.Current()))
			local p = joinReady("spec_join_ok")
			expect(PlayerService:GetLifecycleState(p)).to.equal("Ready")
			expect(DataService:IsLoaded(p)).to.equal(true)
		end)

		it("marks the player non-ready before PlayerLeaving listeners run", function()
			install(FakeProfileStore.new(ProfileFixtures.Current()))
			local p = joinReady("spec_leave_contract")

			-- Ordering contract: readiness must be cleared before any listener
			-- observes PlayerLeaving, and the profile must still be loaded so
			-- synchronous final writes land inside the leave teardown.
			local observedReady: boolean? = nil
			local observedLoaded: boolean? = nil
			local finalWriteOk = false
			local conn = PlayerService.PlayerLeaving:Connect(function(leaving: any)
				if leaving ~= p then
					return
				end
				observedReady = PlayerService:IsReady(leaving)
				observedLoaded = DataService:IsLoaded(leaving)
				finalWriteOk = pcall(function()
					DataService:Update(leaving, "Meta", function(meta: any)
						meta.TotalPlaytimeSeconds += 0
					end)
				end)
			end)

			PlayerService:_leave(p)
			conn:Disconnect()

			expect(observedReady).to.equal(false)
			expect(observedLoaded).to.equal(true)
			expect(finalWriteOk).to.equal(true)
		end)

		it("finalizes once and releases the profile when leaving", function()
			local store = FakeProfileStore.new(ProfileFixtures.Current())
			install(store)
			local p = joinReady("spec_leave")

			local finalized = 0
			local conn = PlayerService.PlayerFinalized:Connect(function(fp: any)
				if fp == p then
					finalized += 1
				end
			end)

			PlayerService:_leave(p)
			conn:Disconnect()

			expect(PlayerService:GetLifecycleState(p)).to.equal(nil)
			expect(PlayerService:IsReady(p)).to.equal(false)
			expect(DataService:IsLoaded(p)).to.equal(false)
			expect(next(store.activeSessions)).to.equal(nil)
			expect(finalized).to.equal(1)
		end)

		it("finalizes when the player leaves during profile acquisition", function()
			local store = FakeProfileStore.new(ProfileFixtures.Current())
			store.acquireMode = "waitCancel"
			store.waitDeadlineSeconds = 5
			install(store)

			local p = makePlayer("spec_midload")
			local finalized = 0
			local conn = PlayerService.PlayerFinalized:Connect(function(fp: any)
				if fp == p then
					finalized += 1
				end
			end)

			task.spawn(function()
				PlayerService:_join(p)
			end)
			task.wait(0.15)
			expect(PlayerService:GetLifecycleState(p)).to.equal("Joining")

			PlayerService:_leave(p)
			expect(PlayerService:GetLifecycleState(p)).to.equal(nil)
			expect(finalized).to.equal(1)

			-- The suspended acquire observes the cancel token and unwinds
			-- without a second finalization.
			task.wait(0.4)
			expect(finalized).to.equal(1)
			expect(PlayerService:IsReady(p)).to.equal(false)
			expect(next(store.activeSessions)).to.equal(nil)
			conn:Disconnect()
		end)

		it("a throwing PlayerLeaving listener does not skip teardown", function()
			local store = FakeProfileStore.new(ProfileFixtures.Current())
			install(store)
			local p = joinReady("spec_throw")

			local finalized = 0
			local fconn = PlayerService.PlayerFinalized:Connect(function(fp: any)
				if fp == p then
					finalized += 1
				end
			end)
			local badConn = PlayerService.PlayerLeaving:Connect(function(lp: any)
				if lp == p then
					error("spec listener boom")
				end
			end)

			PlayerService:_leave(p)
			badConn:Disconnect()
			fconn:Disconnect()

			expect(DataService:IsLoaded(p)).to.equal(false)
			expect(next(store.activeSessions)).to.equal(nil)
			expect(PlayerService:GetLifecycleState(p)).to.equal(nil)
			expect(finalized).to.equal(1)
		end)

		it("a yielding PlayerLeaving listener does not block finalization", function()
			local store = FakeProfileStore.new(ProfileFixtures.Current())
			install(store)
			local p = joinReady("spec_yield")

			local finalized = 0
			local fconn = PlayerService.PlayerFinalized:Connect(function(fp: any)
				if fp == p then
					finalized += 1
				end
			end)
			local yieldConn = PlayerService.PlayerLeaving:Connect(function(lp: any)
				if lp == p then
					task.wait(0.2)
				end
			end)

			PlayerService:_leave(p)
			yieldConn:Disconnect()
			fconn:Disconnect()

			-- Teardown completes immediately: the yielding listener resumed on
			-- its own thread, not on the teardown path.
			expect(PlayerService:GetLifecycleState(p)).to.equal(nil)
			expect(DataService:IsLoaded(p)).to.equal(false)
			expect(finalized).to.equal(1)
		end)

		it("kicks a joiner when the profile cannot be acquired", function()
			local store = FakeProfileStore.new(ProfileFixtures.Current())
			store.acquireMode = "nil"
			install(store)
			local p = makePlayer("spec_noload")
			PlayerService:_join(p)
			expect(p.kicked).to.be.ok()
			expect(PlayerService:GetLifecycleState(p)).to.equal(nil)
			expect(PlayerService:IsReady(p)).to.equal(false)
		end)

		it("repeated joins, spawns, and leaves return owned counts to baseline", function()
			local store = FakeProfileStore.new(ProfileFixtures.Current())
			install(store)
			local baselineLogs = AuditService:GetLogCount()
			local baselineCombatants = #CombatantService:GetAll()

			for i = 1, 3 do
				local p = makePlayer(`spec_cycle{i}`)
				PlayerService:_join(p)
				expect(PlayerService:IsReady(p)).to.equal(true)
				-- Let the auto-spawn settle so each life is fully owned.
				local deadline = os.clock() + 5
				while PlayerService:GetLifecycleState(p) == "Ready" and not p.Character and os.clock() < deadline do
					task.wait(0.05)
				end
				if p.Character then
					table.insert(spawnedModels, p.Character)
				end
				PlayerService:_leave(p)
				expect(PlayerService:GetLifecycleState(p)).to.equal(nil)
				expect(DataService:IsLoaded(p)).to.equal(false)
			end

			expect(AuditService:GetLogCount()).to.equal(baselineLogs)
			expect(#CombatantService:GetAll()).to.equal(baselineCombatants)
			expect(next(store.activeSessions)).to.equal(nil)
		end)
	end)
end
