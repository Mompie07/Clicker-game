--!strict

--	DataSync wire protocol (version 2). One typed envelope table replaces the
--	legacy overloaded positional format:
--
--	  full  : { v = 2, kind = "full",  session = n, rev = n, sections = { [sectionName]: sectionData } }
--	  patch : { v = 2, kind = "patch", session = n, rev = n, section = name, value = sectionData }
--
--	`session` identifies one loaded profile session on the server (a new id
--	per LoadProfileAsync); `rev` is a per-session monotonic counter stamped
--	on every envelope. A full envelope carries every replicated section and
--	replaces the client cache atomically; a patch replaces one section.
--	`Meta` and any other non-replicated section never appear in either form.

export type FullEnvelope = {
	v: number,
	kind: "full",
	session: number,
	rev: number,
	sections: { [string]: any },
}

export type PatchEnvelope = {
	v: number,
	kind: "patch",
	session: number,
	rev: number,
	section: string,
	value: any,
}

export type Envelope = FullEnvelope | PatchEnvelope

local VERSION = 2

local function isWholePositive(v: any): boolean
	return typeof(v) == "number" and v % 1 == 0 and v > 0
end

local DataSyncProtocol = {}

DataSyncProtocol.VERSION = VERSION

function DataSyncProtocol.MakeFull(session: number, rev: number, sections: { [string]: any }): FullEnvelope
	return {
		v = VERSION,
		kind = "full",
		session = session,
		rev = rev,
		sections = sections,
	}
end

function DataSyncProtocol.MakePatch(session: number, rev: number, section: string, value: any): PatchEnvelope
	return {
		v = VERSION,
		kind = "patch",
		session = session,
		rev = rev,
		section = section,
		value = value,
	}
end

-- Structural validation of an incoming message. Returns
--   ("full", session, rev, sections)
--   ("patch", session, rev, section, value)
-- or (nil, ..., err) for anything that is not a well-formed v2 envelope.
-- Semantic checks (whitelist, section shape, rev/session ordering) are the
-- cache's job — this only gates the wire format.
function DataSyncProtocol.Parse(msg: any): (string?, number?, number?, any?, any?, string?)
	if typeof(msg) ~= "table" then
		return nil, nil, nil, nil, nil, "envelope must be a table"
	end
	if msg.v ~= VERSION then
		return nil, nil, nil, nil, nil, `unsupported envelope version {tostring(msg.v)}`
	end
	if not isWholePositive(msg.session) then
		return nil, nil, nil, nil, nil, "envelope.session must be a positive integer"
	end
	if not isWholePositive(msg.rev) then
		return nil, nil, nil, nil, nil, "envelope.rev must be a positive integer"
	end
	if msg.kind == "full" then
		if typeof(msg.sections) ~= "table" then
			return nil, nil, nil, nil, nil, "full envelope.sections must be a table"
		end
		return "full", msg.session, msg.rev, msg.sections, nil, nil
	elseif msg.kind == "patch" then
		if typeof(msg.section) ~= "string" then
			return nil, nil, nil, nil, nil, "patch envelope.section must be a string"
		end
		return "patch", msg.session, msg.rev, msg.section, msg.value, nil
	end
	return nil, nil, nil, nil, nil, `unknown envelope kind {tostring(msg.kind)}`
end

table.freeze(DataSyncProtocol)

return DataSyncProtocol
