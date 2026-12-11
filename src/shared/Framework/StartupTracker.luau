--!strict

--[[
	Pure startup-readiness state machine. Loader owns one instance per VM and
	drives it from Start(); specs exercise the semantics directly without a
	live Loader.

	Phases per service: Loaded -> Initialized -> Starting -> Ready | Failed.
	A service marked `Critical` (declared contract on the module, not a
	hard-coded name list) must reach Ready before gameplay readiness is
	allowed; a critical Failure blocks it permanently for the session.
	Services with long-running OnStart bodies call MarkReady explicitly so
	endless loops cannot hold the readiness barrier open.
]]

local StartupTracker = {}
StartupTracker.__index = StartupTracker

export type Phase = "Loaded" | "Initialized" | "Starting" | "Ready" | "Failed"

type Entry = {
	state: Phase,
	critical: boolean,
	err: any,
}

export type StartupTracker = typeof(setmetatable({} :: { _entries: { [string]: Entry } }, StartupTracker))

function StartupTracker.new(): StartupTracker
	return setmetatable({ _entries = {} }, StartupTracker)
end

function StartupTracker._entry(self: StartupTracker, name: string): Entry
	local entry = self._entries[name]
	if not entry then
		error(`StartupTracker: unknown service "{name}"`)
	end
	return entry
end

function StartupTracker.Register(self: StartupTracker, name: string, critical: boolean)
	if self._entries[name] then
		error(`StartupTracker: "{name}" registered twice`)
	end
	self._entries[name] = { state = "Loaded" :: Phase, critical = critical == true, err = nil }
end

function StartupTracker.MarkInitialized(self: StartupTracker, name: string)
	local entry = StartupTracker._entry(self, name)
	if entry.state ~= "Loaded" then
		error(`StartupTracker: "{name}" cannot transition {entry.state} -> Initialized`)
	end
	entry.state = "Initialized"
end

function StartupTracker.MarkStarting(self: StartupTracker, name: string)
	local entry = StartupTracker._entry(self, name)
	if entry.state ~= "Initialized" then
		error(`StartupTracker: "{name}" cannot transition {entry.state} -> Starting`)
	end
	entry.state = "Starting"
end

function StartupTracker.MarkReady(self: StartupTracker, name: string)
	local entry = StartupTracker._entry(self, name)
	if entry.state == "Ready" then
		return
	end
	if entry.state ~= "Starting" then
		error(`StartupTracker: "{name}" cannot transition {entry.state} -> Ready`)
	end
	entry.state = "Ready"
end

function StartupTracker.MarkFailed(self: StartupTracker, name: string, err: any)
	local entry = StartupTracker._entry(self, name)
	if entry.state == "Loaded" then
		error(`StartupTracker: "{name}" cannot transition {entry.state} -> Failed`)
	end
	-- Ready -> Failed is allowed: a service that signaled early readiness and
	-- then crashed its OnStart body is genuinely failed, not still-ready.
	entry.state = "Failed"
	entry.err = err
end

function StartupTracker.GetState(self: StartupTracker, name: string): Phase
	return StartupTracker._entry(self, name).state
end

function StartupTracker.IsCriticalReady(self: StartupTracker): boolean
	for _, entry in pairs(self._entries) do
		if entry.critical and entry.state ~= "Ready" then
			return false
		end
	end
	return true
end

function StartupTracker.HasCriticalFailure(self: StartupTracker): boolean
	for _, entry in pairs(self._entries) do
		if entry.critical and entry.state == "Failed" then
			return true
		end
	end
	return false
end

function StartupTracker.GetDiagnostics(
	self: StartupTracker
): { [string]: { state: Phase, critical: boolean, err: any } }
	local out: { [string]: { state: Phase, critical: boolean, err: any } } = {}
	for name, entry in pairs(self._entries) do
		out[name] = { state = entry.state, critical = entry.critical, err = entry.err }
	end
	return out
end

return StartupTracker
