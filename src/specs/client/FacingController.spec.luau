--# selene: allow(undefined_variable)
--!strict

local Players = game:GetService("Players")
local Loader = require(game.ReplicatedStorage.Shared.Framework.Loader)

return function()
	local CameraController = Loader.GetService("CameraController") :: any
	local StateController = Loader.GetService("StateController") :: any

	local function waitForCharacter(timeout: number): Model?
		local player = Players.LocalPlayer
		local start = os.clock()
		while os.clock() - start < timeout do
			if player and player.Character and player.Character:FindFirstChild("HumanoidRootPart") then
				return player.Character
			end
			task.wait()
		end
		return nil
	end

	describe("FacingController (play mode)", function()
		it("requests camera-relative facing while the local character is Blocking", function()
			local character = waitForCharacter(8)
			expect(character).to.never.equal(nil)

			-- Anchor so physics cannot move or respawn the character mid-test.
			local root = (character :: Model):FindFirstChild("HumanoidRootPart") :: BasePart
			local wasAnchored = root.Anchored
			root.Anchored = true

			-- Wait for the replicated action state to settle at Idle so a
			-- pending server transition cannot overwrite the local write.
			local start = os.clock()
			while os.clock() - start < 3 do
				if StateController:GetActionState() == "Idle" then
					break
				end
				task.wait()
			end
			task.wait(0.2)

			-- Client-side attribute writes are local; FacingController reacts to
			-- the LocalStateChanged signal regardless of who wrote the attribute.
			local model = character :: Model
			model:SetAttribute("ActionState", "Blocking")
			task.wait(0.1)
			expect(CameraController:IsCameraRelativeFacingRequested()).to.equal(true)
			model:SetAttribute("ActionState", "Idle")
			task.wait(0.1)
			expect(CameraController:IsCameraRelativeFacingRequested()).to.equal(false)

			root.Anchored = wasAnchored
		end)
	end)
end
