--!strict

local MovementService = {}
MovementService.Name = "MovementService"
MovementService.Dependencies =
	{ "PlayerService", "CharacterService", "StateService", "StatService", "CombatantService", "TimeService" }
MovementService.LifecycleListeners = { "PlayerReady", "CharacterSpawned", "PlayerLeaving" }

local Trove = require(game.ReplicatedStorage.Packages.Trove)
local Signal = require(game.ReplicatedStorage.Packages.Signal)
local MovementDefs = require(game.ReplicatedStorage.Shared.Movement.MovementDefs)
local CombatantModule = require(game.ReplicatedStorage.Shared.Combat.Combatant)
local Loader = require(game.ReplicatedStorage.Shared.Framework.Loader)
local Log = require(game.ReplicatedStorage.Shared.Framework.Log)

type Combatant = CombatantModule.Combatant

type MovementRecord = {
	combatant: Combatant,
	modifiers: { blocks: boolean, blocksJump: boolean?, speedMultiplier: number, jumpMultiplier: number },
	statMultipliers: { Speed: number, Jump: number },
	trove: any,
	lastEffective: number,
}

type MovementEffect = {
	id: string,
	ownerId: string,
	gen: number,
	direction: Vector3,
	speed: number,
	startTime: number,
	duration: number,
	priority: number,
}

local _records: { [string]: MovementRecord } = {}
local _effects: { [string]: MovementEffect } = {}
local _ownerEffects: { [string]: { [string]: boolean } } = {}
local _ownerTokens: { [string]: number } = {}

MovementService.ImpulseApplied = Signal.new()
MovementService.KnockbackApplied = Signal.new()
MovementService.Teleported = Signal.new()

local DEFAULT_MODIFIERS = { blocks = false, blocksJump = false, speedMultiplier = 1, jumpMultiplier = 1 }

local PlayerService: any
local StateService: any
local StatService: any
local CombatantService: any
local TimeService: any

local function isFiniteNumber(v: number): boolean
	return v == v and math.abs(v) ~= math.huge
end

local function isFiniteCFrame(cf: CFrame): boolean
	for _, v in ipairs({ cf:GetComponents() }) do
		if not isFiniteNumber(v) then
			return false
		end
	end
	return true
end

-- Canonical registered combatant only — never manufacture an interchangeable
-- identity object (Combatant.fromPlayer) where identity matters.
local function getPlayerCombatant(player: Player): Combatant?
	return CombatantService:GetByPlayer(player)
end

local function ensureRecord(combatant: Combatant): MovementRecord
	local record = _records[combatant.id]
	if not record then
		local statMultipliers = if combatant.player
			then StatService:GetDerivedMovementMultipliers(combatant.player)
			else { Speed = 1, Jump = 1 }
		record = {
			combatant = combatant,
			modifiers = table.clone(DEFAULT_MODIFIERS),
			statMultipliers = statMultipliers,
			trove = Trove.new(),
			lastEffective = 0,
		}
		_records[combatant.id] = record
	else
		record.combatant = combatant
	end
	return record
end

local function cancelOwnerEffects(ownerId: string)
	local ownerEffects = _ownerEffects[ownerId]
	if not ownerEffects then
		return
	end
	for id in pairs(ownerEffects) do
		_effects[id] = nil
	end
	_ownerEffects[ownerId] = nil
	_ownerTokens[ownerId] = nil
end

local function applyOwnerVelocity(effect: MovementEffect)
	local record = _records[effect.ownerId]
	if not record then
		return
	end
	local combatant = record.combatant
	if not combatant or not combatant.root then
		return
	end
	local root = combatant.root
	local target = effect.direction * effect.speed
	local velocity = root.AssemblyLinearVelocity
	root.AssemblyLinearVelocity = Vector3.new(target.X, velocity.Y, target.Z)
end

local function onHeartbeat(_scaledDt: number, _rawDt: number)
	-- Real clock: the applied velocity is real, so effect lifetimes must not scale.
	local now = TimeService:GetUnscaled()
	local toRemove: { string } = {}

	for id, effect in pairs(_effects) do
		local token = _ownerTokens[effect.ownerId]
		if token ~= effect.gen or now >= effect.startTime + effect.duration then
			table.insert(toRemove, id)
		end
	end

	for _, id in ipairs(toRemove) do
		local effect = _effects[id]
		_effects[id] = nil
		if effect and _ownerEffects[effect.ownerId] then
			_ownerEffects[effect.ownerId][id] = nil
		end
	end

	local activeByOwner: { [string]: MovementEffect } = {}
	for _, effect in pairs(_effects) do
		local ownerId = effect.ownerId
		local current = activeByOwner[ownerId]
		if not current or effect.priority > current.priority then
			activeByOwner[ownerId] = effect
		end
	end

	for _, effect in pairs(activeByOwner) do
		applyOwnerVelocity(effect)
	end
end

function MovementService:_mirrorAttributes(
	combatant: Combatant,
	effective: number,
	modifiers: any,
	statMultipliers: { Speed: number, Jump: number }
)
	local combinedSpeed = if modifiers.blocks then 0 else modifiers.speedMultiplier * statMultipliers.Speed

	local character = combatant.model
	if not character then
		return
	end
	character:SetAttribute("BaseMoveSpeed", MovementDefs.BaseMoveSpeed)
	character:SetAttribute("EffectiveMoveSpeed", effective)
	character:SetAttribute("MoveSpeedMultiplier", combinedSpeed)
	character:SetAttribute("JumpMultiplier", modifiers.jumpMultiplier * statMultipliers.Jump)
end

-- A multiplier is valid only when finite and non-negative; anything else
-- (NaN, inf, a corrupted status magnitude) falls back to neutral so derived
-- humanoid values can never become NaN or negative.
local function sanitizeMultiplier(value: number): number
	if not isFiniteNumber(value) or value < 0 then
		return 1
	end
	return value
end

function MovementService:Recalculate(combatant: Combatant)
	local record = _records[combatant.id]
	if not record then
		return
	end

	local humanoid = combatant.humanoid
	if not humanoid then
		return
	end

	local statMultipliers = record.statMultipliers
	local modifiers = record.modifiers

	local speedStatMult = sanitizeMultiplier(statMultipliers.Speed)
	local jumpStatMult = sanitizeMultiplier(statMultipliers.Jump)
	local speedMult = sanitizeMultiplier(modifiers.speedMultiplier)
	local jumpMult = sanitizeMultiplier(modifiers.jumpMultiplier)
	if
		speedStatMult ~= statMultipliers.Speed
		or jumpStatMult ~= statMultipliers.Jump
		or speedMult ~= modifiers.speedMultiplier
		or jumpMult ~= modifiers.jumpMultiplier
	then
		Log.Warn("MovementService", "sanitized non-finite/negative movement multiplier", {
			combatant = combatant.id,
			speed = modifiers.speedMultiplier,
			jump = modifiers.jumpMultiplier,
			statSpeed = statMultipliers.Speed,
			statJump = statMultipliers.Jump,
		})
	end

	local effectiveSpeed = if modifiers.blocks then 0 else MovementDefs.BaseMoveSpeed * speedMult * speedStatMult
	effectiveSpeed = math.clamp(effectiveSpeed, 0, MovementDefs.MaxEffectiveMoveSpeed)

	local effectiveJump = if modifiers.blocks or modifiers.blocksJump
		then 0
		else MovementDefs.BaseJumpHeight * jumpMult * jumpStatMult
	effectiveJump = math.clamp(effectiveJump, 0, MovementDefs.MaxEffectiveJumpHeight)

	local effectivePower = if modifiers.blocks or modifiers.blocksJump
		then 0
		else MovementDefs.BaseJumpPower * jumpMult * jumpStatMult
	effectivePower = math.clamp(effectivePower, 0, MovementDefs.MaxEffectiveJumpPower)

	humanoid.WalkSpeed = effectiveSpeed
	humanoid.JumpHeight = effectiveJump
	humanoid.JumpPower = effectivePower
	humanoid.MaxSlopeAngle = MovementDefs.BaseMaxSlopeAngle

	record.lastEffective = effectiveSpeed
	self:_mirrorAttributes(combatant, effectiveSpeed, modifiers, statMultipliers)
	Log.Debug("MovementService", "Recalculate", {
		combatant = combatant.id,
		speed = effectiveSpeed,
		jump = effectiveJump,
		blocks = modifiers.blocks,
		speedMultiplier = modifiers.speedMultiplier,
		jumpMultiplier = modifiers.jumpMultiplier,
	})
end

function MovementService:OnInit()
	TimeService = Loader.GetService("TimeService") :: any
	StateService = Loader.GetService("StateService") :: any
	StatService = Loader.GetService("StatService") :: any
	CombatantService = Loader.GetService("CombatantService") :: any
	PlayerService = Loader.GetService("PlayerService") :: any

	local function onPlayerReady(player: Player)
		-- No character exists at Ready yet; the record is created on
		-- CharacterSpawned once the canonical combatant is registered.
		local combatant = CombatantService:GetByPlayer(player)
		if combatant then
			ensureRecord(combatant)
			self:Recalculate(combatant)
		end
	end

	local function onCharacterSpawned(player: Player, _character: Model)
		local combatant = CombatantService:GetByPlayer(player)
		if not combatant then
			return
		end
		ensureRecord(combatant)
		self:Recalculate(combatant)
	end

	local function onMovementModifiersChanged(combatant: Combatant, modifiers: any)
		if not combatant then
			return
		end
		local record = ensureRecord(combatant)
		record.modifiers = modifiers
		self:Recalculate(combatant)
	end

	local function onDerivedStatsChanged(player: Player)
		local combatant = CombatantService:GetByPlayer(player)
		if not combatant then
			return
		end
		local record = _records[combatant.id]
		if not record then
			return
		end
		record.statMultipliers = StatService:GetDerivedMovementMultipliers(player)
		self:Recalculate(combatant)
	end

	local function onPlayerLeaving(player: Player)
		-- CombatantService's own PlayerLeaving listener may already have
		-- deregistered, so resolve by canonical id rather than GetByPlayer.
		local ownerId = CombatantService:GetPlayerCombatantId(player)
		cancelOwnerEffects(ownerId)
		local record = _records[ownerId]
		if record and record.trove then
			record.trove:Clean()
		end
		_records[ownerId] = nil
	end

	local function onCombatantDied(combatant: Combatant, _source: string?)
		cancelOwnerEffects(combatant.id)
	end

	local function onCombatantRemoved(combatant: Combatant)
		cancelOwnerEffects(combatant.id)
		local record = _records[combatant.id]
		if record and record.trove then
			record.trove:Clean()
		end
		_records[combatant.id] = nil
	end

	Loader.ConnectLifecycle("PlayerReady", onPlayerReady)
	Loader.ConnectLifecycle("CharacterSpawned", onCharacterSpawned)
	Loader.ConnectLifecycle("PlayerLeaving", onPlayerLeaving)
	StateService.MovementModifiersChanged:Connect(onMovementModifiersChanged)
	StatService.DerivedStatsChanged:Connect(onDerivedStatsChanged)
	CombatantService.CombatantDied:Connect(onCombatantDied)
	CombatantService.CombatantRemoved:Connect(onCombatantRemoved)
end

function MovementService:OnStart()
	TimeService.Heartbeat:Connect(onHeartbeat)

	for _, player in ipairs(PlayerService:GetReadyPlayers()) do
		local combatant = CombatantService:GetByPlayer(player)
		if combatant then
			ensureRecord(combatant)
			self:Recalculate(combatant)
		end
	end
end

function MovementService:GetCurrentMode(player: Player): string?
	local combatant = getPlayerCombatant(player)
	local character = combatant and combatant.model or nil
	if not character then
		return nil
	end

	local humanoid = character:FindFirstChildOfClass("Humanoid")
	if humanoid then
		return "Humanoid"
	end

	return nil
end

function MovementService:GetBaseSpeed(): number
	return MovementDefs.BaseMoveSpeed
end

function MovementService:GetEffectiveSpeed(player: Player): number
	local combatant = getPlayerCombatant(player)
	local record = combatant and _records[combatant.id] or nil
	return record and record.lastEffective or 0
end

function MovementService:GetActiveModifiers(
	player: Player
): { blocks: boolean, speedMultiplier: number, jumpMultiplier: number }
	local combatant = getPlayerCombatant(player)
	local record = combatant and _records[combatant.id] or nil
	if not record then
		return table.clone(DEFAULT_MODIFIERS)
	end
	return table.clone(record.modifiers)
end

function MovementService:GetCurrentHorizontalVelocity(player: Player): number
	local combatant = getPlayerCombatant(player)
	local character = combatant and combatant.model or nil
	if not character or not combatant then
		return 0
	end

	local root = combatant.root
	if not root then
		return 0
	end

	local velocity = root.AssemblyLinearVelocity
	return Vector3.new(velocity.X, 0, velocity.Z).Magnitude
end

function MovementService:GetExpectedMaxVelocity(player: Player): number
	return self:GetEffectiveSpeed(player)
end

-- The only authorized teleport entry on the server (invariant 2). Moves the
-- whole model assembly and announces the reposition so
-- MovementValidationService can rebase its displacement history — an
-- authorized teleport must never score as anomaly. `opts.zeroHorizontalVelocity`
-- additionally clears root X/Z velocity; used by corrective teleports so a
-- flagged character cannot carry flagged momentum into the corrected position.
function MovementService:Teleport(
	combatant: Combatant,
	cframe: CFrame,
	reason: string?,
	opts: { zeroHorizontalVelocity: boolean? }?
): boolean
	local root = combatant and combatant.root or nil
	local model = combatant and combatant.model or nil
	if not root or not model then
		return false
	end
	if typeof(cframe) ~= "CFrame" or not isFiniteCFrame(cframe) then
		return false
	end

	model:PivotTo(cframe)
	if opts and opts.zeroHorizontalVelocity then
		local v = root.AssemblyLinearVelocity
		root.AssemblyLinearVelocity = Vector3.new(0, v.Y, 0)
	end
	Log.Debug("MovementService", "Teleport", { combatant = combatant.id, reason = reason or "unspecified" })
	self.Teleported:Fire(combatant, reason)
	return true
end

function MovementService:ApplyImpulse(
	combatant: Combatant,
	direction: Vector3,
	speed: number,
	duration: number
): string?
	local root = combatant.root
	if not root then
		return nil
	end
	if typeof(direction) ~= "Vector3" then
		return nil
	end
	if not isFiniteNumber(direction.X) or not isFiniteNumber(direction.Y) or not isFiniteNumber(direction.Z) then
		return nil
	end
	if direction.Magnitude <= 1e-4 then
		return nil
	end
	if not isFiniteNumber(speed) or not isFiniteNumber(duration) then
		return nil
	end
	if speed <= 0 or duration <= 0 then
		return nil
	end

	direction = direction.Unit

	local ownerId = combatant.id
	local token = (_ownerTokens[ownerId] or 0) + 1
	_ownerTokens[ownerId] = token

	local id = `Movement:{ownerId}:{token}`
	local effect: MovementEffect = {
		id = id,
		ownerId = ownerId,
		gen = token,
		direction = direction,
		speed = speed,
		startTime = TimeService:GetUnscaled(),
		duration = duration,
		priority = 1,
	}

	_effects[id] = effect
	if not _ownerEffects[ownerId] then
		_ownerEffects[ownerId] = {}
	end
	_ownerEffects[ownerId][id] = true
	Log.Debug(
		"MovementService",
		"ApplyImpulse",
		{ combatant = ownerId, direction = tostring(direction), speed = speed, duration = duration }
	)

	self.ImpulseApplied:Fire(combatant, speed, duration)
	return id
end

function MovementService:GetActiveEffectCount(ownerId: string): number
	local ownerEffects = _ownerEffects[ownerId]
	if not ownerEffects then
		return 0
	end
	local count = 0
	for _ in pairs(ownerEffects) do
		count += 1
	end
	return count
end

function MovementService:CancelImpulse(effectId: string): boolean
	local effect = _effects[effectId]
	if not effect then
		return false
	end
	_effects[effectId] = nil
	if _ownerEffects[effect.ownerId] then
		_ownerEffects[effect.ownerId][effectId] = nil
	end
	return true
end

function MovementService:ApplyKnockback(combatant: Combatant, velocity: Vector3)
	local root = combatant.root
	if not root then
		return
	end
	if typeof(velocity) ~= "Vector3" then
		return
	end
	if not isFiniteNumber(velocity.X) or not isFiniteNumber(velocity.Y) or not isFiniteNumber(velocity.Z) then
		return
	end
	root.AssemblyLinearVelocity = velocity
	self.KnockbackApplied:Fire(combatant, velocity)
end

function MovementService:ApplyPhysicalImpulse(combatant: Combatant, impulse: Vector3)
	local root = combatant.root
	if not root then
		return
	end
	if typeof(impulse) ~= "Vector3" then
		return
	end
	if not isFiniteNumber(impulse.X) or not isFiniteNumber(impulse.Y) or not isFiniteNumber(impulse.Z) then
		return
	end
	if impulse.Magnitude <= 1e-4 then
		return
	end

	local mass = root.AssemblyMass
	if mass > 0 then
		root:ApplyImpulse(impulse * mass)
	end
	self.KnockbackApplied:Fire(combatant, impulse)
end

return MovementService
