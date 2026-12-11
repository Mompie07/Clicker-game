--# selene: allow(undefined_variable)
--!strict

local Loader = require(game.ReplicatedStorage.Shared.Framework.Loader)

local FIXTURE_ORIGIN = CFrame.new(0, 0, 9000)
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

local function makeRequest(attacker: any, target: any, canParry: boolean?)
	return {
		attacker = attacker,
		target = target,
		baseDamage = 10,
		damageType = "Physical",
		hitstun = 0,
		knockback = nil,
		guardDamage = 0,
		postureDamage = 0,
		chipDamagePct = 0,
		canParry = canParry,
	}
end

return function()
	local DamageService = Loader.GetService("DamageService") :: any
	local CombatantService = Loader.GetService("CombatantService") :: any
	local StateService = Loader.GetService("StateService") :: any
	local HealthService = Loader.GetService("HealthService") :: any

	local function register(name: string, position: Vector3, faction: string)
		local model = makeModel(name, position)
		model.Parent = container :: Model
		local combatant = CombatantService:RegisterNpc(model, "dummy", faction, nil)
		table.insert(combatants, combatant)
		return combatant
	end

	describe("DamageService", function()
		local attacker: any
		local target: any

		-- Parry/block checks measure a frontal cone from the defender's facing.
		-- The target spawns facing -Z (away from the attacker at the origin), so
		-- tests that expect frontal outcomes must flip it to face the attacker.
		local function faceAttacker()
			target.root.CFrame = target.root.CFrame * CFrame.Angles(0, math.pi, 0)
		end

		beforeEach(function()
			local newContainer = Instance.new("Model")
			newContainer.Name = "DamageServiceTestContainer"
			newContainer.Parent = game:GetService("Workspace")
			container = newContainer

			combatants = {}
			attacker = register("Attacker", Vector3.new(0, 0, 0), "TestFactionA")
			target = register("Target", Vector3.new(0, 0, -3.5), "TestFactionB")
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

		it("parries a parryable hit against a Parrying target", function()
			faceAttacker()
			StateService:ApplyStatusTo(target, "Parrying", { source = "Test", duration = 1 })
			local report = DamageService:Apply(makeRequest(attacker, target, true))
			expect(report.outcome).to.equal("Parried")
			expect(report.damage).to.equal(0)
		end)

		it("does not parry a non-parryable hit against a Parrying target", function()
			StateService:ApplyStatusTo(target, "Parrying", { source = "Test", duration = 1 })
			local report = DamageService:Apply(makeRequest(attacker, target, false))
			expect(report.outcome).to.never.equal("Parried")
			expect(report.damage > 0).to.equal(true)
		end)

		it("treats nil canParry as parryable", function()
			faceAttacker()
			StateService:ApplyStatusTo(target, "Parrying", { source = "Test", duration = 1 })
			local report = DamageService:Apply(makeRequest(attacker, target, nil))
			expect(report.outcome).to.equal("Parried")
			expect(report.damage).to.equal(0)
		end)

		it("does not block a non-parryable hit against a Parrying blocker", function()
			StateService:ApplyStatusTo(target, "Parrying", { source = "Test", duration = 1 })
			expect(StateService:TryTransition(target, "Blocking")).to.equal(true)
			local report = DamageService:Apply(makeRequest(attacker, target, false))
			expect(report.outcome).to.equal("Hit")
			expect(report.damage > 0).to.equal(true)
		end)

		it("subtracts guardDamage only from posture on a blocked hit", function()
			faceAttacker()
			expect(StateService:TryTransition(target, "Blocking")).to.equal(true)
			local request = makeRequest(attacker, target, true)
			request.guardDamage = 4
			request.postureDamage = 10
			local report = DamageService:Apply(request)
			expect(report.outcome).to.equal("Blocked")
			expect(HealthService:GetPosture(target)).to.equal(96)
		end)

		it("subtracts postureDamage only from posture on a clean hit", function()
			local request = makeRequest(attacker, target, true)
			request.guardDamage = 4
			request.postureDamage = 10
			local report = DamageService:Apply(request)
			expect(report.outcome).to.equal("Hit")
			expect(HealthService:GetPosture(target)).to.equal(90)
		end)

		it("applies normal damage when the target is not defending", function()
			local report = DamageService:Apply(makeRequest(attacker, target, true))
			expect(report.outcome).to.equal("Hit")
			expect(report.damage > 0).to.equal(true)
		end)

		it("rejects non-finite and invalid optional fields", function()
			local healthBefore = HealthService:GetHealth(target)
			local postureBefore = HealthService:GetPosture(target)

			local request: any = makeRequest(attacker, target, true)
			request.postureDamage = 0 / 0
			expect(pcall(DamageService.Apply, DamageService, request)).to.equal(false)

			request = makeRequest(attacker, target, true)
			request.guardDamage = -5
			expect(pcall(DamageService.Apply, DamageService, request)).to.equal(false)

			request = makeRequest(attacker, target, true)
			request.chipDamagePct = 2
			expect(pcall(DamageService.Apply, DamageService, request)).to.equal(false)

			request = makeRequest(attacker, target, true)
			request.hitstun = math.huge
			expect(pcall(DamageService.Apply, DamageService, request)).to.equal(false)

			request = makeRequest(attacker, target, true)
			request.blockstun = 0 / 0
			expect(pcall(DamageService.Apply, DamageService, request)).to.equal(false)

			request = makeRequest(attacker, target, true)
			request.knockback = Vector3.new(0 / 0, 0, 0)
			expect(pcall(DamageService.Apply, DamageService, request)).to.equal(false)

			expect(HealthService:GetHealth(target)).to.equal(healthBefore)
			expect(HealthService:GetPosture(target)).to.equal(postureBefore)
		end)
	end)

	describe("directional defense", function()
		local attacker: any
		local target: any
		local ddContainer: Model

		local function makeDdModel(name: string, cf: CFrame): (Model, Humanoid, Part)
			local model = Instance.new("Model")
			model.Name = name
			model.Parent = ddContainer

			local humanoid = Instance.new("Humanoid")
			humanoid.MaxHealth = 100
			humanoid.Health = 100
			humanoid.Parent = model

			local hrp = Instance.new("Part")
			hrp.Name = "HumanoidRootPart"
			hrp.Size = Vector3.new(2, 4, 2)
			hrp.CFrame = cf
			hrp.Anchored = true
			hrp.CanCollide = false
			hrp.Parent = model
			model.PrimaryPart = hrp

			return model, humanoid, hrp
		end

		local function makeDdRequest(canParry: boolean): any
			return {
				attacker = attacker,
				target = target,
				baseDamage = 10,
				damageType = "Physical",
				hitstun = 0.2,
				canParry = canParry,
			}
		end

		beforeEach(function()
			ddContainer = Instance.new("Model")
			ddContainer.Name = "DirectionalDefenseContainer"
			ddContainer.Parent = game:GetService("Workspace")

			local origin = FIXTURE_ORIGIN
			-- Attacker stands at the origin facing -Z. The target stands in
			-- front of it; the test flips the target's facing to choose
			-- frontal vs rear.
			local aModel = makeDdModel("Attacker", origin)
			attacker = CombatantService:RegisterNpc(aModel, "dummy", "A", nil)
			local tModel = makeDdModel("Target", origin * CFrame.new(0, 0, -4))
			target = CombatantService:RegisterNpc(tModel, "dummy", "B", nil)
		end)

		afterEach(function()
			if attacker then
				CombatantService:Deregister(attacker)
				attacker = nil
			end
			if target then
				CombatantService:Deregister(target)
				target = nil
			end
			if ddContainer then
				ddContainer:Destroy()
				ddContainer = nil :: any
			end
		end)

		local function faceAttacker()
			-- Target rotates 180° so its LookVector points at the attacker.
			target.root.CFrame = target.root.CFrame * CFrame.Angles(0, math.pi, 0)
		end

		it("frontal hit on a blocking target is Blocked and applies Blockstun", function()
			faceAttacker()
			expect(StateService:TryTransition(target, "Blocking")).to.equal(true)

			local request = makeDdRequest(true)
			request.blockstun = 0.5
			local report = DamageService:Apply(request)

			expect(report.outcome).to.equal("Blocked")
			expect(report.rear).to.equal(nil)
			expect(StateService:HasStatusOf(target, "Blockstun")).to.equal(true)
			expect(StateService:GetActionStateOf(target)).to.equal("Blocking")
		end)

		it("rear hit on a blocking target breaks the block and lands full damage", function()
			expect(StateService:TryTransition(target, "Blocking")).to.equal(true)

			local report = DamageService:Apply(makeDdRequest(true))

			expect(report.outcome).to.equal("Hit")
			expect(report.rear).to.equal(true)
			expect(report.damage > 0).to.equal(true)
			expect(StateService:GetActionStateOf(target)).to.equal("Idle")
		end)

		it("rear hit ignores the Parrying status", function()
			StateService:ApplyStatusTo(target, "Parrying", { source = "Test", duration = 1 })
			expect(StateService:TryTransition(target, "Blocking")).to.equal(true)

			local report = DamageService:Apply(makeDdRequest(true))

			expect(report.outcome).to.equal("Hit")
			expect(report.rear).to.equal(true)
			expect(report.damage > 0).to.equal(true)
		end)

		it("a non-blockable attack ignores a frontal block", function()
			faceAttacker()
			expect(StateService:TryTransition(target, "Blocking")).to.equal(true)

			local request = makeDdRequest(true)
			request.blockable = false
			local report = DamageService:Apply(request)

			expect(report.outcome).to.equal("Hit")
			expect(report.damage > 0).to.equal(true)
		end)

		it("a guardBreak attack on a frontal block returns GuardBroken and stuns", function()
			faceAttacker()
			expect(StateService:TryTransition(target, "Blocking")).to.equal(true)

			local request = makeDdRequest(true)
			request.guardBreak = true
			local report = DamageService:Apply(request)

			expect(report.outcome).to.equal("GuardBroken")
			expect(report.damage).to.equal(0)
			expect(StateService:HasStatusOf(target, "Stunned")).to.equal(true)
		end)

		it("depleted posture on a blocked hit returns GuardBroken", function()
			faceAttacker()
			expect(StateService:TryTransition(target, "Blocking")).to.equal(true)

			local request = makeDdRequest(true)
			request.guardDamage = 200
			local report = DamageService:Apply(request)

			expect(report.outcome).to.equal("GuardBroken")
			expect(StateService:HasStatusOf(target, "Stunned")).to.equal(true)
		end)
	end)
end
