--!strict

local Guard = {}

function Guard.String(v: any): string
	if typeof(v) ~= "string" then
		error(`Guard.String expected string, got {typeof(v)}`)
	end
	return v
end

function Guard.Number(v: any): number
	if typeof(v) ~= "number" then
		error(`Guard.Number expected number, got {typeof(v)}`)
	end
	if v ~= v then
		error("Guard.Number rejected NaN")
	end
	if math.abs(v) == math.huge then
		error("Guard.Number rejected infinite")
	end
	return v
end

function Guard.Boolean(v: any): boolean
	if typeof(v) ~= "boolean" then
		error(`Guard.Boolean expected boolean, got {typeof(v)}`)
	end
	return v
end

function Guard.IntegerInRange(v: any, min: number, max: number): number
	local n = Guard.Number(v)
	if n % 1 ~= 0 then
		error(`Guard.IntegerInRange expected integer, got {n}`)
	end
	if n < min or n > max then
		error(`Guard.IntegerInRange {n} not in range [{min}, {max}]`)
	end
	return n
end

function Guard.EnumMember(v: any, enumTable: { [string]: any }): any
	for _, value in pairs(enumTable) do
		if v == value then
			return v
		end
	end
	error(`Guard.EnumMember value {tostring(v)} not found in enum`)
end

function Guard.Table(v: any): {}
	if typeof(v) ~= "table" then
		error(`Guard.Table expected table, got {typeof(v)}`)
	end
	return v
end

return Guard
