local expect = require '@test/expect'
local import = require '@lib/import'
local mock = require '@test/mock'
local state = require '@lib/state'

local UNIVERSE_ID = 1000
local PRODUCT_ID = 2000
local PLACE_ID = 4000

-- reads as the resources' `list` returns them
local function read_product(overrides: { [string]: any }?): any
	local base = {
		universe_id = UNIVERSE_ID,
		product_id = PRODUCT_ID,
		name = 'Cloud Pack',
		description = 'A pack',
		is_for_sale = true,
		store_page_enabled = false,
		icon_file = { assetid = 0 },
		price = 100,
		regional_pricing = false,
	}
	for k, v in (overrides or {}) :: { [string]: any } do
		base[k] = v
	end
	return base
end
local function read_place(overrides: { [string]: any }?): any
	local base = {
		universe_id = UNIVERSE_ID,
		place_id = PLACE_ID,
		display_name = 'Start',
		description = 'A place',
		server_size = 50,
		asset_file = { assetid = PLACE_ID },
	}
	for k, v in (overrides or {}) :: { [string]: any } do
		base[k] = v
	end
	return base
end

local function empty_resources(): any
	return { lock = { products = {}, places = {} }, manifest = { products = {}, places = {} } }
end

local run = {}

-- products
function run.imports_new_product_into_lock_and_manifest()
	local resources = empty_resources()
	local api: any = {
		list = function()
			return { read_product() }
		end,
		get = mock.never_called 'get',
		create = mock.never_called 'create',
		update = mock.never_called 'update',
	}

	import.await_import_products(api, nil :: any, UNIVERSE_ID, resources)

	local lock = resources.lock.products.product_2000
	expect.truthy(lock, 'lock entry created under product_<id> key')
	expect.eq(lock.product_id, PRODUCT_ID)
	expect.eq(lock.input.price, 100)
	expect.eq(lock.input.product_id, nil, 'identity lives on the lock, not in its input')
	expect.eq(lock.input.universe_id, nil, 'identity lives on the lock, not in its input')
	expect.eq(resources.manifest.products.product_2000.name, 'Cloud Pack')
end

function run.keeps_existing_manifest_product_fields_by_matching_id()
	local resources = empty_resources()
	-- lock already tracks this product under a user-chosen key
	resources.lock.products.money_pack = { universe_id = UNIVERSE_ID, product_id = PRODUCT_ID, input = {} }
	resources.manifest.products.money_pack =
		{ name = 'Local Name', price = 100, description = 'A pack', is_for_sale = true, conflicts = {} }

	local api: any = {
		list = function()
			return { read_product() }
		end,
		get = mock.never_called 'get',
		create = mock.never_called 'create',
		update = mock.never_called 'update',
	}

	import.await_import_products(api, nil :: any, UNIVERSE_ID, resources)

	-- keeps the existing key, does not create a product_<id> duplicate
	expect.falsy(resources.manifest.products.product_2000, 'known id must reuse existing key')

	local masked = resources.manifest.products.money_pack
	expect.eq(masked.name, 'Local Name') -- diverges from cloud → kept
	expect.eq(masked.price, 100) -- equal to cloud → still kept
	expect.eq(masked.description, 'A pack')
	expect.eq(masked.is_for_sale, true)
end

function run.reuses_untracked_manifest_key_matching_cloud()
	local resources = empty_resources()
	resources.manifest.products.money_pack = { name = 'Cloud Pack', price = 100, conflicts = {} }
	resources.manifest.products.other = { name = 'Other', conflicts = {} }

	local api: any = {
		list = function()
			return { read_product() }
		end,
	}

	import.await_import_products(api, nil :: any, UNIVERSE_ID, resources)

	expect.falsy(resources.manifest.products.product_2000, 'matching manifest key must be reused')
	expect.eq(resources.lock.products.money_pack.product_id, PRODUCT_ID)
	expect.falsy(resources.lock.products.other, 'non-matching key stays untracked')
end

function run.picker_reuses_untracked_key_for_unmatched_import()
	local resources = empty_resources()
	resources.manifest.products.money_pack = { name = 'Renamed', conflicts = {} }
	resources.lock.products.tracked = { universe_id = UNIVERSE_ID, product_id = 1, input = {} }
	resources.manifest.products.tracked = { name = 'Tracked', conflicts = {} }

	local api: any = {
		list = function()
			return { read_product() }
		end,
	}
	local function pick(fallback: string, name: string, free: { string }): string
		expect.eq(fallback, 'product_2000')
		expect.eq(name, 'Cloud Pack')
		expect.eq(#free, 1)
		expect.eq(free[1], 'money_pack')
		return free[1]
	end

	import.await_import_products(api, nil :: any, UNIVERSE_ID, resources, pick)

	expect.eq(resources.lock.products.money_pack.product_id, PRODUCT_ID)
	expect.falsy(resources.manifest.products.product_2000, 'picked key replaces fallback')
end

function run.rekeys_orphan_lock_matching_manifest()
	local input = { name = 'Pack', price = 100, conflicts = {} }
	local lock = { universe_id = UNIVERSE_ID, product_id = PRODUCT_ID, input = { name = 'Pack', price = 100 } }
	local stale = { universe_id = UNIVERSE_ID, product_id = 1, input = { name = 'Pack', price = 5 } }
	local manifest: any = { products = { renamed = input }, places = {}, passes = {} }
	local locks: any = { products = { old = lock, stale = stale }, places = {}, passes = {} }

	state.build_resources(manifest, locks)

	expect.eq(locks.products.renamed, lock)
	expect.falsy(locks.products.old, 'old key removed')
	expect.eq(locks.products.stale, stale)
end

-- places
function run.imports_new_place_into_lock_and_manifest()
	local resources = empty_resources()
	local api: any = {
		list = function()
			return { read_place() }
		end,
		get = mock.never_called 'get',
		create = mock.never_called 'create',
		update = mock.never_called 'update',
	}

	import.await_import_places(api, nil :: any, UNIVERSE_ID, resources)

	local key = `place_{PLACE_ID}`
	local lock = resources.lock.places[key]

	expect.truthy(lock, 'lock entry created under place name key')
	expect.eq(lock.place_id, PLACE_ID)
	expect.eq(lock.input.server_size, 50) -- maxPlayerCount mapped to server_size
	expect.eq(resources.manifest.places[key].display_name, 'Start')
end

-- universe
function run.imports_universe_from_merged_read()
	local resources = empty_resources()
	local read = { desktop = true, mobile = true, private_server_price = 0 }
	local api: any = {
		get = function()
			return read
		end,
		update = mock.never_called 'update',
	}

	import.await_import_universe(api, nil :: any, UNIVERSE_ID, resources)

	expect.eq(resources.lock.universe.input.private_server_price, 0)
	expect.truthy(resources.manifest.universe.conflicts, 'default manifest carries empty conflicts')
end

function run.refreshes_present_universe_lock()
	local resources = empty_resources()
	local configuration: any = { universe_id = UNIVERSE_ID, input = {} }
	resources.lock.universe = { universe_id = UNIVERSE_ID, input = { vr = true }, configuration = configuration }
	local read = { vr = false }
	local api: any = {
		get = function()
			return read
		end,
		update = mock.never_called 'update',
	}

	import.await_import_universe(api, nil :: any, UNIVERSE_ID, resources)

	expect.eq(resources.lock.universe.input.vr, false)
	expect.eq(resources.lock.universe.configuration, configuration, 'configuration lock is kept')
end

function run.reimport_keeps_what_list_reads_lack()
	local resources = empty_resources()
	resources.lock.configs = {}
	resources.manifest.configs = {}

	local configuration = { input = { genre = 'All' } }
	resources.lock.products.pack = {
		universe_id = UNIVERSE_ID,
		product_id = PRODUCT_ID,
		input = { name = 'Cloud Pack', icon_file = { assetid = 7, hash = 'abc' } },
	}
	resources.lock.places.start = {
		universe_id = UNIVERSE_ID,
		place_id = PLACE_ID,
		input = { display_name = 'Start', asset_file = { assetid = PLACE_ID, hash = 'def', version = 3 } },
		configuration = configuration,
	}
	resources.lock.configs.cfg =
		{ universe_id = UNIVERSE_ID, key = 'cfg', input = { type = 'number', value_hash = 'h1' }, order = { 'a' } }

	local function api(reads: any): any
		return {
			list = function()
				return reads
			end,
		}
	end
	import.await_import_products(
		api { read_product { icon_file = { assetid = 7 } } },
		nil :: any,
		UNIVERSE_ID,
		resources
	)
	import.await_import_places(api { read_place() }, nil :: any, UNIVERSE_ID, resources)
	import.await_import_configs(api { cfg = { type = 'number' } }, nil :: any, UNIVERSE_ID, resources)

	local product = resources.lock.products.pack
	expect.eq(product.input.icon_file.hash, 'abc')
	expect.eq(product.input.price, 100)
	expect.eq(product.input.product_id, nil)

	local place = resources.lock.places.start
	expect.eq(place.input.asset_file.hash, 'def')
	expect.eq(place.input.asset_file.version, 3)
	expect.eq(place.configuration, configuration)

	local cfg = resources.lock.configs.cfg
	expect.eq(cfg.input.value_hash, 'h1')
	expect.eq(cfg.order[1], 'a')
end

return run
