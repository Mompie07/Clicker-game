--# selene: allow(undefined_variable)
--!strict

local ClientDataCache = require(game.ReplicatedStorage.Shared.Data.ClientDataCache)
local PlayerDataSchema = require(game.ReplicatedStorage.Shared.Data.PlayerDataSchema)

local function deepCopy(t: any): any
	if typeof(t) ~= "table" then
		return t
	end
	local c = {}
	for k, v in pairs(t) do
		c[k] = deepCopy(v)
	end
	return c
end

local function fullSections(): { [string]: any }
	local sections = {}
	for _, name in ipairs(PlayerDataSchema.REPLICATED_SECTIONS) do
		sections[name] = deepCopy(PlayerDataSchema.DEFAULT_DATA[name])
	end
	return sections
end

return function()
	describe("ClientDataCache full installs", function()
		it("installs every section before a single observer is invoked", function()
			local cache = ClientDataCache.new()
			local observations: { { section: string, installedCount: number } } = {}
			for _, section in ipairs(PlayerDataSchema.REPLICATED_SECTIONS) do
				cache:Observe(section, function()
					local installed = 0
					for _, s in ipairs(PlayerDataSchema.REPLICATED_SECTIONS) do
						-- Raw internal inspection is fine inside a spec for the
						-- same module's unit under test.
						if (cache :: any)._cache[s] ~= nil then
							installed += 1
						end
					end
					table.insert(observations, { section = section, installedCount = installed })
				end)
			end

			local outcome = cache:ApplyFull(1, 1, fullSections())
			expect(outcome.accepted).to.equal(true)
			expect(outcome.loadedNow).to.equal(true)
			expect(cache:IsLoaded()).to.equal(true)
			-- Atomicity: at notification time ALL sections are installed, so no
			-- observer can ever observe a half-installed snapshot.
			expect(#observations).to.equal(#PlayerDataSchema.REPLICATED_SECTIONS)
			for _, obs in ipairs(observations) do
				expect(obs.installedCount).to.equal(#PlayerDataSchema.REPLICATED_SECTIONS)
			end
		end)

		it("drops an incomplete or non-whitelisted full snapshot whole", function()
			local cache = ClientDataCache.new()

			local missing = fullSections()
			missing.Stats = nil
			local outcome = cache:ApplyFull(1, 1, missing)
			expect(outcome.accepted).to.equal(false)
			expect(outcome.resyncNeeded).to.equal(true)
			expect(cache:IsLoaded()).to.equal(false)
			expect(cache:Get("Currency")).to.equal(nil)

			local withPrivate = fullSections()
			withPrivate.Meta = deepCopy(PlayerDataSchema.DEFAULT_DATA.Meta)
			local outcome2 = cache:ApplyFull(1, 1, withPrivate)
			expect(outcome2.accepted).to.equal(false)
			expect(cache:IsLoaded()).to.equal(false)
			expect(cache:Get("Meta")).to.equal(nil)
		end)

		it("a throwing observer cannot block other observers or the install", function()
			local cache = ClientDataCache.new()
			local reached = 0
			cache:Observe("Currency", function()
				error("injected observer failure")
			end)
			cache:Observe("Currency", function()
				reached += 1
			end)
			local outcome = cache:ApplyFull(1, 1, fullSections())
			expect(outcome.accepted).to.equal(true)
			expect(cache:IsLoaded()).to.equal(true)
			expect(reached).to.equal(1)
			expect(#outcome.observerErrors).to.equal(1)
			expect(outcome.observerErrors[1].section).to.equal("Currency")
		end)

		it("unsubscribing mid-notification stops that observer immediately", function()
			local cache = ClientDataCache.new()
			cache:ApplyFull(1, 1, fullSections())

			local calls = { a = 0, b = 0 }
			local unsubB: (() -> ())? = nil
			cache:Observe("Currency", function()
				calls.a += 1
				if unsubB then
					unsubB()
				end
			end)
			unsubB = cache:Observe("Currency", function()
				calls.b += 1
			end)
			calls.a = 0
			calls.b = 0

			local sections = fullSections()
			cache:ApplyPatch(1, 2, "Currency", sections.Currency)
			expect(calls.a).to.equal(1)
			-- A (lower id) ran first and removed B before B's slot came up.
			expect(calls.b).to.equal(0)
		end)
	end)

	describe("ClientDataCache patch ordering", function()
		it("never marks a client loaded on a lone patch", function()
			local cache = ClientDataCache.new()
			local outcome = cache:ApplyPatch(1, 1, "Currency", deepCopy(PlayerDataSchema.DEFAULT_DATA.Currency))
			expect(outcome.accepted).to.equal(false)
			expect(outcome.resyncNeeded).to.equal(true)
			expect(cache:IsLoaded()).to.equal(false)
		end)

		it("applies in-order patches and flags gaps for resync", function()
			local cache = ClientDataCache.new()
			cache:ApplyFull(1, 1, fullSections())

			local yen2 = deepCopy(PlayerDataSchema.DEFAULT_DATA.Currency)
			yen2.Yen = 50
			local ok = cache:ApplyPatch(1, 2, "Currency", yen2)
			expect(ok.accepted).to.equal(true)
			expect((cache:Get("Currency") :: any).Yen).to.equal(50)
			expect(cache:GetRev()).to.equal(2)

			-- Gap: rev 4 while at rev 2 -> dropped, resync requested.
			local gap = cache:ApplyPatch(1, 4, "Currency", yen2)
			expect(gap.accepted).to.equal(false)
			expect(gap.resyncNeeded).to.equal(true)
			expect(cache:GetRev()).to.equal(2)

			-- Stale: rev 2 repeated -> dropped quietly, no resync storm.
			local stale = cache:ApplyPatch(1, 2, "Currency", yen2)
			expect(stale.accepted).to.equal(false)
			expect(stale.resyncNeeded).to.equal(false)
		end)

		it("drops patches from a stale session and requests resync", function()
			local cache = ClientDataCache.new()
			cache:ApplyFull(2, 1, fullSections())
			local outcome = cache:ApplyPatch(1, 2, "Currency", deepCopy(PlayerDataSchema.DEFAULT_DATA.Currency))
			expect(outcome.accepted).to.equal(false)
			expect(outcome.resyncNeeded).to.equal(true)
			expect(cache:GetSession()).to.equal(2)
		end)

		it("a new session's full snapshot replaces the old session wholesale", function()
			local cache = ClientDataCache.new()
			cache:ApplyFull(1, 5, fullSections())
			local sections = fullSections()
			sections.Currency.Yen = 999
			local outcome = cache:ApplyFull(2, 1, sections)
			expect(outcome.accepted).to.equal(true)
			expect(cache:GetSession()).to.equal(2)
			expect(cache:GetRev()).to.equal(1)
			expect((cache:Get("Currency") :: any).Yen).to.equal(999)
		end)

		it("drops a stale full quietly — older session or non-increasing rev", function()
			local cache = ClientDataCache.new()
			local sections = fullSections()
			sections.Currency.Yen = 50
			cache:ApplyFull(2, 5, sections)

			-- Older session: must not roll the cache back, and a resync would
			-- only churn — the installed session is already newer.
			local staleSession = fullSections()
			staleSession.Currency.Yen = 999
			local old = cache:ApplyFull(1, 99, staleSession)
			expect(old.accepted).to.equal(false)
			expect(old.resyncNeeded).to.equal(false)
			expect(cache:GetSession()).to.equal(2)
			expect((cache:Get("Currency") :: any).Yen).to.equal(50)

			-- Same session, rev already installed: a duplicate/late resync
			-- response re-installs nothing and requests no resync.
			local dup = cache:ApplyFull(2, 5, staleSession)
			expect(dup.accepted).to.equal(false)
			expect(dup.resyncNeeded).to.equal(false)
			local older = cache:ApplyFull(2, 3, staleSession)
			expect(older.accepted).to.equal(false)
			expect(older.resyncNeeded).to.equal(false)
			expect(cache:GetRev()).to.equal(5)
		end)

		it("accepts a same-session full at a newer revision (resync response)", function()
			local cache = ClientDataCache.new()
			cache:ApplyFull(1, 1, fullSections())
			local sections = fullSections()
			sections.Currency.Yen = 77
			-- The server stamps resync fulls with a fresh monotonic rev, so a
			-- same-session full whose rev exceeds the installed one is a
			-- legitimate refresh, not a stale packet.
			local outcome = cache:ApplyFull(1, 4, sections)
			expect(outcome.accepted).to.equal(true)
			expect((cache:Get("Currency") :: any).Yen).to.equal(77)
			expect(cache:GetRev()).to.equal(4)
		end)
	end)

	describe("ClientDataCache read isolation", function()
		it("Get returns a detached copy that cannot mutate the cache", function()
			local cache = ClientDataCache.new()
			cache:ApplyFull(1, 1, fullSections())
			local snap = cache:Get("Currency") :: any
			snap.Yen = -777
			expect((cache:Get("Currency") :: any).Yen).to.equal(0)
		end)

		it("mutating the incoming payload after install cannot corrupt the cache", function()
			local cache = ClientDataCache.new()
			local sections = fullSections()
			cache:ApplyFull(1, 1, sections)
			sections.Currency.Yen = -777
			expect((cache:Get("Currency") :: any).Yen).to.equal(0)
		end)

		it("each observer receives a private copy", function()
			local cache = ClientDataCache.new()
			local seen: any = nil
			cache:Observe("Currency", function(v)
				v.Yen = -1
				seen = v
			end)
			cache:ApplyFull(1, 1, fullSections())
			expect(seen.Yen).to.equal(-1)
			expect((cache:Get("Currency") :: any).Yen).to.equal(0)
		end)
	end)
end
