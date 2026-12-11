--# selene: allow(undefined_variable)
--!strict

local Loader = require(game.ReplicatedStorage.Shared.Framework.Loader)

local FIXTURE_ORIGIN = CFrame.new(0, 0, 3000)

local function makeModel(name: string, position: Vector3): (Model, Humanoid, Part)
	local model = Instance.new("Model")
	model.Name = name
	model.Parent = game:GetService("Workspace")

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
	local CombatantService = Loader.GetService("CombatantService") :: any
	local TimerService = Loader.GetService("TimerService") :: any
	local Scheduler = Loader.GetService("Scheduler") :: any
	local TimeService = Loader.GetService("TimeService") :: any

	describe("TimerService", function()
		local combatant: any
		local container: Model

		beforeEach(function()
			container = Instance.new("Model")
			container.Name = "TimerTestContainer"
			container.Parent = game:GetService("Workspace")

			local model, _humanoid, _hrp = makeModel("TimerDummy", Vector3.new(0, 0, 0))
			model.Parent = container
			combatant = CombatantService:RegisterNpc(model, "dummy", "A", nil)
		end)

		afterEach(function()
			if combatant then
				TimerService:ClearOwner(combatant.id)
				CombatantService:Deregister(combatant)
				combatant = nil :: any
			end
			if container then
				container:Destroy()
				container = nil :: any
			end
		end)

		it("TimerExpired fires when a timer reaches its duration", function()
			local expired = false
			local ownerId, firedKey
			TimerService.TimerExpired:Once(function(o: string, k: string)
				expired = true
				ownerId = o
				firedKey = k
			end)
			TimerService:Start(combatant, "test", 0.05, "TestSource")
			task.wait(0.1)
			expect(expired).to.equal(true)
			expect(ownerId).to.equal(combatant.id)
			expect(firedKey).to.equal("test")
		end)

		it("Remaining counts down while the timer runs", function()
			TimerService:Start(combatant, "test", 0.2)
			local first = TimerService:Remaining(combatant, "test")
			expect(first > 0).to.equal(true)
			task.wait(0.05)
			local second = TimerService:Remaining(combatant, "test")
			expect(second < first).to.equal(true)
			TimerService:Stop(combatant, "test")
		end)

		it("Stop cancels an active timer", function()
			local expired = false
			TimerService.TimerExpired:Once(function(_o: string, _k: string)
				expired = true
			end)
			TimerService:Start(combatant, "test", 0.05)
			TimerService:Stop(combatant, "test")
			task.wait(0.1)
			expect(expired).to.equal(false)
			expect(TimerService:IsRunning(combatant, "test")).to.equal(false)
		end)

		it("CombatantRemoved clears timers for that owner", function()
			local expired = false
			TimerService.TimerExpired:Once(function(_o: string, _k: string)
				expired = true
			end)
			TimerService:Start(combatant, "test", 0.1)
			CombatantService:Deregister(combatant)
			task.wait(0.15)
			expect(expired).to.equal(false)
			combatant = nil :: any
		end)

		it("rejects a zero or negative duration", function()
			local okZero = pcall(function()
				TimerService:Start(combatant, "zero", 0)
			end)
			local okNeg = pcall(function()
				TimerService:Start(combatant, "neg", -1)
			end)
			expect(okZero).to.equal(false)
			expect(okNeg).to.equal(false)
			expect(TimerService:IsRunning(combatant, "zero")).to.equal(false)
		end)

		it("repeated Start/Stop cycles do not grow scheduler owner cleanup registrations", function()
			local baseline = Scheduler:GetDiagnostics().ownerRefs
			for _ = 1, 100 do
				TimerService:Start(combatant, "churn", 60)
				TimerService:Stop(combatant, "churn")
			end
			task.wait(0.05)
			expect(Scheduler:GetDiagnostics().ownerRefs).to.equal(baseline)
			expect(TimerService:GetDiagnostics().timers).to.equal(0)
		end)

		it("paused time preserves gameplay durations; resuming expires them", function()
			local expired = false
			local conn = TimerService.TimerExpired:Connect(function(o: string, k: string)
				if o == combatant.id and k == "paused" then
					expired = true
				end
			end)
			TimeService:SetTimeScale(0)
			TimerService:Start(combatant, "paused", 0.08)
			task.wait(0.15) -- gameplay clock frozen: must not expire
			expect(expired).to.equal(false)
			expect(TimerService:IsRunning(combatant, "paused")).to.equal(true)
			expect(TimerService:Remaining(combatant, "paused") > 0.05).to.equal(true)
			TimeService:SetTimeScale(1)
			task.wait(0.15)
			expect(expired).to.equal(true)
			conn:Disconnect()
		end)

		it("GetDiagnostics reflects live owner/timer counts", function()
			TimerService:Start(combatant, "a", 60)
			TimerService:Start(combatant, "b", 60)
			local diag = TimerService:GetDiagnostics()
			expect(diag.owners).to.equal(1)
			expect(diag.timers).to.equal(2)
		end)
	end)
end
