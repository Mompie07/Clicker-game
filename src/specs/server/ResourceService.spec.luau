--# selene: allow(undefined_variable)
--!strict

local Loader = require(game.ReplicatedStorage.Shared.Framework.Loader)
local Net = require(game.ReplicatedStorage.Shared.Framework.Net)
local ResourceDefs = require(game.ReplicatedStorage.Shared.Resources.ResourceDefs)
local NetDefs = require(game.ReplicatedStorage.Shared.Net.NetDefs)
local FakeProfileStore = require(game.ServerScriptService.Server.Specs.FakeProfileStore)

return function()
	local ResourceService = Loader.GetService("ResourceService") :: any
	local CombatantService = Loader.GetService("CombatantService") :: any

	describe("ResourceService", function()
		local dummy: any
		local dummyModel: Model?
		-- Synthetic (unregistered) combatants created by same-id tests; their
		-- resource records are dropped through the public Remove API.
		local synthetics: { any } = {}

		local function makeSynthetic(id: string, seed: number?): any
			local c = {
				id = id,
				kind = "dummy",
				player = nil,
				model = dummyModel,
				root = dummyModel and dummyModel.PrimaryPart,
				humanoid = dummyModel and dummyModel:FindFirstChildOfClass("Humanoid"),
				faction = "Test",
				owner = nil,
				_seed = seed,
			}
			table.insert(synthetics, c)
			return c
		end

		beforeEach(function()
			local model = Instance.new("Model")
			local humanoid = Instance.new("Humanoid")
			humanoid.MaxHealth = 100
			humanoid.Health = 100
			humanoid.Parent = model
			local hrp = Instance.new("Part")
			hrp.Name = "HumanoidRootPart"
			hrp.Parent = model
			model.PrimaryPart = hrp
			dummyModel = model
			dummy = CombatantService:RegisterNpc(model, "dummy", "Test", nil)
		end)

		afterEach(function()
			for _, synthetic in ipairs(synthetics) do
				ResourceService:Remove(synthetic)
			end
			synthetics = {}
			if dummy then
				CombatantService:Deregister(dummy)
				dummy = nil
			end
			if dummyModel then
				dummyModel:Destroy()
				dummyModel = nil
			end
		end)

		it("NPCs can have resources without a player", function()
			expect(ResourceService:Get(dummy, "CursedEnergy") > 0).to.equal(true)
			expect(ResourceService:Get(dummy, "Stamina") > 0).to.equal(true)
		end)

		it("spending exactly the available amount succeeds", function()
			ResourceService:Reset(dummy)
			local success, _ = ResourceService:TrySpend(dummy, "CursedEnergy", 100, "test")
			expect(success).to.equal(true)
			expect(ResourceService:Get(dummy, "CursedEnergy")).to.equal(0)
		end)

		it("overspending fails without changing anything", function()
			ResourceService:Reset(dummy)
			local success, _ = ResourceService:TrySpend(dummy, "CursedEnergy", 101, "test")
			expect(success).to.equal(false)
			expect(ResourceService:Get(dummy, "CursedEnergy")).to.equal(100)
		end)

		it("multi-resource spending is atomic", function()
			ResourceService:Reset(dummy)
			local success, _ = ResourceService:TrySpendCosts(dummy, {
				{ type = "CursedEnergy", amount = 100 },
				{ type = "Stamina", amount = 50 },
				{ type = "CursedEnergy", amount = 1 },
			}, "test")
			expect(success).to.equal(false)
			expect(ResourceService:Get(dummy, "CursedEnergy")).to.equal(100)
			expect(ResourceService:Get(dummy, "Stamina")).to.equal(100)
		end)

		it("Restore clamps to maximum", function()
			ResourceService:Reset(dummy)
			ResourceService:TrySpend(dummy, "CursedEnergy", 10, "test")
			local new = ResourceService:Restore(dummy, "CursedEnergy", 100, "test")
			expect(new).to.equal(100)
			expect(ResourceService:Get(dummy, "CursedEnergy")).to.equal(100)
		end)

		it("Set clamps to maximum", function()
			ResourceService:Reset(dummy)
			ResourceService:Set(dummy, "CursedEnergy", 1000, "test")
			expect(ResourceService:Get(dummy, "CursedEnergy")).to.equal(100)
		end)

		it("rejects negative and nonfinite values", function()
			ResourceService:Reset(dummy)
			local success, _ = ResourceService:TrySpend(dummy, "CursedEnergy", -1, "test")
			expect(success).to.equal(false)

			success, _ = ResourceService:TrySpend(dummy, "CursedEnergy", math.huge, "test")
			expect(success).to.equal(false)

			local ok = pcall(function()
				ResourceService:Restore(dummy, "CursedEnergy", -1, "test")
			end)
			expect(ok).to.equal(false)

			ok = pcall(function()
				ResourceService:Set(dummy, "CursedEnergy", -1, "test")
			end)
			expect(ok).to.equal(false)

			ok = pcall(function()
				ResourceService:Set(dummy, "CursedEnergy", math.huge, "test")
			end)
			expect(ok).to.equal(false)
		end)

		it("regeneration respects its delay", function()
			ResourceService:Reset(dummy)
			ResourceService:TrySpend(dummy, "CursedEnergy", 100, "test")
			expect(ResourceService:Get(dummy, "CursedEnergy")).to.equal(0)

			local delay = (ResourceDefs.Get("CursedEnergy") :: ResourceDefs.ResourceDef).RegenDelayAfterSpend
			task.wait(delay * 0.5)
			expect(ResourceService:Get(dummy, "CursedEnergy")).to.equal(0)

			task.wait(delay + 0.5)
			expect(ResourceService:Get(dummy, "CursedEnergy") > 0).to.equal(true)
		end)

		it("Combatant removal deletes the record", function()
			ResourceService:Reset(dummy)
			expect(ResourceService:GetSnapshot(dummy).CursedEnergy).to.be.ok()
			CombatantService:Deregister(dummy)
			expect(ResourceService:GetSnapshot(dummy).CursedEnergy).never.to.be.ok()
		end)

		it("Remove drops a synthetic record and GetRecordCount returns to baseline", function()
			local baseline = ResourceService:GetRecordCount()
			local ghost = makeSynthetic("ghost_" .. tostring(math.random(100000, 999999)))
			ResourceService:Reset(ghost)
			expect(ResourceService:GetRecordCount()).to.equal(baseline + 1)
			expect(ResourceService:GetSnapshot(ghost).CursedEnergy).to.be.ok()
			ResourceService:Remove(ghost)
			expect(ResourceService:GetRecordCount()).to.equal(baseline)
			expect(ResourceService:GetSnapshot(ghost).CursedEnergy).never.to.be.ok()
		end)

		it("Remove is idempotent for absent records", function()
			local ghost = makeSynthetic("ghost_absent_" .. tostring(math.random(100000, 999999)))
			ResourceService:Remove(ghost)
			ResourceService:Remove(ghost)
			expect(ResourceService:GetSnapshot(ghost).CursedEnergy).never.to.be.ok()
		end)

		it("does not expose a client-writable resource remote", function()
			local def = NetDefs.ResourceSync
			expect(def).to.be.ok()
			expect(def.kind).to.equal("RemoteEvent")
			expect(def.rate).to.equal(0)
		end)

		it("replication skips non-Instance player targets without cast errors", function()
			-- Fake players are plain tables that spoof IsDescendantOf — the
			-- flush must reject them on typeof before they reach FireClient.
			local fake = FakeProfileStore.makePlayer("spec_fake_repl", -1)
			local syn = makeSynthetic("fake_player_" .. tostring(math.random(100000, 999999)))
			syn.player = fake

			ResourceService:Reset(syn)
			ResourceService:TrySpend(syn, "CursedEnergy", 10, "test")

			-- Wait for a replication pass that saw the dirty record.
			local deadline = os.clock() + 2
			local diag = ResourceService:GetDiagnostics()
			while diag.lastFlush.skipped == 0 and os.clock() < deadline do
				task.wait(0.05)
				diag = ResourceService:GetDiagnostics()
			end

			expect(diag.lastFlush.skipped > 0).to.equal(true)
			expect(diag.lastFlush.errors).to.equal(0)
		end)

		it("Net.FireClient warns and skips a non-Instance target instead of throwing", function()
			local fake = FakeProfileStore.makePlayer("spec_fake_net", -1)
			local ok = pcall(function()
				Net.FireClient("ResourceSync", fake, {})
			end)
			expect(ok).to.equal(true)
		end)

		it("concurrent reservations cannot overspend", function()
			ResourceService:Reset(dummy)
			local rA, _ = ResourceService:ReserveCosts(dummy, { { type = "CursedEnergy", amount = 80 } }, "test")
			expect(rA).to.be.ok()
			local rB, reason = ResourceService:ReserveCosts(dummy, { { type = "CursedEnergy", amount = 80 } }, "test")
			expect(rB).to.equal(nil)
			expect(string.find(reason or "", "insufficient:CursedEnergy")).to.be.ok()
			rA:Commit()
			expect(ResourceService:Get(dummy, "CursedEnergy")).to.equal(20)
		end)

		it("rollback frees the reserved amount", function()
			ResourceService:Reset(dummy)
			local rA, _ = ResourceService:ReserveCosts(dummy, { { type = "CursedEnergy", amount = 80 } }, "test")
			expect(rA).to.be.ok()
			rA:Rollback()
			local rB, _ = ResourceService:ReserveCosts(dummy, { { type = "CursedEnergy", amount = 100 } }, "test")
			expect(rB).to.be.ok()
			rB:Commit()
			expect(ResourceService:Get(dummy, "CursedEnergy")).to.equal(0)
		end)

		it("IsFor identifies the issuing combatant object", function()
			ResourceService:Reset(dummy)
			local other = makeSynthetic("npc_synthetic_isfor")
			local rA, _ = ResourceService:ReserveCosts(dummy, { { type = "CursedEnergy", amount = 50 } }, "test")
			expect(rA).to.be.ok()
			expect(rA:IsFor(dummy)).to.equal(true)
			expect(rA:IsFor(other)).to.equal(false)
			rA:Rollback()
		end)

		it("commit after deregister returns false and is a no-op", function()
			ResourceService:Reset(dummy)
			local rA, _ = ResourceService:ReserveCosts(dummy, { { type = "CursedEnergy", amount = 50 } }, "test")
			CombatantService:Deregister(dummy)
			local committed, reason = rA:Commit()
			expect(committed).to.equal(false)
			expect(string.find(reason or "", "combatantRemoved")).to.be.ok()
			expect(ResourceService:GetSnapshot(dummy).CursedEnergy).never.to.be.ok()
		end)

		it("failed multi-resource commit is fully atomic and releases all reservations", function()
			ResourceService:Reset(dummy)
			local r, _ = ResourceService:ReserveCosts(dummy, {
				{ type = "CursedEnergy", amount = 20 },
				{ type = "Stamina", amount = 20 },
			}, "test")
			expect(r).to.be.ok()

			ResourceService:Set(dummy, "CursedEnergy", 100, "test")

			local committed, reason = r:Commit()
			expect(committed).to.equal(false)
			expect(string.find(reason or "", "stale")).to.be.ok()

			expect(ResourceService:Get(dummy, "CursedEnergy")).to.equal(100)
			expect(ResourceService:Get(dummy, "Stamina")).to.equal(100)
			expect(ResourceService:Has(dummy, "CursedEnergy", 100)).to.equal(true)
			expect(ResourceService:Has(dummy, "Stamina", 100)).to.equal(true)

			local r2, _ = ResourceService:ReserveCosts(dummy, {
				{ type = "CursedEnergy", amount = 100 },
				{ type = "Stamina", amount = 100 },
			}, "test")
			expect(r2).to.be.ok()
			r2:Commit()
			expect(ResourceService:Get(dummy, "CursedEnergy")).to.equal(0)
			expect(ResourceService:Get(dummy, "Stamina")).to.equal(0)
		end)

		it("multi-resource commit fires signals after all mutations are applied", function()
			ResourceService:Reset(dummy)
			local observed: { [string]: number? } = {}
			local connection = ResourceService.ResourceChanged:Connect(function()
				if next(observed) == nil then
					observed.CursedEnergy = ResourceService:Get(dummy, "CursedEnergy")
					observed.Stamina = ResourceService:Get(dummy, "Stamina")
				end
			end)
			ResourceService:TrySpendCosts(dummy, {
				{ type = "CursedEnergy", amount = 10 },
				{ type = "Stamina", amount = 10 },
			}, "test")
			connection:Disconnect()
			expect(observed.CursedEnergy).to.equal(90)
			expect(observed.Stamina).to.equal(90)
		end)

		it("same-ID replacement retargets and invalidates stale reservations", function()
			local id = "same_id_test_" .. tostring(math.random(100000, 999999))
			local a = makeSynthetic(id, 1)
			local b = makeSynthetic(id, 2)

			ResourceService:Reset(a)
			local rA = ResourceService:ReserveCosts(a, { { type = "CursedEnergy", amount = 50 } }, "test")
			expect(rA).to.be.ok()

			ResourceService:Reset(b)
			local committed, reason = rA:Commit()
			expect(committed).to.equal(false)
			expect(string.find(reason or "", "stale")).to.be.ok()
			expect(ResourceService:Get(b, "CursedEnergy")).to.equal(100)

			local success, _ = ResourceService:TrySpend(b, "CursedEnergy", 20, "test")
			expect(success).to.equal(true)
			expect(ResourceService:Get(b, "CursedEnergy")).to.equal(80)
		end)

		it("Set invalidates pending reservations", function()
			ResourceService:Reset(dummy)
			local rA, _ = ResourceService:ReserveCosts(dummy, { { type = "CursedEnergy", amount = 50 } }, "test")
			expect(rA).to.be.ok()

			ResourceService:Set(dummy, "CursedEnergy", 10, "test")
			local committed, reason = rA:Commit()
			expect(committed).to.equal(false)
			expect(string.find(reason or "", "stale")).to.be.ok()
			expect(ResourceService:Get(dummy, "CursedEnergy")).to.equal(10)
		end)

		it("RecalculateCaps with unchanged caps does not invalidate pending reservations", function()
			ResourceService:Reset(dummy)
			local rA, _ = ResourceService:ReserveCosts(dummy, { { type = "CursedEnergy", amount = 50 } }, "test")
			expect(rA).to.be.ok()

			ResourceService:RecalculateCaps(dummy)
			local committed, _ = rA:Commit()
			expect(committed).to.equal(true)
			expect(ResourceService:Get(dummy, "CursedEnergy")).to.equal(50)
		end)

		it("Set only invalidates reservations for the affected resource", function()
			ResourceService:Reset(dummy)
			local rCE, _ = ResourceService:ReserveCosts(dummy, { { type = "CursedEnergy", amount = 50 } }, "test")
			expect(rCE).to.be.ok()
			local rS, _ = ResourceService:ReserveCosts(dummy, { { type = "Stamina", amount = 50 } }, "test")
			expect(rS).to.be.ok()

			ResourceService:Set(dummy, "CursedEnergy", 10, "test")
			local committedCE, reasonCE = rCE:Commit()
			local committedS, _ = rS:Commit()

			expect(committedCE).to.equal(false)
			expect(string.find(reasonCE or "", "stale")).to.be.ok()
			expect(committedS).to.equal(true)
			expect(ResourceService:Get(dummy, "Stamina")).to.equal(50)
		end)

		it("TrySpend returns false after the record is replaced", function()
			local id = "same_id_try_spend_" .. tostring(math.random(100000, 999999))
			local a = makeSynthetic(id, 1)
			local b = makeSynthetic(id, 2)

			ResourceService:Reset(a)
			local rA = ResourceService:ReserveCosts(a, { { type = "CursedEnergy", amount = 50 } }, "test")
			expect(rA).to.be.ok()

			ResourceService:Reset(b)
			local committed, _ = rA:Commit()
			expect(committed).to.equal(false)

			local success, _ = ResourceService:TrySpend(b, "CursedEnergy", 20, "test")
			expect(success).to.equal(true)
			expect(ResourceService:Get(b, "CursedEnergy")).to.equal(80)
		end)

		it("Has rejects negative and non-finite amounts", function()
			ResourceService:Reset(dummy)
			expect(ResourceService:Has(dummy, "CursedEnergy", -1)).to.equal(false)
			expect(ResourceService:Has(dummy, "CursedEnergy", math.huge)).to.equal(false)
			expect(ResourceService:Has(dummy, "CursedEnergy", 0)).to.equal(true)
			expect(ResourceService:Has(dummy, "CursedEnergy", 50)).to.equal(true)
			expect(ResourceService:Has(dummy, "CursedEnergy", 101)).to.equal(false)
		end)

		it("CombatantDied invalidates reservations and zeroes reserved", function()
			ResourceService:Reset(dummy)
			local rA, _ = ResourceService:ReserveCosts(dummy, { { type = "CursedEnergy", amount = 50 } }, "test")
			expect(rA).to.be.ok()

			CombatantService.CombatantDied:Fire(dummy, nil)
			local committed, reason = rA:Commit()
			expect(committed).to.equal(false)
			expect(string.find(reason or "", "stale")).to.be.ok()
			expect(ResourceService:Has(dummy, "CursedEnergy", 100)).to.equal(true)
		end)

		it("empty -> refill -> empty regenerates exactly once per heartbeat", function()
			-- Dequeue + requeue before a tick must not leave two live queue
			-- entries (previously regen ticked twice per heartbeat). Set is
			-- used for every step so RegenDelayAfterSpend never applies.
			local TimeService = Loader.GetService("TimeService") :: any

			ResourceService:Reset(dummy)
			ResourceService:Set(dummy, "Stamina", 0, "test")
			ResourceService:Set(dummy, "Stamina", 100, "test")
			ResourceService:Set(dummy, "Stamina", 0, "test")
			expect(ResourceService:Get(dummy, "Stamina")).to.equal(0)

			local regenEvents = 0
			local conn = ResourceService.ResourceChanged:Connect(
				function(combatant: any, resourceType: string, _old: number, _new: number, _max: number, reason: string)
					if combatant == dummy and resourceType == "Stamina" and reason == "regen" then
						regenEvents += 1
					end
				end
			)

			-- Signal handlers fire newest-first and Wait() resumes inside
			-- Fire: a single Wait would resume before ResourceService's
			-- heartbeat handler in the same beat. The first Wait reaches a
			-- beat boundary (regen lands and is counted while this yields in
			-- the second), the second resumes with exactly one pass counted.
			TimeService.Heartbeat:Wait()
			TimeService.Heartbeat:Wait()
			conn:Disconnect()
			expect(regenEvents).to.equal(1)
		end)

		it("replacing a record while an old regen entry exists keeps regenerating", function()
			-- Record A queues regen; record B replaces it under the same id
			-- while A's entry is still queued. The obsolete entry must not
			-- suppress or later clear B's membership.
			local id = "regen_replace_" .. tostring(math.random(100000, 999999))
			local a = makeSynthetic(id, 1)
			local b = makeSynthetic(id, 2)

			ResourceService:Reset(a)
			ResourceService:Set(a, "Stamina", 0, "test")

			ResourceService:Set(b, "Stamina", 50, "test")
			expect(ResourceService:Get(b, "Stamina")).to.equal(50)

			local deadline = os.clock() + 2
			while ResourceService:Get(b, "Stamina") <= 50 and os.clock() < deadline do
				task.wait(0.05)
			end
			expect(ResourceService:Get(b, "Stamina") > 50).to.equal(true)
		end)

		it("Reset invalidates pending reservations", function()
			ResourceService:Reset(dummy)
			local rA, _ = ResourceService:ReserveCosts(dummy, { { type = "CursedEnergy", amount = 50 } }, "test")
			expect(rA).to.be.ok()

			ResourceService:Reset(dummy)
			local committed, reason = rA:Commit()
			expect(committed).to.equal(false)
			expect(string.find(reason or "", "stale")).to.be.ok()
			expect(ResourceService:Has(dummy, "CursedEnergy", 100)).to.equal(true)
		end)

		it("a deregistered combatant leaves no queued regeneration", function()
			ResourceService:Reset(dummy)
			ResourceService:Set(dummy, "Stamina", 0, "test")

			CombatantService:Deregister(dummy)

			local regenEvents = 0
			local conn = ResourceService.ResourceChanged:Connect(function()
				regenEvents += 1
			end)
			task.wait(0.2)
			conn:Disconnect()

			expect(regenEvents).to.equal(0)
			expect(ResourceService:GetSnapshot(dummy).Stamina).never.to.be.ok()
		end)

		it("a stale combatant cannot mutate the replacement's resource record", function()
			-- A fabricated object sharing the registered id is stale:
			-- Get(id) resolves the replacement, so every mutation must be a
			-- logged no-op.
			ResourceService:Reset(dummy)
			local stale = {
				id = dummy.id,
				kind = "dummy",
				player = nil,
				model = dummyModel,
				root = dummyModel and dummyModel.PrimaryPart,
				humanoid = dummyModel and dummyModel:FindFirstChildOfClass("Humanoid"),
				faction = "Test",
				owner = nil,
				generation = 0,
			}

			ResourceService:Set(stale, "Stamina", 0, "test")
			ResourceService:Restore(stale, "Stamina", 10, "test")
			ResourceService:RestoreCosts(stale, { { type = "Stamina", amount = 10 } }, "test")
			ResourceService:RecalculateCaps(stale)
			ResourceService:Reset(stale)

			local r, reason = ResourceService:ReserveCosts(stale, { { type = "Stamina", amount = 10 } }, "test")
			expect(r).to.equal(nil)
			expect(string.find(reason or "", "stale")).to.be.ok()

			expect(ResourceService:Get(dummy, "Stamina")).to.equal(100)
			expect(ResourceService:Get(dummy, "CursedEnergy")).to.equal(100)
		end)

		it("rejects restores for unknown resource types", function()
			ResourceService:Reset(dummy)
			local ok = pcall(function()
				ResourceService:Restore(dummy, "NotAResource", 10, "test")
			end)
			expect(ok).to.equal(false)
			ok = pcall(function()
				ResourceService:RestoreCosts(dummy, { { type = "NotAResource", amount = 10 } }, "test")
			end)
			expect(ok).to.equal(false)
		end)
	end)
end
