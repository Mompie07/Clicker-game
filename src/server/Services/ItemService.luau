--!strict

local ItemService = {}
ItemService.Name = "ItemService"
ItemService.Dependencies = { "PlayerService", "DataService", "StatService", "ProgressionService", "CombatantService" }
ItemService.LifecycleListeners = { "PlayerLeaving" }

local Signal = require(game.ReplicatedStorage.Packages.Signal)
local Loader = require(game.ReplicatedStorage.Shared.Framework.Loader)
local Log = require(game.ReplicatedStorage.Shared.Framework.Log)
local Net = require(game.ReplicatedStorage.Shared.Framework.Net)
local Guard = require(game.ReplicatedStorage.Shared.Framework.Guard)
local ItemDefs = require(game.ReplicatedStorage.Shared.Items.ItemDefs)
local ItemUseCore = require(game.ReplicatedStorage.Shared.Items.ItemUseCore)
local OperationDefs = require(game.ReplicatedStorage.Shared.Net.OperationDefs)
local OperationLedger = require(game.ReplicatedStorage.Shared.Net.OperationLedger)

ItemService.InventoryChanged = Signal.new()
ItemService.ItemUsed = Signal.new()
-- Spec observability seam: fires once per produced or replayed result.
ItemService.OperationResulted = Signal.new()

-- At-most-once execution per (player, opId) for the life of the session.
-- Bounded per player; entries die with the session on PlayerLeaving.
local OP_DEDUP_CAPACITY = 64
local _dedup = OperationLedger.newDedup(OP_DEDUP_CAPACITY)

local function sendOpResult(player: Player, result: OperationDefs.OpResult)
	Net.FireClient("OperationResult", player, result)
	ItemService.OperationResulted:Fire(player, result)
	if not result.accepted then
		Log.Debug("ItemService", "operation denied", {
			player = player.Name,
			op = result.op,
			opId = result.opId,
			reason = result.reason,
		})
	end
end

-- Use-handler contract: synchronous, non-yielding, data-only. The handler
-- runs after the item is already consumed (reserved+committed); returning
-- (false, reason) refunds the unit. A handler that yields is a contract
-- violation detected by ItemUseCore — the item is refunded, but any
-- partial side effects the handler applied before yielding are a handler
-- bug (external effects are never pretend-rollbacked).
type UseHandler = (player: Player, itemId: string) -> (boolean, string?)

-- Unfinished features are inert-deny, never fake-effect: an item is
-- consumed only when a real effect handler exists. Register handlers via
-- ItemService:RegisterUseHandler as consumable systems are built.
local USE_HANDLERS: { [string]: UseHandler } = {}

local function checkReadyAndLoaded(player: Player): (boolean, string?)
	local PlayerService = Loader.GetService("PlayerService") :: any
	if not PlayerService:IsReady(player) then
		return false, "notReady"
	end

	local DataService = Loader.GetService("DataService") :: any
	if not DataService:IsLoaded(player) then
		return false, "notLoaded"
	end

	return true, nil
end

function ItemService:AddItem(player: Player, itemId: string, count: number): (boolean, string?)
	local def = ItemDefs.Items[itemId]
	if not def then
		return false, "unknownItem"
	end

	if typeof(count) ~= "number" or count % 1 ~= 0 or count <= 0 then
		return false, "invalidCount"
	end

	local ready, reason = checkReadyAndLoaded(player)
	if not ready then
		return false, reason
	end

	local DataService = Loader.GetService("DataService") :: any
	local inventory = DataService:Get(player, "Inventory")
	local current = inventory.Items[itemId] or 0

	if current + count > def.MaxStack then
		return false, "stackFull"
	end

	DataService:Update(player, "Inventory", function(inv: any)
		inv.Items[itemId] = current + count
	end)

	local newCount = current + count
	ItemService.InventoryChanged:Fire(player, itemId, newCount)
	return true, nil
end

function ItemService:RemoveItem(player: Player, itemId: string, count: number): (boolean, string?)
	local def = ItemDefs.Items[itemId]
	if not def then
		return false, "unknownItem"
	end

	if typeof(count) ~= "number" or count % 1 ~= 0 or count <= 0 then
		return false, "invalidCount"
	end

	local ready, reason = checkReadyAndLoaded(player)
	if not ready then
		return false, reason
	end

	local DataService = Loader.GetService("DataService") :: any
	local inventory = DataService:Get(player, "Inventory")
	local current = inventory.Items[itemId] or 0

	if current < count then
		return false, "notOwned"
	end

	DataService:Update(player, "Inventory", function(inv: any)
		local remaining = current - count
		if remaining > 0 then
			inv.Items[itemId] = remaining
		else
			inv.Items[itemId] = nil
		end
	end)

	local newCount = math.max(0, current - count)
	ItemService.InventoryChanged:Fire(player, itemId, newCount)
	return true, nil
end

-- Extension point for consumable effects (server modules only). One
-- handler per itemId; the handler contract is documented on UseHandler.
function ItemService:RegisterUseHandler(itemId: string, handler: UseHandler): (boolean, string?)
	local def = ItemDefs.Items[itemId]
	if not def then
		return false, "unknownItem"
	end
	if def.Type ~= "Consumable" then
		return false, "notUsable"
	end
	if typeof(handler) ~= "function" then
		return false, "invalidHandler"
	end
	if USE_HANDLERS[itemId] ~= nil then
		return false, "alreadyRegistered"
	end
	USE_HANDLERS[itemId] = handler
	return true, nil
end

function ItemService:UnregisterUseHandler(itemId: string): boolean
	if USE_HANDLERS[itemId] == nil then
		return false
	end
	USE_HANDLERS[itemId] = nil
	return true
end

function ItemService:UseItem(player: Player, itemId: string): (boolean, string?)
	local def = ItemDefs.Items[itemId]
	if not def then
		return false, "unknownItem"
	end

	if def.Type ~= "Consumable" then
		return false, "notUsable"
	end

	local ready, reason = checkReadyAndLoaded(player)
	if not ready then
		return false, reason
	end

	local DataService = Loader.GetService("DataService") :: any
	local inventory = DataService:Get(player, "Inventory")
	if (inventory.Items[itemId] or 0) <= 0 then
		return false, "notOwned"
	end

	-- Inert-deny precedes the life gate: an item with no implementation is
	-- uniformly "noHandler" regardless of the requester's state.
	local handler = USE_HANDLERS[itemId]
	if not handler then
		return false, "noHandler"
	end

	local CombatantService = Loader.GetService("CombatantService") :: any
	local combatant = CombatantService:GetByPlayer(player)
	if combatant == nil or not CombatantService:IsAlive(combatant) then
		return false, "notAlive"
	end

	-- Consume-first ordering via ItemUseCore: the decrement reserves and
	-- commits atomically (so a concurrent or reentrant request sees the
	-- post-consume count and can never double-use the last unit), the
	-- handler applies its effect under the non-yielding contract, and a
	-- failed effect refunds the unit.
	local ok, useReason, detail = ItemUseCore.Execute({
		consume = function(): (boolean, string?)
			local applied = false
			local newCount = 0
			local consumeOk, consumeErr = pcall(function()
				DataService:Update(player, "Inventory", function(inv: any)
					local cur = inv.Items[itemId] or 0
					if cur >= 1 then
						newCount = cur - 1
						inv.Items[itemId] = if newCount > 0 then newCount else nil
						applied = true
					end
				end)
			end)
			if not consumeOk then
				Log.Error("ItemService", "UseItem consume failed", {
					player = player.Name,
					itemId = itemId,
					err = tostring(consumeErr),
				})
				return false, "internalError"
			end
			if not applied then
				return false, "notOwned"
			end
			ItemService.InventoryChanged:Fire(player, itemId, newCount)
			return true, nil
		end,
		apply = function(): (boolean, string?)
			return handler(player, itemId)
		end,
		refund = function(): (boolean, string?)
			-- Rollback of the reservation, not a grant: restore the unit
			-- unconditionally (deliberately bypasses AddItem's stack check).
			local refundCount = 0
			local refundOk, refundErr = pcall(function()
				DataService:Update(player, "Inventory", function(inv: any)
					refundCount = (inv.Items[itemId] or 0) + 1
					inv.Items[itemId] = refundCount
				end)
			end)
			if not refundOk then
				return false, tostring(refundErr)
			end
			ItemService.InventoryChanged:Fire(player, itemId, refundCount)
			return true, nil
		end,
	})

	if not ok then
		if useReason == "refundFailed" then
			Log.Error("ItemService", "UseItem refund failed — item consumed with no effect", {
				player = player.Name,
				itemId = itemId,
				detail = detail,
			})
		elseif detail ~= nil then
			Log.Warn("ItemService", "UseItem effect failed", {
				player = player.Name,
				itemId = itemId,
				reason = useReason,
				detail = detail,
			})
		end
		return false, useReason
	end

	ItemService.ItemUsed:Fire(player, itemId)
	return true, nil
end

function ItemService:GetInventory(player: Player): { [string]: number }
	local DataService = Loader.GetService("DataService") :: any
	local inventory = DataService:Get(player, "Inventory")
	return inventory.Items
end

-- Full equip authorization: the caller may equip only an item it owns that
-- is of an equippable type and whose level/stat requirements are met.
-- "Meets requirements" alone is never sufficient.
function ItemService:CanEquip(player: Player, itemId: string): (boolean, string?)
	local def = ItemDefs.Items[itemId]
	if not def then
		return false, "unknownItem"
	end

	local ready, reason = checkReadyAndLoaded(player)
	if not ready then
		return false, reason
	end

	if not ItemDefs.IsEquippable(itemId) then
		return false, "notEquippable"
	end

	local DataService = Loader.GetService("DataService") :: any
	local inventory = DataService:Get(player, "Inventory")
	if (inventory.Items[itemId] or 0) <= 0 then
		return false, "notOwned"
	end

	local ProgressionService = Loader.GetService("ProgressionService") :: any
	if def.LevelRequirement and ProgressionService:GetLevel(player) < def.LevelRequirement then
		return false, "levelTooLow"
	end

	local StatService = Loader.GetService("StatService") :: any
	if def.StatRequirements then
		local allocated = StatService:GetAllocatedPoints(player)
		for statName, points in pairs(def.StatRequirements) do
			if (allocated[statName] or 0) < points then
				return false, `stat:{statName}`
			end
		end
	end

	return true, nil
end

-- Request pipeline entry point (remote handler and specs): runs the full
-- dedup + result pipeline for one opId-bearing request. A replay of an
-- already-processed opId re-sends the recorded verdict instead of consuming
-- a second item. Returns the result and whether it was a replay.
function ItemService:HandleUseItemRequest(
	player: Player,
	opId: number,
	itemId: string
): (OperationDefs.OpResult, boolean)
	local result, replayed, execErr = _dedup:Resolve(player, opId, "UseItem", function()
		return self:UseItem(player, itemId)
	end)
	if execErr ~= nil then
		Log.Error("ItemService", "operation threw", {
			player = player.Name,
			op = "UseItem",
			opId = opId,
			err = tostring(execErr),
		})
	end
	sendOpResult(player, result)
	return result, replayed
end

function ItemService:OnInit()
	Loader.ConnectLifecycle("PlayerLeaving", function(player: Player)
		_dedup:Drop(player)
	end)

	Net.On("UseItem", function(player: Player, itemArg: any, opIdArg: any)
		local ok, itemId, opId = pcall(function()
			return Guard.String(itemArg), Guard.IntegerInRange(opIdArg, 1, OperationDefs.MaxOpId)
		end)
		if not ok then
			Log.Warn("ItemService", "invalid UseItem request", { player = player.Name, err = itemId })
			return
		end

		self:HandleUseItemRequest(player, opId, itemId)
	end)
end

return ItemService
