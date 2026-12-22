local cloud = require '@pkg/ro_cloud'
local http = require '@utils/http'
local pages = require '@utils/pages'
local tbl = require '@utils/tbl'

local base = require './base'

local endpoints = cloud.notification

-- defs
-- a message template, sent to a user by its id (`payload.messageId`); `name` is only shown in creator hub
export type notification_data = { name: string, content: string }
export type notification_input = notification_data & { conflicts: { [string]: any } }
export type notification_lock = { universe_id: number, notification_id: string, input: notification_data }
export type notification_read = notification_data & { universe_id: number, notification_id: string }

local FIELDS: base.field_map = { name = { 'name', 'string' }, content = { 'content', 'string' } }

-- validation
local function parse_input(n: any, label: string)
	base.parse_mapped(n, FIELDS, label)
	base.req(n.name, 'string', `{label}.name`)
	base.req(n.content, 'string', `{label}.content`)
end

local function parse_lock(entry: any, label: string)
	base.req(entry.universe_id, 'number', `{label}.universe_id`)
	base.req(entry.notification_id, 'string', `{label}.notification_id`)

	parse_input(entry.input, `{label}.input`)
	entry.input.conflicts = nil
end

-- diff
local function diff(from: { [string]: any }, to: { [string]: any }): { [string]: any }
	return base.diff_map(from, to, FIELDS)
end

-- api impl
type session = base.session
type notification_path = { universe_id: number, notification_id: string }
type universe_path = { universe_id: number }

local function get(session: session, path: notification_path): notification_data
	local universe = { universe_id = path.universe_id }
	local data = http.call(endpoints.get, session, universe, nil, { Id = path.notification_id })
	return { name = data.name, content = data.content }
end

local function list(session: session, universe: universe_path): { notification_read }
	local raws = pages.collect_async(function(cursor)
		local query = { UniverseId = universe.universe_id, Count = 100, Cursor = cursor }
		local page = http.call(endpoints.list, session, { universe_id = universe.universe_id }, nil, query)
		return page.notificationStringConfigs or {}, page.nextPageCursor
	end)

	local reads: { notification_read } = {}
	for _, raw in raws do
		local read: any = { universe_id = universe.universe_id, notification_id = raw.id }
		table.insert(reads, tbl.applied(read, { name = raw.name, content = raw.content }))
	end
	return reads
end

local function update(session: session, path: notification_path, patch: { [string]: any }): (notification_data, string?)
	local body = { id = path.notification_id, name = patch.name, content = patch.content }
	http.call(endpoints.update, session, { universe_id = path.universe_id }, body)
	return get(session, path)
end

-- one whose lock got lost is adopted by name and updated, instead of duplicated
local function create(session: session, game: universe_path, input: notification_input): notification_lock
	local universe_id = game.universe_id
	for _, read in list(session, game) do
		if read.name ~= input.name then continue end

		local path = { universe_id = universe_id, notification_id = read.notification_id }
		local data: any = { name = read.name, content = read.content }
		if read.content ~= input.content then data = update(session, path, { content = input.content }) end
		return tbl.applied(path, { input = data }) :: any
	end

	local body = { universeId = universe_id, name = input.name, content = input.content }
	local created = http.call(endpoints.create, session, { universe_id = universe_id }, body)
	return {
		universe_id = universe_id,
		notification_id = created.id,
		input = { name = input.name, content = input.content },
	}
end

-- module
return table.freeze {
	FIELDS = FIELDS,

	parse_input = parse_input,
	parse_lock = parse_lock,
	encode_input = base.encode_mapped,

	diff = diff,
	mask = base.mask,

	stage = base.stage,

	list = list,
	get = get,
	create = create,
	update = update,
	delete = base.unsupported 'notifications arent deleted by ro-sync, archive them in creator hub',
}
