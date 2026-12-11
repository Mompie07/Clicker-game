--# selene: allow(undefined_variable)
--!strict

local Loader = require(game.ReplicatedStorage.Shared.Framework.Loader)

return function()
	local CooldownService = Loader.GetService("CooldownService") :: any
	local CombatantService = Loader.GetService("CombatantService") :: any

	describe("CooldownService", function()
		local dummy: any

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
			dummy = CombatantService:RegisterNpc(model, "dummy", "Test", nil)
		end)

		afterEach(function()
			CombatantService:Deregister(dummy)
			dummy = nil
		end)

		it("Start and IsOnCooldown track a cooldown", function()
			expect(CooldownService:IsOnCooldown(dummy, "m1")).to.equal(false)
			CooldownService:Start(dummy, "m1", 0.5)
			expect(CooldownService:IsOnCooldown(dummy, "m1")).to.equal(true)
			expect(CooldownService:Remaining(dummy, "m1") > 0).to.equal(true)
		end)

		it("Clear removes the cooldown", function()
			CooldownService:Start(dummy, "m1", 10)
			CooldownService:Clear(dummy, "m1")
			expect(CooldownService:IsOnCooldown(dummy, "m1")).to.equal(false)
			expect(CooldownService:Remaining(dummy, "m1")).to.equal(0)
		end)

		it("Remaining returns 0 for unknown cooldowns", function()
			expect(CooldownService:Remaining(dummy, "none")).to.equal(0)
		end)

		it("fires CooldownEnded when the duration elapses", function()
			local fired = false
			local conn = CooldownService.CooldownEnded:Connect(function(id: string, key: string)
				if id == dummy.id and key == "short" then
					fired = true
				end
			end)
			CooldownService:Start(dummy, "short", 0.05)
			task.wait(0.15)
			expect(fired).to.equal(true)
			conn:Disconnect()
		end)

		it("duration 0 is an explicit no-lockout: clears the key and never fires CooldownEnded", function()
			local fired = false
			local conn = CooldownService.CooldownEnded:Connect(function(id: string, key: string)
				if id == dummy.id and key == "m1" then
					fired = true
				end
			end)
			CooldownService:Start(dummy, "m1", 60)
			expect(CooldownService:IsOnCooldown(dummy, "m1")).to.equal(true)
			CooldownService:Start(dummy, "m1", 0)
			expect(CooldownService:IsOnCooldown(dummy, "m1")).to.equal(false)
			expect(CooldownService:Remaining(dummy, "m1")).to.equal(0)
			task.wait(0.1)
			expect(fired).to.equal(false)
			conn:Disconnect()
		end)

		it("rejects a negative duration", function()
			local ok = pcall(function()
				CooldownService:Start(dummy, "neg", -1)
			end)
			expect(ok).to.equal(false)
		end)
	end)
end
