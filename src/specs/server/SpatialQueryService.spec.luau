--# selene: allow(undefined_variable)
--!strict

local Loader = require(game.ReplicatedStorage.Shared.Framework.Loader)

return function()
	local SpatialQueryService = Loader.GetService("SpatialQueryService") :: any

	describe("SpatialQueryService", function()
		local container: Model

		beforeEach(function()
			container = Instance.new("Model")
			container.Name = "SpatialQueryTestContainer"
			container.Parent = game:GetService("Workspace")
		end)

		afterEach(function()
			if container then
				container:Destroy()
				container = nil :: any
			end
		end)

		local function makePart(position: Vector3, size: Vector3, name: string?): Part
			local part = Instance.new("Part")
			part.Name = name or "TestPart"
			part.Size = size
			part.Position = position
			part.Anchored = true
			part.CanCollide = false
			part.Parent = container
			return part
		end

		it("Box returns only parts inside the oriented box", function()
			local inside = makePart(Vector3.new(0, 0, 0), Vector3.new(1, 1, 1), "Inside")
			local outside = makePart(Vector3.new(10, 0, 0), Vector3.new(1, 1, 1), "Outside")

			local cframe = CFrame.new(0, 0, 0)
			local size = Vector3.new(4, 4, 4)
			local result = SpatialQueryService:Box(cframe, size, nil)

			local foundInside = false
			local foundOutside = false
			for _, part in ipairs(result) do
				if part == inside then
					foundInside = true
				elseif part == outside then
					foundOutside = true
				end
			end

			expect(foundInside).to.equal(true)
			expect(foundOutside).to.equal(false)
		end)

		it("Radius returns only parts within the sphere", function()
			local inside = makePart(Vector3.new(2, 0, 0), Vector3.new(1, 1, 1), "Inside")
			local outside = makePart(Vector3.new(12, 0, 0), Vector3.new(1, 1, 1), "Outside")

			local result = SpatialQueryService:Radius(Vector3.new(0, 0, 0), 5, nil)

			local foundInside = false
			local foundOutside = false
			for _, part in ipairs(result) do
				if part == inside then
					foundInside = true
				elseif part == outside then
					foundOutside = true
				end
			end

			expect(foundInside).to.equal(true)
			expect(foundOutside).to.equal(false)
		end)

		it("Raycast returns the first part along the ray", function()
			local target = makePart(Vector3.new(0, 0, -5), Vector3.new(2, 2, 2), "Target")
			makePart(Vector3.new(0, 0, -12), Vector3.new(2, 2, 2), "Behind")

			local result =
				SpatialQueryService:Raycast(Vector3.new(0, 0, 0), Vector3.new(0, 0, -20), { include = { container } })

			expect(result).to.be.ok()
			expect(result and result.Instance).to.equal(target)
		end)

		it("Cylinder rejects a corner candidate from the broad-phase box", function()
			local inside = makePart(Vector3.new(0, 0, 0), Vector3.new(1, 1, 1), "Inside")
			local corner = makePart(Vector3.new(2, 0, 2), Vector3.new(1, 1, 1), "Corner")

			local cframe = CFrame.new(0, 0, 0)
			local result = SpatialQueryService:Cylinder(cframe, 2, 10, nil)

			local foundInside = false
			local foundCorner = false
			for _, part in ipairs(result) do
				if part == inside then
					foundInside = true
				elseif part == corner then
					foundCorner = true
				end
			end

			expect(foundInside).to.equal(true)
			expect(foundCorner).to.equal(false)
		end)

		it("Cylinder includes a large part whose centre is outside the cylinder", function()
			-- 4x4x4 part centered at (3,0,0).  Its corner at (1,0,1) is inside a
			-- radius-2 cylinder at the origin, even though its centre is not.
			local large = makePart(Vector3.new(3, 0, 0), Vector3.new(4, 4, 4), "Large")

			local cframe = CFrame.new(0, 0, 0)
			local result = SpatialQueryService:Cylinder(cframe, 2, 10, nil)

			local foundLarge = false
			for _, part in ipairs(result) do
				if part == large then
					foundLarge = true
					break
				end
			end

			expect(foundLarge).to.equal(true)
		end)

		it("Cylinder applies maxParts to the final result, not the broad phase", function()
			makePart(Vector3.new(0, 0, 0), Vector3.new(1, 1, 1), "A")
			makePart(Vector3.new(0, 0, 0.5), Vector3.new(1, 1, 1), "B")
			makePart(Vector3.new(0, 0, -0.5), Vector3.new(1, 1, 1), "C")

			local cframe = CFrame.new(0, 0, 0)
			local result = SpatialQueryService:Cylinder(cframe, 2, 10, { maxParts = 2 })

			expect(#result).to.equal(2)
		end)

		it("SweepBox catches a part the final frame would miss", function()
			local inPath = makePart(Vector3.new(0, 0, 0), Vector3.new(1, 1, 1), "InPath")

			local fromCFrame = CFrame.new(0, 0, 0)
			local toCFrame = CFrame.new(10, 0, 0)
			local size = Vector3.new(2, 2, 2)

			local final = SpatialQueryService:Box(toCFrame, size, nil)
			local swept = SpatialQueryService:SweepBox(fromCFrame, toCFrame, size, nil)

			local foundInFinal = false
			for _, part in ipairs(final) do
				if part == inPath then
					foundInFinal = true
					break
				end
			end

			local foundInSwept = false
			for _, part in ipairs(swept) do
				if part == inPath then
					foundInSwept = true
					break
				end
			end

			expect(foundInFinal).to.equal(false)
			expect(foundInSwept).to.equal(true)
		end)

		it("exclude filter removes the attacker model", function()
			local attacker = Instance.new("Model")
			attacker.Name = "Attacker"
			attacker.Parent = container

			local selfPart = makePart(Vector3.new(0, 0, 0), Vector3.new(2, 2, 2), "SelfPart")
			selfPart.Parent = attacker

			local other = makePart(Vector3.new(0, 0, 0), Vector3.new(1, 1, 1), "Other")

			local result = SpatialQueryService:Box(CFrame.new(0, 0, 0), Vector3.new(4, 4, 4), {
				exclude = { attacker },
			})

			local foundSelf = false
			local foundOther = false
			for _, part in ipairs(result) do
				if part == selfPart then
					foundSelf = true
				elseif part == other then
					foundOther = true
				end
			end

			expect(foundSelf).to.equal(false)
			expect(foundOther).to.equal(true)
		end)

		it("rejects a filter with both include and exclude", function()
			local ok = pcall(function()
				SpatialQueryService:Box(CFrame.new(0, 0, 0), Vector3.new(4, 4, 4), {
					include = { container },
					exclude = { container },
				})
			end)
			expect(ok).to.equal(false)
		end)

		it("SweepBox detects an intermediate part on a pure rotation sweep", function()
			local target = makePart(Vector3.new(3.5, 0, 3.5), Vector3.new(1, 1, 1), "RotTarget")

			local fromCFrame = CFrame.new(0, 0, 0)
			local toCFrame = fromCFrame * CFrame.Angles(0, -math.pi / 2, 0)
			local size = Vector3.new(10, 1, 1)

			local final = SpatialQueryService:Box(toCFrame, size, { include = { container } })
			local swept = SpatialQueryService:SweepBox(fromCFrame, toCFrame, size, { include = { container } })

			local foundInFinal = false
			for _, part in ipairs(final) do
				if part == target then
					foundInFinal = true
					break
				end
			end
			expect(foundInFinal).to.equal(false)

			local foundInSwept = false
			for _, part in ipairs(swept) do
				if part == target then
					foundInSwept = true
					break
				end
			end
			expect(foundInSwept).to.equal(true)
		end)

		it("SweepBox still catches a distant mid-path part with the sample cap", function()
			local target = makePart(Vector3.new(50, 0, 0), Vector3.new(1, 1, 1), "FarTarget")

			local fromCFrame = CFrame.new(0, 0, 0)
			local toCFrame = CFrame.new(100, 0, 0)
			local size = Vector3.new(4, 4, 4)

			local final = SpatialQueryService:Box(toCFrame, size, { include = { container } })
			local swept = SpatialQueryService:SweepBox(fromCFrame, toCFrame, size, { include = { container } })

			local foundInFinal = false
			for _, part in ipairs(final) do
				if part == target then
					foundInFinal = true
					break
				end
			end
			expect(foundInFinal).to.equal(false)

			local foundInSwept = false
			for _, part in ipairs(swept) do
				if part == target then
					foundInSwept = true
					break
				end
			end
			expect(foundInSwept).to.equal(true)
		end)

		it("maxParts = 0 is unlimited for all query shapes", function()
			makePart(Vector3.new(0, 0, 0), Vector3.new(1, 1, 1), "A")
			makePart(Vector3.new(0.5, 0, 0), Vector3.new(1, 1, 1), "B")
			makePart(Vector3.new(-0.5, 0, 0), Vector3.new(1, 1, 1), "C")

			local box = SpatialQueryService:Box(CFrame.new(0, 0, 0), Vector3.new(4, 4, 4), {
				maxParts = 0,
				include = { container },
			})
			expect(#box >= 3).to.equal(true)

			local radius = SpatialQueryService:Radius(Vector3.new(0, 0, 0), 5, {
				maxParts = 0,
				include = { container },
			})
			expect(#radius >= 3).to.equal(true)

			local cylinder = SpatialQueryService:Cylinder(CFrame.new(0, 0, 0), 5, 10, {
				maxParts = 0,
				include = { container },
			})
			expect(#cylinder >= 3).to.equal(true)

			local swept =
				SpatialQueryService:SweepBox(CFrame.new(-2, 0, 0), CFrame.new(2, 0, 0), Vector3.new(4, 4, 4), {
					maxParts = 0,
					include = { container },
				})
			expect(#swept >= 3).to.equal(true)
		end)

		it("SweepBox respects a positive maxParts cap", function()
			for i = 1, 10 do
				makePart(Vector3.new(i - 5.5, 0, 0), Vector3.new(1, 1, 1), "P" .. i)
			end

			local fromCFrame = CFrame.new(-10, 0, 0)
			local toCFrame = CFrame.new(10, 0, 0)
			local size = Vector3.new(4, 4, 4)

			local result = SpatialQueryService:SweepBox(fromCFrame, toCFrame, size, {
				maxParts = 3,
				include = { container },
			})
			expect(#result > 0).to.equal(true)
			expect(#result <= 3).to.equal(true)
		end)

		it("SweepBox stops once maxParts is reached", function()
			for i = 1, 20 do
				makePart(Vector3.new(0, 0, i - 10), Vector3.new(1, 1, 1), "Row" .. i)
			end

			local fromCFrame = CFrame.new(0, 0, -15)
			local toCFrame = CFrame.new(0, 0, 15)
			local size = Vector3.new(4, 4, 4)

			local result = SpatialQueryService:SweepBox(fromCFrame, toCFrame, size, {
				maxParts = 5,
				include = { container },
			})
			expect(#result).to.equal(5)
		end)

		it("SweepBox catches a part on a very long sweep", function()
			local target = makePart(Vector3.new(0, 0, 250), Vector3.new(1, 1, 1), "FarTarget")

			local fromCFrame = CFrame.new(0, 0, 0)
			local toCFrame = CFrame.new(0, 0, 500)
			local size = Vector3.new(4, 4, 4)

			local swept = SpatialQueryService:SweepBox(fromCFrame, toCFrame, size, { include = { container } })

			local found = false
			for _, part in ipairs(swept) do
				if part == target then
					found = true
					break
				end
			end
			expect(found).to.equal(true)
		end)

		it("SweepBox handles translation and rotation together", function()
			local target = makePart(Vector3.new(3.5, 0, 3.5), Vector3.new(1, 1, 1), "RotTransTarget")

			local fromCFrame = CFrame.new(0, 0, 0)
			local toCFrame = fromCFrame * CFrame.new(10, 0, 0) * CFrame.Angles(0, math.pi / 2, 0)
			local size = Vector3.new(10, 1, 1)

			local result = SpatialQueryService:SweepBox(fromCFrame, toCFrame, size, { include = { container } })

			local found = false
			for _, part in ipairs(result) do
				if part == target then
					found = true
					break
				end
			end
			expect(found).to.equal(true)
		end)

		it("Cylinder handles a rotated candidate", function()
			local rotated = makePart(Vector3.new(2, 0, 0), Vector3.new(4, 4, 4), "Rotated")
			rotated.CFrame = CFrame.new(2, 0, 0) * CFrame.Angles(0, math.rad(45), 0)

			local cframe = CFrame.new(0, 0, 0)
			local result = SpatialQueryService:Cylinder(cframe, 3, 10, { include = { container } })

			local found = false
			for _, part in ipairs(result) do
				if part == rotated then
					found = true
					break
				end
			end
			expect(found).to.equal(true)
		end)

		it("SweepBox interpolates include-path rotation in the correct local frame", function()
			-- fromCFrame rotated 90° about Y: the box's long axis lies along
			-- world -Z. The sweep ends after a 90° rotation about the box's
			-- LOCAL Z, so the correct midpoint tilts the long axis up through
			-- the YZ plane. The old bug composed the relative rotation in world
			-- order (RotZ_world * fromRot), which keeps the long axis flat along
			-- -Z and can never reach the target's height.
			local target = makePart(Vector3.new(0, 2.6, -2.6), Vector3.new(1, 1, 1), "TiltTarget")

			local fromCFrame = CFrame.new(0, 0, 0) * CFrame.Angles(0, math.pi / 2, 0)
			local toCFrame = fromCFrame * CFrame.Angles(0, 0, math.pi / 2)
			local size = Vector3.new(8, 1, 1)

			-- Neither endpoint covers the target: start keeps the box flat
			-- (Y reach ±0.5), end points it along +Y but only ±0.5 in Z.
			local initial = SpatialQueryService:Box(fromCFrame, size, { include = { container } })
			local final = SpatialQueryService:Box(toCFrame, size, { include = { container } })
			for _, part in ipairs(initial) do
				expect(part == target).to.equal(false)
			end
			for _, part in ipairs(final) do
				expect(part == target).to.equal(false)
			end

			local swept = SpatialQueryService:SweepBox(fromCFrame, toCFrame, size, { include = { container } })
			local found = false
			for _, part in ipairs(swept) do
				if part == target then
					found = true
					break
				end
			end
			expect(found).to.equal(true)
		end)

		it("include and exclude filters cover the same swept geometry", function()
			local target = makePart(Vector3.new(0, 2.6, -2.6), Vector3.new(1, 1, 1), "EqTarget")

			local fromCFrame = CFrame.new(0, 0, 0) * CFrame.Angles(0, math.pi / 2, 0)
			local toCFrame = fromCFrame * CFrame.Angles(0, 0, math.pi / 2)
			local size = Vector3.new(8, 1, 1)

			local included = SpatialQueryService:SweepBox(fromCFrame, toCFrame, size, { include = { container } })
			local excluded = SpatialQueryService:SweepBox(fromCFrame, toCFrame, size, { exclude = {} })

			local function has(list: { BasePart }, wanted: BasePart): boolean
				for _, part in ipairs(list) do
					if part == wanted then
						return true
					end
				end
				return false
			end

			expect(has(included, target)).to.equal(true)
			expect(has(excluded, target)).to.equal(true)
		end)

		it("a stationary SweepBox still returns the initial overlap", function()
			local target = makePart(Vector3.new(0, 0, 0), Vector3.new(1, 1, 1), "StillTarget")

			local parts, truncated = SpatialQueryService:SweepBox(
				CFrame.new(0, 0, 0),
				CFrame.new(0, 0, 0),
				Vector3.new(4, 4, 4),
				{ include = { container } }
			)

			local found = false
			for _, part in ipairs(parts) do
				if part == target then
					found = true
					break
				end
			end
			expect(found).to.equal(true)
			expect(truncated).to.equal(false)
		end)

		it("SweepBox reports truncation when maxParts caps the result", function()
			for i = 1, 10 do
				makePart(Vector3.new(i - 5.5, 0, 0), Vector3.new(1, 1, 1), "P" .. i)
			end

			local fromCFrame = CFrame.new(-10, 0, 0)
			local toCFrame = CFrame.new(10, 0, 0)
			local size = Vector3.new(4, 4, 4)

			local capped, truncated = SpatialQueryService:SweepBox(fromCFrame, toCFrame, size, {
				maxParts = 2,
				include = { container },
			})
			expect(#capped).to.equal(2)
			expect(truncated).to.equal(true)

			local _, notTruncated = SpatialQueryService:SweepBox(fromCFrame, toCFrame, size, {
				include = { container },
			})
			expect(notTruncated).to.equal(false)
		end)

		it("rejects filters with include and exclude for all query shapes", function()
			local badFilter = { include = { container }, exclude = { container } }
			expect(pcall(function()
				SpatialQueryService:Box(CFrame.new(0, 0, 0), Vector3.new(4, 4, 4), badFilter)
			end)).to.equal(false)
			expect(pcall(function()
				SpatialQueryService:Radius(Vector3.new(0, 0, 0), 5, badFilter)
			end)).to.equal(false)
			expect(pcall(function()
				SpatialQueryService:Cylinder(CFrame.new(0, 0, 0), 2, 10, badFilter)
			end)).to.equal(false)
			expect(pcall(function()
				SpatialQueryService:SweepBox(CFrame.new(0, 0, 0), CFrame.new(1, 0, 0), Vector3.new(1, 1, 1), badFilter)
			end)).to.equal(false)
		end)
	end)
end
