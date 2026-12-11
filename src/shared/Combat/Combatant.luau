--!strict

local Combatant = {}

Combatant.MODEL_TAG = "Combatant"

export type Combatant = {
	id: string,
	kind: "player" | "npc" | "summon" | "dummy",
	player: Player?,
	model: Model?,
	root: BasePart?,
	humanoid: Humanoid?,
	faction: string,
	owner: Combatant?,
	-- Server-owned life counter (CharacterService generation). Player combatant
	-- ids collide across respawns by design — generation + object identity is
	-- what distinguishes life A from replacement life B.
	generation: number,
}

local _nextNpcId = 0

function Combatant.fromPlayer(player: Player, faction: string?, generation: number?): Combatant
	local character = player.Character
	local humanoid = if character then character:FindFirstChildOfClass("Humanoid") :: Humanoid? else nil
	local root = if character
		then (character:FindFirstChild("HumanoidRootPart") :: BasePart?) or character.PrimaryPart
		else nil

	return {
		id = "player_" .. tostring(player.UserId),
		kind = "player",
		player = player,
		model = character,
		root = root,
		humanoid = humanoid,
		faction = faction or "Player",
		owner = nil,
		generation = generation or 0,
	} :: Combatant
end

function Combatant.fromModel(
	model: Model,
	kind: "npc" | "summon" | "dummy",
	faction: string,
	owner: Combatant?
): Combatant
	local humanoid = model:FindFirstChildOfClass("Humanoid") :: Humanoid?
	local root = (model:FindFirstChild("HumanoidRootPart") :: BasePart?) or model.PrimaryPart

	_nextNpcId += 1

	return {
		id = kind .. "_" .. tostring(_nextNpcId),
		kind = kind,
		player = nil,
		model = model,
		root = root,
		humanoid = humanoid,
		faction = faction,
		owner = owner,
		generation = 0,
	} :: Combatant
end

function Combatant.isAlive(combatant: Combatant): boolean
	if not combatant.humanoid then
		return false
	end
	return combatant.humanoid.Health > 0
end

function Combatant.getHealth(combatant: Combatant): number
	if not combatant.humanoid then
		return 0
	end
	return combatant.humanoid.Health
end

function Combatant.getRootPart(combatant: Combatant): BasePart?
	return combatant.root
end

function Combatant.getCharacter(combatant: Combatant): Model?
	return combatant.model
end

return Combatant
