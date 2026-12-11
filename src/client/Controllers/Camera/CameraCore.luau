--!strict

-- CameraCore: pure camera logic used by CameraController.
--
-- This module never touches Roblox services, workspace, players, or instances.
-- Every function takes explicit inputs (now/dt, values) and returns data so the
-- logic is fully unit-testable without a live camera.
--
-- Conventions
--   * All times are REAL seconds (unscaled); callers pass os.clock()/RenderStepped dt.
--   * Yaw/pitch are radians. Rotation offsets are degrees.
--   * Camera orientation uses CFrame.fromEulerAnglesYXZ(pitch, yaw, roll):
--     planar forward = (-sin yaw, 0, -cos yaw), planar right = (cos yaw, 0, -sin yaw).
--   * MoveInput is a Vector2 in input space: X = right, Y = forward (analog 0..1).

local CameraCore = {}

export type PlanarBasis = { forward: Vector3, right: Vector3, yaw: number }

--============================================================================
-- Defaults (deep-frozen tunables)
--============================================================================

local DEFAULTS = {
	BaseFOV = 70,
	FOVBounds = { 50, 110 },
	MaxDt = 0.1,

	MaxEffects = 32,
	FOVDeltaBounds = { -20, 40 },
	OffsetMagnitudeMax = 3,
	EulerBoundsDeg = Vector3.new(15, 15, 20),
	ShakeOffsetMax = 1.5,
	ShakeEulerMaxDeg = 8,
}

local function deepFreeze(t: any)
	table.freeze(t)
	for _, v in pairs(t) do
		if typeof(v) == "table" then
			deepFreeze(v)
		end
	end
end
deepFreeze(DEFAULTS)
CameraCore.Defaults = DEFAULTS

--============================================================================
-- Math
--============================================================================

-- Derives yaw (radians) from a camera look/up pair. Near-vertical look uses the
-- up vector; degenerate cases keep lastYaw. Never produces NaN.
function CameraCore.YawFromLookVector(look: Vector3, up: Vector3, lastYaw: number): number
	local forward: Vector3
	if math.abs(look.Y) > 0.999 then
		local flat = Vector3.new(up.X, 0, up.Z)
		if flat.Magnitude < 1e-4 then
			return lastYaw
		end
		-- Looking straight down: up vector points where forward was.
		-- Looking straight up: up vector points opposite forward.
		forward = if look.Y < 0 then flat.Unit else -flat.Unit
	else
		local flat = Vector3.new(look.X, 0, look.Z)
		if flat.Magnitude < 1e-4 then
			return lastYaw
		end
		forward = flat.Unit
	end
	-- atan2(-0, -1) returns -pi; keep the seam on +pi for a stable (-pi, pi] convention.
	local yaw = math.atan2(-forward.X, -forward.Z)
	return if yaw == -math.pi then math.pi else yaw
end

-- World-space planar basis from a yaw scalar. Always unit, never degenerate.
function CameraCore.PlanarBasisFromYaw(yaw: number): PlanarBasis
	return {
		forward = Vector3.new(-math.sin(yaw), 0, -math.cos(yaw)),
		right = Vector3.new(math.cos(yaw), 0, -math.sin(yaw)),
		yaw = yaw,
	}
end

-- Resolves input-space movement intent to a world-space planar unit direction.
-- Zero input resolves to the basis forward (camera-forward policy for dashes).
-- Input magnitude is discarded; result is always unit-length on the XZ plane.
function CameraCore.ResolveMovementDirection(input: Vector2, basis: PlanarBasis): Vector3
	local world = basis.right * input.X + basis.forward * input.Y
	if world.Magnitude < 1e-4 then
		return basis.forward
	end
	return world.Unit
end

function CameraCore.Smoothstep(t: number): number
	t = math.clamp(t, 0, 1)
	return t * t * (3 - 2 * t)
end

-- Blends between two camera poses; t in [0,1] is eased with smoothstep.
function CameraCore.BlendPose(from: CFrame, to: CFrame, t: number): CFrame
	return from:Lerp(to, CameraCore.Smoothstep(t))
end

function CameraCore.ClampVectorMagnitude(v: Vector3, maxMagnitude: number): Vector3
	if v.Magnitude > maxMagnitude then
		return v.Unit * maxMagnitude
	end
	return v
end

--============================================================================
-- Effects mixer
--============================================================================

export type EffectHandle = {
	Cancel: (self: any) -> (),
	IsActive: (self: any) -> boolean,
	owner: string,
	gen: number,
}

export type EffectSpec = {
	owner: string?,
	key: string?,
	fadeIn: number?,
	hold: number?,
	fadeOut: number?,
	persistent: boolean?,
	respectsMotionScale: boolean?,
	gen: number?,
	[any]: any,
}

export type ComposedEffects = {
	fovDelta: number,
	offsetCamera: Vector3,
	offsetWorld: Vector3,
	eulerDeg: Vector3,
	shakeOffset: Vector3,
	shakeEulerDeg: Vector3,
}

type Effect = {
	id: number,
	kind: string,
	owner: string,
	key: string?,
	gen: number,
	persistent: boolean,
	respectsMotionScale: boolean,
	startTime: number,
	fadeIn: number,
	hold: number,
	fadeOut: number,
	cancelAt: number?,
	cancelWeight: number,
	inherited: number,
	inheritedBlend: number,
	-- payloads
	delta: number?,
	offset: Vector3?,
	space: string?,
	euler: Vector3?,
	amplitudePos: number?,
	amplitudeRot: number?,
	frequency: number?,
	seed: number?,
	direction: Vector3?,
	magnitude: number?,
	decay: number?,
	duration: number?,
}

export type EffectMixer = {
	_clock: () -> number,
	_effects: { Effect },
	_nextId: number,
	_onEvicted: ((Effect) -> ())?,
	AddFOV: (self: any, spec: any) -> EffectHandle,
	AddOffset: (self: any, spec: any) -> EffectHandle,
	AddRotation: (self: any, spec: any) -> EffectHandle,
	Shake: (self: any, spec: any) -> EffectHandle,
	Impulse: (self: any, spec: any) -> EffectHandle,
	Recoil: (self: any, spec: any) -> EffectHandle,
	CancelByOwner: (self: any, owner: string) -> (),
	InvalidateGeneration: (self: any, gen: number) -> (),
	Compose: (self: any, now: number, motionScale: number) -> ComposedEffects,
	Count: (self: any) -> number,
	SetOnEvicted: (self: any, fn: ((Effect) -> ())?) -> (),
}

local function envelope(effect: Effect, now: number): number
	if effect.cancelAt then
		if effect.fadeOut <= 0 then
			return 0
		end
		local t = now - effect.cancelAt
		return math.max(0, effect.cancelWeight * (1 - t / effect.fadeOut))
	end

	local t = now - effect.startTime
	local w: number
	if t < effect.fadeIn then
		w = if effect.fadeIn > 0 then t / effect.fadeIn else 1
	elseif t < effect.fadeIn + effect.hold then
		w = 1
	elseif t < effect.fadeIn + effect.hold + effect.fadeOut then
		w = if effect.fadeOut > 0 then 1 - (t - effect.fadeIn - effect.hold) / effect.fadeOut else 0
	else
		w = 0
	end

	-- Handed-over weight from a replaced same-key effect decays over
	-- inheritedBlend seconds so replacement never double-counts or jumps.
	if effect.inherited > 0 and effect.inheritedBlend > 0 and t < effect.inheritedBlend then
		w = math.max(w, effect.inherited * (1 - t / effect.inheritedBlend))
	end
	return w
end

local function shakeNoise(seed: number, frequency: number, t: number): number
	-- Deterministic layered sines, roughly normalized to [-1, 1].
	local n = 0
	for k = 1, 3 do
		n += math.sin(2 * math.pi * frequency * k * t + seed * k) / k
	end
	return n / 1.8
end

local function newEffectMixer(clock: () -> number): EffectMixer
	local mixer: any = {
		_clock = clock,
		_effects = {},
		_nextId = 0,
		_onEvicted = nil,
	}

	local function removeAt(index: number)
		table.remove(mixer._effects, index)
	end

	local function isActive(effect: Effect): boolean
		return table.find(mixer._effects, effect) ~= nil and envelope(effect, mixer._clock()) > 0
	end

	local function cancel(effect: Effect)
		if effect.cancelAt then
			return
		end
		local now = mixer._clock()
		if effect.fadeOut <= 0 then
			local index = table.find(mixer._effects, effect)
			if index then
				removeAt(index)
			end
			return
		end
		effect.cancelWeight = envelope(effect, now)
		effect.cancelAt = now
	end

	local function evictOldest()
		-- Prefer already-cancelling effects, then the oldest non-persistent.
		local bestIndex: number? = nil
		for i, e in ipairs(mixer._effects) do
			if e.persistent then
				continue
			end
			if e.cancelAt then
				bestIndex = i
				break
			end
			if not bestIndex or e.startTime < mixer._effects[bestIndex].startTime then
				bestIndex = i
			end
		end
		if bestIndex then
			local evicted = mixer._effects[bestIndex]
			removeAt(bestIndex)
			if mixer._onEvicted then
				mixer._onEvicted(evicted)
			end
		end
	end

	local function addEffect(kind: string, spec: EffectSpec, payload: { [string]: any }): EffectHandle
		local now = mixer._clock()

		-- Replacement key: retire the previous effect, hand over its weight.
		local inherited, inheritedBlend = 0, 0
		if spec.key then
			for i = #mixer._effects, 1, -1 do
				local e = mixer._effects[i]
				if e.key == spec.key then
					inherited = envelope(e, now)
					inheritedBlend = math.max(spec.fadeIn or 0, 0.1)
					removeAt(i)
				end
			end
		end

		mixer._nextId += 1
		local effect: Effect = {
			id = mixer._nextId,
			kind = kind,
			owner = spec.owner or "Unknown",
			key = spec.key,
			gen = spec.gen or 0,
			persistent = spec.persistent == true,
			respectsMotionScale = spec.respectsMotionScale ~= false,
			startTime = now,
			fadeIn = spec.fadeIn or 0,
			hold = spec.hold or 0,
			fadeOut = spec.fadeOut or 0,
			cancelAt = nil,
			cancelWeight = 0,
			inherited = inherited,
			inheritedBlend = inheritedBlend,
			delta = payload.delta,
			offset = payload.offset,
			space = payload.space,
			euler = payload.euler,
			amplitudePos = payload.amplitudePos,
			amplitudeRot = payload.amplitudeRot,
			frequency = payload.frequency,
			seed = payload.seed,
			direction = payload.direction,
			magnitude = payload.magnitude,
			decay = payload.decay,
			duration = payload.duration,
		}

		while #mixer._effects >= DEFAULTS.MaxEffects do
			evictOldest()
		end
		table.insert(mixer._effects, effect)

		local handle: any = {
			owner = effect.owner,
			gen = effect.gen,
		}
		function handle:Cancel()
			cancel(effect)
		end
		function handle:IsActive(): boolean
			return isActive(effect)
		end
		return handle :: EffectHandle
	end

	function mixer:AddFOV(spec: EffectSpec): EffectHandle
		return addEffect("FOV", spec, { delta = spec.delta or 0 })
	end

	function mixer:AddOffset(spec: EffectSpec): EffectHandle
		return addEffect("Offset", spec, {
			offset = spec.offset or Vector3.zero,
			space = spec.space or "Camera",
		})
	end

	function mixer:AddRotation(spec: EffectSpec): EffectHandle
		return addEffect("Rotation", spec, { euler = spec.euler or Vector3.zero })
	end

	function mixer:Shake(spec: EffectSpec): EffectHandle
		-- spec.duration = total shake lifetime in real seconds (linear decay);
		-- it is also the envelope hold so the effect lives for the duration.
		local s = table.clone(spec)
		if s.hold == nil then
			s.hold = spec.duration or 0.3
		end
		return addEffect("Shake", s, {
			amplitudePos = spec.amplitudePos or 0,
			amplitudeRot = spec.amplitudeRot or 0,
			frequency = spec.frequency or 15,
			seed = spec.seed or 1,
			duration = spec.duration or 0.3,
		})
	end

	function mixer:Impulse(spec: EffectSpec): EffectHandle
		-- spec.direction (unit, in `space`), magnitude studs, decay 1/s.
		-- Default lifetime is long enough for the exponential to die out.
		local s = table.clone(spec)
		if s.hold == nil then
			s.hold = math.max(2, 10 / math.max(spec.decay or 6, 0.001))
		end
		return addEffect("Impulse", s, {
			direction = spec.direction or Vector3.zero,
			space = spec.space or "Camera",
			magnitude = spec.magnitude or 0,
			decay = spec.decay or 6,
		})
	end

	function mixer:Recoil(spec: EffectSpec): EffectHandle
		local s = table.clone(spec)
		if s.hold == nil then
			s.hold = math.max(2, 10 / math.max(spec.decay or 6, 0.001))
		end
		return addEffect("Recoil", s, {
			euler = spec.euler or Vector3.zero,
			decay = spec.decay or 6,
		})
	end

	function mixer:CancelByOwner(owner: string)
		for _, e in ipairs(mixer._effects) do
			if e.owner == owner then
				cancel(e)
			end
		end
	end

	function mixer:InvalidateGeneration(gen: number)
		for i = #mixer._effects, 1, -1 do
			local e = mixer._effects[i]
			if not e.persistent and e.gen ~= gen then
				removeAt(i)
			end
		end
	end

	function mixer:Count(): number
		return #mixer._effects
	end

	function mixer:SetOnEvicted(fn: ((Effect) -> ())?)
		mixer._onEvicted = fn
	end

	function mixer:Compose(now: number, motionScale: number): ComposedEffects
		local result: ComposedEffects = {
			fovDelta = 0,
			offsetCamera = Vector3.zero,
			offsetWorld = Vector3.zero,
			eulerDeg = Vector3.zero,
			shakeOffset = Vector3.zero,
			shakeEulerDeg = Vector3.zero,
		}

		for i = #mixer._effects, 1, -1 do
			local e = mixer._effects[i]
			local w = envelope(e, now)
			if w <= 0 then
				removeAt(i)
				continue
			end
			if e.respectsMotionScale then
				w *= motionScale
			end
			local t = now - e.startTime

			if e.kind == "FOV" then
				result.fovDelta += (e.delta :: number) * w
			elseif e.kind == "Offset" then
				local v = (e.offset :: Vector3) * w
				if e.space == "World" then
					result.offsetWorld += v
				else
					result.offsetCamera += v
				end
			elseif e.kind == "Rotation" then
				result.eulerDeg += (e.euler :: Vector3) * w
			elseif e.kind == "Shake" then
				local duration = e.duration :: number
				local linearDecay = if duration > 0 then math.max(0, 1 - t / duration) else 1
				local seed = e.seed :: number
				local frequency = e.frequency :: number
				local n1 = shakeNoise(seed, frequency, t)
				local n2 = shakeNoise(seed + 17, frequency * 1.13, t)
				local n3 = shakeNoise(seed + 31, frequency * 0.87, t)
				local n4 = shakeNoise(seed + 47, frequency * 1.31, t)
				local n5 = shakeNoise(seed + 61, frequency * 0.71, t)
				result.shakeOffset += Vector3.new(n1, n2, 0) * (e.amplitudePos :: number) * linearDecay * w
				result.shakeEulerDeg += Vector3.new(n3, n4, n5 * 0.5) * (e.amplitudeRot :: number) * linearDecay * w
			elseif e.kind == "Impulse" then
				local amount = (e.magnitude :: number) * math.exp(-(e.decay :: number) * t) * w
				local v = (e.direction :: Vector3) * amount
				if e.space == "World" then
					result.offsetWorld += v
				else
					result.offsetCamera += v
				end
			elseif e.kind == "Recoil" then
				result.eulerDeg += (e.euler :: Vector3) * math.exp(-(e.decay :: number) * t) * w
			end
		end

		-- Bounds.
		result.fovDelta = math.clamp(result.fovDelta, DEFAULTS.FOVDeltaBounds[1], DEFAULTS.FOVDeltaBounds[2])
		result.offsetCamera = CameraCore.ClampVectorMagnitude(result.offsetCamera, DEFAULTS.OffsetMagnitudeMax)
		result.offsetWorld = CameraCore.ClampVectorMagnitude(result.offsetWorld, DEFAULTS.OffsetMagnitudeMax)
		local b = DEFAULTS.EulerBoundsDeg
		result.eulerDeg = Vector3.new(
			math.clamp(result.eulerDeg.X, -b.X, b.X),
			math.clamp(result.eulerDeg.Y, -b.Y, b.Y),
			math.clamp(result.eulerDeg.Z, -b.Z, b.Z)
		)
		result.shakeOffset = CameraCore.ClampVectorMagnitude(result.shakeOffset, DEFAULTS.ShakeOffsetMax)
		local sb = DEFAULTS.ShakeEulerMaxDeg
		result.shakeEulerDeg = Vector3.new(
			math.clamp(result.shakeEulerDeg.X, -sb, sb),
			math.clamp(result.shakeEulerDeg.Y, -sb, sb),
			math.clamp(result.shakeEulerDeg.Z, -sb, sb)
		)
		return result
	end

	return mixer :: EffectMixer
end

CameraCore.Effects = { new = newEffectMixer }

--============================================================================
-- Mode stack
--============================================================================

export type CameraMode = {
	name: string,
	priority: number,
	owner: string,
	pose: (dt: number, ctx: any) -> { cframe: CFrame, fov: number?, focus: Vector3? }?,
	allowLookInput: boolean,
	effectMask: { fov: boolean, offset: boolean, rotation: boolean, shake: boolean },
	blendIn: number,
	blendOut: number,
	persistent: boolean,
	onInterrupted: (() -> ())?,
}

export type ModeHandle = {
	Cancel: (self: any) -> (),
	IsActive: (self: any) -> boolean,
	mode: CameraMode,
}

export type ModeEntry = { mode: CameraMode, seq: number, cancelled: boolean }

type ModeStack = {
	_stack: { ModeEntry },
	_seq: number,
	Push: (self: any, mode: CameraMode) -> ModeHandle,
	CancelByOwner: (self: any, owner: string) -> (),
	CancelNonPersistent: (self: any) -> (),
	Winner: (self: any) -> ModeEntry?,
	Remove: (self: any, entry: ModeEntry) -> (),
	Count: (self: any) -> number,
}

local function newModeStack(): ModeStack
	local stack: any = { _stack = {}, _seq = 0 }

	local function removeEntry(entry: ModeEntry)
		entry.cancelled = true
		local index = table.find(stack._stack, entry)
		if index then
			table.remove(stack._stack, index)
		end
	end

	function stack:Push(mode: CameraMode): ModeHandle
		assert(typeof(mode.name) == "string", "CameraCore.Modes.Push: mode.name must be a string")
		assert(typeof(mode.priority) == "number", "CameraCore.Modes.Push: mode.priority must be a number")
		assert(typeof(mode.pose) == "function", "CameraCore.Modes.Push: mode.pose must be a function")

		mode.owner = mode.owner or "Unknown"
		if mode.allowLookInput == nil then
			mode.allowLookInput = true
		end
		if mode.effectMask == nil then
			mode.effectMask = { fov = true, offset = true, rotation = true, shake = true }
		end
		mode.blendIn = mode.blendIn or 0.25
		mode.blendOut = mode.blendOut or 0.3
		mode.persistent = mode.persistent == true

		stack._seq += 1
		local entry: ModeEntry = { mode = mode, seq = stack._seq, cancelled = false }
		table.insert(stack._stack, entry)

		local handle: any = { mode = mode }
		function handle.Cancel()
			removeEntry(entry)
		end
		function handle.IsActive(): boolean
			return not entry.cancelled and table.find(stack._stack, entry) ~= nil
		end
		return handle :: ModeHandle
	end

	function stack:CancelByOwner(owner: string)
		for i = #stack._stack, 1, -1 do
			if stack._stack[i].mode.owner == owner then
				removeEntry(stack._stack[i])
			end
		end
	end

	function stack:CancelNonPersistent()
		for i = #stack._stack, 1, -1 do
			if not stack._stack[i].mode.persistent then
				removeEntry(stack._stack[i])
			end
		end
	end

	-- Winner = highest priority; ties go to the most recently pushed.
	function stack:Winner(): ModeEntry?
		local best: ModeEntry? = nil
		for _, entry in ipairs(stack._stack) do
			if
				not best
				or entry.mode.priority > best.mode.priority
				or (entry.mode.priority == best.mode.priority and entry.seq > best.seq)
			then
				best = entry
			end
		end
		return best
	end

	function stack:Remove(entry: ModeEntry)
		removeEntry(entry)
	end

	function stack:Count(): number
		return #stack._stack
	end

	return stack :: ModeStack
end

CameraCore.Modes = { new = newModeStack }

return CameraCore
