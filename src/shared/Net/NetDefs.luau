--!strict

export type NetDef = {
	kind: "RemoteEvent" | "RemoteFunction",
	rate: number, -- max fires per second; 0 means server-only
}

return {
	DataSync = { kind = "RemoteEvent", rate = 0 } :: NetDef,
	-- server -> client (owner only). One typed envelope (see shared/Data/DataSyncProtocol):
	--   full : { v = 2, kind = "full",  session = n, rev = n, sections = { [sectionName]: any } }
	--   patch: { v = 2, kind = "patch", session = n, rev = n, section = name, value = any }
	-- session identifies one loaded profile session; rev is per-session monotonic.
	-- Only REPLICATED_SECTIONS ever appear — Meta stays server-only.
	RequestDataSync = { kind = "RemoteEvent", rate = 1 } :: NetDef, -- client -> server; client asks for a full re-sync of REPLICATED_SECTIONS

	-- legacy ActionRequest removed; use CombatInput

	CombatInput = { kind = "RemoteEvent", rate = 20 } :: NetDef,
	-- client -> server: (req: { seq: number, action: string, phase: "Began" | "Released", direction: Vector3?, moveInput: Vector2?, gen: number? })
	-- Authoritative combat input request. Server resolves move, combo, charge, and cancel; replies via CombatInputResult.
	-- Strict field whitelist {seq, action, phase, direction, moveInput, gen}; seq is an integer in
	-- [1, 2147483647] and gen echoes the server-owned CharacterGeneration stamped on the character.
	-- Malformed or obsolete-generation requests are dropped silently with aggregated diagnostics.

	CombatInputResult = { kind = "RemoteEvent", rate = 0 } :: NetDef,
	-- server -> client (owner only): (result: { seq: number, action: string?, verdict: "Accepted" | "Denied" | "Stale" | "Buffered", reason: string?, moveId: string?, comboStage: number?, chargeDuration: number?, gen: number? })
	-- Authoritative per-request result for reconciliation. Buffered is nonterminal; a terminal
	-- verdict or BufferExpired follows. gen echoes the request's generation so stale-life
	-- results can be dropped client-side.

	DashSessionEnded = { kind = "RemoteEvent", rate = 0 } :: NetDef,
	-- server -> client (owner only): (msg: { requestSeq: number?, variant: string, reason: string })
	-- Fired by DashService:End for player combatants when a dash session ends for any
	-- reason except "completed"; the client stops the matching predicted LinearVelocity.

	CombatInputReset = { kind = "RemoteEvent", rate = 5 } :: NetDef,
	-- client -> server: ()
	-- Clears the server's input record for the caller. Intended for studio tests and debugging.
	-- Server-side gate: honored only in Studio while a TestService run is active.

	RunClientTests = { kind = "RemoteEvent", rate = 0 } :: NetDef,
	-- server -> client (one player): (msg: { token: number })
	-- TestService asks the target client to run its spec suite; the client replies via ClientTestResults.

	ClientTestResults = { kind = "RemoteEvent", rate = 1 } :: NetDef,
	-- client -> server: (msg: { token: number, successCount: number, failureCount: number, skippedCount: number })
	-- Client test-runner result for a RunClientTests token. Server handler is Studio-gated.

	SetControlBinding = { kind = "RemoteEvent", rate = 5 } :: NetDef,
	-- client -> server: (actionName: string, device: "kbm"|"pad", keyName: string, opId: number)
	-- Server replies via OperationResult.

	SetCameraSetting = { kind = "RemoteEvent", rate = 5 } :: NetDef,
	-- client -> server: (key: string, value: boolean, opId: number). Whitelisted Settings.Camera keys only.
	-- Server replies via OperationResult.

	AllocateStatPoint = { kind = "RemoteEvent", rate = 5 } :: NetDef,
	-- client -> server: (statName: string, opId: number). Spend 1 unspent stat point.
	-- Server replies via OperationResult; the Stats section also re-syncs via DataSync.

	UseItem = { kind = "RemoteEvent", rate = 5 } :: NetDef,
	-- client -> server: (itemId: string, opId: number). Use a consumable.
	-- Server replies via OperationResult; the Inventory section also re-syncs via DataSync.

	OperationResult = { kind = "RemoteEvent", rate = 0 } :: NetDef,
	-- server -> client (owner only): (result: { opId: number, op: string, accepted: boolean, reason: string?, replayed: boolean? })
	-- Authoritative verdict for one opId-bearing request (see shared/Net/OperationDefs).
	-- A retry of an already-processed opId replays the recorded result (replayed = true)
	-- instead of executing twice.

	ResourceSync = { kind = "RemoteEvent", rate = 0 } :: NetDef,
	-- server -> client (owner only): (payload: { gen: number?, resources: ResourceSnapshot }).
	-- gen is the combatant's server-owned CharacterGeneration; the client drops
	-- snapshots older than its current generation (see shared/Resources/ResourceSyncProtocol).
} :: { [string]: NetDef }
