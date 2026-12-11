--!strict

local AuditService = {}
AuditService.Name = "AuditService"
AuditService.Dependencies = {
	"PlayerService",
	"DataService",
	"StateService",
	"ActionService",
	"SettingsService",
	"ProgressionService",
	"StatService",
	"ItemService",
	"CooldownService",
	"ResourceService",
	"CombatService",
	"HealthService",
	"HitboxService",
	"AnimationService",
	"CombatantService",
}
AuditService.LifecycleListeners = { "PlayerFinalized" }

local Loader = require(game.ReplicatedStorage.Shared.Framework.Loader)

local MAX_ENTRIES = 200

export type AuditPayload = { [string]: any }
export type AuditEntry = { t: number, category: string, detail: string, payload: AuditPayload? }

local _logs: { [Player]: { AuditEntry } } = {}
-- Weak keys: departed players are collectible, so this never becomes an
-- unbounded departed-player table — membership ends with the Player object.
local _finalized: { [Player]: boolean } = setmetatable({}, { __mode = "k" }) :: any

local function record(player: Player, category: string, detail: string, payload: AuditPayload?)
	if not player then
		return
	end
	-- Logs stay open until finalization so legitimate final diagnostics
	-- (e.g. the playtime DataChanged during teardown) are still recorded;
	-- after PlayerFinalized, late events are dropped instead of recreating
	-- the log and leaking it.
	if _finalized[player] then
		return
	end
	local log = _logs[player]
	if not log then
		log = {}
		_logs[player] = log
	end

	table.insert(log, { t = os.clock(), category = category, detail = detail, payload = payload })
	while #log > MAX_ENTRIES do
		table.remove(log, 1)
	end
end

function AuditService:GetLog(player: Player): { AuditEntry }
	local log = _logs[player] or {}
	local copy = table.create(#log)
	for _, entry in ipairs(log) do
		table.insert(copy, table.clone(entry))
	end
	return copy
end

-- Read-only diagnostic snapshot for lifecycle-baseline specs.
function AuditService:GetLogCount(): number
	local count = 0
	for _ in pairs(_logs) do
		count += 1
	end
	return count
end

function AuditService.Record(player: Player, category: string, detail: string, payload: AuditPayload?)
	record(player, category, detail, payload)
end

function AuditService:OnInit()
	Loader.ConnectLifecycle("PlayerFinalized", function(player: Player)
		_logs[player] = nil
		_finalized[player] = true
	end)
end

function AuditService:OnStart()
	local DataService = Loader.GetService("DataService") :: any
	local StateService = Loader.GetService("StateService") :: any
	local ActionService = Loader.GetService("ActionService") :: any
	local SettingsService = Loader.GetService("SettingsService") :: any
	local ProgressionService = Loader.GetService("ProgressionService") :: any
	local StatService = Loader.GetService("StatService") :: any
	local ItemService = Loader.GetService("ItemService") :: any
	local CombatantService = Loader.GetService("CombatantService") :: any
	local CombatService = Loader.GetService("CombatService") :: any
	local HitboxService = Loader.GetService("HitboxService") :: any
	local CooldownService = Loader.GetService("CooldownService") :: any
	local ResourceService = Loader.GetService("ResourceService") :: any
	local HealthService = Loader.GetService("HealthService") :: any
	local AnimationService = Loader.GetService("AnimationService") :: any

	StateService.ActionStateChanged:Connect(function(combatant: any, from: string, to: string)
		record(combatant.player, "State", `{from} -> {to}`, { from = from, to = to })
	end)

	StateService.StatusApplied:Connect(function(combatant: any, statusType: string, handle: number)
		record(combatant.player, "Status", `+{statusType}`, { statusType = statusType, handle = handle })
	end)

	StateService.StatusRemoved:Connect(function(combatant: any, statusType: string, handle: number)
		record(combatant.player, "Status", `-{statusType}`, { statusType = statusType, handle = handle })
	end)

	DataService.DataChanged:Connect(function(player: Player, section: string)
		record(player, "Data", section, { section = section })
	end)

	ActionService.ActionAccepted:Connect(function(player: Player, actionName: string)
		record(player, "Action", `OK {actionName}`, { actionName = actionName })
	end)

	ActionService.ActionDenied:Connect(function(player: Player, actionName: string, reason: string)
		record(player, "Action", `DENY {actionName} ({reason})`, { actionName = actionName, reason = reason })
	end)

	SettingsService.BindingChanged:Connect(function(player: Player, actionName: string, device: string, keyName: string)
		record(
			player,
			"Bind",
			`{actionName} {device}={keyName}`,
			{ actionName = actionName, device = device, keyName = keyName }
		)
	end)

	SettingsService.CameraSettingChanged:Connect(function(player: Player, key: string, value: boolean)
		record(player, "Camera", `{key}={tostring(value)}`, { key = key, value = value })
	end)

	ProgressionService.LevelUp:Connect(function(player: Player, newLevel: number)
		record(player, "Level", tostring(newLevel), { newLevel = newLevel })
	end)

	StatService.StatChanged:Connect(function(player: Player, statName: string, newValue: number)
		record(player, "Stat", `{statName}={newValue}`, { statName = statName, newValue = newValue })
	end)

	ItemService.ItemUsed:Connect(function(player: Player, itemId: string)
		record(player, "Item", `use {itemId}`, { itemId = itemId })
	end)

	CombatService.MoveStarted:Connect(function(combatant, moveId: string)
		record(combatant.player, "Combat", `started {moveId}`, { moveId = moveId })
	end)

	CombatService.MovePhaseChanged:Connect(function(combatant, moveId: string, phase: string)
		record(combatant.player, "Combat", `{moveId} {phase}`, { moveId = moveId, phase = phase })
	end)

	CombatService.MoveEnded:Connect(function(combatant, moveId: string, reason: string)
		record(combatant.player, "Combat", `ended {moveId} ({reason})`, { moveId = moveId, reason = reason })
	end)

	CombatService.HitDetected:Connect(function(combatant, moveId: string, targets: { any })
		local targetId = targets[1] and targets[1].id or nil
		record(
			combatant.player,
			"Hitbox",
			`hit {moveId}`,
			{ moveId = moveId, targetCount = #targets, targetId = targetId }
		)
	end)

	HitboxService.HitboxStarted:Connect(function(attacker, profile: any)
		record(attacker.player, "Hitbox", `start {profile.shape}`, { shape = profile.shape })
	end)

	HitboxService.HitboxEnded:Connect(function(attacker, profile: any)
		record(attacker.player, "Hitbox", `end {profile.shape}`, { shape = profile.shape })
	end)

	HitboxService.TargetEntered:Connect(function(attacker, target: any, _part: BasePart)
		record(attacker.player, "Hitbox", `target {target.id}`, { targetId = target.id })
	end)

	CooldownService.CooldownEnded:Connect(function(id: string, key: string)
		local combatant = CombatantService:Get(id)
		record(combatant and combatant.player, "Cooldown", `ended {key}`, { key = key })
	end)

	ResourceService.ResourceChanged:Connect(
		function(combatant, resourceType: string, old: number, new: number, max: number, reason: string)
			record(
				combatant.player,
				"Resource",
				`{resourceType} {old}->{new}`,
				{ resourceType = resourceType, old = old, new = new, max = max, reason = reason }
			)
		end
	)

	ResourceService.ResourceDepleted:Connect(function(combatant, resourceType: string)
		record(combatant.player, "Resource", `{resourceType} depleted`, { resourceType = resourceType })
	end)

	HealthService.HealthChanged:Connect(function(combatant, current: number, max: number)
		record(combatant.player, "Health", `{current}/{max}`, { current = current, max = max })
	end)

	HealthService.PostureChanged:Connect(function(combatant, posture: number, maxPosture: number)
		record(combatant.player, "Posture", `{posture}/{maxPosture}`, { posture = posture, maxPosture = maxPosture })
	end)

	AnimationService.TrackPlayed:Connect(function(combatant, key: string, _track: AnimationTrack)
		record(combatant.player, "Animation", `played {key}`, { key = key })
	end)
end

return AuditService
