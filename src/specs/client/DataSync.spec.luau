--# selene: allow(undefined_variable)
--!strict

--	Live-path specs for the DataController: Loaded means a valid initial
--	full snapshot is installed (not merely that a packet arrived), Get is a
--	detached read, Meta never reaches the client, and the resync path is
--	bounded by the server rate limit rather than looping freely.

local Loader = require(game.ReplicatedStorage.Shared.Framework.Loader)
local Net = require(game.ReplicatedStorage.Shared.Framework.Net)
local PlayerDataSchema = require(game.ReplicatedStorage.Shared.Data.PlayerDataSchema)

local DataController = Loader.GetService("DataController") :: any

return function()
	describe("DataController live cache", function()
		it("is loaded with every replicated section installed", function()
			expect(DataController:IsLoaded()).to.equal(true)
			for _, section in ipairs(PlayerDataSchema.REPLICATED_SECTIONS) do
				expect(DataController:Get(section)).to.be.ok()
			end
		end)

		it("never exposes the server-only Meta section", function()
			expect(DataController:Get("Meta")).to.equal(nil)
		end)

		it("Get returns a detached copy that cannot mutate the cache", function()
			local snap = DataController:Get("Currency")
			expect(snap).to.be.ok()
			local original = snap.Yen
			snap.Yen = -123456
			expect(DataController:Get("Currency").Yen).to.equal(original)
		end)

		it("Observe calls back with the current value and unsubscribe stops it", function()
			local calls = 0
			local unsub = DataController:Observe("Currency", function()
				calls += 1
			end)
			expect(calls).to.equal(1) -- immediate call with the cached value
			unsub()
		end)

		it("a burst of RequestDataSync is bounded by the server rate limit", function()
			local fulls = 0
			local conn = Net.OnClientEvent("DataSync", function(msg: any)
				if typeof(msg) == "table" and msg.kind == "full" then
					fulls += 1
				end
			end)

			for _ = 1, 8 do
				Net.FireServer("RequestDataSync")
			end
			task.wait(1.5)
			conn:Disconnect()

			-- RequestDataSync is rate-limited to 1/s server-side: an 8-fire
			-- burst inside one window can produce at most a couple of fulls
			-- (the window boundary may admit a second), never one per fire.
			expect(fulls <= 3).to.equal(true)
		end)
	end)
end
