--!strict

--[[
	Test seam for DataService persistence specs: an in-memory adapter exposing
	the exact ProfileStore surface DataService uses — StartSessionAsync(key,
	{Cancel}) plus the profile protocol (Data, IsActive, EndSession,
	AddUserId, OnSessionEnd, OnLastSave). Never touches DataStoreService.

	Specs install it via DataService:SetTestHooks({ sessionStore = store, ... })
	and drive failures through the knobs below. Not a spec module — no ".spec"
	suffix, so TestEZ never collects it.
]]

local FakeProfileStore = {}

local function deepCopy(t: any): any
	if typeof(t) ~= "table" then
		return t
	end
	local c = {}
	for k, v in pairs(t) do
		c[k] = deepCopy(v)
	end
	return c
end

local function newSignal(): any
	local handlers: { any } = {}
	local signal: any
	signal = {
		Connect = function(_self: any, fn: (...any) -> ())
			local entry = { fn = fn, connected = true }
			table.insert(handlers, entry)
			return {
				Disconnect = function()
					entry.connected = false
				end,
			}
		end,
		-- Trove requires table signals to expose both Connect and Once.
		Once = function(_self: any, fn: (...any) -> ())
			local conn: any
			conn = signal:Connect(function(...: any)
				conn:Disconnect()
				fn(...)
			end)
			return conn
		end,
		Fire = function(_self: any, ...: any)
			for _, entry in ipairs(handlers) do
				if entry.connected then
					entry.fn(...)
				end
			end
		end,
	}
	return signal
end

local function newProfile(store: any, key: string): any
	local active = true
	local profile: any = {
		Data = deepCopy(store.savedData),
		Key = key,
		OnSessionEnd = newSignal(),
		OnLastSave = newSignal(),
	}
	profile.IsActive = function(): boolean
		return active
	end
	profile.EndSession = function()
		if not active then
			return
		end
		active = false
		store.endCalls += 1
		-- EndSession persists the CURRENT profile.Data — a save, not a
		-- rollback. lastSavedData lets specs prove a failed load left the
		-- original stored bytes intact.
		store.lastSavedData = deepCopy(profile.Data)
		store.activeSessions[key] = nil
		if store.autoFireOnEnd then
			profile.OnSessionEnd:Fire()
		end
	end
	profile.AddUserId = function(_self: any, userId: number)
		table.insert(store.userIds, userId)
	end
	return profile
end

function FakeProfileStore.new(savedData: any): any
	local store: any = {
		Name = "FakeProfileStore",
		-- The bytes the "DataStore" holds; each acquire serves a deep copy.
		savedData = savedData,
		-- "ok" | "nil" | "error" | "waitCancel" (yields until params.Cancel()).
		acquireMode = "ok",
		-- Mirror ProfileStore: EndSession ends the session, so OnSessionEnd
		-- fires. Specs set this false to control stale-callback timing by hand.
		autoFireOnEnd = true,
		waitDeadlineSeconds = 10,
		startCalls = 0,
		endCalls = 0,
		userIds = {} :: { number },
		lastSavedData = nil :: any,
		activeSessions = {} :: { [string]: any },
		createdProfiles = {} :: { any },
	}

	store.StartSessionAsync = function(self: any, profileKey: string, params: any): any
		self.startCalls += 1
		if self.acquireMode == "error" then
			error("FakeProfileStore: injected acquire failure")
		end
		if self.acquireMode == "nil" then
			return nil
		end
		if self.acquireMode == "waitCancel" then
			local deadline = os.clock() + self.waitDeadlineSeconds
			while os.clock() < deadline do
				if params ~= nil and params.Cancel ~= nil and params.Cancel() then
					return nil
				end
				task.wait(0.05)
			end
			return nil
		end
		-- Mirror the real store's same-session duplicate-key guard.
		if self.activeSessions[profileKey] ~= nil then
			error(`FakeProfileStore: profile {profileKey} already loaded in this session`)
		end
		local profile = newProfile(self, profileKey)
		self.activeSessions[profileKey] = profile
		table.insert(self.createdProfiles, profile)
		return profile
	end

	return store
end

-- Duck-typed player. DataService only touches Name, UserId,
-- IsDescendantOf(game), and Kick(message); Kick is recorded instead of really
-- disconnecting so specs can assert on it. CharacterService additionally
-- touches Character, CharacterAdded, and LoadCharacter — the fake exposes a
-- controllable spawn path: spawnFactory produces the model handed to
-- CharacterAdded (default: a valid rig via CreateHumanoidModelFromDescription),
-- and loadCharacterMode "none"/"error" drives the failure paths.
function FakeProfileStore.makePlayer(name: string, userId: number): any
	local player: any = {
		Name = name,
		UserId = userId,
		_alive = true,
		kicked = nil :: string?,
		Character = nil :: Model?,
		CharacterAdded = newSignal(),
		CharacterRemoving = newSignal(),
		Chatted = newSignal(),
		loadCharacterCalls = 0,
		loadCharacterMode = "spawn" :: string, -- "spawn" | "none" | "error"
		spawnFactory = nil :: (() -> Model?)?,
	}
	player.IsDescendantOf = function(self: any, _ancestor: any): boolean
		return self._alive
	end
	player.Kick = function(self: any, message: string?)
		self.kicked = message or "kicked"
	end
	player.LoadCharacter = function(self: any)
		self.loadCharacterCalls += 1
		if self.loadCharacterMode == "error" then
			error("FakePlayer: injected LoadCharacter failure")
		end
		if self.loadCharacterMode == "none" then
			return
		end
		local model = if self.spawnFactory
			then self.spawnFactory()
			else game:GetService("Players")
				:CreateHumanoidModelFromDescription(Instance.new("HumanoidDescription"), Enum.HumanoidRigType.R6)
		if model then
			model.Parent = game:GetService("Workspace")
			self.Character = model
			self.CharacterAdded:Fire(model)
		end
	end
	player.LoadCharacterAsync = player.LoadCharacter
	return player
end

return FakeProfileStore
