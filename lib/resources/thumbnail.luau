local cloud = require '@pkg/ro_cloud'
local ctx_log = require '@utils/ctx_log'
local http = require '@utils/http'
local tbl = require '@utils/tbl'

local base = require './base'
type input_file = base.input_file
type lock_file = base.lock_file

-- defs
export type thumbnail_data<F = lock_file> = { image_file: F? }
export type thumbnail_input = {
	file: string?,
	image_file: input_file?,
	conflicts: { [string]: any },
}
export type thumbnail_lock = {
	universe_id: number,
	thumbnail_id: number,
	input: thumbnail_data,
}

-- validation
local function parse_input(t: any, label: string)
	base.req(t, 'table', label)
	base.opt(t.file, 'string', `{label}.file`)

	base.opt(t.conflicts, 'table', `{label}.conflicts`)
	t.conflicts = t.conflicts or {}
end

local function parse_lock(entry: any, label: string)
	base.req(entry.universe_id, 'number', `{label}.universe_id`)
	base.req(entry.thumbnail_id, 'number', `{label}.thumbnail_id`)

	base.req(entry.input, 'table', `{label}.input`)
	entry.input.conflicts = nil
end

local function validate(input: thumbnail_input)
	if input.file and not input.image_file then ctx_log.warn(`couldnt find thumbnail '{input.file}'`) end
end

-- encoding
local function encode_input(t: thumbnail_input): thumbnail_input
	return tbl.subtraction(t, {
		image_file = true,
		conflicts = next(t.conflicts) == nil or nil,
	})
end

local function encode_lock_entry(t: thumbnail_lock): thumbnail_lock
	local image_file = t.input.image_file
	return {
		universe_id = t.universe_id,
		thumbnail_id = t.thumbnail_id,
		input = { image_file = base.lock_file_of(image_file) },
	}
end

-- diff
local function diff(from: { [string]: any }, to: { [string]: any }): { [string]: any }
	return { image_file = base.diff_file(from.image_file, to.image_file) }
end

-- api impl
type session = base.session

local function upload(session: session, universe_id: number, file: input_file): number
	local result =
		http.call(cloud.universe_media.upload_thumbnail, session, { universe_id = universe_id }, file.content)
	return tonumber(result.targetId) :: number
end

-- exact ids of the live thumbnails, in order. `id` (not `imageId`) is what uploading answers and what the other
-- endpoints take. The lock keeps it as a number, which rounds past 2^53, so ids are compared rounded
local function live_ids(session: session, universe_id: number): { string }
	local media = http.call(cloud.universe_media.list_thumbnails, session, { universe_id = universe_id }, nil)

	local ids = {}
	for _, item in media.data :: { any } do
		if item.id and item.assetType ~= 'YouTubeVideo' then
			table.insert(ids, if type(item.id) == 'string' then item.id else string.format('%.0f', item.id))
		end
	end
	return ids
end

local function exact_id(live: { string }, thumbnail_id: number): string
	for _, id in live do
		if tonumber(id) == thumbnail_id then return id end
	end
	error(`thumbnail {string.format('%.0f', thumbnail_id)} not found in cloud`, 0)
end

local function get(session: session, thumbnail: thumbnail_lock): thumbnail_data
	exact_id(live_ids(session, thumbnail.universe_id), thumbnail.thumbnail_id)

	local file = thumbnail.input.image_file
	return { image_file = { assetid = thumbnail.thumbnail_id, hash = file and file.hash } }
end

local function update(session: session, thumbnail: thumbnail_lock, patch: thumbnail_input): thumbnail_data
	if not patch.image_file then return {} :: any end

	local id = upload(session, thumbnail.universe_id, patch.image_file)
	thumbnail.thumbnail_id = id
	return { image_file = { hash = patch.image_file.hash, assetid = id } }
end

local function reorder(session: session, universe_id: number, ids: { number }): boolean
	local live = live_ids(session, universe_id)

	local exact, wanted = {}, {}
	for _, id in ids do
		local live_id = exact_id(live, id)
		table.insert(exact, live_id)
		wanted[live_id] = true
	end

	local current = {}
	for _, id in live do
		if wanted[id] then table.insert(current, id) end
	end
	local order = table.concat(exact, ',')
	if table.concat(current, ',') == order then return false end

	-- written by hand: encoding the ids as numbers would round them
	local path, body = { universe_id = universe_id }, `\{"thumbnailIds":[{order}]}`
	http.call(cloud.universe_media.set_thumbnail_order, session, path, body :: any)
	ctx_log.str 'reordered thumbnails'
	return true
end

local function delete(session: session, thumbnail: thumbnail_lock)
	local id = exact_id(live_ids(session, thumbnail.universe_id), thumbnail.thumbnail_id)
	local path = { universe_id = thumbnail.universe_id, thumbnail_id = id :: any }
	return http.call(cloud.universe_media.delete_thumbnail, session, path, nil)
end

-- live thumbnails not in `ids`; raises when one of `ids` isnt live, so a stale lock never condemns the others
local function list_unlisted(session: session, universe_id: number, ids: { number }): { string }
	local live = live_ids(session, universe_id)

	local listed = {}
	for _, id in ids do
		listed[exact_id(live, id)] = true
	end

	local unlisted = {}
	for _, id in live do
		if not listed[id] then table.insert(unlisted, id) end
	end
	return unlisted
end

local function delete_live(session: session, universe_id: number, id: string)
	local path = { universe_id = universe_id, thumbnail_id = id :: any }
	return http.call(cloud.universe_media.delete_thumbnail, session, path, nil)
end

local function create(session: session, game: { universe_id: number }, input: thumbnail_input): thumbnail_lock
	local file = input.image_file or error 'thumbnail has no image file'
	local id = upload(session, game.universe_id, file)

	return {
		universe_id = game.universe_id,
		thumbnail_id = id,
		input = { image_file = { hash = file.hash } },
	}
end

-- module
return table.freeze {
	parse_input = parse_input,
	parse_lock = parse_lock,
	validate = validate,

	encode_input = encode_input,
	encode_lock_entry = encode_lock_entry,

	diff = diff,

	stage = base.stage,

	create = create,
	get = get,
	update = update,
	delete = delete,
	reorder = reorder,
	list_unlisted = list_unlisted,
	delete_live = delete_live,
	list = base.unsupported 'thumbnails cant be listed through open cloud, the lock is their source',
}
