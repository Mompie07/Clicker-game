--# selene: allow(undefined_variable)
--!strict

local Loader = require(game.ReplicatedStorage.Shared.Framework.Loader)
local Combatant = require(game.ReplicatedStorage.Shared.Combat.Combatant)
local MovementDefs = require(game.ReplicatedStorage.Shared.Movement.MovementDefs)

return function()
	local MovementService = Loader.GetService("MovementService") :: any
	local MovementValidationService = Loader.GetService("MovementValidationService") :: any
	local DashService = Loader.GetService("DashService") :: any
	local RagdollService = Loader.GetService("RagdollService") :: any

	describe("MovementValidationService", function()
		local userId = 0

		local function makeCombatant()
			-- Unique id per test: exemption/peak state persists per combatant
			-- id, so tests must not share one.
			userId += 1
			return Combatant.fromPlayer({ UserId = 100 + userId, Name = "MockPlayer" } :: any, "Player")
		end

		it("records an impulse exemption from the MovementService signal", function()
			local combatant = makeCombatant()
			MovementService.ImpulseApplied:Fire(combatant, 60, 0.15)
			local exempt = MovementValidationService:GetExemptionSpeed(combatant)
			expect(exempt).to.equal(60)
		end)

		it("records a knockback exemption from the MovementService signal", function()
			local combatant = makeCombatant()
			MovementService.KnockbackApplied:Fire(combatant, Vector3.new(0, 20, 40))
			local exempt = MovementValidationService:GetExemptionSpeed(combatant)
			local expected = math.sqrt(20 * 20 + 40 * 40)
			expect(math.abs(exempt - expected) <= 1e-5).to.equal(true)
		end)

		it("expires an exemption after the window passes", function()
			local combatant = makeCombatant()
			MovementService.ImpulseApplied:Fire(combatant, 60, 0.05)
			expect(MovementValidationService:GetExemptionSpeed(combatant)).to.equal(60)
			task.wait(0.8)
			expect(MovementValidationService:GetExemptionSpeed(combatant)).to.equal(0)
		end)

		it("overlapping exemptions each keep their own window", function()
			local combatant = makeCombatant()
			-- Impulse expires ~0.65s out, dash ~0.45s out: the shorter dash
			-- must still win while it lives, then fall back to the impulse.
			MovementService.ImpulseApplied:Fire(combatant, 10, 0.4)
			DashService.DashStarted:Fire(combatant, "Side", 65, 0.2)
			expect(MovementValidationService:GetExemptionSpeed(combatant)).to.equal(65)
			task.wait(0.5)
			expect(MovementValidationService:GetExemptionSpeed(combatant)).to.equal(10)
			task.wait(0.3)
			expect(MovementValidationService:GetExemptionSpeed(combatant)).to.equal(0)
		end)

		it("expected speed holds the previous peak briefly after a decrease", function()
			local combatant = makeCombatant()
			expect(MovementValidationService:ResolveExpectedSpeed(combatant, 16)).to.equal(16)
			expect(MovementValidationService:ResolveExpectedSpeed(combatant, 8)).to.equal(16)
			task.wait(MovementDefs.SpeedDecreaseGraceSeconds + 0.1)
			expect(MovementValidationService:ResolveExpectedSpeed(combatant, 8)).to.equal(8)
			expect(MovementValidationService:ResolveExpectedSpeed(combatant, 20)).to.equal(20)
		end)

		it("exemptions are generation-scoped", function()
			-- A prior life's exemption must not bleed into a respawned
			-- generation sharing the same combatant id.
			local combatant = makeCombatant()
			MovementService.ImpulseApplied:Fire(combatant, 60, 0.15)
			expect(MovementValidationService:GetExemptionSpeed(combatant)).to.equal(60)

			-- The same fake player table respawned at generation 1.
			local respawned = Combatant.fromPlayer(combatant.player :: any, "Player", 1)
			expect(MovementValidationService:GetExemptionSpeed(respawned)).to.equal(0)
		end)

		it("a dash violation adds the authored anomaly score", function()
			local DashDefs = require(game.ReplicatedStorage.Shared.Movement.DashDefs)
			local combatant = makeCombatant()
			-- Fake combatants are never evaluated so their recorded score never
			-- decays; a prior suite run in the same session may have left one.
			local before = MovementValidationService:GetAnomalyScore(combatant)
			DashService.DashViolated:Fire(combatant, "Forward", 30, 12)
			expect(MovementValidationService:GetAnomalyScore(combatant)).to.equal(
				before + DashDefs.ViolationAnomalyScore
			)
			-- A different generation under the same id reads no score.
			local respawned = Combatant.fromPlayer(combatant.player :: any, "Player", 2)
			expect(MovementValidationService:GetAnomalyScore(respawned)).to.equal(0)
		end)

		it("a ragdoll exemption rides at the real launch speed, not the force clamp", function()
			-- The ragdoll window must never be an unlimited teleport grant:
			-- the exemption is the applied launch magnitude plus the authored
			-- tumble allowance, not RagdollDefs.MaxForceMagnitude.
			local combatant = makeCombatant()
			RagdollService.RagdollStarted:Fire(combatant, "Regular", 1.0, 120)
			expect(MovementValidationService:GetExemptionSpeed(combatant)).to.equal(
				120 + MovementDefs.RagdollTumbleAllowance
			)
		end)

		it("a forceless ragdoll only exempts the tumble allowance", function()
			local combatant = makeCombatant()
			RagdollService.RagdollStarted:Fire(combatant, "Regular", 1.0, 0)
			expect(MovementValidationService:GetExemptionSpeed(combatant)).to.equal(MovementDefs.RagdollTumbleAllowance)
		end)

		it("a partial ragdoll grants no movement exemption", function()
			local combatant = makeCombatant()
			RagdollService.RagdollStarted:Fire(combatant, "Partial", 1.0, 120)
			expect(MovementValidationService:GetExemptionSpeed(combatant)).to.equal(0)
		end)

		it("a ragdoll extension re-exempts at the newly applied launch speed", function()
			local combatant = makeCombatant()
			RagdollService.RagdollExtended:Fire(combatant, "Regular", 0.5, 80)
			expect(MovementValidationService:GetExemptionSpeed(combatant)).to.equal(
				80 + MovementDefs.RagdollTumbleAllowance
			)
		end)

		it("an authorized teleport rebases the trusted anchor at the new position", function()
			local part = Instance.new("Part")
			part.Name = "TeleportRoot"
			part.Anchored = true
			part.Position = Vector3.new(-40, 6, 90)
			part.Parent = game:GetService("Workspace")

			local combatant = {
				id = "player_777002",
				kind = "player",
				player = nil,
				model = nil,
				root = part,
				humanoid = nil,
				faction = "Player",
				owner = nil,
				generation = 0,
			}
			MovementService.Teleported:Fire(combatant :: any, "specTeleport")
			local trusted = MovementValidationService:GetLastTrusted(combatant)
			expect(trusted).to.never.equal(nil)
			expect(trusted.position).to.equal(part.Position)
			part:Destroy()
		end)

		it("signal-driven rebases promote a generation-matched trusted sample", function()
			-- A hand-built combatant fixture with a real root (the fake-player
			-- helper resolves no character and therefore no root part).
			local part = Instance.new("Part")
			part.Name = "TrustedRoot"
			part.Anchored = true
			part.Position = Vector3.new(10, 4, -30)
			part.Parent = game:GetService("Workspace")

			local combatant = {
				id = "player_777001",
				kind = "player",
				player = nil,
				model = nil,
				root = part,
				humanoid = nil,
				faction = "Player",
				owner = nil,
				generation = 0,
			}
			MovementService.ImpulseApplied:Fire(combatant :: any, 60, 0.15)
			local trusted = MovementValidationService:GetLastTrusted(combatant)
			expect(trusted).to.never.equal(nil)
			expect(trusted.position).to.equal(part.Position)

			local respawned = table.clone(combatant :: any)
			respawned.generation = 9
			expect(MovementValidationService:GetLastTrusted(respawned)).to.equal(nil)
			part:Destroy()
		end)

		it("GetDiagnostics reports a read-only snapshot", function()
			local combatant = makeCombatant()
			MovementService.ImpulseApplied:Fire(combatant, 60, 0.15)
			local diag = MovementValidationService:GetDiagnostics()
			expect(typeof(diag)).to.equal("table")
			expect(diag.exemptionEntries >= 1).to.equal(true)
			expect(diag.trackedHistories >= 1).to.equal(true)
		end)
	end)
end
