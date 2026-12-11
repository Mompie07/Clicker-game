--# selene: allow(undefined_variable)
--!strict

local Loader = require(game.ReplicatedStorage.Shared.Framework.Loader)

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
	local AnimationService = Loader.GetService("AnimationService") :: any
	local CombatantService = Loader.GetService("CombatantService") :: any

	local function register(name: string, position: Vector3)
		local model = makeModel(name, position)
		model.Parent = container :: Model
		local combatant = CombatantService:RegisterNpc(model, "dummy", "TestFaction", nil)
		table.insert(combatants, combatant)
		return combatant
	end

	describe("AnimationService", function()
		it("has the expected public contract", function()
			expect(AnimationService.Name).to.equal("AnimationService")
			expect(typeof(AnimationService.Play)).to.equal("function")
			expect(typeof(AnimationService.Stop)).to.equal("function")
			expect(typeof(AnimationService.StopAll)).to.equal("function")
			expect(typeof(AnimationService.GetTrack)).to.equal("function")
		end)

		it("Play with an invalid combatant does not throw", function()
			local ok, track = pcall(function(): AnimationTrack?
				return AnimationService:Play(nil :: any, "Punch")
			end)
			expect(ok).to.equal(true)
			expect(track).to.equal(nil)
		end)

		it("StopAll with an invalid combatant does not throw", function()
			local ok = pcall(function()
				AnimationService:StopAll(nil :: any)
			end)
			expect(ok).to.equal(true)
		end)

		it("GetTrack returns nil for a track that has not been loaded", function()
			local ok, track = pcall(function(): AnimationTrack?
				return AnimationService:GetTrack(nil :: any, "Punch")
			end)
			expect(ok).to.equal(true)
			expect(track).to.equal(nil)
		end)

		it("Play after cached humanoid loses animator does not throw", function()
			local newContainer = Instance.new("Model")
			newContainer.Name = "AnimationServiceTestContainer"
			newContainer.Parent = game:GetService("Workspace")
			container = newContainer

			combatants = {}
			local subject = register("Subject", Vector3.new(0, 0, 0))

			-- ensure a cache is created
			AnimationService:Play(subject, "Punch")

			-- destroy the cached animator and unparent the humanoid while keeping the reference alive
			local humanoid = subject.humanoid :: Humanoid
			humanoid:ClearAllChildren()
			humanoid.Parent = nil

			local ok, track = pcall(function(): AnimationTrack?
				return AnimationService:Play(subject, "Punch")
			end)

			expect(ok).to.equal(true)
			expect(track).to.equal(nil)

			for _, c in ipairs(combatants) do
				CombatantService:Deregister(c)
			end
			combatants = {}
			if container then
				container:Destroy()
				container = nil :: any
			end
		end)
	end)
end
