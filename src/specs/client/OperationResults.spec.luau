--# selene: allow(undefined_variable)
--!strict

--	Live round-trip specs for the operation-result protocol: a request the
--	server denies must surface as an explicit rejected verdict on Resolved —
--	"request sent" is never reported as "server accepted". Also covers the
--	sender-controller receipt contract and the bounded resync behavior.

local Loader = require(game.ReplicatedStorage.Shared.Framework.Loader)

local OperationController = Loader.GetService("OperationController") :: any
local SettingsController = Loader.GetService("SettingsController") :: any
local StatController = Loader.GetService("StatController") :: any
local DataController = Loader.GetService("DataController") :: any

return function()
	local resolved: { { opId: number, op: string, accepted: boolean, reason: string? } } = {}
	local resolvedConn: any = nil

	local function waitForVerdict(opId: number, timeout: number): any
		local deadline = os.clock() + timeout
		while os.clock() < deadline do
			for _, r in ipairs(resolved) do
				if r.opId == opId then
					return r
				end
			end
			task.wait(0.05)
		end
		return nil
	end

	beforeEach(function()
		resolved = {}
		resolvedConn = OperationController.Resolved:Connect(
			function(opId: number, op: string, accepted: boolean, reason: string?)
				table.insert(resolved, { opId = opId, op = op, accepted = accepted, reason = reason })
			end
		)
	end)

	afterEach(function()
		if resolvedConn then
			resolvedConn:Disconnect()
			resolvedConn = nil
		end
	end)

	describe("server denials arrive as rejections", function()
		it("rejects an unknown stat through the full wire path", function()
			local opId = OperationController:Send("AllocateStatPoint", "NoSuchStat")
			expect(opId).to.be.ok()

			local verdict = waitForVerdict(opId :: number, 5)
			expect(verdict).to.be.ok()
			expect(verdict.op).to.equal("AllocateStatPoint")
			expect(verdict.accepted).to.equal(false)
			expect(verdict.reason).to.equal("unknownStat")
		end)

		it("rejects an unknown item and camera key through the full wire path", function()
			local itemOp = OperationController:Send("UseItem", "NoSuchItem")
			local cameraOp = OperationController:Send("SetCameraSetting", "NoSuchKey", true)
			expect(itemOp).to.be.ok()
			expect(cameraOp).to.be.ok()

			local itemVerdict = waitForVerdict(itemOp :: number, 5)
			expect(itemVerdict.accepted).to.equal(false)
			expect(itemVerdict.reason).to.equal("unknownItem")

			local cameraVerdict = waitForVerdict(cameraOp :: number, 5)
			expect(cameraVerdict.accepted).to.equal(false)
			expect(cameraVerdict.op).to.equal("SetCameraSetting")
		end)

		it("routes accepted verdicts through the controller's typed signal", function()
			local settings = DataController:Get("Settings")
			expect(settings).to.be.ok()
			local camera = settings.Camera
			local current = camera and camera.ShiftLockEnabled
			expect(typeof(current)).to.equal("boolean")

			local fired: { any } = {}
			local conn = SettingsController.CameraResolved:Connect(
				function(opId: number, accepted: boolean, reason: string?)
					table.insert(fired, { opId = opId, accepted = accepted, reason = reason })
				end
			)

			local status, opId = SettingsController:SetCameraSetting("ShiftLockEnabled", not current)
			expect(status).to.equal("sent")

			local deadline = os.clock() + 5
			local verdict: any = nil
			while os.clock() < deadline do
				for _, r in ipairs(fired) do
					if r.opId == opId then
						verdict = r
					end
				end
				if verdict then
					break
				end
				task.wait(0.05)
			end
			conn:Disconnect()

			expect(verdict).to.be.ok()
			expect(verdict.accepted).to.equal(true)
			expect(verdict.reason).to.equal(nil)

			-- Restore the original value (accepted verdict, no assertion needed).
			SettingsController:SetCameraSetting("ShiftLockEnabled", current)
			task.wait(0.2)
		end)
	end)

	describe("receipt contract on sender controllers", function()
		it("returns an explicit noop for an already-current value", function()
			local current = SettingsController:GetCameraSetting("ShiftLockEnabled")
			expect(typeof(current)).to.equal("boolean")

			local pendingBefore = OperationController:PendingCount()
			local status, opId, reason = SettingsController:SetCameraSetting("ShiftLockEnabled", current)
			expect(status).to.equal("noop")
			expect(opId).to.equal(nil)
			expect(reason).to.equal("unchanged")
			expect(OperationController:PendingCount()).to.equal(pendingBefore)
		end)

		it("denies locally invalid requests without sending", function()
			local pendingBefore = OperationController:PendingCount()

			local status, opId, reason = StatController:AllocatePoint("NoSuchStat")
			expect(status).to.equal("denied")
			expect(opId).to.equal(nil)
			expect(reason).to.equal("unknownStat")

			local badStatus, _, badReason = SettingsController:SetCameraSetting("NoSuchKey", true)
			expect(badStatus).to.equal("denied")
			expect(badReason).to.equal("unknownKey")

			expect(OperationController:PendingCount()).to.equal(pendingBefore)
		end)
	end)
end
