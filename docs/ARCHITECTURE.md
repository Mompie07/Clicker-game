# JJK RPG — Foundational Architecture

This document defines the foundational architecture for a large, long-term JJK-inspired Roblox RPG. It is the authoritative reference for all implementation work. The companion document `docs/SWE_SPEC.md` contains the step-by-step implementation specification for the coding agent (SWE 1.7).

**Read this entire document before writing any code. The invariants in Section 17 (mirrored in `AGENTS.md`) must never be violated.**

---

## 1. Overview & Goals

We are building the skeleton of a large RPG: player data, player state, the server/client framework, networking, and lifecycle management. We are NOT building gameplay yet. Combat, abilities, domains, quests, etc. will be built later *on top of* this foundation without rewriting it.

Design priorities, in order:
1. **Data safety** — player progression must never be lost or corrupted.
2. **Server authority** — clients are assumed hostile; nothing gameplay-relevant trusts the client.
3. **Strict boundaries** — systems interact only through declared public APIs and signals. No system reaches into another system's internals.
4. **Extensibility** — new systems plug in via documented extension points; adding a system never requires editing the core framework.
5. **Simplicity** — the implementation agent is less capable than the architect. Prefer boring, explicit, debuggable patterns over clever ones.

## 2. Locked-In Decisions

| Decision | Choice | Rationale |
|---|---|---|
| Workflow | Rojo + `.luau` files in this repo | Version control, agent-friendly, already set up |
| Framework | Custom Service/Controller framework | Knit is unmaintained; ECS is overkill and a poor fit for the implementation agent |
| Packages | Wally for utilities; vendor ProfileStore | Battle-tested primitives; ProfileStore vendored for determinism |
| Persistence | ProfileStore (by loleris / MadStudio) | Session locking, auto-save, corruption protection, industry standard |
| Typing | `--!strict` Luau in every module | Catches bugs at edit time; self-documenting interfaces |
| Networking | Central declarative remote registry (`NetDefs`) + typed wrapper (`Net`) | One source of truth; enforced validation and rate limiting |
| Player state | Exclusive Action FSM + concurrent counted Status effects | Single FSM alone can't express "stunned while X"; pure flags alone can't express exclusivity |
| Data access | Single write path through `DataService:Update()` | Enables validation, change signals, replication deltas, and auditability |
| Init ordering | Declared `Dependencies` + topological sort | Self-documenting; no priority-number collisions as the game grows |
| Async style | Signals + `task.spawn` (no Promise library) | Fewer abstractions for the implementation agent to misuse |

## 3. Toolchain & Dependencies

Tooling is managed by **Rokit** (toolchain manager). Required tools, pinned in `rokit.toml`:
- `rojo` (7.x) — file sync/build
- `wally` — package manager
- `stylua` — formatter
- `selene` — linter

Wally dependencies (`wally.toml`):
- `signal = "sleitnick/signal@2"` (shared realm) — event signals
- `trove = "sleitnick/trove@1"` (shared realm) — lifecycle/cleanup management
- Dev: `testez = "roblox/testez@0.4"` — unit tests (if unavailable on Wally, vendor from GitHub)

Vendored (NOT via Wally):
- **ProfileStore** — download the single ModuleScript from the official repo `https://github.com/MadStudioRoblox/ProfileStore` and place at `src/server/Vendor/ProfileStore.luau`. Never modify this file.

## 4. Repository & DataModel Structure

```
JJK Game/
├── default.project.json        -- Rojo dev mapping (includes test mounts + DevPackages)
├── production.project.json     -- Rojo release mapping (no specs/DevPackages)
├── wally.toml
├── wally.lock                  -- committed for reproducible installs
├── rokit.toml
├── stylua.toml
├── selene.toml
├── AGENTS.md                   -- invariants for coding agents
├── docs/
│   ├── ARCHITECTURE.md         -- this file
│   └── SWE_SPEC.md             -- implementation spec
├── Packages/                   -- wally-generated (gitignored contents ok to commit)
└── src/
    ├── server/                             → ServerScriptService/Server
    │   ├── init.server.luau                -- server bootstrap ONLY (≤ ~20 lines)
    │   ├── Vendor/
    │   │   └── ProfileStore.luau
    │   └── Services/
    │       ├── PlayerService.luau          -- join/leave orchestration
    │       ├── DataService.luau            -- persistence (owns ProfileStore)
    │       ├── StateService.luau           -- runtime action state + statuses
    │       ├── CharacterService.luau       -- character spawn lifecycle
    │       ├── ActionService.luau          -- action request gate
    │       ├── SettingsService.luau        -- control binding writes
    │       ├── AuditService.luau           -- diagnostic action ring buffer
    │       ├── DebugService.luau           -- Studio-only test commands
    │       ├── ProgressionService.luau     -- XP and level-up rules
    │       ├── ResourceService.luau        -- runtime resource pools
    │       ├── StatService.luau            -- stat point allocation and grants
    │       ├── CooldownService.luau        -- runtime cooldown timers
    │       ├── ItemService.luau            -- inventory and item use
    │       ├── MovementService.luau        -- CCL/Humanoid movement authority
    │       ├── MovementValidationService.luau -- passive movement plausibility
    │       ├── CollisionService.luau        -- collision-group authority (deps: CombatantService)
    │       ├── DashService.luau             -- dash session authority + displacement validation (§10.8)
    │       └── AnimationService.luau       -- generic animation loading/playback
    ├── shared/                             → ReplicatedStorage/Shared
    │   ├── Framework/
    │   │   ├── Loader.luau                 -- service/controller bootstrapper
    │   │   ├── Net.luau                    -- networking wrapper
    │   │   ├── Guard.luau                  -- runtime type validation
    │   │   └── Sanity.luau                 -- client value plausibility checks
    │   ├── Input/
    │   │   ├── ActionDefs.luau             -- semantic actions + buffer constants
    │   │   └── ControlDefs.luau            -- default bindings + key whitelists
    │   ├── Net/
    │   │   ├── NetDefs.luau                -- ALL remote definitions (the registry)
    │   │   ├── OperationDefs.luau          -- op-result wire types + opId bounds (§6.4)
    │   │   └── OperationLedger.luau        -- pure dedup + pending-tracker stores (§6.4)
    │   ├── Data/
    │   │   ├── PlayerDataSchema.luau       -- DEFAULT_DATA + SCHEMA_VERSION
    │   │   ├── Migrations.luau             -- ordered migration functions
    │   │   ├── SessionData.luau            -- pure loaded-snapshot → session-data pipeline (§8.2a)
    │   │   ├── DataSyncProtocol.luau       -- DataSync v2 full/patch envelope (§8.3)
    │   │   └── ClientDataCache.luau        -- pure client cache: atomic install, ordering, observers (§8.3)
    │   ├── State/
    │   │   ├── ActionStates.luau           -- action state enum + transition table
    │   │   └── StatusEffects.luau          -- status effect definitions
    │   ├── Progression/
    │   │   └── ProgressionDefs.luau        -- XP curve and level cap
    │   ├── Resources/
    │   │   ├── ResourceDefs.luau           -- runtime resource definitions
    │   │   └── ResourceSyncProtocol.luau   -- gen-stamped ResourceSync payload + acceptance rule (§8.4)
    │   ├── Stats/
    │   │   └── StatDefs.luau               -- stat key + display metadata
    │   ├── Items/
    │   │   └── ItemDefs.luau               -- item data and requirements
    │   ├── Movement/
    │   │   ├── MovementDefs.luau           -- shared movement constants
    │   │   ├── DashDefs.luau               -- dash variant tuning (§10.8)
    │   │   ├── DashMath.luau               -- pure dash steering/validation/prediction math (§10.8)
    │   │   └── DashReconcile.luau          -- pure per-request dash reconciliation state machine (§10.8)
    │   ├── Combat/
    │   │   ├── CombatPolicy.luau           -- pure can-harm relationship policy (§10.7)
    │   │   ├── DefenseDefs.luau            -- block/parry cone + guard tuning (§10.7)
    │   │   ├── DefenseMath.luau            -- pure frontal-cone check (§10.7)
    │   │   ├── InputProtocol.luau          -- wire types/verdicts
    │   │   ├── InputResolver.luau          -- pure combo/cancel/charge resolution
    │   │   ├── ActionRunner.luau           -- move phase runner
    │   │   └── MoveRegistry.luau           -- move defs + resolvers
    │   ├── Config/
    │   │   └── GameConfig.luau             -- global tunables
    │   ├── Animation/
    │   │   └── AnimationDefs.luau          -- animation asset registry
    │   └── Types.luau                      -- shared Luau type definitions
    └── client/                             → StarterPlayerScripts/Client
        ├── init.client.luau                -- client bootstrap ONLY
        └── Controllers/
            ├── DataController.luau         -- replicated data cache (Net wrapper over ClientDataCache)
            ├── OperationController.luau    -- opId tracking + OperationResult dispatch (§6.4)
            ├── StateController.luau        -- replicated state + local lifecycle signals
            ├── SettingsController.luau     -- control bindings cache
            ├── StatController.luau         -- stat allocation request sender (§6.4)
            ├── ItemController.luau         -- item use request sender (§6.4)
            ├── InputController.luau        -- device detection + raw input + GetMoveInput
            ├── ResourceController.luau     -- replicated resource cache
            ├── ControlController.luau      -- movement gating (status + reasons)
            ├── CombatInputController.luau  -- combat action dispatch + direction
            ├── FacingController.luau       -- camera-relative facing requests while Blocking (§10.6)
            ├── DashController.luau         -- predicted/steered local dash movement (§10.8)
            ├── CameraController.luau       -- camera basis provider + effects/modes layer over the stock camera (§10.6)
            ├── TouchControlsController.luau-- on-screen combat buttons
            ├── RagdollController.luau      -- local Humanoid physics mirror
            ├── RagdollVisualsController.luau -- local Motor6D articulation
            ├── TestController.luau         -- Studio-only client spec runner
            ├── Input/
            │   ├── InputDriver.luau        -- driver factory (UserInputDriver; IAS later)
            │   ├── UserInputDriver.luau    -- raw device input + pure helpers
            │   ├── IASDriver.luau          -- IAS stub (future)
            │   └── PlayerModuleAccess.luau -- shared ControlModule lookup
            └── Camera/
                └── CameraCore.luau         -- pure camera basis math/effects/modes (§10.6)
```

All TestEZ specs live outside the production tree under `src/specs/{shared,server,client}`. `default.project.json` (development) mounts them at `ReplicatedStorage/Shared/Specs`, `ServerScriptService/Server/Specs`, and `StarterPlayerScripts/Client/Tests`, so runtime require paths are unchanged; it also maps `DevPackages/` (TestEZ) → `ReplicatedStorage/DevPackages`. `production.project.json` omits the spec mounts and `DevPackages` — build it with `rojo build --project production.project.json -o build-release.rbxl`. Keep the existing Workspace/Lighting/SoundService entries untouched.

**Require rules (enforced by convention + review):**
- `shared/` may require: `shared/`, `Packages/`
- `server/` may require: anything
- `client/` may require: `shared/`, `Packages/`, `client/`
- Nothing outside `server/` ever requires anything in `server/`.

## 5. Core Framework: Loader, Services, Controllers

### 5.1 Service/Controller contract

A **Service** is a server-side singleton ModuleScript in `src/server/Services/`. A **Controller** is the client-side equivalent in `src/client/Controllers/`. Both follow the same contract:

```luau
export type Service = {
    Name: string,                  -- must equal the module name
    Dependencies: { string }?,     -- names of services required before this one
    Critical: boolean?,            -- gameplay readiness requires all Critical services Ready
    OnInit: ((self) -> ())?,       -- synchronous setup; MUST NOT yield
    OnStart: ((self) -> ())?,      -- runs after ALL OnInit complete; may yield
    -- ...public methods and public Signals
}
```

Lifecycle rules:
- **OnInit**: create internal tables, create signals, register Net handlers, connect to other services' *signals*, and connect **all** lifecycle listeners (`PlayerReady`, `PlayerLeaving`, `PlayerFinalized`, `CharacterSpawned`, `CharacterDied`). All services are constructed before any OnInit runs, so cross-references are safe. MUST NOT yield, MUST NOT call other services' methods that depend on their initialized state. Connecting lifecycle listeners here guarantees that `PlayerReady` cannot fire before every service has a listener attached.
- **OnStart**: called via `task.spawn` after every OnInit finished. May yield. This is where `Players.PlayerAdded`/`PlayerRemoving` are connected, heartbeat loops run, DataStore work begins, and services catch up any already-ready players.
- **Startup readiness**: Loader tracks each module's phase (`Loaded → Initialized → Starting → Ready | Failed`). A module declaring `Critical = true` must reach `Ready` — `OnStart` returning, or an explicit `Loader.MarkReady(name)` for long-running bodies — before gameplay readiness is allowed; a `Failed` critical service blocks it permanently for the session. `PlayerService` is the consumer: joiners wait on `Loader.WaitForCriticalReady` and are kicked on failure/timeout. Test/dev services are never `Critical`, so they cannot deadlock readiness. Declared contract only — Loader has no service-name knowledge.
- Services never `require` each other directly by path at the top of the file for *behavior* (types are fine). They obtain references via `Loader.GetService("Name")`, which is only valid at/after OnInit.

### 5.2 Loader (`shared/Framework/Loader.luau`)

Responsibility: discover, order, initialize, and expose services/controllers.

Public API:
- `Loader.LoadChildren(folder: Instance) -> ()` — requires every ModuleScript child, validates the contract (Name matches, Dependencies exist).
- `Loader.Start() -> ()` — topologically sorts by `Dependencies` (deterministic alphabetical tie-break, hard error on cycles with the cycle printed), runs all `OnInit` sequentially in that order, then `task.spawn`s all `OnStart` in the same order. Errors in OnInit are fatal (rethrow); errors in OnStart are logged loudly with the service name and mark the module `Failed` in the startup tracker. `OnStart` stays concurrent; the startup race guarantee is provided by the `OnInit` lifecycle-listener rule, not by the loader.
- `Loader.GetService(name: string) -> Service` — errors if the name is unknown (fail fast; typos surface immediately).
- `Loader.MarkReady(name)`, `Loader.IsCriticalReady() -> boolean`, `Loader.HasCriticalFailure() -> boolean`, `Loader.GetServiceState(name)`, `Loader.GetStartupDiagnostics()`, `Loader.WaitForCriticalReady(timeoutSeconds) -> "ready" | "failed" | "timeout"` — generic readiness surface backed by `shared/Framework/StartupTracker.luau` (pure state machine; specs exercise it directly).

Same module works for controllers on the client (it just loads a different folder). The Loader has **zero game knowledge** — it must never special-case any service.

### 5.3 Bootstrap scripts

`src/server/init.server.luau` and `src/client/init.client.luau` do exactly this and nothing else: require Loader → `LoadChildren(Services|Controllers folder)` → `Start()` → print a "server/client started" line. All logic lives in services/controllers. These files should stay under ~20 lines forever.

## 6. Networking Layer

### 6.1 NetDefs — the remote registry (`shared/Net/NetDefs.luau`)

Every remote in the game is declared here, and **only** here. Format:

```luau
return {
    -- [RemoteName] = { kind, rateLimitPerSecond }
    DataSync        = { kind = "RemoteEvent",  rate = 0  },  -- server→client only; 0 = client may never fire
    StateChanged    = { kind = "RemoteEvent",  rate = 0  },
    -- future: AbilityRequest = { kind = "RemoteFunction", rate = 10 },
}
```

### 6.2 Net wrapper (`shared/Framework/Net.luau`)

- On the **server**, at Loader start, `Net.Init()` creates one folder `ReplicatedStorage/Remotes` and instantiates every remote from NetDefs. No remote is ever created anywhere else.
- On the **client**, `Net.Init()` waits for that folder and resolves the same names.

Server API:
- `Net.On(name, handler: (player: Player, ...any) -> ())` — wraps the connection with: (a) per-player rate limiting from NetDefs (`rate = 0` ⇒ any client fire is logged and dropped), (b) a `pcall` so a bad packet can't kill the handler.
- `Net.OnInvoke(name, handler)` — client→server RemoteFunction only.
- `Net.FireClient(name, player, ...)` — targets must be live `Player` Instances (test doubles that spoof `IsDescendantOf` are warn-and-skipped) / `Net.FireAllClients(name, ...)`

Client API:
- `Net.FireServer(name, ...)`, `Net.Invoke(name, ...) -> ...`, `Net.OnClientEvent(name, handler)`

### 6.4 Noncombat operation results (`OperationDefs` / `OperationLedger` / `OperationResult`)

Settings writes, stat allocation, and item use share one request/verdict protocol. The client sends its arguments plus a trailing `opId` (bounded per-session sequence, `OperationDefs.MaxOpId`) on the op's own remote; the server replies on the owner-only `OperationResult` remote with `{ opId, op, accepted, reason?, replayed? }`.

- **"Request sent" is not "server accepted."** `OperationController:Send` allocates and tracks the opId and returns it; the verdict arrives later on `OperationController.Resolved` (re-fired per-op as `BindingResolved`/`CameraResolved`/`AllocateResolved`/`UseResolved`). Sender controllers return `("sent", opId)` | `("noop", nil, "unchanged")` | `("denied", nil, reason)` — a local no-op is explicit and never touches the wire.
- **At-most-once execution per session.** Each owning service keeps a bounded `OperationLedger` DedupStore keyed by (player, opId); a retry replays the recorded verdict (`replayed = true`) without re-executing. Entries are evicted oldest-first at capacity and dropped on `PlayerLeaving` — this is in-memory session dedup, not crash-safe exactly-once persistence.
- The shared pipeline is `DedupStore:Resolve(owner, opId, op, exec) -> (OpResult, replayed, execErr)`. An opId recorded under a *different* op is rejected `reason="opIdReused"` (the rejection is not stored, so the original verdict still replays for its own op) — services sharing one dedup store (SettingsService's binding + camera remotes) can't leak a mismatched verdict onto the wire. A request for an opId whose execution is still in flight is rejected `reason="opIdInFlight"` (not stored; unreachable from the wire — covers reentrant `exec` bodies). A throwing `exec` resolves as `accepted=false, reason="internalError"`, the verdict is stored, and the caught error is returned to the caller for logging — a server fault is an explicit rejection, never a silent timeout.
- Server-side entry points are `HandleBindingRequest`/`HandleCameraRequest`/`HandleAllocateRequest`/`HandleUseItemRequest`; the plain `SetBinding`/`SetCameraSetting`/`AllocatePoint`/`UseItem` APIs keep their `(boolean, string?)` contract for non-wire callers (e.g. DebugService). `OperationResulted` signals are the spec observability seam.
- The client pending table is bounded; an unanswered request resolves as `reason = "timeout"` rather than leaking.

Rules:
- **Never** `InvokeClient` (server→client RemoteFunction) — trivially exploitable/hangable. The wrapper does not expose it.
- Every server handler must validate all arguments with `Guard` before use.

### 6.3 Guard (`shared/Framework/Guard.luau`)

Tiny runtime validators for untrusted input: `Guard.String(v)`, `Guard.Number(v)` (rejects NaN/inf), `Guard.IntegerInRange(v, min, max)`, `Guard.EnumMember(v, enumTable)`, etc. Each returns the typed value or errors. Server Net handlers wrap their bodies so a Guard failure just drops the request and logs the player + remote name.

## 7. Player Lifecycle: PlayerService

**Responsibility:** owns the join/leave pipeline. It is the ONLY service that connects to `Players.PlayerAdded` / `Players.PlayerRemoving`. Everything else reacts to PlayerService signals — this makes ordering deterministic.

**Owns:** the per-player lifecycle status (`Joining → Ready → Leaving → finalized`) and a per-player `Trove` for cleanup. Finalization is explicit: the status clears and `PlayerFinalized` fires once per departure, after the profile is released and networking state is cleared.

**Public API:**
- `PlayerService.PlayerReady: Signal<Player>` — fired after data is loaded and the player is safe to set up. **All gameplay systems listen to this, never to PlayerAdded.**
- `PlayerService.PlayerLeaving: Signal<Player>` — fired on leave, **before** data release. Systems clean up their per-player state here.
- `PlayerService.PlayerFinalized: Signal<Player>` — fired once per departure after teardown completes (profile released, `Net.ClearPlayer` done, status cleared). Consumers that must keep accepting events through the leave — e.g. `AuditService` — close on this, not on `PlayerLeaving`.
- `PlayerService:GetReadyPlayers() -> { Player }`
- `PlayerService:IsReady(player) -> boolean`
- `PlayerService:GetLifecycleState(player) -> "Joining" | "Ready" | "Leaving" | nil` — nil covers never-joined and finalized.

**Listener contract:** every `PlayerReady` / `PlayerLeaving` / `PlayerFinalized` / `CharacterSpawned` / `CharacterDied` listener is connected in the subscribing service's `OnInit` via `Loader.ConnectLifecycle`. `PlayerService` itself only connects `PlayerAdded` / `PlayerRemoving` in its own `OnStart`, so no `PlayerReady` can fire before all listeners exist.

**Join flow (authoritative order):**
1. `PlayerAdded` fires → status `Joining`, per-player Trove created.
2. `Loader.WaitForCriticalReady` (bounded, ~15s): a critical service that is `Failed` or never reaches `Ready` kicks the joiner (`"Server failed to start; please rejoin."`) — nobody enters a half-initialized world.
3. `DataService:LoadProfileAsync(player)` (yields).
4. Load fails or session locked → `player:Kick("Data could not be loaded, please rejoin.")`, finalize without firing `PlayerReady`.
5. Player left during the wait or the load → release immediately, finalize once.
6. Load succeeded → status `Ready` → fire `PlayerReady(player)` → CharacterService spawns the character.
7. On start, PlayerService also loops `Players:GetPlayers()` to handle players who joined before OnStart (Studio testing, migrations of live servers).

**Leave flow (authoritative order):**
1. `PlayerRemoving` fires → `PlayerService` marks the player `Leaving` and **non-ready immediately** — `IsReady` returns false from this point, so every readiness-gated system (`ActionService:Authorize`, `StateService:CanAct`, remote handlers, item use) denies new work.
2. `PlayerLeaving(player)` fires **synchronously** inside a `pcall` — every system cleans up per-player state. `PlayerLeaving` is a synchronous teardown signal: **listeners must not yield** — `Signal:Fire` runs each listener only until its first yield, so a yielding listener forfeits ordering and its final-write window. A listener that *errors* is logged; teardown always continues.
3. Final writes: the only writes allowed during leave are `DataService:Update` calls made from synchronous `PlayerLeaving` listeners and `PlayerService`'s own teardown (e.g., the playtime stamp), while `DataService:IsLoaded` is still true. The playtime write is fault-isolated — its failure cannot skip release.
4. `DataService:ReleaseProfile(player)` — **data release is always last** among writes; after it, no writes are possible. `Net.ClearPlayer` follows.
5. Status clears → `PlayerFinalized` fires — the finalization boundary every per-player owner closes on.

**Edge cases:** double-fire protection (track lifecycle status per player); player rejoining the same server quickly; server shutdown (ProfileStore's internal BindToClose saves all active profiles and waits for its jobs — it is the **only** shutdown persistence path; do not add a competing BindToClose that touches profiles).

## 8. Player Data: DataService + Schema + Migrations

### 8.1 Schema (`shared/Data/PlayerDataSchema.luau`)

Exports `SCHEMA_VERSION: number` and `DEFAULT_DATA` (deep-frozen). Version 4 (current):

```luau
DEFAULT_DATA = {
    SchemaVersion = 4,
    Currency    = { Yen = 0 },
    Progression = { Level = 1, XP = 0 },
    Stats       = { AllocatedPoints = { Body = 0, InnateTechnique = 0, Endurance = 0, BindingVows = 0 }, UnspentPoints = 0 },
    Abilities   = { Unlocked = { [moveId] = true }, Equipped = { [1..4] = moveId } },
    Inventory   = { Items = {} },
    Settings    = { Controls = deepCopy(ControlDefs.DEFAULTS), Camera = { ShiftLockEnabled = false } },
    Meta        = { FirstJoinTime = 0, LastJoinTime = 0, TotalPlaytimeSeconds = 0 },
}
```

`CAMERA_SETTING_KEYS` (frozen `key -> typeof` map) whitelists the client-writable `Settings.Camera` keys for the `SetCameraSetting` remote. The path is currently dormant: stock shift lock owns the feature and nothing writes camera settings today. `Migrations[1]` (v1→v2) adds `Settings.Camera`, resets any action bound to the now-reserved Shift keys, and applies the Parry `F` / Block `P` default swap to untouched stock layouts. `Migrations[2]` (v2→v3) moves the stock `Block` kbm binding `P` → `MouseButton2` for untouched stock layouts, skipping any layout where `Block` is customized or another action already holds `MouseButton2` (never creating a key conflict). `Migrations[3]` (v3→v4) seeds `Settings.Controls.LongDash` (stock binding kbm `E`, pad `ButtonL1`, touch `CombatButton6`), repairs invalid entries back to the default, and resolves conflicts by moving LongDash to the first free fallback key per device — curated fallbacks first, then `ControlDefs.OrderedAllowedKeys` (the full sorted allowed-key list) — never creating a key conflict. If no allowed key is free (reachable only when the stored layout already contains duplicates), the conflict is left in place and `ValidateAll` rejects the load with a named reason; persisted data is never silently rewritten or reset.

Also exports `ValidateSection(section, data) -> (boolean, string?)`, used by `DataService:Update` to enforce the full shape and value domains of a mutated section before it is committed: countable fields (`Stats`, `Currency.Yen`, `Progression.XP`, `Meta` times) must be finite non-negative integers; `Abilities.Equipped` slots must be integers `1..MAX_ABILITY_SLOTS`; item/unlock/move identifiers are strings `1..MAX_ID_LENGTH`; `Inventory.Items` and `Abilities.Unlocked` are capped at `MAX_COLLECTION_ENTRIES`; `Settings.Controls` must contain exactly the supported actions, each binding exactly `{kbm, pad, touch}` with allowed keys and no per-device duplicates. Schema validation is deliberately permissive about *which* ids exist — unknown historical inventory/unlock ids survive; equip/unlock legality is gameplay authorization (`ActionService`), not schema shape.

Also exports `REPLICATED_SECTIONS = { "Currency", "Progression", "Stats", "Abilities", "Inventory", "Settings" }` — the whitelist of top-level sections synced to the owning client. `Meta` stays server-only. Nothing is ever synced to *other* clients through this system.

Schema evolution rules:
- **Adding** a field: add it to DEFAULT_DATA; ProfileStore's `Reconcile` fills it in for existing players. No migration needed.
- **Changing/moving/reinterpreting** a field: bump `SCHEMA_VERSION`, add a migration. **Never rename or repurpose an existing key in place.**

### 8.2 Migrations (`shared/Data/Migrations.luau`)

An array where `Migrations[n]` upgrades data from version `n` to `n+1`, pure function `(data: table) -> table`. DataService runs them in order after profile load until `data.SchemaVersion == SCHEMA_VERSION`. Migrations must be total (handle any legal shape of that version) and are unit-tested.

### 8.2a SessionData (`shared/Data/SessionData.luau`)

Pure load-time pipeline, no side effects: `SessionData.Prepare(rawData, now) -> (boolean, preparedData?, reason?)`. Validates the raw `SchemaVersion` **before** reconciling (a missing/corrupt version rejects, it is not template-seeded), deep-copies the input, reconciles the copy against `DEFAULT_DATA` (same fill-missing-string-keys semantics as ProfileStore's private `ReconcileTable`), runs the migration chain inside `pcall` (a crashing migration is a clean, named failure — not an exception), runs `ValidateAll`, then stamps `Meta.LastJoinTime`/`FirstJoinTime` with the injected `now`. **The input is never mutated** — DataService commits the returned copy to `profile.Data` only on success, so `EndSession` on a failed load can never persist half-migrated data.

### 8.3 DataService

**Responsibility:** the only code in the game that touches ProfileStore or profile tables.

**Owns:** ProfileStore store object, per-player `Profile` objects, replication of whitelisted data to the owning client.

**Must NOT:** contain gameplay rules (no "add XP with level-up logic" — that belongs to a future ProgressionService which *calls* DataService).

**Public API:**
- `DataService:LoadProfileAsync(player) -> boolean` — PlayerService only. The whole acquire-and-finalize workflow runs inside one error boundary: `StartSessionAsync` is called with a `Cancel` condition (a per-load token armed by `ReleaseProfile`, player departure, or a 120s timeout — supplying `Cancel` disables ProfileStore's built-in timeout, so we enforce our own). On acquire, `SessionData.Prepare` builds and validates a working copy; only on success is it committed (`profile.Data = prepared`), ownership recorded, a fresh sync `session` id allocated, and the initial `full` `DataSync` envelope of `REPLICATED_SECTIONS` sent via `Net.FireClient`. Every failure path — expected or exceptional — ends the acquired session before returning `false`. A failed load is never replaced with fresh defaults.
- `DataService:ReleaseProfile(player)` — PlayerService only (leave pipeline, last step). Also cancels any in-flight `LoadProfileAsync` via its token, so a departing player does not keep waiting for a profile.
- `DataService:IsLoaded(player) -> boolean`
- `DataService:Get(player, section: string) -> table` — returns a **deep clone** of a top-level section. Callers can never mutate real data through the return value.
- `DataService:Update(player, section: string, mutator: (section: table) -> ())` — the **single write path**. Contract: the mutator must be a synchronous, non-yielding, non-reentrant function that does not retain the section table it is given. The section is cloned; the mutator runs on its own coroutine (a yield or a nested `Update` for the same player errors); the same active session is verified; the result is validated against `PlayerDataSchema.ValidateSection` (exact shape, types, and value ranges); a **detached** copy of the validated clone is committed; `DataChanged` fires; and the section re-syncs to the owning client if whitelisted. Errors if the profile isn't loaded (callers must check `IsLoaded` or only act on Ready players).
- `DataService:UpdateMulti(player, sections: {string}, mutator: (view: {[string]: table}) -> ())` — atomic multi-section variant sharing the same transaction core. The mutator receives a `{[section] = clone}` view; **every** listed section is validated before **any** is committed, and all commits land before change notifications — a validation failure on one section changes none. Sections must be a non-empty, deduplicated list of known table sections; only replicated sections emit `DataSync` (one message per section).
- `DataService:GetDiagnostics() -> table` — read-only operational snapshot: active-profile/in-flight-load counts, store name, `IsClosing`/`IsCriticalState`, whether test hooks are installed, and load/failure/session-loss/release counters. Never exposes profile data.
- `DataService:SetTestHooks({sessionStore?, sendSync?}?)` — **Studio-only** injected-dependency seam (`error`s in production) that swaps the session-store adapter and/or the DataSync transport so specs can exercise acquire/migration/session-loss paths without a real DataStore or Player. `nil` restores production wiring. Not reachable from any remote.
- `DataService.DataChanged: Signal<Player, section: string>`

**Replication granularity:** whole-section sync (send the entire `Progression` table when anything in it changes). Sections are small; this is deliberately simple. If a section ever becomes large (big inventories), that section alone gets a finer-grained delta path later — the client API below doesn't change.

### 8.4 Client sync protocols

**DataSync (`shared/Data/DataSyncProtocol.luau`):** every server→client `DataSync` message is one typed v2 envelope — `full` (`{v, kind="full", session, rev, sections}`) or `patch` (`{v, kind="patch", session, rev, section, value}`). `session` is a fresh id per successful profile load; `rev` is a per-session monotonic counter stamped on every envelope. Only `REPLICATED_SECTIONS` ever appear — `Meta` stays server-only, and an envelope carrying it is malformed.

**Client side — DataController + `shared/Data/ClientDataCache.luau` (pure):**
- A `full` install is **atomic**: every section is whitelist- and schema-validated and staged before any commit; a snapshot missing a replicated section, carrying a non-replicated one, or failing validation is dropped whole (nothing installs, nothing fires) and flagged `resyncNeeded`. All sections land before any observer runs — observers can never see a half-installed snapshot.
- A `full` whose identity is not newer than the installed snapshot (older session, or same session at a revision already installed) is dropped **quietly** — the client's state is already ahead, so it neither installs nor requests resync. A same-session `full` at a newer revision is the legitimate resync response and installs normally.
- `patch` replaces one validated whitelisted section and must match the installed session and be exactly `rev + 1`; a gap or wrong session drops it with `resyncNeeded`, a repeated/older rev drops it quietly.
- Observers are pcall-isolated (one throw can't block the rest or the install) and each receives a private deep copy. `Observe(section, cb)` calls back immediately with the current value when cached and returns an unsubscribe; unsubscribing mid-notification takes effect immediately, subscribing mid-notification does not fire for it. `Get(section)` returns a detached deep copy.
- `Loaded` fires only once a complete valid `full` has installed — never on a stray packet. Until then the controller retries `RequestDataSync` on a bounded schedule (short burst, then a slow fixed cadence; also throttled client-side and rate-limited 1/s server-side). After `Loaded`, dropped patches trigger single throttled re-requests.
- The cache is display-only. **No client system may treat it as authoritative.**

**ResourceSync (`shared/Resources/ResourceSyncProtocol.luau`):** the payload is `{ gen, resources }` where `gen` is the combatant's server-owned `CharacterGeneration`. The client drops a snapshot whose generation is older than the live character's (stale-life traffic can't overwrite new-life state); unversioned or unknown-generation messages are accepted since they can't be filtered. On a generation change the display cache snaps to the new target instead of lerping across lives. `_target` remains the authoritative snapshot; `_display` is the smoothed presentation value.

**Session-end correctness:** `profile.OnSessionEnd` only clears ownership and kicks the player when the ended profile is still the registered one (`_profiles[player] == profile`); a stale callback from a replaced or already-released session returns early, so it can never clear or kick a newer session. `ReleaseProfile` clears ownership before `EndSession`, so intentional release never produces a false session-loss kick, and releasing twice is harmless.

**Notification vs. commit:** `DataChanged`/`DataSync` notifications run only after the commit lands. Sync transport failures are `pcall`ed and logged — a notification failure is an operational event, never reported to the caller as a rolled-back transaction. `ProfileStore.OnError`/`OnOverwrite`/`OnCriticalToggle` are wired to sanitized logging (store name + key + message, never profile data).

**Edge cases:** profile load timeout/failure/cancellation → kick (never a defaults fallback, and because `profile.Data` is untouched until commit, a failed load never persists partial migrations); `Update` called for unloaded player → error (bug in caller); leave mid-`Update` → impossible because mutators cannot yield; leave mid-load → `ReleaseProfile` arms the load's cancel token and `StartSessionAsync` returns nil; Studio testing → ProfileStore automatically uses mock mode when DataStores are unavailable, and specs inject `FakeProfileStore` via `SetTestHooks` rather than touching production stores.

## 9. Player State: StateService

Runtime state is **not** persisted and lives entirely in memory. It resets on death/respawn per rules below and is destroyed on leave.

### 9.1 Model: Action FSM + Status Effects + Derived Modifiers

Three layers, each with a distinct job:

1. **ActionState** — *exclusive* finite state machine. Exactly one per player at all times.
   - V1 states: `Idle`, `Attacking`, `Charging`, `Blocking`, `Dodging`, `Casting`, `UsingAbility`.
   - Defined in `shared/State/ActionStates.luau` as an enum table + a **transition table**: `Transitions[fromState] = { allowed to-states }`. Everything transitions from/to `Idle`; `Attacking` and `Charging` may also transition directly to each other for heavy-attack hold/release. `Blocking → Attacking` is disallowed without passing through Idle (tunable later by editing the table only).
   - Deliberately: `Stunned`/`Ragdolled` are **not** action states — they are statuses (below) because they can coexist with each other and must stack from multiple sources.

2. **Statuses** — *concurrent, counted, sourced* effects. A player can be stunned by two things at once; removing one must not un-stun them.
   - V1 statuses defined in `shared/State/StatusEffects.luau`: `Stunned`, `Ragdolled`, `Rooted` (no movement), `Slowed` (has a `magnitude`), `Invulnerable`, `Silenced` (no abilities — reserved for future), and `Parrying` (short active defense window from a block, does not block movement).
   - Each definition declares its effects declaratively: `blocksActions: boolean`, `blocksMovement: boolean`, `hasMagnitude: boolean` for multiplicative effects, `forcesIdle: boolean`.
   - Every applied status has a **source string**, an optional **duration**, and returns a **handle**. Removal is by handle only.

3. **Derived modifiers** — computed, never stored. `StateService` publishes a `{ blocks, speedMultiplier }` packet via `MovementModifiersChanged`. `StatService` publishes `{ Speed, Jump }` derived multipliers via `DerivedStatsChanged`. `MovementService` is the only module that writes `Humanoid.WalkSpeed`, `Humanoid.JumpHeight`, and `Humanoid.MaxSlopeAngle`, using `MovementDefs.BaseMoveSpeed`, `MovementDefs.BaseJumpHeight`, and the product of the status and stat multipliers (0 when any `blocksMovement`).

### 9.2 StateService API

- `StateService:GetActionState(player) -> string`
- `StateService:TryTransition(player, toState: string) -> boolean` — succeeds only if: player Ready + character alive + transition table allows it + no active status with `blocksActions` (exception: transition to `Idle` is always allowed). **This is the gate every future combat/ability system calls before acting.**
- `StateService:ForceIdle(player, reason: string)` — privileged interrupt (used by stun application, death). Fires the same changed signal.
- `StateService:ApplyStatus(player, statusType: string, config: { duration: number?, source: string, magnitude: number? }) -> StatusHandle`
- `StateService:RemoveStatus(handle)` / `StateService:HasStatus(player, statusType) -> boolean`
- `StateService:CanAct(player) -> boolean` — convenience: Ready + alive + no action-blocking status.
- Signals: `ActionStateChanged(player, from, to)`, `StatusApplied(player, statusType, handle)`, `StatusRemoved(player, statusType, handle)`.

Internals: per-player record `{ actionState, statuses: { [handle]: StatusInstance } }`; a single `Heartbeat` sweep expires timed statuses. Applying a status with `forcesIdle` calls `ForceIdle` and interrupts the current action.

### 9.3 Replication

- StateService mirrors state to **attributes on the Character model**: `ActionState: string`, `Stunned: boolean`, `Ragdolled: boolean`, `Rooted: boolean`. Attributes replicate automatically, are cheap, readable by all clients (needed later for enemy animations/indicators), and are **server-write-only** by design (client writes don't replicate back).
- Client **StateController** wraps attribute reads: `StateController:GetActionState()`, `StateController:GetActionStateOf(player)`, `StateController.LocalStateChanged: Signal<attribute, value>`. Future animation/FX/UI systems consume StateController, never raw attributes.
- Edge-triggered gameplay events that need payloads (hit reactions, ability VFX) will use dedicated NetDefs remotes later — attributes carry *state*, remotes carry *events*.

### 9.4 Rules

- **Only `StateService` mutates action state, statuses, or movement-modifier sources.** It publishes the resulting movement-modifier packet via `MovementModifiersChanged`; `MovementService` is the only module that writes the computed values to the `Humanoid` or CCL `ControllerManager`. A future sprint system does not touch `WalkSpeed`; it applies/removes a status on `StateService`.
- Client requests to change state (e.g., "start blocking") arrive via future NetDefs remotes handled by the relevant gameplay service, which calls `TryTransition`. The client never announces state; it *requests* it.
- Death: CharacterService signals death → StateService clears all statuses (death is the one blanket clear) and sets `Idle`. Respawn starts from a clean record.

## 10. Character Lifecycle: CharacterService

**Responsibility:** the only service that connects `player.CharacterAdded`/`Humanoid.Died`. Normalizes character setup.

**Public API:**
- `CharacterService.CharacterSpawned: Signal<Player, Model>` — fired only after the character satisfies the supported contract: `Humanoid` and `HumanoidRootPart` present (bounded waits), `Humanoid.RigType` matches the configured rig. `MovementService` applies base movement values on this signal.
- `CharacterService.CharacterDied: Signal<Player, Model>`
- `CharacterService:GetCharacter(player) -> Model?` — nil-safe accessor others use instead of `player.Character`.
- `CharacterService:GetGeneration(player) -> number` — server-owned per-session life counter; each accepted spawn bumps it and stamps the model's `CharacterGeneration` attribute (replicated).
- `CharacterService:Respawn(player)` — routes through the same one-in-flight-per-session spawn pipeline (`Players.CharacterAutoLoads` is **off**; PlayerService's Ready signal triggers the first spawn so a character never exists before data).
- `CharacterService.SpawnStepTimeout: number` — public tunable bounding the Humanoid/root waits (specs shrink it).

**Spawn contract:** at most one in-flight spawn per player session (`_requestSpawn` dedups; `Respawn` shares it). The engine spawn call is `player:LoadCharacterAsync()` (the synchronous `LoadCharacter` is deprecated); it is dispatched on its own thread, and every yield boundary (the async spawn return, each `WaitForChild`) is followed by revalidation of lifecycle state, player presence, character identity, and generation — a stale continuation returns without side effects. Failure policy: one retry, then `player:Kick("Character failed to spawn; please rejoin.")`. Death callbacks and scheduled respawns capture the generation; a callback whose generation is no longer current is ignored, so life A can never act on replacement life B.

`CharacterService` does **not** set `WalkSpeed`, `JumpHeight`, or `MaxSlopeAngle` itself. It spawns the character, validates the rig, fires `CharacterSpawned`, and lets `MovementService` compute and apply the final movement values from `MovementDefs` plus the current status and stat multipliers. Respawn delay and rig type live in `GameConfig` (resolved to an enum in `OnInit` — a bad config fails startup); base move speed and jump height live in `shared/Movement/MovementDefs`.

## 10.5 Input (Phase 5)

The client input pipeline is split into six layers so that the driver, controller, and service can be tested and swapped independently:

1. **InputDriver** (`src/client/Controllers/Input/`)
   - `InputDriver.new()` selects `IASDriver` if `GameConfig.UseIAS` is true and the driver reports it is available; otherwise it returns `UserInputDriver`.
   - `UserInputDriver` wraps `UserInputService`, tracks active device (`kbm`/`pad`/`touch`) from the last input type, computes the movement vector from W/A/S/D or the gamepad left stick, and emits `RawInputBegan/Ended/Changed` and `ActiveDeviceChanged`.

2. **InputController** (`src/client/Controllers/InputController.luau`)
   - Takes `SettingsController` bindings and the active `InputDriver`.
   - Filters `gameProcessed` and non-allowed keys, then maps each raw input to a semantic action name using the current `Controls` for the active device.
   - Emits `InputBegan` / `InputEnded` / `InputChanged` with phase, action, device, and a move direction.
   - Tracks press records and marks a press as `Held` after `ActionDefs.DefaultHoldThreshold`.
   - `SuppressInput(reason)` returns a handle; while any reason is armed all physical input is dropped (menus, test runs). Arming ends every press record coherently — `InputEnded` fires for each so semantic releases reach `CombatInputController`. `SetLiveInputEnabled` is the Studio-gated test-run wrapper over the same mechanism.
   - `EndAllPresses` is the shared coherent-release path, also driven by `StateController.LocalCharacterRemoving`, driver `FocusReleased` (window focus loss), `DeviceDisconnected` (gamepad), and `PreferredInputChanged` (presses bound to the old device are released).
   - Two injection seams: `InjectAction` (synthetic/test seam, dispatches regardless of suppression) and `InjectPhysicalAction` (touch-button seam, dropped while suppressed).

3. **CombatInputController** (`src/client/Controllers/CombatInputController.luau`)
   - Consumes `InputController` events for known combat/ability actions.
   - Classifies actions by `ActionKind` (`Tap`, `Hold`, `Charge`) from `ActionDefs.Actions`.
   - Sends each `CombatInput` to the server via `Net.FireServer("CombatInput", payload)`.
   - `payload` = `{ seq, action, phase, direction?, moveInput?, gen? }` where `phase` is `Began` or `Released`; `moveInput` (Vector2, magnitude ≤ 1.5) is sent with every dash action (`Dodge`, `LongDash`) so the server can resolve the dash variant; `gen` echoes the server-owned `CharacterGeneration` attribute when readable (omitted while it is still replicating so post-spawn inputs aren't falsely dropped).
   - Uses an incrementing per-session `seq` bounded by `InputProtocol.MaxSeq` (2³¹-1, wraps to 1 only at the cap) so the server can detect stale/duplicate inputs.
   - Tracks every request in `InputReconcile` (`sent → buffered → accepted | denied | expired`, terminal tombstones, bounded retention). `Buffered` is nonterminal: correlation survives until a terminal verdict or expiry. Unknown, duplicate-terminal, and obsolete-generation results are dropped before any signal fires.
   - Releases bypass the send debounce (they are safety-critical and idempotent server-side). A release that gets no terminal verdict is resent with a fresh `seq` a bounded number of times (`RELEASE_RETRY_MAX`); a new begin for the action supersedes pending retries.
   - Fires `ActionPredicted` / `ActionConfirmed` / `ActionDenied` / `ActionBuffered` for UI reconciliation (state-only prediction; the client does not animate locally).
   - Held `LightAttack` auto-chains: an accepted press resets the hold timer and schedules the next request from the move's authored timing; release or a denial stops the chain. The hold is armed at the arming press's `seq` (`HoldTracker`) so a stale denial/timeout for an older request can never cancel a hold re-armed after it was sent — only a verdict for the arming press or a chained press it scheduled can.
   - `clearAll` on `LocalCharacterRemoving` (and `Reset`) self-synthesizes `Released` sends for every tracked hold/charge before clearing — Signal handlers fire newest-connection-first, so it cannot rely on `InputController`'s teardown ordering.

4. **Net remotes** (`src/shared/Net/NetDefs.luau`)
   - `CombatInput` (client → server, rate 20) carries `InputProtocol.InputRequest` — strict field whitelist; malformed or obsolete-generation requests are dropped silently with aggregated diagnostics.
   - `CombatInputResult` (server → client, rate 0) carries `InputProtocol.InputResult` with `verdict` (`Accepted` | `Denied` | `Buffered` | `Stale`) and typed `reason`; `gen` echoes the request's generation.
   - `DashSessionEnded` (server → client, rate 0) carries `{ requestSeq, variant, reason }` for non-`completed` dash session ends, so an early end (violation, cancel, stun, death) closes the matching predicted actuator (§10.8).

5. **CombatInputService** (`src/server/Services/CombatInputService.luau`)
   - `HandleRequest(player, payload)` is the single request pipeline (remote handler and direct callers): `InputProtocol.ValidateRequest` runs before any field is used (strict whitelist, bounded seq/gen, bounded vectors), malformed payloads are dropped silently with per-player aggregated warnings and sanitized audit entries, readiness (`PlayerService:IsReady`) yields a sanitized `NotReady` echo, a mismatched `gen` vs `Combatant.generation` is a silent obsolete-generation drop, and `InputResolver.IsSequenceValid` (bounded + exact wrap) gates `lastSeq`.
   - The record tracks `lastSeq`, `held` actions (set only on *accepted* begins), `charge` state, `combo` stage, an `InputBuffer` with per-entry scheduled expiries (`bufferExp` scheduler handles), and the currently `activeMove` phase.
   - `ResultSent` fires for every produced result — the observability seam for asynchronous outcomes (buffer flush/expiry) that bypass `HandleRequest`'s return value.
   - Resolves the concrete `moveId`:
     - `LightAttack` → `InputResolver.ResolveComboMove` over `M1_1..M1_5` (the `M1Combo` lockout is checked before resolving `M1_1`).
     - `HeavyAttack` / `Block` / `Parry` → `MoveRegistry.ResolveBasic`; dash actions (`Dodge`, `LongDash` — `DashDefs.IsDashAction`) → `MoveRegistry.ResolveDash(moveInput, action)` (`Dash_*` / `LongDash_*`, gated by `DashService:CanBegin`).
     - `TechniqueSlot1-4` → `MoveRegistry.ResolveSlot` against `DataService` `Abilities.Equipped`.
   - Checks `InputResolver.EvaluateCancel` to cancel an active move or buffers `bufferable` inputs when a cancel is not available. `CancelRule.requiresHit` rules (e.g. M1 Recovery→Dodge/Block) only allow the cancel after a damaging `Hit`.
   - **Replacement is transactional:** before interrupting the active move it runs `ActionService:CanReplace` (the same legality evaluator as `Authorize`, minus the transition check and reservation). A failed replacement denies the input and leaves the active move untouched — a silenced technique can no longer erase the running move. The buffer is not flushed while a `"cancelled"` move is being replaced.
   - Calls `ActionService:Authorize(combatant, def)` to reserve resources and confirm legality, then `CombatService:Execute(combatant, def, opts)` to run the move.
   - Buffered entries expire on a per-entry scheduled deadline. `LightAttack` entries live until the projected end of the currently running move plus `ActionDefs.BufferWindowSeconds` of grace (held moves project no end and keep the plain window), so a whiffed/blocked M1's longer `whiffRecovery` cannot outlive the buffer before the move-end flush. All other buffered actions keep the plain `receivedAt + BufferWindowSeconds` window: they have no mid-move consumer and execute only if the move ends inside it — a dodge buffered during a whiffed M1 expires to `Denied` before recovery ends rather than executing afterwards. Expiries are cancelled on pop/flush/clear. The buffer also flushes when `CombatService.MoveEnded` fires and the combatant returns to `Idle`. Replayed entries re-check `gen` against the live combatant at execution (the move-end flush and chain-point pop bypass `HandleRequest`'s generation gate), so a dead life's queued input can never act on the replacement.
   - `HandleReset` (the `CombatInputReset` remote path, Studio + active-test-run gated) runs one cleanup path: interrupt the runner (`"reset"`), cancel chain points, clear held/charge/buffer records. Cooldowns are preserved. `Released` inputs only release the held move they began (`InvalidRelease` otherwise), and a release deferred during `Blockstun` replays only once the *last* `Blockstun` handle is removed.

6. **ActionService** (`src/server/Services/ActionService.luau`)
   - All three entry points share one legality evaluator (`evaluateLegality`): `CombatantService:IsCurrent` (stale objects deny `"Stale"` before any state read), `PlayerService:IsReady`, `CombatantService:IsAlive`, `Abilities.Unlocked/Equipped` for techniques/ultimates, `StateService:CanAct`, `CanUseAbility` for techniques/ultimates, `CooldownService`, and affordability. `Authorize` additionally requires the `ActionStates.CanTransition` transition and upgrades affordability into a `ResourceService:ReserveCosts` reservation; `CanReplace` skips the transition (the running move still owns the state until `Interrupt` lands); `Precheck` skips the reservation side effect.

7. **CombatService** (`src/server/Services/CombatService.luau`)
   - `Execute(combatant, def, { direction, holdRatio, reservation })` is the pure execution path and commits in spend-first order: before committing it re-verifies the combatant is current/alive and that the reservation was issued for it (`Reservation:IsFor`); reservation `Commit` is then validated at the boundary before `StateService:TryTransition`, cooldown start, and `ActionRunner` run. A failed commit publishes nothing, and the whole post-commit prelude runs guarded — an orderly `runnerFailed` or a raise (`runnerError`) rolls back the spend, cooldown, state transition, status, impulses, and (only once the transition landed) any hitbox window, so the combatant is left exactly as before. `MoveStarted` fires only after the runner is live; `MoveEnded` never fires for a move that was never published. `onEnterActive` / `onEnterRecovery` / `onComplete` / `onCancel` carry a `didHit` flag.
   - `Release(combatant)` releases a held move (`Block`) via `ActionRunner.Release`.
   - `Interrupt(combatant, reason)` cancels the active move.
   - Only a `DamageReport` with `outcome == "Hit"` confirms a hit: `HitDetected` carries the outcome, `MoveEnded` reports `didHit`, and pull-to-target/hit-chaining/`requiresHit` cancels all key off the damaging outcome — Blocked/Parried/GuardBroken/Friendly/Invulnerable contact never confirms.
   - The `M1Combo` finisher lockout starts when `M1_5` reaches `Active` (inside `onEnterActive`), regardless of how the move later ends.
   - Movement impulses applied for a move (M1 step, pull, NPC dash) are retained and cancelled via `MovementService:CancelImpulse` when the move ends for any reason other than `completed`.
   - Hitbox windows are owned per attacker: `HitboxService:StartWindow` registers its handle before running the synchronous first query, so a parry/stun/death inside an `onHit` callback stops the loop immediately and no heartbeat is connected. `HitboxService:CancelActive(attacker)` cancels the live window for moves that die before the handle is handed back (the synchronous first-query case), and `runQuery` re-checks `active` after every callback.

### Shared input helpers

- **`ActionDefs`** (`src/shared/Input/ActionDefs.luau`) — defines every semantic action (`LightAttack`, `HeavyAttack`, `Block`, `Dodge`, `LongDash`, `Parry`, `TechniqueSlot1-4`) with `kind`, `state`, `bufferable`, `directional`, `comboWindow`, `sendDebounce`, and `directional`. Deep-frozen.
- **`ControlDefs`** (`src/shared/Input/ControlDefs.luau`) — default `kbm`/`pad`/`touch` bindings, reserved keys, `IsAllowed(device, keyName)`, the ordered `Devices` list, `OrderedAllowedKeys` (sorted allowed keys per device — the deterministic migration fallback order), and the pure helpers `SanitizeControls` (complete/well-shaped copy + issue list) and `BuildReverseMap` (deterministic key→action lookup + conflict report).
- **`InputProtocol`** (`src/shared/Combat/InputProtocol.luau`) — wire types, `DenialReason`, `Verdict`, `InputRequest`, `InputResult`, `MaxSeq`, the strict request whitelist, and `ValidateRequest` (validate-before-use).
- **`InputResolver`** (`src/shared/Combat/InputResolver.luau`) — pure combo/cancel/charge resolution plus bounded sequence validity. No services, no side effects.
- **`InputReconcile`** (`src/shared/Combat/InputReconcile.luau`) — pure client request state machine (`sent`/`buffered`/`accepted`/`denied`/`expired`) with terminal tombstones, obsolete-generation drops, and bounded retention.
- **`HoldTracker`** (`src/shared/Combat/HoldTracker.luau`) — pure held-LightAttack arm-boundary bookkeeping: `Arm(seq)`/`Release`/`VerdictCancels(seq)`; a verdict cancels the hold only for `seq >= armSeq`.
- **`InputBuffer`** (`src/shared/Input/InputBuffer.luau`) — server-side per-player priority queue of buffered inputs that can be flushed when the state returns to `Idle`; `TakeBySeq` supports per-entry scheduled expiry.
- **`MoveRegistry`** (`src/shared/Combat/MoveRegistry.luau`) — move definitions, `ResolveBasic`, `ResolveSlot`, `comboRules`, `cancelRules`, and `DEFAULT_EQUIPPED`.

### Data flow

1. Player presses `MouseButton1`.
2. `UserInputDriver` emits `RawInputBegan` → `InputController` maps it to `LightAttack` and emits `InputBegan`.
3. `CombatInputController` sees `LightAttack` is a `Tap`, allocates a new `seq`, and sends `CombatInput { action="LightAttack", phase="Began", direction }`.
4. `CombatInputService` validates the request and the `seq`, resolves the combo, checks cancel/buffer rules, then calls `ActionService:Authorize`.
5. `ActionService:Authorize` confirms the player is Ready, alive, not on cooldown, not stunned, can transition, and can reserve the resource cost, returning an uncommitted reservation.
6. `CombatInputService` calls `CombatService:Execute` with the reservation; `Execute` commits the resource, transitions to `Attacking`, starts `ActionRunner`, and plays the animation.
7. `CombatInputService` advances the combo counter, sets the `held` record, and fires `InputAccepted`.
8. The server sends `CombatInputResult { seq, action, verdict="Accepted", moveId, comboStage }` back to the client.

Player bindings persist in `Settings.Controls` (schema default from `ControlDefs.DEFAULTS`) and are written through `SettingsService:SetBinding` with whitelist and conflict checks. `AuditService` records state changes, status changes, data changes, combat inputs, and binding changes in an in-memory per-player ring buffer.

**Edge cases:** character added before Ready (impossible with auto-load off, guard anyway); death during active statuses (`StateService` listens to `CharacterDied` and `CombatInputController` clears holds on the client); leave with no character; stale `seq` is dropped and denied; charge can be feinted by a dash action (`Dodge`/`LongDash`) or `Block` during the hold, which clears the charge and attempts the new action; buffered inputs expire after `ActionDefs.BufferWindowSeconds` and are denied; a release lost to the input rate limiter is resent by the client a bounded number of times (repeat releases are `InvalidRelease`, never extra attacks); touch rebinding is rejected explicitly (`touchNotRebindable`) — touch buttons are fixed per-action UI, and `Settings.Controls.*.touch` keys are fixed defaults, not user bindings.

## 10.6 Camera

The stock Roblox PlayerModule camera (`CameraType.Custom`, `EnableMouseLockOption = true`) owns the base camera: third-person follow, look input (mouse/touch/pad), zoom, occlusion, shift lock, and `MouseBehavior`/`MouseIcon`/`RotationType`. Two project modules sit on top:

- **`client/Controllers/CameraController.luau`** — the loaded layer. Character lifecycle via `StateController.LocalCharacterAdded/Removing`, two `BindToRenderStep`s bracketing the stock `cameraRenderUpdate` (which binds at exactly `Enum.RenderPriority.Camera.Value`), and the public API. It is the only **project** module that writes `Workspace.CurrentCamera` properties — `CameraType` (`Scriptable` only while a mode wins), `CFrame`, `Focus` (scripted poses only), `FieldOfView` — and the only project module that writes `UserGameSettings.RotationType` (invariant 15). It never writes `MouseBehavior`/`MouseIconEnabled`/`MouseIcon`/`CameraSubject`.
- **`client/Controllers/Camera/CameraCore.luau`** — pure logic, no Roblox services or instances. Sections: `Defaults` (frozen tunables), `Math` (yaw↔planar basis, direction resolution, blend), `Effects` (handle-based mixer), `Modes` (priority stack). Every function takes explicit `now`/`dt`; testable without a live camera.

**Two orientations, kept separate:**

| Orientation | Definition | Used by |
|---|---|---|
| Control | yaw/pitch derived from the PRE-EFFECT camera pose; frozen while a scripted mode wins | `GetControlYaw`, `GetControlPitch`, `GetPlanarForward/Right`, `ResolveMovementDirection` — **gameplay intent** |
| Rendered | stock pose + mode + effects + blend, written to `CurrentCamera` | `GetRenderedCFrame`, `GetStockBaseCFrame` — presentation/diagnostic only |

Character facing: `FacingController` requests camera-relative facing via `CameraController:RequestCameraRelativeFacing(reason)` while the local state is `Blocking`. The `RotationType` write is set-once/restore-once (never per-frame): the first request saves the current value and sets `CameraRelative`; when the last handle cancels it restores the saved value **only if the current value is still the one it wrote** — if the stock camera changed it meanwhile (e.g. shift lock toggled mid-block), the new value is left alone. Stock `CameraUtils.restoreRotationType()` has the same ownership semantics, so the two never fight. No gameplay code writes the root transform.

**Two render steps, one frame pipeline:**
1. `JJKCameraPre` (`Camera.Value - 1`): if the camera is `Custom`, restore `cam.CFrame = _stockBase` (the clean pose the stock camera produced last frame). Required because stock `BaseCamera` integrates rotation input from `CurrentCamera.CFrame` — a leftover effect euler would be adopted as its new orientation and drift the camera.
2. `JJKCameraPost` (`Camera.Value + 1`): `winner check / blend start → if a mode wins: CameraType = Scriptable + mode pose → else CameraType = Custom + read the fresh stock CFrame/Focus, save _stockBase, derive control yaw/pitch → + position effects → + rotation effects → FOV = base + effects → blend toward the live pose → write CFrame (+ Focus when scripted) and FieldOfView`.

**Contracts:**
- `MoveInput` is `Vector2` in input space (X right, Y forward; analog 0..1). `InputController:GetMoveInput()` is the single source (ControlModule `GetMoveVector`, polling fallback).
- `ResolveMovementDirection(moveInput): Vector3` returns a world-space planar unit direction; zero input → camera-planar forward. `CombatInputController` sends this for all `directional` actions; `Dodge` accepts backward directions server-side (backdash keeps facing).
- All times are real (unscaled) seconds. Effects use `fadeIn`/`hold`/`fadeOut`; modes use `blendIn`/`blendOut` transitions. Cancel fades from the current weight — never restores a captured value.
- Modes: highest priority wins, ties → most recent push; `pose` returning `nil` auto-cancels with `onInterrupted`; blends always target the **live** pose. `CameraMode.allowLookInput` is retained for API compatibility but has no runtime effect — while a mode wins the camera is `Scriptable`, so stock look input is implicitly suppressed.
- Shift lock is the **stock** Roblox feature: `StarterPlayer.EnableMouseLockOption = true` builds the stock `MouseLockController`, and `LeftShift`/`RightShift` stay reserved in `ControlDefs`. `Settings.Camera.ShiftLockEnabled` remains in the schema but is dormant (nothing reads or writes it; invariant 9 forbids removal), and the `SetCameraSetting` remote + `SettingsService`/`SettingsController` path is likewise dormant.
- Effects compose per-channel with bounds (FOV ±[−20,40], offsets ≤3 studs, rotation ≤(15,15,20)°, shake ≤1.5 studs/8°, 32-effect cap); non-persistent effects are invalidated on respawn via `CharacterGenerationChanged`.

## 10.7 Combat Rules: Policy, Defense, Damage

- **`CombatPolicy`** (`shared/Combat/CombatPolicy.luau`) is the pure can-harm authority called by `DamageService:CanDamage`. Players may always damage other players (FFA); same-faction non-players and owner↔summon relationships are `Friendly`; self is `Invalid`. Party/PvE rules extend here — never inline faction checks in services.
- **`DefenseDefs` / `DefenseMath`** (`shared/Combat/`) own directional defense: blocking and parry only stop hits inside a 120° frontal cone (`IsFrontal` projects the attacker's impact direction against the defender's look on the horizontal plane). Move data carries `blockable`, `guardBreak` (blockProperty) and `blockstun` (damageProfile).
- **Damage outcomes** (`DamageService:Apply` order): `Invulnerable` → `Parried` (parryable frontal hit while `Parrying`, posture damage to attacker) → unparryable hits fall straight through to `Hit` even while `Parrying` → `blockable == false` or rear attacks bypass the block (`Hit`, full damage, and a rear hit breaks the block via `StateService:ForceIdle`) → `GuardBroken` (`guardBreak` moves, e.g. fully charged `Heavy`) → `Blocked` (frontal: `guardDamage` to posture, chip via `chipDamagePct`, `Blockstun` status for the authored duration) → else `Hit` (health + `postureDamage` are separate meters).
- **Statuses:** `Guarding` (Block active; `magnitude` 0.5 feeds the movement pipeline so blocking moves at 50% speed), `Blockstun` (`blocksActions`, duration from the attacker's `blockstun`), `Parrying`, `Invulnerable` — all applied/removed only through `StateService`.
- `Technique4` is `blockable = false`; `Heavy` only guard-breaks at full charge (`heavy.minChargeRatio` gates knockback/ragdoll and scales hitstun below threshold).

## 10.8 Dash

Dash is a predicted, camera-steered movement action with server authority. Two semantic actions share the one pipeline: `Dodge` (fast/short) and `LongDash` (slower/longer). `DashDefs.Actions` maps each action to its directional variant family and `DashDefs.IsDashAction` replaces every "is this a dash input" check:

- **`DashDefs` / `DashMath`** (`shared/Movement/`) — six variants in one flat table: `Forward`/`Side`/`Back` (70/0.23s, 65/0.20s/0.15s invuln, 60/0.17s/0.12s invuln) for `Dodge`, and `LongForward`/`LongSide`/`LongBack` (40/0.75s, 38/0.70s/0.15s invuln, 36/0.65s/0.12s invuln) for `LongDash`; per-variant `startup` (windup before the dash drives), `maxTurnRateDeg` and `cooldown`, one shared `DashGroup` cooldown, `MaxAirDashes = 1` (reset on landing), decel timing, and validation slack. `DashMath` is pure: direction split (45° cones in input space, shared by both families), `ResolveVariant(moveInput, action)` mapping direction → the action's family, local→world direction projection, clamped steering, max-displacement and decel curves, and the `CanPredict` eligibility mirror. `DashReconcile` is the pure per-request lifecycle (request `seq` → `sent`/`predicted`/`confirmed`/`buffered`/`finished`) the controller uses to match every verdict, acceptance, and server-ended message to exactly one request.
- **Moves:** `Dodge` resolves via `MoveRegistry.ResolveDash(moveInput, "Dodge")` to `Dash_Forward`/`Dash_Side`/`Dash_Back`; `LongDash` resolves to `LongDash_Forward`/`LongDash_Side`/`LongDash_Back` (same `actionState = Dodging`, `dash = { variant = ... }`, per-variant `startup`, shared `Recovery`). `Active→LightAttack` cancel allows M1 to interrupt a dash, and every move that can cancel into `Dodge` (Block Active, M1 Recovery on hit) can also cancel into `LongDash`.
- **`DashService`** (server) owns sessions: `CanBegin` (group cooldown, air-dash count), `Begin` (session record incl. the request `seq` threaded from `CombatInputService` through `CombatService:Execute`, `DashVariant` attribute, group cooldown, `MovementService` impulse for NPC combatants), `End` (impulse cancel, attribute clear, and for player combatants a `DashSessionEnded` owner-only remote `{ requestSeq, variant, reason }` for every reason except `"completed"`), and per-heartbeat path validation — each step is checked continuously, not just at session end: `DashMath.StepAllowed` bounds per-sample displacement by variant speed × dt + slack, `DashMath.WithinTurnBudget` bounds cumulative steering off the captured `initialDir` cone (`maxTurnRateDeg`), and a `SpatialQueryService` raycast between samples flags obstructions; `ImpulseApplied`/`KnockbackApplied` mutes sampling while external displacement runs. Any violation (`displacement`/`step`/`steering`/`obstruction`) is corrected (root CFrame restored to the last accepted sample), ended with reason `"violation"` (before `DashViolated` fires so the end reason and client message stay "violation"), and interrupted via `DashViolated` (CombatService cancels the move; `MovementValidationService` adds anomaly score). `DashService` writes a root `CFrame` only to correct a validated dash-session violation — one of exactly three sanctioned server root writers alongside `RagdollService` (recovery `PivotTo`) and `MovementService` (root velocity + `Teleport`); invariant 2.
- **`DashController`** (client) predicts movement locally: on any dash `CombatInput` request (`Dodge` or `LongDash`) it parents a planar `LinearVelocity` (`MaxAxesForce` zero on Y) to the root, holds `VectorVelocity` at zero through the variant's `startup` (the committed windup), then steers it each `PreSimulation` step from the stored input-space direction projected through `CameraController`'s planar basis. Every dash request is tracked by a `DashReconcile` state machine (`sent → predicted → confirmed | buffered → finished`); verdicts only affect the request `seq` they belong to — a second dash's denial never rewinds the first, and a late acceptance never replays a finished prediction.
  - **Prediction eligibility:** `DashMath.CanPredict` mirrors the server checks the client can see — prediction runs only while `ActionState` is `Idle` or `Blocking` (Block's `Active→Dodge`/`Active→LongDash` cancels are unconditional), with no `Stunned`/`Ragdolled`/`Blockstun` status, outside the mirrored group and per-variant cooldowns (refreshed at acceptance so local timers stay conservative under latency), and within the air-dash budget. Ineligible requests are still sent — queued locally — and start physically only on an `Accepted` verdict.
  - **Reconciliation:** a `Buffered` or `Denied` verdict matching a *live predicted* session rewinds the root on the horizontal plane only (height is never rolled back) and refunds the mirrored cooldowns + air-dash charge so a denied prediction never burns them; `"Timeout"`/`"Reset"` stop without rewinding or refunding; `DashSessionEnded` hard-stops on `"violation"` (the server already corrected the root) and decelerates on any other early end. Natural ends and M1-confirmed/`Stunned` interruptions hand off through the `DashDefs.DecelSeconds` decel ramp; `Ragdolled` hard-stops. The session tracks the velocity it actually applied and removes exactly that contribution (`DashMath.RemoveContribution`) on stop, preserving unrelated velocity (e.g. a knockback that landed mid-dash). A verdict for a superseded or newer-epoch request is ignored — a late denial can never rewind a dash that began after it. It is the only client module that writes root velocity, and only during a predicted dash session.
- **`MovementValidationService`** (server) is the passive movement authority: per ready player it keeps a generation-scoped trusted anchor (all validation state is keyed `combatant.id` + generation — ids collide across respawns), samples a `PositionHistoryWindowSeconds` ring on the unscaled clock, and scores sustained speed against `expected = baseExpected + exemption + platformCarry` (moving-platform carry is raycast-measured under the root). Excess speed accrues `AnomalyScore` (decaying per second; `AnomalyScoreThreshold` breaches warn); an impossible step or a window displacement over `ImpossibleDisplacementThreshold` fires `MovementService:Teleport` back to the anchor (bounded by `MinCorrectionIntervalSeconds`, horizontal velocity zeroed). Every anchor rebase — exemptions ending, `Teleported` events, corrections themselves — also clears the frozen-anchor window (`_frozenSince`); without that, a freeze that outlived `CorrectionSettleSeconds` would be re-armed by `correcting` each eval and the violation could never clear (a permanent correction loop until leave/respawn — observed live pre-fix). Exemptions exempt each dash/impulse/knockback/ragdoll for its own window (`duration + DodgeExemptionWindowSeconds` for dashes via `DashStarted`); overlapping exemptions honour the max active speed. Expected base speed holds the previous peak for `SpeedDecreaseGraceSeconds` after a decrease (WalkSpeed replication lag on the client-owned Humanoid), and sustained-speed scoring is skipped on windows shorter than `MinSustainedWindowSeconds` (exemption rebases leave only noise). Legitimate dashes never accrue anomaly score.
  - **Trusted-anchor promotion** is where enforcement lives: the anchor only advances on a *plausible* step — implied speed (`stepDisplacement/stepDt`) inside the sustained bound and the absolute gap under a hard cap (`expected × PlausibleStepDtCapSeconds + PromotionSlackStuds`) — and is frozen while a correction settles (`CorrectionSettleSeconds`) or the evaluator is scoring. Client teleport writes replicate as a server-smoothed slide whose small per-frame steps look individually plausible, so the freeze is what stops the anchor chasing the cheat; a gap that stays implausible past `FrozenAnchorViolationSeconds` is itself a violation and is corrected to the last verified position. `/mvs` (Studio DebugService) dumps live diagnostics.

## 10.9 Health & Death

`HealthService` is the sole authority for health, maximum health, and posture, and the only writer of `Humanoid.Health`/`Humanoid.MaxHealth` — the humanoid value is a write-only engine mirror that other systems may read but never write. `CombatantService:MarkDied` is the single idempotent death funnel feeding `CombatantDied` (strict first-source-wins: the first call fixes attribution and emits the only notification): player deaths arrive via `CharacterService` (`Humanoid.Died` on player characters); deaths of registered non-player combatants arrive via a `Humanoid.Died` connection `CombatantService` owns on the registered model; and `HealthService`'s heartbeat reconcile backstops environmental death (`humanoid.Health <= 0` with no recorded death → `MarkDied`) and re-mirrors drift (a living combatant whose `humanoid.Health` diverges from the record is corrected and logged — divergence means an unauthorized writer). The default Roblox `Health` regeneration script is suppressed by a same-named `StarterCharacterScripts.Health` override; any future regeneration is a `HealthService` feature on the gameplay clock.

**Contracts:**

- **Liveness is consistent.** `HealthService` writes the humanoid mirror *before* `MarkDied`, and `CombatantService:IsAlive` is false once `_dead` is set — inside `CombatantDied` callbacks a combatant can never report both alive and dead. `onCombatantDied` mirrors `Health = 0` immediately for `MarkDied` calls on positive-health humanoids.
- **Mutation APIs.** `Reset`, `TakeDamage`, `Heal`, `SetMaxHealth` (clamps `current`, mirrors `MaxHealth` + `Health`), `DamagePosture`, `ResetPosture`. All reject NaN/inf/negative input via `Guard` + explicit error, and all are logged no-ops on a stale combatant object (a prior generation sharing the id — invariant 19). A missing record is never silently created for an engine-dead humanoid — the death funnels through `MarkDied` instead of resurrecting the mirror. A dead combatant cannot be healed, and damage on a dead record is a no-op.
- **NPC removal.** `CombatantService` also connects `model.Destroying` on registered non-player combatants → `Deregister`, so a removed NPC model cannot leak registry/index/connection entries or the id-keyed health/resource records. Explicit despawns call `Deregister` directly.
- **Resource records share the staleness rule.** `ResourceService` mutations (`Set`, `Reset`, `RecalculateCaps`, `Restore`, `RestoreCosts`, `ReserveCosts`) are logged no-ops on stale combatant objects; reads stay id-keyed.
- **Regeneration queue dedup** (`ResourceService`): membership is token-identity — `_regenSet[id][resourceType]` names the *live* `_regenList` token, so exactly one active regen entry exists per combatant-record/resource. A dequeue leaves the old token to die on the next heartbeat's identity check; obsolete tokens are dropped without clearing a newer token's membership, so record replacement can never stop the new record's regeneration.

## 10.10 Clock domains

`docs/TIME_POLICY.md` is the contract. Two runtime domains: the **gameplay clock** (`TimeService:GetMonotonic()`, `Heartbeat` scaled dt) drives statuses, cooldowns, resource regen, move phases (`ActionRunner`/`Scheduler`), hitbox windows, input buffer/charge/combo timing, respawn, and ragdoll session durations. The **real clock** (`TimeService:GetUnscaled()`, `os.clock()`, raw dt) drives anything that times real physical motion — dash session timing and displacement bounds, `MovementService` impulse/knockback lifetimes — plus anti-cheat, rate limits, input debounces, playtime, and every client clock. Never compare an `os.clock` timestamp with a gameplay-clock timestamp; client timestamps never cross the wire (the server stamps receipt times on its own clock). `SetTimeScale` is dev/debug only — slow-mo is not a shipping feature.

`Scheduler` wraps the pure `shared/Framework/TaskQueue.luau` core (injected gameplay clock, drained once per `TimeService.Heartbeat`). Queue contract: callbacks are non-yielding (a suspended callback is logged and finishes off-queue while the drain continues; yield-detection is enforced by running each callback on its own coroutine), one drain executes at most `TaskQueue.DEFAULT_MAX_PER_DRAIN` tasks, tasks scheduled mid-drain are deferred to the next drain, and repeating tasks coalesce missed beats into one fire with the next beat at the first scheduled time after `now`. Cancellation is generation-safe — `Schedule`/`ScheduleRepeating` return an opaque `Handle` for `Cancel(handle)`, `Unschedule(id)` cancels the current holder, and `ownerTrove` cleanups target their own instance and detach on completion/cancel/replace. `GetDiagnostics()` exposes a read-only snapshot (pending/deferred/repeating/ownerRefs/last-drain counts); `TimerService:GetDiagnostics()` and `TagService:GetDiagnostics()` report owner/instance counts. Per-API zero-duration semantics are tabulated in `docs/TIME_POLICY.md` — `nil` is the explicit indefinite form for statuses/tags and `0` errors there; zero remains intentional elsewhere (skipped move phases, no-op hitboxes, no-lockout cooldowns). `CharacterService`'s respawn callback dispatches the engine-async `LoadCharacterAsync` via `task.spawn` off the timing queue.

## 11. Debugging: DebugService (Studio-only)

Runs only when `RunService:IsStudio()`. Provides chat commands for manual verification: `/state <name>`, `/stun <seconds>`, `/slow <mult> <seconds>`, `/root <seconds>`, `/unstatus`, `/addyen <n>`, `/data <section>` (prints), `/statuses`, `/audit [n]`, `/bind <action> <device> <key>`, `/controls`, `/addxp <n>`, `/level`, `/allocate <stat>`, `/stats`, `/additem <id> [n]`, `/removeitem <id> [n]`, `/useitem <id>`, `/inv`, `/canequip <id>`, `/cd <key> <seconds>`, `/resources`, `/spend <type> <amount>`, `/restore <type> <amount>`, `/setresource <type> <amount>`, `/resetresources`, `/test [all|shared|server|client]` (the only TestEZ entry point — queues and serializes suites via `TestService`), `/loglevel <level>` (log floor for dash/movement diagnostics), `/mvs` (dumps `MovementValidationService` readiness, trusted anchor, anomaly score, last eval, and recent large-step eval events for the local player). This is how SWE 1.7 and the user manually verify all phases. Not a public API for other systems; permanently Studio-gated.

## 12. Dependency Graph & Initialization Order

```
            ┌────────────┐
            │   Loader   │  (framework, no deps)
            └─────┬──────┘
        Net.Init  │  (creates all remotes from NetDefs)
                  ▼
   DataService ────────────── (deps: none)
        ▲
        │
   PlayerService ──────────── (deps: DataService)
        ▲            ▲
        │            │
   CharacterService  │─────── (deps: PlayerService)
        ▲            │
        │            │
   StateService ───────────── (deps: PlayerService, CharacterService)
        ▲
        │
   DebugService ───────────── (deps: DataService, StateService, CharacterService)
```

Topological init order: `DataService → PlayerService → CharacterService/CooldownService/StatService → StateService/ProgressionService → SettingsService/ActionService/AuditService → MovementService → MovementValidationService → CombatInputService → CombatantService → ItemService → ResourceService → CollisionService/CombatService → AnimationService → DebugService`. The exact order among leaf services is determined by `Dependencies`.
Client: `DataController → SettingsController/StateController → InputController → CameraController/ResourceController → CombatInputController → ControlController/TouchControlsController` (alphabetical tie-break within each layer). `InputController` depends on `StateController` so character teardown flushes held presses. `CombatInputController` depends on `CameraController` for `ResolveMovementDirection`; `CameraController` depends only on `StateController` lifecycle signals. `StatController` and `ItemController` (if present) are leaves that read replicated data.

Future systems slot in as leaves: e.g. `CombatService (deps: PlayerService, StateService, CharacterService)`. **Core services never depend on gameplay services** — the dependency arrows only point downward toward the core.

## 13. Data Flow Walkthroughs

**Join (startup):** All service `OnInit`s run first, wiring every `PlayerReady`/`PlayerLeaving`/`CharacterSpawned`/`CharacterDied` listener. Then `PlayerService.OnStart` connects `PlayerAdded`/`PlayerRemoving` and begins processing players. **Join (per player):** `PlayerAdded` → PlayerService → `DataService:LoadProfileAsync` (session lock → Reconcile → Migrations → Meta stamps) → initial `DataSync` to client → `PlayerReady` fires → StateService creates state record (Idle) → CharacterService spawns character → `MovementService` applies movement values and `CombatInputService` initializes the input record → attributes mirrored → client DataController/StateController populate → UI (future) renders from DataController.

**A future ability damages and stuns someone:** Client fires `AbilityRequest` → Net rate-limits + Guard validates → future AbilityService checks `DataService:Get(attacker,"Abilities")` (unlocked?) + future CooldownService + `StateService:TryTransition(attacker,"UsingAbility")` → on hit validation, calls `StateService:ApplyStatus(victim,"Stunned",{duration=1.5,source="Ability:CursedStrike"})` → StateService forces victim Idle, sets attributes, applies movement lock → both clients see attribute changes → FX event fired via a dedicated remote. At no point did AbilityService touch profiles, Humanoids, or state tables directly.

**Data change:** Any service calls `DataService:Update(player,"Currency",fn)` → mutator runs on a clone → commit → `DataChanged` fires → section re-synced via `DataSync` → DataController `Observe` callbacks run → UI updates.

**Leave:** PlayerRemoving → PlayerService marks the player `Leaving`/non-ready → fires `PlayerLeaving` synchronously → StateService destroys the state record, CharacterService clears refs, playtime written via one last `Update` → `DataService.ReleaseProfile` (always last) → `Net.ClearPlayer`; ProfileStore saves + unlocks the session (its internal BindToClose is the only shutdown persistence path).

## 14. Security Model

- **Authority:** all state transitions, data writes, damage, statuses, and resource changes happen on the server. The client renders and *requests*.
- **Remotes:** exist only via NetDefs; every client-fireable remote has a rate limit; `rate = 0` remotes drop and log any client fire; all handler args pass Guard before use; handlers are pcall-wrapped.
- **Data:** clients receive only their own whitelisted sections; `Meta` and future sensitive fields never replicate; clients can't request arbitrary reads.
- **State:** attributes are server-written; client writes to attributes do not replicate and are ignored by the server.
- **Assume-hostile checklist for every future remote handler:** wrong types? absurd magnitudes? impossible frequency? player not Ready? player dead? state doesn't allow the action? Deny silently + log — never trust, never crash.

## 15. Extensibility Map (how future systems plug in)

| Future system | Integrates by | Must not |
|---|---|---|
| New moves / combos / techniques | New `MoveDef` entries in `MoveRegistry` (+ `ActionDefs`/`ControlDefs`/`NetDefs` only if a new semantic action is needed); outcomes flow through `DamageService`/`CombatPolicy` | Fork a second combat pipeline; touch Humanoid, profiles, or state internals |
| Hit detection | `HitboxService` windows driven by `CombatService` (spatial queries + `canHitTarget` via `DamageService:CanDamage`) | Trust client hit lists |
| Abilities | `AbilityService` + per-ability modules under a shared definition schema; reads unlocks via `DataService:Get` | Store runtime cooldowns in persistent data |
| Cooldowns | `CooldownService` (pure runtime, per-player keyed timers) | Persist; live inside AbilityService |
| Cursed energy / resources | `ResourceService` (runtime pools; base caps in V1, stat-derived caps later); replicated via `ResourceSync` to the owner only | Reuse DataSync; trust client-sent values |
| Progression / leveling | `ProgressionService` owns XP/level *rules*, writes via `DataService:Update`/`UpdateMulti` (level-ups commit Progression + Stats atomically) | Put level-up logic inside DataService |
| Stats | `StatService` computes derived stats (schema section already reserved) | Let other systems read raw allocations |
| Inventory / quests | Own services + new schema sections (+ migration if reshaping) | Invent second persistence paths |
| NPCs / bosses | `NPCService`; NPC combat reuses the same StateService/hit pipeline where possible | Fork a parallel state system |
| Domains / interiors / clashes | `DomainService`; interiors are pre-built or streamed areas; participants get statuses (e.g. `SureHit`) and forced transitions via the same StateService APIs | Bypass state/status pipeline |
| Animations / FX | `AnimationService` loads and plays tracks by key; future `CombatService` calls `AnimationService:Play(combatant, key)`; dedicated FX remotes for visual effects | Derive hitbox or gameplay timing from animation playback; bypass `AnimationService` for move animations |
| Ragdoll / launch physics | `RagdollService` (server, authoritative session/state/knockback/recovery) + `RagdollVisualsController` (client, local `Motor6D`/BallSocket articulation via `RagdollRig`) + `RagdollController` (local `Humanoid` mirror). `RagdollService:Request` from combat code; constraints prebuilt at `CombatantRegistered`; reuses `Ragdolled` status, `RagdollType`/`RagdollJointMask` attributes, `Combatant` model tag, and `Ragdoll` collision group. Tier `Partial` is articulation-only: it writes the ragdoll attributes and optional knockback but makes no humanoid-physics, massless, limb-collision, status, or network-ownership changes — locomotion is unaffected | Mutate `Humanoid` physics state outside `RagdollService`/`RagdollController`; toggle `Motor6D.Enabled`/ragdoll constraints outside `RagdollVisualsController`; create custom physics ownership or collision-group APIs; derive gameplay truth from client limb physics |
| Camera behavior (effects, cinematics) | `CameraController` handles: `PushMode`/`StartCinematic` (priority + blend + masks), `AddFOVEffect`/`AddOffset`/`AddRotation`/`Shake`/`Impulse`/`Recoil` (bounded, generation-scoped), runtime setters | Write `Workspace.CurrentCamera`, `MouseBehavior`, or `RotationType` anywhere else; use `GetRenderedCFrame` for gameplay intent; have the server read client camera state |
| Character-facing | Implemented: `FacingController` holds a `RequestCameraRelativeFacing` handle while `Blocking`; `CameraController` writes `RotationType` set-once/restore-once (stock shift lock writes it too, via its own save/restore). A future custom facing controller consuming `GetControlYaw()` would still require amending invariant 2 (`RagdollController` writes `AutoRotate`) | Rotate the character root from `CameraController`; write `RotationType`/`AutoRotate` elsewhere |
| Dash | Implemented: `DashService` sessions + `DashController` prediction/steering shared by the `Dodge` and `LongDash` semantic actions via `DashDefs.Actions` (§10.8). Forward-dash strike, ragdoll escape, and further variants plug in as new `MoveDef`s/`DashDefs` entries | A second client velocity writer; trusting client dash displacement |
| Lock-on / death / spectator cameras | New `CameraMode` entries pushed via `PushMode` with their own `pose` function | Bypass the mode stack or write camera state directly |
| Camera settings persistence | `Settings.Camera` exists (schema v2, additive): `ShiftLockEnabled` whitelisted in `PlayerDataSchema.CAMERA_SETTING_KEYS`, written via `SetCameraSetting` remote → `SettingsService` → `DataService:Update`. **Currently dormant** — shift lock is the stock feature and nothing writes camera settings today. Additional keys (sensitivity/FOV/...) extend the whitelist additively | A second persistence path |
| UI | Client-only, reads DataController/StateController observers exclusively | Fire remotes directly (goes through controllers) |
| Parties / matchmaking | `PartyService` (runtime) + TeleportService later; ProfileStore session locking already protects cross-server data | Share profiles across servers |

The universal pattern: **new service + (optionally) new schema section + new NetDefs entries + listen to PlayerReady/PlayerLeaving.** If a new feature seems to require editing Loader, Net, DataService internals, or StateService internals, the design is wrong — stop and reconsider (or add a *generic* extension point, not a special case).

## 16. Testing Strategy

1. **Unit tests (TestEZ)** for pure logic: Migrations (every version → current), ActionStates/ActionDefs/ControlDefs integrity, Guard + Sanity validators, Loader topo-sort (cycle detection). Specs live under `src/specs/{shared,server,client}` (see §4). **Tests never run automatically on Play.** The single entry point is the Studio-only `/test [all|shared|server|client]` chat command (`DebugService` → `TestService:RequestRun`); requests are FIFO-queued and suites run serialized (shared → server → client via the `RunClientTests`/`ClientTestResults` remotes). The runner snapshots and restores the log level and `TimeService` scale on the server, and live input, root anchoring, and `owner = "spec"` camera state on the client — even when a spec fails. **Client-suite caveat:** camera-mode specs drive the live render loop; with rendering suspended (locked screen / occluded window → `RenderStepped` stops firing entirely) those specs time out — an environmental flake, not a product defect. Run `/test client` with the Studio window visible and focused.
2. **Manual verification via DebugService** — each SWE_SPEC phase ends with a scripted manual checklist (documented in the spec) run in Studio Play mode.
3. **Multi-client tests** — Studio "2 Players" test server for replication checks (attributes visible on other clients, data NOT leaked to other clients).
4. Post-foundation, every new gameplay system must ship with unit tests for its pure logic and a DebugService command for manual testing.

## 17. Architectural Invariants (NEVER violate)

1. Only `DataService` touches ProfileStore/profiles. All writes go through `DataService:Update`. No other persistence path may ever be created.
2. Only `StateService` mutates action states and statuses at runtime. Only `RagdollService` applies or removes the `Ragdolled` status and owns ragdoll sessions (humanoid physics state, collision group, knockback, network ownership, recovery); the server never toggles `Motor6D.Enabled` or ragdoll-constraint `Enabled` — limb articulation is client-side presentation. Only `RagdollVisualsController` (client) may toggle `Motor6D.Enabled` or ragdoll-constraint `Enabled`, and only locally, driven by the replicated `RagdollType`/`RagdollJointMask` attributes; it must never touch `Humanoid` state, root transforms, attributes, or remotes. `RagdollController` may mirror the local `Humanoid` physics state (`PlatformStand`, `AutoRotate`, `SetStateEnabled`, `ChangeState`) for the client-owned character. Only `MovementService` mutates `Humanoid`/`ControllerManager` movement properties at runtime (`WalkSpeed`, `JumpHeight`, `JumpPower`, `MaxSlopeAngle`). `CharacterService` spawns the character and fires `CharacterSpawned` but does **not** set `WalkSpeed`, `JumpHeight`, or `MaxSlopeAngle`. `StateService` publishes `MovementModifiersChanged`; `StatService` publishes `DerivedStatsChanged`; `MovementService` is the only module that writes computed movement values to the `Humanoid`. Dash carve-outs: `DashController` (client) is the only client module that writes root velocity (`LinearVelocity`/`AssemblyLinearVelocity`), and only for the local character during a predicted dash session. **Server root writes are closed under this list** — no other server module may write a root `CFrame`/`PivotTo` or root velocity: `DashService` writes a root `CFrame` only to correct a validated dash-session violation; `RagdollService` calls `model:PivotTo` only for ragdoll recovery upright; `MovementService` is the only writer of root velocity (`AssemblyLinearVelocity` impulses/knockback) and the only authorized-teleport entry (`MovementService:Teleport`, which fires `Teleported` so `MovementValidationService` can rebase its history). Any new root writer requires amending this invariant first. `RagdollService` tier `Partial` is articulation-only: it writes `RagdollType`/`RagdollJointMask` attributes and optional knockback, but no humanoid-physics, massless, limb-collision, `Ragdolled`-status, or network-ownership changes.
3. Only `PlayerService` connects `PlayerAdded`/`PlayerRemoving`; only `CharacterService` connects `CharacterAdded`/`Died` for player characters. `CombatantService` connects `Humanoid.Died` only on registered non-player combatant models. Everything else uses their signals. On the client, only `StateController` connects `LocalPlayer.CharacterAdded`/`CharacterRemoving`; other client controllers use `StateController.LocalCharacterAdded`/`LocalCharacterRemoving`.
4. All remotes are declared in `NetDefs` and accessed through `Net`. Never `Instance.new("Remote*")` elsewhere. Never `InvokeClient`.
5. Every server-side remote handler validates all arguments with `Guard` and checks player readiness/permissions before acting.
6. The server is authoritative for all gameplay outcomes. Client input is a request, never a result.
7. Services/controllers expose behavior only via public methods and Signals. Never read or write another module's internal tables.
8. `OnInit` never yields. Cross-service calls that need initialized state happen in `OnStart` or later. All `PlayerReady`, `PlayerLeaving`, `CharacterSpawned`, and `CharacterDied` subscriptions must be connected in `OnInit`.
9. Never rename/repurpose persistent schema keys. Additive changes reconcile; shape changes require a version bump + migration.
10. Every per-player resource is cleaned up on `PlayerLeaving` (use Trove). No leaks.
11. Every module starts with `--!strict` and passes type checking.
12. Client code never requires server modules; shared modules never require client/server modules.
13. Core framework files (Loader, Net, Guard, DataService/StateService internals) are never special-cased for a feature.
14. Vendored `ProfileStore.luau` is never modified.
15. The stock Roblox PlayerModule camera (`CameraType.Custom`) owns the base pose, zoom, occlusion, look input, shift lock, and `UserInputService.MouseBehavior`/`MouseIconEnabled`/`MouseIcon` — no project module may write those. Only `CameraController` writes `Workspace.CurrentCamera` properties (`CameraType` — `Scriptable` only while a camera mode is active — `CFrame`, `Focus`, `FieldOfView`) and `UserGameSettings.RotationType` (set-once/restore for camera-relative facing). All camera behavior is requested through its API/handles; the rendered pose is never a source of gameplay truth.
16. `PlayerService` marks a player `Leaving` and non-ready the instant `PlayerRemoving` is observed — before `PlayerLeaving` fires. `PlayerLeaving` is a synchronous teardown signal: listeners must not yield (a yielding listener forfeits ordering and its final-write window — `Signal:Fire` does not await yielded listeners). Final writes during leave are `DataService:Update` calls made while `DataService:IsLoaded` is still true (leave listeners and `PlayerService`'s own teardown such as playtime). Shutdown persistence is owned solely by ProfileStore's internal `BindToClose`; never add a competing one.
17. `HealthService` is the sole authority for `Health`/`MaxHealth`/posture and the only writer of `Humanoid.Health`/`Humanoid.MaxHealth` (a write-only mirror). All deaths funnel through `CombatantService:MarkDied` (idempotent, first source wins) → `CombatantDied`. The default Roblox `Health` regeneration script is suppressed by the `StarterCharacterScripts.Health` override; any future regeneration is a `HealthService` feature on the gameplay clock.
18. Clock domains (`docs/TIME_POLICY.md`): `TimeService:GetMonotonic()`/`Heartbeat` scaled dt is the gameplay clock (statuses, cooldowns, resource regen, move phases, hitbox windows, input buffer/charge/combo timing, respawn, ragdoll session durations). `TimeService:GetUnscaled()`/`os.clock()` is the real clock — anything timing real physical motion (dash session timing/bounds, impulse/knockback lifetimes), anti-cheat, rate limits, debounces, playtime, and all client clocks. Never compare an `os.clock` timestamp with a gameplay-clock timestamp; client timestamps never cross the wire — the server stamps receipt times on its own clock. `SetTimeScale` is dev/debug only. Scheduler callbacks must not yield — dispatch yielding/async engine work (e.g. `LoadCharacterAsync`) via `task.spawn` off the timing queue.
