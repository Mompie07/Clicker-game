--!strict

local Loader = require(game.ReplicatedStorage.Shared.Framework.Loader)

Loader.LoadChildren(script:WaitForChild("Services") :: Instance)
Loader.Start()

-- "Started" means OnInit ran and OnStart was launched; gameplay readiness is
-- separate — query Loader.IsCriticalReady()/HasCriticalFailure(). A failed
-- critical service never reaches Ready, and PlayerService kicks joiners
-- instead of admitting them into a half-initialized world.
script:SetAttribute("ServerLoaderStarted", true)
print("[Server] started")
