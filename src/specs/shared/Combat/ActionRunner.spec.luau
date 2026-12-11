--# selene: allow(undefined_variable)
--!strict

local ActionRunner = require(game.ReplicatedStorage.Shared.Combat.ActionRunner)
local CombatantModule = require(game.ReplicatedStorage.Shared.Combat.Combatant)
local Loader = require(game.ReplicatedStorage.Shared.Framework.Loader)

return function()
	local function makeCombatant(name: string)
		local model = Instance.new("Model")
		model.Name = name

		local humanoid = Instance.new("Humanoid")
		humanoid.Parent = model

		local root = Instance.new("Part")
		root.Name = "HumanoidRootPart"
		root.Anchored = true
		root.Parent = model
		model.PrimaryPart = root

		model.Parent = game:GetService("Workspace")
		return CombatantModule.fromModel(model, "dummy", "TestFaction"), model
	end

	describe("ActionRunner time provider", function()
		local fakeNow = 0
		local scheduled: { { id: string, due: number, callback: () -> () } } = {}
		local provider: any
		local combatant: any
		local model: Model?

		beforeEach(function()
			-- Deliberately far from os.clock() so a leaked real-clock stamp
			-- is distinguishable.
			fakeNow = 10000
			scheduled = {}
			provider = {
				Now = function(_self: any): number
					return fakeNow
				end,
				Schedule = function(_self: any, id: string, delay: number, callback: () -> ())
					table.insert(scheduled, { id = id, due = fakeNow + delay, callback = callback })
				end,
				Unschedule = function(_self: any, _id: string) end,
			}
			combatant, model = makeCombatant("ActionRunnerSpecSubject")
			ActionRunner.SetTimeProvider(provider)
		end)

		afterEach(function()
			ActionRunner.Cancel(combatant, "specCleanup")
			-- Restore the real provider so the live game keeps working.
			ActionRunner.SetTimeProvider(Loader.GetService("Scheduler") :: any)
			if model then
				model:Destroy()
				model = nil :: any
			end
		end)

		it("stamps ActiveMove.startTime on the injected gameplay clock, not os.clock()", function()
			local def = {
				id = "Spec_Move",
				phases = { startup = 0.1, active = 0.1, recovery = 0.1 },
			}
			local callbacks = {
				onEnterActive = function() end,
				onEnterRecovery = function() end,
				onComplete = function() end,
				onCancel = function() end,
			}
			local ok = ActionRunner.Start(combatant, def :: any, callbacks)
			expect(ok).to.equal(true)

			local active = ActionRunner.GetActive(combatant)
			expect(active).to.be.ok()
			expect((active :: any).startTime).to.equal(fakeNow)

			-- Startup phase was scheduled through the provider at fakeNow+0.1.
			expect(#scheduled).to.equal(1)
			expect(scheduled[1].due).to.equal(fakeNow + 0.1)
		end)

		it("schedules no follow-up phase when a callback cancels the move", function()
			local def = {
				id = "Spec_Move",
				phases = { startup = 0.1, active = 0.1, recovery = 0.1 },
			}
			local callbacks = {
				onEnterActive = function()
					ActionRunner.Cancel(combatant, "specCancel")
				end,
				onEnterRecovery = function() end,
				onComplete = function() end,
				onCancel = function() end,
			}
			expect(ActionRunner.Start(combatant, def :: any, callbacks)).to.equal(true)
			expect(#scheduled).to.equal(1)

			scheduled[1].callback() -- startup -> enterActive -> callback cancels
			expect(ActionRunner.GetActive(combatant)).to.equal(nil)
			-- The "active" phase entry must never have been scheduled for the
			-- now-cancelled move.
			expect(#scheduled).to.equal(1)
		end)

		it("cancels deterministically when a phase callback raises", function()
			local cancelReason: string? = nil
			local def = {
				id = "Spec_Move",
				phases = { startup = 0.1, active = 0.1, recovery = 0.1 },
			}
			local callbacks = {
				onEnterActive = function()
					error("spec: injected callback failure")
				end,
				onEnterRecovery = function() end,
				onComplete = function() end,
				onCancel = function(_active: any, reason: string)
					cancelReason = reason
				end,
			}
			expect(ActionRunner.Start(combatant, def :: any, callbacks)).to.equal(true)
			scheduled[1].callback()
			expect(cancelReason).to.equal("executionError")
			expect(ActionRunner.GetActive(combatant)).to.equal(nil)
			expect(#scheduled).to.equal(1)
		end)

		it("fails the start when a synchronous entry callback raises", function()
			local cancelReason: string? = nil
			local def = {
				id = "Spec_Move",
				phases = { startup = 0, active = 0.1, recovery = 0.1 },
			}
			local callbacks = {
				onEnterActive = function()
					error("spec: injected entry failure")
				end,
				onEnterRecovery = function() end,
				onComplete = function() end,
				onCancel = function(_active: any, reason: string)
					cancelReason = reason
				end,
			}
			expect(ActionRunner.Start(combatant, def :: any, callbacks)).to.equal(false)
			expect(cancelReason).to.equal("executionError")
			expect(ActionRunner.GetActive(combatant)).to.equal(nil)
			expect(#scheduled).to.equal(0)
		end)

		it("ignores a stale scheduled entry after the move is cancelled", function()
			-- The fake provider's Unschedule does not remove entries: a stale
			-- entry must no-op via the token/identity check, not resurrect.
			local recoveryEntries = 0
			local def = {
				id = "Spec_Move",
				phases = { startup = 0.1, active = 0.1, recovery = 0.1 },
			}
			local callbacks = {
				onEnterActive = function() end,
				onEnterRecovery = function()
					recoveryEntries += 1
				end,
				onComplete = function() end,
				onCancel = function() end,
			}
			expect(ActionRunner.Start(combatant, def :: any, callbacks)).to.equal(true)
			scheduled[1].callback() -- enterActive schedules the "active" entry
			expect(#scheduled).to.equal(2)

			ActionRunner.Cancel(combatant, "spec")
			scheduled[2].callback() -- stale entry still fires under this provider
			expect(recoveryEntries).to.equal(0)
			expect(ActionRunner.GetActive(combatant)).to.equal(nil)
		end)

		it("cancels deterministically when Release's recovery callback raises", function()
			local cancelReason: string? = nil
			local def = {
				id = "Spec_Held",
				held = true,
				phases = { startup = 0, active = 0, recovery = 0.2 },
			}
			local callbacks = {
				onEnterActive = function() end,
				onEnterRecovery = function()
					error("spec: injected release failure")
				end,
				onComplete = function() end,
				onCancel = function(_active: any, reason: string)
					cancelReason = reason
				end,
			}
			expect(ActionRunner.Start(combatant, def :: any, callbacks)).to.equal(true)
			expect(ActionRunner.GetActive(combatant)).to.never.equal(nil)

			expect(ActionRunner.Release(combatant, "specRelease")).to.equal(true)
			expect(cancelReason).to.equal("executionError")
			expect(ActionRunner.GetActive(combatant)).to.equal(nil)
		end)
	end)
end
