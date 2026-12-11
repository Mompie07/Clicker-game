# SWE 1.7 Implementation Specification

Step-by-step build instructions for the foundation described in `docs/ARCHITECTURE.md`.

**Rules for you (the implementation agent):**
- Read `docs/ARCHITECTURE.md` fully before starting. It is the source of truth. If this spec and that document ever conflict, ARCHITECTURE.md wins.
- The invariants in ARCHITECTURE.md §17 / `AGENTS.md` are absolute. Do not violate them "temporarily".
- Complete phases **in order**. Do not start a phase until the previous phase's acceptance criteria all pass.
- Do not add features beyond this spec. No combat, no abilities, no UI frameworks. The deliverable is the skeleton only.
- Do not invent new dependencies. Only the packages listed in Phase 0.
- Every module: `--!strict` at the top, typed public API, no `wait()` (use `task.wait`), no `spawn` (use `task.spawn`).
- Keep `init.server.luau` / `init.client.luau` as thin bootstrappers (≤ ~20 lines).
- If something in the spec is impossible or contradictory, STOP and report it instead of improvising a workaround.

---

## As-Built Notes

This spec was used to bootstrap the foundation. Many phases are now implemented; the code is the source of truth, followed by `docs/ARCHITECTURE.md`. Known deviations from the original spec text:

- **Phase 3 (Player State):** The `GameConfig` no longer stores `BaseWalkSpeed` or `BaseJumpHeight`; those values live in `shared/Movement/MovementDefs.luau`. `CharacterService` does not set `WalkSpeed`/`JumpHeight` — `MovementService` does.
- **Phase 5 (Input):** `ActionDispatcherController` was removed as a duplicate dispatch path. The canonical pipeline is `InputDriver` → `InputController` → `CombatInputController` → `ActionService` (tap/hold) + `CombatService` (charge via `MoveRequest`), with `ControlController` for gating; see `ARCHITECTURE.md` §10.5.
- **Phase 6 (Progression/Stats/Cooldowns/Items):** Progression, stats, cooldowns, and items are implemented. `PlayerDataSchema.SCHEMA_VERSION` remains `1`; `Settings.Controls` and seeded `Stats.AllocatedPoints` are additive-only reconciles with no migration.
- **Loader lifecycle:** All `PlayerReady`/`PlayerLeaving`/`CharacterSpawned`/`CharacterDied` listeners are now connected in `OnInit` through `Loader.ConnectLifecycle`. `Loader.Start()` still `task.spawn`s `OnStart` calls; the hard guarantee is enforced by the `LifecycleListeners` manifest.
- **DebugService:** The command set has grown beyond the original spec; see `src/server/Services/DebugService.luau` or `ARCHITECTURE.md` §11 for the current list.
- **Schema v2 / shift lock (Phase 9):** `SCHEMA_VERSION` is now `2`; `Settings.Camera = { ShiftLockEnabled = false }` was added additively and `Migrations[1]` remaps stock `Block=F`/`Parry=MouseButton2` layouts to `P`/`F` and resets any action bound to the now-reserved Shift keys. **Superseded by the camera revert:** shift lock is now the stock Roblox feature (`EnableMouseLockOption = true`) and `Settings.Camera.ShiftLockEnabled` is dormant — see `ARCHITECTURE.md` §10.6.
- **Schema v3 / Block on MouseButton2:** `SCHEMA_VERSION` is now `3`; the `Block` kbm default is `MouseButton2` (RMB). `Migrations[2]` remaps only untouched stock `Block=P` layouts, skipping customized bindings and any layout where another action already holds `MouseButton2`. RMB-drag camera orbit intentionally remains active while blocking; `P` is a free bindable key.
- **Schema v4 / LongDash:** `SCHEMA_VERSION` is now `4`; the `LongDash` action was added (stock `E`/`ButtonL1`/`CombatButton6`). `Migrations[3]` resolves device binding conflicts for existing layouts — curated fallbacks first, then the ordered allowed-key list; an unresolvable conflict is left for `ValidateAll` to reject rather than silently rewritten.
- **Character spawn (deprecated API):** `CharacterService` calls `player:LoadCharacterAsync()` — the synchronous `LoadCharacter` is deprecated by the engine. The async completion still flows through `CharacterAdded` → `_setupCharacter`, and the failure path still routes through `_failSpawn` (one retry, then kick).
- **Ragdoll visual split:** Ragdoll limb articulation is client-local presentation, not server physics. `RagdollService` still owns the authoritative session (status, humanoid physics state, collision group, massless, network ownership, knockback, recovery) but no longer toggles `Motor6D.Enabled`/ragdoll constraints; `RagdollVisualsController` (client) applies `RagdollRig.Enable`/`Restore` locally on every `Combatant`-tagged model based on the replicated `RagdollType`/`RagdollJointMask` attributes. Server characters remain rigid during ragdoll.
- **Combat correctness / defense / dash pass:** `DamageService:CanDamage` delegates to shared `CombatPolicy` (players are FFA vs players; same-faction NPCs and owner↔summon stay Friendly). Only a `DamageReport` `outcome == "Hit"` confirms a hit — `HitDetected` carries the outcome and `MoveEnded` reports `didHit`. Move replacement is transactional via `ActionService:CanReplace` (pre-validate before interrupt; buffer is not flushed during a `"cancelled"` replacement). The `M1Combo` lockout starts when `M1_5` reaches `Active`. `CombatInputReset` has one cleanup path (runner interrupt + record clear; cooldowns preserved) and releases must match the held action that began. `CancelRule.requiresHit` gates whiff cancels; move impulses are cancelled on any non-`completed` end via `MovementService:CancelImpulse`; `HitboxService:StartWindow` queries synchronously before the first heartbeat; `Heavy` requires `minChargeRatio` for knockback/ragdoll. Blocking/parry are directional (120° frontal cone via `DefenseMath`): rear hits deal full damage and break the block, `blockable = false` moves (T4) ignore defense, `guardBreak` moves (full-charge Heavy) produce `GuardBroken`, and blocked hits apply `Blockstun` + `Guarding` (50% move speed). `FacingController` requests camera-relative facing while Blocking. Dodge is now a camera-steered predicted dash (`Dash_Forward`/`Dash_Side`/`Dash_Back` via `DashDefs`/`DashMath`/`DashService`/`DashController`): client drives a planar `LinearVelocity` steered from the camera control yaw, server sessions bound displacement and correct violations, Side/Back carry invulnerability windows, and one air dash is allowed per landing. See `ARCHITECTURE.md` §10.7–§10.8.

- **Dash reconciliation pass:** every Dodge request is tracked by `DashReconcile` (`sent`/`predicted`/`confirmed`/`buffered`/`finished`, keyed by input `seq`) so verdicts and server-ended messages only affect their own request — no cross-dash rewinds, no late-accept replays. Prediction is gated by `DashMath.CanPredict` (Idle/Blocking state, statuses, mirrored group + variant cooldowns, air-dash budget); ineligible requests are sent but only move on `Accepted`. Mispredictions rewind X/Z only (never height); `DashSessionEnded` (new NetDef, fired from `DashService:End` for non-`completed` ends, carrying the request `seq` threaded through `CombatService:Execute`) closes the matching client actuator — hard stop on `"violation"`, decel otherwise. Natural dash ends now run the decel ramp and steering steps on `PreSimulation`. Startup is per-variant (`DashVariantDef.startup`, all currently 0.07s — the shared `DashDefs.Startup` constant is gone): `ActionRunner` still delays `DashService:Begin` by `phases.startup`, and `DashController` now holds the predicted session's `LinearVelocity` at zero through the windup before the steered drive (a startup interruption hard-stops; there is no momentum to decelerate).
- **Schema v4 / LongDash:** `SCHEMA_VERSION` is now `4`. A second dash action `LongDash` (kbm `E`, pad `ButtonL1`, touch `CombatButton6`) shares the entire dash pipeline — `DashService`, `DashController`, `DashReconcile`, displacement validation, the `DashGroup` cooldown, and the air-dash budget. `DashDefs.Actions` maps each dash semantic action to its directional variant family (`DashDefs.IsDashAction` replaced the hard-coded `"Dodge"` checks in `CombatInputService`, `CombatInputController`, and `DashController`), and `ResolveVariant`/`ResolveDash` take the action (default `"Dodge"`). New variants `LongForward`/`LongSide`/`LongBack` (40/0.75s, 38/0.70s/0.15s invuln, 36/0.65s/0.12s invuln) drive new `LongDash_*` moves; every move that cancels into `Dodge` also cancels into `LongDash`. `Migrations[3]` seeds the new `Settings.Controls.LongDash` binding and rebinds it to the first free fallback (kbm `G`/`H`/`V`, pad `ButtonY`/`ButtonR1`/`ButtonA`) when the default key is already held by another action.
- **Movement-validation + dash-hardening pass:** `MovementValidationService` now enforces, not just warns — all records are generation-scoped (`combatant.id` + `generation`, so respawns can't inherit a stale life's state), a trusted anchor sample is promoted only on plausible steps (implied speed inside the sustained bound + a hard gap cap) and frozen while corrections settle or the evaluator scores; impossible steps/window displacement and frozen gaps persisting past `FrozenAnchorViolationSeconds` fire `MovementService:Teleport` back to the anchor (rate-limited, horizontal velocity zeroed). Anomaly score is epsilon-floored per eval, decays per second, and breaches warn via `Log`; dash violations add `DashDefs.ViolationAnomalyScore`. Moving-platform carry is raycast-measured under the root, and knockback/impulse/ragdoll signals rebase history + exempt their own windows. `DashService` validates continuously per-step (`StepAllowed`, `WithinTurnBudget` vs captured `initialDir`, `SpatialQueryService` obstruction raycast) instead of only checking final displacement, muting samples while external impulses run. `DashController` tracks the velocity it actually applied and removes exactly that (`DashMath.RemoveContribution`) on stop — preserving foreign velocity — and refunds mirrored cooldowns + air-dash charges on denied predictions; `DashReconcile`'s epoch supersede rules guarantee a late verdict can never rewind a newer dash. `MovementService` sanitizes non-finite/negative movement multipliers, clamps effective jump power/height to `MovementDefs` bounds, and `Teleport` is the single authorized server teleport entry (fires `Teleported` so validation rebases rather than flagging the correction). `/mvs` exposes live validator diagnostics in Studio.

- **Inventory/progression hardening pass:** consumable use is a consume→apply→refund transaction via pure `shared/Items/ItemUseCore.luau` (non-yielding handler contract; handlers register through `ItemService:RegisterUseHandler`/`UnregisterUseHandler`); `UseItem` additionally requires a live combatant (`"notAlive"`). `CanEquip` is full equip authorization (equippable type via `ItemDefs.IsEquippable` → ownership → level/stat requirements). `ProgressionService:AddXP` commits Progression + Stats in one `UpdateMulti` and returns `(boolean, reason)`; `LevelUp`/`StatChanged` (via `StatService:PublishStatChanged`) fire post-commit only. `OperationLedger` rejects a reentrant in-flight opId with `"opIdInFlight"`.

See `docs/AUDIT.md` for the full resolved/remaining mismatch log.

- **Testing:** The standalone `TestRunner` scripts are gone; specs live under `src/specs/{shared,server,client}` and run only on explicit request — `/test [all|shared|server|client]` → `TestService:RequestRun`, FIFO-queued and serialized (server→client via `RunClientTests`/`ClientTestResults` remotes). The client runner mutes live input via `InputController:SetLiveInputEnabled(false)` for the run and restores the previous value; client specs must drive input exclusively through `InputController:InjectAction`. The runner restores the log level and `TimeService` scale (server) and `owner = "spec"` camera state + root anchoring (client) even on failure. `CombatInputReset` is server-gated to Studio + an active test run.
- **DataService hardening:** Profile loading is exception-safe — the acquire-and-finalize workflow runs inside one error boundary with guaranteed `EndSession` on any failure, and `StartSessionAsync` gets a `Cancel` condition (a token armed by `ReleaseProfile`, player departure, or a 120s timeout replacing the built-in one `Cancel` disables). Reconcile/migrate/validate now run on a working copy via pure `shared/Data/SessionData.luau` (`Prepare`); the validated copy is committed with `profile.Data = prepared` only on success, so a failed load never persists partial migrations or falls back to defaults. `Update` enforces a strict mutator contract — synchronous, non-yielding (mutator runs on its own coroutine), non-reentrant (same player), same-session verified, and commits a detached validated snapshot so retained mutator tables cannot bypass validation.
- **Persistence-hardening pass:** `UpdateMulti(player, sections, mutator)` adds atomic multi-section transactions through the same shared transaction core — every listed section is validated before any commits, all commits land before `DataChanged`/`DataSync` notifications, and a per-section `DataSync` fires only for replicated sections. Post-commit notifications are `pcall`ed and logged, so a transport or listener failure can never report a committed write as rolled back. `OnSessionEnd` is guarded by profile identity — a stale callback from a replaced or released session returns early and can no longer clear or kick a newer session. `ProfileStore.OnError`/`OnOverwrite`/`OnCriticalToggle` feed sanitized operational logging, and `GetDiagnostics()` exposes a read-only count/counter snapshot. Studio-only `SetTestHooks` injects a fake session-store adapter + sync transport (specs use `src/specs/server/FakeProfileStore.luau`); it is unreachable from remotes and `nil` restores production wiring.
- **Timing/scheduler hardening:** `Scheduler` now wraps the pure, clock-injected `shared/Framework/TaskQueue.luau` core — generation-safe `Handle`/`Cancel(handle)` (stale owners can't kill same-id replacements), owner cleanups detach on completion/cancel/replace, bounded non-reentrant drains (cap 256, mid-drain schedules deferred, repeating beats coalesce after a hitch), and yield-detected non-yielding callbacks (`CharacterService` respawn dispatches `LoadCharacter` via `task.spawn`). `Unschedule(id)` is retained for "cancel current holder". `nil` is the explicit indefinite duration for statuses/tags and `0` errors there; `CooldownService:Start(0)` is an explicit no-lockout; per-API semantics are tabulated in `docs/TIME_POLICY.md`. `Scheduler`/`TimerService`/`TagService` expose read-only `GetDiagnostics()` snapshots; `ActionRunner.SetTimeProvider` is typed via `CombatTypes.GameplayTimeProvider`.
- **Schema/binding hardening:** `ValidateSection` now enforces real data domains — countable fields (`Stats.*`, `Currency.Yen`, `Progression.XP`, `Meta` times) must be finite non-negative integers; `Abilities.Equipped` is required with integer slots `1..MAX_ABILITY_SLOTS`; identifiers are capped (`MAX_ID_LENGTH`) and `Items`/`Unlocked` are entry-capped (`MAX_COLLECTION_ENTRIES`); `Settings.Controls` requires exactly the supported actions, exactly `{kbm,pad,touch}` per binding, and no per-device duplicate keys. `Migrations[3]` conflict resolution falls back through the curated list then `ControlDefs.OrderedAllowedKeys`; a truly unplaceable conflict is left for `ValidateAll` to reject (data preserved, never rewritten). `SettingsController` builds its key→action map via the deterministic `ControlDefs.BuildReverseMap`/`SanitizeControls` (conflicts logged, repairs never written back). Historical specs use literal per-version fixtures in `src/specs/shared/Data/ProfileFixtures.luau`.
- **Operation/sync hardening pass:** `DataSync` is now a typed v2 envelope (`full`/`patch` carrying `session` + monotonic `rev`, `shared/Data/DataSyncProtocol.luau`); `DataController` is a thin Net wrapper over the pure `shared/Data/ClientDataCache.luau`, which installs full snapshots atomically (whitelist + schema validation, all sections staged before any observer), enforces session/revision ordering on patches, pcall-isolates observers (private deep copies, immediate unsubscribe semantics), and only fires `Loaded` after a complete valid full — with a bounded `RequestDataSync` retry cadence until then. Noncombat requests (`SetControlBinding`, `SetCameraSetting`, `AllocateStatPoint`, `UseItem`) now carry a bounded trailing `opId` and get an explicit `OperationResult` verdict (`shared/Net/OperationDefs.luau`); per-service `OperationLedger` dedup stores replay the recorded verdict on retries so an accepted op never executes twice (bounded, session-scoped, in-memory — not crash-safe exactly-once). New `OperationController` owns client opId allocation/timeout; `SettingsController`/`StatController`/`ItemController` return `"sent"`/`"noop"`/`"denied"` receipts and re-fire verdicts on `BindingResolved`/`CameraResolved`/`AllocateResolved`/`UseResolved`. `ResourceSync` payloads are generation-stamped (`shared/Resources/ResourceSyncProtocol.luau`) so old-life snapshots can't overwrite new-life state, and resource observers are fault-isolated.
- **Lifecycle/readiness hardening:** `Loader` now owns a `StartupTracker` (`Loaded → Initialized → Starting → Ready | Failed`); services declaring `Critical = true` (the join/spawn chain) must reach `Ready` — `OnStart` return or `Loader.MarkReady` — before `PlayerService` admits joiners (bounded `WaitForCriticalReady`, kick on failure/timeout). `PlayerService` has explicit lifecycle states (`Joining/Ready/Leaving`, finalized via cleared state) plus `GetLifecycleState` and a once-per-departure `PlayerFinalized`; teardown is fault-isolated so a throwing listener or failed playtime write can never skip release. `CharacterService` runs one bounded in-flight spawn per session (`SpawnStepTimeout`, rig/root validation, revalidation after every yield, one retry then kick) and owns a per-session generation stamped as the replicated `CharacterGeneration` attribute; player `Combatant`s carry that generation and `CombatantService` ignores stale `MarkDied`/`Deregister`/death-callback operations. `AuditService` keeps logs open through `PlayerLeaving` (final diagnostics retained) and seals them on `PlayerFinalized` via a weak-keyed `_finalized` set — late events can never recreate a departed log. `StateController` defers its initial wiring past other `OnInit`s and publishes a coherent current-character snapshot for controllers that start after a character exists.
- **Movement-anchor / ragdoll-exemption pass:** the trusted-anchor decision now lives in pure `shared/Movement/MovementValidation.EvaluateAnchor` (promote / freeze / frozen-violation / stall re-anchor / correction-settle), with `Evaluate` sanitizing `expected`/`actualSpeed` to finite bounded values. Ragdoll exemptions ride the **actual applied launch speed** carried through `RagdollStarted`/`RagdollExtended` (new trailing `launchSpeed` arg) plus `MovementDefs.RagdollTumbleAllowance` (25) — the `RagdollDefs.MaxForceMagnitude` force clamp is no longer a blanket speed grant, and `Partial` ragdolls stay fully validated. A heartbeat gap past `MovementDefs.EvalStallSeconds` (0.5) is an unverifiable stall, not a contested freeze: walk-plausible motion re-anchors instead of false-correcting, a gap no duration explains still violates, and stall re-anchoring is suppressed while a correction settles. The correction-settle check requires a real `lastCorrectionAt` stamp (0 = never corrected).
- **Collision / ragdoll-lifecycle / spatial-query hardening pass:** `CollisionService:ApplyPart` now records an explicit per-part claim that world classification can never overwrite; ownership resolves as tracked model → explicit claim → `WorldGeometry` via `reevaluatePart` (tracked models re-evaluate departing parts on `DescendantRemoving`, since `Workspace.DescendantAdded` does not fire for reparents between two in-world nodes), and `ReleasePart`/`GetDiagnostics` are public. `RagdollService` keeps one authoritative session per combatant generation: extensions schedule `newEnd - now`, `Partial`→full/`Regular`→`True` upgrade in place, `endSessionNow` is the single teardown path (death keeps corpse presentation; `RagdollEnded` fires at most once), and `Request`/`ForceEnd` are gated by `CombatantService:IsCurrent`. `SpatialQueryService:SweepBox` interpolates include/exclude sweeps with `CFrame:Lerp`, carries `collisionGroup` into include blockcasts, and returns `(parts, truncated)` so budget exhaustion is explicit.

---

## Phase 0 — Tooling & Project Setup

Tasks:
1. Create `rokit.toml` pinning: rojo 7.x, wally, stylua, selene. (If Rokit is not installed on the user's machine, tell the user to install it from `https://github.com/rojo-rbx/rokit` and run `rokit install`; do not silently skip.)
2. Create `wally.toml`: realm-appropriate deps `sleitnick/signal@2`, `sleitnick/trove@1`; dev-dependency `roblox/testez@0.4` (if the TestEZ Wally package is unavailable, vendor it to `src/shared/Vendor/TestEZ/` from the official roblox/testez GitHub repo). Run `wally install`.
3. Update `default.project.json`: add `ReplicatedStorage.Packages = { "$path": "Packages" }`. Keep every existing entry (Workspace baseplate, Lighting, SoundService) unchanged. Add `StarterPlayer.$properties.CharacterAutoLoads = false` if supported at that level — otherwise set `Players.CharacterAutoLoads = false` in code inside CharacterService's OnInit (choose the code route if unsure).
4. Download `ProfileStore.luau` from `https://github.com/MadStudioRoblox/ProfileStore` (the module in `/src`) to `src/server/Vendor/ProfileStore.luau`. Do not edit it.
5. Create `stylua.toml` (default settings) and `selene.toml` (`std = "roblox"`).
6. Delete `src/shared/Hello.luau`. Create the folder skeleton from ARCHITECTURE.md §4 (empty folders may need `.gitkeep` or just be created when files land).

Acceptance criteria:
- `rojo build -o build.rbxl` succeeds.
- `Packages/` contains Signal and Trove.
- ProfileStore module present and unmodified.

## Phase 1 — Core Framework

Build, in this order:

1. **`src/shared/Framework/Guard.luau`** — validators per ARCHITECTURE.md §6.3: `String`, `Number` (reject NaN/inf), `Boolean`, `IntegerInRange(v, min, max)`, `EnumMember(v, enumTable)`, `Table`. Each returns the typed value or errors with a descriptive message.
2. **`src/shared/Net/NetDefs.luau`** — registry with one entry for now: `DataSync = { kind = "RemoteEvent", rate = 0 }`. Include the type annotation for entries.
3. **`src/shared/Framework/Net.luau`** — per ARCHITECTURE.md §6.2. Server: `Init` creates `ReplicatedStorage/Remotes` + all remotes from NetDefs; `On`, `OnInvoke`, `FireClient`, `FireAllClients`. Client: `Init` waits for the folder; `FireServer`, `Invoke`, `OnClientEvent`. Implement per-player-per-remote rate limiting (sliding 1-second window is fine); `rate = 0` ⇒ drop + `warn` any client fire. Wrap server handlers in `pcall`; on error, `warn` with remote name + player, drop the request. Detect server/client via `RunService:IsServer()` so one module serves both sides.
4. **`src/shared/Framework/Loader.luau`** — per ARCHITECTURE.md §5.2: `LoadChildren(folder)`, `Start()` (topological sort on `Dependencies`, alphabetical tie-break, error listing the cycle if one exists; sequential OnInit — error = rethrow; then `task.spawn` each OnStart in order wrapped so errors `warn` loudly with the service name), `GetService(name)` (hard error on unknown name). Loader calls `Net.Init()` before any OnInit.
5. **`src/shared/Types.luau`** — shared type exports: `Service`, `Controller`, plus placeholder `PlayerData` type (filled in Phase 2).
6. **Bootstraps** — rewrite `init.server.luau` / `init.client.luau`: require Loader, `LoadChildren` on `Services`/`Controllers` folder, `Start()`, print `[Server] started` / `[Client] started`.
7. **Smoke-test services** — temporary `Services/PingService.luau` and `Controllers/PingController.luau` using a temporary `Ping = { kind = "RemoteEvent", rate = 5 }` NetDef: client fires Ping on start, server prints receipt and fires back, client prints receipt. **Delete all three (service, controller, NetDef entry) at the end of Phase 1 after verifying.**

Acceptance criteria:
- Studio Play: both "started" prints appear; ping round-trip prints appear; no errors/warnings.
- Firing the Ping remote 50× in a loop from the client triggers rate-limit warns and drops (verify, then remove the test code).
- A deliberately cyclic Dependencies pair errors at startup with the cycle named (verify, then remove).

## Phase 2 — Player Data

Build, in this order:

1. **`src/shared/Data/PlayerDataSchema.luau`** — `SCHEMA_VERSION = 1`, `DEFAULT_DATA` exactly as ARCHITECTURE.md §8.1, `REPLICATED_SECTIONS`, and export the `PlayerData` Luau type (also referenced from `Types.luau`). Deep-freeze DEFAULT_DATA (`table.freeze` recursively).
2. **`src/shared/Data/Migrations.luau`** — empty ordered array with header comment explaining the contract (`Migrations[n]: (data) -> data` upgrades version n → n+1) and one commented-out example.
3. **`src/server/Services/DataService.luau`** — per ARCHITECTURE.md §8.3. Store name `"PlayerData"`, key `"Player_" .. UserId`. Implement: `LoadProfileAsync` (StartSessionAsync with session lock; on fail return false; Reconcile; run migrations while `SchemaVersion < SCHEMA_VERSION`; stamp `Meta.LastJoinTime`, set `Meta.FirstJoinTime` if 0; initial full sync of REPLICATED_SECTIONS via `Net.FireClient("DataSync", player, sectionMap)`), `ReleaseProfile`, `IsLoaded`, `Get` (deep clone), `Update` (clone → mutator → validate via `PlayerDataSchema.ValidateSection` → commit → fire `DataChanged` → re-sync section if whitelisted), `DataChanged` signal. Handle ProfileStore's session-end callback (profile stolen by another server) by kicking the player.
4. **`src/server/Services/PlayerService.luau`** — per ARCHITECTURE.md §7: join pipeline (load → kick on fail → abort if player left mid-load → fire `PlayerReady`), leave pipeline (`PlayerLeaving` first, `ReleaseProfile` last, write `TotalPlaytimeSeconds` before release), `GetReadyPlayers`, `IsReady`, handle players present before OnStart. `Dependencies = {"DataService"}`.
5. **`src/client/Controllers/DataController.luau`** — cache from `DataSync` (full map on first message, `{section, value}` pairs on updates — pick one wire format and document it in NetDefs comments), `Get`, `Observe`, `Loaded` signal.
6. **Unit tests** — `Migrations.spec.luau` (applying all migrations to a copy of each historical default yields current version; with zero migrations, test the runner logic with a fake migration on a scratch table) and `PlayerDataSchema.spec.luau` (DEFAULT_DATA is frozen; REPLICATED_SECTIONS all exist in DEFAULT_DATA; SchemaVersion matches). Create the Studio-only TestRunner (`src/server/TestRunner.server.luau`, gated by `RunService:IsStudio()`, runs TestEZ over all `*.spec` modules and prints results).

Acceptance criteria:
- Studio Play: player joins, data loads (mock mode in Studio is fine), client receives initial sync, `DataController:Get("Currency").Yen == 0`.
- Calling `DataService:Update(player, "Currency", fn)` that adds 100 Yen (via a temporary test line or Phase 4 DebugService later) fires DataChanged and updates the client cache.
- Mutating the table returned by `DataService:Get` does NOT affect a subsequent `Get` (clone verified).
- Leaving the game releases the profile without errors; rejoining loads updated values in a live (published) session — in Studio mock mode, values reset, which is expected.
- All unit tests pass.

## Phase 3 — Player State

Build, in this order:

1. **`src/shared/State/ActionStates.luau`** — enum (`Idle`, `Attacking`, `Blocking`, `Dodging`, `Casting`, `UsingAbility`) + transition table per ARCHITECTURE.md §9.1: every state may go to `Idle`; `Idle` may go to every state; no other direct transitions in V1. Export a helper `CanTransition(from, to) -> boolean`.
2. **`src/shared/State/StatusEffects.luau`** — definitions per ARCHITECTURE.md §9.1: `Stunned` (blocksActions, blocksMovement, forcesIdle), `Ragdolled` (same as Stunned in V1 — actual ragdoll physics is a future system; only the state exists now), `Rooted` (blocksMovement), `Slowed` (speedMultiplier from magnitude), `Invulnerable` (no mechanical effect yet — flag only), `Silenced` (flag only, reserved).
3. **`src/server/Services/CharacterService.luau`** — per ARCHITECTURE.md §10: set `Players.CharacterAutoLoads = false` in OnInit; spawn on `PlayerReady`; `CharacterSpawned`/`CharacterDied` signals; `GetCharacter`; `Respawn` (respawn delay from GameConfig after death); apply base WalkSpeed/JumpHeight from `src/shared/Config/GameConfig.luau` (create it: `BaseWalkSpeed = 16`, `BaseJumpHeight = 7.2`, `RespawnDelay = 4`, `RigType = "R6"` — note: rig enforcement is just Game Settings for now; record the value, don't build rig conversion). `Dependencies = {"PlayerService"}`.
4. **`src/server/Services/StateService.luau`** — per ARCHITECTURE.md §9.2–9.4: per-player records created on `PlayerReady`, destroyed on `PlayerLeaving`; `GetActionState`, `TryTransition`, `ForceIdle`, `ApplyStatus` (unique incrementing handle; optional duration → expiry via one shared Heartbeat sweep), `RemoveStatus`, `HasStatus`, `CanAct`; the three signals; attribute mirroring (`ActionState`, `Stunned`, `Ragdolled`, `Rooted`) onto the character on every change and on `CharacterSpawned`; movement recompute (product of speedMultipliers, 0 if any blocksMovement, applied to Humanoid WalkSpeed relative to GameConfig base; restore on status removal); on `CharacterDied`: clear all statuses + ForceIdle. `Dependencies = {"PlayerService", "CharacterService"}`.
5. **`src/client/Controllers/StateController.luau`** — wraps attributes per ARCHITECTURE.md §9.3: `GetActionState()`, `GetActionStateOf(player)`, `HasStatus(statusName)` (attribute read), `LocalStateChanged` signal via `GetAttributeChangedSignal`, re-wired on respawn via `CharacterAdded`.
6. **Unit tests** — `ActionStates.spec.luau` (all transition-table keys/values are valid enum members; Idle reachable from every state; every state reachable from Idle).

Acceptance criteria:
- Studio Play: character spawns only after data loads; `ActionState` attribute = "Idle".
- `TryTransition` to "Attacking" from Idle succeeds; from "Blocking" fails; to "Idle" always succeeds. (Verified via Phase 4 DebugService or temporary test lines.)
- Applying Stunned: interrupts to Idle, sets attributes, WalkSpeed → 0; two overlapping stuns: removing one keeps the player stunned; expiry restores WalkSpeed exactly to base.
- Slowed with magnitude 0.5 halves WalkSpeed; stacking Slowed 0.5 + Rooted → 0; removing Rooted → half speed again.
- Death clears everything; respawned player is clean Idle at base speed.
- In a 2-player test, client B sees client A's attributes change.
- All unit tests pass.

## Phase 4 — Debug Tooling & Final Verification

1. **`src/server/Services/DebugService.luau`** — Studio-only (`RunService:IsStudio()` guard in OnStart; otherwise inert). Chat commands via `Player.Chatted` (or TextChatService commands if trivial): `/state <name>`, `/stun <seconds>`, `/slow <mult> <seconds>`, `/root <seconds>`, `/unstatus` (remove all debug-sourced statuses), `/addyen <n>`, `/data <section>` (print), `/statuses` (print active). All statuses applied with source `"Debug"`. `Dependencies = {"DataService", "StateService", "CharacterService"}`.
2. Run the full manual checklist: every acceptance criterion from Phases 1–3 exercised through DebugService in single-player and 2-player Studio tests.
3. Run stylua + selene across `src/`; fix findings.
4. Ensure zero temporary/test code remains outside `*.spec.luau` files and DebugService.
5. Update `README.md`: how to install tools, `wally install`, `rojo serve`, run tests, use debug commands. Add pointers to `docs/ARCHITECTURE.md` and `AGENTS.md`.

Final acceptance:
- Clean Studio session: no errors or unexpected warnings from join → play → die → respawn → leave.
- All unit tests green. Lint/format clean.
- `rojo build` succeeds.

## Explicit "Do NOT" list

- Do NOT implement combat, abilities, cooldowns, resources, inventory logic, UI, NPCs, or domains. Foundation only.
- Do NOT add remotes outside NetDefs, or any `InvokeClient`.
- Do NOT let any module other than DataService require ProfileStore.
- Do NOT let any module other than StateService write Humanoid movement properties or state attributes.
- Do NOT persist runtime state (action states, statuses, cooldowns) into player data.
- Do NOT add config/rules files for other AI tools; this repo uses `AGENTS.md`.
- Do NOT "optimize" (caching layers, object pools, custom serialization). Correctness and clarity first.

## Phase 5 — Input Foundation

Build, in this order:

1. **`src/shared/Input/ActionDefs.luau`** — semantic actions (`LightAttack`, `HeavyAttack`, `Block`, `Dodge`, `Parry`, `TechniqueSlot1..4`) with `state` (ActionStates), `kind` (`Tap`/`Hold`/`Charge`), `held`, `directional`, `bufferable`, and `comboWindow` as appropriate; constants `BufferWindowSeconds`, `SendDebounceSeconds`, `ChargeHoldThreshold`, `LightAttack.comboWindow`. Deep-frozen.
2. **`src/shared/Input/ControlDefs.luau`** — `DEFAULTS` for kbm + gamepad + touch; `IsAllowed(device, keyName)`, per-device whitelists, conflict checks. Deep-frozen.
3. **`src/shared/Data/PlayerDataSchema.luau`** — `Settings.Controls` default via `ControlDefs.DEFAULTS`; additive `Abilities.Equipped` array of up to 4 move ids defaulting to `MoveRegistry.DEFAULT_EQUIPPED`. No SCHEMA_VERSION bump.
4. **`src/shared/Net/NetDefs.luau`** — add `CombatInput` (client→server, rate 20) and `CombatInputResult` (server→client, rate 0); remove `ActionRequest`.
5. **`src/shared/Framework/Sanity.luau`** — `FiniteNumber`, `FiniteVector3`, `Vector3WithinMagnitude`, `UnitVector3`, `CFrameNearPosition`.
6. **`src/shared/Combat/InputProtocol.luau`** — `InputRequest`, `InputResult`, `DenialReason`, `Verdict`, `InputPhase`; `IsSemanticAction`, `IsPhase`, `IsPositiveInteger`. Deep-frozen.
7. **`src/shared/Combat/InputResolver.luau`** — pure, unit-testable functions: `ResolveComboMove`, `EvaluateCancel`, `ResolveChargeRatio`, `IsSequenceValid`.
8. **`src/shared/Input/InputBuffer.luau`** — instance-based bounded queue (`new`, `Push`, `PopValid`, `PruneExpired`, `Clear`, `Size`).
9. **`src/shared/Combat/MoveRegistry.luau`** — `ResolveBasic`, `ResolveSlot`; `comboRules` for the `M1_1..M1_5` chain; `cancelRules` for M1 `Recovery → Dodge/Block/NextM1`; `DEFAULT_EQUIPPED`; `Validate()`; `M1_CHAIN_LENGTH`.
10. **`src/server/Services/SettingsService.luau`** — `SetBinding` with `Guard`, whitelist, conflict checks, `DataService:Update`; `BindingChanged` signal; remote handler.
11. **`src/server/Services/ActionService.luau`** — one shared `evaluateLegality` behind `Authorize`/`CanReplace`/`Precheck` (stale-object `IsCurrent` → `"Stale"`, ready, alive, unlocked/equipped, CanAct, CanUseAbility, cooldown, affordability; `Authorize` adds the transition check + resource reservation, `CanReplace` skips only the transition, `Precheck` skips only the reservation). `Precheck(combatant, moveId)` for charge begins.
12. **`src/server/Services/CombatService.luau`** — `Execute(combatant, def, opts)` in spend-first order (reservation `Commit` → state transition → cooldown → ActionRunner; failed commit or runner start rolls back cleanly, `MoveEnded` only fires for a published move); `Release(combatant)` for held actions; `Interrupt(combatant, reason)` for cancels. No combo/charge/legality state.
13. **`src/server/Services/CombatInputService.luau`** — per-player `InputRecord` (seq, held, charge, combo, buffer); validate, resolve, cancel, buffer, charge; call `ActionService:Authorize` then `CombatService:Execute`; reply `CombatInputResult` and `/audit input`; lifecycle cleanup on `PlayerLeaving`.
14. **`src/client/Controllers/CombatInputController.luau`** — assigns `seq`, sends `CombatInput` via `Net`, handles `CombatInputResult` for local prediction/reconciliation.
15. **`src/client/Controllers/ControlController.luau`** — `PlayerModule` `GetControls():Disable()`/`Enable()` while `Stunned`/`Ragdolled`/`Rooted`; re-evaluate on `CharacterAdded`.
16. **Unit tests** — `InputProtocol.spec`, `InputResolver.spec`, `InputBuffer.spec`, `CombatService.spec` (migrated to `Authorize`+`Execute`), `CombatDispatch.spec` (client integration).
17. **Docs** — update `ARCHITECTURE.md` §10.5 and this `SWE_SPEC.md` Phase 5.

Acceptance criteria:
- `rojo build`, `stylua src`, `selene src` all clean.
- Studio Play: 0 TestRunner failures.
- `/controls` prints kbm + gamepad bindings; `/bind LightAttack kbm E` succeeds and persists; `/bind Block kbm E` is rejected (conflict); `Escape` is rejected (not in whitelist).
- Click or hold `LightAttack` cycles `M1_1..M1_5` and then resets to `M1_1` after the finisher lockout.
- Hold F `Block`, release returns `Idle`.
- Hold RMB `HeavyAttack` and release fires `Heavy`.
- `Q` `Dodge` cancels an M1 in `Recovery`.
- Technique slots `1..4` fire `UsingAbility` when equipped, unlocked, and off cooldown.
- `/stun 3` then click: `Stunned` result, no server transition, `/audit` shows `Denied Stunned`.
- Input buffering: press `Dodge` during a non-cancelable `M1` → it fires the moment `Idle` returns.

---

## Phase 6 — Progression, Stats, Cooldowns, Items/Inventory

Add four dependency-free gameplay foundation services plus shared definition modules. Stats have NO derived formulas yet, leaving room for future `Formulas` and additional stat types.

### Tasks

1. **`src/shared/Progression/ProgressionDefs.luau`** — `MaxLevel = 20`, `PointsPerLevel = 1`, `XPForLevel(level) = math.floor(100 * level ^ 1.5)`.
2. **`src/shared/Progression/ProgressionDefs.spec.luau`** — curve is positive and strictly increasing; module frozen.
3. **`src/shared/Stats/StatDefs.luau`** — `Body`, `InnateTechnique`, `Endurance`, `BindingVows` with `DisplayName`/`Order`; `IsStat`; deep-frozen.
4. **`src/shared/Stats/StatDefs.spec.luau`** — expected keys, unique ordering, unknown-key rejection, frozen.
5. **`src/shared/Items/ItemDefs.luau`** — 3 placeholder items (Consumable/Weapon/Material) with MaxStack, StatRequirements, LevelRequirement; use-handlers live server-side; deep-frozen.
6. **`src/shared/Items/ItemDefs.spec.luau`** — valid types/stacks, stat requirement keys are real, level requirements in cap, frozen.
7. **`src/shared/Data/PlayerDataSchema.luau`** — pre-seed `Stats.AllocatedPoints` from `StatDefs` (additive, no SCHEMA_VERSION bump); update `PlayerData` type.
8. **`src/shared/Data/PlayerDataSchema.spec.luau`** — updated assertion that every `StatDefs.Stats` key exists with value 0.
9. **`src/shared/Net/NetDefs.luau`** — add `AllocateStatPoint` and `UseItem` (rate 5 each).
10. **`src/server/Services/CooldownService.luau`** — `Start`, `IsOnCooldown`, `Remaining`, `Clear`, `CooldownEnded` Signal; one Heartbeat sweep; clean on `PlayerLeaving`; deps `PlayerService`.
11. **`src/server/Services/StatService.luau`** — `AllocatePoint`, `GrantPoints`, `GetAllocatedPoints`, `GetUnspentPoints`, `StatChanged` Signal; `Net.On("AllocateStatPoint", ...)` with Guard; deps `PlayerService`, `DataService`.
12. **`src/server/Services/ProgressionService.luau`** — `AddXP`, `GetLevel`, `GetXP`, `XPForNextLevel`, `LevelUp` Signal; grants points via `StatService:GrantPoints`; deps `PlayerService`, `DataService`, `StatService`.
13. **`src/server/Services/ItemService.luau`** — `AddItem`, `RemoveItem`, `UseItem`, `GetInventory`, `CanEquip`; `InventoryChanged`/`ItemUsed` Signals; `Net.On("UseItem", ...)`; deps `PlayerService`, `DataService`, `StatService`, `ProgressionService`.
14. **`src/server/Services/AuditService.luau`** — add deps and signal hooks for `LevelUp`, `StatChanged`, `ItemUsed`.
15. **`src/server/Services/DebugService.luau`** — add deps and `/addxp`, `/level`, `/allocate`, `/stats`, `/additem`, `/removeitem`, `/useitem`, `/inv`, `/canequip`, `/cd` commands.
16. **Docs** — update `ARCHITECTURE.md` tree, dependency graph, and DebugService command list.

### Acceptance criteria

- `rojo build -o build.rbxl`, `stylua src`, `selene src` all clean.
- TestRunner: all unit tests pass (including 3 new spec modules + 1 updated).
- Studio Play: no errors on join; data loads with `AllocatedPoints` seeded.
- `/addxp 100` → level 2 and 1 unspent point; `/allocate Body` succeeds; subsequent `/allocate` denied at 0 unspent; `/stats` reflects changes.
- `/additem TrainingPotion 10` succeeds; another `1` → `stackFull`; `/useitem TrainingPotion` consumes 1; `/useitem CursedShard` → `notUsable`.
- `/canequip Grade4CursedTool` is false until level ≥ 5 and `Body` ≥ 5, then true.
- `/cd test 3` → `/cds` shows active; after 3 seconds `CooldownEnded` fires and it is gone.
- Client cache updates via `DataSync` after every data mutation; no data leaks to other players.
- Rate-limit: >5 `AllocateStatPoint` fires/second from a client drop and warn.

---

## Phase 7 — Resources

Add a runtime-only resource foundation for CursedEnergy and Stamina.

### Tasks

1. **`src/shared/Resources/ResourceDefs.luau`** — `CursedEnergy` and `Stamina` definitions; deep-frozen.
2. **`src/shared/Resources/ResourceDefs.spec.luau`** — definitions valid and frozen.
3. **`src/server/Services/ResourceService.luau`** — per-combatant runtime records, public API, atomic spending/reservations, regeneration, owner-only replication.
4. **`src/client/Controllers/ResourceController.luau`** — cached read-only client cache.
5. **`src/server/Services/ResourceService.spec.luau`** — behavior tests in `src/server/Specs/`.
6. **`src/shared/Net/NetDefs.luau`** — add `ResourceSync` (server → client, rate 0).
7. **`src/server/Services/CombatService.luau`** — add `ResourceService` dependency; reserve/commit/rollback/refund resource costs.
8. **`src/server/Services/DebugService.luau`** — add resource debug commands.
9. **`src/server/TestRunner.server.luau`** — also run `Server/Specs` after the service loader is ready.
10. **`docs/ARCHITECTURE.md`** — update tree, dependency graph, DebugService command list, extensibility map.

### Acceptance criteria

- `rojo build -o build.rbxl`, `stylua src`, `selene src` all clean.
- TestRunner: `ResourceDefs.spec` and `ResourceService.spec` pass.
- Studio Play: a player joins with full CursedEnergy and Stamina; `ResourceSync` arrives on the client.
- `/spend CursedEnergy 20` reduces the resource; after the delay it regenerates.
- `/spend CursedEnergy 999` fails and does not change the value.
- A `Technique1` move with 20 CursedEnergy cost succeeds when the player has 20 and is denied with `resource` when empty.
- `/resetresources` restores the local player's resources to spawn values.
- Two players cannot see each other’s resource values.

---

## Phase 8 — Animation Foundation

Add a generic, server-side animation loading and playback layer so future combat systems can play moves by key without touching `Animator` internals.

### Tasks

1. **`src/shared/Animation/AnimationDefs.luau`** — frozen key → `{ id, priority, speed, fadeTime, loop, weight }` registry with a placeholder `Punch` entry and `Get`/`Validate` helpers.
2. **`src/shared/Animation/AnimationDefs.spec.luau`** — registry frozen, `Get` works for known/unknown keys, `Validate` passes.
3. **`src/server/Services/AnimationService.luau`** — per-combatant `Animator`/`AnimationTrack` cache via `Trove`; `Play(combatant, key, overrides?)`, `Stop(combatant, key?, fadeTime?)`, `StopAll`, `GetTrack`; listens to `CombatantRegistered`/`CombatantDied`/`CombatantRemoved`; deps `CombatantService` and `CharacterService`.
4. **`src/server/Specs/AnimationService.spec.luau`** — contract and no-error tests for invalid combatants.
5. **`src/server/Services/DebugService.luau`** — add `AnimationService` dependency and Studio commands `/anim <key> [speed]` and `/stopanim [key]`.
6. **`docs/ARCHITECTURE.md`** — add `Animation/AnimationDefs.luau` and `Services/AnimationService.luau` to the tree; update dependency graph and extensibility map.

### Acceptance criteria

- `rojo build -o build.rbxl`, `stylua src`, `selene src` all clean.
- TestRunner: `AnimationDefs.spec` and `AnimationService.spec` pass.
- Studio Play: after spawning, `/anim Punch` plays the test animation and `/stopanim` stops it.
- No errors on respawn or `PlayerLeaving`.

---

## Phase 9 — Shift Lock (superseded by the camera revert)

**This phase's custom-camera work was later reverted.** The custom Scriptable orbit camera (look-input sampling, zoom, follow smoothing, occlusion, custom shift lock, `ResolveMouseState`) was removed and the base camera handed back to the stock Roblox PlayerModule (`CameraType.Custom`, `EnableMouseLockOption = true`). `CameraController` is now a camera-planar basis provider + effects/cinematic layer (see `ARCHITECTURE.md` §10.6): two render steps bracket the stock `cameraRenderUpdate` — the pre step restores the clean stock CFrame so effect rotation is never adopted by the stock orientation integration, and the post step reads the fresh stock pose, derives the control basis (frozen while a mode wins), then applies modes/effects/blends. `RequestCameraRelativeFacing` survives as a set-once/restore-once `RotationType` writer (used by `FacingController` while Blocking). `Settings.Camera.ShiftLockEnabled`, `CAMERA_SETTING_KEYS`, the `SetCameraSetting` remote, and the `SettingsService`/`SettingsController`/`AuditService` code built below remain in place but are dormant — the schema key cannot be removed (invariant 9). The schema/migration/`ControlDefs` parts of this phase still apply. Original phase text follows for history:

Reintegrate stock-Roblox shift lock on top of the custom `CameraController`: Shift toggles mouse-lock + camera-relative body facing + right-shoulder framing; the free orbit camera is unchanged when off. The stock `MouseLockController` is disabled so nothing else writes `MouseBehavior`/`RotationType`.

### Tasks

1. **`default.project.json`** — `StarterPlayer.$properties.EnableMouseLockOption = false` (stock PlayerModule never builds its `MouseLockController`; Shift is unconsumed).
2. **`src/client/Controllers/Camera/CameraCore.luau`** — `DEFAULTS`: `LockedShoulderOffset = Vector3.new(1.75, 0, 0)`, `LockOffsetResponse = 14`, `LockCursorAsset = "rbxasset://textures/MouseLockedCursor.png"`. `ComputeFollowPose` gains optional `lockOffset`/`lockWeight` (focus += `yawRotation * lockOffset * lockWeight`). `CameraMode` gains `cameraRelativeFacing` (default false, normalized in `Push`). New pure `ResolveMouseState(input)` decision table → `{ behavior, iconEnabled, icon, rotationType }`.
3. **`src/client/Controllers/CameraController.luau`** — new API `SetShiftLock`/`GetShiftLock`/`ToggleShiftLock`/`ShiftLockChanged` (shift lock = `"Locked"` look mode + `RotationType.CameraRelative` + lock cursor + shoulder offset; `SetLookMode` remains the primitive). `LeftShift`/`RightShift` `InputBegan` (not gameProcessed, no focused textbox, `InputController:IsLiveInputEnabled()`) toggles — desktop only. `updateMouseBehavior` delegates to `CameraCore.ResolveMouseState` and writes `MouseBehavior`/`MouseIconEnabled`/`MouseIcon`/`UserGameSettings.RotationType` on change (`pcall` the write, like stock). `_lockWeight` eases 0→1 via `LockOffsetResponse` and feeds `ComputeFollowPose` + `GetControlCFrame`. Dependencies add `SettingsController`; persisted `Settings.Camera.ShiftLockEnabled` seeds the state once per session (`CameraChanged` + initial read), toggles flush debounced (~0.25s) via `SettingsController:SetCameraSetting`. Ownership header updated (`MouseIcon`, `RotationType`).
4. **`src/shared/Input/ControlDefs.luau`** — `Parry.kbm = "F"`, `Block.kbm = "P"`; `RESERVED.kbm` gains `LeftShift`/`RightShift`.
5. **`src/shared/Data/PlayerDataSchema.luau`** — `SCHEMA_VERSION = 2`; `Settings.Camera = { ShiftLockEnabled = false }`; `CAMERA_SETTING_KEYS = { ShiftLockEnabled = "boolean" }` (frozen); `validateSettings` requires `Controls` + `Camera`.
6. **`src/shared/Data/Migrations.luau`** — `Migrations[1]`: adds `Settings.Camera`, resets any kbm binding on `LeftShift`/`RightShift` to the action's default (a reserved binding fails `ValidateAll` → session end), applies the F/P swap only when both `Block`/`Parry` are still on v1 defaults.
7. **`src/shared/Net/NetDefs.luau`** — `SetCameraSetting = { kind = "RemoteEvent", rate = 5 }`.
8. **`src/server/Services/SettingsService.luau`** — `SetCameraSetting(player, key, value)` (whitelist via `CAMERA_SETTING_KEYS`, Ready/Loaded checks, `DataService:Update`), `CameraSettingChanged` signal, `Net.On("SetCameraSetting")` handler with `Guard.String`/`Guard.Boolean`.
9. **`src/server/Services/AuditService.luau`** — record `CameraSettingChanged` alongside `BindingChanged`.
10. **`src/client/Controllers/SettingsController.luau`** — `_cache.Camera` (default-filled per `CAMERA_SETTING_KEYS`), `CameraChanged` signal, `GetCameraSetting`/`SetCameraSetting`.
11. **Specs** — `CameraCore.spec` (lock offset + `ResolveMouseState` truth table), `CameraController.spec` (shift lock on/off/suppressed/scripted-mode/opt-in facing, focus offset, signal once-per-change; `afterEach` restores shift lock off), `CameraModes.spec` (`cameraRelativeFacing` default), `ControlDefs.spec` (Shift reserved, F/P defaults), `PlayerDataSchema.spec` (Camera shape/frozen/validation), `Migrations.spec` (real `Migrations[1]` cases + `ValidateAll` passes).
12. **Docs** — `AGENTS.md` invariant 14 and `ARCHITECTURE.md` invariant 15 gain `MouseIcon` + `RotationType` ownership; `ARCHITECTURE.md` §8.1 (schema v2 + `CAMERA_SETTING_KEYS`), §10.6 (shift lock contract), §12 (client deps), §15 (facing + camera-settings rows); `AUDIT.md` items 5 and 7 resolved.

### Acceptance criteria

- `rojo build -o build.rbxl`, `stylua src`, `selene src` all clean.
- TestRunner: all camera/ControlDefs/PlayerDataSchema/Migrations specs pass.
- Studio Play: pressing Shift centers the mouse with the stock lock cursor, shifts the character left of center, and rotates the whole body with the camera; pressing again restores free orbit (RMB-drag) and movement-relative facing. State survives respawn and rejoin (`/data Settings` shows `Camera.ShiftLockEnabled`).
- Shift-locked + suppressed look input (menu/textbox) or a scripted camera mode without `cameraRelativeFacing` drops facing to `MovementRelative`; it resumes when the suppression/mode ends.
- `/controls` shows `Parry=F`, `Block=P`; `/bind <action> kbm LeftShift` is rejected as reserved.

---

## Foundation contract pass (leaving / clocks / health / movement / ragdoll / items)

Post-Phase-9 contract amendments — see `AGENTS.md` invariants 15–18, `ARCHITECTURE.md` §7/§10.9/§10.10/§17, `docs/TIME_POLICY.md`, and `docs/AUDIT.md` (contract pass table) for full text:

1. **Leaving:** `IsReady` is false the instant `PlayerRemoving` is observed (before `PlayerLeaving` fires). `PlayerLeaving` is a synchronous teardown signal — listeners must not yield; final writes are `DataService:Update` while `IsLoaded`. Teardown is fault-isolated and always reaches release; `PlayerFinalized` fires once per departure after it, and per-player owners that must accept post-`PlayerLeaving` events (audit final diagnostics) close on `PlayerFinalized`. ProfileStore's internal `BindToClose` is the only shutdown persistence path.
2. **Clocks:** gameplay clock (`GetMonotonic`/scaled dt) for statuses, cooldowns, move phases, hitboxes, input timing, respawn, ragdoll sessions; real clock (`GetUnscaled`/`os.clock`) for anything timing real physical motion (dash sessions/bounds, impulse lifetimes), anti-cheat, rate limits, playtime, all client clocks. Never mix domains; client timestamps never cross the wire. `SetTimeScale` is dev/debug only; `GetCinematic` removed.
3. **Health/death:** `HealthService` is the sole `humanoid.Health`/`MaxHealth` writer; default `Health` regen suppressed via `StarterCharacterScripts.Health`; `CombatantService` connects `Died` on registered NPCs; heartbeat drift guard; `CombatantService:MarkDied` is the single death funnel.
4. **Root writers:** enumerated — `DashService` (violation correction), `RagdollService` (recovery `PivotTo`), `MovementService` (all root velocity + `Teleport`/`Teleported`; `MovementValidationService` rebases on teleport).
5. **Ragdoll `Partial`:** articulation-only (attributes + optional knockback; no physics/collision/status/ownership changes).
6. **Items:** unfinished features are inert-deny — `TrainingPotion` stub removed; `UseItem` consumes only when a real handler exists.
