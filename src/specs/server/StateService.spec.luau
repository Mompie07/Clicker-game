--# selene: allow(undefined_variable)
--!strict

local Loader = require(game.ReplicatedStorage.Shared.Framework.Loader)
local ActionStates = require(game.ReplicatedStorage.Shared.State.ActionStates)

local FIXTURE_ORIGIN = CFrame.new(0, 0, 5000)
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
	local StateService = Loader.GetService("StateService") :: any
	local CombatantService = Loader.GetService("CombatantService") :: any

	local function register(name: string, position: Vector3)
		local model = makeModel(name, position)
		model.Parent = container :: Model
		local combatant = CombatantService:RegisterNpc(model, "dummy", "TestFaction", nil)
		table.insert(combatants, combatant)
		return combatant
	end

	describe("StateService", function()
		local subject: any

		beforeEach(function()
			local newContainer = Instance.new("Model")
			newContainer.Name = "StateServiceTestContainer"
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

		it("transitions from Idle to Attacking", function()
			local ok = StateService:TryTransition(subject, ActionStates.Attacking)
			expect(ok).to.equal(true)
			expect(StateService:GetActionStateOf(subject)).to.equal(ActionStates.Attacking)
		end)

		it("blocks action transition while Stunned", function()
			StateService:ApplyStatus(subject, "Stunned", { source = "Test" })
			local ok = StateService:TryTransition(subject, ActionStates.Attacking)
			expect(ok).to.equal(false)
			expect(StateService:CanAct(subject)).to.equal(false)
		end)

		it("applies Slowed with magnitude and restores on removal", function()
			local handle = StateService:ApplyStatus(subject, "Slowed", { source = "Test", magnitude = 0.5 })
			expect(StateService:HasStatusOf(subject, "Slowed")).to.equal(true)
			StateService:RemoveStatus(handle)
			expect(StateService:HasStatusOf(subject, "Slowed")).to.equal(false)
		end)

		it("rejects negative magnitude", function()
			local ok = pcall(function()
				StateService:ApplyStatus(subject, "Slowed", { source = "Test", magnitude = -0.5 })
			end)
			expect(ok).to.equal(false)
		end)

		it("rejects non-finite magnitude", function()
			local ok = pcall(function()
				StateService:ApplyStatus(subject, "Slowed", { source = "Test", magnitude = 0 / 0 })
			end)
			expect(ok).to.equal(false)
		end)

		it("expires a timed status", function()
			local handle = StateService:ApplyStatus(subject, "Rooted", { source = "Test", duration = 0.05 })
			expect(StateService:HasStatusOf(subject, "Rooted")).to.equal(true)
			task.wait(0.12)
			expect(StateService:HasStatusOf(subject, "Rooted")).to.equal(false)
			expect(handle).to.be.a("number")
		end)

		it("rejects a zero duration (0 must not silently mean indefinite)", function()
			local ok = pcall(function()
				StateService:ApplyStatus(subject, "Rooted", { source = "Test", duration = 0 })
			end)
			expect(ok).to.equal(false)
			expect(StateService:HasStatusOf(subject, "Rooted")).to.equal(false)
		end)

		it("rejects a negative duration", function()
			local ok = pcall(function()
				StateService:ApplyStatus(subject, "Rooted", { source = "Test", duration = -1 })
			end)
			expect(ok).to.equal(false)
		end)

		it("nil duration is the explicit indefinite form", function()
			local handle = StateService:ApplyStatus(subject, "Rooted", { source = "Test" })
			task.wait(0.12)
			expect(StateService:HasStatusOf(subject, "Rooted")).to.equal(true)
			StateService:RemoveStatus(handle)
		end)

		it("allows CanUseAbility only when not Silenced", function()
			expect(StateService:CanUseAbility(subject)).to.equal(true)
			StateService:ApplyStatus(subject, "Silenced", { source = "Test" })
			expect(StateService:CanUseAbility(subject)).to.equal(false)
			expect(StateService:CanAct(subject)).to.equal(true)
		end)

		it("rejects transitions to invalid states", function()
			local ok = StateService:TryTransition(subject, "Running")
			expect(ok).to.equal(false)
			expect(StateService:GetActionStateOf(subject)).to.equal(ActionStates.Idle)
		end)

		it("returns to Idle on ForceIdle", function()
			local changed = false
			StateService:TryTransition(subject, ActionStates.Attacking)
			local conn = StateService.ActionStateChanged:Connect(function(who, from, to)
				if who == subject then
					changed = true
					expect(from).to.equal(ActionStates.Attacking)
					expect(to).to.equal(ActionStates.Idle)
				end
			end)
			StateService:ForceIdle(subject, "test")
			expect(StateService:GetActionStateOf(subject)).to.equal(ActionStates.Idle)
			expect(changed).to.equal(true)
			conn:Disconnect()
		end)
	end)
end
