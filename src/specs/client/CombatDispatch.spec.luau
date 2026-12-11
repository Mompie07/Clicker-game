--# selene: allow(undefined_variable)
--!strict

local Players = game:GetService("Players")
local Loader = require(game.ReplicatedStorage.Shared.Framework.Loader)
local InputController = Loader.GetService("InputController") :: any
local StateController = Loader.GetService("StateController") :: any
local CombatInputController = Loader.GetService("CombatInputController") :: any
local CameraController = Loader.GetService("CameraController") :: any
local DashController = Loader.GetService("DashController") :: any
local ActionDefs = require(game.ReplicatedStorage.Shared.Input.ActionDefs)
local DashDefs = require(game.ReplicatedStorage.Shared.Movement.DashDefs)

return function()
	describe("CombatInputController dispatch", function()
		local _token = 0
		local _sent: { { remote: string, payload: any, rawToken: any } } = {}
		local _results: { { seq: number, verdict: string, reason: string? } } = {}
		local _connections: { RBXScriptConnection? } = {}
		local _testTokens: { [any]: true } = {}

		local function nextToken(): number
			_token += 1
			_testTokens[_token] = true
			return _token
		end

		local function assertOnlyTestTokens()
			for _, record in ipairs(_sent) do
				if record.remote ~= "CombatInput" then
					continue
				end
				local token = record.rawToken
				local action = record.payload and record.payload.action
				if _testTokens[token] then
					continue
				end
				if token == nil and action == "LightAttack" then
					continue
				end
				error(`foreign CombatInput during test: action={action}, token={tostring(token)}`)
			end
		end

		local function waitForState(state: string, timeout: number): boolean
			local start = os.clock()
			while os.clock() - start < timeout do
				if StateController:GetActionState() == state then
					return true
				end
				task.wait()
			end
			return false
		end

		local function waitForResult(seq: number, timeout: number): { verdict: string, reason: string? }?
			local start = os.clock()
			while os.clock() - start < timeout do
				for _, entry in ipairs(_results) do
					if entry.seq == seq then
						return { verdict = entry.verdict, reason = entry.reason }
					end
				end
				task.wait()
			end

			for _, entry in ipairs(_results) do
				if entry.seq == seq then
					return { verdict = entry.verdict, reason = entry.reason }
				end
			end
			return nil
		end

		local function inputRequestsForToken(token: any): number
			local count = 0
			for _, record in ipairs(_sent) do
				if record.remote == "CombatInput" and record.rawToken == token then
					count += 1
				end
			end
			return count
		end

		local function recordsForToken(token: any): { any }
			local out: { any } = {}
			for _, record in ipairs(_sent) do
				if record.remote == "CombatInput" and record.rawToken == token then
					table.insert(out, record)
				end
			end
			return out
		end

		local function waitForVerdict(seq: number, verdict: string, timeout: number): boolean
			local start = os.clock()
			while os.clock() - start < timeout do
				for _, entry in ipairs(_results) do
					if entry.seq == seq and entry.verdict == verdict then
						return true
					end
				end
				task.wait()
			end
			return false
		end

		local function deniedReason(seq: number): string?
			for _, entry in ipairs(_results) do
				if entry.seq == seq and entry.verdict == "Denied" then
					return entry.reason
				end
			end
			return nil
		end

		-- Anchor the character root so predicted-dash LinearVelocity and stray
		-- physics cannot move it mid-test.
		local _anchoredRestore: boolean? = nil

		local function anchorCharacter()
			local localPlayer = Players.LocalPlayer
			local root = localPlayer
				and localPlayer.Character
				and localPlayer.Character:FindFirstChild("HumanoidRootPart")
			if root and root:IsA("BasePart") then
				_anchoredRestore = root.Anchored
				root.Anchored = true
			end
		end

		local function releaseCharacter()
			local localPlayer = Players.LocalPlayer
			local root = localPlayer
				and localPlayer.Character
				and localPlayer.Character:FindFirstChild("HumanoidRootPart")
			if root and root:IsA("BasePart") and _anchoredRestore ~= nil then
				root.Anchored = _anchoredRestore
				root.AssemblyLinearVelocity = Vector3.zero
			end
			_anchoredRestore = nil
		end

		beforeEach(function()
			local localPlayer = Players.LocalPlayer
			if not localPlayer then
				error("No LocalPlayer in client test")
			end

			local start = os.clock()
			while os.clock() - start < 8 do
				if localPlayer.Character and StateController:GetActionState() == "Idle" then
					break
				end
				task.wait()
			end
			expect(StateController:GetActionState()).to.equal("Idle")

			_sent = {}
			_results = {}
			_testTokens = {}
			for _, conn in ipairs(_connections) do
				if conn then
					conn:Disconnect()
				end
			end
			_connections = {}

			table.insert(
				_connections,
				CombatInputController.RequestSent:Connect(function(remote: string, payload: any, rawToken: any)
					table.insert(_sent, { remote = remote, payload = payload, rawToken = rawToken })
				end)
			)
			table.insert(
				_connections,
				CombatInputController.ActionConfirmed:Connect(function(seq: number, _action: string, _result: any)
					table.insert(_results, { seq = seq, verdict = "Accepted", reason = nil })
				end)
			)
			table.insert(
				_connections,
				CombatInputController.ActionDenied:Connect(function(seq: number, _action: string, reason: string)
					table.insert(_results, { seq = seq, verdict = "Denied", reason = reason })
				end)
			)
			table.insert(
				_connections,
				CombatInputController.ActionBuffered:Connect(function(seq: number, _action: string, _result: any)
					table.insert(_results, { seq = seq, verdict = "Buffered", reason = nil })
				end)
			)
			CombatInputController:Reset()
			anchorCharacter()
		end)

		afterEach(function()
			for _, conn in ipairs(_connections) do
				if conn then
					conn:Disconnect()
				end
			end
			_connections = {}
			assertOnlyTestTokens()
			releaseCharacter()
			waitForState("Idle", 3)
		end)

		it("one light attack tap sends exactly one accepted CombatInput", function()
			local token = nextToken()
			InputController:InjectAction(token, "LightAttack", "Began")

			task.wait(0.05)
			local records = recordsForToken(token)
			expect(#records).to.equal(1)
			expect(records[1].payload.action).to.equal("LightAttack")
			expect(records[1].payload.phase).to.equal("Began")

			expect(waitForState("Attacking", 1)).to.equal(true)

			InputController:InjectAction(token, "LightAttack", "Ended")
			task.wait(0.1)
			records = recordsForToken(token)
			expect(#records).to.equal(1)
		end)

		it("holding light attack keeps sending Began requests until released", function()
			local function beganCount(): number
				local count = 0
				for _, record in ipairs(_sent) do
					if
						record.remote == "CombatInput"
						and record.payload.action == "LightAttack"
						and record.payload.phase == "Began"
					then
						count += 1
					end
				end
				return count
			end

			local token = nextToken()
			InputController:InjectAction(token, "LightAttack", "Began")

			local start = os.clock()
			while os.clock() - start < 3 do
				if beganCount() >= 2 then
					break
				end
				task.wait(0.05)
			end
			expect(beganCount() >= 2).to.equal(true)

			InputController:InjectAction(token, "LightAttack", "Ended")
			local settled = beganCount()
			task.wait(1)
			expect(beganCount()).to.equal(settled)
		end)

		it("heavy attack charge sends Began then Released, and only the release is accepted as the move", function()
			local token = nextToken()
			InputController:InjectAction(token, "HeavyAttack", "Began")

			task.wait(0.05)
			local records = recordsForToken(token)
			expect(#records).to.equal(1)
			expect(records[1].payload.action).to.equal("HeavyAttack")
			expect(records[1].payload.phase).to.equal("Began")
			expect(StateController:GetActionState()).to.equal("Idle")

			local beganResult = waitForResult(records[1].payload.seq, 1)
			expect(beganResult).to.never.equal(nil)
			expect((beganResult :: any).verdict).to.equal("Accepted")

			task.wait(ActionDefs.ChargeHoldThreshold + 0.05)
			expect(inputRequestsForToken(token)).to.equal(1)

			InputController:InjectAction(token, "HeavyAttack", "Ended")
			task.wait(0.05)
			records = recordsForToken(token)
			expect(#records).to.equal(2)
			expect(records[2].payload.action).to.equal("HeavyAttack")
			expect(records[2].payload.phase).to.equal("Released")

			local releaseResult = waitForResult(records[2].payload.seq, 1)
			expect(releaseResult).to.never.equal(nil)
			expect((releaseResult :: any).verdict).to.equal("Accepted")

			expect(waitForState("Attacking", 1)).to.equal(true)
		end)

		it("hold action sends exactly one Began and one Released", function()
			local token = nextToken()
			InputController:InjectAction(token, "Block", "Began")

			task.wait(0.05)
			local records = recordsForToken(token)
			expect(#records).to.equal(1)
			expect(records[1].payload.action).to.equal("Block")
			expect(records[1].payload.phase).to.equal("Began")

			expect(waitForState("Blocking", 1)).to.equal(true)

			InputController:InjectAction(token, "Block", "Ended")
			task.wait(0.05)
			records = recordsForToken(token)
			expect(#records).to.equal(2)
			expect(records[2].payload.action).to.equal("Block")
			expect(records[2].payload.phase).to.equal("Released")
		end)

		it("dodge with backward move input sends camera-relative backdash direction", function()
			local token = nextToken()
			-- Capture the basis before injecting: the payload direction is
			-- resolved from the control yaw at send time.
			local expected = -CameraController:GetPlanarForward()
			InputController:InjectAction(token, "Dodge", "Began", Vector2.new(0, -1))

			task.wait(0.05)
			local records = recordsForToken(token)
			expect(#records).to.equal(1)
			local dir = records[1].payload.direction
			expect(dir).to.never.equal(nil)
			expect((dir - expected).Magnitude < 1e-3).to.equal(true)
			expect(dir.Y).to.equal(0)
			local moveInput = records[1].payload.moveInput
			expect(moveInput).to.never.equal(nil)
			expect((moveInput - Vector2.new(0, -1)).Magnitude < 1e-3).to.equal(true)
		end)

		it("dodge with no move input sends camera-planar forward", function()
			local token = nextToken()
			local expected = CameraController:GetPlanarForward()
			InputController:InjectAction(token, "Dodge", "Began")

			task.wait(0.05)
			local records = recordsForToken(token)
			expect(#records).to.equal(1)
			local dir = records[1].payload.direction
			expect(dir).to.never.equal(nil)
			expect((dir - expected).Magnitude < 1e-3).to.equal(true)
		end)

		it("dodge begins predicted dash movement on the local root", function()
			local token = nextToken()
			local character = Players.LocalPlayer.Character
			local root = character and character:FindFirstChild("HumanoidRootPart")
			expect(root).to.never.equal(nil)

			-- DashController skips prediction inside the dash group and
			-- per-variant cooldowns; wait both out so this send actually
			-- spawns a LinearVelocity.
			task.wait(math.max(DashDefs.GroupCooldown, DashDefs.Variants.Forward.cooldown) + 0.1)

			local forward = CameraController:GetPlanarForward()
			InputController:InjectAction(token, "Dodge", "Began", Vector2.new(0, 1))

			-- The startup windup parents the constraint immediately but holds
			-- the root still; drive velocity only appears once startup elapses.
			local lv = root:FindFirstChildOfClass("LinearVelocity")
			expect(lv).to.never.equal(nil)
			expect(lv.VectorVelocity.Magnitude < 1e-3).to.equal(true)
			task.wait(DashDefs.Variants.Forward.startup + 0.05)
			local speed = lv.VectorVelocity.Magnitude
			expect(math.abs(speed - DashDefs.Variants.Forward.speed) < 1e-3).to.equal(true)
			expect(lv.VectorVelocity:Dot(forward) > 0).to.equal(true)
		end)

		it("dodge during Attacking queues instead of predicting", function()
			local character = Players.LocalPlayer.Character
			local root = character and character:FindFirstChild("HumanoidRootPart")
			expect(root).to.never.equal(nil)

			-- Ensure the dash cooldowns are clear so eligibility is decided by
			-- the action state, not a leftover cooldown.
			task.wait(math.max(DashDefs.GroupCooldown, DashDefs.Variants.Forward.cooldown) + 0.1)

			local m1Token = nextToken()
			InputController:InjectAction(m1Token, "LightAttack", "Began")
			expect(waitForState("Attacking", 1)).to.equal(true)
			InputController:InjectAction(m1Token, "LightAttack", "Ended")

			local dodgeToken = nextToken()
			InputController:InjectAction(dodgeToken, "Dodge", "Began", Vector2.new(0, 1))
			task.wait(0.05)
			expect(root:FindFirstChildOfClass("LinearVelocity")).to.equal(nil)
			expect(DashController:GetActiveSession()).to.equal(nil)

			-- M1 whiff cancels to Dodge are not legal, so the server buffers
			-- the request; it must never become local movement. The buffer
			-- expires before the whiff recovery ends.
			local dodgeRecords = recordsForToken(dodgeToken)
			expect(#dodgeRecords).to.equal(1)
			local seq = dodgeRecords[1].payload.seq
			expect(waitForVerdict(seq, "Buffered", 1)).to.equal(true)
			expect(waitForVerdict(seq, "Denied", 2)).to.equal(true)
			expect(root:FindFirstChildOfClass("LinearVelocity")).to.equal(nil)
		end)

		it("a buffered verdict rewinds a predicted dodge exactly once", function()
			local character = Players.LocalPlayer.Character
			local root = character and character:FindFirstChild("HumanoidRootPart")
			expect(root).to.never.equal(nil)

			task.wait(math.max(DashDefs.GroupCooldown, DashDefs.Variants.Forward.cooldown) + 0.1)

			-- Inject both in the same task: the client still reads ActionState
			-- Idle (replication lag) so the dodge predicts, while the server
			-- has already started the M1 and must buffer the dodge.
			local m1Token = nextToken()
			InputController:InjectAction(m1Token, "LightAttack", "Began")
			local dodgeToken = nextToken()
			InputController:InjectAction(dodgeToken, "Dodge", "Began", Vector2.new(0, 1))
			InputController:InjectAction(m1Token, "LightAttack", "Ended")

			local dodgeRecords = recordsForToken(dodgeToken)
			expect(#dodgeRecords).to.equal(1)
			local seq = dodgeRecords[1].payload.seq

			local lv = root:FindFirstChildOfClass("LinearVelocity")
			expect(lv).to.never.equal(nil)

			expect(waitForVerdict(seq, "Buffered", 2)).to.equal(true)
			-- The buffered verdict rewound the predicted session; no new LV.
			expect(root:FindFirstChildOfClass("LinearVelocity")).to.equal(nil)
			expect(DashController:GetActiveSession()).to.equal(nil)
			-- The buffer then expires (M1 whiff has no legal dodge cancel);
			-- the denial does not resurrect or re-rewind anything.
			expect(waitForVerdict(seq, "Denied", 2)).to.equal(true)
			expect(root:FindFirstChildOfClass("LinearVelocity")).to.equal(nil)
		end)

		it("a second dodge during an active dash never disturbs the first", function()
			local character = Players.LocalPlayer.Character
			local root = character and character:FindFirstChild("HumanoidRootPart")
			expect(root).to.never.equal(nil)

			task.wait(math.max(DashDefs.GroupCooldown, DashDefs.Variants.Forward.cooldown) + 0.1)

			local token1 = nextToken()
			InputController:InjectAction(token1, "Dodge", "Began", Vector2.new(0, 1))
			local session = DashController:GetActiveSession()
			expect(session).to.never.equal(nil)
			local seq1 = (session :: any).seq

			-- Wait past the send debounce but stay inside the first dash so
			-- the second press is sent while the first session still drives:
			-- queued locally, no second constraint, first session keeps seq.
			task.wait(0.12)
			local token2 = nextToken()
			InputController:InjectAction(token2, "Dodge", "Began", Vector2.new(1, 0))
			task.wait(0.05)
			session = DashController:GetActiveSession()
			expect(session).to.never.equal(nil)
			expect((session :: any).seq).to.equal(seq1)
			local lvCount = 0
			for _, child in ipairs(root:GetChildren()) do
				if child:IsA("LinearVelocity") then
					lvCount += 1
				end
			end
			expect(lvCount).to.equal(1)

			-- Whatever verdict the second request gets must not rewind or
			-- replace the first session mid-flight.
			local seq2 = recordsForToken(token2)[1].payload.seq
			local resolved = waitForVerdict(seq2, "Accepted", 2)
				or waitForVerdict(seq2, "Buffered", 2)
				or waitForVerdict(seq2, "Denied", 2)
			expect(resolved).to.equal(true)
			session = DashController:GetActiveSession()
			if session then
				expect((session :: any).seq ~= seq2).to.equal(true)
			end
		end)

		it("same-variant dodge inside its cooldown is denied without rewind", function()
			local character = Players.LocalPlayer.Character
			local root = character and character:FindFirstChild("HumanoidRootPart")
			expect(root).to.never.equal(nil)

			task.wait(math.max(DashDefs.GroupCooldown, DashDefs.Variants.Forward.cooldown) + 0.1)

			local token1 = nextToken()
			InputController:InjectAction(token1, "Dodge", "Began", Vector2.new(0, 1))
			expect(root:FindFirstChildOfClass("LinearVelocity")).to.never.equal(nil)

			-- Wait out the group cooldown but stay inside the Forward variant
			-- cooldown: prediction must be skipped and the server must deny.
			task.wait(DashDefs.GroupCooldown + 0.15)

			local token2 = nextToken()
			InputController:InjectAction(token2, "Dodge", "Began", Vector2.new(0, 1))
			task.wait(0.05)
			expect(root:FindFirstChildOfClass("LinearVelocity")).to.equal(nil)
			expect(DashController:GetActiveSession()).to.equal(nil)

			local seq2 = recordsForToken(token2)[1].payload.seq
			expect(waitForVerdict(seq2, "Denied", 2)).to.equal(true)
			expect(deniedReason(seq2)).to.equal("Cooldown")
			expect(root:FindFirstChildOfClass("LinearVelocity")).to.equal(nil)
		end)

		it("long dash begins predicted movement with its own slower tuning", function()
			local token = nextToken()
			local character = Players.LocalPlayer.Character
			local root = character and character:FindFirstChild("HumanoidRootPart")
			expect(root).to.never.equal(nil)

			task.wait(math.max(DashDefs.GroupCooldown, DashDefs.Variants.LongForward.cooldown) + 0.1)

			local forward = CameraController:GetPlanarForward()
			InputController:InjectAction(token, "LongDash", "Began", Vector2.new(0, 1))

			-- Same startup hold as Dodge: constraint exists, velocity is zero
			-- until the windup elapses.
			local lv = root:FindFirstChildOfClass("LinearVelocity")
			expect(lv).to.never.equal(nil)
			expect(lv.VectorVelocity.Magnitude < 1e-3).to.equal(true)
			task.wait(DashDefs.Variants.LongForward.startup + 0.05)
			local speed = lv.VectorVelocity.Magnitude
			expect(math.abs(speed - DashDefs.Variants.LongForward.speed) < 1e-3).to.equal(true)
			expect(lv.VectorVelocity:Dot(forward) > 0).to.equal(true)
			local session = DashController:GetActiveSession()
			expect(session).to.never.equal(nil)
			expect((session :: any).variant).to.equal("LongForward")
		end)

		it("dodge pressed during an active long dash never disturbs it", function()
			local character = Players.LocalPlayer.Character
			local root = character and character:FindFirstChild("HumanoidRootPart")
			expect(root).to.never.equal(nil)

			task.wait(math.max(DashDefs.GroupCooldown, DashDefs.Variants.LongForward.cooldown) + 0.1)

			local token1 = nextToken()
			InputController:InjectAction(token1, "LongDash", "Began", Vector2.new(0, 1))
			local session = DashController:GetActiveSession()
			expect(session).to.never.equal(nil)
			local seq1 = (session :: any).seq

			-- Wait past the send debounce but stay inside the 0.75s drive.
			task.wait(0.12)
			local token2 = nextToken()
			InputController:InjectAction(token2, "Dodge", "Began", Vector2.new(1, 0))
			task.wait(0.05)
			session = DashController:GetActiveSession()
			expect(session).to.never.equal(nil)
			expect((session :: any).seq).to.equal(seq1)
			expect((session :: any).variant).to.equal("LongForward")
			local lvCount = 0
			for _, child in ipairs(root:GetChildren()) do
				if child:IsA("LinearVelocity") then
					lvCount += 1
				end
			end
			expect(lvCount).to.equal(1)
		end)

		it("a denied predicted dodge rewinds and refunds the local cooldowns", function()
			local character = Players.LocalPlayer.Character
			local root = character and character:FindFirstChild("HumanoidRootPart")
			expect(root).to.never.equal(nil)

			task.wait(math.max(DashDefs.GroupCooldown, DashDefs.Variants.Forward.cooldown) + 0.1)

			local token1 = nextToken()
			InputController:InjectAction(token1, "Dodge", "Began", Vector2.new(0, 1))
			local session = DashController:GetActiveSession()
			expect(session).to.never.equal(nil)
			local seq1 = (session :: any).seq
			local startPos = root.Position

			-- Simulate the server denying the predicted dash mid-flight.
			-- The controller must rewind and restore the predicted cooldown
			-- marks so a fresh press can predict again immediately.
			CombatInputController.ActionDenied:Fire(seq1, "Dodge", "Cooldown")
			expect(DashController:GetActiveSession()).to.equal(nil)
			expect((root.Position - startPos).Magnitude < 2).to.equal(true)

			-- The server legitimately executed seq1's dash (our synthetic denial
			-- was local-only): the real Accepted verdict arrives, and the
			-- replicated Dodging state lands after it. An Idle sample taken
			-- before that transition is stale — pressing then is rejected as
			-- WrongState once Dodging arrives mid-flight. Require the full
			-- Dodging→Idle cycle to be observed before pressing again; if
			-- replication compressed the transition away, fall back to Idle.
			expect(waitForResult(seq1, 2)).to.never.equal(nil)
			if waitForState("Dodging", 1) then
				expect(waitForState("Idle", 2)).to.equal(true)
			else
				expect(waitForState("Idle", 2)).to.equal(true)
				task.wait(0.2)
			end

			-- Wait out the per-action send debounce, then press again. Without
			-- the refund, the group/variant marks the denied dash burned would
			-- reject prediction for ~0.8s. The prediction decision is made
			-- synchronously in the RequestSent handler, so asserting
			-- immediately after the inject is race-free — the real server
			-- verdict (a legitimate Cooldown denial, since the server DID
			-- execute the first dash) cannot land in the same frame.
			task.wait(0.15)
			local token2 = nextToken()
			InputController:InjectAction(token2, "Dodge", "Began", Vector2.new(0, 1))
			local session2 = DashController:GetActiveSession()
			expect(session2).to.never.equal(nil)
		end)

		it("dash handoff preserves non-dash residual velocity", function()
			local character = Players.LocalPlayer.Character
			local root = character and character:FindFirstChild("HumanoidRootPart")
			expect(root).to.never.equal(nil)

			task.wait(math.max(DashDefs.GroupCooldown, DashDefs.Variants.Forward.cooldown) + 0.1)

			local token1 = nextToken()
			InputController:InjectAction(token1, "Dodge", "Began", Vector2.new(0, 1))
			local session1 = DashController:GetActiveSession()
			expect(session1).to.never.equal(nil)

			-- Wait for the drive phase: the live LinearVelocity's target IS the
			-- session's tracked applied contribution. A denial here would race
			-- the real Accepted verdict (a confirmed record ignores denials), so
			-- the handoff is driven through the supersede path instead — it calls
			-- the same hardStop that must remove only the dash contribution.
			local lv: LinearVelocity? = nil
			local driveWait = os.clock()
			while os.clock() - driveWait < 1 do
				task.wait()
				lv = root:FindFirstChildOfClass("LinearVelocity") :: LinearVelocity?
				if lv and lv.VectorVelocity.Magnitude > 1 then
					break
				end
			end
			expect(lv).to.never.equal(nil)
			local applied = (lv :: LinearVelocity).VectorVelocity

			-- The anchored root keeps whatever velocity it is assigned, so the
			-- spec layers a synthetic knockback that opposes the dash and
			-- exceeds its speed; the residual flips sign and must survive intact.
			local knockback = -applied.Unit * (applied.Magnitude + 20)
			root.AssemblyLinearVelocity = applied + knockback

			-- Second press queues a request (active session → not predicted),
			-- then a confirm supersedes the live dash through hardStop.
			task.wait(0.15)
			local token2 = nextToken()
			InputController:InjectAction(token2, "Dodge", "Began", Vector2.new(-1, 0))
			local dodgeRecords = recordsForToken(token2)
			local sendWait = os.clock()
			while #dodgeRecords == 0 and os.clock() - sendWait < 0.5 do
				task.wait()
				dodgeRecords = recordsForToken(token2)
			end
			expect(#dodgeRecords).to.equal(1)
			local seq2 = dodgeRecords[1].payload.seq
			CombatInputController.ActionConfirmed:Fire(seq2, "Dodge", { moveId = "Dash_Side" })

			-- hardStop subtracted the tracked dash contribution; the opposing
			-- momentum is preserved rather than zeroed.
			local residual = root.AssemblyLinearVelocity
			expect(residual:Dot(applied.Unit) < -19).to.equal(true)
		end)

		it("a late denial for a resolved dash cannot disturb a newer dash", function()
			local character = Players.LocalPlayer.Character
			local root = character and character:FindFirstChild("HumanoidRootPart")
			expect(root).to.never.equal(nil)

			task.wait(math.max(DashDefs.GroupCooldown, DashDefs.Variants.Forward.cooldown) + 0.1)

			local token1 = nextToken()
			InputController:InjectAction(token1, "Dodge", "Began", Vector2.new(0, 1))
			local session1 = DashController:GetActiveSession()
			expect(session1).to.never.equal(nil)
			local seq1 = (session1 :: any).seq

			-- Let the first dash resolve completely (confirmed + finished).
			local def = DashDefs.Variants.Forward
			task.wait(def.startup + def.duration + DashDefs.DecelSeconds + 0.25)
			expect(DashController:GetActiveSession()).to.equal(nil)
			expect(waitForVerdict(seq1, "Accepted", 2)).to.equal(true)

			task.wait(math.max(DashDefs.GroupCooldown, def.cooldown) + 0.15)

			local token2 = nextToken()
			InputController:InjectAction(token2, "Dodge", "Began", Vector2.new(1, 0))
			local session2 = DashController:GetActiveSession()
			expect(session2).to.never.equal(nil)
			local seq2 = (session2 :: any).seq
			expect(seq2 ~= seq1).to.equal(true)

			-- A duplicated/stale denial for the OLD seq arriving while the new
			-- dash is live must be a no-op: its reconcile record is gone.
			CombatInputController.ActionDenied:Fire(seq1, "Dodge", "Cooldown")
			task.wait(0.05)
			session2 = DashController:GetActiveSession()
			expect(session2).to.never.equal(nil)
			expect((session2 :: any).seq).to.equal(seq2)
		end)

		it("a confirm for a buffered request supersedes the live predicted dash", function()
			local character = Players.LocalPlayer.Character
			local root = character and character:FindFirstChild("HumanoidRootPart")
			expect(root).to.never.equal(nil)

			task.wait(math.max(DashDefs.GroupCooldown, DashDefs.Variants.Forward.cooldown) + 0.1)

			local token1 = nextToken()
			InputController:InjectAction(token1, "Dodge", "Began", Vector2.new(0, 1))
			local session1 = DashController:GetActiveSession()
			expect(session1).to.never.equal(nil)

			-- Second press while the first session drives (past the send
			-- debounce): the controller skips prediction (hasActiveSession)
			-- but still sends the request. Fire the synthetic confirm on the
			-- same frame the request dispatches so it lands before the real
			-- verdict possibly can.
			task.wait(0.15)
			local token2 = nextToken()
			InputController:InjectAction(token2, "Dodge", "Began", Vector2.new(-1, 0))
			local dodgeRecords = recordsForToken(token2)
			local sendWait = os.clock()
			while #dodgeRecords == 0 and os.clock() - sendWait < 0.5 do
				task.wait()
				dodgeRecords = recordsForToken(token2)
			end
			expect(#dodgeRecords).to.equal(1)
			local seq2 = dodgeRecords[1].payload.seq

			-- The server confirming seq2 while seq1's session is live must
			-- supersede rather than hard-stopping the first or being ignored.
			CombatInputController.ActionConfirmed:Fire(seq2, "Dodge", { moveId = "Dash_Side" })
			local session2 = DashController:GetActiveSession()
			expect(session2).to.never.equal(nil)
			expect((session2 :: any).seq).to.equal(seq2)
			expect((session2 :: any).variant).to.equal("Side")
		end)

		it("impossible client movement is corrected back to the trusted position", function()
			local character = Players.LocalPlayer.Character
			local root = character and character:FindFirstChild("HumanoidRootPart")
			expect(root).to.never.equal(nil)

			-- Unanchor for this test: the position write must actually move the
			-- physics assembly so it replicates to the server. Stand still for a
			-- beat first so the server's trusted anchor settles on the current
			-- position — the correction lands on that anchor, so it must match.
			root.Anchored = false
			task.wait(0.6)

			-- The client owns the character's physics, so a local CFrame write
			-- replicates to the server. A 40-stud instant jump is far past the
			-- plausible-step bound for a standing character: the validator must
			-- teleport the character back to the last trusted sample, not merely
			-- log it.
			local trusted = root.Position
			-- Aim the write at the map centre so the character stays over
			-- walkable ground: landing off-world exercises the death/respawn
			-- path, not movement validation.
			local flat = Vector3.new(trusted.X, 0, trusted.Z)
			local writeDir = if flat.Magnitude > 10 then -flat.Unit else Vector3.xAxis
			root.CFrame = CFrame.new(trusted + writeDir * 40)

			local start = os.clock()
			local corrected = false
			while os.clock() - start < 4 do
				if (root.Position - trusted).Magnitude < 15 then
					corrected = true
					break
				end
				task.wait()
			end
			expect(corrected).to.equal(true)
		end)
	end)
end
