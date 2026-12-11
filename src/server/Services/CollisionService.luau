--!strict

local CollisionService = {}
CollisionService.Name = "CollisionService"
CollisionService.Dependencies = { "CombatantService" }

local Signal = require(game.ReplicatedStorage.Packages.Signal)
local Trove = require(game.ReplicatedStorage.Packages.Trove)
local Loader = require(game.ReplicatedStorage.Shared.Framework.Loader)
local Log = require(game.ReplicatedStorage.Shared.Framework.Log)
local CollisionDefs = require(game.ReplicatedStorage.Shared.Physics.CollisionDefs)
local CombatantModule = require(game.ReplicatedStorage.Shared.Combat.Combatant)

export type Combatant = CombatantModule.Combatant

type CollisionTroveMap = { [string]: any }
type RegisteredGroupMap = { [string]: boolean }
type ModelTroveMap = { [Model]: any }
type ModelOwnerMap = { [Model]: { [any]: boolean } }
type TokenStack = { { token: number, group: string } }
type TokenIndexMap = { [Model]: { [number]: number } }
type OverrideStack = { { group: string, token: number } }

local _combatantTroves: CollisionTroveMap = {}
local _combatantModels: { [string]: Model } = {}
local _registeredGroups: RegisteredGroupMap = {}
local _modelTroves: ModelTroveMap = {}
local _modelOwners: ModelOwnerMap = {}
local _modelBaseStack: { [Model]: TokenStack } = {}
local _modelBaseIndex: TokenIndexMap = {}
local _modelOverrides: { [Model]: OverrideStack } = {}
-- Explicit per-part ownership claimed via the public ApplyPart API. The world
-- classifier may never overwrite a claimed part, and a tracked model's group
-- governs the part only while it remains inside that model.
local _explicitParts: { [BasePart]: string } = {}
local _explicitPartConns: { [BasePart]: RBXScriptConnection } = {}
local _nextBaseToken = 0
local _nextTempToken = 0
local _physicsService: any

CollisionService.OverrideRevoked = Signal.new()

local function registerGroups()
	for _, name in ipairs(CollisionDefs.GROUPS) do
		if name == "Default" then
			_registeredGroups[name] = true
			continue
		end

		if _physicsService:IsCollisionGroupRegistered(name) then
			_registeredGroups[name] = true
		else
			local ok, err = pcall(function()
				_physicsService:RegisterCollisionGroup(name)
			end)

			if ok then
				_registeredGroups[name] = true
			else
				Log.Warn("CollisionService", "failed to register group", { name = name, err = err })
			end
		end
	end
end

local function applyMatrix()
	local groups = CollisionDefs.GROUPS
	for i = 1, #groups do
		for j = i, #groups do
			local a = groups[i]
			local b = groups[j]
			_physicsService:CollisionGroupSetCollidable(a, b, CollisionDefs.DEFAULT_MATRIX[a][b])
		end
	end
end

local function findTrackedModelAncestor(part: BasePart): Model?
	local current = part.Parent
	while current and current ~= game.Workspace and current ~= game do
		if current:IsA("Model") and _modelTroves[current :: Model] then
			return current :: Model
		end
		current = current.Parent
	end
	return nil
end

-- Internal write path: applies an already-validated group without recording
-- explicit ownership. Model tracking, world classification, and disconnect
-- resets all write through this so they never manufacture part claims.
local function setPartGroup(part: BasePart, groupName: string)
	part.CollisionGroup = groupName
end

local function releasePartClaim(part: BasePart)
	_explicitParts[part] = nil
	local conn = _explicitPartConns[part]
	if conn then
		_explicitPartConns[part] = nil
		conn:Disconnect()
	end
end

local function claimPart(part: BasePart, groupName: string)
	_explicitParts[part] = groupName
	if not _explicitPartConns[part] then
		-- Bounded cleanup: the claim ends when the part leaves the DataModel
		-- (Destroy unparents too), never on reparenting within the game.
		_explicitPartConns[part] = part.AncestryChanged:Connect(function()
			if not part:IsDescendantOf(game) then
				releasePartClaim(part)
			end
		end)
	end
end

local function activeGroupForModel(model: Model): string
	local overrides = _modelOverrides[model]
	if overrides and #overrides > 0 then
		return overrides[#overrides].group
	end

	local baseStack = _modelBaseStack[model]
	if baseStack and #baseStack > 0 then
		return baseStack[#baseStack].group
	end

	return "Default"
end

-- Resolves a part's effective owner under its current ancestry: tracked model
-- wins, then an explicit claim, then default world classification. Workspace's
-- DescendantAdded does not fire for reparents between two in-world nodes, so
-- tracked models also call this (deferred) from DescendantRemoving when a part
-- exits them within the world.
local function reevaluatePart(part: BasePart)
	if not part:IsDescendantOf(game.Workspace) then
		return
	end
	local host = findTrackedModelAncestor(part)
	if host then
		setPartGroup(part, activeGroupForModel(host))
	else
		setPartGroup(part, _explicitParts[part] or "WorldGeometry")
	end
end

local function onWorkspaceDescendantAdded(child: Instance)
	if not child:IsA("BasePart") then
		return
	end
	local ok, err = pcall(function()
		reevaluatePart(child :: BasePart)
	end)
	if not ok then
		Log.Warn("CollisionService", "could not tag world geometry", { name = child.Name, err = err })
	end
end

local function applyWorldGeometry()
	for _, child in ipairs(game.Workspace:GetDescendants()) do
		if
			child:IsA("BasePart")
			and not findTrackedModelAncestor(child :: BasePart)
			and _explicitParts[child :: BasePart] == nil
		then
			local ok, err = pcall(function()
				setPartGroup(child :: BasePart, "WorldGeometry")
			end)
			if not ok then
				Log.Warn("CollisionService", "could not tag world geometry", { name = child.Name, err = err })
			end
		end
	end
end

function CollisionService:ApplyPart(part: BasePart, groupName: string)
	if not part or not part:IsA("BasePart") then
		error("CollisionService.ApplyPart expects a BasePart")
	end
	if not CollisionDefs.IsGroup(groupName) then
		error(`CollisionService.ApplyPart: "{groupName}" is not a defined collision group`)
	end
	if not _registeredGroups[groupName] then
		error(`CollisionService.ApplyPart: "{groupName}" is not registered with PhysicsService`)
	end

	claimPart(part, groupName)
	-- A tracked model wins while the part is inside it: the claim is recorded
	-- but the model's active group governs until the part leaves.
	local host = findTrackedModelAncestor(part)
	if host then
		part.CollisionGroup = self:_activeGroupForModel(host)
	else
		part.CollisionGroup = groupName
	end
end

-- Drops a part's explicit claim without rewriting its group; the next time it
-- enters Workspace it gets the default world classification unless re-applied.
function CollisionService:ReleasePart(part: BasePart)
	if not part or not part:IsA("BasePart") then
		error("CollisionService.ReleasePart expects a BasePart")
	end
	releasePartClaim(part)
end

function CollisionService:_activeGroupForModel(model: Model): string
	return activeGroupForModel(model)
end

function CollisionService:_applyActiveGroupToPart(model: Model, part: BasePart)
	-- The tracked model's active group governs while the part is inside it —
	-- even over an explicit ApplyPart claim (the claim resumes if the part
	-- leaves the model).
	setPartGroup(part, self:_activeGroupForModel(model))
end

function CollisionService:_dropModelTracking(model: Model)
	-- Bounded cleanup for a model leaving the DataModel (or being destroyed):
	-- drop the tracking tables and the DescendantAdded connection without
	-- writing to dead/unparented parts. Owner-trove cleanups that fire later
	-- find empty tables and no-op.
	local trove = _modelTroves[model]
	if trove then
		trove:Clean()
	end
	_modelTroves[model] = nil
	_modelOwners[model] = nil
	_modelBaseStack[model] = nil
	_modelBaseIndex[model] = nil
	_modelOverrides[model] = nil
end

function CollisionService:_ensureModelConnection(model: Model, ownerTrove: any)
	if not _modelTroves[model] then
		local modelTrove = Trove.new()
		_modelTroves[model] = modelTrove
		modelTrove:Connect(model.DescendantAdded, function(child: Instance)
			if child:IsA("BasePart") then
				self:_applyActiveGroupToPart(model, child :: BasePart)
			end
		end)
		modelTrove:Connect(model.DescendantRemoving, function(child: Instance)
			-- Fires for reparents out of the model even when the part stays in
			-- Workspace (where DescendantAdded never sees it). Deferred so the
			-- new ancestry is final; explicit claims resume, everything else
			-- falls back to world classification.
			if child:IsA("BasePart") then
				local part = child :: BasePart
				task.defer(function()
					reevaluatePart(part)
				end)
			end
		end)
		modelTrove:Connect(model.AncestryChanged, function()
			if not model:IsDescendantOf(game) then
				self:_dropModelTracking(model)
			end
		end)
	end

	local owners = _modelOwners[model]
	if not owners then
		owners = {}
		_modelOwners[model] = owners
	end

	if not owners[ownerTrove] then
		owners[ownerTrove] = true
		ownerTrove:Add(function()
			self:_releaseModelOwner(model, ownerTrove)
		end)
	end
end

function CollisionService:_releaseModelOwner(model: Model, ownerTrove: any)
	local owners = _modelOwners[model]
	if not owners then
		return
	end
	owners[ownerTrove] = nil
	if next(owners) == nil then
		self:_disconnectModel(model)
	end
end

function CollisionService:_disconnectModel(model: Model)
	self:_dropModelTracking(model)

	local ok, descendants = pcall(model.GetDescendants, model)
	if not ok then
		return
	end

	for _, child in ipairs(descendants :: { any }) do
		if child:IsA("BasePart") then
			-- Tracking ended: an explicit ApplyPart claim resumes immediately,
			-- everything else falls back to Default.
			setPartGroup(child :: BasePart, _explicitParts[child :: BasePart] or "Default")
		end
	end
end

function CollisionService:_removeBaseToken(model: Model, token: number)
	local indexMap = _modelBaseIndex[model]
	if not indexMap then
		return
	end
	local index = indexMap[token]
	if not index then
		return
	end
	local stack = _modelBaseStack[model]
	if not stack or not stack[index] or stack[index].token ~= token then
		return
	end

	table.remove(stack, index)
	indexMap[token] = nil
	for i = index, #stack do
		indexMap[stack[i].token] = i
	end
	if #stack == 0 then
		_modelBaseStack[model] = nil
		_modelBaseIndex[model] = nil
	end

	if not model then
		return
	end

	local ok, descendants = pcall(model.GetDescendants, model)
	if not ok then
		return
	end

	for _, child in ipairs(descendants :: { any }) do
		if child:IsA("BasePart") then
			self:_applyActiveGroupToPart(model, child :: BasePart)
		end
	end
end

function CollisionService:ApplyModel(model: Model, groupName: string, ownerTrove: any)
	if not model or not model:IsA("Model") then
		error("CollisionService.ApplyModel expects a Model")
	end
	if not CollisionDefs.IsGroup(groupName) then
		error(`CollisionService.ApplyModel: "{groupName}" is not a defined collision group`)
	end
	if not ownerTrove or typeof(ownerTrove) ~= "table" then
		error("CollisionService.ApplyModel requires an ownerTrove to manage the DescendantAdded connection")
	end

	_nextBaseToken += 1
	local token = _nextBaseToken

	local stack = _modelBaseStack[model]
	if not stack then
		stack = {}
		_modelBaseStack[model] = stack
	end

	local indexMap = _modelBaseIndex[model]
	if not indexMap then
		indexMap = {}
		_modelBaseIndex[model] = indexMap
	end

	table.insert(stack, { token = token, group = groupName })
	local index = #stack
	indexMap[token] = index

	self:_ensureModelConnection(model, ownerTrove)
	ownerTrove:Add(function()
		self:_removeBaseToken(model, token)
	end)

	for _, child in ipairs(model:GetDescendants()) do
		if child:IsA("BasePart") then
			self:_applyActiveGroupToPart(model, child :: BasePart)
		end
	end
end

function CollisionService:_removeOverrideToken(model: Model, token: number)
	local stack = _modelOverrides[model]
	if not stack then
		return
	end

	local removed = false
	local _removedGroup: string? = nil
	for i = #stack, 1, -1 do
		if stack[i].token == token then
			_removedGroup = stack[i].group
			table.remove(stack, i)
			removed = true
			break
		end
	end

	if not removed then
		return
	end

	if #stack == 0 then
		_modelOverrides[model] = nil
	end

	if not model then
		return
	end

	local ok, descendants = pcall(model.GetDescendants, model)
	if not ok then
		return
	end

	for _, child in ipairs(descendants :: { any }) do
		if child:IsA("BasePart") then
			self:_applyActiveGroupToPart(model, child :: BasePart)
		end
	end
end

function CollisionService:SetTemporaryGroup(model: Model, groupName: string, ownerTrove: any)
	if not model or not model:IsA("Model") then
		error("CollisionService.SetTemporaryGroup expects a Model")
	end
	if not CollisionDefs.IsGroup(groupName) then
		error(`CollisionService.SetTemporaryGroup: "{groupName}" is not a defined collision group`)
	end
	if not ownerTrove or typeof(ownerTrove) ~= "table" then
		error("CollisionService.SetTemporaryGroup requires an ownerTrove to manage the restore callbacks")
	end

	_nextTempToken += 1
	local token = _nextTempToken
	local stack = _modelOverrides[model]
	if not stack then
		stack = {}
		_modelOverrides[model] = stack
	end
	table.insert(stack, { group = groupName, token = token })

	for _, child in ipairs(model:GetDescendants()) do
		if child:IsA("BasePart") then
			self:_applyActiveGroupToPart(model, child :: BasePart)
		end
	end

	self:_ensureModelConnection(model, ownerTrove)
	ownerTrove:Add(function()
		self:_removeOverrideToken(model, token)
	end)
end

function CollisionService:GetGroupForCombatant(combatant: Combatant): string
	return CollisionDefs.GetGroupForCombatant(combatant.kind)
end

function CollisionService:_cleanupCombatantId(id: string)
	local model = _combatantModels[id]
	if model then
		-- _disconnectModel already resets every descendant (honoring explicit
		-- claims); no second raw write needed.
		self:_disconnectModel(model)
	end

	local trove = _combatantTroves[id]
	if trove then
		trove:Clean()
	end

	_combatantTroves[id] = nil
	_combatantModels[id] = nil
end

function CollisionService:ApplyCombatant(combatant: Combatant)
	local id = combatant.id
	if _combatantModels[id] == combatant.model then
		return
	end

	self:_cleanupCombatantId(id)

	local model = combatant.model
	if not model then
		return
	end

	local trove = Trove.new()
	_combatantTroves[id] = trove
	_combatantModels[id] = model

	self:ApplyModel(model, self:GetGroupForCombatant(combatant), trove)
end

function CollisionService:ApplyProjectile(projectile: Model, ownerTrove: any)
	self:ApplyModel(projectile, "Projectile", ownerTrove)
end

function CollisionService:ApplyRagdoll(combatant: Combatant, ownerTrove: any)
	if not combatant or not combatant.model then
		error("CollisionService.ApplyRagdoll expects a combatant with a model")
	end
	self:SetTemporaryGroup(combatant.model, "Ragdoll", ownerTrove)
end

function CollisionService:RestoreCombatant(combatant: Combatant)
	local model = combatant.model
	if not model then
		return
	end

	local overrides = _modelOverrides[model]
	if overrides then
		for _, entry in ipairs(overrides) do
			CollisionService.OverrideRevoked:Fire(model, entry.token, entry.group)
		end
	end
	_modelOverrides[model] = nil

	for _, child in ipairs(model:GetDescendants()) do
		if child:IsA("BasePart") then
			self:_applyActiveGroupToPart(model, child :: BasePart)
		end
	end
end

-- Read-only snapshot of tracking state for tests/diagnostics; fresh table,
-- no internal references.
function CollisionService:GetDiagnostics(): { [string]: number }
	local trackedModels = 0
	for _ in pairs(_modelTroves) do
		trackedModels += 1
	end
	local explicitParts = 0
	for _ in pairs(_explicitParts) do
		explicitParts += 1
	end
	local baseTokens = 0
	for _, stack in pairs(_modelBaseStack) do
		baseTokens += #stack
	end
	local overrideTokens = 0
	for _, stack in pairs(_modelOverrides) do
		overrideTokens += #stack
	end
	local combatantModels = 0
	for _ in pairs(_combatantModels) do
		combatantModels += 1
	end
	return {
		trackedModels = trackedModels,
		explicitParts = explicitParts,
		baseTokens = baseTokens,
		overrideTokens = overrideTokens,
		combatantModels = combatantModels,
	}
end

function CollisionService:OnInit()
	_physicsService = game:GetService("PhysicsService")

	registerGroups()
	applyMatrix()

	game.Workspace.DescendantAdded:Connect(onWorkspaceDescendantAdded)

	local CombatantService = Loader.GetService("CombatantService") :: any

	CombatantService.CombatantRegistered:Connect(function(combatant: Combatant)
		self:ApplyCombatant(combatant)
	end)

	CombatantService.CombatantRemoved:Connect(function(combatant: Combatant)
		self:_cleanupCombatantId(combatant.id)
	end)
end

function CollisionService:OnStart()
	applyWorldGeometry()

	local PlayerService = Loader.GetService("PlayerService") :: any
	local CombatantService = Loader.GetService("CombatantService") :: any

	for _, player in ipairs(PlayerService:GetReadyPlayers()) do
		local combatant = CombatantService:GetByPlayer(player)
		if combatant then
			self:ApplyCombatant(combatant)
		end
	end
end

return CollisionService
