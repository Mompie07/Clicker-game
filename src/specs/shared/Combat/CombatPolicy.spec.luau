--# selene: allow(undefined_variable)
--!strict

local CombatPolicy = require(game.ReplicatedStorage.Shared.Combat.CombatPolicy)
local CombatantModule = require(game.ReplicatedStorage.Shared.Combat.Combatant)

local function makeCombatant(id: string, kind: any, faction: string, owner: any?): CombatantModule.Combatant
	return {
		id = id,
		kind = kind,
		player = nil,
		model = nil,
		root = nil,
		humanoid = nil,
		faction = faction,
		owner = owner,
	} :: CombatantModule.Combatant
end

return function()
	describe("CombatPolicy.CanHarm", function()
		it("rejects self-damage", function()
			local a = makeCombatant("a", "player", "Player")
			local ok, reason = CombatPolicy.CanHarm(a, a)
			expect(ok).to.equal(false)
			expect(reason).to.equal("Invalid")
		end)

		it("allows player-versus-player (free-for-all)", function()
			local a = makeCombatant("a", "player", "Player")
			local b = makeCombatant("b", "player", "Player")
			local ok, reason = CombatPolicy.CanHarm(a, b)
			expect(ok).to.equal(true)
			expect(reason).to.equal(nil)
		end)

		it("protects same-faction NPCs", function()
			local a = makeCombatant("a", "npc", "Cursed")
			local b = makeCombatant("b", "npc", "Cursed")
			local ok, reason = CombatPolicy.CanHarm(a, b)
			expect(ok).to.equal(false)
			expect(reason).to.equal("Friendly")
		end)

		it("protects owner/summon links", function()
			local owner = makeCombatant("owner", "player", "Player")
			local summon = makeCombatant("s", "summon", "Ally", owner)
			local ok1, r1 = CombatPolicy.CanHarm(owner, summon)
			expect(ok1).to.equal(false)
			expect(r1).to.equal("Friendly")
			local ok2, r2 = CombatPolicy.CanHarm(summon, owner)
			expect(ok2).to.equal(false)
			expect(r2).to.equal("Friendly")
		end)

		it("allows cross-faction NPC combat", function()
			local a = makeCombatant("a", "npc", "Cursed")
			local b = makeCombatant("b", "npc", "Civilian")
			local ok = CombatPolicy.CanHarm(a, b)
			expect(ok).to.equal(true)
		end)

		it("protects same-faction NPCs from players", function()
			local player = makeCombatant("p", "player", "Player")
			local npc = makeCombatant("n", "npc", "Player")
			local ok, reason = CombatPolicy.CanHarm(player, npc)
			expect(ok).to.equal(false)
			expect(reason).to.equal("Friendly")
		end)
	end)
end
