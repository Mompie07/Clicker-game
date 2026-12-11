--!strict

export type AnimationDef = {
	id: string,
	priority: string,
	speed: number,
	fadeTime: number,
	loop: boolean,
	weight: number,
}

export type AnimationOverrides = {
	speed: number?,
	fadeTime: number?,
	weight: number?,
	priority: string?,
	loop: boolean?,
}

local VALID_PRIORITIES: { [string]: boolean } = {
	Idle = true,
	Movement = true,
	Action = true,
	Core = true,
}

local function makeDef(id: string, loop: boolean): AnimationDef
	return {
		id = id,
		priority = "Action",
		speed = 1,
		fadeTime = 0.1,
		loop = loop,
		weight = 1,
	}
end

local AnimationDefs = {
	Animations = {
		M1_Punch = makeDef("0", false),
		Heavy = makeDef("0", false),
		Block = makeDef("0", true),
		Dodge = makeDef("0", false),
		LongDash = makeDef("0", false),
		Parry = makeDef("0", false),
		Technique1 = makeDef("0", false),
		Technique2 = makeDef("0", false),
		Technique3 = makeDef("0", false),
		Technique4 = makeDef("0", false),
		Punch = makeDef("0", false),
	} :: { [string]: AnimationDef },
}

function AnimationDefs.Get(key: string): AnimationDef?
	return AnimationDefs.Animations[key]
end

function AnimationDefs.Validate(): string?
	for key, def in pairs(AnimationDefs.Animations) do
		if typeof(def) ~= "table" then
			return `AnimationDefs: entry "{key}" is not a table`
		end
		if typeof(def.id) ~= "string" or #def.id == 0 then
			return `AnimationDefs: "{key}.id" must be a non-empty string`
		end
		if not VALID_PRIORITIES[def.priority] then
			return `AnimationDefs: "{key}.priority" is not a valid priority`
		end
		if typeof(def.speed) ~= "number" or def.speed ~= def.speed or def.speed <= 0 then
			return `AnimationDefs: "{key}.speed" must be a positive number`
		end
		if typeof(def.fadeTime) ~= "number" or def.fadeTime < 0 then
			return `AnimationDefs: "{key}.fadeTime" must be a non-negative number`
		end
		if typeof(def.weight) ~= "number" or def.weight < 0 then
			return `AnimationDefs: "{key}.weight" must be a non-negative number`
		end
		if typeof(def.loop) ~= "boolean" then
			return `AnimationDefs: "{key}.loop" must be a boolean`
		end
	end
	return nil
end

local function deepFreeze(t: any)
	table.freeze(t)
	for _, v in pairs(t) do
		if typeof(v) == "table" then
			deepFreeze(v)
		end
	end
end

deepFreeze(AnimationDefs)

return AnimationDefs
