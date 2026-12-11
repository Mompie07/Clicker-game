--# selene: allow(undefined_variable)
--!strict

local Loader = require(game.ReplicatedStorage.Shared.Framework.Loader)

local FIXTURE_ORIGIN = CFrame.new(0, 0, 1000)

return function()
	local CombatantService = Loader.GetService("CombatantService") :: any
	local HitboxService = Loader.GetService("HitboxService") :: any

	describe("HitboxService", function()
		local attacker: any
		local target: any
		local container: Model
		local activeHandles: { any } = {}
		-- Extra NPCs created inside tests are tracked so a failing assertion
		-- cannot leak a live combatant into later specs.
		local extraNpcs: { any } = {}
		local connections: { any } = {}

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
			container.Name = "HitboxTestContainer"
			container.Parent = game:GetService("Workspace")

			local attackerModel = makeModel("Attacker", Vector3.new(0, 0, 0))
			attacker = CombatantService:RegisterNpc(attackerModel, "dummy", "A", nil)

			local targetModel, _, targetRoot = makeModel("Target", Vector3.new(0, 0, -4))
			target = CombatantService:RegisterNpc(targetModel, "dummy", "B", nil)

			-- give the target 14 extra parts so one combatant has many parts
			for i = 1, 14 do
				local extra = Instance.new("Part")
				extra.Size = Vector3.new(1, 1, 1)
				extra.CFrame = CFrame.new(targetRoot.Position + Vector3.new(0.1 * i, 0, 0.1 * i))
				extra.Anchored = true
				extra.CanCollide = false
				extra.Parent = targetModel
			end
		end)

		afterEach(function()
			for _, handle in ipairs(activeHandles) do
				if handle and handle.IsActive then
					handle:Cancel()
				end
			end
			activeHandles = {}

			if attacker then
				CombatantService:Deregister(attacker)
				attacker = nil
			end
			if target then
				CombatantService:Deregister(target)
				target = nil
			end
			for _, conn in ipairs(connections) do
				conn:Disconnect()
			end
			connections = {}
			for _, npc in ipairs(extraNpcs) do
				CombatantService:Deregister(npc)
			end
			extraNpcs = {}
			if container then
				container:Destroy()
				container = nil :: any
			end
		end)

		it("a many-part model returns exactly one combatant", function()
			local profile: any = {
				shape = "Sphere",
				radius = 10,
				offset = CFrame.identity,
			}

			local result = HitboxService:DetectTargets(attacker, profile)
			expect(#result).to.equal(1)
			expect(result[1].id).to.equal(target.id)
		end)

		it("excludes the attacker", function()
			local profile: any = {
				shape = "Sphere",
				radius = 10,
				offset = CFrame.identity,
			}

			local result = HitboxService:DetectTargets(attacker, profile)
			for _, c in ipairs(result) do
				expect(c.id).never.to.equal(attacker.id)
			end
		end)

		it("excludes dead combatants", function()
			target.humanoid.Health = 0

			local profile: any = {
				shape = "Sphere",
				radius = 10,
				offset = CFrame.identity,
			}

			local result = HitboxService:DetectTargets(attacker, profile)
			expect(#result).to.equal(0)
		end)

		it("ignores unregistered models", function()
			local unreg = Instance.new("Model")
			unreg.Name = "Unregistered"
			unreg.Parent = container
			local part = Instance.new("Part")
			part.Size = Vector3.new(2, 4, 2)
			part.CFrame = FIXTURE_ORIGIN * CFrame.new(0, 0, -4)
			part.Anchored = true
			part.CanCollide = false
			part.Parent = unreg

			local profile: any = {
				shape = "Sphere",
				radius = 10,
				offset = CFrame.identity,
			}

			local result = HitboxService:DetectTargets(attacker, profile)
			expect(#result).to.equal(1)
			expect(result[1].id).to.equal(target.id)
		end)

		it("Box offset is relative to the attacker root", function()
			attacker.root.CFrame = FIXTURE_ORIGIN * CFrame.new(10, 0, 0)

			local profile: any = {
				shape = "Box",
				size = Vector3.new(3, 4, 3),
				offset = CFrame.new(0, 0, -2.5),
			}

			local result = HitboxService:DetectTargets(attacker, profile)
			expect(#result).to.equal(0)

			attacker.root.CFrame = FIXTURE_ORIGIN * CFrame.new(0, 0, 0)
			result = HitboxService:DetectTargets(attacker, profile)
			expect(#result).to.equal(1)
			expect(result[1].id).to.equal(target.id)
		end)

		it("Sphere radius has documented semantics", function()
			local function testAt(radius: number, expected: number)
				local profile: any = {
					shape = "Sphere",
					radius = radius,
					offset = CFrame.identity,
				}
				return #HitboxService:DetectTargets(attacker, profile) == expected
			end

			target.model:PivotTo(FIXTURE_ORIGIN * CFrame.new(0, 0, -7))
			expect(testAt(5, 0)).to.equal(true)

			target.model:PivotTo(FIXTURE_ORIGIN * CFrame.new(0, 0, -3))
			expect(testAt(5, 1)).to.equal(true)
		end)

		it("Cylinder rejects a broad-phase corner candidate", function()
			local profile: any = {
				shape = "Cylinder",
				radius = 2,
				height = 10,
				offset = CFrame.new(0, 0, -4),
			}

			local cornerModel, _, cornerHrp = makeModel("CornerTarget", Vector3.new(0, 0, 0))
			cornerHrp.Size = Vector3.new(1, 1, 1)
			cornerHrp.CFrame = FIXTURE_ORIGIN * CFrame.new(2, 0, -2)
			local cornerTarget = CombatantService:RegisterNpc(cornerModel, "dummy", "C", nil)
			table.insert(extraNpcs, cornerTarget)

			local result = HitboxService:DetectTargets(attacker, profile)

			expect(#result).to.equal(1)
			expect(result[1].id).to.equal(target.id)
		end)

		it("StartWindow reports each target only once", function()
			local hits = 0
			local profile: any = {
				shape = "Sphere",
				radius = 10,
				offset = CFrame.identity,
			}

			local handle = HitboxService:StartWindow(attacker, profile, {
				duration = 0.2,
				onHit = function(_t: any, _p: BasePart)
					hits += 1
				end,
				canHitTarget = nil,
			})
			table.insert(activeHandles, handle)

			task.wait(0.05)
			task.wait(0.25)

			expect(hits).to.equal(1)
		end)

		it("StartWindow queries immediately on start without a heartbeat", function()
			local hits = 0
			local profile: any = {
				shape = "Sphere",
				radius = 10,
				offset = CFrame.identity,
			}

			local handle = HitboxService:StartWindow(attacker, profile, {
				duration = 0.01,
				onHit = function(_t: any, _p: BasePart)
					hits += 1
				end,
				canHitTarget = nil,
			})
			table.insert(activeHandles, handle)

			expect(hits).to.equal(1)
		end)

		it("StartWindow cancellation stops further queries", function()
			local hits = 0
			local profile: any = {
				shape = "Sphere",
				radius = 10,
				offset = CFrame.identity,
			}
			-- StartWindow queries immediately on start; gate hits until after
			-- Cancel so hits == 0 only if the window truly stopped querying.
			local allowAt = os.clock() + 0.08

			local handle = HitboxService:StartWindow(attacker, profile, {
				duration = 1,
				onHit = function(_t: any, _p: BasePart)
					hits += 1
				end,
				canHitTarget = function(_c: any)
					return os.clock() >= allowAt
				end,
			})
			table.insert(activeHandles, handle)

			handle:Cancel()
			task.wait(0.1)

			expect(handle:IsActive()).to.equal(false)
			expect(hits).to.equal(0)
		end)

		it("StartWindow reconsiders a canHitTarget that rejects then accepts", function()
			local hits = 0
			local profile: any = {
				shape = "Sphere",
				radius = 10,
				offset = CFrame.identity,
			}
			local allowTime = os.clock() + 0.08

			local handle = HitboxService:StartWindow(attacker, profile, {
				duration = 0.3,
				onHit = function(_t: any, _p: BasePart)
					hits += 1
				end,
				canHitTarget = function(_c: any)
					return os.clock() >= allowTime
				end,
			})
			table.insert(activeHandles, handle)

			task.wait(0.4)
			expect(hits).to.equal(1)
		end)

		it("stops the in-flight first query when the attacker dies mid-hit", function()
			-- Whichever combatant the query resolves first marks the attacker
			-- dead; the survivor must never receive a continuation hit from
			-- this window.
			local secondModel = makeModel("Target2", Vector3.new(0, 0, -4))
			local target2 = CombatantService:RegisterNpc(secondModel, "dummy", "B", nil)
			table.insert(extraNpcs, target2)

			local hits: { string } = {}
			local profile: any = {
				shape = "Sphere",
				radius = 10,
				offset = CFrame.identity,
			}
			local handle = HitboxService:StartWindow(attacker, profile, {
				duration = 1,
				onHit = function(t: any, _p: BasePart)
					table.insert(hits, t.id)
					CombatantService:MarkDied(attacker, "spec")
				end,
				canHitTarget = nil,
			})
			table.insert(activeHandles, handle)

			expect(#hits).to.equal(1)
			expect(handle:IsActive()).to.equal(false)
		end)

		it("CancelActive during the first query leaves no live heartbeat", function()
			local ends = 0
			local conn = HitboxService.HitboxEnded:Connect(function(a: any)
				if a == attacker then
					ends += 1
				end
			end)
			table.insert(connections, conn)

			local hits = 0
			local profile: any = {
				shape = "Sphere",
				radius = 10,
				offset = CFrame.identity,
			}
			local handle = HitboxService:StartWindow(attacker, profile, {
				duration = 1,
				onHit = function(_t: any, _p: BasePart)
					hits += 1
					-- Mirrors the CombatService window-ownership path: during
					-- the synchronous first query no handle has been returned
					-- to the caller yet, so cancellation goes through the
					-- attacker's active-window registry.
					HitboxService:CancelActive(attacker)
				end,
				canHitTarget = nil,
			})
			table.insert(activeHandles, handle)

			expect(handle:IsActive()).to.equal(false)
			expect(ends).to.equal(1)

			-- A leaked heartbeat connection would keep querying: a fresh
			-- target entering range after cancellation must never be hit.
			task.wait(0.05)
			local lateModel = makeModel("LateTarget", Vector3.new(0, 0, -4))
			local late = CombatantService:RegisterNpc(lateModel, "dummy", "B", nil)
			table.insert(extraNpcs, late)
			task.wait(0.15)
			conn:Disconnect()

			expect(hits).to.equal(1)
			expect(ends).to.equal(1)
		end)

		it("CancelActive is a no-op without an active window", function()
			expect(HitboxService:CancelActive(attacker)).to.equal(false)
		end)
	end)
end
