--# selene: allow(undefined_variable)
--!strict

local Loader = require(game.ReplicatedStorage.Shared.Framework.Loader)
local MoveRegistry = require(game.ReplicatedStorage.Shared.Combat.MoveRegistry)
local ActionRunner = require(game.ReplicatedStorage.Shared.Combat.ActionRunner)

local FIXTURE_ORIGIN = CFrame.new(0, 0, 7000)

return function()
	local CombatantService = Loader.GetService("CombatantService") :: any
	local ActionService = Loader.GetService("ActionService") :: any
	local CombatService = Loader.GetService("CombatService") :: any
	local ResourceService = Loader.GetService("ResourceService") :: any
	local CooldownService = Loader.GetService("CooldownService") :: any
	local StateService = Loader.GetService("StateService") :: any

	describe("ActionService:CanReplace", function()
		local subject: any
		local container: Model

		local function makeModel(name: string, position: Vector3): (Model, Humanoid, Part)
			local model = Instance.new("Model")
			model.Name = name
			model.Parent = container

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

		beforeEach(function()
			container = Instance.new("Model")
			container.Name = "CanReplaceTestContainer"
			container.Parent = game:GetService("Workspace")

			local model = makeModel("Subject", Vector3.new(0, 0, 0))
			subject = CombatantService:RegisterNpc(model, "dummy", "CR", nil)
		end)

		afterEach(function()
			if subject then
				CombatantService:Deregister(subject)
				subject = nil
			end
			if container then
				container:Destroy()
				container = nil :: any
			end
		end)

		it("approves a legal replacement", function()
			local def = MoveRegistry.Get("Block")
			local ok, reason = ActionService:CanReplace(subject, def)
			expect(ok).to.equal(true)
			expect(reason).to.equal(nil)
		end)

		it("denies a replacement whose move is on cooldown", function()
			local def = MoveRegistry.Get("Dash_Forward") :: any
			CooldownService:Start(subject, def.id, 1)
			local ok, reason = ActionService:CanReplace(subject, def)
			expect(ok).to.equal(false)
			expect(reason).to.equal("Cooldown")
		end)

		it("denies a replacement the combatant cannot afford", function()
			ResourceService:Reset(subject)
			ResourceService:Set(subject, "CursedEnergy", 0)
			local def = MoveRegistry.Get("Technique1")
			local ok, reason = ActionService:CanReplace(subject, def)
			expect(ok).to.equal(false)
			expect(reason).to.equal("InsufficientResource")
		end)

		it("denies a replacement while stunned", function()
			StateService:ApplyStatusTo(subject, "Stunned", { source = "Test", duration = 1 })
			local def = MoveRegistry.Get("Dash_Forward")
			local ok, reason = ActionService:CanReplace(subject, def)
			expect(ok).to.equal(false)
			expect(reason).to.equal("Stunned")
		end)

		it("denies a silenced technique replacement and leaves the running move untouched", function()
			ResourceService:Reset(subject)
			ResourceService:Set(subject, "CursedEnergy", ResourceService:GetMax(subject, "CursedEnergy"))

			-- A live move must survive a rejected replacement: silence is a
			-- legality failure, not an interrupt.
			local m1 = MoveRegistry.Get("M1_1")
			local okAuth, _authReason, reservation = ActionService:Authorize(subject, m1)
			expect(okAuth).to.equal(true)
			expect(CombatService:Execute(subject, m1, { reservation = reservation })).to.equal(true)
			expect(ActionRunner.GetActive(subject)).to.never.equal(nil)

			StateService:ApplyStatusTo(subject, "Silenced", { source = "spec", duration = 5 })
			local ok, reason = ActionService:CanReplace(subject, MoveRegistry.Get("Technique1") :: any)
			expect(ok).to.equal(false)
			expect(reason).to.equal("Silenced")
			expect(ActionRunner.GetActive(subject)).to.never.equal(nil)

			CombatService:Interrupt(subject, "spec")
		end)

		it("denies a stale combatant object as Stale", function()
			CombatantService:Deregister(subject)
			local def = MoveRegistry.Get("M1_1")
			local ok, reason = ActionService:Authorize(subject, def)
			expect(ok).to.equal(false)
			expect(reason).to.equal("Stale")

			-- Precheck shares the evaluator: a stale object is denied there too.
			local okPre, reasonPre = ActionService:Precheck(subject, "Heavy")
			expect(okPre).to.equal(false)
			expect(reasonPre).to.equal("Stale")
		end)

		it("Precheck rejects a begin whose state transition is impossible", function()
			expect(StateService:TryTransition(subject, "Blocking")).to.equal(true)
			local ok, reason = ActionService:Precheck(subject, "Heavy")
			expect(ok).to.equal(false)
			expect(reason).to.equal("WrongState")
			StateService:ForceIdle(subject, "spec")
		end)
	end)
end
