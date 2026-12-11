--# selene: allow(undefined_variable)
--!strict

local Loader = require(game.ReplicatedStorage.Shared.Framework.Loader)
local FakeProfileStore = require(game.ServerScriptService.Server.Specs.FakeProfileStore)
local ProfileFixtures = require(game.ReplicatedStorage.Shared.Specs.Data.ProfileFixtures)
local ActionRunner = require(game.ReplicatedStorage.Shared.Combat.ActionRunner)
local ActionStates = require(game.ReplicatedStorage.Shared.State.ActionStates)
local MoveRegistry = require(game.ReplicatedStorage.Shared.Combat.MoveRegistry)

local FIXTURE_ORIGIN = CFrame.new(0, 0, 3000)

return function()
	local PlayerService = Loader.GetService("PlayerService") :: any
	local MovementService = Loader.GetService("MovementService") :: any
	local DataService = Loader.GetService("DataService") :: any
	local CombatInputService = Loader.GetService("CombatInputService") :: any
	local CombatantService = Loader.GetService("CombatantService") :: any
	local StateService = Loader.GetService("StateService") :: any
	local CooldownService = Loader.GetService("CooldownService") :: any
	local CombatService = Loader.GetService("CombatService") :: any
	local ResourceService = Loader.GetService("ResourceService") :: any
	local ActionService = Loader.GetService("ActionService") :: any
	local CharacterService = Loader.GetService("CharacterService") :: any

	describe("CombatInputService.HandleRequest", function()
		local nextUserId = -19000
		local fakePlayers: { any } = {}
		local spawnedModels: { Model } = {}
		local registeredNpcs: { any } = {}
		local npcModels: { Model } = {}
		local asyncResults: { { seq: number, verdict: string, reason: string? } } = {}
		local resultConn: any = nil

		-- NPC fixtures are tracked and torn down in afterEach so a failing
		-- assertion mid-test cannot leak a live combatant into later specs.
		local function registerNpcFixture(model: Model, behavior: string): any
			local npc = CombatantService:RegisterNpc(model, behavior, "SpecTarget", nil)
			table.insert(registeredNpcs, npc)
			table.insert(npcModels, model)
			return npc
		end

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

		-- Spec combatants spawn through the real join path at the live spawn
		-- point; these timing-sensitive asserts must be unreachable by live
		-- gameplay (stray hitboxes/statuses from real players or NPCs), so each
		-- life is teleported to an empty fixture area and anchored. Teleport is
		-- the authorized root-move path so validation history rebases cleanly.
		local function isolateCombatant(p: any)
			local c = CombatantService:GetByPlayer(p)
			local root = c and c.root or nil
			if not root then
				return
			end
			MovementService:Teleport(
				c,
				CFrame.new(FIXTURE_ORIGIN.Position) * root.CFrame.Rotation,
				"specIsolate",
				{ zeroHorizontalVelocity = true }
			)
			local r = root :: BasePart
			r.Anchored = true
		end

		local function joinSpawned(name: string): any
			local p = makePlayer(name)
			PlayerService:_join(p)
			expect(PlayerService:IsReady(p)).to.equal(true)
			local deadline = os.clock() + 8
			while not (p.Character and CombatantService:GetByPlayer(p)) and os.clock() < deadline do
				task.wait(0.05)
			end
			expect(CombatantService:GetByPlayer(p)).to.never.equal(nil)
			isolateCombatant(p)
			if p.Character then
				table.insert(spawnedModels, p.Character)
			end
			return p
		end

		local function combatantOf(p: any): any
			return CombatantService:GetByPlayer(p)
		end

		local function genOf(p: any): number
			return combatantOf(p).generation
		end

		local function waitForAsync(seq: number, timeout: number): any?
			local start = os.clock()
			while os.clock() - start < timeout do
				for _, entry in ipairs(asyncResults) do
					if entry.seq == seq then
						return entry
					end
				end
				task.wait(0.05)
			end
			return nil
		end

		local function waitForPhase(combatant: any, phase: string, timeout: number): boolean
			local start = os.clock()
			while os.clock() - start < timeout do
				local active = ActionRunner.GetActive(combatant)
				if active and active.phase == phase then
					return true
				end
				task.wait(0.02)
			end
			return false
		end

		beforeEach(function()
			install(FakeProfileStore.new(ProfileFixtures.Current()))
			asyncResults = {}
			resultConn = CombatInputService.ResultSent:Connect(function(_player: any, result: any)
				table.insert(asyncResults, { seq = result.seq, verdict = result.verdict, reason = result.reason })
			end)
		end)

		afterEach(function()
			if resultConn then
				resultConn:Disconnect()
				resultConn = nil
			end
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
			for _, m in ipairs(spawnedModels) do
				pcall(function()
					m:Destroy()
				end)
			end
			spawnedModels = {}
			for _, npc in ipairs(registeredNpcs) do
				pcall(function()
					CombatantService:Deregister(npc)
				end)
			end
			registeredNpcs = {}
			for _, m in ipairs(npcModels) do
				pcall(function()
					m:Destroy()
				end)
			end
			npcModels = {}
			DataService:SetTestHooks(nil)
		end)

		it("silently drops non-table and malformed requests before and after Ready", function()
			local notJoined = makePlayer("spec_input_notready")
			-- Malformed input is dropped before any readiness handling: no
			-- result, no exception, regardless of record existence.
			expect(CombatInputService:HandleRequest(notJoined, "garbage")).to.equal(nil)
			expect(CombatInputService:HandleRequest(notJoined, { seq = "x" })).to.equal(nil)

			local p = joinSpawned("spec_input_malformed")
			expect(CombatInputService:HandleRequest(p, "garbage")).to.equal(nil)
			expect(CombatInputService:HandleRequest(p, 5)).to.equal(nil)
			expect(CombatInputService:HandleRequest(p, {})).to.equal(nil)
			expect(CombatInputService:HandleRequest(p, { seq = 1, action = "Block", phase = "Began", hack = true })).to.equal(
				nil
			)
			-- The pipeline is unharmed: a valid request still works.
			local result = CombatInputService:HandleRequest(p, {
				seq = 1,
				action = "Block",
				phase = "Began",
			})
			expect(result).to.never.equal(nil)
			expect((result :: any).verdict).to.equal("Accepted")
		end)

		it("returns a sanitized NotReady result for a valid request with no record", function()
			local notJoined = makePlayer("spec_input_notready2")
			local result = CombatInputService:HandleRequest(notJoined, {
				seq = 7,
				action = "Block",
				phase = "Began",
				gen = 3,
			})
			expect(result).to.never.equal(nil)
			local r = result :: any
			expect(r.verdict).to.equal("Denied")
			expect(r.reason).to.equal("NotReady")
			expect(r.seq).to.equal(7)
			expect(r.action).to.equal("Block")
		end)

		it("rejects unsafe sequence values without poisoning lastSeq", function()
			local p = joinSpawned("spec_input_unsafeseq")
			for _, seq in ipairs({ 0, -1, 1.5, 1e300, 2147483648 }) do
				expect(CombatInputService:HandleRequest(p, {
					seq = seq,
					action = "Block",
					phase = "Began",
				})).to.equal(nil)
			end
			-- No poisoning: the very next honest request is still processed.
			local result = CombatInputService:HandleRequest(p, {
				seq = 1,
				action = "Block",
				phase = "Began",
			})
			expect(result).to.never.equal(nil)
			expect((result :: any).verdict).to.equal("Accepted")
		end)

		it("marks duplicate and outdated requests Stale", function()
			local p = joinSpawned("spec_input_stale")
			local first = CombatInputService:HandleRequest(p, { seq = 10, action = "Block", phase = "Began" })
			expect((first :: any).verdict).to.equal("Accepted")
			local dup = CombatInputService:HandleRequest(p, { seq = 10, action = "Parry", phase = "Began" })
			expect((dup :: any).verdict).to.equal("Stale")
			local old = CombatInputService:HandleRequest(p, { seq = 3, action = "Parry", phase = "Began" })
			expect((old :: any).verdict).to.equal("Stale")
		end)

		it("drops requests stamped with an obsolete generation", function()
			local p = joinSpawned("spec_input_gen")
			local gen = genOf(p)
			-- A request claiming another life is dropped without a result and
			-- without consuming the sequence.
			local dropped = CombatInputService:HandleRequest(p, {
				seq = 1,
				action = "Block",
				phase = "Began",
				gen = gen + 99,
			})
			expect(dropped).to.equal(nil)
			local valid = CombatInputService:HandleRequest(p, {
				seq = 1,
				action = "Block",
				phase = "Began",
				gen = gen,
			})
			expect((valid :: any).verdict).to.equal("Accepted")
		end)

		it("denies release without begin and tolerates duplicate releases", function()
			local p = joinSpawned("spec_input_release")
			local stray = CombatInputService:HandleRequest(p, { seq = 1, action = "Block", phase = "Released" })
			expect((stray :: any).verdict).to.equal("Denied")
			expect((stray :: any).reason).to.equal("InvalidRelease")

			local begin = CombatInputService:HandleRequest(p, { seq = 2, action = "Block", phase = "Began" })
			expect((begin :: any).verdict).to.equal("Accepted")
			local release = CombatInputService:HandleRequest(p, { seq = 3, action = "Block", phase = "Released" })
			expect((release :: any).verdict).to.equal("Accepted")
			local again = CombatInputService:HandleRequest(p, { seq = 4, action = "Block", phase = "Released" })
			expect((again :: any).verdict).to.equal("Denied")
			expect((again :: any).reason).to.equal("InvalidRelease")
		end)

		it("buffers an input and executes it at move end", function()
			local p = joinSpawned("spec_input_buffered")
			local first = CombatInputService:HandleRequest(p, { seq = 1, action = "LightAttack", phase = "Began" })
			expect((first :: any).verdict).to.equal("Accepted")

			-- Push late in Recovery: the entry's expiry (push + 0.3s) must
			-- outlast the move-end deadline (recovery start + 0.3s) plus drain
			-- lateness, while still landing before the move completes (~0.08s
			-- margin — heartbeat stalls delay both sides of that bound equally).
			expect(waitForPhase(combatantOf(p), "Recovery", 2)).to.equal(true)
			task.wait(0.2)
			local buffered = CombatInputService:HandleRequest(p, { seq = 2, action = "LightAttack", phase = "Began" })
			expect((buffered :: any).verdict).to.equal("Buffered")

			local resolved = waitForAsync(2, 2)
			expect(resolved).to.never.equal(nil)
			expect((resolved :: any).reason).to.equal(nil)
			expect((resolved :: any).verdict).to.equal("Accepted")
		end)

		it("expires a buffered entry on its scheduled deadline", function()
			local p = joinSpawned("spec_input_expired")
			-- A held move (Block) never completes on its own: a buffered input
			-- queued behind it has no projected move end to extend toward, so
			-- the ordinary buffer window applies and the per-entry scheduler
			-- produces the denial.
			local block = CombatInputService:HandleRequest(p, { seq = 1, action = "Block", phase = "Began" })
			expect((block :: any).verdict).to.equal("Accepted")

			local buffered = CombatInputService:HandleRequest(p, { seq = 2, action = "LightAttack", phase = "Began" })
			expect((buffered :: any).verdict).to.equal("Buffered")

			local expired = waitForAsync(2, 2)
			expect(expired).to.never.equal(nil)
			expect((expired :: any).verdict).to.equal("Denied")
			expect((expired :: any).reason).to.equal("BufferExpired")
		end)

		it("defers a release until the last stacked Blockstun handle is gone", function()
			local p = joinSpawned("spec_input_blockstun")
			local combatant = combatantOf(p)

			local begin = CombatInputService:HandleRequest(p, { seq = 1, action = "Block", phase = "Began" })
			expect((begin :: any).verdict).to.equal("Accepted")
			expect(StateService:GetActionStateOf(combatant)).to.equal(ActionStates.Blocking)

			local h1 = StateService:ApplyStatusTo(combatant, "Blockstun", { source = "spec1" })
			local h2 = StateService:ApplyStatusTo(combatant, "Blockstun", { source = "spec2" })

			local release = CombatInputService:HandleRequest(p, { seq = 2, action = "Block", phase = "Released" })
			expect((release :: any).verdict).to.equal("Accepted")
			expect(StateService:GetActionStateOf(combatant)).to.equal(ActionStates.Blocking)

			-- Removing the first of two Blockstun handles must NOT release the
			-- block: the deferred release waits for the last handle.
			StateService:RemoveStatus(h1)
			expect(StateService:GetActionStateOf(combatant)).to.equal(ActionStates.Blocking)
			expect(ActionRunner.GetActive(combatant)).to.never.equal(nil)

			StateService:RemoveStatus(h2)
			expect(ActionRunner.GetActive(combatant)).to.equal(nil)
			expect(StateService:GetActionStateOf(combatant)).to.equal(ActionStates.Idle)
		end)

		it("reset clears input state but never erases recovery", function()
			local p = joinSpawned("spec_input_reset")
			local combatant = combatantOf(p)

			local begin = CombatInputService:HandleRequest(p, { seq = 1, action = "Block", phase = "Began" })
			expect((begin :: any).verdict).to.equal("Accepted")
			CooldownService:Start(combatant, "M1Combo", 5)

			expect(CombatInputService:HandleReset(p)).to.equal(true)
			-- Recovery survives the reset: the cooldown is intact and still
			-- denies the M1 restart.
			expect(CooldownService:IsOnCooldown(combatant, "M1Combo")).to.equal(true)
			local denied = CombatInputService:HandleRequest(p, { seq = 2, action = "LightAttack", phase = "Began" })
			expect((denied :: any).verdict).to.equal("Denied")
			expect((denied :: any).reason).to.equal("Cooldown")
		end)

		it("routes all four technique slot inputs to the equipped loadout", function()
			local p = joinSpawned("spec_input_tech")
			local combatant = combatantOf(p)
			local seq = 0
			local function began(action: string)
				seq += 1
				return CombatInputService:HandleRequest(p, { seq = seq, action = action, phase = "Began" })
			end

			for slot = 1, 4 do
				ResourceService:Set(combatant, "CursedEnergy", ResourceService:GetMax(combatant, "CursedEnergy"))
				local result = began(`TechniqueSlot{slot}`)
				expect(result).to.never.equal(nil)
				local r = result :: any
				expect(r.verdict).to.equal("Accepted")
				expect(r.moveId).to.equal(`Technique{slot}`)
				CombatService:Interrupt(combatant, "spec")
				expect(StateService:GetActionStateOf(combatant)).to.equal("Idle")
			end
		end)

		it("applies legality checks to technique slot inputs", function()
			local p = joinSpawned("spec_input_techlegal")
			local combatant = combatantOf(p)
			local seq = 0
			local function began(action: string)
				seq += 1
				return CombatInputService:HandleRequest(p, { seq = seq, action = action, phase = "Began" })
			end

			local silence = StateService:ApplyStatusTo(combatant, "Silenced", { source = "spec", duration = 5 })
			local denied = began("TechniqueSlot1")
			expect((denied :: any).verdict).to.equal("Denied")
			expect((denied :: any).reason).to.equal("Silenced")
			StateService:RemoveStatus(silence)
			expect(ActionRunner.GetActive(combatant)).to.equal(nil)

			-- An equipped-but-locked move is MoveUnavailable through the real
			-- slot path.
			DataService:Update(p, "Abilities", function(abilities: any)
				abilities.Unlocked.Technique2 = nil
			end)
			local locked = began("TechniqueSlot2")
			expect((locked :: any).verdict).to.equal("Denied")
			expect((locked :: any).reason).to.equal("MoveUnavailable")

			CooldownService:Start(combatant, "Technique1", 5)
			local onCooldown = began("TechniqueSlot1")
			expect((onCooldown :: any).verdict).to.equal("Denied")
			expect((onCooldown :: any).reason).to.equal("Cooldown")
		end)

		it("keeps a buffered M1 alive through whiff recovery across send delays", function()
			local p = joinSpawned("spec_input_m1whiff")
			local combatant = combatantOf(p)
			local seq = 0
			local function began(action: string)
				seq += 1
				return CombatInputService:HandleRequest(p, { seq = seq, action = action, phase = "Began" })
			end
			local function waitIdle(timeout: number): boolean
				local start = os.clock()
				while os.clock() - start < timeout do
					if ActionRunner.GetActive(combatant) == nil then
						return true
					end
					task.wait(0.02)
				end
				return false
			end

			-- Whiff recovery (0.5s) outlasts the ordinary 0.3s buffer window;
			-- a buffered press must live until the move actually ends.
			for _, delay in ipairs({ 0.05, 0.1, 0.18 }) do
				-- Let the 0.7s combo window (and any finisher lockout) lapse
				-- so each iteration chains from M1_1 deterministically.
				task.wait(0.85)
				local first = began("LightAttack")
				expect((first :: any).verdict).to.equal("Accepted")
				expect(waitForPhase(combatant, "Recovery", 2)).to.equal(true)
				task.wait(delay)

				local buffered = began("LightAttack")
				expect((buffered :: any).verdict).to.equal("Buffered")

				local resolved = waitForAsync(seq, 3)
				expect(resolved).to.never.equal(nil)
				expect(resolved.verdict).to.equal("Accepted")
				expect(waitIdle(3)).to.equal(true)
			end
		end)

		it("keeps held M1 chaining on hit across send delays", function()
			local p = joinSpawned("spec_input_m1hit")
			local combatant = combatantOf(p)
			local root = combatant.root :: BasePart

			local targetModel = Instance.new("Model")
			targetModel.Name = "SpecHitTarget"
			local humanoid = Instance.new("Humanoid")
			humanoid.MaxHealth = 500
			humanoid.Health = 500
			humanoid.Parent = targetModel
			local hrp = Instance.new("Part")
			hrp.Name = "HumanoidRootPart"
			hrp.Size = Vector3.new(2, 4, 2)
			hrp.CFrame = root.CFrame * CFrame.new(0, 0, -3)
			hrp.Anchored = true
			hrp.CanCollide = false
			hrp.Parent = targetModel
			targetModel.PrimaryPart = hrp
			targetModel.Parent = game:GetService("Workspace")
			registerNpcFixture(targetModel, "dummy")

			local seq = 0
			local function began(action: string)
				seq += 1
				return CombatInputService:HandleRequest(p, { seq = seq, action = action, phase = "Began" })
			end
			local function waitIdle(timeout: number): boolean
				local start = os.clock()
				while os.clock() - start < timeout do
					if ActionRunner.GetActive(combatant) == nil then
						return true
					end
					task.wait(0.02)
				end
				return false
			end

			for _, delay in ipairs({ 0.05, 0.12, 0.25 }) do
				-- Let the 0.7s combo window (and any finisher lockout) lapse
				-- so each iteration chains from M1_1 deterministically.
				task.wait(0.85)
				local first = began("LightAttack")
				expect((first :: any).verdict).to.equal("Accepted")
				expect(waitForPhase(combatant, "Recovery", 2)).to.equal(true)
				task.wait(delay)

				local press = began("LightAttack")
				local r = press :: any
				if r.verdict == "Buffered" then
					local resolved = waitForAsync(seq, 3)
					expect(resolved).to.never.equal(nil)
					expect(resolved.verdict).to.equal("Accepted")
				else
					-- Past the chain delay the cancel rule fires immediately.
					expect(r.verdict).to.equal("Accepted")
				end
				expect(waitIdle(3)).to.equal(true)
			end
		end)

		it("keeps held M1 chaining through a blocked hit's recovery", function()
			local p = joinSpawned("spec_input_m1block")
			local combatant = combatantOf(p)
			local root = combatant.root :: BasePart

			local targetModel = Instance.new("Model")
			targetModel.Name = "SpecBlockTarget"
			local humanoid = Instance.new("Humanoid")
			humanoid.MaxHealth = 500
			humanoid.Health = 500
			humanoid.Parent = targetModel
			local hrp = Instance.new("Part")
			hrp.Name = "HumanoidRootPart"
			hrp.Size = Vector3.new(2, 4, 2)
			-- Face the attacker so the hit is frontal and actually blocked.
			hrp.CFrame = root.CFrame * CFrame.new(0, 0, -3) * CFrame.Angles(0, math.pi, 0)
			hrp.Anchored = true
			hrp.CanCollide = false
			hrp.Parent = targetModel
			targetModel.PrimaryPart = hrp
			targetModel.Parent = game:GetService("Workspace")
			local target = registerNpcFixture(targetModel, "dummy")
			expect(StateService:TryTransition(target, "Blocking")).to.equal(true)

			local seq = 0
			local function began(action: string)
				seq += 1
				return CombatInputService:HandleRequest(p, { seq = seq, action = action, phase = "Began" })
			end
			local function waitIdle(timeout: number): boolean
				local start = os.clock()
				while os.clock() - start < timeout do
					if ActionRunner.GetActive(combatant) == nil then
						return true
					end
					task.wait(0.02)
				end
				return false
			end

			-- A blocked hit takes whiff recovery (0.5s) — the buffered press
			-- must survive until move end exactly like a full whiff.
			for _, delay in ipairs({ 0.05, 0.1, 0.18 }) do
				-- Let the 0.7s combo window (and any finisher lockout) lapse
				-- so each iteration chains from M1_1 deterministically.
				task.wait(0.85)
				local first = began("LightAttack")
				expect((first :: any).verdict).to.equal("Accepted")
				expect(waitForPhase(combatant, "Recovery", 2)).to.equal(true)
				task.wait(delay)

				local buffered = began("LightAttack")
				expect((buffered :: any).verdict).to.equal("Buffered")

				local resolved = waitForAsync(seq, 3)
				expect(resolved).to.never.equal(nil)
				expect(resolved.verdict).to.equal("Accepted")
				expect(waitIdle(3)).to.equal(true)
			end
		end)

		it("denies a stale-generation combatant object as Stale", function()
			local p = joinSpawned("spec_input_stalegen")
			local combatant = combatantOf(p)

			CombatantService:MarkDied(combatant, "spec")
			CharacterService:Respawn(p)

			local deadline = os.clock() + 8
			local replacement = nil
			while os.clock() < deadline do
				local c = CombatantService:GetByPlayer(p)
				if c and c ~= combatant and CombatantService:IsAlive(c) then
					replacement = c
					break
				end
				task.wait(0.05)
			end
			expect(replacement).to.never.equal(nil)
			isolateCombatant(p)
			if p.Character then
				table.insert(spawnedModels, p.Character)
			end

			local ok, reason = ActionService:Authorize(combatant, MoveRegistry.Get("M1_1") :: any)
			expect(ok).to.equal(false)
			expect(reason).to.equal("Stale")

			-- The replacement life is unaffected.
			expect(StateService:GetActionStateOf(replacement)).to.equal(ActionStates.Idle)
		end)

		it("death and respawn during every phase leaves the new life unaffected", function()
			local p = joinSpawned("spec_input_phases")
			local combatant = combatantOf(p)
			local seq = 0
			local function began()
				seq += 1
				return CombatInputService:HandleRequest(p, { seq = seq, action = "LightAttack", phase = "Began" })
			end

			for _, phase in ipairs({ "Startup", "Active", "Recovery" }) do
				local first = began()
				expect((first :: any).verdict).to.equal("Accepted")
				expect(waitForPhase(combatant, phase, 2)).to.equal(true)

				CombatantService:MarkDied(combatant, "spec")
				expect(ActionRunner.GetActive(combatant)).to.equal(nil)

				CharacterService:Respawn(p)
				local deadline = os.clock() + 8
				local replacement = nil
				while os.clock() < deadline do
					local c = CombatantService:GetByPlayer(p)
					if c and c ~= combatant and CombatantService:IsAlive(c) then
						replacement = c
						break
					end
					task.wait(0.05)
				end
				expect(replacement).to.never.equal(nil)
				combatant = replacement
				isolateCombatant(p)
				if p.Character then
					table.insert(spawnedModels, p.Character)
				end
				expect(StateService:GetActionStateOf(combatant)).to.equal(ActionStates.Idle)

				-- Stale scheduled phases from the dead life fire harmlessly
				-- against a stale token; the new life must still act.
				task.wait(0.3)
				local followUp = began()
				expect((followUp :: any).verdict).to.equal("Accepted")
				local idleDeadline = os.clock() + 3
				while os.clock() < idleDeadline do
					if ActionRunner.GetActive(combatant) == nil then
						break
					end
					task.wait(0.05)
				end
				expect(ActionRunner.GetActive(combatant)).to.equal(nil)
			end
		end)
	end)
end
