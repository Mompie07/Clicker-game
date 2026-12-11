# Architecture Review — JJK RPG (2026-09-29)

An honest assessment of the codebase as it stands at commit `9216a29`, written for the owner. Companion: `docs/ROADMAP.md` (how to get from here to Jujutsu Shenanigans parity inside the RPG). Every claim below cites a file, a line, or a number measured on this date; nothing is asserted from memory.

Locked decisions this review assumes: the target is **JJS-style combat inside an RPG**; **stats grant no combat power in PvP** (stats/levels matter only against NPCs); premature systems are **feature-flagged and frozen, never deleted**; the developer is **solo, full-time, directing AI coding agents**.

---

## 1. Facts and numbers

Measured with `wc`, `grep`, `git`, and the pinned toolchain (`rokit.toml`).

| Metric | Value |
|---|---|
| Server services | 33 files, 11,792 lines |
| Client controllers | 23 files, 4,177 lines |
| Shared modules | 55 files, 7,601 lines |
| TestEZ specs | 76 files, **16,128 lines** (spec:prod ratio ≈ 0.68) |
| Vendored `ProfileStore.luau` | 2,123 lines |
| Largest modules | `CombatInputService` 969 · `ResourceService` 923 · `MoveRegistry` 907 · `CameraCore` 639 · `RagdollService` 636 · `MovementValidationService` 611 · `CollisionService` 598 |
| Documentation | `ARCHITECTURE.md` 689 lines · `AUDIT.md` 230 · `SWE_SPEC.md` 311 · `TIME_POLICY.md` 73 |
| Invariants in `AGENTS.md` | 19 (invariant 2 alone is ~2,000 characters with four carve-outs) |
| Last recorded test totals (`AUDIT.md:230`) | shared 373 · server 402 · client 96 = **871 passing, 0 failing** |
| `selene src` | 0 errors, 0 warnings |
| `stylua --check src` | clean |
| `luau-lsp analyze` (Vendor excluded) | **0 diagnostics** |
| `Loader.GetService(...) :: any` occurrences | **310** |
| Git history before this session | 27 commits on 7 distinct days (Aug 8 → Sep 5), all agent-authored, one branch, no CI (`.github/` absent) |
| Working tree before this session | 166 dirty paths, 88 files `+6,780 / −4,961`, uncommitted for 24 days (landed as `9216a29`) |

Gameplay content, measured:

| Item | Value | Where |
|---|---|---|
| Move definitions | 18: `M1_1..M1_5`, `Heavy`, `Block`, `Parry`, 6 dash variants, `Technique1..4` | `src/shared/Combat/MoveRegistry.luau:19-624` |
| M1 definitions | five ~42-line literals identical except three numbers | `MoveRegistry.luau:19-227` |
| Animations | 11 entries, all public Roblox catalog placeholders (`Levitate`, `Spinner`, `Faint`, `Float Sit` for the four techniques) | `src/shared/Animation/AnimationIds.luau:9-21` |
| Remotes | 14; **zero** carry combat events, hit feedback, or VFX | `src/shared/Net/NetDefs.luau` |
| Client presentation | grep `LoadAnimation\|AnimationTrack\|Highlight\|TweenService\|hitstop` in `src/client` → **0 matches**; `ScreenGui\|ParticleEmitter\|Sound` → only `TouchControlsController.luau:13,62-63` | — |
| Who plays the attacker's animation | the **server** (`AnimationService:Play`, called from `CombatService.luau:407`) | `src/server/Services/AnimationService.luau:167` |
| Client animation prediction | none by design: "state-only prediction; the client does not animate locally" | `docs/ARCHITECTURE.md:459` |
| Character / roster / kit / awakening / Special / domain / finisher / shop / NPC service / map | none exist; Workspace is the Rojo baseplate | `default.project.json` |
| Ability loadout model | `Abilities.Equipped[1..4] = moveId`, defaults `Technique1..4` | `PlayerDataSchema.luau:27,78`, `MoveRegistry.luau:626-631` |
| Stat → damage coupling | `1 + 0.03*Body + 0.04*InnateTechnique` and a defense analogue, hardcoded in the damage path | `src/server/Services/DamageService.luau:37-49,258-260` |
| Stat → movement coupling | `StatService:GetDerivedMovementMultipliers` applied to every player | `MovementService.luau:77,289` |
| Tunables | `GameConfig` has 3 keys; `ProgressionDefs.MaxLevel = 20`; resources = `CursedEnergy`, `Stamina` | `src/shared/Config/GameConfig.luau`, `ProgressionDefs.luau`, `ResourceDefs.luau` |

Admitted live defects and gaps (from the project's own audit log):

- `MovementValidationService` teleported a stationary legitimate player "every 0.25s indefinitely (observed live: 700+/1300+ unbounded corrections until respawn or leave)" — `docs/AUDIT.md:225`.
- "NOT RUN: two-player combat (single-player Studio session), real-network latency/jitter/loss simulation" — `docs/AUDIT.md:230`.
- `SWE_SPEC.md` "reads like a to-do list"; §15 extensibility map "still mostly future"; §12 dependency graph missing ~12 services — `docs/AUDIT.md:213-216`.

Target reference (Jujutsu Shenanigans, verified against the community wikis): 20-player servers; every character = M1 chain + slots 1–4 + Special (R) + awakening (G, meter filled by dealing damage, restores HP, swaps to a full second kit for roughly 17 of 27 characters); domains with cooldown and duration; finishers; destructible Shibuya-style city; money per kill; emote shop; R6; mobile support; 27 characters shipped over ~18 months by a team.

---

## 2. What you must know about this architecture

These are the ten load-bearing ideas. If you or an agent forget one of them, something breaks in a way that takes a day to find.

1. **Loader contract.** Services/controllers declare `Name`, `Dependencies`, optional `Critical`; the Loader topo-sorts, runs every `OnInit` sequentially (must not yield), then `task.spawn`s every `OnStart`. All `PlayerReady`/`PlayerLeaving`/`PlayerFinalized`/`CharacterSpawned`/`CharacterDied` subscriptions must be made in `OnInit` via `Loader.ConnectLifecycle` (the Loader errors if a declared listener is missing). `Critical` services must reach `Ready` or joiners are kicked. (`src/shared/Framework/Loader.luau`, `StartupTracker.luau`)
2. **One write path for persistence.** `DataService:Update` / `UpdateMulti` clone the section, run the mutator on its own coroutine (a yield or nested `Update` is an error), validate with `PlayerDataSchema.ValidateSection`, commit a detached copy, fire `DataChanged`, then send a typed `DataSync` envelope (`session` + monotonic `rev`). Loads run `SessionData.Prepare` on a working copy — a failed load never persists and never falls back to defaults. Schema is v4 with three migrations. (`src/server/Services/DataService.luau`, `src/shared/Data/*`)
3. **State model.** One exclusive action state per combatant (`ActionStates` transition table) plus counted, sourced, handle-removed statuses (`StatusEffects` with declarative `blocksActions` / `blocksMovement` / `forcesIdle` / `hasMagnitude`). `StateService` publishes a movement-modifier packet; `MovementService` is the only writer of `Humanoid.WalkSpeed` / `JumpHeight`. (`src/shared/State/*`, `StateService.luau`, `MovementService.luau`)
4. **Combat pipeline, in order.** `UserInputDriver → InputController → CombatInputController (seq, InputReconcile) → CombatInput remote → CombatInputService (ValidateRequest, generation gate, combo/cancel/buffer) → ActionService:Authorize (single legality evaluator + resource reservation) → CombatService:Execute (spend-first, guarded prelude, full rollback on failure) → ActionRunner phases → HitboxService window → DamageService:Apply (Invulnerable → Parried → rear/unblockable → GuardBroken → Blocked → Hit) → HealthService (sole `Humanoid.Health` writer) → CombatantService:MarkDied (idempotent, first source wins)`. (`docs/ARCHITECTURE.md` §10.5, §10.7, §10.9)
5. **Identity is generation-scoped.** Player combatant ids are `"player_" .. UserId` and collide across lives *by design* (`src/shared/Combat/Combatant.luau:17-19`). `CharacterService` stamps a `CharacterGeneration` attribute, `Combatant.generation` carries it, and `CombatantService:IsCurrent` gates every mutation. Operations on a stale object are logged no-ops.
6. **Two clocks.** `TimeService:GetMonotonic()` (scaled) drives statuses, cooldowns, move phases, hitbox windows, input timing, respawn, ragdoll durations. `TimeService:GetUnscaled()` / `os.clock()` drives dash session bounds, impulse lifetimes, anti-cheat, rate limits, playtime, and every client clock. Never compare across domains. (`docs/TIME_POLICY.md`)
7. **Root-write ownership is closed-enumerated.** Server: `DashService` (dash-violation correction), `RagdollService` (recovery `PivotTo`), `MovementService` (all root velocity, and `Teleport`, the only authorized teleport). Client: `DashController` (predicted dash only). Any new writer requires amending invariant 2 first.
8. **Camera.** The stock PlayerModule owns the pose, zoom, look input, shift lock, and mouse behaviour. `CameraController` is the only project module allowed to write `CurrentCamera` properties, and only through its effects/modes stack (`CameraCore`, pure). `GetControlYaw` is gameplay truth; `GetRenderedCFrame` is presentation only.
9. **Verification surface.** Studio-only `DebugService` chat commands are the manual test surface (`/state`, `/stun`, `/addxp`, `/mvs`, ...). `/test [all|shared|server|client]` is the only TestEZ entry point; suites serialize and restore log level, time scale, input, and camera state even on failure.
10. **Noncombat operations are at-most-once.** Settings, stat allocation, and item use carry an `opId`; the owning service resolves through an `OperationLedger` dedup store and replies on `OperationResult`; retries replay the recorded verdict without re-executing. (`src/shared/Net/OperationLedger.luau`)

---

## 3. Ratings

| Axis | Score | Justification |
|---|---|---|
| Foundation engineering quality | **8.5 / 10** | Zero lint, zero type diagnostics, 871 green tests, real transactional persistence, disciplined single-writer ownership, generation-safe identity, deliberate error boundaries. This is better than most Roblox games that have shipped. The half point lost is for type erasure at service boundaries (§4.5). |
| Fit for the target (JJS-feel fighter inside an RPG) | **4 / 10** | The architecture explicitly designs presentation and local prediction *out* (§4.2, §4.3). There is no character, kit, awakening, or domain model (§4.7). The stat → damage wiring contradicts the "stats off in PvP" rule (§4.7). Content authoring is copy-paste (§4.8). Everything that exists is *compatible* with the target, but almost nothing *serves* it yet. |
| Product progress toward JJS | **1 / 10** | No HUD, no VFX, no SFX, no client animation, no characters, no map, no NPCs, placeholder catalog animations, and the game has never been played by two people at once. |
| Process and sustainability | **4 / 10** | 24 days and ~11.7k changed lines sat uncommitted on a single branch with no remote CI. The audit log records ten consecutive hardening passes and zero feature passes since Phase 6. The docs admit their own staleness. |
| **Overall** | **5 / 10** | **An excellent engine for a game that does not exist yet.** |

---

## 4. Critique

Ordered by how much each item is costing you. Each one cites its evidence.

### 4.1 The investment is inverted

Roughly two months of work produced 16,128 lines of tests and a 689-line architecture document for 18 moves, 11 catalog placeholder animations, and a baseplate. `docs/AUDIT.md` lists, in order: foundation hardening, camera foundation, foundation contract, test foundation, schema/binding hardening, persistence hardening, timing/scheduler hardening, health/death/resource hardening, input-protocol hardening, operation/sync hardening, operation/sync re-audit, combat pipeline hardening, combat commit-boundary hardening, movement-validation hardening, movement-anchor hardening, collision/ragdoll/spatial hardening, inventory/progression hardening, release qualification. That is eighteen passes over the same code and not one pass that added something a player could see. The codebase is optimized for agents not breaking things, not for players having fun. Those are different objectives, and the second one is the one that pays.

### 4.2 Feel is architected out, and feel is the entire product

`ARCHITECTURE.md:459` states the policy: "state-only prediction; the client does not animate locally." `CombatService.luau:407` has the *server* call `AnimationService:Play` for the attacker's own move. There is no combat-event remote in `NetDefs.luau`; non-owner clients learn about combat exclusively through replicated attributes (`ActionState`, `Stunned`, ...). `src/client` contains no `LoadAnimation`, no `TweenService`, no hitstop, no camera shake wired to a hit, no particle, no sound.

Concretely, at a typical 100–150 ms round trip: the attacker presses M1, waits one RTT, then sees their own punch begin. The victim's health number changes and their character freezes for `hitstun`, with no animation, no flash, no sound, no shake, no hitstop. Jujutsu Shenanigans' entire appeal is that M1s are snappy and moves are loud. This codebase has *correctly* solved every problem except the one the genre is about.

### 4.3 Server hitboxes with no latency compensation

`HitboxService:StartWindow` (`HitboxService.luau:112`) runs its spatial queries on the server against the server's view of positions. The attacker's screen and the server disagree by one RTT in both directions, so a move that visibly connects on the attacker's screen misses on the server, and vice versa. That is acceptable for a first slice. It is disqualifying for a battlegrounds fighter at parity, where every serious competitor uses either client hit-candidates validated server-side, or a server-side position rewind buffer. No decision has been made, and nothing in the architecture reserves a place for one.

### 4.4 Anticheat before an audience

`MovementValidationService.luau` (611 lines) plus `MovementValidation.luau` plus their specs total 1,264 lines. It has been hardened across five separate passes (`AUDIT.md` movement-validation, movement-anchor, release-qualification). It is also the *only* subsystem in the audit log that has demonstrably hurt a legitimate player live: `AUDIT.md:225`, "a stationary corrected player was teleported every 0.25s indefinitely (observed live: 700+/1300+ unbounded corrections until respawn or leave)." It protects a server with zero concurrent players against a threat model that has not been observed, and its false-positive rate has never been measured against a population because there is no population.

### 4.5 Type safety is switched off at every boundary that matters

Every module starts with `--!strict` and `luau-lsp` reports zero diagnostics. That number is hollow: `Loader.GetService(...) :: any` appears **310 times**. `Loader.GetService` itself returns the opaque `Types.Service` (`Loader.luau:321`), so every caller immediately erases it to `any`. A typo in a cross-service method name, a wrong argument order, or a changed return type is a runtime error at the call site, not a compile error. The strongest tool in the repository is disabled exactly where bugs cross module boundaries — and cross-module calls are the only calls in a service architecture.

### 4.6 Invariant sprawl

`AGENTS.md` has 19 invariants. Invariant 2 is a ~2,000-character paragraph containing four explicit carve-outs and the phrase "Server root writes are closed under this list." Invariant 19 exists to patch a self-inflicted design choice: combatant ids "collide across respawns by design" (`Combatant.luau:17`), so a generation counter, an `IsCurrent` gate, and stale-object no-op logging had to be threaded through `HealthService`, `ResourceService`, `RagdollService`, `CombatService`, `CombatInputService`, and `ActionService`. A rule that needs a paragraph of exceptions is a changelog, not an invariant. Agents given 19 paragraph-length rules will satisfy them literally and miss the intent — which is exactly what the audit log shows happening repeatedly (the same subsystems re-hardened pass after pass).

### 4.7 The data model does not fit JJS, and it violates the PvP rule you just chose

- There is no `Character` concept anywhere in schema, shared, or server. No roster, no kit, no awakening meter, no Special, no awakened-kit swap, no domain state, no finisher, no per-kill currency, no shop.
- `Abilities.Equipped[1..4]` (`PlayerDataSchema.luau:27`) is an RPG loadout: pick any four unlocked moves. JJS has no such thing — a character *is* its kit.
- `DamageService.luau:37-49` bakes `Body` and `InnateTechnique` allocations into every hit's damage and defense, and `MovementService.luau:77,289` applies stat speed/jump multipliers to every player. With "stats off in PvP" as the rule, this is exactly the coupling that must not exist. It also violates `ARCHITECTURE.md:647` ("Stats: `StatService` computes derived stats … must not let other systems read raw allocations") — `DamageService` reads raw allocations via `StatService:GetAllocatedPoints` and computes its own formulas.

### 4.8 Content authoring is copy-paste

`MoveRegistry.luau` is 907 lines for 18 moves: about 50 lines per move. `M1_1` through `M1_4` (`MoveRegistry.luau:19-185`) are byte-identical apart from `id`, the `comboRules.count`, and the `into` target. The `MoveDef` type is a bag of optional sub-tables (`m1?`, `heavy?`, `dash?`, `hitboxProfile`, `damageProfile`, `blockProperty?`) — a discriminated union pretending to be a struct, so nothing stops an author from giving a `Block` an `m1` block. JJS parity is roughly 220 moves; at the current density that is ~11,000 lines of literals in one file. There is no primitive for a projectile, a grab, a counter/stance, a summon, a multi-hit, an area-over-time, or a blink — every one of which appears in the first four JJS characters.

### 4.9 A dev-only feature taxed the whole codebase

`TimeService.luau:29`: "SetTimeScale is a dev/debug tool only — slow-mo is not a shipping feature." That non-feature is the reason `docs/TIME_POLICY.md` exists, the reason every service has to choose between two clocks, the reason for the per-API zero-duration table, and the direct cause of three documented bugs (`AUDIT.md:39-40`: dash and impulse lifetimes on the wrong clock; `ActionRunner` startTime domain mix). A shipping feature can justify that tax. A debug toggle cannot.

### 4.10 Enterprise idempotency for a rebind button

`OperationLedger` + `OperationDefs` + `OperationController` + their four specs total 1,054 lines. They give settings writes, stat allocation, and item use at-most-once semantics with replayed verdicts, in-flight markers, and op-mismatch detection. All of it is correct. None of it is visible to a player, and it was built before a health bar existed. Item use is the one case where a double-execute costs a real asset; the rest could be "last write wins" with a tenth of the code.

### 4.11 Repository hygiene was a single point of failure

Before this session: 166 dirty paths, 88 files with `+6,780 / −4,961` lines, uncommitted for 24 days, on one branch, with no `.github/` and no CI. One disk failure would have erased a month. Every one of the 27 commits is agent-authored, which means no human has ever reviewed a diff before it landed. (`9216a29` closes the immediate exposure; CI and a remote do not exist yet.)

### 4.12 The documentation is stale by its own admission

`AUDIT.md:213-216` records that `SWE_SPEC.md` "reads like a to-do list", the §15 extensibility map is "still mostly future", and §12 is missing roughly a dozen services. There are three overlapping sources of truth — `ARCHITECTURE.md`, `AGENTS.md`, `SWE_SPEC.md` — and they drift. The audit log itself is now the most accurate description of the system, which is backwards.

### 4.13 The one thing that matters has never been tested

871 tests pass. `AUDIT.md:230`: "NOT RUN: two-player combat (single-player Studio session), real-network latency/jitter/loss simulation." A fighting game whose combat has never been fought is untested, regardless of the suite size.

### 4.14 Touch buttons before a health bar

`TouchControlsController.luau` creates a `ScreenGui` with combat buttons for mobile. There is no health bar, no posture bar, no cursed-energy bar, no cooldown indicator, no damage number, no character name. The only UI in the game is the one that lets a phone press buttons whose results it cannot see.

---

## 5. Fixes

Policy: feature-flag and freeze; nothing is deleted; all 871 tests stay green. Items that change a documented rule are marked **amend**.

### P0 — this week

| # | Fix | Files | Notes |
|---|---|---|---|
| 1 | Push to a remote; add CI (`stylua --check src`, `selene src`, `rojo sourcemap` + `luau-lsp analyze`, `rojo build --project production.project.json`); adopt feature branches | `.github/workflows/ci.yml` | Done in commit form for the dirty tree (`9216a29`). CI still missing. |
| 2 | **Freeze the foundation.** Add to `AGENTS.md`: no new invariants; no hardening pass without a reproducing bug from live play; every agent task must name the player-visible outcome it serves | `AGENTS.md` | Breaks the loop in §4.1. |
| 3 | **Presentation layer.** New `CombatEvent` remote (server → all clients, `rate = 0`) carrying `{ attackerId, moveId, kind: "Start"\|"Active"\|"Hit"\|"Blocked"\|"Parried"\|"GuardBroken"\|"End", targetId?, position? }`, fired from `CombatService` at phase changes and from `DamageService:Apply` outcomes. New client `CombatFXController` (VFX, SFX, hitstop, `CameraController:Shake`) and `AnimationController` (owner plays the move animation on `ActionPredicted`/`ActionConfirmed`; other clients on `CombatEvent`). `AnimationService` restricted to non-player combatants. | `NetDefs.luau`, `CombatService.luau`, `DamageService.luau`, new `client/Controllers/CombatFXController.luau`, new `client/Controllers/AnimationController.luau`, `AnimationService.luau` | **Amend** `ARCHITECTURE.md` §10.5 (line 459) and §15 "Animations / FX". Addresses §4.2. |
| 4 | `GameConfig.MovementValidationMode = "log" \| "enforce"`, default `"log"`: anomaly scoring and corrections are computed and logged, `MovementService:Teleport` is not called. Dash path validation stays enforced (bounded, cheap). | `GameConfig.luau`, `MovementValidationService.luau` | Addresses §4.4. Re-enable in Roadmap Phase G with telemetry. |
| 5 | `GameConfig.PvPStatScaling = false`: `DamageService` and `MovementService` use identity multipliers when both combatants are players. Route through a new `StatService:GetCombatMultipliers(player, context)` so the formulas leave `DamageService`. | `GameConfig.luau`, `StatService.luau`, `DamageService.luau`, `MovementService.luau` | **Amend** `ARCHITECTURE.md` §9.1 derived-modifier wording. Addresses §4.7 and restores §15's Stats row. |

### P1 — the next two to four weeks

| # | Fix | Files | Notes |
|---|---|---|---|
| 6 | **Typed service handles.** `shared/Framework/ServiceTypes.luau` exporting each service's public API type; `Loader.GetService` becomes generic or gains per-service typed accessors. Goal: 310 → 0 `:: any`. Mechanical, agent-friendly, one service at a time. | `Loader.luau`, new `ServiceTypes.luau`, every service | Addresses §4.5. |
| 7 | **Character model.** `shared/Characters/CharacterDefs.luau` (roster: `id`, `displayName`, `maxHealth`, `baseKit = { M1Chain, Slot1..4, Special }`, `awakenedKit?`, `awakening = { meterMax, hpRestore, duration? }`, `domain?`). Per-character folders `shared/Characters/<Id>/{Kit.luau, Anims.luau}`. `MoveRegistry` becomes an aggregator over kits. New `MoveBuilder` with `M1Chain(n, tuning)`, `Strike`, `Projectile`, `Grab`, `Counter`, `Summon`, `Blink`, `AoE`. `MoveDef` becomes a real discriminated union on `kind`. | new `shared/Characters/**`, `MoveRegistry.luau`, `Types.luau` | Addresses §4.7, §4.8. |
| 8 | **Schema v5** (additive + `Migrations[4]`): `Characters = { Selected: string, Unlocked: { [id]: true } }`. `Abilities` stays as-is and dormant (invariant 8 forbids renaming). Awakening meter = `ResourceDefs.Awakening` (regen 0, `ResetOnSpawn`, filled by `DamageService` on `Hit`, drained on G). | `PlayerDataSchema.luau`, `Migrations.luau`, `ResourceDefs.luau` | Fits `ResourceService` without changes. |
| 9 | Unique per-life ids (`"player_" .. UserId .. "_" .. generation`) so invariant 19 collapses to "ids are unique"; retire `IsCurrent` gates opportunistically as modules are touched. | `Combatant.luau`, `CombatantService.luau`, callers | **Amend** invariant 19. Addresses §4.6. |
| 10 | **Docs restructure.** `ARCHITECTURE.md` → `docs/INVARIANTS.md` (one page, one sentence per rule, carve-outs live in the owning system doc) + `docs/systems/<Name>.md`. Mark `SWE_SPEC.md` historical. Shrink `AGENTS.md` to build commands + a link to `INVARIANTS.md`. | `docs/**`, `AGENTS.md` | Addresses §4.6, §4.12. |
| 11 | `docs/PLAYTEST.md`: two-client Studio protocol (Test → 2 players, `IncomingReplicationLag` 0.1s), a feel checklist, and a place to record notes. Run it every week. | new `docs/PLAYTEST.md` | Addresses §4.13. |
| 12 | HUD v0: health, posture, cursed energy, awakening bar, four slots + Special with cooldown sweeps, character name. Reads `ResourceController`, `StateController`, `DataController` observers only. | new `client/Controllers/HUDController.luau` (+ UI modules) | Addresses §4.14. |

### P2 — when convenient

| # | Fix | Files | Notes |
|---|---|---|---|
| 13 | Fence `SetTimeScale` so only `TestService` may call it; keep the two-clock split only where physics genuinely needs real time. | `TimeService.luau`, `DebugService.luau` | Addresses §4.9 without deleting anything. |
| 14 | `GameConfig.OperationReplay = false` path for settings and stat allocation (last write wins); keep replay for `UseItem`. | `SettingsService.luau`, `StatService.luau` | Addresses §4.10. |
| 15 | Hit-latency strategy spike (Roadmap Phase C): prototype client hit-candidates + server validation (distance, facing cone, active-window timing, per-target once) versus a 200 ms server rewind buffer in `SpatialQueryService`; pick one from measured feel. | `HitboxService.luau`, `SpatialQueryService.luau`, `CombatInputController.luau` | Addresses §4.3. Do not defer past Phase C. |

---

## 6. The next two weeks

| Days | Work | Done when |
|---|---|---|
| 1 | Remote + CI + feature branches; freeze rule in `AGENTS.md`; `PvPStatScaling` and `MovementValidationMode` flags | CI green on `main`; flags default to `false` / `"log"` |
| 2–3 | `CombatEvent` remote; `CombatFXController` with hitstop + `CameraController:Shake` on `Hit`; client `AnimationController` skeleton | Punching a dummy shakes the camera and freezes for 60 ms on the attacker's screen with no server round trip for the animation start |
| 4–5 | HUD v0 | You can see health, posture, CE, and four cooldowns while fighting |
| 6–7 | Commission or buy one R6 M1 set (five punches), block, dash, and four placeholder technique animations; wire them into `AnimationIds` | No catalog placeholder remains in the M1/block/dash path |
| 8–10 | `docs/PLAYTEST.md`; run the two-client protocol at simulated 100 ms; write down what feels wrong | A dated feel-notes section exists with at least ten observations |
| 11–14 | Typed service handles for `DataService`, `StateService`, `CombatantService`, `HealthService`, `ResourceService`, `CombatService` | `:: any` count below 200 and falling |

After that, follow `docs/ROADMAP.md` Phase B.
