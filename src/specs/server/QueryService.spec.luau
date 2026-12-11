--# selene: allow(undefined_variable)
--!strict

local Loader = require(game.ReplicatedStorage.Shared.Framework.Loader)

local FIXTURE_ORIGIN = CFrame.new(0, 0, 4000)

local combatants: { any } = {}
local container: Model?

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
	local QueryService = Loader.GetService("QueryService") :: any

	local function register(name: string, position: Vector3, faction: string, kind: "dummy" | "npc")
		local model = makeModel(name, position)
		model.Parent = container :: Model
		local combatant = CombatantService:RegisterNpc(model, kind, faction, nil)
		table.insert(combatants, combatant)
		return combatant
	end

	describe("QueryService", function()
		local a: any
		local b: any
		local far: any

		beforeEach(function()
			local newContainer = Instance.new("Model")
			newContainer.Name = "QueryTestContainer"
			newContainer.Parent = game:GetService("Workspace")
			container = newContainer

			combatants = {}
			a = register("A", Vector3.new(0, 0, 0), "A", "dummy")
			b = register("B", Vector3.new(0, 0, -3), "B", "dummy")
			far = register("Far", Vector3.new(0, 0, -30), "C", "npc")
		end)

		afterEach(function()
			for _, c in ipairs(combatants) do
				CombatantService:Deregister(c)
			end
			combatants = {}
			if container then
				container:Destroy()
				container = nil :: any
			end
		end)

		local function ids(result: { any }): { string }
			local out: { string } = {}
			for _, c in ipairs(result) do
				table.insert(out, c.id)
			end
			return out
		end

		it("returns all combatants when unfiltered", function()
			local result = QueryService:NewBuilder():Execute()
			expect(#result >= 3).to.equal(true)
		end)

		it("filters by faction", function()
			local result = QueryService:NewBuilder():WithFaction("A"):Execute()
			expect(#result).to.equal(1)
			expect(result[1].id).to.equal(a.id)
		end)

		it("filters by kind", function()
			local result = QueryService:NewBuilder():OfKind("npc"):Execute()
			expect(#result).to.equal(1)
			expect(result[1].id).to.equal(far.id)
		end)

		it("filters by tag", function()
			TagService:Apply(a, "Marked", "Test")
			local result = QueryService:NewBuilder():WithTag("Marked"):Execute()
			expect(#result).to.equal(1)
			expect(result[1].id).to.equal(a.id)
		end)

		it("excludes tagged combatants with WithoutTag", function()
			TagService:Apply(a, "Marked", "Test")
			local result = QueryService:NewBuilder():WithoutTag("Marked"):Execute()
			local foundA = false
			for _, c in ipairs(result) do
				if c.id == a.id then
					foundA = true
					break
				end
			end
			expect(foundA).to.equal(false)
		end)

		it("filters to alive combatants", function()
			b.humanoid.Health = 0
			local result = QueryService:NewBuilder():Alive():OfKind("dummy"):OfKind("npc"):Execute()
			expect(#result).to.equal(2)
			local foundB = false
			for _, c in ipairs(result) do
				if c.id == b.id then
					foundB = true
					break
				end
			end
			expect(foundB).to.equal(false)
		end)

		it("InRange narrows by radius", function()
			local root = a.root :: Part
			local result = QueryService:NewBuilder():InRange(root.Position, 6):OfKind("dummy"):Execute()
			local found = ids(result)
			expect(table.find(found, a.id) ~= nil).to.equal(true)
			expect(table.find(found, b.id) ~= nil).to.equal(true)
			expect(table.find(found, far.id) ~= nil).to.equal(false)
		end)

		it("ExcludeId removes a specific combatant", function()
			local result = QueryService:NewBuilder():ExcludeId(a.id):Execute()
			local foundA = false
			for _, c in ipairs(result) do
				if c.id == a.id then
					foundA = true
					break
				end
			end
			expect(foundA).to.equal(false)
		end)

		it("chains multiple filters", function()
			TagService:Apply(a, "Marked", "Test")
			local root = a.root :: Part
			local result =
				QueryService:NewBuilder():InRange(root.Position, 6):WithTag("Marked"):WithFaction("A"):Alive():Execute()
			expect(#result).to.equal(1)
			expect(result[1].id).to.equal(a.id)
		end)
	end)
end
