local cloud = require '@pkg/ro_cloud'
local expect = require '@test/expect'
local fs = require '@lune/fs'
local mock = require '@test/mock'
local product = require '@lib/resources/product'
local serde = require '@lune/serde'
local sm = require '@test/sync_mock'
local state = require '@lib/state'
local state_fs = require '@cli/state_fs'
local sync = require '@lib/sync'
local yaml = require '@utils/yaml'

-- defs
local OPTS: sync.sync_ctx = { universe_id = sm.UNIVERSE_ID, session = nil :: any, mode = 'push' }
local ICON_PATH = 'tests/integration/assets/placeholder.png'
local TMP_MANIFEST = 'tests/integration/assets/tmp_manifest.yml'
local TMP_LOCK = 'tests/integration/assets/tmp_lock.yml'

-- helpers
local function cleanup()
	if fs.isFile(TMP_MANIFEST) then fs.removeFile(TMP_MANIFEST) end
	if fs.isFile(TMP_LOCK) then fs.removeFile(TMP_LOCK) end
end

local function write_files(manifest: any, lock: any)
	fs.writeFile(TMP_MANIFEST, yaml.encode(manifest))
	fs.writeFile(TMP_LOCK, yaml.encode(lock))
end

local function run_sync(api: typeof(product), opts: sync.sync_ctx)
	local resources = state_fs.load_resources(TMP_MANIFEST, TMP_LOCK)
	for _, product in resources.products do
		product.lock = sync.await_reconcile(api, product, opts)
	end
	state_fs.save_resources(resources, TMP_MANIFEST, TMP_LOCK)
end

-- tests
local run = {}

function run.field_change_is_noop_on_second_sync()
	cleanup()

	local test_product = {
		universe_id = sm.UNIVERSE_ID,
		product_id = sm.PRODUCT_ID,
		input = { name = 'Old Name', price = 100 },
	}
	write_files(
		{ version = 1, owner = { group = 1 }, products = { test_pack = { name = 'New Name', price = 100 } } },
		{ version = 1, universe_id = sm.UNIVERSE_ID, products = { test_pack = test_product } }
	)

	local api = sm.make_product_api { name = 'Old Name', price = 100 }

	run_sync(api, OPTS)
	expect.eq(api.update.call_count, 1)

	local api2 = sm.make_product_api(nil, { 'create', 'get', 'update' })
	run_sync(api2, OPTS)

	cleanup()
end

function run.icon_hash_is_noop_on_second_sync()
	cleanup()

	local test_product = {
		universe_id = sm.UNIVERSE_ID,
		product_id = sm.PRODUCT_ID,
		input = { name = 'Pack', icon_file = { assetid = sm.ICON_ID, hash = 'stale' } },
	}
	write_files(
		{ version = 1, owner = { group = 1 }, products = { test_pack = { name = 'Pack', icon = ICON_PATH } } },
		{ version = 1, universe_id = sm.UNIVERSE_ID, products = { test_pack = test_product } }
	)

	local api1 = sm.make_product_api { icon = sm.make_icon_lock(sm.ICON_ID, nil) }
	run_sync(api1, OPTS)
	expect.eq(api1.update.call_count, 1)

	local api2 = sm.make_product_api(nil, { 'create', 'get', 'update' })
	run_sync(api2, OPTS)

	cleanup()
end

function run.create_writes_product_id_to_lock()
	cleanup()

	local raw_content = serde.encode(
		'yaml',
		{ version = 1, owner = { group = 1 }, products = { test_pack = { name = 'Pack', price = 100 } } },
		true
	)
	fs.writeFile(TMP_MANIFEST, raw_content)
	fs.writeFile(TMP_LOCK, `version: 1\nuniverse_id: {sm.UNIVERSE_ID}\nproducts: \{\{}}\n`)

	local api = sm.make_product_api(nil, { 'get', 'update' })
	api.create = function()
		return { universe_id = sm.UNIVERSE_ID, product_id = sm.PRODUCT_ID, input = { name = 'Pack' } } :: any
	end
	run_sync(api, OPTS)

	local after = state_fs.load_resources(TMP_MANIFEST, TMP_LOCK)
	local lock = after.lock.products.test_pack
	expect.eq(lock.product_id, sm.PRODUCT_ID)
	expect.eq(lock.universe_id, sm.UNIVERSE_ID)

	cleanup()
end

function run.create_with_icon_writes_assetid_and_hash_to_lock()
	cleanup()

	local raw_content = serde.encode(
		'yaml',
		{ version = 1, owner = { group = 1 }, products = { test_pack = { name = 'Pack', icon = ICON_PATH } } },
		true
	)
	fs.writeFile(TMP_MANIFEST, raw_content)
	fs.writeFile(TMP_LOCK, `version: 1\nuniverse_id: {sm.UNIVERSE_ID}\nproducts: \{\{}}\n`)

	local api = sm.make_product_api(nil, { 'get', 'update' })
	api.create = function(session, ctx, data)
		local raw =
			{ universeId = sm.UNIVERSE_ID, productId = sm.PRODUCT_ID, iconImageAssetId = sm.ICON_ID, name = 'Pack' }
		return mock.with_http(function(endpoint)
			return if endpoint == cloud.product.list then { developerProducts = {} } else raw
		end, function()
			return product.create(session, ctx, data)
		end)
	end
	run_sync(api, OPTS)

	local after = state_fs.load_resources(TMP_MANIFEST, TMP_LOCK)
	local icon = after.lock.products.test_pack.input.icon_file
	assert(icon)
	expect.eq(icon.assetid, sm.ICON_ID)
	expect.truthy(icon.hash, 'hash should be saved alongside assetid')

	cleanup()
end

function run.conflict_is_written_to_manifest()
	cleanup()

	local test_product = {
		universe_id = sm.UNIVERSE_ID,
		product_id = sm.PRODUCT_ID,
		input = { name = 'Old Name', price = 100 },
	}
	write_files(
		{ version = 1, owner = { group = 1 }, products = { test_pack = { name = 'Local Name', price = 100 } } },
		{ version = 1, universe_id = sm.UNIVERSE_ID, products = { test_pack = test_product } }
	)

	local api = sm.make_product_api { name = 'Cloud Name', price = 100 }
	run_sync(api, OPTS)

	local after = state_fs.load_resources(TMP_MANIFEST, TMP_LOCK)
	local conflicts = after.products[1].input.conflicts
	expect.truthy(conflicts, 'conflicts not written to manifest')
	expect.truthy(conflicts.name, 'name conflict not written')

	cleanup()
end

function run.cloud_pull_is_written_to_manifest()
	cleanup()

	local test_product = {
		universe_id = sm.UNIVERSE_ID,
		product_id = sm.PRODUCT_ID,
		input = { name = 'Old Name', price = 100, description = 'Old' },
	}
	write_files({
		version = 1,
		owner = { group = 1 },
		products = { test_pack = { name = 'New Name', price = 100, description = 'Old' } },
	}, { version = 1, universe_id = sm.UNIVERSE_ID, products = { test_pack = test_product } })

	local api = sm.make_product_api { name = 'Old Name', price = 100, description = 'From Cloud' }
	run_sync(api, OPTS)

	local after = state_fs.load_resources(TMP_MANIFEST, TMP_LOCK)
	expect.eq(after.products[1].input.description, 'From Cloud')

	cleanup()
end

function run.universe_socials_devices_round_trip()
	local source = table.concat({
		'version: 1',
		'owner:',
		'  group: 1',
		'universe:',
		'  devices:',
		'    desktop: true',
		'  socials:',
		'    discord:',
		'      uri: https://discord.gg/x',
	}, '\n')

	local manifest = state.parse_manifest(buffer.fromstring(source))
	local universe = assert(manifest.universe, 'manifest should have a universe')
	expect.eq(universe.desktop, true) -- nested → flat internally
	expect.eq(assert(universe.discord, 'universe should have discord').uri, 'https://discord.gg/x')

	local reparsed = assert(
		state.parse_manifest(buffer.fromstring(state.encode_manifest(manifest))).universe,
		'reparsed manifest should have a universe'
	)
	expect.eq(reparsed.desktop, true) -- survived flat → nested → flat
	expect.eq(assert(reparsed.discord, 'reparsed universe should have discord').uri, 'https://discord.gg/x')
end

function run.configuration_sub_tables_round_trip()
	local source = table.concat({
		'version: 1',
		'owner:',
		'  group: 1',
		'universe:',
		'  configuration:',
		'    avatar_type: MorphToR15',
		'    avatar_min_scales:',
		'      height: 0.9',
		'places:',
		'  start:',
		'    display_name: Start',
		'    configuration:',
		'      allow_copying: true',
	}, '\n')

	local function check(manifest: any)
		local universe_config = assert(manifest.universe.configuration, 'universe configuration')
		expect.eq(universe_config.avatar_type, 'MorphToR15')
		expect.eq(universe_config.avatar_min_scales.height, 0.9)
		expect.eq(assert(manifest.places.start.configuration, 'place configuration').allow_copying, true)
	end

	local manifest = state.parse_manifest(buffer.fromstring(source))
	check(manifest)
	check(state.parse_manifest(buffer.fromstring(state.encode_manifest(manifest))))
end

return run
