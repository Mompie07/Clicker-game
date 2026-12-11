--# selene: allow(undefined_variable)
--!strict

local Players = game:GetService("Players")

local Loader = require(game.ReplicatedStorage.Shared.Framework.Loader)

return function()
	local DataService = Loader.GetService("DataService") :: any
	local player: Player

	beforeAll(function()
		player = Players:GetPlayers()[1]
		expect(player).to.be.ok()
		local deadline = os.clock() + 10
		while not DataService:IsLoaded(player) and os.clock() < deadline do
			task.wait(0.1)
		end
		expect(DataService:IsLoaded(player)).to.equal(true)
	end)

	describe("DataService:Update contract", function()
		it("rejects a yielding mutator and preserves data", function()
			local before = DataService:Get(player, "Currency").Yen
			local ok = pcall(function()
				DataService:Update(player, "Currency", function()
					task.wait(0.01)
				end)
			end)
			expect(ok).to.equal(false)
			expect(DataService:Get(player, "Currency").Yen).to.equal(before)
		end)

		it("rejects a reentrant Update for the same player, then recovers", function()
			local ok = pcall(function()
				DataService:Update(player, "Currency", function()
					DataService:Update(player, "Stats", function() end)
				end)
			end)
			expect(ok).to.equal(false)

			local unspent = DataService:Get(player, "Stats").UnspentPoints
			DataService:Update(player, "Stats", function(s: any)
				s.UnspentPoints = unspent
			end)
			expect(DataService:Get(player, "Stats").UnspentPoints).to.equal(unspent)
		end)

		it("rejects a mutator that errors and preserves data", function()
			local before = DataService:Get(player, "Currency").Yen
			local ok = pcall(function()
				DataService:Update(player, "Currency", function()
					error("boom")
				end)
			end)
			expect(ok).to.equal(false)
			expect(DataService:Get(player, "Currency").Yen).to.equal(before)
		end)

		it("rejects an invalid mutation and preserves data", function()
			local before = DataService:Get(player, "Currency").Yen
			local ok = pcall(function()
				DataService:Update(player, "Currency", function(c: any)
					c.Yen = -1
				end)
			end)
			expect(ok).to.equal(false)
			expect(DataService:Get(player, "Currency").Yen).to.equal(before)
		end)

		it("rejects a fractional stat quantity and preserves data", function()
			local before = DataService:Get(player, "Stats").UnspentPoints
			local ok = pcall(function()
				DataService:Update(player, "Stats", function(s: any)
					s.UnspentPoints = 2.5
				end)
			end)
			expect(ok).to.equal(false)
			expect(DataService:Get(player, "Stats").UnspentPoints).to.equal(before)
		end)

		it("commits a detached snapshot the mutator cannot mutate afterward", function()
			local before = DataService:Get(player, "Currency").Yen
			local captured: any = nil
			DataService:Update(player, "Currency", function(c: any)
				captured = c
			end)
			captured.Yen = -999999
			expect(DataService:Get(player, "Currency").Yen).to.equal(before)
		end)

		it("rejects a non-function mutator", function()
			local badMutator: any = "not a function"
			local ok = pcall(function()
				DataService:Update(player, "Currency", badMutator)
			end)
			expect(ok).to.equal(false)
		end)

		it("errors for an unloaded player", function()
			local fake = { Name = "SpecFake" }
			local ok = pcall(function()
				DataService:Update(fake :: any, "Currency", function() end)
			end)
			expect(ok).to.equal(false)
		end)

		it("errors for an unknown section", function()
			local ok = pcall(function()
				DataService:Update(player, "NoSuchSection", function() end)
			end)
			expect(ok).to.equal(false)
		end)

		it("commits valid mutations through the full path", function()
			local before = DataService:Get(player, "Currency").Yen
			DataService:Update(player, "Currency", function(c: any)
				c.Yen += 10
			end)
			expect(DataService:Get(player, "Currency").Yen).to.equal(before + 10)
			DataService:Update(player, "Currency", function(c: any)
				c.Yen -= 10
			end)
			expect(DataService:Get(player, "Currency").Yen).to.equal(before)
		end)
	end)
end
