--# selene: allow(undefined_variable)
--!strict

local ActionDefs = require(game.ReplicatedStorage.Shared.Input.ActionDefs)
local ControlDefs = require(game.ReplicatedStorage.Shared.Input.ControlDefs)

return function()
	describe("ControlDefs", function()
		it("every action from ActionDefs has a default binding", function()
			for actionName, _ in pairs(ActionDefs.Actions) do
				local binding = ControlDefs.DEFAULTS[actionName]
				expect(binding).to.be.ok()
				expect(typeof(binding.kbm)).to.equal("string")
				expect(typeof(binding.pad)).to.equal("string")
				expect(typeof(binding.touch)).to.equal("string")
			end
		end)

		it("every default binding is in the corresponding device whitelist", function()
			for _, binding in pairs(ControlDefs.DEFAULTS) do
				expect(ControlDefs.IsAllowed("kbm", binding.kbm)).to.equal(true)
				expect(ControlDefs.IsAllowed("pad", binding.pad)).to.equal(true)
				expect(ControlDefs.IsAllowed("touch", binding.touch)).to.equal(true)
			end
		end)

		it("no two actions share the same key on the same device", function()
			local seen: { [string]: { [string]: true } } = { kbm = {}, pad = {}, touch = {} }
			for _, binding in pairs(ControlDefs.DEFAULTS) do
				expect(seen.kbm[binding.kbm]).to.equal(nil)
				expect(seen.pad[binding.pad]).to.equal(nil)
				expect(seen.touch[binding.touch]).to.equal(nil)
				seen.kbm[binding.kbm] = true
				seen.pad[binding.pad] = true
				seen.touch[binding.touch] = true
			end
		end)

		it("rejects unknown keys and invalid devices", function()
			expect(ControlDefs.IsAllowed("kbm", "NotAKey")).to.equal(false)
			expect(ControlDefs.IsAllowed("pad", "MouseButton1")).to.equal(false)
			expect(ControlDefs.IsAllowed("touch", "MouseButton1")).to.equal(false)
		end)

		it("rejects reserved movement and system keys", function()
			expect(ControlDefs.IsReserved("kbm", "W")).to.equal(true)
			expect(ControlDefs.IsReserved("kbm", "A")).to.equal(true)
			expect(ControlDefs.IsReserved("kbm", "S")).to.equal(true)
			expect(ControlDefs.IsReserved("kbm", "D")).to.equal(true)
			expect(ControlDefs.IsReserved("kbm", "Space")).to.equal(true)
			expect(ControlDefs.IsReserved("kbm", "Escape")).to.equal(true)
			expect(ControlDefs.IsReserved("kbm", "F9")).to.equal(true)
			expect(ControlDefs.IsReserved("kbm", "F11")).to.equal(true)
			expect(ControlDefs.IsReserved("kbm", "F12")).to.equal(true)
			expect(ControlDefs.IsReserved("pad", "ButtonA")).to.equal(false)

			expect(ControlDefs.IsAllowed("kbm", "W")).to.equal(false)
			expect(ControlDefs.IsAllowed("kbm", "Space")).to.equal(false)
			expect(ControlDefs.IsAllowed("kbm", "Escape")).to.equal(false)
			expect(ControlDefs.IsAllowed("kbm", "F9")).to.equal(false)
			expect(ControlDefs.IsAllowed("kbm", "F1")).to.equal(true)
			expect(ControlDefs.IsAllowed("kbm", "F10")).to.equal(true)
		end)

		it("reserves the shift-lock toggle keys", function()
			expect(ControlDefs.IsReserved("kbm", "LeftShift")).to.equal(true)
			expect(ControlDefs.IsReserved("kbm", "RightShift")).to.equal(true)
			expect(ControlDefs.IsAllowed("kbm", "LeftShift")).to.equal(false)
			expect(ControlDefs.IsAllowed("kbm", "RightShift")).to.equal(false)
		end)

		it("defaults Parry to F and Block to MouseButton2", function()
			expect(ControlDefs.DEFAULTS.Parry.kbm).to.equal("F")
			expect(ControlDefs.DEFAULTS.Block.kbm).to.equal("MouseButton2")
		end)

		it("DEFAULTS covers exactly the ActionDefs action set", function()
			for actionName in pairs(ActionDefs.Actions) do
				expect(ControlDefs.DEFAULTS[actionName]).to.be.ok()
			end
			for actionName in pairs(ControlDefs.DEFAULTS) do
				expect(ActionDefs.Actions[actionName]).to.be.ok()
			end
		end)

		it("OrderedAllowedKeys is sorted, allowed, and free of reserved keys", function()
			for _, device in ipairs(ControlDefs.Devices) do
				local keys = ControlDefs.OrderedAllowedKeys[device]
				expect(#keys > 0).to.equal(true)
				for i, key in ipairs(keys) do
					expect(ControlDefs.IsAllowed(device, key)).to.equal(true)
					if i > 1 then
						expect(keys[i - 1] < key).to.equal(true)
					end
				end
			end
		end)

		it("module is deep-frozen", function()
			expect(function()
				(ControlDefs :: any).DEFAULTS.LightAttack.kbm = "MouseButton2"
			end).to.throw()
		end)
	end)

	describe("SanitizeControls", function()
		it("returns a complete default layout for nil input, reporting each fill", function()
			local controls, issues = ControlDefs.SanitizeControls(nil)
			expect(#issues > 0).to.equal(true)
			for action, default in pairs(ControlDefs.DEFAULTS) do
				expect(controls[action].kbm).to.equal(default.kbm)
				expect(controls[action].pad).to.equal(default.pad)
				expect(controls[action].touch).to.equal(default.touch)
			end
		end)

		it("produces no issues for a complete valid layout", function()
			local _, issues = ControlDefs.SanitizeControls(ControlDefs.DEFAULTS)
			expect(#issues).to.equal(0)
		end)

		it("preserves valid custom bindings", function()
			local controls = ControlDefs.SanitizeControls({
				Dodge = { kbm = "T", pad = "ButtonY", touch = "CombatButton3" },
			})
			expect(controls.Dodge.kbm).to.equal("T")
			expect(controls.Dodge.pad).to.equal("ButtonY")
		end)

		it("repairs malformed entries and reports every substitution", function()
			local controls, issues = ControlDefs.SanitizeControls({
				Dodge = { kbm = "W", pad = "ButtonB", touch = "CombatButton3", xbox = "ButtonA" },
				Parry = "garbage",
				Bogus = { kbm = "Z", pad = "ButtonA", touch = "Tap" },
			})
			expect(#issues > 0).to.equal(true)
			-- Reserved/invalid key falls back to the action default.
			expect(controls.Dodge.kbm).to.equal(ControlDefs.DEFAULTS.Dodge.kbm)
			-- Extra fields are dropped; exactly the three device keys remain.
			expect((controls.Dodge :: any).xbox).to.equal(nil)
			-- Non-table binding becomes the default.
			expect(controls.Parry.kbm).to.equal(ControlDefs.DEFAULTS.Parry.kbm)
			-- Unknown actions are dropped.
			expect(controls.Bogus).to.equal(nil)
		end)

		it("never mutates its input", function()
			local raw: any = { Dodge = { kbm = "W" }, Bogus = { kbm = "Z" } }
			local controls = ControlDefs.SanitizeControls(raw)
			expect(raw.Dodge.kbm).to.equal("W")
			expect(raw.Dodge.pad).to.equal(nil)
			expect(raw.Bogus).to.be.ok()
			expect(controls.Dodge).never.to.equal(raw.Dodge)
		end)
	end)

	describe("BuildReverseMap", function()
		it("maps every default binding back to its action", function()
			local reverse, conflicts = ControlDefs.BuildReverseMap(ControlDefs.DEFAULTS)
			expect(#conflicts).to.equal(0)
			for action, binding in pairs(ControlDefs.DEFAULTS) do
				expect(reverse.kbm[binding.kbm]).to.equal(action)
				expect(reverse.pad[binding.pad]).to.equal(action)
				expect(reverse.touch[binding.touch]).to.equal(action)
			end
		end)

		it("resolves duplicate keys deterministically: alphabetically first wins", function()
			local controls = ControlDefs.SanitizeControls(ControlDefs.DEFAULTS)
			controls.Dodge.kbm = "Q"
			controls.Parry.kbm = "Q"
			local reverse, conflicts = ControlDefs.BuildReverseMap(controls)
			expect(reverse.kbm.Q).to.equal("Dodge")
			expect(#conflicts).to.equal(1)
			expect(conflicts[1].device).to.equal("kbm")
			expect(conflicts[1].kept).to.equal("Dodge")
			expect(conflicts[1].dropped).to.equal("Parry")
		end)

		it("skips malformed bindings and unknown device fields without erroring", function()
			local reverse = ControlDefs.BuildReverseMap({
				Dodge = { kbm = "Q", pad = "ButtonB", touch = "CombatButton3", xbox = "ButtonA" },
				Parry = "garbage",
			} :: any)
			expect(reverse.kbm.Q).to.equal("Dodge")
			expect((reverse :: any).xbox).to.equal(nil)
		end)
	end)
end
