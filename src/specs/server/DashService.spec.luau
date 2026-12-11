--# selene: allow(undefined_variable)
--!strict

local Loader = require(game.ReplicatedStorage.Shared.Framework.Loader)
local Log = require(game.ReplicatedStorage.Shared.Framework.Log)
local MoveRegistry = require(game.ReplicatedStorage.Shared.Combat.MoveRegistry)

local FIXTURE_ORIGIN = CFrame.new(0, 0, 8000)

return function()
	local CombatantService = Loader.GetService("CombatantService") :: any
	local DashService = Loader.GetService("DashService") :: any
	local MovementService = Loader.GetService("MovementService") :: any

	describe("DashService", function()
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
			container.Name = "DashTestContainer"
			container.Parent = game:GetService("Workspace")

			local model = makeModel("Dasher", Vector3.zero)
			subject = CombatantService:RegisterNpc(model, "dummy", "DASH", nil)
		end)

		afterEach(function()
			if subject then
				DashService:End(subject, "testCleanup")
				CombatantService:Deregister(subject)
				subject = nil
			end
			if container then
				container:Destroy()
				container = nil :: any
			end
		end)

		it("Begin starts a session and applies the group cooldown", function()
			local def = MoveRegistry.Get("Dash_Forward")
			local ok = DashService:Begin(subject, def, Vector3.zAxis)
			expect(ok).to.equal(true)
			expect(DashService:IsDashing(subject)).to.equal(true)
			expect(DashService:GetVariant(subject)).to.equal("Forward")

			local can, reason = DashService:CanBegin(subject, def)
			expect(can).to.equal(false)
			expect(reason).to.equal("Cooldown")
		end)

		it("Begin tags the model and drives an NPC impulse", function()
			local def = MoveRegistry.Get("Dash_Side")
			DashService:Begin(subject, def, Vector3.xAxis)
			expect(subject.model:GetAttribute("DashVariant")).to.equal("Side")
			expect(MovementService:GetActiveEffectCount(subject.id)).to.equal(1)
		end)

		it("End clears the session, attribute, and NPC impulse", function()
			local def = MoveRegistry.Get("Dash_Forward")
			DashService:Begin(subject, def, Vector3.zAxis)
			expect(MovementService:GetActiveEffectCount(subject.id)).to.equal(1)

			DashService:End(subject, "completed")
			expect(DashService:IsDashing(subject)).to.equal(false)
			expect(subject.model:GetAttribute("DashVariant")).to.equal(nil)
			expect(MovementService:GetActiveEffectCount(subject.id)).to.equal(0)
		end)

		it("validation corrects excessive displacement and ends the session", function()
			local def = MoveRegistry.Get("Dash_Forward")
			local root = subject.root :: BasePart
			local startPos = root.Position

			-- This test intentionally triggers a violation; keep the expected
			-- warning out of the output (restore the previous level after).
			local prevLevel = Log.GetMinLevel()
			Log.SetMinLevel(Log.Levels.Error)

			local endReason: string? = nil
			local conn = DashService.DashEnded:Connect(function(_c: any, _v: string, reason: string)
				endReason = reason
			end)

			DashService:Begin(subject, def, Vector3.zAxis)
			-- Simulate an impossible jump in displacement.
			root.CFrame = CFrame.new(startPos + Vector3.new(200, 0, 0))

			local start = os.clock()
			while os.clock() - start < 1 and DashService:IsDashing(subject) do
				task.wait()
			end
			Log.SetMinLevel(prevLevel)
			conn:Disconnect()
			expect(DashService:IsDashing(subject)).to.equal(false)

			-- The violation ends the session with the "violation" reason (not
			-- the downstream cancellation's "dashViolation").
			expect(endReason).to.equal("violation")

			-- Position was corrected back toward the last accepted sample.
			local delta = root.Position - startPos
			local horizontal = Vector3.new(delta.X, 0, delta.Z).Magnitude
			expect(horizontal < 50).to.equal(true)
		end)

		it("stores requestSeq and echoes it on DashEnded", function()
			local def = MoveRegistry.Get("Dash_Forward")
			DashService:Begin(subject, def, Vector3.zAxis, 42)

			local seenSeq: number? = nil
			local conn = DashService.DashEnded:Connect(function(_c: any, _v: string, _r: string, seq: number?)
				seenSeq = seq
			end)
			DashService:End(subject, "cancelled")
			conn:Disconnect()
			expect(seenSeq).to.equal(42)
		end)

		it("CanBegin permits a dash when no cooldown or air limit applies", function()
			local def = MoveRegistry.Get("Dash_Forward")
			local can, reason = DashService:CanBegin(subject, def)
			local humanoid = subject.humanoid :: Humanoid
			if humanoid.FloorMaterial == Enum.Material.Air then
				expect(can).to.equal(true)
				expect(reason).to.equal(nil)
			else
				expect(can).to.equal(true)
			end
		end)

		it("Begin LongDash_Forward starts a session and shares the group cooldown", function()
			local longDef = MoveRegistry.Get("LongDash_Forward")
			local ok = DashService:Begin(subject, longDef, Vector3.zAxis)
			expect(ok).to.equal(true)
			expect(DashService:IsDashing(subject)).to.equal(true)
			expect(DashService:GetVariant(subject)).to.equal("LongForward")
			expect(subject.model:GetAttribute("DashVariant")).to.equal("LongForward")
			expect(MovementService:GetActiveEffectCount(subject.id)).to.equal(1)

			-- The DashGroup cooldown blocks both families.
			local can, reason = DashService:CanBegin(subject, MoveRegistry.Get("Dash_Forward"))
			expect(can).to.equal(false)
			expect(reason).to.equal("Cooldown")
		end)

		it("validation still flags real violations while game time is paused", function()
			-- Session timing is on the real clock: with TimeScale frozen, a
			-- displacement violation must still be detected (before the fix,
			-- the scaled clock never advanced past lastSample so validation
			-- never ran at all).
			local TimeService = Loader.GetService("TimeService") :: any
			local prevScale = TimeService:GetTimeScale()
			TimeService:SetTimeScale(0)

			local def = MoveRegistry.Get("Dash_Forward")
			local root = subject.root :: BasePart
			local startPos = root.Position

			local prevLevel = Log.GetMinLevel()
			Log.SetMinLevel(Log.Levels.Error)

			local endReason: string? = nil
			local conn = DashService.DashEnded:Connect(function(_c: any, _v: string, reason: string)
				endReason = reason
			end)

			DashService:Begin(subject, def, Vector3.zAxis)
			root.CFrame = CFrame.new(startPos + Vector3.new(200, 0, 0))

			local start = os.clock()
			while os.clock() - start < 1 and DashService:IsDashing(subject) do
				task.wait()
			end
			Log.SetMinLevel(prevLevel)
			TimeService:SetTimeScale(prevScale)
			conn:Disconnect()
			expect(DashService:IsDashing(subject)).to.equal(false)
			expect(endReason).to.equal("violation")
		end)

		it("a mid-session teleport beyond the step bound violates even inside the total bound", function()
			-- The step check catches what total displacement misses: jumping
			-- 20 studs between two samples while still inside the cumulative
			-- bound. The NPC's own impulse mutes the FIRST strict sample, so
			-- wait for it to be consumed before teleporting.
			local def = MoveRegistry.Get("Dash_Forward")
			local root = subject.root :: BasePart

			local prevLevel = Log.GetMinLevel()
			Log.SetMinLevel(Log.Levels.Error)

			local endReason: string? = nil
			local conn = DashService.DashEnded:Connect(function(_c: any, _v: string, reason: string)
				endReason = reason
			end)

			DashService:Begin(subject, def, Vector3.zAxis)
			task.wait(0.3)
			root.CFrame = CFrame.new(root.Position + Vector3.new(0, 0, 20))

			local start = os.clock()
			while os.clock() - start < 1 and DashService:IsDashing(subject) do
				task.wait()
			end
			Log.SetMinLevel(prevLevel)
			conn:Disconnect()
			expect(DashService:IsDashing(subject)).to.equal(false)
			expect(endReason).to.equal("violation")
		end)

		it("a direction reversal beyond the steering budget violates", function()
			-- A Forward dash steering 180 degrees in one sample exceeds the
			-- variant's maxTurnRateDeg*elapsed + slack cone, while staying
			-- inside both displacement bounds.
			local def = MoveRegistry.Get("Dash_Forward")
			local root = subject.root :: BasePart

			local prevLevel = Log.GetMinLevel()
			Log.SetMinLevel(Log.Levels.Error)

			local endReason: string? = nil
			local conn = DashService.DashEnded:Connect(function(_c: any, _v: string, reason: string)
				endReason = reason
			end)

			DashService:Begin(subject, def, Vector3.zAxis)
			task.wait(0.3)
			root.CFrame = CFrame.new(root.Position - Vector3.new(0, 0, 5))

			local start = os.clock()
			while os.clock() - start < 1 and DashService:IsDashing(subject) do
				task.wait()
			end
			Log.SetMinLevel(prevLevel)
			conn:Disconnect()
			expect(DashService:IsDashing(subject)).to.equal(false)
			expect(endReason).to.equal("violation")
		end)

		it("a dash segment passing through a wall violates as obstruction", function()
			-- End position stays in-bounds and forward, but the path crossed
			-- a wall the character physically collides with.
			local def = MoveRegistry.Get("Dash_Forward")
			local root = subject.root :: BasePart

			local wall = Instance.new("Part")
			wall.Name = "ObstructionWall"
			wall.Size = Vector3.new(12, 12, 1)
			wall.Anchored = true
			wall.CanCollide = true
			wall.CFrame = CFrame.new(root.Position + Vector3.new(0, 0, 3))
			wall.Parent = container

			local prevLevel = Log.GetMinLevel()
			Log.SetMinLevel(Log.Levels.Error)

			local endReason: string? = nil
			local conn = DashService.DashEnded:Connect(function(_c: any, _v: string, reason: string)
				endReason = reason
			end)

			DashService:Begin(subject, def, Vector3.zAxis)
			task.wait(0.3)
			root.CFrame = CFrame.new(root.Position + Vector3.new(0, 0, 6))

			local start = os.clock()
			while os.clock() - start < 1 and DashService:IsDashing(subject) do
				task.wait()
			end
			Log.SetMinLevel(prevLevel)
			conn:Disconnect()
			wall:Destroy()
			expect(DashService:IsDashing(subject)).to.equal(false)
			expect(endReason).to.equal("violation")
		end)

		it("a knockback during the dash mutes the strict checks for one sample only", function()
			-- Legitimate knockback motion must not false-fire the step check,
			-- but the session keeps validating afterwards.
			local def = MoveRegistry.Get("Dash_Forward")
			local root = subject.root :: BasePart

			local prevLevel = Log.GetMinLevel()
			Log.SetMinLevel(Log.Levels.Error)

			local endReason: string? = nil
			local conn = DashService.DashEnded:Connect(function(_c: any, _v: string, reason: string)
				endReason = reason
			end)

			DashService:Begin(subject, def, Vector3.zAxis)
			task.wait(0.25)

			MovementService.KnockbackApplied:Fire(subject, Vector3.new(0, 0, 40))
			root.CFrame = CFrame.new(root.Position + Vector3.new(0, 0, 20))

			-- The muted sample accepts the knockback-induced jump; a second
			-- identical jump on the next sample is a step violation.
			task.wait(0.25)
			expect(DashService:IsDashing(subject)).to.equal(true)
			root.CFrame = CFrame.new(root.Position + Vector3.new(0, 0, 20))

			local start = os.clock()
			while os.clock() - start < 1 and DashService:IsDashing(subject) do
				task.wait()
			end
			Log.SetMinLevel(prevLevel)
			conn:Disconnect()
			expect(DashService:IsDashing(subject)).to.equal(false)
			expect(endReason).to.equal("violation")
		end)

		it("validation corrects a LongDash violation", function()
			local def = MoveRegistry.Get("LongDash_Forward")
			local root = subject.root :: BasePart
			local startPos = root.Position

			local prevLevel = Log.GetMinLevel()
			Log.SetMinLevel(Log.Levels.Error)

			local endReason: string? = nil
			local conn = DashService.DashEnded:Connect(function(_c: any, _v: string, reason: string)
				endReason = reason
			end)

			DashService:Begin(subject, def, Vector3.zAxis)
			root.CFrame = CFrame.new(startPos + Vector3.new(200, 0, 0))

			local start = os.clock()
			while os.clock() - start < 1 and DashService:IsDashing(subject) do
				task.wait()
			end
			Log.SetMinLevel(prevLevel)
			conn:Disconnect()
			expect(DashService:IsDashing(subject)).to.equal(false)
			expect(endReason).to.equal("violation")

			local delta = root.Position - startPos
			local horizontal = Vector3.new(delta.X, 0, delta.Z).Magnitude
			expect(horizontal < 50).to.equal(true)
		end)

		it("a died combatant ends the session with the death reason", function()
			-- Respawn/death during a dash must close the session so the new
			-- life can never inherit its validation state.
			local def = MoveRegistry.Get("Dash_Forward")
			local endReason: string? = nil
			local conn = DashService.DashEnded:Connect(function(_c: any, _v: string, reason: string)
				endReason = reason
			end)

			DashService:Begin(subject, def, Vector3.zAxis)
			CombatantService:MarkDied(subject, "spec")

			conn:Disconnect()
			expect(DashService:IsDashing(subject)).to.equal(false)
			expect(endReason).to.equal("died")
			expect(subject.model:GetAttribute("DashVariant")).to.equal(nil)
		end)

		it("deregistering mid-session ends it with the removed reason", function()
			local def = MoveRegistry.Get("Dash_Forward")
			local endReason: string? = nil
			local conn = DashService.DashEnded:Connect(function(_c: any, _v: string, reason: string)
				endReason = reason
			end)

			DashService:Begin(subject, def, Vector3.zAxis)
			CombatantService:Deregister(subject)

			conn:Disconnect()
			expect(DashService:IsDashing(subject)).to.equal(false)
			expect(endReason).to.equal("removed")
			subject = nil -- already deregistered; afterEach must not re-remove
		end)

		it("small in-budget steps produce no violation (jitter/latency)", function()
			-- Bounded latency/jitter: forward nudges inside the step bound and
			-- the steering cone must never escalate to a correction.
			local def = MoveRegistry.Get("Dash_Forward")
			local root = subject.root :: BasePart

			local violated = false
			local conn = DashService.DashViolated:Connect(function()
				violated = true
			end)

			DashService:Begin(subject, def, Vector3.zAxis)
			task.wait(0.15) -- consume the NPC-impulse strict-sample mute
			for _ = 1, 3 do
				root.CFrame = CFrame.new(root.Position + Vector3.new(0, 0, 1.5))
				task.wait(0.12)
			end

			conn:Disconnect()
			expect(violated).to.equal(false)
			expect(DashService:IsDashing(subject)).to.equal(true)
		end)

		it("sub-stud jitter steps never trip the steering check", function()
			-- Replication/physics noise on a near-stationary dasher produces
			-- sub-stud steps with arbitrary headings; below the minimum
			-- meaningful step they carry no steering information and must
			-- never escalate to a correction (the displacement and step
			-- bounds still apply).
			local def = MoveRegistry.Get("Dash_Forward")
			local root = subject.root :: BasePart

			local violated = false
			local conn = DashService.DashViolated:Connect(function()
				violated = true
			end)

			DashService:Begin(subject, def, Vector3.zAxis)
			task.wait(0.15) -- consume the NPC-impulse strict-sample mute
			-- Backward micro-steps: heading ~180 deg off the declared
			-- direction would exceed any steering cone, but the step is far
			-- below the meaningful-movement floor.
			for _ = 1, 3 do
				root.CFrame = CFrame.new(root.Position - Vector3.new(0, 0, 0.3))
				task.wait(0.12)
			end

			conn:Disconnect()
			expect(violated).to.equal(false)
			expect(DashService:IsDashing(subject)).to.equal(true)
		end)
	end)
end
