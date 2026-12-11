--!strict

local RunService = game:GetService("RunService")

local TestController = {
	Name = "TestController",
	Dependencies = { "InputController", "CombatInputController", "StateController", "CameraController" },
}

if not RunService:IsStudio() then
	return TestController
end

local Players = game:GetService("Players")
local TestEZ = require(game.ReplicatedStorage.DevPackages.TestEZ)
local Loader = require(game.ReplicatedStorage.Shared.Framework.Loader)
local Net = require(game.ReplicatedStorage.Shared.Framework.Net)
local Types = require(game.ReplicatedStorage.Shared.Types)

local _running = false

local function failureResult(): Types.TestResult
	return { successCount = 0, failureCount = 1, skippedCount = 0 }
end

-- Restores the local environment a spec may have touched, even when the run
-- crashes: live input, character root anchoring, and spec-owned camera
-- modes/effects.
local function restoreEnvironment(prevLiveInput: boolean, root: BasePart?, prevAnchored: boolean?)
	local InputController = Loader.GetService("InputController") :: any
	local CameraController = Loader.GetService("CameraController") :: any

	InputController:SetLiveInputEnabled(prevLiveInput)

	if root and root.Parent and prevAnchored ~= nil then
		root.Anchored = prevAnchored
		root.AssemblyLinearVelocity = Vector3.zero
	end

	CameraController:CancelModesByOwner("spec")
	CameraController:CancelEffectsByOwner("spec")
	CameraController:SetMotionScale(1)
end

-- Ad-hoc entry point (client command bar / RunClientTests remote). Note that
-- specs relying on CombatInputReset (e.g. CombatDispatch) need a server-armed
-- session: run them via the /test chat command instead.
function TestController:RunClientTests(): Types.TestResult
	if _running then
		warn("[Client Tests] run already in progress")
		return failureResult()
	end
	_running = true

	-- WaitForChild tolerates a spec mount that syncs slightly late under
	-- rojo serve; a genuinely absent mount (stale serve or production build)
	-- still falls through to the warn.
	local Tests = script.Parent.Parent:WaitForChild("Tests", 3)
	if not Tests then
		_running = false
		warn("[Client Tests] Tests folder not found at PlayerScripts/Client/Tests (restart rojo serve or rebuild)")
		return failureResult()
	end

	local InputController = Loader.GetService("InputController") :: any
	local prevLiveInput = InputController:IsLiveInputEnabled()
	InputController:SetLiveInputEnabled(false)

	local character = Players.LocalPlayer and Players.LocalPlayer.Character
	local root = character and character:FindFirstChild("HumanoidRootPart")
	local prevAnchored: boolean? = nil
	if root and root:IsA("BasePart") then
		prevAnchored = root.Anchored
	end

	-- TestEZ's own typing is loose; treat the boundary as any. table.pack: pcall
	-- of a () -> () body returns a single value under strict typing; the packed
	-- form still captures the error on failure.
	local raw: any = nil
	local res = table.pack(pcall(function()
		(TestEZ :: any).run(Tests, function(r: any)
			raw = r
		end)
	end))

	restoreEnvironment(prevLiveInput, root :: any, prevAnchored)
	_running = false

	if not res[1] then
		warn(`[Client Tests] runner crashed: {res[2]}`)
		return failureResult()
	end
	if raw == nil then
		return failureResult()
	end

	(TestEZ :: any).Reporters.TextReporter.report(raw)
	warn(`[Client Tests] {raw.successCount} passed, {raw.failureCount} failed, {raw.skippedCount} skipped`)
	return {
		successCount = raw.successCount,
		failureCount = raw.failureCount,
		skippedCount = raw.skippedCount,
	}
end

local function onRunRequest(payload: any)
	local token = if typeof(payload) == "table" then payload.token else nil
	if typeof(token) ~= "number" then
		return
	end

	task.spawn(function()
		local result = TestController:RunClientTests()
		Net.FireServer("ClientTestResults", {
			token = token,
			successCount = result.successCount,
			failureCount = result.failureCount,
			skippedCount = result.skippedCount,
		})
	end)
end

function TestController:OnInit()
	Net.OnClientEvent("RunClientTests", onRunRequest)
end

return TestController
