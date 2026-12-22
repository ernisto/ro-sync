local expect = require '@test/expect'
local http = require '@utils/http'
local mock = require '@test/mock'
local sm = require '@test/sync_mock'
local state = require '@lib/state'
local sync = require '@lib/sync'
local thumbnail = require '@lib/resources/thumbnail'

local HASH_A, HASH_B = string.rep('a', 64), string.rep('b', 64)
local function file(hash: string): any
	return { hash = hash, content = buffer.create(0) }
end

-- the first id doesnt fit a double: locks hold it rounded, as 9415290288629560
local MEDIA = http.decode '{"data":[{"id":9415290288629561,"imageId":1},{"id":7,"imageId":2},{"id":8,"imageId":3}]}'
local ROUNDED = tonumber '9415290288629561' :: number

local run = {}

function run.decode_keeps_big_integers_exact()
	expect.eq(MEDIA.data[1].id, '9415290288629561')
	expect.eq(MEDIA.data[2].id, 7)
	expect.eq(http.decode('{"a":[9415290288629561, 1],"b":1234567890123456.5}').a[1], '9415290288629561')
	expect.eq(type(http.decode('{"b":1234567890123456.5}').b), 'number')
end

function run.reorder_and_delete_use_exact_ids()
	local writes = {}
	local function respond(endpoint: any, path: any, body: any): any
		if endpoint.method == 'GET' then return MEDIA end
		table.insert(writes, { path = path, body = body })
		return nil
	end
	mock.with_http(respond, function()
		expect.eq(thumbnail.reorder(nil :: any, 1, { ROUNDED, 8 }), false, 'already in order')
		expect.eq(#writes, 0)

		thumbnail.reorder(nil :: any, 1, { 8, ROUNDED })
		expect.eq(writes[1].body, '{"thumbnailIds":[8,9415290288629561]}')

		thumbnail.delete(nil :: any, { universe_id = 1, thumbnail_id = ROUNDED, input = {} } :: any)
		expect.eq(writes[2].path.thumbnail_id, '9415290288629561')

		expect.falsy((pcall(thumbnail.reorder, nil :: any, 1, { 99 })), 'gone from the cloud')
		return nil
	end)
end

function run.manifest_round_trips_thumbnails()
	local manifest = state.parse_manifest(buffer.fromstring [[
version: 1
owner: { user: 1 }
thumbnails:
  - file: main.png
icon:
  file: icon.png
]])
	local out = state.encode_manifest(manifest)

	expect.truthy(out:find 'main.png', 'thumbnail kept')
	expect.truthy(out:find 'icon.png', 'icon kept')
end

function run.reuploads_only_on_hash_change()
	local uploads = 0
	local api: any = {
		diff = thumbnail.diff,
		create = thumbnail.create,
		update = function(_, lock: any, patch: any)
			uploads += 1
			lock.thumbnail_id += 1
			return { image_file = { hash = patch.image_file.hash, assetid = lock.thumbnail_id } }
		end,
	}
	local lock = {
		universe_id = sm.UNIVERSE_ID,
		thumbnail_id = 1,
		input = { image_file = { hash = HASH_A, assetid = 1 } },
	}
	local opts: sync.sync_ctx = { universe_id = sm.UNIVERSE_ID, session = nil :: any, mode = 'push' }

	local same = { key = 'main', lock = lock, input = { file = 'main.png', image_file = file(HASH_A), conflicts = {} } }
	sync.await_reconcile(api, same :: any, opts)
	expect.eq(uploads, 0)

	local changed =
		{ key = 'main', lock = lock, input = { file = 'main.png', image_file = file(HASH_B), conflicts = {} } }
	local new_lock = sync.await_reconcile(api, changed :: any, opts)
	expect.eq(uploads, 1)
	expect.eq(new_lock.thumbnail_id, 2)
	expect.eq(new_lock.input.image_file.hash, HASH_B)
end

return run
