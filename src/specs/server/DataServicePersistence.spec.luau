--# selene: allow(undefined_variable)
--!strict

local Loader = require(game.ReplicatedStorage.Shared.Framework.Loader)
local Migrations = require(game.ReplicatedStorage.Shared.Data.Migrations)
local PlayerDataSchema = require(game.ReplicatedStorage.Shared.Data.PlayerDataSchema)
local ProfileFixtures = require(game.ReplicatedStorage.Shared.Specs.Data.ProfileFixtures)
local FakeProfileStore = require(game.ServerScriptService.Server.Specs.FakeProfileStore)

local function deepCopy(t: any): any
	if typeof(t) ~= "table" then
		return t
	end
	local c = {}
	for k, v in pairs(t) do
		c[k] = deepCopy(v)
	end
	return c
end

local function deepEqual(a: any, b: any): boolean
	if typeof(a) ~= "table" or typeof(b) ~= "table" then
		if a ~= a and b ~= b then
			return true
		end
		return a == b
	end
	for k, v in pairs(a) do
		if not deepEqual(v, b[k]) then
			return false
		end
	end
	for k in pairs(b) do
		if a[k] == nil then
			return false
		end
	end
	return true
end

return function()
	local DataService = Loader.GetService("DataService") :: any
	local fakePlayers: { any } = {}
	local nextUserId = -1000

	local function makePlayer(name: string): any
		nextUserId -= 1
		local p = FakeProfileStore.makePlayer(name, nextUserId)
		table.insert(fakePlayers, p)
		return p
	end

	local function install(store: any, sendSync: ((...any) -> ())?)
		DataService:SetTestHooks({
			sessionStore = store,
			sendSync = sendSync or function() end,
		})
	end

	local function waitForResult(holder: { value: any }): any
		local deadline = os.clock() + 10
		while holder.value == "pending" and os.clock() < deadline do
			task.wait(0.05)
		end
		return holder.value
	end

	afterEach(function()
		for _, p in ipairs(fakePlayers) do
			DataService:ReleaseProfile(p)
		end
		fakePlayers = {}
		DataService:SetTestHooks(nil)
	end)

	describe("profile acquisition", function()
		it("loads through the injected store, associates the user id, and sends the initial sync", function()
			local store = FakeProfileStore.new(ProfileFixtures.Current())
			local syncs: { any } = {}
			install(store, function(player: any, ...)
				table.insert(syncs, { player = player, args = table.pack(...) })
			end)
			local p = makePlayer("spec_load")
			expect(DataService:LoadProfileAsync(p)).to.equal(true)
			expect(DataService:IsLoaded(p)).to.equal(true)
			expect(store.startCalls).to.equal(1)
			expect(store.userIds[1]).to.equal(p.UserId)

			expect(#syncs).to.equal(1)
			local env = syncs[1].args[1]
			expect(typeof(env)).to.equal("table")
			expect(env.v).to.equal(2)
			expect(env.kind).to.equal("full")
			expect(env.session).to.be.ok()
			expect(env.rev).to.equal(1)
			local map = env.sections
			expect(typeof(map)).to.equal("table")
			expect(map.Currency).to.be.ok()
			expect(map.Settings).to.be.ok()
			expect(map.Meta).to.equal(nil) -- Meta is never replicated
			expect(DataService:Get(p, "Currency").Yen).to.equal(0)
		end)

		it("returns false and owns nothing when acquire returns nil", function()
			local store = FakeProfileStore.new(ProfileFixtures.Current())
			store.acquireMode = "nil"
			install(store)
			local p = makePlayer("spec_nil")
			expect(DataService:LoadProfileAsync(p)).to.equal(false)
			expect(DataService:IsLoaded(p)).to.equal(false)
			expect(store.endCalls).to.equal(0)
			expect(DataService:GetDiagnostics().counters.loadFailures > 0).to.equal(true)
		end)

		it("returns false and owns nothing when acquire throws", function()
			local store = FakeProfileStore.new(ProfileFixtures.Current())
			store.acquireMode = "error"
			install(store)
			local p = makePlayer("spec_error")
			expect(DataService:LoadProfileAsync(p)).to.equal(false)
			expect(DataService:IsLoaded(p)).to.equal(false)
			expect(store.endCalls).to.equal(0)
		end)

		it("does not re-acquire or re-sync for an already-loaded player", function()
			local store = FakeProfileStore.new(ProfileFixtures.Current())
			local syncs = 0
			install(store, function()
				syncs += 1
			end)
			local p = makePlayer("spec_dupe")
			expect(DataService:LoadProfileAsync(p)).to.equal(true)
			expect(DataService:LoadProfileAsync(p)).to.equal(true)
			expect(store.startCalls).to.equal(1)
			expect(syncs).to.equal(1)
		end)

		it("rejects a duplicate concurrent load for the same player", function()
			local store = FakeProfileStore.new(ProfileFixtures.Current())
			store.acquireMode = "waitCancel"
			install(store)
			local p = makePlayer("spec_concurrent")
			local holder = { value = "pending" }
			task.spawn(function()
				holder.value = DataService:LoadProfileAsync(p)
			end)
			task.wait(0.15)
			local ok = pcall(function()
				DataService:LoadProfileAsync(p)
			end)
			expect(ok).to.equal(false)
			p._alive = false -- trip the Cancel condition so the first load unwinds
			expect(waitForResult(holder)).to.equal(false)
			expect(DataService:IsLoaded(p)).to.equal(false)
		end)

		it("unwinds cleanly when the player departs during acquisition", function()
			local store = FakeProfileStore.new(ProfileFixtures.Current())
			store.acquireMode = "waitCancel"
			install(store)
			local p = makePlayer("spec_depart")
			local holder = { value = "pending" }
			task.spawn(function()
				holder.value = DataService:LoadProfileAsync(p)
			end)
			task.wait(0.15)
			p._alive = false
			expect(waitForResult(holder)).to.equal(false)
			expect(DataService:IsLoaded(p)).to.equal(false)
			expect(store.endCalls).to.equal(0)
			expect(DataService:GetDiagnostics().loadsInFlight).to.equal(0)
		end)

		it("unwinds cleanly when ReleaseProfile cancels an in-flight load", function()
			local store = FakeProfileStore.new(ProfileFixtures.Current())
			store.acquireMode = "waitCancel"
			install(store)
			local p = makePlayer("spec_cancel")
			local holder = { value = "pending" }
			task.spawn(function()
				holder.value = DataService:LoadProfileAsync(p)
			end)
			task.wait(0.15)
			DataService:ReleaseProfile(p)
			expect(waitForResult(holder)).to.equal(false)
			expect(DataService:IsLoaded(p)).to.equal(false)
			expect(DataService:GetDiagnostics().loadsInFlight).to.equal(0)
		end)
	end)

	describe("transactional load", function()
		it("never persists a failed validation and keeps the original bytes", function()
			local baseline = DataService:GetDiagnostics().profilesActive
			local saved = ProfileFixtures.Current()
			saved.Currency.Yen = -5
			local store = FakeProfileStore.new(saved)
			install(store)
			local p = makePlayer("spec_invalid")
			expect(DataService:LoadProfileAsync(p)).to.equal(false)
			expect(DataService:IsLoaded(p)).to.equal(false)
			expect(store.endCalls).to.equal(1)
			-- EndSession saved the acquired profile as-is: the stored bytes are
			-- the untouched original, never a half-validated working copy.
			expect(deepEqual(store.lastSavedData, saved)).to.equal(true)
			expect(p.kicked).to.equal(nil)
			expect(DataService:GetDiagnostics().profilesActive).to.equal(baseline)
		end)

		it("never persists a crashed migration and keeps the original bytes", function()
			local saved = ProfileFixtures.V1()
			local store = FakeProfileStore.new(saved)
			install(store)
			local p = makePlayer("spec_migration")
			local real = Migrations[1]
			local loaded: any = "pending"
			local ran = pcall(function()
				Migrations[1] = function()
					error("injected migration failure")
				end
				loaded = DataService:LoadProfileAsync(p)
			end)
			Migrations[1] = real
			expect(ran).to.equal(true)
			expect(loaded).to.equal(false)
			expect(store.endCalls).to.equal(1)
			expect(deepEqual(store.lastSavedData, saved)).to.equal(true)
			expect(DataService:IsLoaded(p)).to.equal(false)
		end)

		it("rejects a corrupt schema version without writing new data", function()
			local saved = { SchemaVersion = "corrupt" }
			local store = FakeProfileStore.new(saved)
			install(store)
			local p = makePlayer("spec_version")
			expect(DataService:LoadProfileAsync(p)).to.equal(false)
			expect(store.endCalls).to.equal(1)
			expect(deepEqual(store.lastSavedData, saved)).to.equal(true)
		end)

		it("loads supported historical saves through the real migration chain", function()
			local cases = {
				{ fixture = ProfileFixtures.V1(), name = "spec_v1" },
				{ fixture = ProfileFixtures.V2(), name = "spec_v2" },
				{ fixture = ProfileFixtures.V3(), name = "spec_v3" },
			}
			for _, case in ipairs(cases) do
				local store = FakeProfileStore.new(case.fixture)
				install(store)
				local p = makePlayer(case.name)
				expect(DataService:LoadProfileAsync(p)).to.equal(true)
				expect(DataService:Get(p, "SchemaVersion")).to.equal(PlayerDataSchema.SCHEMA_VERSION)
				expect(DataService:Get(p, "Settings").Controls.LongDash.kbm).to.equal("E")
				DataService:ReleaseProfile(p)
				expect(DataService:IsLoaded(p)).to.equal(false)
			end
		end)

		it("recovers and loads cleanly after a failed load", function()
			local store = FakeProfileStore.new(ProfileFixtures.Current())
			store.acquireMode = "nil"
			install(store)
			local p = makePlayer("spec_retry")
			expect(DataService:LoadProfileAsync(p)).to.equal(false)
			store.acquireMode = "ok"
			expect(DataService:LoadProfileAsync(p)).to.equal(true)
			expect(store.startCalls).to.equal(2)
			expect(DataService:IsLoaded(p)).to.equal(true)
		end)
	end)

	describe("update transactions", function()
		it("commits all sections before notifying in UpdateMulti", function()
			local store = FakeProfileStore.new(ProfileFixtures.Current())
			install(store)
			local p = makePlayer("spec_multi")
			expect(DataService:LoadProfileAsync(p)).to.equal(true)

			local seen: { any } = {}
			local conn = DataService.DataChanged:Connect(function(changedPlayer: any, section: string)
				if changedPlayer == p then
					-- At notification time BOTH commits must already be visible.
					table.insert(seen, {
						section = section,
						yen = DataService:Get(p, "Currency").Yen,
						unspent = DataService:Get(p, "Stats").UnspentPoints,
					})
				end
			end)
			DataService:UpdateMulti(p, { "Currency", "Stats" }, function(view: any)
				view.Currency.Yen += 3
				view.Stats.UnspentPoints += 1
			end)
			conn:Disconnect()

			expect(#seen).to.equal(2)
			for _, entry in ipairs(seen) do
				expect(entry.yen).to.equal(3)
				expect(entry.unspent).to.equal(1)
			end
			expect(DataService:Get(p, "Currency").Yen).to.equal(3)
			expect(DataService:Get(p, "Stats").UnspentPoints).to.equal(1)
		end)

		it("commits nothing when any section fails validation", function()
			local store = FakeProfileStore.new(ProfileFixtures.Current())
			install(store)
			local p = makePlayer("spec_atomic")
			expect(DataService:LoadProfileAsync(p)).to.equal(true)

			local notified = 0
			local conn = DataService.DataChanged:Connect(function(changedPlayer: any)
				if changedPlayer == p then
					notified += 1
				end
			end)
			local ok = pcall(function()
				DataService:UpdateMulti(p, { "Currency", "Stats" }, function(view: any)
					view.Currency.Yen = 50
					view.Stats.UnspentPoints = -1
				end)
			end)
			conn:Disconnect()

			expect(ok).to.equal(false)
			expect(DataService:Get(p, "Currency").Yen).to.equal(0)
			expect(DataService:Get(p, "Stats").UnspentPoints).to.equal(0)
			expect(notified).to.equal(0)
		end)

		it("rejects a yielding UpdateMulti mutator and commits nothing", function()
			local store = FakeProfileStore.new(ProfileFixtures.Current())
			install(store)
			local p = makePlayer("spec_yield")
			expect(DataService:LoadProfileAsync(p)).to.equal(true)

			local ok = pcall(function()
				DataService:UpdateMulti(p, { "Currency", "Stats" }, function(view: any)
					view.Currency.Yen = 99
					task.wait(0.01)
				end)
			end)
			expect(ok).to.equal(false)
			expect(DataService:Get(p, "Currency").Yen).to.equal(0)
			expect(DataService:Get(p, "Stats").UnspentPoints).to.equal(0)
		end)

		it("rejects a nested Update from inside UpdateMulti for the same player", function()
			local store = FakeProfileStore.new(ProfileFixtures.Current())
			install(store)
			local p = makePlayer("spec_reentrant")
			expect(DataService:LoadProfileAsync(p)).to.equal(true)

			local ok = pcall(function()
				DataService:UpdateMulti(p, { "Currency" }, function()
					DataService:Update(p, "Stats", function(s: any)
						s.UnspentPoints = 5
					end)
				end)
			end)
			expect(ok).to.equal(false)
			expect(DataService:Get(p, "Stats").UnspentPoints).to.equal(0)
			-- Recovered: a clean transaction still works afterward.
			DataService:Update(p, "Stats", function(s: any)
				s.UnspentPoints = 1
			end)
			expect(DataService:Get(p, "Stats").UnspentPoints).to.equal(1)
		end)

		it("discards the retained UpdateMulti view so it cannot mutate committed data", function()
			local store = FakeProfileStore.new(ProfileFixtures.Current())
			install(store)
			local p = makePlayer("spec_retained")
			expect(DataService:LoadProfileAsync(p)).to.equal(true)

			local captured: any = nil
			DataService:UpdateMulti(p, { "Currency", "Stats" }, function(view: any)
				captured = view
			end)
			captured.Currency.Yen = -999999
			captured.Stats.UnspentPoints = -1
			expect(DataService:Get(p, "Currency").Yen).to.equal(0)
			expect(DataService:Get(p, "Stats").UnspentPoints).to.equal(0)
		end)

		it("rejects malformed UpdateMulti arguments before running the mutator", function()
			local store = FakeProfileStore.new(ProfileFixtures.Current())
			install(store)
			local p = makePlayer("spec_args")
			expect(DataService:LoadProfileAsync(p)).to.equal(true)

			local ran = false
			local mutator = function()
				ran = true
			end
			expect(pcall(function()
				DataService:UpdateMulti(p, {}, mutator)
			end)).to.equal(false)
			expect(pcall(function()
				DataService:UpdateMulti(p, { "Currency", "Currency" }, mutator)
			end)).to.equal(false)
			expect(pcall(function()
				DataService:UpdateMulti(p, { "Currency", "NoSuchSection" }, mutator)
			end)).to.equal(false)
			expect(pcall(function()
				DataService:UpdateMulti(p, { "Currency", 5 :: any }, mutator)
			end)).to.equal(false)
			expect(ran).to.equal(false)
			expect(DataService:Get(p, "Currency").Yen).to.equal(0)
		end)

		it("commits nothing when the session ends inside the mutator", function()
			local store = FakeProfileStore.new(ProfileFixtures.Current())
			install(store)
			local p = makePlayer("spec_sessionloss")
			expect(DataService:LoadProfileAsync(p)).to.equal(true)
			local profile = store.createdProfiles[1]

			local notified = 0
			local conn = DataService.DataChanged:Connect(function(changedPlayer: any)
				if changedPlayer == p then
					notified += 1
				end
			end)
			local ok = pcall(function()
				DataService:UpdateMulti(p, { "Currency", "Stats" }, function(view: any)
					view.Currency.Yen += 5
					view.Stats.UnspentPoints += 2
					profile:EndSession()
				end)
			end)
			conn:Disconnect()

			-- Session loss aborts before the commit loop: neither section
			-- landed, nothing synced, and the saved bytes are the originals.
			expect(ok).to.equal(false)
			expect(notified).to.equal(0)
			expect(profile.Data.Currency.Yen).to.equal(0)
			expect(profile.Data.Stats.UnspentPoints).to.equal(0)
			expect(store.lastSavedData.Currency.Yen).to.equal(0)
			expect(store.lastSavedData.Stats.UnspentPoints).to.equal(0)
			expect(DataService:IsLoaded(p)).to.equal(false)
			expect(p.kicked).to.be.ok()
		end)

		it("syncs only replicated sections in UpdateMulti", function()
			local store = FakeProfileStore.new(ProfileFixtures.Current())
			local syncs: { any } = {}
			install(store, function(_player: any, ...)
				table.insert(syncs, table.pack(...))
			end)
			local p = makePlayer("spec_syncscope")
			expect(DataService:LoadProfileAsync(p)).to.equal(true)
			syncs = {}

			DataService:UpdateMulti(p, { "Currency", "Meta" }, function(view: any)
				view.Currency.Yen += 1
				view.Meta.TotalPlaytimeSeconds += 5
			end)
			expect(#syncs).to.equal(1)
			local env = syncs[1][1]
			expect(env.kind).to.equal("patch")
			expect(env.section).to.equal("Currency")
			expect(env.rev).to.equal(2)
			expect(env.value.Yen).to.equal(1)
			expect(DataService:Get(p, "Meta").TotalPlaytimeSeconds).to.equal(5)
		end)
	end)

	describe("notification safety", function()
		it("does not report a committed write as failed when the DataSync transport errors", function()
			local store = FakeProfileStore.new(ProfileFixtures.Current())
			install(store)
			local p = makePlayer("spec_syncfail")
			expect(DataService:LoadProfileAsync(p)).to.equal(true)

			DataService:SetTestHooks({
				sessionStore = store,
				sendSync = function()
					error("injected sync failure")
				end,
			})
			local ok = pcall(function()
				DataService:Update(p, "Currency", function(c: any)
					c.Yen += 7
				end)
			end)
			-- The commit already landed; a notification failure must not be
			-- reported to the caller as a rolled-back transaction.
			expect(ok).to.equal(true)
			expect(DataService:Get(p, "Currency").Yen).to.equal(7)
		end)

		it("keeps the commit when a DataChanged listener errors", function()
			local store = FakeProfileStore.new(ProfileFixtures.Current())
			install(store)
			local p = makePlayer("spec_listener")
			expect(DataService:LoadProfileAsync(p)).to.equal(true)

			local conn = DataService.DataChanged:Connect(function(changedPlayer: any)
				if changedPlayer == p then
					error("injected listener failure")
				end
			end)
			local ok = pcall(function()
				DataService:Update(p, "Currency", function(c: any)
					c.Yen += 2
				end)
			end)
			conn:Disconnect()
			expect(ok).to.equal(true)
			expect(DataService:Get(p, "Currency").Yen).to.equal(2)
		end)
	end)

	describe("session end", function()
		it("clears state and kicks when the active session ends", function()
			local store = FakeProfileStore.new(ProfileFixtures.Current())
			install(store)
			local p = makePlayer("spec_loss")
			expect(DataService:LoadProfileAsync(p)).to.equal(true)

			store.createdProfiles[1].OnSessionEnd:Fire()
			expect(DataService:IsLoaded(p)).to.equal(false)
			expect(p.kicked).to.be.ok()
			local ok = pcall(function()
				DataService:Update(p, "Currency", function() end)
			end)
			expect(ok).to.equal(false)
		end)

		it("a stale session-end callback cannot clear or kick a newer session", function()
			local baseline = DataService:GetDiagnostics().profilesActive
			local store = FakeProfileStore.new(ProfileFixtures.Current())
			store.autoFireOnEnd = false
			install(store)
			local p = makePlayer("spec_stale")
			expect(DataService:LoadProfileAsync(p)).to.equal(true)
			local staleProfile = store.createdProfiles[1]

			DataService:ReleaseProfile(p)
			expect(DataService:LoadProfileAsync(p)).to.equal(true)
			expect(store.createdProfiles[2]).to.be.ok()

			staleProfile.OnSessionEnd:Fire()
			expect(DataService:IsLoaded(p)).to.equal(true)
			expect(p.kicked).to.equal(nil)
			expect(DataService:GetDiagnostics().profilesActive).to.equal(baseline + 1)
		end)

		it("does not kick a still-connected player on an intentional release", function()
			local store = FakeProfileStore.new(ProfileFixtures.Current())
			install(store)
			local p = makePlayer("spec_release")
			expect(DataService:LoadProfileAsync(p)).to.equal(true)
			DataService:ReleaseProfile(p)
			expect(DataService:IsLoaded(p)).to.equal(false)
			expect(p.kicked).to.equal(nil)
		end)

		it("releasing twice is harmless and ends the session once", function()
			local store = FakeProfileStore.new(ProfileFixtures.Current())
			install(store)
			local p = makePlayer("spec_double_release")
			expect(DataService:LoadProfileAsync(p)).to.equal(true)
			DataService:ReleaseProfile(p)
			DataService:ReleaseProfile(p)
			expect(store.endCalls).to.equal(1)
			expect(DataService:IsLoaded(p)).to.equal(false)
		end)
	end)

	describe("diagnostics", function()
		it("reports a sanitized read-only snapshot", function()
			local before = DataService:GetDiagnostics().profilesActive
			local store = FakeProfileStore.new(ProfileFixtures.Current())
			install(store)
			local p = makePlayer("spec_diag")
			expect(DataService:GetDiagnostics().testHooksActive).to.equal(true)

			expect(DataService:LoadProfileAsync(p)).to.equal(true)
			expect(DataService:GetDiagnostics().profilesActive).to.equal(before + 1)
			DataService:ReleaseProfile(p)
			expect(DataService:GetDiagnostics().profilesActive).to.equal(before)

			local d = DataService:GetDiagnostics()
			expect(typeof(d.storeName)).to.equal("string")
			expect(typeof(d.counters)).to.equal("table")
			expect(typeof(d.counters.loads)).to.equal("number")
			expect(typeof(d.counters.loadFailures)).to.equal("number")
			expect(typeof(d.counters.sessionLosses)).to.equal("number")
			expect(typeof(d.counters.releases)).to.equal("number")
		end)
	end)
end
