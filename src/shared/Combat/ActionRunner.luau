--!strict

local CombatTypes = require(script.Parent.Types)
local CombatantModule = require(script.Parent.Combatant)
local Assert = require(game.ReplicatedStorage.Shared.Framework.Assert)
local Log = require(game.ReplicatedStorage.Shared.Framework.Log)

export type Combatant = CombatantModule.Combatant
export type ActiveMove = CombatTypes.ActiveMove
export type MoveDef = CombatTypes.MoveDef

export type Callbacks = {
	onEnterActive: (ActiveMove) -> (),
	onEnterRecovery: (ActiveMove) -> (),
	onComplete: (ActiveMove, reason: string, didHit: boolean) -> (),
	onCancel: (ActiveMove, reason: string, didHit: boolean) -> (),
	getRecoveryDuration: ((ActiveMove, didHit: boolean) -> number)?,
}

local ActionRunner = {}

local _active: { [string]: ActiveMove } = {}
local _tokens: { [string]: number } = {}
local _callbacks: { [string]: Callbacks } = {}
local _hit: { [string]: boolean } = {}
local _scheduler: CombatTypes.GameplayTimeProvider? = nil

function ActionRunner.SetTimeProvider(scheduler: CombatTypes.GameplayTimeProvider)
	_scheduler = scheduler
end

local function schedule(id: string, delay: number, callback: () -> ())
	local provider = Assert.IsNotNil(_scheduler, "ActionRunner.SetTimeProvider must be called before Start")
	provider:Schedule(id, delay, callback)
end

local function unschedule(id: string)
	local provider = _scheduler
	if provider then
		provider:Unschedule(id)
	end
end

-- Phase timestamps live on the gameplay clock via the injected provider.
-- Stamping os.clock() here would mix domains with the scaled-clock
-- comparisons downstream (InputResolver.EvaluateCancel).
local function now(): number
	local provider = Assert.IsNotNil(_scheduler, "ActionRunner.SetTimeProvider must be called before Start")
	return provider:Now()
end

local function phaseId(combatantId: string, token: number, phase: string): string
	return `Action:{combatantId}:{token}:{phase}`
end

local function unscheduleAll(combatantId: string, token: number)
	unschedule(phaseId(combatantId, token, "startup"))
	unschedule(phaseId(combatantId, token, "active"))
	unschedule(phaseId(combatantId, token, "recovery"))
end

-- The vendored pcall typedef exposes a limited arity and a single return;
-- callbacks run inside a no-arg closure and results come back table-packed.
local function guarded(fn: (...any) -> ...any): (boolean, any?)
	local res = table.pack(pcall(fn))
	if res[1] == true then
		return true, res[2]
	end
	return false, res[2]
end

function ActionRunner.Start(combatant: Combatant, def: MoveDef, callbacks: Callbacks): boolean
	ActionRunner.Cancel(combatant, "interrupted")

	local token = (_tokens[combatant.id] or 0) + 1
	_tokens[combatant.id] = token

	local active: ActiveMove = {
		moveId = def.id,
		def = def,
		startTime = now(),
		phase = "Startup",
		token = token,
	}

	_active[combatant.id] = active
	_callbacks[combatant.id] = callbacks
	_hit[combatant.id] = false

	local function isCurrent(): boolean
		local current = _active[combatant.id]
		return current ~= nil and current.token == token
	end

	local function cancelCurrent(reason: string): boolean
		if not isCurrent() then
			return false
		end
		unscheduleAll(combatant.id, token)
		_active[combatant.id] = nil
		_callbacks[combatant.id] = nil
		local didHit = _hit[combatant.id]
		_hit[combatant.id] = nil
		local ok, err = guarded(function()
			callbacks.onCancel(active, reason, didHit)
		end)
		if not ok then
			Log.Warn("ActionRunner", "onCancel raised", {
				combatant = combatant.id,
				moveId = def.id,
				error = tostring(err),
			})
		end
		return true
	end

	-- Every callback entry point is guarded: a raising or self-cancelling
	-- callback must never wedge the move in its phase or schedule an obsolete
	-- follow-up phase for it.
	local function runCallback(fn: (ActiveMove) -> ()): boolean
		local ok, err = guarded(function()
			fn(active)
		end)
		if not ok then
			Log.Warn("ActionRunner", "phase callback raised", {
				combatant = combatant.id,
				moveId = def.id,
				phase = active.phase,
				error = tostring(err),
			})
			cancelCurrent("executionError")
			return false
		end
		return true
	end

	local function complete()
		if not isCurrent() then
			return
		end
		_active[combatant.id] = nil
		_callbacks[combatant.id] = nil
		local didHit = _hit[combatant.id]
		_hit[combatant.id] = nil
		active.phase = "Completed"
		local ok, err = guarded(function()
			callbacks.onComplete(active, "completed", didHit)
		end)
		if not ok then
			Log.Warn("ActionRunner", "onComplete raised", {
				combatant = combatant.id,
				moveId = def.id,
				error = tostring(err),
			})
		end
	end

	local function enterRecovery()
		if not isCurrent() then
			return
		end
		active.phase = "Recovery"
		if not runCallback(callbacks.onEnterRecovery) then
			return
		end
		if not isCurrent() then
			return
		end

		local didHit = _hit[combatant.id]
		local recoveryDuration = def.phases.recovery
		if callbacks.getRecoveryDuration then
			local getDur = callbacks.getRecoveryDuration
			local ok, result = guarded(function()
				return getDur(active, didHit)
			end)
			if not ok then
				Log.Warn("ActionRunner", "getRecoveryDuration raised", {
					combatant = combatant.id,
					moveId = def.id,
					error = tostring(result),
				})
			else
				recoveryDuration = result :: number
			end
			if not isCurrent() then
				return
			end
		end
		if recoveryDuration > 0 then
			schedule(phaseId(combatant.id, token, "recovery"), recoveryDuration, complete)
		else
			complete()
		end
	end

	local function enterActive()
		if not isCurrent() then
			return
		end
		active.phase = "Active"
		if not runCallback(callbacks.onEnterActive) then
			return
		end
		if not isCurrent() then
			return
		end

		if def.held then
			return
		end

		local activeDuration = def.phases.active
		if activeDuration > 0 then
			schedule(phaseId(combatant.id, token, "active"), activeDuration, enterRecovery)
		else
			enterRecovery()
		end
	end

	local startup = def.phases.startup
	if startup > 0 then
		schedule(phaseId(combatant.id, token, "startup"), startup, enterActive)
	else
		enterActive()
	end

	-- A move that was cancelled (or failed) during synchronous entry never
	-- became a running action: report failure so callers can roll back.
	return isCurrent()
end

function ActionRunner.SetHit(combatant: Combatant, hit: boolean)
	local active = _active[combatant.id]
	if not active then
		return
	end
	if _hit[combatant.id] == nil then
		return
	end
	if hit then
		_hit[combatant.id] = true
	end
end

function ActionRunner.GetDidHit(combatant: Combatant): boolean
	return _hit[combatant.id] or false
end

function ActionRunner.Release(combatant: Combatant, reason: string?): boolean
	local active = _active[combatant.id]
	if not active then
		return false
	end
	if not active.def.held then
		return false
	end

	local callbacks = _callbacks[combatant.id]
	local token = active.token

	local function isCurrent(): boolean
		local current = _active[combatant.id]
		return current ~= nil and current.token == token
	end

	local function complete()
		if not isCurrent() then
			return
		end
		_active[combatant.id] = nil
		_callbacks[combatant.id] = nil
		local didHit = _hit[combatant.id]
		_hit[combatant.id] = nil
		active.phase = "Completed"
		if callbacks then
			local cbs = callbacks
			local ok, err = guarded(function()
				cbs.onComplete(active, reason or "released", didHit)
			end)
			if not ok then
				Log.Warn("ActionRunner", "onComplete raised", {
					combatant = combatant.id,
					moveId = active.moveId,
					error = tostring(err),
				})
			end
		end
	end

	if active.phase == "Active" then
		unschedule(phaseId(combatant.id, token, "active"))
		active.phase = "Recovery"
		if callbacks then
			local cbs = callbacks
			local ok, err = guarded(function()
				cbs.onEnterRecovery(active)
			end)
			if not ok then
				Log.Warn("ActionRunner", "onEnterRecovery raised", {
					combatant = combatant.id,
					moveId = active.moveId,
					error = tostring(err),
				})
				ActionRunner.Cancel(combatant, "executionError")
				return true
			end
			if not isCurrent() then
				-- The recovery callback cancelled the move: no recovery phase
				-- may be scheduled for it.
				return true
			end
		end

		local didHit = _hit[combatant.id]
		local recoveryDuration = active.def.phases.recovery
		if callbacks and callbacks.getRecoveryDuration then
			local getDur = callbacks.getRecoveryDuration :: (ActiveMove, boolean) -> number
			local ok, result = guarded(function()
				return getDur(active, didHit)
			end)
			if not ok then
				Log.Warn("ActionRunner", "getRecoveryDuration raised", {
					combatant = combatant.id,
					moveId = active.moveId,
					error = tostring(result),
				})
			else
				recoveryDuration = result :: number
			end
			if not isCurrent() then
				return true
			end
		end
		if recoveryDuration > 0 then
			schedule(phaseId(combatant.id, token, "recovery"), recoveryDuration, complete)
		else
			complete()
		end
	else
		complete()
	end

	return true
end

function ActionRunner.Cancel(combatant: Combatant, reason: string): boolean
	local active = _active[combatant.id]
	if not active then
		return false
	end

	local callbacks = _callbacks[combatant.id]
	unscheduleAll(combatant.id, active.token)

	_active[combatant.id] = nil
	_callbacks[combatant.id] = nil
	local didHit = _hit[combatant.id]
	_hit[combatant.id] = nil

	if callbacks then
		local cbs = callbacks
		local ok, err = guarded(function()
			cbs.onCancel(active, reason, didHit)
		end)
		if not ok then
			Log.Warn("ActionRunner", "onCancel raised", {
				combatant = combatant.id,
				moveId = active.moveId,
				error = tostring(err),
			})
		end
	end
	return true
end

function ActionRunner.GetActive(combatant: Combatant): ActiveMove?
	return _active[combatant.id]
end

return ActionRunner
