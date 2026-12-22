local cloud = require '@pkg/ro_cloud'
local tbl = require '@utils/tbl'

local base = require './base'
local config = require './config'

-- defs
-- persistent leaderboards of the player list, each showing an ordered data store
-- https://create.roblox.com/docs/players/leaderboards#manage-persistent-leaderboards-with-an-ordered-data-store
export type leaderboards_input = {
	active: string?, -- key of the board players see, `none` hides them
	boards: { [string]: { [string]: any } }?,
	conflicts: { [string]: any },
}
export type leaderboards_lock = { universe_id: number, input: { [string]: any } }

local NONE = 'none'
-- roblox only reads the first one for now
local ACTIVE_KEY = 'meta::active_leaderboards'
local KEY_PREFIX = 'leaderboard_config_' -- required by roblox, left out of the manifest

-- what creator hub fills in for the fields left empty
local DEFAULTS = table.freeze { scope = 'global', key_template = 'Player_{UserId}' }

local BOARD: base.field_map = {
	name = { 'leaderboard_name', 'string' }, -- only shown in creator hub
	unit = { 'unit', 'string' },
	data_store = { 'name', 'string' },
	key_template = { 'key_mapping_template', 'string' },
	scope = { 'scope', 'string' },
}
local FIELDS: base.field_map = {
	active = { 'active', 'string' },
	boards = { 'boards', 'table', base.map_of(BOARD) },
}

-- validation
local function parse_fields(input: any, label: string)
	base.parse_mapped(input, FIELDS, label)
	for key, board in base.string_map(input.boards, `{label}.boards`) do
		base.validate_map(board, BOARD, `{label}.boards.{key}`)
	end
end

local function parse_input(input: any, label: string)
	parse_fields(input, label)

	local boards = input.boards or {}
	for key, board in boards do
		base.check(key ~= NONE and key ~= ACTIVE_KEY, `{label}.boards.{key}: reserved key`)
		for _, field in { 'name', 'unit', 'data_store' } do
			base.req(board[field], 'string', `{label}.boards.{key}.{field}`)
		end
	end
	base.check(
		input.active == nil or input.active == NONE or boards[input.active] ~= nil,
		`{label}.active must be '{NONE}' or one of its boards, got {input.active}`
	)
end

local function parse_lock(entry: any, label: string)
	base.req(entry.universe_id, 'number', `{label}.universe_id`)
	parse_fields(entry.input, `{label}.input`)
	entry.input.conflicts = nil
end

-- diff
local function diff(from: { [string]: any }, to: { [string]: any }): { [string]: any }
	return base.diff_map(from, to, FIELDS)
end

-- api mapping
local function key_from_api(key: string): string
	return (string.gsub(key, `^{KEY_PREFIX}`, ''))
end

-- api impl
type session = base.session
type universe_path = { universe_id: number }

local function path_of(universe: universe_path): any
	return { universe_id = universe.universe_id, repository = 'LeaderboardsConfig' }
end

local function board_from_api(value: any): { [string]: any }
	return base.from_api(BOARD, tbl.applied(value, value.ordered_data_store))
end

local function board_to_api(board: { [string]: any }): any
	local full = tbl.applied(DEFAULTS :: any, board)
	return {
		leaderboard_name = full.name,
		unit = full.unit,
		scope = full.scope,
		ordered_data_store = { name = full.data_store, key_mapping_template = full.key_template },
	}
end

local function get(session: session, universe: universe_path): { [string]: any }
	local out = { active = NONE, boards = {} }
	for key, entry in config.entries_of(session, path_of(universe)) do
		local value = entry.value
		if key == ACTIVE_KEY then
			out.active = if value[1] then key_from_api(value[1]) else NONE
		elseif type(value) == 'table' and type(value.ordered_data_store) == 'table' then
			out.boards[key_from_api(key)] = board_from_api(value)
		end
	end
	return out
end

local function update(session: session, universe: universe_path, patch: { [string]: any }): ({ [string]: any }, string?)
	local current = get(session, universe)
	local entries: { [string]: any } = {}

	for key in patch.boards or {} do
		entries[KEY_PREFIX .. key] = board_to_api(base.merge_map(current, patch, FIELDS).boards[key])
	end
	if patch.active then entries[ACTIVE_KEY] = if patch.active == NONE then NONE else { KEY_PREFIX .. patch.active } end

	-- an empty lua table encodes as an object, the active list has to stay one
	local json = buffer.tostring(cloud.json.encode { entries = entries })
	local body = string.gsub(json, `"{ACTIVE_KEY}":"{NONE}"`, `"{ACTIVE_KEY}":[]`)
	config.await_publish(session, path_of(universe), body, 'ro-sync: update leaderboards')

	-- a publish takes a while to show up on reads
	local confirmed = tbl.subtraction(patch, { conflicts = true })
	return base.merge_map(current, confirmed, FIELDS)
end

-- module
return table.freeze {
	FIELDS = FIELDS,

	parse_input = parse_input,
	parse_lock = parse_lock,
	encode_input = base.encode_mapped,

	diff = diff,
	mask = base.mask,

	get = get,
	update = update,
	create = base.unsupported 'leaderboards are one config per universe, it always exists',
	list = base.unsupported 'leaderboards are one config per universe, nothing to list',
	delete = base.unsupported 'leaderboards arent deleted by ro-sync, remove them in creator hub',
}
