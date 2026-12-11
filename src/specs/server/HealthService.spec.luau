--# selene: allow(undefined_variable)
--!strict

local Loader = require(game.ReplicatedStorage.Shared.Framework.Loader)

local FIXTURE_ORIGIN = CFrame.new(0, 0, 8000)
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
	local HealthService = Loader.GetService("HealthService") :: any
	local CombatantService = Loader.GetService("CombatantService") :: any
	local Log = require(game.ReplicatedStorage.Shared.Framework.Log)

	local function register(name: string, position: Vector3)
		local model = makeModel(name, position)
		model.Parent = container :: Model
		local combatant = CombatantService:RegisterNpc(model, "dummy", "TestFaction", nil)
		table.insert(combatants, combatant)
		return combatant
	end

	describe("HealthService", function()
		local subject: any

		beforeEach(function()
			local newContainer = Instance.new("Model")
			newContainer.Name = "HealthServiceTestContainer"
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

		it("rejects heals on a dead combatant", function()
			HealthService:TakeDamage(subject, HealthService:GetMaxHealth(subject), "Test")

			local diedCount = 0
			local connection = CombatantService.CombatantDied:Connect(function()
				diedCount += 1
			end)

			local healed = HealthService:Heal(subject, 50)
			expect(healed).to.equal(0)
			expect(HealthService:GetHealth(subject)).to.equal(0)

			HealthService:TakeDamage(subject, 100, "Test")
			connection:Disconnect()
			expect(diedCount).to.equal(0)
		end)

		it("still heals a living combatant", function()
			local max = HealthService:GetMaxHealth(subject)
			HealthService:TakeDamage(subject, 30, "Test")
			expect(HealthService:GetHealth(subject)).to.equal(max - 30)

			local healed = HealthService:Heal(subject, 10)
			expect(healed).to.equal(max - 20)
			expect(HealthService:GetHealth(subject)).to.equal(max - 20)
		end)

		it("marks an NPC dead when its humanoid dies outside TakeDamage", function()
			-- Environmental death path: CombatantService connects Died on
			-- registered non-player combatants (previously nothing did, so an
			-- engine-side kill left IsDead false forever).
			local diedCount = 0
			local conn = CombatantService.CombatantDied:Connect(function()
				diedCount += 1
			end)

			local humanoid = subject.humanoid :: Humanoid
			humanoid.Health = 0
			task.wait()

			conn:Disconnect()
			expect(diedCount).to.equal(1)
			expect(CombatantService:IsDead(subject)).to.equal(true)
			expect(HealthService:GetHealth(subject)).to.equal(0)
		end)

		it("does not let an external write resurrect a dead combatant", function()
			local humanoid = subject.humanoid :: Humanoid
			HealthService:TakeDamage(subject, HealthService:GetMaxHealth(subject), "Test")
			expect(CombatantService:IsDead(subject)).to.equal(true)

			humanoid.Health = 50
			task.wait(0.1)

			expect(humanoid.Health <= 0).to.equal(true)
			expect(HealthService:GetHealth(subject)).to.equal(0)
			expect(CombatantService:IsDead(subject)).to.equal(true)
		end)

		it("re-mirrors unauthorized humanoid health drift to the record", function()
			-- This test expects a drift warning; keep it out of the output.
			local prevLevel = Log.GetMinLevel()
			Log.SetMinLevel(Log.Levels.Error)

			local humanoid = subject.humanoid :: Humanoid
			local record = HealthService:GetHealth(subject)
			humanoid.Health = record - 30
			task.wait(0.1)

			Log.SetMinLevel(prevLevel)
			expect(humanoid.Health).to.equal(record)
			expect(HealthService:GetHealth(subject)).to.equal(record)
		end)

		it("damage then heal matches the humanoid mirror and the record", function()
			local max = HealthService:GetMaxHealth(subject)
			local humanoid = subject.humanoid :: Humanoid

			HealthService:TakeDamage(subject, 30, "Test")
			expect(HealthService:GetHealth(subject)).to.equal(max - 30)
			expect(humanoid.Health).to.equal(max - 30)

			HealthService:Heal(subject, 10)
			expect(HealthService:GetHealth(subject)).to.equal(max - 20)
			expect(humanoid.Health).to.equal(max - 20)
		end)

		it("death during damage fires once and is observable as dead inside callbacks", function()
			-- Previously the mirror was written AFTER MarkDied, so listeners
			-- observed IsDead=true alongside IsAlive=true.
			local diedCount = 0
			local observedDead = false
			local conn = CombatantService.CombatantDied:Connect(function(combatant: any)
				if combatant ~= subject then
					return
				end
				diedCount += 1
				observedDead = CombatantService:IsDead(combatant)
					and not CombatantService:IsAlive(combatant)
					and HealthService:GetHealth(combatant) <= 0
					and (combatant.humanoid :: Humanoid).Health <= 0
			end)

			local _, killed = HealthService:TakeDamage(subject, HealthService:GetMaxHealth(subject), "Test")
			conn:Disconnect()

			expect(killed).to.equal(true)
			expect(diedCount).to.equal(1)
			expect(observedDead).to.equal(true)
		end)

		it("rejects non-finite and negative health amounts", function()
			local before = HealthService:GetHealth(subject)
			local beforePosture = HealthService:GetPosture(subject)

			local ok = pcall(function()
				HealthService:TakeDamage(subject, 0 / 0, "Test")
			end)
			expect(ok).to.equal(false)
			ok = pcall(function()
				HealthService:TakeDamage(subject, math.huge, "Test")
			end)
			expect(ok).to.equal(false)
			ok = pcall(function()
				HealthService:TakeDamage(subject, -5, "Test")
			end)
			expect(ok).to.equal(false)
			ok = pcall(function()
				HealthService:Heal(subject, 0 / 0)
			end)
			expect(ok).to.equal(false)
			ok = pcall(function()
				HealthService:Heal(subject, -5)
			end)
			expect(ok).to.equal(false)
			ok = pcall(function()
				HealthService:DamagePosture(subject, 0 / 0)
			end)
			expect(ok).to.equal(false)
			ok = pcall(function()
				HealthService:SetMaxHealth(subject, 0)
			end)
			expect(ok).to.equal(false)
			ok = pcall(function()
				HealthService:SetMaxHealth(subject, 0 / 0)
			end)
			expect(ok).to.equal(false)

			expect(HealthService:GetHealth(subject)).to.equal(before)
			expect(HealthService:GetPosture(subject)).to.equal(beforePosture)
		end)

		it("a stale combatant cannot mutate the replacement's record", function()
			-- A fabricated object sharing the registered id is stale:
			-- Get(id) resolves the replacement, so every mutation must be a
			-- logged no-op.
			local staleModel = makeModel("Stale", Vector3.new(50, 0, 0))
			staleModel.Parent = container :: Model
			local stale = {
				id = subject.id,
				kind = "dummy",
				player = nil,
				model = staleModel,
				root = staleModel.PrimaryPart,
				humanoid = staleModel:FindFirstChildOfClass("Humanoid"),
				faction = "Test",
				owner = nil,
				generation = 0,
			}

			local max = HealthService:GetMaxHealth(subject)
			local posture = HealthService:GetPosture(subject)

			local health, killed = HealthService:TakeDamage(stale, 30, "Test")
			expect(health).to.equal(0)
			expect(killed).to.equal(false)
			expect(HealthService:Heal(stale, 10)).to.equal(0)
			expect(HealthService:DamagePosture(stale, 10)).to.equal(0)
			expect(HealthService:SetMaxHealth(stale, 50)).to.equal(0)
			HealthService:Reset(stale)
			HealthService:ResetPosture(stale)

			expect(HealthService:GetHealth(subject)).to.equal(max)
			expect(HealthService:GetMaxHealth(subject)).to.equal(max)
			expect(HealthService:GetPosture(subject)).to.equal(posture)
			expect((subject.humanoid :: Humanoid).Health).to.equal(max)

			staleModel:Destroy()
		end)

		it("a missing record does not resurrect a dead humanoid", function()
			local deadModel, deadHumanoid = makeModel("Dead", Vector3.new(60, 0, 0))
			deadModel.Parent = container :: Model
			deadHumanoid.Health = 0

			local ghost = {
				id = "ghost_health_" .. tostring(math.random(100000, 999999)),
				kind = "dummy",
				player = nil,
				model = deadModel,
				root = deadModel.PrimaryPart,
				humanoid = deadHumanoid,
				faction = "Test",
				owner = nil,
				generation = 0,
			}

			local health, killed = HealthService:TakeDamage(ghost, 10, "Test")
			expect(health).to.equal(0)
			expect(killed).to.equal(false)
			expect(deadHumanoid.Health <= 0).to.equal(true)
			expect(HealthService:GetHealth(ghost)).to.equal(0)
		end)

		it("SetMaxHealth clamps current and mirrors to the humanoid", function()
			local humanoid = subject.humanoid :: Humanoid
			HealthService:TakeDamage(subject, 30, "Test")

			local newMax = HealthService:SetMaxHealth(subject, 50)
			expect(newMax).to.equal(50)
			expect(HealthService:GetMaxHealth(subject)).to.equal(50)
			expect(HealthService:GetHealth(subject)).to.equal(50)
			expect(humanoid.MaxHealth).to.equal(50)
			expect(humanoid.Health).to.equal(50)
		end)

		it("a combatant marked dead with a positive-health humanoid is not alive", function()
			CombatantService:MarkDied(subject, "Test")
			expect(CombatantService:IsDead(subject)).to.equal(true)
			expect(CombatantService:IsAlive(subject)).to.equal(false)

			-- The death is mirrored to the humanoid immediately, not deferred
			-- to the reconcile sweep.
			expect((subject.humanoid :: Humanoid).Health <= 0).to.equal(true)
		end)
	end)
end
