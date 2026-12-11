--!strict

export type Service = {
	Name: string,
	Dependencies: { string }?,
	LifecycleListeners: { string }?,
	-- Declared contract: a Critical service must reach Ready (OnStart returns
	-- or it calls Loader.MarkReady) before gameplay readiness is allowed; a
	-- Failed critical service blocks joins. Default false.
	Critical: boolean?,
	OnInit: ((self: Service) -> ())?,
	OnStart: ((self: Service) -> ())?,
}

export type Controller = {
	Name: string,
	Dependencies: { string }?,
	LifecycleListeners: { string }?,
	Critical: boolean?,
	OnInit: ((self: Controller) -> ())?,
	OnStart: ((self: Controller) -> ())?,
}

export type TestResult = {
	successCount: number,
	failureCount: number,
	skippedCount: number,
}

local PlayerDataSchema = require(script.Parent.Data.PlayerDataSchema)
export type PlayerData = PlayerDataSchema.PlayerData

return {}
