--# selene: allow(undefined_variable)
--!strict

local CollisionDefs = require(game.ReplicatedStorage.Shared.Physics.CollisionDefs)

return function()
	describe("CollisionDefs", function()
		it("has unique group names", function()
			local seen: { [string]: boolean } = {}
			for _, name in ipairs(CollisionDefs.GROUPS) do
				expect(seen[name]).to.equal(nil)
				seen[name] = true
			end
		end)

		it("recognizes only defined groups", function()
			for _, name in ipairs(CollisionDefs.GROUPS) do
				expect(CollisionDefs.IsGroup(name)).to.equal(true)
			end
			expect(CollisionDefs.IsGroup("NotAGroup")).to.equal(false)
		end)

		it("maps combatant kinds to the correct groups", function()
			expect(CollisionDefs.GetGroupForCombatant("player")).to.equal("PlayerCharacter")
			expect(CollisionDefs.GetGroupForCombatant("npc")).to.equal("NPCCharacter")
			expect(CollisionDefs.GetGroupForCombatant("summon")).to.equal("NPCCharacter")
			expect(CollisionDefs.GetGroupForCombatant("dummy")).to.equal("NPCCharacter")
			expect(CollisionDefs.GetGroupForCombatant("unknown")).to.equal("Default")
		end)

		it("defines a matrix value for every ordered pair", function()
			for _, a in ipairs(CollisionDefs.GROUPS) do
				for _, b in ipairs(CollisionDefs.GROUPS) do
					expect(typeof(CollisionDefs.DEFAULT_MATRIX[a][b])).to.equal("boolean")
				end
			end
		end)

		it("has a symmetric matrix", function()
			for _, a in ipairs(CollisionDefs.GROUPS) do
				for _, b in ipairs(CollisionDefs.GROUPS) do
					expect(CollisionDefs.DEFAULT_MATRIX[a][b]).to.equal(CollisionDefs.DEFAULT_MATRIX[b][a])
				end
			end
		end)

		it("does not collide player with player", function()
			expect(CollisionDefs.DEFAULT_MATRIX.PlayerCharacter.PlayerCharacter).to.equal(false)
		end)

		it("collides players with NPCs", function()
			expect(CollisionDefs.DEFAULT_MATRIX.PlayerCharacter.NPCCharacter).to.equal(true)
		end)

		it("does not collide NPC with NPC", function()
			expect(CollisionDefs.DEFAULT_MATRIX.NPCCharacter.NPCCharacter).to.equal(false)
		end)

		it("collides players and NPCs with world geometry", function()
			expect(CollisionDefs.DEFAULT_MATRIX.PlayerCharacter.WorldGeometry).to.equal(true)
			expect(CollisionDefs.DEFAULT_MATRIX.NPCCharacter.WorldGeometry).to.equal(true)
		end)

		it("does not collide hitboxes with anything", function()
			for _, name in ipairs(CollisionDefs.GROUPS) do
				expect(CollisionDefs.DEFAULT_MATRIX.Hitbox[name]).to.equal(false)
				expect(CollisionDefs.DEFAULT_MATRIX[name].Hitbox).to.equal(false)
			end
		end)

		it("does not collide no-collision group with anything", function()
			for _, name in ipairs(CollisionDefs.GROUPS) do
				expect(CollisionDefs.DEFAULT_MATRIX.NoCollision[name]).to.equal(false)
				expect(CollisionDefs.DEFAULT_MATRIX[name].NoCollision).to.equal(false)
			end
		end)

		it("exports frozen data tables", function()
			expect(table.isfrozen(CollisionDefs.GROUPS)).to.equal(true)
			expect(table.isfrozen(CollisionDefs.DEFAULT_MATRIX)).to.equal(true)
			expect(table.isfrozen(CollisionDefs.COMBATANT_GROUPS)).to.equal(true)
			expect(table.isfrozen(CollisionDefs)).to.equal(true)
		end)
	end)
end
