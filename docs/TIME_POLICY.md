# Time Scale Policy

`TimeService` provides a single gameplay time scale plus a real wall-clock source. All other services consume `TimeService.Heartbeat` and choose the appropriate clock for their work. `SetTimeScale` is a **dev/debug tool only** — slow-motion/pause is not a shipping feature, and code is not required to stay perfectly consistent under a nonzero non-unit scale (documented, not tested as production behavior).

## Clocks

- `TimeService:GetMonotonic()` / `TimeService.Heartbeat` `scaledDt` — **gameplay clock**. Advances at `TimeScale` relative to real time. Use this for anything that should pause or slow with the match.
- `TimeService:GetUnscaled()` / `TimeService.Heartbeat` `rawDt` / `os.clock()` — **real clock**. Use this for anything that times real physical motion or real-world intervals regardless of scale.

## Scaled-time mechanics (gameplay clock)

The following systems use the gameplay clock. When time is paused or slowed, these pause or slow with it:

- Status effect durations (`StateService`)
- Cooldowns (`CooldownService`, `TimerService`)
- Combat move phase timing (`ActionRunner` / `Scheduler`) and `ActionRunner.startTime`
- Hitbox active windows (`HitboxService`)
- Resource regeneration and replication flush (`ResourceService`)
- Combat input timing (`CombatInputService`): `receivedAt` stamps, input buffer expiry, charge/hold/combo windows, M1 chain points
- Respawn delay (`CharacterService`)
- Ragdoll session durations (`RagdollService`)
- General delayed work (`Scheduler`)

## Unscaled / real-time mechanics (real clock)

The following systems use the real clock because they time **real physical motion** or real-world intervals — physics, velocity constraints, and client prediction advance in real time regardless of `TimeScale`:

- Dash session timing and displacement bounds (`DashService`) — a dash drives a real `LinearVelocity`; validating it on the scaled clock would produce false violations whenever `TimeScale ~= 1`.
- Impulse/knockback effect lifetimes (`MovementService`) — the applied velocity is real; the effect must expire on the real clock.
- Movement anti-cheat / plausibility validation (`MovementValidationService`) — real-time to avoid slow-motion bypasses; exemption windows are authored durations interpreted in real seconds.
- Net rate limiting (`Net`), input debouncing, and reconciliation timeouts.
- Playtime accounting (`PlayerService` persistPlaytime).
- Every client clock: dash prediction (`DashController`), input timing (`CombatInputController`), camera (`CameraController`) — client prediction is always real-time.

## Network timestamps

- The server stamps each combat input with `receivedAt` on **its own** gameplay clock at handle time. Client `os.clock` values **never cross the wire** and are never compared against server clocks.
- If a future feature genuinely needs a shared wall-clock (e.g., synced countdown), use `workspace:GetServerTimeNow()` echoed to clients — never client-supplied timestamps.

## Scheduler queue semantics

`Scheduler` (server) is the single gameplay-clock task queue. It wraps the pure, clock-injected `shared/Framework/TaskQueue.luau` core and drains once per `TimeService.Heartbeat` (due times are `GetMonotonic()` values, so pauses/slow-mo shift every pending deadline uniformly).

- **Callbacks must not yield.** A callback that suspends is reported via `Log.Warn` ("task yielded"); its suspended coroutine is left for the engine (engine-managed yields still resume and finish it) while the drain continues. Yielding work — e.g. `Player:LoadCharacter()` in `CharacterService` respawn — must be dispatched off the queue via `task.spawn`.
- **Bounded drain.** At most `TaskQueue.DEFAULT_MAX_PER_DRAIN` (256) tasks run per drain; remaining due tasks run on the next drain. Tasks scheduled while a drain is running are deferred to the next drain — a zero-delay self-reschedule cannot monopolize one pass. `delay = 0` means "the next drain", never the current one.
- **Repeating tasks** fire at most once per drain. After a hitch, missed beats coalesce into a single fire and the next beat is the first scheduled beat after `now` — cadence is preserved, never replayed in a burst.
- **Generation-safe handles.** `Schedule`/`ScheduleRepeating` return an opaque `Handle`; `Cancel(handle)` unschedules only that exact instance. `Unschedule(id)` remains for "cancel whichever generation currently holds this id". An `ownerTrove` cleanup targets the instance it was registered for — cleaning a stale owner cannot cancel a newer task that reused the id. Completed, cancelled, and replaced tasks detach their cleanup registration from the owner immediately, so long-lived troves do not accumulate dead closures.
- **Diagnostics.** `Scheduler:GetDiagnostics()` returns a read-only snapshot (pending, deferred, repeating, ownerRefs, last-drain counts); `TimerService:GetDiagnostics()` and `TagService:GetDiagnostics()` expose owner/instance counts on the same terms. No API returns internal tables.

## Duration semantics per API

`0` means different things in different systems; each API states it explicitly rather than inheriting "0 == indefinite" silently:

| API | `nil` | `0` | positive | negative |
|-----|-------|-----|----------|----------|
| `StateService:ApplyStatusTo` `config.duration` | indefinite (explicit removal / teardown) | **error** | timed expiry (gameplay clock) | error |
| `TagService:Apply` `duration` | indefinite | **error** | timed expiry | error |
| `TimerService:Start` `duration` | — (required) | **error** | timed expiry | error |
| `CooldownService:Start` `duration` | — (required) | explicit **no-lockout**: clears the key, no `CooldownEnded` | timed lockout | error |
| `Scheduler:Schedule` `delay` | — (required) | next drain | scheduled delay | error |
| `Scheduler:ScheduleRepeating` `interval` | — (required) | **error** | repeat interval | error |
| `HitboxService:StartWindow` `context.duration` | profile `lifetime` | intentional no-op window (immediate cancel) | timed window | no-op |
| `ActionRunner` `phases.startup/active/recovery` | — | phase skipped synchronously (intentional) | timed phase | — |
| `RagdollRequest.duration` | — | clamped to `RagdollDefs.MinDuration` | clamped to defs bounds | clamped |

## Rules for new code

1. Never use `RunService.Heartbeat` directly for gameplay logic. The only valid direct `RunService.Heartbeat` consumer is `TimeService` itself (and vendored `ProfileStore.luau`, which must not be modified).
2. If a system's work should be affected by slow-motion/pause, use `scaledDt`/`GetMonotonic()`.
3. If a system times real physical motion or real-world intervals, use `rawDt`/`GetUnscaled()`/`os.clock()`.
4. **Never compare a raw `os.clock()` timestamp with a gameplay-clock timestamp.** A stored duration/phase-start must live on exactly one domain; pick it deliberately per the lists above.
5. `TimeService` exposes exactly two runtime clocks. There is no third domain (`GetCinematic` was removed as dead API).
6. Scheduled callbacks must be non-yielding; dispatch yielding engine work with `task.spawn` inside the callback instead.
