--!strict

local Log = {}

local RunService = game:GetService("RunService")

local _LEVELS = {
	Trace = 1,
	Debug = 2,
	Info = 3,
	Warn = 4,
	Error = 5,
}

local _LEVEL_NAMES: { [number]: string } = {
	"Trace",
	"Debug",
	"Info",
	"Warn",
	"Error",
}

Log.Levels = _LEVELS

local _DEFAULT = if RunService:IsStudio() then _LEVELS.Debug else _LEVELS.Warn
local _minLevel: number = _DEFAULT

local _print: (...any) -> () = print
local _warn: (...any) -> () = warn

Log._print = _print
Log._warn = _warn

local function toDisplayValue(v: any, depth: number): string
	local t = typeof(v)
	if t == "string" then
		return v
	end
	if t == "number" or t == "boolean" or t == "nil" or t == "EnumItem" then
		return tostring(v)
	end
	if t == "table" then
		if depth >= 2 then
			return tostring(v)
		end

		local keys: { string } = {}
		for k in pairs(v :: { [any]: any }) do
			if typeof(k) == "string" then
				table.insert(keys, k)
			else
				table.insert(keys, tostring(k))
			end
		end
		table.sort(keys)

		local maxEntries = 8
		local parts: { string } = {}
		for i, k in ipairs(keys) do
			if i > maxEntries then
				table.insert(parts, "...")
				break
			end
			local raw = (v :: { [any]: any })[k]
			table.insert(parts, `{k}={toDisplayValue(raw, depth + 1)}`)
		end
		return "{" .. table.concat(parts, ", ") .. "}"
	end
	return tostring(v)
end

local function formatContext(context: { [string]: any }): string
	local keys: { string } = {}
	for k in pairs(context) do
		if typeof(k) == "string" then
			table.insert(keys, k)
		else
			table.insert(keys, tostring(k))
		end
	end
	table.sort(keys)

	local parts: { string } = {}
	for _, k in ipairs(keys) do
		local raw = context[k]
		table.insert(parts, `{k}={toDisplayValue(raw, 0)}`)
	end

	return " { " .. table.concat(parts, ", ") .. " }"
end

function Log.SetMinLevel(level: number)
	_minLevel = level
end

function Log.GetMinLevel(): number
	return _minLevel
end

function Log.IsEnabled(level: number): boolean
	return level >= _minLevel
end

function Log.Write(level: number, tag: string, message: string, context: { [string]: any }?)
	if level < _minLevel then
		return
	end

	local name = _LEVEL_NAMES[level] or tostring(level)
	local line = `[{name}][{tag}] {message}`
	if context then
		line ..= formatContext(context)
	end

	if level >= _LEVELS.Warn then
		Log._warn(line)
	else
		Log._print(line)
	end
end

function Log.Trace(tag: string, message: string, context: { [string]: any }?)
	Log.Write(_LEVELS.Trace, tag, message, context)
end

function Log.Debug(tag: string, message: string, context: { [string]: any }?)
	Log.Write(_LEVELS.Debug, tag, message, context)
end

function Log.Info(tag: string, message: string, context: { [string]: any }?)
	Log.Write(_LEVELS.Info, tag, message, context)
end

function Log.Warn(tag: string, message: string, context: { [string]: any }?)
	Log.Write(_LEVELS.Warn, tag, message, context)
end

function Log.Error(tag: string, message: string, context: { [string]: any }?)
	Log.Write(_LEVELS.Error, tag, message, context)
end

return Log
