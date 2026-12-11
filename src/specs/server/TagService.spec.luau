--# selene: allow(undefined_variable)
--!strict

local Loader = require(game.ReplicatedStorage.Shared.Framework.Loader)

local FIXTURE_ORIGIN = CFrame.new(0, 0, 2000)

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
	local TagService = Loader.GetService("TagService") :: any

	describe("TagService", function()
		local combatant: any
		local container: Model
		local changed: { { c: any, tag: string, count: number } } = {}
		local conn: any

		beforeEach(function()
			container = Instance.new("Model")
			container.Name = "TagTestContainer"
			container.Parent = game:GetService("Workspace")

			local model, _humanoid, _hrp = makeModel("TagDummy", Vector3.new(0, 0, 0))
			model.Parent = container
			combatant = CombatantService:RegisterNpc(model, "dummy", "A", nil)

			changed = {}
			conn = TagService.TagChanged:Connect(function(c: any, tag: string, count: number)
				table.insert(changed, { c = c, tag = tag, count = count })
			end)
		end)

		afterEach(function()
			if conn then
				conn:Disconnect()
				conn = nil :: any
			end
			if combatant then
				CombatantService:Deregister(combatant)
				combatant = nil :: any
			end
			if container then
				container:Destroy()
				container = nil :: any
			end
		end)

		it("applying a tag makes Has true and GetTagCount 1", function()
			local handle = TagService:Apply(combatant, "IFrame", "Test")
			expect(TagService:Has(combatant, "IFrame")).to.equal(true)
			expect(TagService:GetTagCount(combatant, "IFrame")).to.equal(1)
			TagService:Remove(handle)
		end)

		it("counts stack from multiple applications and decrements on removal", function()
			local h1 = TagService:Apply(combatant, "IFrame", "SourceA")
			local h2 = TagService:Apply(combatant, "IFrame", "SourceB")
			expect(TagService:GetTagCount(combatant, "IFrame")).to.equal(2)
			TagService:Remove(h1)
			expect(TagService:GetTagCount(combatant, "IFrame")).to.equal(1)
			expect(TagService:Has(combatant, "IFrame")).to.equal(true)
			TagService:Remove(h2)
			expect(TagService:Has(combatant, "IFrame")).to.equal(false)
			expect(TagService:GetTagCount(combatant, "IFrame")).to.equal(0)
		end)

		it("TagChanged fires on count transitions", function()
			TagService:Apply(combatant, "IFrame", "Test")
			local h2 = TagService:Apply(combatant, "IFrame", "Test2")
			TagService:Remove(h2)
			expect(#changed >= 3).to.equal(true)
			expect(changed[1].tag).to.equal("IFrame")
			expect(changed[1].count).to.equal(1)
			expect(changed[#changed].count).to.equal(1)
		end)

		it("duration-based tags auto-expire", function()
			local handle = TagService:Apply(combatant, "IFrame", "Test", 0.05)
			expect(TagService:Has(combatant, "IFrame")).to.equal(true)
			task.wait(0.1)
			expect(TagService:Has(combatant, "IFrame")).to.equal(false)
			expect(TagService:Remove(handle)).to.equal(false)
		end)

		it("rejects a zero duration (0 must not silently mean indefinite)", function()
			local ok = pcall(function()
				TagService:Apply(combatant, "IFrame", "Test", 0)
			end)
			expect(ok).to.equal(false)
			expect(TagService:Has(combatant, "IFrame")).to.equal(false)
		end)

		it("rejects a negative duration", function()
			local ok = pcall(function()
				TagService:Apply(combatant, "IFrame", "Test", -1)
			end)
			expect(ok).to.equal(false)
		end)

		it("nil duration is the explicit indefinite form", function()
			TagService:Apply(combatant, "IFrame", "Test")
			task.wait(0.12)
			expect(TagService:Has(combatant, "IFrame")).to.equal(true)
		end)

		it("CombatantRemoved clears the tag bag", function()
			TagService:Apply(combatant, "IFrame", "Test")
			CombatantService:Deregister(combatant)
			expect(TagService:Has(combatant, "IFrame")).to.equal(false)
			combatant = nil :: any
		end)
	end)
end
