# Roadmap — from foundation to Jujutsu Shenanigans parity inside the RPG

Companion to `docs/REVIEW.md`. This is the build order, the exit criteria, and the effort estimates for turning the current framework into a JJS-style battlegrounds fighter wrapped in the existing RPG layer.

**Assumptions**
- One full-time developer directing AI coding agents. Agents write code; the developer decides, playtests, and sources art.
- Animations and VFX are bought, commissioned, or self-made. They are the **critical path**: budget two to three working days per character for animation even when outsourced, and start the pipeline in Phase A, not Phase E.
- **Stats grant no combat power in PvP.** Levels, stat points, and gear matter only against NPCs (missions, bosses, world enemies). Arena PvP is character-and-skill only, exactly like JJS. This is enforced by a flag in Phase 0 so no later content can depend on the opposite.
- Premature systems are feature-flagged and frozen, never deleted. All 871 existing tests stay green throughout.
- Estimates are effort in calendar weeks at full-time pace. They are not promises. If hardening passes resume at the previous cadence (see `REVIEW.md` §4.1), roughly double them.

**Definition of done for the whole roadmap: the JJS parity checklist**

- [ ] M1 chain (4–5 hits) with a finisher hit that knocks back / ragdolls
- [ ] Block, parry, guard break, blockstun, posture
- [ ] Dash (short/long, directional) and forward-dash strike
- [ ] Four numbered moves + Special (R) per character, on cooldowns
- [ ] Awakening bar filled by damage dealt; G triggers awakening, restores HP, swaps to a full awakened kit (or a single awakened move for base-only characters)
- [ ] Domain expansions: interior, sure-hit status, duration, long cooldown, clash rules
- [ ] Finishers (cosmetic executions on low-health kills)
- [ ] Destructible arena (Shibuya-style city)
- [ ] 20-player servers at stable frame time
- [ ] Money per kill; shop (emotes, cosmetics)
- [ ] Character select with a roster; unfinished characters gated
- [ ] Mobile controls with a real HUD
- [ ] Private servers
- [ ] Anticheat enforcement re-enabled with a measured false-positive rate

---

## Phase overview

| Phase | Weeks | Goal | Exit criteria |
|---|---|---|---|
| 0 Hygiene | 1 | Remote, CI, frozen foundation, flags, docs split started, typed services started | CI green on `main`; `PvPStatScaling=false`; `MovementValidationMode="log"`; `INVARIANTS.md` exists; `:: any` count falling |
| A Vertical slice: feel | 2–4 | Presentation layer, client animation, hit FX/SFX/hitstop/shake, HUD v0, first real animation set, two-player protocol | Two players M1/block/parry/dash each other at simulated 100 ms and it feels right; feel notes recorded |
| B Character system | 5–7 | `CharacterDefs`, kits, `MoveBuilder`, schema v5, character select, awakening resource, G kit swap, Special | Select "Vessel" → play base kit → bar fills → G swaps to awakened kit with HP restore |
| C Move primitives | 8–11 | Projectile, grab, counter/stance, multi-hit, AoE, blink, summon, lock-on; hit-latency strategy chosen and shipped | Every primitive has one test move, a spec, and an FX hook; a four-move kit is authored in under a day |
| D Arena and destruction | 12–14 | Shibuya-style arena, spawns, destructible buildings, collision groups, 20-player perf pass | 20 bots at stable frame time; buildings break from Heavy and technique hits |
| E Roster wave 1 and domains | 15–20 | Four characters with base + awakened kits; `DomainService`; finishers v0 | Four fully playable characters; one domain each where canonical |
| F RPG wrapper (PvE-only power) | 21–24 | Stats/levels vs NPCs only; Yen per kill; shop; NPC missions; quests schema v6 | Yen earned and spent; one PvE mission loop; PvP provably level-agnostic |
| G Polish and launch | 25–28 | Emotes, settings UI, mobile pass, anticheat re-enabled with telemetry, soak tests, private servers, analytics | Public test server; anticheat false-positive rate under target |
| Ongoing | — | One character every two to three weeks; balance from telemetry | — |

Dependencies: 0 → A → B → C → {D, E} → F → G. D and E can run in parallel if art for the arena is outsourced while kits are authored.

---

## Phase 0 — Hygiene (week 1)

**Goal.** Stop losing work, stop the hardening loop, and lock the two rules that later content depends on.

**Tasks**
1. Push to a remote. Add `.github/workflows/ci.yml` running `stylua --check src`, `selene src`, `rojo sourcemap --include-non-scripts -o sourcemap.json` + `luau-lsp analyze ...` (the exact command from `AGENTS.md`), and `rojo build --project production.project.json -o /tmp/release.rbxl`. Branch protection on `main`; feature branches for every task.
2. `AGENTS.md`: add the freeze rule — no new invariants; no hardening pass without a reproducing bug from live play; every agent task names the player-visible outcome it serves.
3. `GameConfig.PvPStatScaling = false`. New `StatService:GetCombatMultipliers(player, context: "pvp" | "pve") -> { Damage, Defense, Speed, Jump }`; returns identity for `"pvp"` when the flag is off. `DamageService` and `MovementService` call it instead of computing their own formulas. Amend `ARCHITECTURE.md` §9.1.
4. `GameConfig.MovementValidationMode = "log"`. `MovementValidationService` computes everything but calls `MovementService:Teleport` only in `"enforce"`. Dash path validation remains enforced.
5. Start `docs/INVARIANTS.md` (one sentence per rule; carve-outs move into `docs/systems/<Owner>.md`). Mark `SWE_SPEC.md` historical at the top.
6. Start typed service handles: `shared/Framework/ServiceTypes.luau`; convert `DataService`, `StateService`, `CombatantService`, `HealthService`, `ResourceService`, `CombatService` callers first.

**Exit criteria.** CI green on `main`; both flags default as above and are covered by one spec each; `INVARIANTS.md` fits on one page; `grep -c ":: any"` for `GetService` is below 200 and falling.

---

## Phase A — Vertical slice: feel (weeks 2–4)

**Goal.** Make hitting someone feel like hitting someone. Nothing else in the roadmap is worth doing until this is true.

**Tasks**
1. `CombatEvent` remote in `NetDefs` (server → all clients, `rate = 0`): `{ attackerId, moveId, kind: "Start"|"Active"|"Hit"|"Blocked"|"Parried"|"GuardBroken"|"End", targetId?, position? }`. Fired from `CombatService` at phase transitions and from `DamageService:Apply` per outcome. Amend `ARCHITECTURE.md` §10.5 line 459 and §15 "Animations / FX".
2. Client `AnimationController`: the local player plays the move's animation immediately on `CombatInputController.ActionPredicted`/`ActionConfirmed` (and stops/blends on `ActionDenied`); other players' moves play on `CombatEvent.Start`. `AnimationService` (server) restricted to non-player combatants.
3. Client `CombatFXController`: per-move VFX/SFX keyed by `moveId` + `kind`; hitstop (60–90 ms local animation freeze on `Hit`), `CameraController:Shake`/`Impulse` on hit and on being hit, block spark on `Blocked`, parry flash on `Parried`. Data-driven from a new `shared/Combat/FXDefs.luau`.
4. HUD v0 (`HUDController` + UI modules): health, posture, cursed energy, awakening bar (placeholder until Phase B), four slots + Special with cooldown sweeps, character name. Reads `ResourceController`, `StateController`, `DataController`, and a new `CooldownSync` if cooldown replication is needed (check `CooldownService` first — it may need an owner-only remote).
5. First real animation set for R6: five M1 punches, block idle, block hit, parry, dash, heavy. Replace `AnimationIds` placeholders. Contract an animator for the roster now; lead time is weeks.
6. `docs/PLAYTEST.md`: two-client Studio protocol (Test tab → 2 players; `Studio Settings → Network → IncomingReplicationLag = 0.1`), a feel checklist (M1 responsiveness, hit confirmation, block readability, dash snappiness, ragdoll weight), and a dated notes section. Run weekly from here on.

**Exit criteria.** Two clients fight at simulated 100 ms; the attacker's punch starts within one frame of the press; every hit produces animation, sound, shake, and hitstop on both screens; the HUD shows health/posture/CE/cooldowns; at least ten feel observations are written down.

**Risks.** Animation supply. Mitigation: commission in week 2, use the placeholder set to validate timing meanwhile.

---

## Phase B — Character system (weeks 5–7)

**Goal.** Replace the RPG loadout with JJS's shape: a character *is* its kit.

**Tasks**
1. `shared/Characters/CharacterDefs.luau`: roster entries `{ id, displayName, maxHealth, baseKit = { M1Chain, Slot1, Slot2, Slot3, Slot4, Special }, awakenedKit?, awakening = { meterMax, hpRestorePct, duration?, kind: "kit" | "singleMove" }, domain?, unlock = "free" | "gamepass" | "hidden" }`. Per-character folders `shared/Characters/<Id>/Kit.luau`, `Anims.luau`, `FX.luau`.
2. `MoveBuilder` (`shared/Combat/MoveBuilder.luau`): `M1Chain(n, tuning)`, `Strike(spec)`, plus stubs for the Phase C primitives. `MoveRegistry` becomes an aggregator that loads every character kit and validates ids are globally unique. `MoveDef` becomes a discriminated union on `kind` (`M1 | Heavy | Block | Parry | Dash | Strike | Projectile | Grab | Counter | Summon | Blink | AoE | Domain`).
3. Schema v5 (additive + `Migrations[4]`): `Characters = { Selected: string, Unlocked: { [id]: true } }`. `Abilities` stays untouched and dormant (invariant 8). `PlayerDataSchema.ValidateSection` covers the new section.
4. `CharacterSelectService` (server) + `CharacterSelectController` and UI (client): pick a character; the server rebinds slots via `MoveRegistry.ResolveSlot(character, slot)`; character switch is allowed only while `Idle` and applies on next spawn or immediately in a lobby zone.
5. Awakening: `ResourceDefs.Awakening` (`BaseMax` per character, regen 0, `ResetOnSpawn = true`); `DamageService` adds meter on `Hit` (attacker) and a smaller amount on being hit; `AwakeningService` handles G: consumes the meter, applies `Awakened` status, restores HP via `HealthService:Heal`, swaps the active kit, and ends on duration or death. Base-only characters execute the single awakened move instead.
6. Special (R): a fifth kit slot with its own `ActionDefs` entry, `ControlDefs` binding (`R` / `ButtonR1` / `CombatButton7`), and schema-v5 default binding via the same migration.
7. First two kits authored through the new path: Vessel (Yuji) and Honored One (Gojo) base kits, using Phase A/C primitives available so far.

**Exit criteria.** Select Vessel → play its base kit → bar fills from hits → G swaps to the awakened kit with HP restore → death resets. Authoring a second kit takes under a day of agent time excluding art.

---

## Phase C — Move primitives (weeks 8–11)

**Goal.** Make every move type that the first four JJS characters need authorable from data, and settle hit latency.

**Tasks**
1. **Projectile** — server-spawned, `SpatialQueryService` sweep per heartbeat, `CombatPolicy` filtering, client-predicted visual from `CombatEvent.Start`. (Lapse Blue, Reversal Red, Divergent Fist projectiles.)
2. **Grab** — hit → both combatants enter a `Grabbed`/`Grabbing` status pair, a scripted cinematic (`CameraController:StartCinematic` for both), unblockable rules, escape rules. (Vessel's Manji Kick / Todo-style throws.)
3. **Counter / stance** — `Countering` status with a window; a `Hit` on the counter-holder during the window triggers the counter move on the attacker instead. (Hakari's Fever Breaker, Nanami's Collapse variants.)
4. **Multi-hit** — `hitboxProfile.hits = n` with per-hit interval and per-target once-per-hit semantics in `HitboxService`.
5. **AoE** — ground or self-centred area with duration; reuses `HitboxService` windows with `lifetime`.
6. **Blink / teleport** — `MovementService:Teleport` with a `"blink"` reason so `MovementValidationService` rebases; server-authoritative destination selection.
7. **Summon** — `CombatantService:RegisterNpc` for shikigami-style summons with `owner`; simple AI (`NPCBrain` per summon) driven by the Scheduler; `CombatPolicy` already treats owner↔summon as friendly. (Ten Shadows' Divine Dogs, Nue.)
8. **Lock-on** — client `TargetController` picks a target by camera cone; `CombatInputController` sends direction toward the target for `directional` moves; a `LockOn` `CameraMode` via `CameraController:PushMode`.
9. **Hit-latency strategy spike (decide by week 9).** Prototype both: (a) client sends hit-candidate `{ moveId, targetIds, clientTime }` during the active window and the server validates distance, facing cone, window timing, and once-per-target before applying damage; (b) a 200 ms position rewind buffer in `SpatialQueryService` so server hitboxes query where targets *were* at the attacker's press time. Measure with the `PLAYTEST.md` protocol at 100 ms and 200 ms lag; pick one; delete the other prototype. Amend invariant 6 wording ("client input is a request") to describe validated hit candidates if (a) wins.

**Exit criteria.** Each primitive has one test move in a `Dev` character, one spec, and one FX hook; the hit-latency decision is recorded in `docs/systems/Hitbox.md` with measurements; Vessel and Honored One base kits are complete.

---

## Phase D — Arena and destruction (weeks 12–14)

**Goal.** A place to fight that reacts to the fight.

**Tasks**
1. Shibuya-style arena: streets, a few multi-storey buildings, rooftops, spawn points as `SpawnLocation`s consumed by `CharacterService`. Buy or commission modular kit pieces; assemble in Studio; keep it as a place asset synced alongside Rojo (not in `src/`).
2. `DestructionService`: pre-fractured building pieces tagged `Destructible` with health; `DamageService` outcomes with `knockback` or `damageType == "CursedEnergy"` above a threshold call `DestructionService:Damage(part, amount)`; broken pieces become unanchored debris with a lifetime, replicated by the engine; optional client-side debris via `CombatEvent` for cheap cosmetic rubble.
3. `CollisionService` groups: `Debris` group non-colliding with `Combatant`, colliding with `WorldGeometry`.
4. 20-player performance pass: spawn 20 dummy combatants running M1 chains via `DebugService`; profile with the Studio MicroProfiler; budget `HitboxService`, `MovementValidationService` (log mode), `ResourceService` regen, and replication.

**Exit criteria.** 20 bots fighting at a stable server frame time; a Heavy or technique hit into a wall breaks it and the debris clears; no frame-time spikes above budget in the profiler.

---

## Phase E — Roster wave 1 and domains (weeks 15–20)

**Goal.** Four complete characters, including awakened kits and domains where canonical.

**Characters.** Vessel (Yuji → Sukuna), Honored One (Gojo → Six Eyes / Unlimited Void), Ten Shadows (Megumi → Mahoraga path), Restless Gambler (Hakari → Idle Death Gamble). These four cover every Phase C primitive and both awakening kinds.

**Tasks**
1. `DomainService`: on cast, applies `DomainOwner` to the caster and `InDomain` + `SureHit` statuses to every combatant inside the radius; spawns or teleports participants into a prebuilt interior (`MovementService:Teleport`, `"domain"` reason); runs a duration timer on the gameplay clock; on end, returns participants and applies the cooldown. Clash rule v0: the domain with the later cast wins; refine after playtesting. Domain interiors are place assets, one per domain.
2. `FinisherService`: when a `Hit` kills a target below a health threshold with a move flagged `finisher`, both combatants play a paired cinematic (`CameraController:StartCinematic`) and the corpse is presented per the finisher's `RagdollService` request.
3. Author the eight kits (four base, four awakened) with `MoveBuilder`; commission animations in parallel from week 15.
4. Balance pass from `PLAYTEST.md` sessions: damage, cooldowns, awakening meter rates.

**Exit criteria.** All four characters playable with base and awakened kits; Unlimited Void, Malevolent Shrine, Chimera Shadow Garden, and Idle Death Gamble implemented; finishers trigger; a full 1v1 of every matchup has been played and noted.

---

## Phase F — RPG wrapper, PvE-only power (weeks 21–24)

**Goal.** Give the existing progression, stats, inventory, and currency systems something to do without touching PvP balance.

**Tasks**
1. Confirm the rule in code: `StatService:GetCombatMultipliers(player, "pvp")` is identity regardless of allocations; a spec asserts it; `DamageService` chooses `"pvp"` whenever both combatants are players.
2. Yen per kill: `CombatantDied` with a player attacker → `DataService:Update(attacker, "Currency", ...)`. Bounty scaling by streak is optional.
3. `ShopService` + shop UI: emotes and cosmetics from `ItemDefs` purchased with Yen; Robux products via `MarketplaceService` later. Reuses `ItemService` inventory.
4. NPC combat: `NPCService` spawning `CombatantService:RegisterNpc` enemies with `NPCBrain` behaviours (approach, M1 chain, block, dash). Stats and level apply against them via `"pve"` context. XP from `ProgressionService:AddXP` on NPC kills.
5. Missions: `MissionDefs` (kill N, survive, escort) + schema v6 `Quests` section (additive + `Migrations[5]`); mission board UI.
6. Decide what stat points buy in PvE: damage/defense vs NPCs, cursed-energy cap, stamina cap, cosmetic unlock gates. Nothing in this list may leak into `"pvp"`.

**Exit criteria.** Yen is earned in PvP and spent in the shop; one PvE mission loop (accept → fight NPCs → reward) works end to end; a spec proves a level-20 and a level-1 player deal identical damage to each other.

---

## Phase G — Polish and launch (weeks 25–28)

**Tasks**
1. Emotes (animation + `EmoteController`), settings UI (rebinding via existing `SetControlBinding`, camera sensitivity, FOV via `CameraController` setters and the dormant `Settings.Camera` path).
2. Mobile pass: HUD layout at phone aspect ratios, `TouchControlsController` buttons for all seven actions + G, lock-on assist.
3. Anticheat enforcement: switch `MovementValidationMode` to `"enforce"` on a test server with telemetry (`AuditService` → external sink); measure corrections per player-hour; tune thresholds until legitimate players see zero corrections in a week of testing; then enable in production.
4. Soak tests: 20-player servers for hours with bots; watch `GetDiagnostics()` surfaces for leaks (`Scheduler`, `TimerService`, `TagService`, `CollisionService`, `DataService`).
5. Private servers, analytics events, a public test server, and a feedback channel.

**Exit criteria.** Public test server live; anticheat false-positive rate measured and under target; no leak trends in diagnostics over a 24-hour soak.

---

## Ongoing

- One new character every two to three weeks: author the kit with `MoveBuilder` in a day, spend the rest on animation, VFX, and balance.
- Balance patches from telemetry (damage dealt/taken per character, win rates, awakening frequency).
- Docs: `docs/systems/*.md` updated in the same PR as the code they describe; `INVARIANTS.md` stays one page.

---

## Risks and mitigations

| Risk | Impact | Mitigation |
|---|---|---|
| Animation supply | Blocks every phase from A onward | Contract an animator in Phase A week 2; keep a placeholder set so timing work never waits on art |
| Hit-latency decision deferred | Combat feels wrong at parity; retrofitting is expensive | Hard deadline: decide by Phase C week 9 with measurements |
| RPG power leaking into PvP | Grind beats skill; JJS players leave | `PvPStatScaling=false` from Phase 0; one spec asserts identity; `DamageService` picks context by combatant kinds |
| Hardening loop resumes | Timeline doubles | Freeze rule in `AGENTS.md`; CI as the only gate; every task names a player-visible outcome |
| Solo bandwidth | Burnout, scope creep | Cut Phase F scope before cutting Phase A–C quality; ship four characters, not twenty-seven |
| Server perf at 20 players | Stutter, rubber-banding | Phase D perf pass with bots before Phase E content lands |
