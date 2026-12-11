--!strict

local NetDefs = require(script.Parent.Parent.Net.NetDefs)
local Log = require(script.Parent.Log)

local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")

local Net = {}

local _remotes: { [string]: RemoteEvent | RemoteFunction } = {}
local _history: { [Player]: { [string]: RingQueue } } = {}
local _init = false

export type RingQueue = {
	buffer: { number },
	capacity: number,
	head: number,
	tail: number,
	count: number,
}

local function newRingQueue(capacity: number): RingQueue
	return {
		buffer = table.create(capacity, 0),
		capacity = capacity,
		head = 1,
		tail = 0,
		count = 0,
	}
end

local function getRemote(name: string): (RemoteEvent | RemoteFunction)?
	return _remotes[name]
end

local function isOverLimit(queue: RingQueue, now: number, rate: number): boolean
	local cutoff = now - 1
	while queue.count > 0 and queue.buffer[queue.head] < cutoff do
		queue.head = queue.head % queue.capacity + 1
		queue.count -= 1
	end

	if queue.count >= rate then
		return true
	end

	queue.tail = queue.tail % queue.capacity + 1
	queue.buffer[queue.tail] = now
	queue.count += 1
	return false
end

local function checkRateLimit(player: Player, name: string, rate: number): boolean
	if rate == 0 then
		return true -- rate 0 means never allowed from client
	end

	local now = os.clock()
	local playerHistory = _history[player]
	if not playerHistory then
		playerHistory = {}
		_history[player] = playerHistory
	end

	local queue = playerHistory[name]
	if not queue then
		local capacity = math.max(1, math.ceil(rate))
		queue = newRingQueue(capacity)
		playerHistory[name] = queue
	end

	return isOverLimit(queue, now, rate)
end

function Net.ClearPlayer(player: Player)
	_history[player] = nil
end

function Net.Init()
	if _init then
		return
	end
	_init = true

	if RunService:IsServer() then
		local remotesFolder = ReplicatedStorage:FindFirstChild("Remotes")
		if remotesFolder then
			remotesFolder:Destroy()
		end
		remotesFolder = Instance.new("Folder")
		remotesFolder.Name = "Remotes"
		remotesFolder.Parent = ReplicatedStorage

		for name, def in pairs(NetDefs) do
			local remote: RemoteEvent | RemoteFunction
			if def.kind == "RemoteEvent" then
				remote = Instance.new("RemoteEvent")
			elseif def.kind == "RemoteFunction" then
				remote = Instance.new("RemoteFunction")
			else
				error(`Net.Init: unknown remote kind "{def.kind}" for {name}`)
			end
			local instance: Instance = remote
			instance.Name = name
			instance.Parent = remotesFolder
			_remotes[name] = remote
		end
	else
		local remotesFolder = ReplicatedStorage:WaitForChild("Remotes", 30)
		if not remotesFolder then
			error("Net.Init: Remotes folder did not replicate within 30 seconds")
		end
		for name in pairs(NetDefs) do
			local remote = remotesFolder:WaitForChild(name, 30)
			if not remote then
				error(`Net.Init: remote {name} did not replicate within 30 seconds`)
			end
			_remotes[name] = remote :: RemoteEvent | RemoteFunction
		end
	end
end

function Net.On(name: string, handler: (player: Player, ...any) -> ...any)
	if not RunService:IsServer() then
		error(`Net.On called on client for {name}`)
	end

	local remote = getRemote(name)
	if not remote or not remote:IsA("RemoteEvent") then
		error(`Net.On: remote {name} not found or not RemoteEvent`)
	end

	local def = NetDefs[name]
	remote.OnServerEvent:Connect(function(player: Player, ...)
		if checkRateLimit(player, name, def.rate) then
			if def.rate == 0 then
				Log.Warn("Net", "server-only remote fired by client", { player = player.Name, remote = name })
			else
				Log.Debug("Net", "remote rate limited", { player = player.Name, remote = name, rate = def.rate })
			end
			return
		end

		local ok, err = pcall(handler, player, ...)
		if not ok then
			Log.Warn("Net", "remote handler error", { player = player.Name, remote = name, err = err })
		end
	end)
end

function Net.OnInvoke(name: string, handler: (player: Player, ...any) -> ...any)
	if not RunService:IsServer() then
		error(`Net.OnInvoke called on client for {name}`)
	end

	local remote = getRemote(name)
	if not remote or not remote:IsA("RemoteFunction") then
		error(`Net.OnInvoke: remote {name} not found or not RemoteFunction`)
	end

	local def = NetDefs[name]
	remote.OnServerInvoke = function(player: Player, ...)
		if checkRateLimit(player, name, def.rate) then
			if def.rate == 0 then
				Log.Warn("Net", "server-only remote invoked by client", { player = player.Name, remote = name })
			else
				Log.Debug("Net", "remote rate limited", { player = player.Name, remote = name, rate = def.rate })
			end
			return nil
		end

		local ok, result = pcall(handler, player, ...)
		if not ok then
			Log.Warn("Net", "remote handler error", { player = player.Name, remote = name, err = result })
			return nil
		end
		return result
	end
end

function Net.FireClient(name: string, player: Player, ...)
	if not RunService:IsServer() then
		error(`Net.FireClient called on client for {name}`)
	end

	local remote = getRemote(name)
	if not remote or not remote:IsA("RemoteEvent") then
		error(`Net.FireClient: remote {name} not found or not RemoteEvent`)
	end

	-- The target must be a live Player Instance: departed players and test
	-- doubles (plain tables that may spoof IsDescendantOf) are not valid
	-- FireClient targets. Warn-and-skip keeps a bad caller bounded — the
	-- engine's "Unable to cast value to Object" would spam every call.
	local target: any = player
	if typeof(target) ~= "Instance" or not target:IsA("Player") or not target:IsDescendantOf(game) then
		Log.Warn("Net", "FireClient skipped: invalid player target", {
			remote = name,
			targetType = typeof(target),
			targetClass = if typeof(target) == "Instance" then target.ClassName else "n/a",
		})
		return
	end

	(remote :: RemoteEvent):FireClient(player, ...)
end

function Net.FireAllClients(name: string, ...)
	if not RunService:IsServer() then
		error(`Net.FireAllClients called on client for {name}`)
	end

	local remote = getRemote(name)
	if not remote or not remote:IsA("RemoteEvent") then
		error(`Net.FireAllClients: remote {name} not found or not RemoteEvent`)
	end

	(remote :: RemoteEvent):FireAllClients(...)
end

function Net.FireServer(name: string, ...)
	if RunService:IsServer() then
		error(`Net.FireServer called on server for {name}`)
	end

	local remote = getRemote(name)
	if not remote or not remote:IsA("RemoteEvent") then
		error(`Net.FireServer: remote {name} not found or not RemoteEvent`)
	end

	(remote :: RemoteEvent):FireServer(...)
end

function Net.Invoke(name: string, ...): ...any
	if RunService:IsServer() then
		error(`Net.Invoke called on server for {name}`)
	end

	local remote = getRemote(name)
	if not remote or not remote:IsA("RemoteFunction") then
		error(`Net.Invoke: remote {name} not found or not RemoteFunction`)
	end

	return (remote :: RemoteFunction):InvokeServer(...)
end

function Net.OnClientEvent(name: string, handler: (...any) -> ()): RBXScriptConnection
	if RunService:IsServer() then
		error(`Net.OnClientEvent called on server for {name}`)
	end

	local remote = getRemote(name)
	if not remote or not remote:IsA("RemoteEvent") then
		error(`Net.OnClientEvent: remote {name} not found or not RemoteEvent`)
	end

	return (remote :: RemoteEvent).OnClientEvent:Connect(handler)
end

return Net
