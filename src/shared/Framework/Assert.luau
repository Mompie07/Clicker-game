--!strict

local Assert = {}

function Assert.IsTrue(cond: boolean, fmt: string, ...: any)
	if not cond then
		error(`[Assert] {string.format(fmt, ...)}`, 2)
	end
end

function Assert.IsNotNil<T>(value: T?, fmt: string, ...: any): T
	if value == nil then
		error(`[Assert] {string.format(fmt, ...)}`, 2)
	end
	return value :: T
end

function Assert.AreEqual<T>(a: T, b: T, fmt: string, ...: any)
	if a ~= b then
		error(`[Assert] {string.format(fmt, ...)}`, 2)
	end
end

function Assert.IsInstance(value: any, className: string, fmt: string, ...: any): Instance
	if typeof(value) ~= "Instance" or not value:IsA(className) then
		error(`[Assert] {string.format(fmt, ...)}`, 2)
	end
	return value
end

function Assert.Fail(fmt: string, ...: any)
	error(`[Assert] {string.format(fmt, ...)}`, 2)
end

return Assert
