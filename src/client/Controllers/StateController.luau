--!strict

local StateController = {}
StateController.Name = "StateController"

local Signal = require(game.ReplicatedStorage.Packages.Signal)
local Trove = require(game.ReplicatedStorage.Packages.Trove)
local Players = game:GetService("Players")

local _localPlayer = Players.LocalPlayer
local _characterTrove: any?
local _wiredCharacter: Model?
local ATTRIBUTES = {
	"ActionState",
	"Stunned",
	"Ragdolled",
	"RagdollType",
	"Rooted",
	"Parrying",
	"Invulnerable",
	"Silenced",
	"Blockstun",
	"Guarding",
	"DashVariant",
}

StateController.LocalStateChanged = Signal.new()
StateController.LocalCharacterAdded = Signal.new()
StateController.LocalCharacterRemoving = Signal.new()
StateController.LocalCharacterDied = Signal.new()

local function onAttributeChanged(character: Model, attribute: string)
	StateController.LocalStateChanged:Fire(attribute, character:GetAttribute(attribute))
end

local function wireCharacter(character: Model?)
	if _characterTrove then
		_characterTrove:Clean()
		_characterTrove = nil
	end
	_wiredCharacter = nil
	if not _localPlayer then
		return
	end
	if not character then
		StateController.LocalCharacterRemoving:Fire()
		return
	end

	-- Attribute connections exist before LocalCharacterAdded fires so a change
	-- landing during listener dispatch is still observed.
	local trove = Trove.new()
	_characterTrove = trove
	for _, attribute in ipairs(ATTRIBUTES) do
		trove:Connect(character:GetAttributeChangedSignal(attribute), function()
			onAttributeChanged(character, attribute)
		end)
	end
	_wiredCharacter = character

	-- Humanoid may not be parented yet at CharacterAdded; wire Died through
	-- the character trove so the connection dies with the character.
	task.defer(function()
		if _characterTrove ~= trove then
			return
		end
		local humanoid = character:FindFirstChildOfClass("Humanoid") or character:WaitForChild("Humanoid", 5)
		if humanoid and humanoid:IsA("Humanoid") and _characterTrove == trove then
			trove:Connect(humanoid.Died, function()
				StateController.LocalCharacterDied:Fire()
			end)
		end
	end)

	StateController.LocalCharacterAdded:Fire(character)
	-- Consumers that connected after the values were already replicated never
	-- saw a change event; the initial sweep publishes a coherent snapshot.
	for _, attribute in ipairs(ATTRIBUTES) do
		StateController.LocalStateChanged:Fire(attribute, character:GetAttribute(attribute))
	end
end

function StateController:OnStart()
	if not _localPlayer then
		return
	end
	_localPlayer.CharacterAdded:Connect(function(character: Model)
		wireCharacter(character)
	end)
	_localPlayer.CharacterRemoving:Connect(function()
		wireCharacter(nil)
	end)
	-- Defer the initial wire past the OnStart pass: controllers that connect
	-- in their own OnStart must not miss LocalCharacterAdded for a character
	-- that already existed when this controller started.
	task.defer(function()
		if not _localPlayer then
			return
		end
		local character = _localPlayer.Character
		if character and character ~= _wiredCharacter then
			wireCharacter(character)
		end
	end)
end

function StateController:GetActionState(): string?
	local character = _localPlayer and _localPlayer.Character
	if not character then
		return nil
	end
	return character:GetAttribute("ActionState") :: string?
end

function StateController:GetActionStateOf(player: Player): string?
	local character = player.Character
	if not character then
		return nil
	end
	return character:GetAttribute("ActionState") :: string?
end

function StateController:HasStatus(statusName: string): boolean
	local character = _localPlayer and _localPlayer.Character
	if not character then
		return false
	end
	return character:GetAttribute(statusName) == true
end

return StateController
