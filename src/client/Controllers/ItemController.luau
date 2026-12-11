--!strict

local ItemController = {}
ItemController.Name = "ItemController"
ItemController.Dependencies = { "DataController", "OperationController" }

local Loader = require(game.ReplicatedStorage.Shared.Framework.Loader)
local Signal = require(game.ReplicatedStorage.Packages.Signal)
local ItemDefs = require(game.ReplicatedStorage.Shared.Items.ItemDefs)

-- (opId: number, accepted: boolean, reason: string?) — the authoritative
-- server verdict for a request UseItem returned "sent" for.
ItemController.UseResolved = Signal.new()

-- Returns ("sent", opId) once the request is tracked and on the wire,
-- ("denied", nil, reason) for local validation failures. "sent" is not an
-- outcome — the server verdict arrives on UseResolved.
function ItemController:UseItem(itemId: string): (string, number?, string?)
	if not ItemDefs.IsItem(itemId) then
		return "denied", nil, "unknownItem"
	end
	if ItemDefs.Items[itemId].Type ~= "Consumable" then
		return "denied", nil, "notUsable"
	end

	local DataController = Loader.GetService("DataController") :: any
	local inventory = DataController:Get("Inventory")
	if not inventory then
		return "denied", nil, "notLoaded"
	end
	if not inventory.Items or (inventory.Items[itemId] or 0) <= 0 then
		return "denied", nil, "notOwned"
	end

	local OperationController = Loader.GetService("OperationController") :: any
	local opId, sendErr = OperationController:Send("UseItem", itemId)
	if not opId then
		return "denied", nil, sendErr
	end
	return "sent", opId
end

function ItemController:GetInventory(): { [string]: number }?
	local DataController = Loader.GetService("DataController") :: any
	local inventory = DataController:Get("Inventory")
	if not inventory then
		return nil
	end
	return inventory.Items
end

function ItemController:OnInit()
	local OperationController = Loader.GetService("OperationController") :: any
	OperationController.Resolved:Connect(function(opId: number, op: string, accepted: boolean, reason: string?)
		if op == "UseItem" then
			ItemController.UseResolved:Fire(opId, accepted, reason)
		end
	end)
end

return ItemController
