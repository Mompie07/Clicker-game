--!strict

local DebugService = {}
DebugService.Name = "DebugService"
DebugService.Dependencies = {
	"DataService",
	"StateService",
	"CharacterService",
	"AuditService",
	"SettingsService",
	"ProgressionService",
	"StatService",
	"ItemService",
	"CooldownService",
	"ResourceService",
	"AnimationService",
	"RagdollService",
}
DebugService.LifecycleListeners = { "PlayerReady", "PlayerLeaving" }

local StatusEffects = require(game.ReplicatedStorage.Shared.State.StatusEffects)
local Loader = require(game.ReplicatedStorage.Shared.Framework.Loader)
local Log = require(game.ReplicatedStorage.Shared.Framework.Log)
local Trove = require(game.ReplicatedStorage.Packages.Trove)
local MoveRegistry = require(game.ReplicatedStorage.Shared.Combat.MoveRegistry)

local Workspace = game:GetService("Workspace")

local _playerTroves: { [Player]: any } = {}
local _debugHandles: { [Player]: { [number]: boolean } } = {}

local function renderHitboxDebug(attacker: any, profile: any, targets: { any })
	local CollisionService = Loader.GetService("CollisionService") :: any
	local root = attacker.root
	if not root then
		return
	end

	local worldCFrame = root.CFrame * profile.offset
	local debugModel = Instance.new("Model")
	debugModel.Name = "DebugHitbox"

	local function makePart(): Part
		local part = Instance.new("Part")
		part.Anchored = true
		part.CanCollide = false
		part.CanQuery = false
		part.Transparency = 0.7
		part.Color = Color3.new(0.2, 0.8, 1)
		part.Material = Enum.Material.Neon
		part.Parent = debugModel
		CollisionService:ApplyPart(part, "NoCollision")
		return part
	end

	if profile.shape == "Box" or profile.shape == "Sweep" then
		local part = makePart()
		part.Size = profile.size
		part.CFrame = worldCFrame
	elseif profile.shape == "Sphere" then
		local part = makePart()
		part.Shape = Enum.PartType.Ball
		part.Size = Vector3.one * (2 * profile.radius)
		part.CFrame = worldCFrame
	elseif profile.shape == "Cylinder" then
		local part = makePart()
		part.Shape = Enum.PartType.Cylinder
		part.Size = Vector3.new(2 * profile.radius, profile.height, 2 * profile.radius)
		part.CFrame = worldCFrame
	end

	for _, target in ipairs(targets) do
		local troot = target.root
		if troot then
			local marker = Instance.new("Part")
			marker.Shape = Enum.PartType.Ball
			marker.Size = Vector3.one * 0.5
			marker.Color = Color3.new(0, 1, 0)
			marker.Anchored = true
			marker.CanCollide = false
			marker.CanQuery = false
			marker.CFrame = CFrame.new(troot.Position)
			marker.Parent = debugModel
			CollisionService:ApplyPart(marker, "NoCollision")
		end
	end

	debugModel.Parent = Workspace

	task.delay(2, function()
		if debugModel and debugModel.Parent then
			debugModel:Destroy()
		end
	end)
end

local function numberArg(value: string?): number?
	if not value then
		return nil
	end
	return tonumber(value)
end

local function integerArg(value: string?): number?
	local n = numberArg(value)
	if not n then
		return nil
	end
	if n % 1 ~= 0 then
		return nil
	end
	return n
end

local function onChatted(player: Player, message: string)
	if message:sub(1, 1) ~= "/" then
		return
	end
	local raw = message:sub(2)
	local parts = string.split(raw, " ")
	local command = parts[1]
	if not command then
		return
	end

	local DataService = Loader.GetService("DataService") :: any
	local StateService = Loader.GetService("StateService") :: any
	local AuditService = Loader.GetService("AuditService") :: any
	local SettingsService = Loader.GetService("SettingsService") :: any
	local ProgressionService = Loader.GetService("ProgressionService") :: any
	local StatService = Loader.GetService("StatService") :: any
	local ItemService = Loader.GetService("ItemService") :: any
	local CooldownService = Loader.GetService("CooldownService") :: any
	local CombatantService = Loader.GetService("CombatantService") :: any
	local HitboxService = Loader.GetService("HitboxService") :: any
	local ResourceService = Loader.GetService("ResourceService") :: any
	local AnimationService = Loader.GetService("AnimationService") :: any
	local RagdollService = Loader.GetService("RagdollService") :: any

	-- table.pack: pcall of a () -> () body returns a single value under strict
	-- typing; the packed form still captures the error on failure.
	local res = table.pack(pcall(function()
		if command == "state" then
			local to = parts[2]
			if to then
				StateService:TryTransition(player, to)
			end
		elseif command == "stun" then
			local duration = numberArg(parts[2]) or 5
			local handle = StateService:ApplyStatus(player, "Stunned", { duration = duration, source = "Debug" })
			_debugHandles[player][handle] = true
		elseif command == "slow" then
			local mult = numberArg(parts[2]) or 0.5
			local duration = numberArg(parts[3]) or 5
			local handle =
				StateService:ApplyStatus(player, "Slowed", { duration = duration, magnitude = mult, source = "Debug" })
			_debugHandles[player][handle] = true
		elseif command == "root" then
			local duration = numberArg(parts[2]) or 5
			local handle = StateService:ApplyStatus(player, "Rooted", { duration = duration, source = "Debug" })
			_debugHandles[player][handle] = true
		elseif command == "unstatus" then
			for handle in pairs(_debugHandles[player] or {}) do
				StateService:RemoveStatus(handle)
			end
			_debugHandles[player] = {}
		elseif command == "addyen" then
			local amount = integerArg(parts[2]) or 0
			DataService:Update(player, "Currency", function(currency: any)
				currency.Yen += amount
			end)
		elseif command == "data" then
			local section = parts[2] or "Currency"
			local value = DataService:Get(player, section)
			Log.Info("Debug", `{player.Name} {section}:`, value)
		elseif command == "statuses" then
			Log.Info("Debug", `{player.Name} action: {StateService:GetActionState(player)}`)
			for statusName in pairs(StatusEffects) do
				if StateService:HasStatus(player, statusName) then
					Log.Info("Debug", `{player.Name} status: {statusName}`)
				end
			end
		elseif command == "audit" then
			local count = numberArg(parts[2]) or 20
			local now = os.clock()
			local log = AuditService:GetLog(player)
			local start = math.max(1, #log - count + 1)
			for i = start, #log do
				local entry = log[i]
				Log.Info(
					"Debug",
					`[Audit] {player.Name} {string.format("%.2f", now - entry.t)}s {entry.category}: {entry.detail}`,
					entry.payload
				)
			end
		elseif command == "bind" then
			local action = parts[2]
			local device = parts[3]
			local key = parts[4]
			if action and device and key then
				local success, reason = SettingsService:SetBinding(player, action, device, key)
				Log.Info("Debug", `{player.Name} bind {action} {device}={key}: {success and "ok" or reason}`)
			end
		elseif command == "controls" then
			local value = DataService:Get(player, "Settings")
			Log.Info("Debug", `{player.Name} controls:`, value.Controls)
		elseif command == "addxp" then
			local amount = integerArg(parts[2]) or 0
			if amount > 0 then
				ProgressionService:AddXP(player, amount)
				Log.Info("Debug", `{player.Name} added {amount} XP`)
			end
		elseif command == "level" then
			local level = ProgressionService:GetLevel(player)
			local xp = ProgressionService:GetXP(player)
			local need = ProgressionService:XPForNextLevel(player)
			Log.Info("Debug", `{player.Name} L{level} XP {xp} (need {need} for next)`)
		elseif command == "allocate" then
			local stat = parts[2]
			if stat then
				local success, reason = StatService:AllocatePoint(player, stat)
				Log.Info("Debug", `{player.Name} allocate {stat}: {success and "ok" or reason}`)
			end
		elseif command == "stats" then
			local allocated = StatService:GetAllocatedPoints(player)
			local unspent = StatService:GetUnspentPoints(player)
			Log.Info("Debug", `{player.Name} stats (unspent={unspent}):`, allocated)
		elseif command == "additem" then
			local itemId = parts[2]
			local count = integerArg(parts[3]) or 1
			if itemId then
				local success, reason = ItemService:AddItem(player, itemId, count)
				Log.Info("Debug", `{player.Name} additem {itemId} x{count}: {success and "ok" or reason}`)
			end
		elseif command == "removeitem" then
			local itemId = parts[2]
			local count = integerArg(parts[3]) or 1
			if itemId then
				local success, reason = ItemService:RemoveItem(player, itemId, count)
				Log.Info("Debug", `{player.Name} removeitem {itemId} x{count}: {success and "ok" or reason}`)
			end
		elseif command == "useitem" then
			local itemId = parts[2]
			if itemId then
				local success, reason = ItemService:UseItem(player, itemId)
				Log.Info("Debug", `{player.Name} useitem {itemId}: {success and "ok" or reason}`)
			end
		elseif command == "inv" then
			Log.Info("Debug", `{player.Name} inventory:`, ItemService:GetInventory(player))
		elseif command == "canequip" then
			local itemId = parts[2]
			if itemId then
				local success, reason = ItemService:CanEquip(player, itemId)
				Log.Info("Debug", `{player.Name} canequip {itemId}: {success and "ok" or reason}`)
			end
		elseif command == "cd" then
			local key = parts[2]
			local seconds = numberArg(parts[3]) or 3
			if key then
				local combatant = CombatantService:GetByPlayer(player)
				if combatant then
					CooldownService:Start(combatant, key, seconds)
					Log.Info("Debug", `{player.Name} cooldown {key} {seconds}s`)
				end
			end
		elseif command == "cds" then
			Log.Info("Debug", `{player.Name} active cooldowns are not iterable from this command`)
		elseif command == "resources" then
			local combatant = CombatantService:GetByPlayer(player)
			if combatant then
				Log.Info("Debug", `{player.Name} resources:`, ResourceService:GetSnapshot(combatant))
			else
				Log.Info("Debug", `{player.Name} has no combatant`)
			end
		elseif command == "spend" then
			local resourceType = parts[2]
			local amount = numberArg(parts[3])
			local combatant = CombatantService:GetByPlayer(player)
			if resourceType and amount and combatant then
				local success, reason = ResourceService:TrySpend(combatant, resourceType, amount, "Debug")
				Log.Info("Debug", `{player.Name} spend {resourceType} {amount}: {success and "ok" or reason}`)
			end
		elseif command == "restore" then
			local resourceType = parts[2]
			local amount = numberArg(parts[3])
			local combatant = CombatantService:GetByPlayer(player)
			if resourceType and amount and combatant then
				local restoreOk, restoreResult = pcall(function()
					return ResourceService:Restore(combatant, resourceType, amount, "Debug")
				end)
				Log.Info(
					"Debug",
					`{player.Name} restore {resourceType} {amount}: {restoreOk and `new={restoreResult}` or restoreResult}`
				)
			end
		elseif command == "setresource" then
			local resourceType = parts[2]
			local amount = numberArg(parts[3])
			local combatant = CombatantService:GetByPlayer(player)
			if resourceType and amount and combatant then
				local setOk, setErr = pcall(function()
					ResourceService:Set(combatant, resourceType, amount, "Debug")
				end)
				Log.Info("Debug", `{player.Name} setresource {resourceType} {amount}: {setOk and "ok" or setErr}`)
			end
		elseif command == "resetresources" then
			local combatant = CombatantService:GetByPlayer(player)
			if combatant then
				ResourceService:Reset(combatant)
				Log.Info("Debug", `{player.Name} resources reset`)
			end
		elseif command == "hitbox" then
			local moveId = parts[2]
			if not moveId then
				Log.Info("Debug", "usage: /hitbox <moveId>")
				return
			end

			local def = MoveRegistry.Get(moveId)
			if not def then
				Log.Info("Debug", `unknown move {moveId}`)
				return
			end

			local attacker = CombatantService:GetByPlayer(player)
			if not attacker or not attacker.root then
				Log.Info("Debug", "no combatant")
				return
			end

			local targets = HitboxService:DetectTargets(attacker, def.hitboxProfile)
			Log.Info("Debug", `{moveId} hit {#targets} target(s)`)
			for _, t in ipairs(targets) do
				Log.Info("Debug", `  - {t.id}`)
			end
			renderHitboxDebug(attacker, def.hitboxProfile, targets)
		elseif command == "anim" then
			local key = parts[2]
			if not key then
				Log.Info("Debug", "usage: /anim <key> [speed]")
				return
			end

			local combatant = CombatantService:GetByPlayer(player)
			if not combatant then
				Log.Info("Debug", "no combatant")
				return
			end

			local speed = numberArg(parts[3])
			local overrides = if speed then { speed = speed } else nil
			local track = AnimationService:Play(combatant, key, overrides)
			if track then
				Log.Info("Debug", `{player.Name} playing {key}`)
			else
				Log.Info("Debug", `{player.Name} failed to play {key}`)
			end
		elseif command == "stopanim" then
			local key = parts[2]
			local combatant = CombatantService:GetByPlayer(player)
			if not combatant then
				Log.Info("Debug", "no combatant")
				return
			end

			if key then
				AnimationService:Stop(combatant, key)
				Log.Info("Debug", `{player.Name} stopped {key}`)
			else
				AnimationService:StopAll(combatant)
				Log.Info("Debug", `{player.Name} stopped all animations`)
			end
		elseif command == "ragdoll" then
			local duration = numberArg(parts[2]) or 2
			local tier = (parts[3] :: any) or "Regular"
			if tier ~= "Regular" and tier ~= "True" and tier ~= "Partial" then
				tier = "Regular"
			end
			local combatant = CombatantService:GetByPlayer(player)
			if combatant then
				RagdollService:Request(combatant, {
					ragdollType = tier :: any,
					duration = duration,
					source = "debug",
				})
				Log.Info("Debug", `{player.Name} ragdoll {tier} {duration}s`)
			end
		elseif command == "unragdoll" then
			local combatant = CombatantService:GetByPlayer(player)
			if combatant then
				RagdollService:ForceEnd(combatant, "debug", true)
				Log.Info("Debug", `{player.Name} unragdoll`)
			end
		elseif command == "launch" then
			local x = numberArg(parts[2]) or 0
			local y = numberArg(parts[3]) or 20
			local z = numberArg(parts[4]) or 0
			local combatant = CombatantService:GetByPlayer(player)
			if combatant then
				RagdollService:Request(combatant, {
					ragdollType = "Regular",
					duration = 2,
					force = { mode = "Velocity", vector = Vector3.new(x, y, z) },
					source = "debug",
				})
				Log.Info("Debug", `{player.Name} launch {x},{y},{z}`)
			end
		elseif command == "test" then
			local TestService = Loader.GetService("TestService") :: any
			local suite = parts[2]
			local suites: { string }?
			if suite == nil or suite == "all" then
				suites = nil
			elseif suite == "shared" or suite == "server" or suite == "client" then
				suites = { suite :: string }
			else
				Log.Info("Debug", "usage: /test [all|shared|server|client]")
				return
			end
			local status = TestService:RequestRun(suites, player)
			Log.Info("Debug", `test run {status} (suite={suite or "all"}); results print when finished`)
		elseif command == "mvs" then
			local MVS = Loader.GetService("MovementValidationService") :: any
			local PlayerServiceRef = Loader.GetService("PlayerService") :: any
			local MovementServiceRef = Loader.GetService("MovementService") :: any
			local combatant = CombatantService:GetByPlayer(player)
			Log.Info(
				"Debug",
				`mvs ready={PlayerServiceRef:IsReady(player)} combatant={combatant ~= nil} gen={if combatant
					then combatant.generation
					else -1} root={combatant ~= nil and combatant.root ~= nil} alive={combatant ~= nil and CombatantService:IsAlive(
					combatant
				)}`
			)
			Log.Info("Debug", "mvs diagnostics", MVS:GetDiagnostics())
			if combatant then
				Log.Info("Debug", "mvs trusted", MVS:GetLastTrusted(combatant))
				Log.Info(
					"Debug",
					`mvs score={MVS:GetAnomalyScore(combatant)} exempt={MVS:GetExemptionSpeed(combatant)} expected={MovementServiceRef:GetExpectedMaxVelocity(
						player
					)}`
				)
				Log.Info("Debug", "mvs lastEval", MVS:GetLastEval(combatant))
				local charRoot = player.Character and player.Character:FindFirstChild("HumanoidRootPart")
				local combatantRoot = combatant.root
				local function rootPos(root: Instance?): string
					return if root and root:IsA("BasePart") then tostring(root.Position) else "nil"
				end
				Log.Info(
					"Debug",
					`mvs combatantRoot={rootPos(combatantRoot)} charRoot={rootPos(charRoot)} same={combatantRoot ~= nil and combatantRoot == charRoot} rootParent={combatantRoot and tostring(
						combatantRoot.Parent
					)}`
				)
				for _, event in ipairs(MVS:GetEvalEvents(combatant)) do
					Log.Info("Debug", "mvs evalEvent", event)
				end
			end
		elseif command == "loglevel" then
			local levelName = parts[2]
			local level = Log.Levels[levelName]
			if level then
				Log.SetMinLevel(level)
				Log.Info("Debug", `log level set to {levelName}`)
			else
				Log.Info("Debug", "usage: /loglevel <Trace|Debug|Info|Warn|Error>")
			end
		end
	end))
	local ok, err = res[1], res[2]
	if not ok then
		Log.Warn("Debug", `command "{command}" failed for {player.Name}: {err}`)
	end
end

local function wirePlayer(player: Player)
	if _playerTroves[player] then
		return
	end
	_playerTroves[player] = Trove.new()
	_debugHandles[player] = {}
	_playerTroves[player]:Connect(player.Chatted, function(message: string)
		onChatted(player, message)
	end)
end

local function onPlayerLeaving(player: Player)
	_debugHandles[player] = nil
	local trove = _playerTroves[player]
	if trove then
		trove:Clean()
		_playerTroves[player] = nil
	end
end

function DebugService:OnInit()
	local RunService = game:GetService("RunService")
	if not RunService:IsStudio() then
		return
	end

	Loader.ConnectLifecycle("PlayerReady", wirePlayer)
	Loader.ConnectLifecycle("PlayerLeaving", onPlayerLeaving)
end

function DebugService:OnStart()
	local RunService = game:GetService("RunService")
	if not RunService:IsStudio() then
		return
	end

	local PlayerService = Loader.GetService("PlayerService") :: any
	for _, player in ipairs(game:GetService("Players"):GetPlayers()) do
		if PlayerService:IsReady(player) then
			wirePlayer(player)
		end
	end
end

return DebugService
