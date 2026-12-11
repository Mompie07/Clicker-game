--# selene: allow(undefined_variable)
--!strict

local Log = require(game.ReplicatedStorage.Shared.Framework.Log)

return function()
	describe("Log", function()
		local captured: { string } = {}
		local previousLevel: number = 0

		beforeEach(function()
			captured = {}
			previousLevel = Log.GetMinLevel()
			Log._print = function(line: string)
				table.insert(captured, line)
			end
			Log._warn = function(line: string)
				table.insert(captured, line)
			end
			Log.SetMinLevel(Log.Levels.Debug)
		end)

		afterEach(function()
			Log._print = print
			Log._warn = warn
			Log.SetMinLevel(previousLevel)
		end)

		it("has numeric levels in order", function()
			expect(Log.Levels.Trace).to.equal(1)
			expect(Log.Levels.Debug).to.equal(2)
			expect(Log.Levels.Info).to.equal(3)
			expect(Log.Levels.Warn).to.equal(4)
			expect(Log.Levels.Error).to.equal(5)
		end)

		it("IsEnabled respects SetMinLevel", function()
			Log.SetMinLevel(Log.Levels.Warn)
			expect(Log.IsEnabled(Log.Levels.Warn)).to.equal(true)
			expect(Log.IsEnabled(Log.Levels.Error)).to.equal(true)
			expect(Log.IsEnabled(Log.Levels.Info)).to.equal(false)
			expect(Log.IsEnabled(Log.Levels.Debug)).to.equal(false)
		end)

		it("drops messages below the minimum level", function()
			Log.SetMinLevel(Log.Levels.Warn)
			Log.Debug("Test", "should not appear")
			Log.Info("Test", "should not appear")
			Log.Warn("Test", "should appear")
			expect(#captured).to.equal(1)
			expect(captured[1]:find("should appear")).to.be.ok()
		end)

		it("uses warn for Warn and Error", function()
			Log.SetMinLevel(Log.Levels.Trace)
			Log.Info("Test", "info")
			Log.Warn("Test", "warn")
			Log.Error("Test", "error")
			expect(#captured).to.equal(3)
			expect(captured[1]:find("info")).to.be.ok()
			expect(captured[2]:find("warn")).to.be.ok()
			expect(captured[3]:find("error")).to.be.ok()
		end)

		it("formats context values", function()
			Log.SetMinLevel(Log.Levels.Debug)
			Log.Debug("StateService", "denied", { player = "Alice", from = "Idle", to = "Attacking" })
			expect(#captured).to.equal(1)
			local line = captured[1]
			expect(line:find("StateService")).to.be.ok()
			expect(line:find("from=Idle")).to.be.ok()
			expect(line:find("to=Attacking")).to.be.ok()
			expect(line:find("player=Alice")).to.be.ok()
		end)

		it("formats table context values", function()
			Log.SetMinLevel(Log.Levels.Debug)
			Log.Debug("ResourceService", "ReserveCosts", { combatant = "dummy", costs = { CursedEnergy = 20 } })
			expect(#captured).to.equal(1)
			local line = captured[1]
			expect(line:find("ResourceService")).to.be.ok()
			expect(line:find("combatant=dummy")).to.be.ok()
			expect(line:find("costs={")).to.be.ok()
			expect(line:find("CursedEnergy=20")).to.be.ok()
		end)
	end)
end
