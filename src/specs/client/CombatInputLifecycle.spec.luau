--# selene: allow(undefined_variable)
--!strict

local Players = game:GetService("Players")
local Loader = require(game.ReplicatedStorage.Shared.Framework.Loader)
local Net = require(game.ReplicatedStorage.Shared.Framework.Net)
local InputController = Loader.GetService("InputController") :: any
local StateController = Loader.GetService("StateController") :: any
local CombatInputController = Loader.GetService("CombatInputController") :: any

return function()
	describe("CombatInput lifecycle", function()
		local _token = 0
		local _sent: { { remote: string, payload: any, rawToken: any } } = {}
		local _results: { { seq: number, verdict: string, reason: string? } } = {}
		local _rawResults: { any } = {}
		local _connections: { any } = {}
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
				if token == nil and (action == "LightAttack" or action == "Block" or action == "HeavyAttack") then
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

		local function waitForRawVerdict(seq: number, verdict: string, timeout: number): boolean
			local start = os.clock()
			while os.clock() - start < timeout do
				for _, result in ipairs(_rawResults) do
					if result.seq == seq and result.verdict == verdict then
						return true
					end
				end
				task.wait()
			end
			return false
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

		local function sendsForAction(action: string, phase: string): number
			local count = 0
			for _, record in ipairs(_sent) do
				if
					record.remote == "CombatInput"
					and record.payload.action == action
					and record.payload.phase == phase
				then
					count += 1
				end
			end
			return count
		end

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
			_rawResults = {}
			_testTokens = {}
			for _, conn in ipairs(_connections) do
				conn:Disconnect()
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
				CombatInputController.ActionConfirmed:Connect(function(seq: number, _a: string, _r: any)
					table.insert(_results, { seq = seq, verdict = "Accepted", reason = nil })
				end)
			)
			table.insert(
				_connections,
				CombatInputController.ActionDenied:Connect(function(seq: number, _a: string, reason: string)
					table.insert(_results, { seq = seq, verdict = "Denied", reason = reason })
				end)
			)
			table.insert(
				_connections,
				CombatInputController.ActionBuffered:Connect(function(seq: number, _a: string, _r: any)
					table.insert(_results, { seq = seq, verdict = "Buffered", reason = nil })
				end)
			)
			table.insert(
				_connections,
				Net.OnClientEvent("CombatInputResult", function(result: any)
					table.insert(_rawResults, result)
				end)
			)
			CombatInputController:Reset()
			anchorCharacter()
		end)

		afterEach(function()
			for _, conn in ipairs(_connections) do
				conn:Disconnect()
			end
			_connections = {}
			assertOnlyTestTokens()
			releaseCharacter()
			waitForState("Idle", 3)
		end)

		it("a release lost to the rate budget is retried until it lands", function()
			local token = nextToken()
			InputController:InjectAction(token, "Block", "Began")
			expect(waitForState("Blocking", 2)).to.equal(true)
			local beginSeq = recordsForToken(token)[1].payload.seq
			expect(waitForVerdict(beginSeq, "Accepted", 2)).to.equal(true)

			-- Drain the ordinary 20/s rate window with malformed packets: the
			-- limiter counts them, the handler never sees them.
			for _ = 1, 24 do
				Net.FireServer("CombatInput", "malformed")
			end

			InputController:InjectAction(token, "Block", "Ended")
			-- The first release send is lost to the drained window; the
			-- bounded retry must still release the server-side hold.
			expect(waitForState("Idle", 6)).to.equal(true)
			expect(sendsForAction("Block", "Released") >= 1).to.equal(true)
			expect(sendsForAction("Block", "Released") <= 6).to.equal(true)
		end)

		it("menu suppression releases a held block coherently", function()
			local token = nextToken()
			InputController:InjectAction(token, "Block", "Began")
			expect(waitForState("Blocking", 2)).to.equal(true)

			local handle = InputController:SuppressInput("spec-menu")
			expect(handle.IsActive()).to.equal(true)
			expect(waitForState("Idle", 3)).to.equal(true)
			expect(sendsForAction("Block", "Released") >= 1).to.equal(true)

			handle.Cancel()
		end)

		it("EndAllPresses flushes held presses the way focus loss does", function()
			local token = nextToken()
			InputController:InjectAction(token, "Block", "Began")
			expect(waitForState("Blocking", 2)).to.equal(true)

			InputController:EndAllPresses("focusLost")
			expect(waitForState("Idle", 3)).to.equal(true)
			expect(sendsForAction("Block", "Released") >= 1).to.equal(true)
		end)

		it("EndAllPresses sends the release for an active charge", function()
			local token = nextToken()
			InputController:InjectAction(token, "HeavyAttack", "Began")
			task.wait(0.1)

			InputController:EndAllPresses("deviceChange")
			expect(sendsForAction("HeavyAttack", "Released") >= 1).to.equal(true)
			waitForState("Idle", 4)
		end)

		it("physical injection is suppressed while InjectAction stays usable", function()
			local token = nextToken()
			-- A suppression handle blocks the physical seam without touching
			-- the runner's live-input flag; InjectAction is the test seam and
			-- bypasses suppression by design.
			local handle = InputController:SuppressInput("spec-suppress")
			expect(handle.IsActive()).to.equal(true)
			local began = 0
			local conn = InputController.InputBegan:Connect(function()
				began += 1
			end)

			InputController:InjectPhysicalAction(token, "Block", "Began")
			task.wait(0.05)
			expect(began).to.equal(0)

			InputController:InjectAction(token, "Block", "Began")
			task.wait(0.05)
			expect(began).to.equal(1)

			conn:Disconnect()
			InputController:InjectAction(token, "Block", "Ended")
			handle.Cancel()
			waitForState("Idle", 3)
		end)

		it("a duplicate sequence is Stale on the wire and never re-signals", function()
			local token = nextToken()
			InputController:InjectAction(token, "LightAttack", "Began")
			local record = recordsForToken(token)[1]
			expect(record).to.never.equal(nil)
			local seq = record.payload.seq
			expect(waitForVerdict(seq, "Accepted", 2)).to.equal(true)

			Net.FireServer("CombatInput", record.payload)
			expect(waitForRawVerdict(seq, "Stale", 2)).to.equal(true)
			-- The reconciler drops the stale verdict: no second signal for seq.
			task.wait(0.2)
			local denials = 0
			for _, entry in ipairs(_results) do
				if entry.seq == seq and entry.verdict == "Denied" then
					denials += 1
				end
			end
			expect(denials).to.equal(0)

			InputController:InjectAction(token, "LightAttack", "Ended")
		end)

		it("a late verdict after Reset is ignored", function()
			local token = nextToken()
			InputController:InjectAction(token, "LightAttack", "Began")
			local record = recordsForToken(token)[1]
			expect(record).to.never.equal(nil)
			local seq = record.payload.seq

			CombatInputController:Reset()

			local fired = false
			local c1 = CombatInputController.ActionConfirmed:Connect(function(s: number)
				if s == seq then
					fired = true
				end
			end)
			local c2 = CombatInputController.ActionDenied:Connect(function(s: number)
				if s == seq then
					fired = true
				end
			end)
			task.wait(1)
			c1:Disconnect()
			c2:Disconnect()
			expect(fired).to.equal(false)
		end)
	end)
end
