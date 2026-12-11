--# selene: allow(undefined_variable)
--!strict

local Loader = require(game.ReplicatedStorage.Shared.Framework.Loader)

return function()
	local TimeService = Loader.GetService("TimeService") :: any

	describe("TimeService", function()
		it("monotonic time advances with the heartbeat", function()
			local before = TimeService:GetMonotonic()
			TimeService.Heartbeat:Wait()
			local after = TimeService:GetMonotonic()
			expect(after > before).to.equal(true)
		end)

		it("Heartbeat passes scaled and unscaled dt", function()
			local scaledDt, unscaledDt = TimeService.Heartbeat:Wait()
			expect(typeof(scaledDt)).to.equal("number")
			expect(typeof(unscaledDt)).to.equal("number")
			expect(scaledDt >= 0).to.equal(true)
			expect(unscaledDt >= 0).to.equal(true)
		end)

		it("SetTimeScale(0) pauses game time", function()
			local before = TimeService:GetMonotonic()
			TimeService:SetTimeScale(0)
			TimeService.Heartbeat:Wait()
			local after = TimeService:GetMonotonic()
			expect(after).to.equal(before)
			TimeService:SetTimeScale(1)
		end)

		it("GetUnscaled keeps moving when game time is paused", function()
			TimeService:SetTimeScale(0)
			local before = TimeService:GetUnscaled()
			task.wait(0.05)
			local after = TimeService:GetUnscaled()
			expect(after > before).to.equal(true)
			TimeService:SetTimeScale(1)
		end)

		it("SetTimeScale rejects NaN", function()
			local ok = pcall(function()
				TimeService:SetTimeScale(0 / 0)
			end)
			expect(ok).to.equal(false)
			TimeService:SetTimeScale(1)
		end)

		it("SetTimeScale rejects infinities", function()
			local ok1 = pcall(function()
				TimeService:SetTimeScale(math.huge)
			end)
			expect(ok1).to.equal(false)

			local ok2 = pcall(function()
				TimeService:SetTimeScale(-math.huge)
			end)
			expect(ok2).to.equal(false)

			TimeService:SetTimeScale(1)
		end)
	end)
end
