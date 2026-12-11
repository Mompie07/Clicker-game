--!strict

local RunService = game:GetService("RunService")

local TestService = {
	Name = "TestService",
}

-- Declared before the production early-return so the stub IsRunActive()
-- reports false there and the armed value in Studio.
local _active = false

function TestService:IsRunActive(): boolean
	return _active
end

if not RunService:IsStudio() then
	return TestService
end

local Players = game:GetService("Players")

local serviceFolder = script.Parent
local dependencies = {}
if serviceFolder then
	for _, child in ipairs(serviceFolder:GetChildren()) do
		if child:IsA("ModuleScript") and child.Name ~= "TestService" then
			table.insert(dependencies, child.Name)
		end
	end
end
TestService.Dependencies = dependencies

local TestEZ = require(game.ReplicatedStorage.DevPackages.TestEZ)
local Guard = require(game.ReplicatedStorage.Shared.Framework.Guard)
local Loader = require(game.ReplicatedStorage.Shared.Framework.Loader)
local Log = require(game.ReplicatedStorage.Shared.Framework.Log)
local Net = require(game.ReplicatedStorage.Shared.Framework.Net)
local Types = require(game.ReplicatedStorage.Shared.Types)

local VALID_SUITES: { [string]: boolean } = { shared = true, server = true, client = true }
local CLIENT_TIMEOUT = 240

type RunRequest = {
	suites: { string },
	requester: Player?,
	results: { [string]: Types.TestResult }?,
	done: boolean,
}

local _queue: { RunRequest } = {}
local _runToken = 0
local _clientWaits: { [number]: { result: Types.TestResult? } } = {}

local function failureResult(): Types.TestResult
	return { successCount = 0, failureCount = 1, skippedCount = 0 }
end

local function waitForServices(timeout: number): boolean
	local start = os.clock()
	while os.clock() - start < timeout do
		local ok = pcall(Loader.GetService, "ResourceService")
		if ok then
			return true
		end
		task.wait(0.1)
	end
	return false
end

-- Specs inject failures on purpose, which floods the output with expected
-- warn/error lines. Captured lines are grouped by message (context stripped)
-- and printed once with a repeat count instead of a wall of noise.
local function printCapturedWarns(captured: { string })
	local groups: { [string]: { count: number, example: string } } = {}
	local order: { string } = {}
	for _, line in ipairs(captured) do
		local head = (string.gsub(line, " {.*}$", ""))
		local group = groups[head]
		if not group then
			group = { count = 0, example = line }
			groups[head] = group
			table.insert(order, head)
		end
		group.count += 1
	end
	if #order == 0 then
		return
	end
	print(`[Tests] {#captured} warnings captured during run ({#order} unique):`)
	for _, head in ipairs(order) do
		local group = groups[head]
		local suffix = if group.count > 1 then ` x{group.count}` else ""
		print(`  {group.example}{suffix}`)
	end
end

local function runRoot(root: Instance): Types.TestResult
	local result: Types.TestResult? = nil
	local captured: { string } = {}
	local prevWarn = Log._warn
	Log._warn = function(...)
		local line = ...
		table.insert(captured, tostring(line))
	end
	-- TestEZ's own typing is loose; treat the boundary as any.
	local res = table.pack(pcall(function()
		local ez = TestEZ :: any
		local modules = ez.TestBootstrap:getModules(root)
		local plan = ez.TestPlanner.createPlan(modules)

		-- A leaked SetTimeScale(0) freezes the gameplay clock the Scheduler
		-- drains on, silently flaking every later timing spec — the run-level
		-- restore in withEnvironment only fires once the whole suite is done.
		-- A root-level afterEach hook applies to every test in the plan, so a
		-- leaked pause is restored immediately and surfaced as a warn.
		local TimeService = Loader.GetService("TimeService") :: any
		local expectedScale = TimeService:GetTimeScale()
		local guardNode = plan:addChild("timeScaleGuard", ez.TestEnum.NodeType.AfterEach)
		guardNode.callback = function()
			local scale = TimeService:GetTimeScale()
			if scale ~= expectedScale then
				Log.Warn("Tests", "spec leaked time scale; restoring", {
					found = scale,
					expected = expectedScale,
				})
				TimeService:SetTimeScale(expectedScale)
			end
		end

		local r = ez.TestRunner.runPlan(plan)
		result = {
			successCount = r.successCount,
			failureCount = r.failureCount,
			skippedCount = r.skippedCount,
		}
		ez.Reporters.TextReporter.report(r)
	end))
	Log._warn = prevWarn
	printCapturedWarns(captured)
	if not res[1] then
		warn(`[Tests] runner crashed: {res[2]}`)
		return failureResult()
	end
	return if result then result else failureResult()
end

local function executeShared(): Types.TestResult
	local root = game.ReplicatedStorage.Shared:FindFirstChild("Specs")
	if not root then
		warn("[Tests] ReplicatedStorage/Shared/Specs folder not found")
		return failureResult()
	end
	return runRoot(root)
end

local function executeServer(): Types.TestResult
	if not waitForServices(5) then
		warn("[Tests] services not ready within 5s")
		return failureResult()
	end
	local root = game.ServerScriptService.Server:FindFirstChild("Specs")
	if not root then
		warn("[Tests] ServerScriptService/Server/Specs folder not found")
		return failureResult()
	end
	return runRoot(root)
end

local function executeClient(requester: Player?): Types.TestResult
	local target = requester
	if not (target and target:IsDescendantOf(game)) then
		target = Players:GetPlayers()[1]
	end
	if not target then
		warn("[Tests] no client available for client suite")
		return failureResult()
	end

	_runToken += 1
	local token = _runToken
	local wait = { result = nil :: Types.TestResult? }
	_clientWaits[token] = wait

	Net.FireClient("RunClientTests", target, { token = token })

	local deadline = os.clock() + CLIENT_TIMEOUT
	while wait.result == nil and os.clock() < deadline do
		task.wait(0.1)
	end
	_clientWaits[token] = nil

	if wait.result == nil then
		warn(`[Tests] client suite timed out after {CLIENT_TIMEOUT}s`)
		return failureResult()
	end
	return wait.result :: Types.TestResult
end

-- Restores the environment the suite may have touched even when the run
-- crashes: log level and gameplay time scale.
local function withEnvironment(body: () -> ())
	local TimeService = Loader.GetService("TimeService") :: any
	local prevLevel = Log.GetMinLevel()
	local prevScale = TimeService:GetTimeScale()
	Log.SetMinLevel(Log.Levels.Warn)

	-- table.pack: pcall of a () -> () body returns a single value under strict
	-- typing; the packed form still captures the error on failure.
	local res = table.pack(pcall(body))
	local ok, err = res[1], res[2]

	Log.SetMinLevel(prevLevel)
	TimeService:SetTimeScale(prevScale)

	if not ok then
		warn(`[Tests] run aborted: {err}`)
	end
end

local function fixtureCounts(): (number, number)
	local combatants = -1
	local records = -1
	local ok, combatantService = pcall(Loader.GetService, "CombatantService")
	if ok then
		combatants = #(combatantService :: any):GetAll()
	end
	local ok2, resourceService = pcall(Loader.GetService, "ResourceService")
	if ok2 then
		records = (resourceService :: any):GetRecordCount()
	end
	return combatants, records
end

local function drain()
	if _active then
		return
	end
	_active = true

	while #_queue > 0 do
		local req = table.remove(_queue, 1) :: RunRequest
		local beforeCombatants, beforeRecords = fixtureCounts()

		local results: { [string]: Types.TestResult } = {}
		withEnvironment(function()
			for _, suite in ipairs(req.suites) do
				local result: Types.TestResult
				if suite == "shared" then
					result = executeShared()
				elseif suite == "server" then
					result = executeServer()
				elseif suite == "client" then
					result = executeClient(req.requester)
				else
					continue
				end
				results[suite] = result
				print(
					`[Tests.{suite}] {result.successCount} passed, {result.failureCount} failed, {result.skippedCount} skipped`
				)
			end
		end)

		local afterCombatants, afterRecords = fixtureCounts()
		if afterCombatants ~= beforeCombatants or afterRecords ~= beforeRecords then
			Log.Warn("Tests", "fixture drift detected", {
				combatants = `{beforeCombatants}->{afterCombatants}`,
				resourceRecords = `{beforeRecords}->{afterRecords}`,
			})
		end

		req.results = results
		req.done = true
	end

	_active = false
end

function TestService:RequestRun(suites: { string }?, requester: Player?): string
	local valid: { string } = {}
	for _, suite in ipairs(suites or { "shared", "server", "client" }) do
		if VALID_SUITES[suite] then
			table.insert(valid, suite)
		end
	end

	table.insert(_queue, { suites = valid, requester = requester, done = false })
	local status = if _active then "Queued" else "Started"
	task.spawn(drain)
	return status
end

-- Ad-hoc entry point (Studio command bar). Blocks until this request finishes.
-- Never call from inside a running spec: the request queues behind the active
-- run and the wait deadlocks. Use RequestRun for fire-and-forget.
function TestService:RunAllTests(): { [string]: Types.TestResult }
	local req: RunRequest = { suites = { "shared", "server", "client" }, done = false }
	table.insert(_queue, req)
	task.spawn(drain)
	while not req.done do
		task.wait(0.1)
	end
	return req.results :: { [string]: Types.TestResult }
end

-- Direct single-suite entry points (Studio command bar). Refuse while a run is
-- active OR while queued requests wait — otherwise a direct run would flip
-- _active before the pending drain starts, the drain would return early, and
-- the queued request would never complete.
function TestService:RunSharedTests(): (Types.TestResult?, string?)
	if _active or #_queue > 0 then
		return nil, "Busy"
	end
	_active = true
	local result = failureResult()
	withEnvironment(function()
		result = executeShared()
	end)
	_active = false
	if #_queue > 0 then
		task.spawn(drain)
	end
	return result, nil
end

function TestService:RunServerTests(): (Types.TestResult?, string?)
	if _active or #_queue > 0 then
		return nil, "Busy"
	end
	_active = true
	local result = failureResult()
	withEnvironment(function()
		result = executeServer()
	end)
	_active = false
	if #_queue > 0 then
		task.spawn(drain)
	end
	return result, nil
end

function TestService:RunClientTests(player: Player?): (Types.TestResult?, string?)
	if _active or #_queue > 0 then
		return nil, "Busy"
	end
	_active = true
	local result = failureResult()
	withEnvironment(function()
		result = executeClient(player)
	end)
	_active = false
	if #_queue > 0 then
		task.spawn(drain)
	end
	return result, nil
end

function TestService:OnInit()
	Net.On("ClientTestResults", function(_player: Player, payload: any)
		if not RunService:IsStudio() then
			return
		end

		local ok, msg = pcall(function()
			local t = Guard.Table(payload) :: any
			return {
				token = Guard.Number(t.token),
				successCount = Guard.Number(t.successCount),
				failureCount = Guard.Number(t.failureCount),
				skippedCount = Guard.Number(t.skippedCount),
			}
		end)
		if not ok then
			return
		end

		local wait = _clientWaits[msg.token]
		if wait then
			wait.result = {
				successCount = msg.successCount,
				failureCount = msg.failureCount,
				skippedCount = msg.skippedCount,
			}
		end
	end)
end

return TestService
