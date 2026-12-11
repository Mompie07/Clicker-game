--!strict

local Net = require(script.Parent.Net)
local Log = require(script.Parent.Log)
local StartupTracker = require(script.Parent.StartupTracker)
local Types = require(script.Parent.Parent.Types)

local Loader = {}

local _loaded: { [string]: any } = {}
local _currentModule: string? = nil
local _connectPhase: "OnInit" | "OnStart" | nil = nil
local _connectedLifecycle: { [string]: { [string]: boolean } } = {}
local _tracker: StartupTracker.StartupTracker? = nil

local LIFECYCLE_SOURCES: { [string]: string } = {
	PlayerReady = "PlayerService",
	PlayerLeaving = "PlayerService",
	PlayerFinalized = "PlayerService",
	CharacterSpawned = "CharacterService",
	CharacterDied = "CharacterService",
}

local function findCycle(remaining: { [string]: boolean }): string
	local color: { [string]: number } = {}
	local stack: { string } = {}

	for name in pairs(remaining) do
		color[name] = 0
	end

	local function visit(node: string): string?
		color[node] = 1
		table.insert(stack, node)

		local mod = _loaded[node]
		for _, dep in ipairs(mod.Dependencies or {}) do
			if remaining[dep] then
				if color[dep] == 1 then
					local start = table.find(stack, dep)
					local cycle: { string } = {}
					for i = start or 1, #stack do
						table.insert(cycle, stack[i])
					end
					table.insert(cycle, dep)
					return table.concat(cycle, " -> ")
				end
				if color[dep] == 0 then
					local result = visit(dep)
					if result then
						return result
					end
				end
			end
		end

		table.remove(stack)
		color[node] = 2
		return nil
	end

	for name, c in pairs(color) do
		if c == 0 then
			local result = visit(name)
			if result then
				return result
			end
		end
	end

	local names: { string } = {}
	for name in pairs(remaining) do
		table.insert(names, name)
	end
	return table.concat(names, ", ")
end

local function validateLifecycleConnections(moduleName: string, mod: any)
	local declared = mod.LifecycleListeners or {}
	local declaredSet: { [string]: boolean } = {}
	for _, signal in ipairs(declared) do
		if not LIFECYCLE_SOURCES[signal] then
			error(`Loader: {moduleName}.LifecycleListeners contains unknown signal "{signal}"`)
		end
		declaredSet[signal] = true
	end

	local connected = _connectedLifecycle[moduleName] or {}
	for signal in pairs(connected) do
		if not declaredSet[signal] then
			error(
				`Loader: {moduleName} connected "{signal}" via Loader.ConnectLifecycle but it is not in LifecycleListeners`
			)
		end
	end

	for signal in pairs(declaredSet) do
		if not connected[signal] then
			error(
				`Loader: {moduleName} declared "{signal}" in LifecycleListeners but did not call Loader.ConnectLifecycle for it during OnInit`
			)
		end
	end
end

function Loader.LoadChildren(folder: Instance)
	for _, child in ipairs(folder:GetChildren()) do
		if not child:IsA("ModuleScript") then
			continue
		end

		local ok, module = pcall(require, child)
		if not ok then
			error(`Loader.LoadChildren failed to require {child:GetFullName()}: {module}`)
		end

		if typeof(module) ~= "table" then
			error(`Loader.LoadChildren: {child.Name} did not return a table`)
		end
		if module.Name ~= child.Name then
			error(`Loader.LoadChildren: {child.Name} has Name "{tostring(module.Name)}" (must equal file name)`)
		end

		_loaded[child.Name] = module
	end
end

function Loader.ConnectLifecycle(signalName: string, handler: (...any) -> ()): RBXScriptConnection
	if _connectPhase ~= "OnInit" then
		error(`Loader.ConnectLifecycle can only be called during OnInit (got {_connectPhase or "outside init"})`)
	end

	local sourceName = LIFECYCLE_SOURCES[signalName]
	if not sourceName then
		error(`Loader.ConnectLifecycle: "{signalName}" is not a lifecycle signal`)
	end

	local moduleName = _currentModule
	if not moduleName then
		error("Loader.ConnectLifecycle: no current module")
	end

	local source = _loaded[sourceName]
	if not source then
		error(`Loader.ConnectLifecycle: source service "{sourceName}" is not loaded`)
	end

	local signal = source[signalName]
	if not signal or typeof(signal) ~= "table" or not signal.Connect then
		error(`Loader.ConnectLifecycle: "{sourceName}.{signalName}" is not a Signal`)
	end

	local record = _connectedLifecycle[moduleName]
	if not record then
		record = {}
		_connectedLifecycle[moduleName] = record
	end
	record[signalName] = true

	return signal:Connect(handler)
end

function Loader.GetLifecycleReport(): { [string]: { string } }
	local report: { [string]: { string } } = {}
	for name, signals in pairs(_connectedLifecycle) do
		local list: { string } = {}
		for signal in pairs(signals) do
			table.insert(list, signal)
		end
		report[name] = list
	end
	return report
end

local function tracker(): StartupTracker.StartupTracker
	if not _tracker then
		error("Loader: startup tracker not initialized (call after Loader.Start)")
	end
	return _tracker :: StartupTracker.StartupTracker
end

-- A critical service with a long-running OnStart may signal readiness early;
-- services without one are marked Ready automatically when OnStart returns.
function Loader.MarkReady(name: string)
	tracker():MarkReady(name)
end

function Loader.IsCriticalReady(): boolean
	return tracker():IsCriticalReady()
end

function Loader.HasCriticalFailure(): boolean
	return tracker():HasCriticalFailure()
end

function Loader.GetServiceState(name: string): StartupTracker.Phase
	return tracker():GetState(name)
end

function Loader.GetStartupDiagnostics(): { [string]: { state: StartupTracker.Phase, critical: boolean, err: any } }
	return tracker():GetDiagnostics()
end

-- Bounded readiness barrier for consumers that must not proceed while a
-- critical service is still Starting or has Failed (e.g. the join path).
-- Returns "ready" | "failed" | "timeout".
function Loader.WaitForCriticalReady(timeoutSeconds: number): string
	local deadline = os.clock() + timeoutSeconds
	while true do
		if tracker():HasCriticalFailure() then
			return "failed"
		end
		if tracker():IsCriticalReady() then
			return "ready"
		end
		if os.clock() >= deadline then
			return "timeout"
		end
		task.wait(0.1)
	end
end

function Loader.Start()
	Net.Init()

	local trackerInstance = StartupTracker.new()
	_tracker = trackerInstance
	for name, mod in pairs(_loaded) do
		trackerInstance:Register(name, mod.Critical == true)
	end

	local inDegree: { [string]: number } = {}
	local dependents: { [string]: { string } } = {}

	for name, mod in pairs(_loaded) do
		local deps = mod.Dependencies or {}
		inDegree[name] = #deps

		for _, dep in ipairs(deps) do
			if not _loaded[dep] then
				error(`Loader.Start: {name} depends on unknown service "{dep}"`)
			end
			if not dependents[dep] then
				dependents[dep] = {}
			end
			table.insert(dependents[dep], name)
		end
	end

	local order: { string } = {}
	local ready: { string } = {}
	for name, deg in pairs(inDegree) do
		if deg == 0 then
			table.insert(ready, name)
		end
	end

	while #ready > 0 do
		table.sort(ready)
		local nextName = table.remove(ready, 1) :: string
		table.insert(order, nextName)

		for _, dependent in ipairs(dependents[nextName] or {}) do
			inDegree[dependent] -= 1
			if inDegree[dependent] == 0 then
				table.insert(ready, dependent)
			end
		end
	end

	local totalLoaded = 0
	for _ in pairs(_loaded) do
		totalLoaded += 1
	end

	if #order ~= totalLoaded then
		local remaining: { [string]: boolean } = {}
		for name in pairs(_loaded) do
			remaining[name] = true
		end
		for _, name in ipairs(order) do
			remaining[name] = nil
		end
		local cycle = findCycle(remaining)
		error(`Loader.Start: dependency cycle detected: {cycle}`)
	end

	for _, name in ipairs(order) do
		local mod = _loaded[name]
		_currentModule = name
		_connectPhase = "OnInit"
		if mod.OnInit then
			mod.OnInit(mod)
		end
		validateLifecycleConnections(name, mod)
		trackerInstance:MarkInitialized(name)
	end

	_currentModule = nil
	_connectPhase = "OnStart"
	for _, name in ipairs(order) do
		local mod = _loaded[name]
		trackerInstance:MarkStarting(name)
		task.spawn(function()
			if not mod.OnStart then
				trackerInstance:MarkReady(name)
				return
			end
			local ok, err = pcall(mod.OnStart, mod)
			if not ok then
				trackerInstance:MarkFailed(name, err)
				Log.Error("Loader", "OnStart error", { service = name, error = err })
				return
			end
			trackerInstance:MarkReady(name)
		end)
	end
	_connectPhase = nil
end

function Loader.GetService(name: string): Types.Service
	local mod = _loaded[name]
	if not mod then
		error(`Loader.GetService: {name} not found`)
	end
	return mod :: Types.Service
end

return Loader
