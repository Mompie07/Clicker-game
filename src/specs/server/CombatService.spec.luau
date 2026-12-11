--# selene: allow(undefined_variable)
--!strict

local Loader = require(game.ReplicatedStorage.Shared.Framework.Loader)
local MoveRegistry = require(game.ReplicatedStorage.Shared.Combat.MoveRegistry)
local InputResolver = require(game.ReplicatedStorage.Shared.Combat.InputResolver)
local ActionRunner = require(game.ReplicatedStorage.Shared.Combat.ActionRunner)

local FIXTURE_ORIGIN = CFrame.new(0, 0, 1000)

return function()
	local CombatantService = Loader.GetService("CombatantService") :: any
	local CombatService = Loader.GetService("CombatService") :: any
	local ActionService = Loader.GetService("ActionService") :: any
	local StateService = Loader.GetService("StateService") :: any
	local HealthService = Loader.GetService("HealthService") :: any
	local ResourceService = Loader.GetService("ResourceService") :: any
	local CooldownService = Loader.GetService("CooldownService") :: any
	local MovementService = Loader.GetService("MovementService") :: any
	local RagdollService = Loader.GetService("RagdollService") :: any
	local Scheduler = Loader.GetService("Scheduler") :: any

	describe("CombatService", function()
		local attacker: any
		local target: any
		local container: Model
		local activeHandles: { any } = {}
		-- Extra NPCs created inside tests are tracked so a failing assertion
		-- cannot leak a live combatant into later specs.
		local extraNpcs: { any } = {}

		local function makeModel(name: string, position: Vector3): (Model, Humanoid, Part)
			local model = Instance.new("Model")
			model.Name = name
			model.Parent = container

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

		-- RagdollService prebuilds a rig at RegisterNpc time and requires an
		-- R6-style model (Torso + limbs + Motor6Ds); the minimal makeModel
		-- fixture cannot ragdoll. Mirrors RagdollService.spec's builder.
		local function makeR6(name: string, position: Vector3): Model
			local model = Instance.new("Model")
			model.Name = name
			model.Parent = container

			local function part(partName: string): BasePart
				local p = Instance.new("Part")
				p.Name = partName
				p.Size = Vector3.one
				p.CFrame = FIXTURE_ORIGIN * CFrame.new(position)
				p.Anchored = true
				p.CanCollide = false
				p.Parent = model
				return p
			end

			local hrp = part("HumanoidRootPart")
			local torso = part("Torso")
			part("Head")
			part("Left Arm")
			part("Right Arm")
			part("Left Leg")
			part("Right Leg")

			local function motor(motorName: string, p0: BasePart, p1: BasePart)
				local m = Instance.new("Motor6D")
				m.Name = motorName
				m.Part0 = p0
				m.Part1 = p1
				m.C0 = CFrame.new(0, 0.5, 0)
				m.C1 = CFrame.new(0, -0.5, 0)
				m.Parent = if motorName == "RootJoint" then p0 else torso
			end

			motor("RootJoint", hrp, torso)
			motor("Neck", torso, model:FindFirstChild("Head") :: BasePart)
			motor("Left Shoulder", torso, model:FindFirstChild("Left Arm") :: BasePart)
			motor("Right Shoulder", torso, model:FindFirstChild("Right Arm") :: BasePart)
			motor("Left Hip", torso, model:FindFirstChild("Left Leg") :: BasePart)
			motor("Right Hip", torso, model:FindFirstChild("Right Leg") :: BasePart)

			local humanoid = Instance.new("Humanoid")
			humanoid.MaxHealth = 100
			humanoid.Health = 100
			humanoid.Parent = model

			model.PrimaryPart = hrp
			return model
		end

		local function executeMove(subject: any, moveId: string, opts: any?)
			local def = MoveRegistry.Get(moveId)
			local ok, reason, reservation = ActionService:Authorize(subject, def)
			if not ok then
				return false, reason
			end
			local execOk, execReason = CombatService:Execute(subject, def, {
				direction = opts and opts.direction,
				holdRatio = opts and opts.holdRatio,
				reservation = reservation,
			})
			return execOk, execReason
		end

		local function waitForActionState(subject, state: string, timeout: number): boolean
			local start = os.clock()
			while os.clock() - start < timeout do
				if StateService:GetActionStateOf(subject) == state then
					return true
				end
				task.wait()
			end
			return false
		end

		beforeEach(function()
			container = Instance.new("Model")
			container.Name = "CombatTestContainer"
			container.Parent = game:GetService("Workspace")

			local attackerModel = makeModel("Attacker", Vector3.new(0, 0, 0))
			attacker = CombatantService:RegisterNpc(attackerModel, "dummy", "A", nil)

			local targetModel = makeModel("Target", Vector3.new(0, 0, -3.5))
			target = CombatantService:RegisterNpc(targetModel, "dummy", "B", nil)
		end)

		afterEach(function()
			-- A test that swaps the time provider must never leak it into
			-- later specs even if an assertion fires before the restore.
			ActionRunner.SetTimeProvider(Scheduler)

			for _, handle in ipairs(activeHandles) do
				if handle and handle.IsActive then
					handle:Cancel()
				end
			end
			activeHandles = {}

			if attacker then
				CombatantService:Deregister(attacker)
				attacker = nil
			end
			if target then
				CombatantService:Deregister(target)
				target = nil
			end
			for _, npc in ipairs(extraNpcs) do
				CombatantService:Deregister(npc)
			end
			extraNpcs = {}
			if container then
				container:Destroy()
				container = nil :: any
			end
		end)

		it("M1_1 hits a dummy and returns to Idle", function()
			local ok, err = executeMove(attacker, "M1_1", { direction = attacker.root.CFrame.LookVector })
			expect(ok).to.equal(true)
			expect(err).to.equal(nil)

			expect(StateService:GetActionStateOf(attacker)).to.equal("Attacking")

			expect(waitForActionState(attacker, "Idle", 2)).to.equal(true)
			expect(HealthService:GetHealth(target) < HealthService:GetMaxHealth(target)).to.equal(true)
		end)

		it("M1_2 follows M1_1 through the combo resolver", function()
			local ok, _ = executeMove(attacker, "M1_1", { direction = attacker.root.CFrame.LookVector })
			expect(ok).to.equal(true)
			expect(waitForActionState(attacker, "Idle", 2)).to.equal(true)

			local now = tick()
			local rules = (MoveRegistry.Get("M1_1") :: any).comboRules
			local moveId, _newStage = InputResolver.ResolveComboMove(
				"LightAttack",
				{ stage = 2, lastAdvanceTime = now - 0.1, lastMoveId = "M1_1" },
				now,
				0.7,
				MoveRegistry.M1_CHAIN_LENGTH,
				"M1_1",
				rules
			)
			expect(moveId).to.equal("M1_2")

			ok, _ = executeMove(attacker, moveId :: string, { direction = attacker.root.CFrame.LookVector })
			expect(ok).to.equal(true)
		end)

		it("does not hit a dead target", function()
			target.humanoid.Health = 0

			local hitFired = false
			local connection = CombatService.HitDetected:Connect(
				function(_combatant: any, _moveId: string, _targets: { any })
					hitFired = true
				end
			)

			local ok, _ = executeMove(attacker, "M1_1", { direction = attacker.root.CFrame.LookVector })
			expect(ok).to.equal(true)
			expect(waitForActionState(attacker, "Idle", 2)).to.equal(true)

			connection:Disconnect()
			expect(hitFired).to.equal(false)
		end)

		it("denies a second technique while on cooldown", function()
			ResourceService:Reset(attacker)
			local ok, _ = executeMove(attacker, "Technique1")
			expect(ok).to.equal(true)

			local ok2, err2 = executeMove(attacker, "Technique1")
			expect(ok2).to.equal(false)
			expect(err2).to.equal("Cooldown")
		end)

		it("denies a technique with insufficient cursed energy", function()
			ResourceService:Reset(attacker)
			ResourceService:Set(attacker, "CursedEnergy", 0)

			local ok, err = executeMove(attacker, "Technique1")
			expect(ok).to.equal(false)
			expect(err).to.equal("InsufficientResource")
		end)

		it("denies an attack while Blocking", function()
			local ok, _ = executeMove(attacker, "Block")
			expect(ok).to.equal(true)
			expect(StateService:GetActionStateOf(attacker)).to.equal("Blocking")

			local def = MoveRegistry.Get("M1_1")
			local ok2, err2 = ActionService:Authorize(attacker, def)
			expect(ok2).to.equal(false)
			expect(err2).to.equal("WrongState")
		end)

		it("releases a held Block and returns to Idle", function()
			local ok, _ = executeMove(attacker, "Block")
			expect(ok).to.equal(true)
			expect(StateService:GetActionStateOf(attacker)).to.equal("Blocking")

			local released = CombatService:Release(attacker)
			expect(released).to.equal(true)
			expect(StateService:GetActionStateOf(attacker)).to.equal("Idle")
		end)

		it("Block applies the Guarding status for its lifetime", function()
			local ok, _ = executeMove(attacker, "Block")
			expect(ok).to.equal(true)
			expect(StateService:HasStatusOf(attacker, "Guarding")).to.equal(true)

			CombatService:Release(attacker)
			expect(StateService:HasStatusOf(attacker, "Guarding")).to.equal(false)
		end)

		it("Release returns false when no held action is active", function()
			local released = CombatService:Release(attacker)
			expect(released).to.equal(false)
		end)

		it("starts a charged Heavy", function()
			local startedMove: string?
			local connection = CombatService.MoveStarted:Connect(function(_combatant: any, moveId: string)
				startedMove = moveId
			end)

			local ok, _ = executeMove(attacker, "Heavy", { holdRatio = 1 })
			connection:Disconnect()
			expect(ok).to.equal(true)
			expect(startedMove).to.equal("Heavy")
			expect(StateService:GetActionStateOf(attacker)).to.equal("Attacking")
		end)

		it("blocks techniques while Silenced but allows M1s", function()
			ResourceService:Reset(attacker)

			local silenceHandle = StateService:ApplyStatusTo(attacker, "Silenced", { source = "Test", duration = 5 })

			local ok1, err1 = executeMove(attacker, "Technique1")
			expect(ok1).to.equal(false)
			expect(err1).to.equal("Silenced")

			local ok2, _ = executeMove(attacker, "M1_1", { direction = attacker.root.CFrame.LookVector })
			expect(ok2).to.equal(true)

			StateService:RemoveStatus(silenceHandle)
			expect(waitForActionState(attacker, "Idle", 2)).to.equal(true)

			local ok3, _ = executeMove(attacker, "Technique1")
			expect(ok3).to.equal(true)
		end)

		it("Dash_Back accepts a direction behind the character (backdash)", function()
			local root = attacker.root :: BasePart
			local forward = root.CFrame.LookVector
			local back = -forward

			local ok, err = executeMove(attacker, "Dash_Back", { direction = back })
			expect(ok).to.equal(true)
			expect(err).to.equal(nil)

			-- The impulse velocity should match the requested backdash
			-- direction rather than being clamped to character-forward.
			local start = os.clock()
			local vel = Vector3.zero
			while os.clock() - start < 1 do
				vel = root.AssemblyLinearVelocity
				if vel.Magnitude > 1 then
					break
				end
				task.wait()
			end
			expect(vel:Dot(back) > 0).to.equal(true)
			expect(vel:Dot(forward) <= 0).to.equal(true)
		end)

		it("blocked contact does not count as a hit for chaining", function()
			-- The target spawns facing -Z (away from the attacker); a rear hit
			-- would break the block. Flip it so the attacker lands frontal.
			target.root.CFrame = target.root.CFrame * CFrame.Angles(0, math.pi, 0)
			expect(StateService:TryTransition(target, "Blocking")).to.equal(true)

			local outcomes: { string } = {}
			local endedHit: boolean? = nil
			local connHit = CombatService.HitDetected:Connect(function(_c: any, _m: string, _t: any, outcome: string?)
				table.insert(outcomes, outcome :: string)
			end)
			local connEnd = CombatService.MoveEnded:Connect(function(_c: any, _m: string, _r: string, hit: boolean?)
				endedHit = hit
			end)

			local ok, _ = executeMove(attacker, "M1_1", { direction = attacker.root.CFrame.LookVector })
			expect(ok).to.equal(true)
			expect(waitForActionState(attacker, "Idle", 2)).to.equal(true)

			connHit:Disconnect()
			connEnd:Disconnect()

			expect(#outcomes).to.equal(1)
			expect(outcomes[1]).to.equal("Blocked")
			expect(endedHit).to.equal(false)
		end)

		it("finisher lockout applies when M1_5 is cancelled after Active", function()
			local ok, _ = executeMove(attacker, "M1_5", { direction = attacker.root.CFrame.LookVector })
			expect(ok).to.equal(true)

			task.wait(0.3)
			CombatService:Interrupt(attacker, "cancelled")

			expect(CooldownService:IsOnCooldown(attacker, "M1Combo")).to.equal(true)
		end)

		it("starts the finisher lockout when M1_5 reaches Active", function()
			local ok, _ = executeMove(attacker, "M1_5", { direction = attacker.root.CFrame.LookVector })
			expect(ok).to.equal(true)

			-- Startup is 0.25s; poll the runner until the move is Active.
			local sawActive = false
			local deadline = os.clock() + 1
			while os.clock() < deadline do
				local active = ActionRunner.GetActive(attacker)
				if active and active.phase == "Active" then
					sawActive = true
					break
				end
				task.wait()
			end
			expect(sawActive).to.equal(true)

			-- The move is still inside its 0.55s Recovery, but the lockout
			-- has been counting down since Active entry.
			task.wait(0.3)
			local remaining = CooldownService:Remaining(attacker, "M1Combo")
			expect(remaining > 0).to.equal(true)
			expect(remaining < 0.55).to.equal(true)

			CombatService:Interrupt(attacker, "spec")
		end)

		it("does not start the finisher lockout when M1_5 dies before Active", function()
			local ok, _ = executeMove(attacker, "M1_5", { direction = attacker.root.CFrame.LookVector })
			expect(ok).to.equal(true)

			CombatService:Interrupt(attacker, "cancelled")
			expect(CooldownService:IsOnCooldown(attacker, "M1Combo")).to.equal(false)
		end)

		it("leaves state, cooldown, and resources untouched when the reservation commit fails", function()
			ResourceService:Reset(attacker)
			ResourceService:Set(attacker, "CursedEnergy", ResourceService:GetMax(attacker, "CursedEnergy"))

			local def = MoveRegistry.Get("Technique1")
			local ok, _reason, reservation = ActionService:Authorize(attacker, def)
			expect(ok).to.equal(true)
			expect(reservation).to.never.equal(nil)

			-- Consume the reservation before Execute: Commit must fail at the
			-- boundary, and the combatant must be left exactly as before.
			expect((reservation :: any):Rollback()).to.equal(true)

			local started = false
			local conn = CombatService.MoveStarted:Connect(function()
				started = true
			end)
			local execOk, execReason = CombatService:Execute(attacker, def, { reservation = reservation })
			conn:Disconnect()

			expect(execOk).to.equal(false)
			expect(execReason).to.never.equal(nil)
			expect(started).to.equal(false)
			expect(StateService:GetActionStateOf(attacker)).to.equal("Idle")
			expect(CooldownService:IsOnCooldown(attacker, "Technique1")).to.equal(false)
			expect(ResourceService:Get(attacker, "CursedEnergy")).to.equal(
				ResourceService:GetMax(attacker, "CursedEnergy")
			)

			-- The combatant is unharmed: a normal move still executes.
			local ok2, _ = executeMove(attacker, "M1_1", { direction = attacker.root.CFrame.LookVector })
			expect(ok2).to.equal(true)
			expect(waitForActionState(attacker, "Idle", 2)).to.equal(true)
		end)

		it("rejects Execute without a reservation", function()
			local def = MoveRegistry.Get("M1_1")
			local execOk, execReason = CombatService:Execute(attacker, def, {} :: any)
			expect(execOk).to.equal(false)
			expect(execReason).to.equal("noReservation")
			expect(StateService:GetActionStateOf(attacker)).to.equal("Idle")
		end)

		it("rejects Execute with a reservation issued for another combatant", function()
			local def = MoveRegistry.Get("M1_1")
			local ok, _, reservation = ActionService:Authorize(target, def)
			expect(ok).to.equal(true)
			expect(reservation).to.never.equal(nil)

			local execOk, execReason = CombatService:Execute(attacker, def, { reservation = reservation })
			expect(execOk).to.equal(false)
			expect(execReason).to.equal("reservationMismatch")
			expect(StateService:GetActionStateOf(attacker)).to.equal("Idle")
			expect(ActionRunner.GetActive(attacker)).to.equal(nil)

			-- The mismatched reservation was consumed by the denial, not left
			-- holding target's resources.
			expect((reservation :: any):Commit()).to.equal(false)
		end)

		it("denies Execute on a dead combatant and consumes the reservation", function()
			local def = MoveRegistry.Get("M1_1")
			local ok, _, reservation = ActionService:Authorize(attacker, def)
			expect(ok).to.equal(true)

			CombatantService:MarkDied(attacker, "spec")

			local execOk, execReason = CombatService:Execute(attacker, def, { reservation = reservation })
			expect(execOk).to.equal(false)
			expect(execReason).to.equal("stale")
			expect(ActionRunner.GetActive(attacker)).to.equal(nil)
			expect(StateService:GetActionStateOf(attacker)).to.equal("Idle")
		end)

		it("rolls back deterministically when the runner start raises", function()
			ResourceService:Reset(attacker)
			local energy = ResourceService:Get(attacker, "CursedEnergy")
			local def = MoveRegistry.Get("Technique1")
			local ok, _, reservation = ActionService:Authorize(attacker, def)
			expect(ok).to.equal(true)
			expect(reservation).to.never.equal(nil)

			local started = false
			local conn = CombatService.MoveStarted:Connect(function()
				started = true
			end)

			-- A scheduler that throws mid-Start leaves a half-registered
			-- runner move; the commit boundary must unwind it completely.
			ActionRunner.SetTimeProvider({
				Now = function()
					return 0
				end,
				Schedule = function()
					error("spec scheduler boom")
				end,
				Unschedule = function()
					return false
				end,
			} :: any)
			local execOk, execReason = CombatService:Execute(attacker, def, { reservation = reservation })
			ActionRunner.SetTimeProvider(Scheduler)
			conn:Disconnect()

			expect(execOk).to.equal(false)
			expect(execReason).to.equal("runnerError")
			expect(started).to.equal(false)
			expect(ActionRunner.GetActive(attacker)).to.equal(nil)
			expect(StateService:GetActionStateOf(attacker)).to.equal("Idle")
			expect(CooldownService:IsOnCooldown(attacker, "Technique1")).to.equal(false)
			expect(ResourceService:Get(attacker, "CursedEnergy")).to.equal(energy)
		end)

		it("arms the finisher lockout at Active on natural completion", function()
			local endReason: string? = nil
			local conn = CombatService.MoveEnded:Connect(function(_c: any, _m: string, reason: string)
				endReason = reason
			end)

			local ok, _ = executeMove(attacker, "M1_5", { direction = attacker.root.CFrame.LookVector })
			expect(ok).to.equal(true)

			local deadline = os.clock() + 2
			local sawActive = false
			while os.clock() < deadline do
				local active = ActionRunner.GetActive(attacker)
				if active and active.phase == "Active" then
					sawActive = true
					break
				end
				task.wait()
			end
			expect(sawActive).to.equal(true)
			-- Lockout counts down from Active entry while the move still runs.
			expect(CooldownService:IsOnCooldown(attacker, "M1Combo")).to.equal(true)

			expect(waitForActionState(attacker, "Idle", 3)).to.equal(true)
			conn:Disconnect()
			expect(endReason).to.equal("completed")
		end)

		it("allows a legal post-hit cancel out of M1_5 while the lockout is armed", function()
			-- M1_5's damage profile ragdolls; the target needs a real R6 rig.
			CombatantService:Deregister(target)
			target = CombatantService:RegisterNpc(makeR6("TargetR6", Vector3.new(0, 0, -3.5)), "dummy", "B", nil)

			local ok, _ = executeMove(attacker, "M1_5", { direction = attacker.root.CFrame.LookVector })
			expect(ok).to.equal(true)

			local deadline = os.clock() + 2
			local sawRecovery = false
			while os.clock() < deadline do
				local active = ActionRunner.GetActive(attacker)
				if active and active.phase == "Recovery" then
					sawRecovery = true
					break
				end
				task.wait()
			end
			expect(sawRecovery).to.equal(true)
			expect(ActionRunner.GetDidHit(attacker)).to.equal(true)
			expect(CooldownService:IsOnCooldown(attacker, "M1Combo")).to.equal(true)

			-- Recovery→Block is an authored cancel rule on the finisher; the
			-- armed M1Combo lockout gates M1 restarts, not legal cancels.
			local blockDef = MoveRegistry.Get("Block")
			expect(ActionService:CanReplace(attacker, blockDef :: any)).to.equal(true)
			CombatService:Interrupt(attacker, "cancelled")
			local ok2, _ = executeMove(attacker, "Block")
			expect(ok2).to.equal(true)
			expect(StateService:GetActionStateOf(attacker)).to.equal("Blocking")
			CombatService:Release(attacker)
		end)

		it("a first-target parry cancels the window before it reaches the second target", function()
			-- Both targets face the attacker with a live Parry window;
			-- whichever is resolved first parries the move — the survivor
			-- must never be reached by the dead move's hitbox.
			local secondModel = makeModel("Target2", Vector3.new(0, 0, -3.5))
			local target2 = CombatantService:RegisterNpc(secondModel, "dummy", "B", nil)
			table.insert(extraNpcs, target2)

			target.root.CFrame = target.root.CFrame * CFrame.Angles(0, math.pi, 0)
			target2.root.CFrame = target2.root.CFrame * CFrame.Angles(0, math.pi, 0)
			StateService:ApplyStatusTo(target, "Parrying", { duration = 5, source = "spec" })
			StateService:ApplyStatusTo(target2, "Parrying", { duration = 5, source = "spec" })

			local parries = 0
			local conn = CombatService.HitDetected:Connect(function(_c: any, _m: string, _t: any, outcome: string?)
				if outcome == "Parried" then
					parries += 1
				end
			end)

			local ok, _ = executeMove(attacker, "M1_1", { direction = attacker.root.CFrame.LookVector })
			expect(ok).to.equal(true)

			-- Past the hitbox window's lifetime; a leaked heartbeat would add
			-- a second parry resolution here.
			task.wait(0.5)
			conn:Disconnect()

			expect(parries).to.equal(1)
			expect(ActionRunner.GetActive(attacker)).to.equal(nil)
		end)

		it("undercharged Heavy damages but does not ragdoll", function()
			local ok, _ =
				executeMove(attacker, "Heavy", { direction = attacker.root.CFrame.LookVector, holdRatio = 0.2 })
			expect(ok).to.equal(true)
			expect(waitForActionState(attacker, "Idle", 3)).to.equal(true)

			expect(HealthService:GetHealth(target) < HealthService:GetMaxHealth(target)).to.equal(true)
			expect(RagdollService:IsRagdolled(target)).to.equal(false)
		end)

		it("fully charged Heavy ragdolls", function()
			-- Ragdoll requires a full R6 rig; re-register the default target
			-- with a ragdollable model before the hit lands.
			CombatantService:Deregister(target)
			target = CombatantService:RegisterNpc(makeR6("TargetR6", Vector3.new(0, 0, -3.5)), "dummy", "B", nil)

			local ok, _ = executeMove(attacker, "Heavy", { direction = attacker.root.CFrame.LookVector, holdRatio = 1 })
			expect(ok).to.equal(true)

			-- The ragdoll duration (0.5s) can expire during the attacker's
			-- recovery; observe it while the move is still running.
			local ragdolled = false
			local start = os.clock()
			while os.clock() - start < 2 do
				if RagdollService:IsRagdolled(target) then
					ragdolled = true
					break
				end
				task.wait()
			end
			expect(ragdolled).to.equal(true)

			expect(waitForActionState(attacker, "Idle", 3)).to.equal(true)
		end)

		it("stunning during Dash_Forward cancels the movement impulse", function()
			local ok, _ = executeMove(attacker, "Dash_Forward", { direction = attacker.root.CFrame.LookVector })
			expect(ok).to.equal(true)

			-- Wait out the dash startup windup before the NPC impulse exists.
			task.wait(0.15)
			expect(MovementService:GetActiveEffectCount(attacker.id)).to.equal(1)

			StateService:ApplyStatusTo(attacker, "Stunned", { source = "Test", duration = 0.1 })
			expect(MovementService:GetActiveEffectCount(attacker.id)).to.equal(0)
		end)

		it("denies an attack while Stunned", function()
			StateService:ApplyStatusTo(attacker, "Stunned", { source = "Test", duration = 5 })

			local def = MoveRegistry.Get("M1_1")
			local ok, err = ActionService:Authorize(attacker, def)
			expect(ok).to.equal(false)
			expect(err).to.equal("Stunned")
		end)
	end)
end
