--!strict

--[[
	Collision group definitions and the default collision matrix.

	Projectile groups are intentionally non-collidable with PlayerCharacter and
	NPCCharacter. Future physical projectiles must use spatial queries / hitbox
	services for hit detection and must not rely on Touched events against
	characters.

	The matrix is currently defined in code. A future Studio-configurable asset
	(e.g., a ModuleScript or NumberValue configuration under ServerStorage) is
	planned so designers can tune the matrix without editing this file.
--]]

local CollisionDefs = {}

local GROUPS: { string } = {
	"Default",
	"PlayerCharacter",
	"NPCCharacter",
	"Ragdoll",
	"Projectile",
	"Hitbox",
	"WorldGeometry",
	"NoCollision",
}

local COMBATANT_GROUPS: { [string]: string } = {
	player = "PlayerCharacter",
	npc = "NPCCharacter",
	summon = "NPCCharacter",
	dummy = "NPCCharacter",
}

local function buildMatrix(): { [string]: { [string]: boolean } }
	local matrix: { [string]: { [string]: boolean } } = {}
	for _, a in ipairs(GROUPS) do
		matrix[a] = {}
		for _, b in ipairs(GROUPS) do
			matrix[a][b] = true
		end
	end

	local function set(a: string, b: string, value: boolean)
		matrix[a][b] = value
		matrix[b][a] = value
	end

	set("PlayerCharacter", "PlayerCharacter", false)
	set("PlayerCharacter", "NPCCharacter", true)
	set("NPCCharacter", "NPCCharacter", false)

	set("Ragdoll", "Ragdoll", false)
	set("Ragdoll", "PlayerCharacter", false)
	set("Ragdoll", "NPCCharacter", false)

	set("Projectile", "Projectile", false)
	set("Projectile", "PlayerCharacter", false)
	set("Projectile", "NPCCharacter", false)

	for _, group in ipairs(GROUPS) do
		if group ~= "Hitbox" then
			set("Hitbox", group, false)
		end
		if group ~= "NoCollision" then
			set("NoCollision", group, false)
		end
	end

	set("Hitbox", "Hitbox", false)
	set("NoCollision", "NoCollision", false)

	return matrix
end

local DEFAULT_MATRIX = buildMatrix()

local GROUP_SET: { [string]: boolean } = {}
for _, name in ipairs(GROUPS) do
	GROUP_SET[name] = true
end

local function deepFreeze(value: any): any
	if typeof(value) == "table" then
		for k, v in pairs(value) do
			value[k] = deepFreeze(v)
		end
		table.freeze(value)
	end
	return value
end

CollisionDefs.GROUPS = deepFreeze(table.clone(GROUPS)) :: { string }
CollisionDefs.DEFAULT_MATRIX = deepFreeze(DEFAULT_MATRIX) :: { [string]: { [string]: boolean } }
CollisionDefs.COMBATANT_GROUPS = deepFreeze(COMBATANT_GROUPS) :: { [string]: string }

function CollisionDefs.IsGroup(name: string): boolean
	return GROUP_SET[name] == true
end

function CollisionDefs.GetGroupForCombatant(kind: string): string
	return COMBATANT_GROUPS[kind] or "Default"
end

return table.freeze(CollisionDefs)
