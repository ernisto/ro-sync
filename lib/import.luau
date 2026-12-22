local base = require '@lib/resources/base'
local config = require '@lib/resources/config'
local ctx_log = require '@utils/ctx_log'
local leaderboards = require '@lib/resources/leaderboards'
local matchmaking = require '@lib/resources/matchmaking'
local notification = require '@lib/resources/notification'
local pass = require '@lib/resources/pass'
local place = require '@lib/resources/place'
local product = require '@lib/resources/product'
local rekey = require '@lib/rekey'
local state = require '@lib/state'
local sync_logger = require '@lib/sync_logger'
local tbl = require '@utils/tbl'
local universe = require '@lib/resources/universe'

type universe_api = typeof(universe)
type product_api = typeof(product)
type place_api = typeof(place)
type pass_api = typeof(pass)
type config_api = typeof(config)
type notification_api = typeof(notification)
export type picker = (fallback: string, name: string, free: { string }) -> string

type pending = { read: any, fallback: string, name: string }

-- helpers
local function keep_fallback(fallback: string, _name: string, _free: { string }): string
	return fallback
end

-- imports with no reused key pick an untracked manifest key or keep the fallback (new input)
local function assign_pending(
	pendings: { pending },
	inputs: { [string]: any },
	locks: { [string]: any },
	pick: picker?,
	apply: (key: string, read: any) -> ()
)
	local free: { string } = {}
	for key in inputs do
		if not locks[key] then table.insert(free, key) end
	end
	table.sort(free)

	for _, entry in pendings do
		local key = (pick or keep_fallback)(entry.fallback, entry.name, free)
		local i = table.find(free, key)
		if i then table.remove(free, i) end
		apply(key, entry.read)
	end
end

-- a list read refreshes the lock like a sync does: what the read lacks (file hashes, value hashes, sub-locks) stays
local function refreshed(prev: any, identity: { [string]: any }, data: { [string]: any }): any
	local prev_input = prev and prev.input or {}
	local input = tbl.applied(prev_input, base.with_lock_hashes(prev_input, data))
	return tbl.applied(prev or {}, tbl.applied(identity, { input = input }))
end

-- functions
local function await_import_products(
	api: product_api,
	session: base.session,
	universe_id: number,
	resources: state.resources,
	pick: picker?
)
	local assetid_keys: { [number]: string } = {}
	for key, product_lock in resources.lock.products do
		assetid_keys[product_lock.product_id] = key
	end

	local function apply(key: string, read: any)
		local data = tbl.subtraction(read, { universe_id = true, product_id = true })
		resources.lock.products[key] = refreshed(
			resources.lock.products[key],
			{ universe_id = read.universe_id, product_id = read.product_id },
			data
		)

		local input = resources.manifest.products[key]
		resources.manifest.products[key] = if input
			then state.mask_product(data, input)
			else { name = read.name, conflicts = {} }

		sync_logger.imported(key, read.product_id)
	end

	local pendings: { pending } = {}
	for _, read in api.list(session, { universe_id = universe_id }) do
		local key = assetid_keys[read.product_id]
			or rekey.matching_key(resources.manifest.products, resources.lock.products, read, product.diff)

		if key then
			apply(key, read)
		else
			table.insert(pendings, { read = read, fallback = `product_{read.product_id}`, name = read.name })
		end
	end
	assign_pending(pendings, resources.manifest.products, resources.lock.products, pick, apply)
end

local function await_import_passes(
	api: pass_api,
	session: base.session,
	universe_id: number,
	resources: state.resources,
	pick: picker?
)
	local passid_keys: { [number]: string } = {}
	for key, pass_lock in resources.lock.passes do
		passid_keys[pass_lock.pass_id] = key
	end

	local function apply(key: string, read: any)
		local data = tbl.subtraction(read, { universe_id = true, pass_id = true })
		resources.lock.passes[key] =
			refreshed(resources.lock.passes[key], { universe_id = universe_id, pass_id = read.pass_id }, data)

		local input = resources.manifest.passes[key]
		resources.manifest.passes[key] = if input
			then state.mask_pass(data :: any, input)
			else { name = read.name, conflicts = {} }

		sync_logger.imported(key, read.pass_id)
	end

	local pendings: { pending } = {}
	for _, read in api.list(session, { universe_id = universe_id }) do
		local key = passid_keys[read.pass_id]
			or rekey.matching_key(resources.manifest.passes, resources.lock.passes, read, pass.diff)

		if key then
			apply(key, read)
		else
			table.insert(pendings, { read = read, fallback = `pass_{read.pass_id}`, name = read.name })
		end
	end
	assign_pending(pendings, resources.manifest.passes, resources.lock.passes, pick, apply)
end

local function await_import_places(
	api: place_api,
	session: base.session,
	universe_id: number,
	resources: state.resources,
	pick: picker?
)
	local placeid_keys: { [number]: string } = {}
	for key, place_lock in resources.lock.places do
		placeid_keys[place_lock.place_id] = key
	end

	local function apply(key: string, read: any)
		local data = tbl.subtraction(read, { universe_id = true, place_id = true })
		resources.lock.places[key] =
			refreshed(resources.lock.places[key], { universe_id = read.universe_id, place_id = read.place_id }, data)

		local input = resources.manifest.places[key]
		resources.manifest.places[key] = if input
			then state.mask_place(data, input)
			else { display_name = read.display_name, conflicts = {} }

		sync_logger.imported(key, read.place_id)
	end

	local pendings: { pending } = {}
	for _, read in api.list(session, { universe_id = universe_id }) do
		local key = placeid_keys[read.place_id]
			or rekey.matching_key(resources.manifest.places, resources.lock.places, read, place.diff)

		if key then
			apply(key, read)
		else
			table.insert(pendings, { read = read, fallback = `place_{read.place_id}`, name = read.display_name })
		end
	end
	assign_pending(pendings, resources.manifest.places, resources.lock.places, pick, apply)
end

local function await_import_universe(
	api: universe_api,
	session: base.session,
	universe_id: number,
	resources: state.resources
)
	local read = api.get(session, { universe_id = universe_id })
	resources.lock.universe = refreshed(resources.lock.universe, { universe_id = universe_id }, read)

	local input = resources.manifest.universe
	resources.manifest.universe = if input then state.mask_universe(read, input) else { conflicts = {} }

	sync_logger.imported('universe', universe_id)
end

-- config keys are the identity, so cloud keys map 1:1 onto manifest keys
local function await_import_configs(
	api: config_api,
	session: base.session,
	universe_id: number,
	resources: state.resources
)
	for key, read in api.list(session, { universe_id = universe_id }) do
		resources.lock.configs[key] =
			refreshed(resources.lock.configs[key], { universe_id = universe_id, key = key }, read)

		local input = resources.manifest.configs[key]
		resources.manifest.configs[key] = if input
			then state.mask_config(read, input)
			else { type = read.type, description = read.description, conflicts = {} }

		sync_logger.imported(key, universe_id)
	end
end

local function await_import_notifications(
	api: notification_api,
	session: base.session,
	universe_id: number,
	resources: state.resources,
	pick: picker?
)
	local keys: { [string]: string } = {}
	for key, lock in resources.lock.notifications do
		keys[lock.notification_id] = key
	end

	local function apply(key: string, read: any)
		local data = { name = read.name, content = read.content }
		resources.lock.notifications[key] = refreshed(
			resources.lock.notifications[key],
			{ universe_id = universe_id, notification_id = read.notification_id },
			data
		)

		local input = resources.manifest.notifications[key]
		resources.manifest.notifications[key] = if input
			then state.mask_notification(data, input)
			else tbl.applied(data :: any, { conflicts = {} })

		sync_logger.imported(key, read.notification_id)
	end

	local pendings: { pending } = {}
	for _, read in api.list(session, { universe_id = universe_id }) do
		local key = keys[read.notification_id]
			or rekey.matching_key(
				resources.manifest.notifications,
				resources.lock.notifications,
				read,
				notification.diff
			)

		if key then
			apply(key, read)
		else
			table.insert(pendings, { read = read, fallback = `notification_{read.notification_id}`, name = read.name })
		end
	end
	assign_pending(pendings, resources.manifest.notifications, resources.lock.notifications, pick, apply)
end

-- a resource there is one of per universe: entries of its maps the manifest lacks are added whole
local function adopt(input: any, read: { [string]: any }, unset: string): any
	local out = input and table.clone(input) or { conflicts = {} }
	for field, value in read do
		if type(value) ~= 'table' then
			if out[field] == nil and value ~= unset then out[field] = value end
			continue
		end

		local entries = table.clone(out[field] or {})
		for key, entry in value do
			if entries[key] == nil and entry ~= unset then entries[key] = entry end
		end
		if next(entries) ~= nil then out[field] = entries end
	end
	-- nothing there, nothing to manage
	return if input == nil and next(tbl.subtraction(out, { conflicts = true })) == nil then nil else out
end

local function await_import_leaderboards(
	api: any,
	session: base.session,
	universe_id: number,
	resources: state.resources
)
	local read = api.get(session, { universe_id = universe_id })
	resources.lock.leaderboards = refreshed(resources.lock.leaderboards, { universe_id = universe_id }, read)
	resources.manifest.leaderboards = adopt(resources.manifest.leaderboards, read, 'none')
	sync_logger.imported('leaderboards', universe_id)
end

-- after the places: it is written by their keys
local function await_import_matchmaking(
	api: any,
	session: base.session,
	universe_id: number,
	resources: state.resources
)
	local read = api.get(session, { universe_id = universe_id })
	resources.lock.matchmaking = refreshed(resources.lock.matchmaking, { universe_id = universe_id }, read)
	resources.manifest.matchmaking = adopt(resources.manifest.matchmaking, read, 'default')
	sync_logger.imported('matchmaking', universe_id)
end

local function await_import_all(session: base.session, resources: state.resources, universe_id: number, pick: picker?)
	ctx_log.try(function()
		await_import_places(place, session, universe_id, resources, pick)
	end)
	ctx_log.try(function()
		await_import_universe(universe, session, universe_id, resources)
	end)
	ctx_log.try(function()
		await_import_products(product, session, universe_id, resources, pick)
	end)
	ctx_log.try(function()
		await_import_passes(pass, session, universe_id, resources, pick)
	end)
	ctx_log.try(function()
		await_import_configs(config, session, universe_id, resources)
	end)
	ctx_log.try(function()
		await_import_notifications(notification, session, universe_id, resources, pick)
	end)
	ctx_log.try(function()
		await_import_leaderboards(leaderboards, session, universe_id, resources)
	end)
	ctx_log.try(function()
		local place_ids = {}
		for key, lock in resources.lock.places do
			place_ids[key] = lock.place_id
		end
		await_import_matchmaking(matchmaking.with_places(place_ids), session, universe_id, resources)
	end)
end

-- module
return table.freeze {
	await_import_universe = await_import_universe,
	await_import_products = await_import_products,
	await_import_passes = await_import_passes,
	await_import_places = await_import_places,
	await_import_configs = await_import_configs,
	await_import_notifications = await_import_notifications,
	await_import_leaderboards = await_import_leaderboards,
	await_import_matchmaking = await_import_matchmaking,
	await_import_all = await_import_all,
}
