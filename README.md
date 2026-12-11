# JJK RPG

A foundational Roblox RPG built with [Rojo](https://github.com/rojo-rbx/rojo) and [Rokit](https://github.com/rojo-rbx/rokit).

Project rules and architecture:

- `docs/ARCHITECTURE.md` — the authoritative architecture (source of truth)
- `AGENTS.md` — the invariants all code changes must follow
- `docs/REVIEW.md` — architecture review, ratings, critique, and prioritized fixes
- `docs/ROADMAP.md` — phased plan to Jujutsu Shenanigans parity inside the RPG

## Setup

1. Install Rokit from <https://github.com/rojo-rbx/rokit> and run `rokit install` in this directory.
2. Install packages:
   ```
   wally install
   ```
3. Build the place for Studio:
   ```
   rojo build -o build.rbxl
   ```
   Or run live sync with:
   ```
   rojo serve
   ```
   and connect the Rojo Studio plugin.

## Verification

Format and lint:

```
stylua src
selene src
```

Unit tests (TestEZ) run **only on explicit request** in Studio Play — ordinary Play behaves like normal gameplay and never runs specs or mutes input. Use the `/test [all|shared|server|client]` chat command; requests are queued and suites run serialized (shared → server → client). A second `/test` while a run is active queues behind it.

## Manual Studio checks

Join a Studio Play session and use the server/Studio debug chat commands (Studio only):

- `/state <Idle|Attacking|Blocking|Dodging|Casting|UsingAbility>`
- `/stun <seconds>`
- `/slow <multiplier> <seconds>`
- `/root <seconds>`
- `/unstatus` — removes all debug-sourced statuses
- `/addyen <n>`
- `/data <section>` — prints the current value
- `/statuses` — prints current action state and active statuses
- `/test [all|shared|server|client]` — queues a test run (default `all`); per-suite pass/fail counts print when each suite finishes

For scripted ad-hoc test runs (e.g. from the Studio command bar), use the runners instead of calling `TestEZ.run` directly:

Server:
```luau
local Loader = require(game.ReplicatedStorage.Shared.Framework.Loader)
local TestService = Loader.GetService("TestService")
local results = TestService:RunAllTests() -- blocks until the queued run finishes; never call inside a spec
print(results.server.successCount, results.server.failureCount, results.server.skippedCount)
```

Client (in a LocalScript / client command). Ad-hoc client runs are not server-armed, so specs relying on `CombatInputReset` (e.g. CombatDispatch) must be run via `/test` instead:
```luau
local Loader = require(game.ReplicatedStorage.Shared.Framework.Loader)
local TestController = Loader.GetService("TestController")
local results = TestController:RunClientTests()
print(results.successCount, results.failureCount, results.skippedCount)
```

## Notes

- `wally.lock` is committed — `wally install` is reproducible. `luau-lsp` is pinned via `rokit.toml`; `.luaurc` sets strict mode + TestEZ globals, and Roblox types come from the vendored `types/globalTypes.d.luau`. Full check:
  ```
  rojo sourcemap --include-non-scripts -o sourcemap.json
  luau-lsp analyze --platform=roblox --sourcemap=sourcemap.json --definitions=types/globalTypes.d.luau --ignore "**/Vendor/**" src
  ```
- Production builds exclude specs and dev packages: `rojo build --project production.project.json -o build-release.rbxl`. `default.project.json` (used by `rojo serve`) mounts `src/specs/` and `DevPackages/` for Studio testing.
