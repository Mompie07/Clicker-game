--!strict

local RagdollVisualsController = {}
RagdollVisualsController.Name = "RagdollVisualsController"

local CollectionService = game:GetService("CollectionService")

local Trove = require(game.ReplicatedStorage.Packages.Trove)
local Log = require(game.ReplicatedStorage.Shared.Framework.Log)
local Combatant = require(game.ReplicatedStorage.Shared.Combat.Combatant)
local RagdollRig = require(game.ReplicatedStorage.Shared.Physics.RagdollRig)

local _tracked: { [Model]: { trove: any, ragdolled: boolean } } = {}

local function isRagdollArtifact(name: string): boolean
	return name == RagdollRig.FOLDER_NAME or string.find(name, "Ragdoll", 1, true) == 1
end

local function evaluate(model: Model)
	local record = _tracked[model]
	if not record then
		return
	end

	local ragdollType = model:GetAttribute("RagdollType")
	if type(ragdollType) == "string" and ragdollType ~= "" then
		record.ragdolled = true
		if not RagdollRig.IsPrebuilt(model) then
			-- Server prebuild hasn't replicated yet; the PREBUILT_ATTR and
			-- DescendantAdded listeners re-evaluate when it arrives. Never
			-- prebuild client-side — that would create duplicate local
			-- attachments ahead of the replicated ones.
			return
		end
		local mask = RagdollRig.DecodeMask(model:GetAttribute("RagdollJointMask"))
		local ok, err = pcall(function()
			RagdollRig.Enable(model, mask)
		end)
		if not ok then
			Log.Warn("RagdollVisualsController", "local enable failed", { model = model.Name, err = err })
		end
	elseif record.ragdolled then
		record.ragdolled = false
		local ok, err = pcall(function()
			RagdollRig.Restore(model)
		end)
		if not ok then
			Log.Warn("RagdollVisualsController", "local restore failed", { model = model.Name, err = err })
		end
	end
end

local function untrack(model: Model)
	local record = _tracked[model]
	if not record then
		return
	end
	_tracked[model] = nil
	record.trove:Clean()
	if record.ragdolled and model:IsDescendantOf(game) then
		pcall(function()
			RagdollRig.Restore(model)
		end)
	end
end

local function track(instance: Instance)
	if not instance:IsA("Model") then
		return
	end
	local model = instance :: Model
	if _tracked[model] then
		return
	end

	local record = { trove = Trove.new(), ragdolled = false }
	_tracked[model] = record

	record.trove:Connect(model:GetAttributeChangedSignal("RagdollType"), function()
		evaluate(model)
	end)
	record.trove:Connect(model:GetAttributeChangedSignal("RagdollJointMask"), function()
		evaluate(model)
	end)
	record.trove:Connect(model:GetAttributeChangedSignal(RagdollRig.PREBUILT_ATTR), function()
		evaluate(model)
	end)
	record.trove:Connect(model.AncestryChanged, function(_, parent)
		if parent == nil then
			untrack(model)
		end
	end)
	-- Ragdoll constraints are server-prebuilt and may arrive after RagdollType when
	-- a character streams in mid-ragdoll; re-evaluate when they show up.
	record.trove:Connect(model.DescendantAdded, function(descendant)
		if record.ragdolled and isRagdollArtifact(descendant.Name) then
			evaluate(model)
		end
	end)

	evaluate(model)
end

function RagdollVisualsController:OnStart()
	for _, instance in ipairs(CollectionService:GetTagged(Combatant.MODEL_TAG)) do
		track(instance)
	end
	CollectionService:GetInstanceAddedSignal(Combatant.MODEL_TAG):Connect(track)
	CollectionService:GetInstanceRemovedSignal(Combatant.MODEL_TAG):Connect(function(instance)
		if instance:IsA("Model") then
			untrack(instance :: Model)
		end
	end)
end

return RagdollVisualsController
