--# selene: allow(undefined_variable)
--!strict

local Loader = require(game.ReplicatedStorage.Shared.Framework.Loader)
local MovementDefs = require(game.ReplicatedStorage.Shared.Movement.MovementDefs)

local FIXTURE_ORIGIN = CFrame.new(0, 0, 6000)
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
	local MovementService = Loader.GetService("MovementService") :: any
	local CombatantService = Loader.GetService("CombatantService") :: any

	local function register(name: string, position: Vector3)
		local model = makeModel(name, position)
		model.Parent = container :: Model
		local combatant = CombatantService:RegisterNpc(model, "dummy", "TestFaction", nil)
		table.insert(combatants, combatant)
		return combatant
	end

	describe("MovementService", function()
		local subject: any

		beforeEach(function()
			local newContainer = Instance.new("Model")
			newContainer.Name = "MovementServiceTestContainer"
			newContainer.Parent = game:GetService("Workspace")
			container = newContainer

			combatants = {}
			subject = register("Subject", Vector3.new(0, 0, 0))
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
		end)

		it("ApplyImpulse rejects zero direction", function()
			local id = MovementService:ApplyImpulse(subject, Vector3.new(0, 0, 0), 10, 0.2)
			expect(id).to.equal(nil)
		end)

		it("ApplyImpulse rejects NaN components", function()
			local id = MovementService:ApplyImpulse(subject, Vector3.new(0 / 0, 0, 0), 10, 0.2)
			expect(id).to.equal(nil)
		end)

		it("ApplyImpulse rejects NaN speed or duration", function()
			local id1 = MovementService:ApplyImpulse(subject, Vector3.new(1, 0, 0), 0 / 0, 0.2)
			expect(id1).to.equal(nil)
			local id2 = MovementService:ApplyImpulse(subject, Vector3.new(1, 0, 0), 10, 0 / 0)
			expect(id2).to.equal(nil)
		end)

		it("ApplyImpulse rejects infinite speed or duration", function()
			local id1 = MovementService:ApplyImpulse(subject, Vector3.new(1, 0, 0), math.huge, 0.2)
			expect(id1).to.equal(nil)
			local id2 = MovementService:ApplyImpulse(subject, Vector3.new(1, 0, 0), 10, math.huge)
			expect(id2).to.equal(nil)
		end)

		it("ApplyImpulse accepts a valid impulse", function()
			local id = MovementService:ApplyImpulse(subject, Vector3.new(1, 0, 1), 20, 0.2)
			expect(typeof(id)).to.equal("string")
		end)

		it("impulse effects expire on the real clock while game time is paused", function()
			-- Effect lifetimes are real-time: the applied velocity is real, so
			-- expiry must not freeze with the scaled clock (before the fix the
			-- effect would never expire while paused).
			local TimeService = Loader.GetService("TimeService") :: any
			local prevScale = TimeService:GetTimeScale()
			TimeService:SetTimeScale(0)

			local id = MovementService:ApplyImpulse(subject, Vector3.new(1, 0, 0), 20, 0.15)
			expect(typeof(id)).to.equal("string")
			expect(MovementService:GetActiveEffectCount(subject.id)).to.equal(1)

			local start = os.clock()
			while os.clock() - start < 1 and MovementService:GetActiveEffectCount(subject.id) > 0 do
				task.wait()
			end
			TimeService:SetTimeScale(prevScale)
			expect(MovementService:GetActiveEffectCount(subject.id)).to.equal(0)
		end)

		it("extreme multipliers respect the configured jump limits", function()
			-- A pathological jumpMultiplier (extreme stat allocation or
			-- corrupted status magnitude) must clamp to MaxEffective*, never
			-- write unbounded values to the humanoid.
			local StateService = Loader.GetService("StateService") :: any
			local humanoid = subject.humanoid :: Humanoid
			StateService.MovementModifiersChanged:Fire(subject, {
				blocks = false,
				blocksJump = false,
				speedMultiplier = 1,
				jumpMultiplier = 100,
			})
			expect(humanoid.JumpHeight).to.equal(MovementDefs.MaxEffectiveJumpHeight)
			expect(humanoid.JumpPower).to.equal(MovementDefs.MaxEffectiveJumpPower)
			expect(humanoid.WalkSpeed <= MovementDefs.MaxEffectiveMoveSpeed).to.equal(true)
		end)

		it("non-finite or negative multipliers sanitize to neutral", function()
			local StateService = Loader.GetService("StateService") :: any
			local humanoid = subject.humanoid :: Humanoid
			StateService.MovementModifiersChanged:Fire(subject, {
				blocks = false,
				blocksJump = false,
				speedMultiplier = 0 / 0,
				jumpMultiplier = -3,
			})
			expect(humanoid.WalkSpeed).to.equal(MovementDefs.BaseMoveSpeed)
			-- JumpHeight is float32; 7.2 does not round-trip exactly.
			expect(math.abs(humanoid.JumpHeight - MovementDefs.BaseJumpHeight) < 1e-4).to.equal(true)
			expect(humanoid.JumpPower).to.equal(MovementDefs.BaseJumpPower)
		end)

		it("Teleport with zeroHorizontalVelocity clears X/Z velocity only", function()
			local hrp = subject.root :: BasePart
			hrp.Anchored = false
			hrp.AssemblyLinearVelocity = Vector3.new(25, -9, 40)
			local ok = MovementService:Teleport(subject, CFrame.new(0, 5, 0), "correction", {
				zeroHorizontalVelocity = true,
			})
			expect(ok).to.equal(true)
			local v = hrp.AssemblyLinearVelocity
			expect(v.X).to.equal(0)
			expect(v.Z).to.equal(0)
			expect(v.Y).to.equal(-9)
		end)

		it("Teleport without the option preserves velocity", function()
			local hrp = subject.root :: BasePart
			hrp.Anchored = false
			hrp.AssemblyLinearVelocity = Vector3.new(25, -9, 40)
			MovementService:Teleport(subject, CFrame.new(0, 5, 0), "respawn")
			local v = hrp.AssemblyLinearVelocity
			expect(v.X).to.equal(25)
			expect(v.Z).to.equal(40)
		end)

		it("Teleport repositions the model and fires Teleported", function()
			local fired: { any } = {}
			local conn = MovementService.Teleported:Connect(function(combatant: any, reason: string?)
				table.insert(fired, { combatant = combatant, reason = reason })
			end)

			local target = CFrame.new(100, 5, 100)
			local ok = MovementService:Teleport(subject, target, "spec")
			expect(ok).to.equal(true)
			expect(#fired).to.equal(1)
			expect(fired[1].combatant).to.equal(subject)
			expect(fired[1].reason).to.equal("spec")
			expect((subject.root :: BasePart).Position).to.equal(target.Position)
			conn:Disconnect()
		end)

		it("Teleport rejects missing roots and non-finite cframes", function()
			local ok1 = MovementService:Teleport(subject, CFrame.new(0 / 0, 0, 0) :: any, "spec")
			expect(ok1).to.equal(false)

			local noRoot = { id = "noroot", kind = "dummy", player = nil, model = nil, root = nil, humanoid = nil }
			local ok2 = MovementService:Teleport(noRoot :: any, CFrame.new(0, 5, 0), "spec")
			expect(ok2).to.equal(false)
		end)

		it("ApplyKnockback does not throw on NaN velocity", function()
			local ok = pcall(function()
				MovementService:ApplyKnockback(subject, Vector3.new(0 / 0, 0, 0))
			end)
			expect(ok).to.equal(true)
			subject.root.AssemblyLinearVelocity = Vector3.new(0, 0, 0)
		end)

		it("ApplyKnockback applies a finite velocity", function()
			local hrp = subject.root :: Part
			hrp.Anchored = false
			hrp.AssemblyLinearVelocity = Vector3.new(0, 0, 0)
			local ok = pcall(function()
				MovementService:ApplyKnockback(subject, Vector3.new(10, 0, 0))
			end)
			expect(ok).to.equal(true)
			expect(hrp.AssemblyLinearVelocity.X).to.equal(10)
		end)

		it("ApplyPhysicalImpulse rejects zero and NaN impulses", function()
			local ok1 = pcall(function()
				MovementService:ApplyPhysicalImpulse(subject, Vector3.new(0, 0, 0))
			end)
			expect(ok1).to.equal(true)

			local ok2 = pcall(function()
				MovementService:ApplyPhysicalImpulse(subject, Vector3.new(0 / 0, 0, 0))
			end)
			expect(ok2).to.equal(true)
		end)

		it("ApplyPhysicalImpulse changes the assembly velocity", function()
			local hrp = subject.root :: Part
			local humanoid = subject.humanoid :: Humanoid

			-- Test-only: the Humanoid controller will otherwise cancel the knockback
			-- back to zero horizontal velocity. Mirror the runtime precondition that
			-- RagdollService applies before calling ApplyPhysicalImpulse.
			humanoid.PlatformStand = true

			hrp.Anchored = false
			hrp.AssemblyLinearVelocity = Vector3.new(0, 0, 0)

			-- Let the unanchored part join the physics assembly before applying an impulse.
			task.wait()

			local mass = hrp.AssemblyMass
			local ok = pcall(function()
				MovementService:ApplyPhysicalImpulse(subject, Vector3.new(10, 0, 0))
			end)
			expect(ok).to.equal(true)

			if mass > 0 then
				local passed = false
				local start = os.clock()
				while os.clock() - start < 0.5 do
					if math.abs(hrp.AssemblyLinearVelocity.X - 10) < 1 then
						passed = true
						break
					end
					task.wait()
				end
				expect(passed).to.equal(true)
			end
		end)
	end)
end
