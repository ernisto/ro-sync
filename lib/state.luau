local serde = require '@lune/serde'
local tbl = require '@utils/tbl'
local yaml = require '@utils/yaml'

local asset = require '@lib/resources/asset'
local base = require '@lib/resources/base'
local config = require '@lib/resources/config'
local icon = require '@lib/resources/icon'
local leaderboards = require '@lib/resources/leaderboards'
local matchmaking = require '@lib/resources/matchmaking'
local notification = require '@lib/resources/notification'
local pass = require '@lib/resources/pass'
local place = require '@lib/resources/place'
local place_configuration = require '@lib/resources/place_configuration'
local product = require '@lib/resources/product'
local rekey = require '@lib/rekey'
local thumbnail = require '@lib/resources/thumbnail'
local universe = require '@lib/resources/universe'
local universe_configuration = require '@lib/resources/universe_configuration'

-- types
export type owner = base.owner
export type lock_file = base.lock_file
export type input_file = base.input_file
export type social_link = universe.social_link

export type input = {
	owner: owner,
	universe: universe.universe_input?,
	passes: { [string]: pass.pass_input },
	places: { [string]: place.place_input },
	products: { [string]: product.product_input },
	thumbnails: { thumbnail.thumbnail_input }?,
	icon: icon.icon_input?,
	configs: { [string]: config.config_input },
	notifications: { [string]: notification.notification_input },
	leaderboards: leaderboards.leaderboards_input?,
	matchmaking: matchmaking.matchmaking_input?,
	assets: asset.assets_input?,
}
-- state holding every field the extending file doesnt write itself: merged on load, written back on save
export type extends = { file: string, rbxstore: nil } | { rbxstore: rbxstore, file: nil }
export type rbxstore = { store: string, scope: string?, key: string, universe: number? }
export type lock = {
	universe_id: number,
	extends: extends?,
	owned: { [string]: true }?, -- fields written in the extending file, set when `extends` is
	inherited: { [string]: { [string]: true } }?, -- entries of owned maps that come from the extension
	extended: { [string]: true }?, -- fields the extension holds, nil when it holds none (it then takes them all)
	universe: universe.universe_lock?,
	passes: { [string]: pass.pass_lock },
	places: { [string]: place.place_lock },
	configs: { [string]: config.config_lock },
	notifications: { [string]: notification.notification_lock },
	leaderboards: leaderboards.leaderboards_lock?,
	matchmaking: matchmaking.matchmaking_lock?,
	products: { [string]: product.product_lock },
	thumbnails: { [string]: thumbnail.thumbnail_lock }, -- keyed by image hash
	icon: icon.icon_lock?,
	assets: asset.assets_lock?,
}
export type manifest = input

export type product = { key: string, lock: product.product_lock?, input: product.product_input }
export type pass = { key: string, lock: pass.pass_lock?, input: pass.pass_input }
export type thumbnail = { key: string, lock: thumbnail.thumbnail_lock?, input: thumbnail.thumbnail_input }
export type icon = { key: string, lock: icon.icon_lock?, input: icon.icon_input }
export type place = { key: string, lock: place.place_lock?, input: place.place_input }
export type universe = { key: string, lock: universe.universe_lock?, input: universe.universe_input }
export type config = { key: string, lock: config.config_lock?, input: config.config_input }
export type notification =
	{ key: string, lock: notification.notification_lock?, input: notification.notification_input }
export type leaderboards =
	{ key: string, lock: leaderboards.leaderboards_lock?, input: leaderboards.leaderboards_input }
export type matchmaking = { key: string, lock: matchmaking.matchmaking_lock?, input: matchmaking.matchmaking_input }
export type resources = {
	thumbnails: { thumbnail },
	icon: icon?,
	products: { product },
	places: { place },
	passes: { pass },
	universe: universe?,
	configs: { config },
	notifications: { notification },
	leaderboards: leaderboards?,
	matchmaking: matchmaking?,
	manifest: manifest,
	lock: lock,
}

-- constructors
local function create_input(owner: owner): manifest
	return { owner = owner, products = {}, passes = {}, places = {}, configs = {}, notifications = {} }
end
local function create_state(universe_id: number): lock
	return {
		universe_id = universe_id,
		products = {},
		passes = {},
		thumbnails = {},
		places = {},
		configs = {},
		notifications = {},
		assets = {},
	}
end

-- parsing
local function parse_manifest(content: buffer): manifest
	local data = serde.decode('yaml', content)
	base.req(data, 'table', 'manifest')
	base.check(data.version == 1, `unsupported manifest version {tostring(data.version)}`)
	base.validate_owner(data.owner, 'manifest.owner')

	data.products = base.string_map(data.products, 'manifest.products')
	for key, entry in data.products do
		product.parse_input(entry, `manifest.products.{key}`)
	end

	data.passes = base.string_map(data.passes, 'manifest.passes')
	for key, entry in data.passes do
		pass.parse_input(entry, `manifest.passes.{key}`)
	end

	if data.thumbnails ~= nil then
		data.thumbnails = base.list(data.thumbnails, 'manifest.thumbnails')
		for i, entry in data.thumbnails do
			thumbnail.parse_input(entry, `manifest.thumbnails[{i}]`)
		end
	end
	if data.icon ~= nil then icon.parse_input(data.icon, 'manifest.icon') end

	data.places = base.string_map(data.places, 'manifest.places')
	for key, entry in data.places do
		place.parse_input(entry, `manifest.places.{key}`)
	end

	if data.universe ~= nil then universe.parse_input(data.universe, 'manifest.universe') end

	data.configs = base.string_map(data.configs, 'manifest.configs')
	for key, entry in data.configs do
		config.parse_input(entry, `manifest.configs.{key}`)
	end

	data.notifications = base.string_map(data.notifications, 'manifest.notifications')
	for key, entry in data.notifications do
		notification.parse_input(entry, `manifest.notifications.{key}`)
	end

	if data.leaderboards ~= nil then leaderboards.parse_input(data.leaderboards, 'manifest.leaderboards') end
	if data.matchmaking ~= nil then matchmaking.parse_input(data.matchmaking, 'manifest.matchmaking') end

	if data.assets ~= nil then asset.parse_input(data.assets, 'manifest.assets') end
	return data
end
local function parse_extends(t: any)
	base.req(t, 'table', 'lock.extends')
	base.check((t.file == nil) ~= (t.rbxstore == nil), 'lock.extends must set exactly one of file/rbxstore')
	if t.file ~= nil then return base.req(t.file, 'string', 'lock.extends.file') end

	local store = t.rbxstore
	base.req(store, 'table', 'lock.extends.rbxstore')
	base.req(store.store, 'string', 'lock.extends.rbxstore.store')
	base.opt(store.scope, 'string', 'lock.extends.rbxstore.scope')
	base.req(store.key, 'string', 'lock.extends.rbxstore.key')
	base.opt(store.universe, 'number', 'lock.extends.rbxstore.universe')
end

local function parse_lock_data(data: any): lock
	base.req(data, 'table', 'lock')
	base.check(data.version == 1, `unsupported lock version {tostring(data.version)}`)
	base.opt(data.universe_id, 'number', 'lock.universe_id')

	if data.extends ~= nil then
		parse_extends(data.extends)
		data.owned = {}
		for key in data do
			data.owned[key] = true
		end
	end

	data.products = base.string_map(data.products, 'lock.products')
	for key, entry in data.products do
		product.parse_lock(entry, `lock.products.{key}`)
	end

	data.passes = base.string_map(data.passes, 'lock.passes')
	for key, entry in data.passes do
		pass.parse_lock(entry, `lock.passes.{key}`)
	end

	data.thumbnails = base.string_map(data.thumbnails, 'lock.thumbnails')
	for hash, entry in data.thumbnails do
		thumbnail.parse_lock(entry, `lock.thumbnails.{hash}`)
	end
	if data.icon ~= nil then
		base.req(data.icon, 'table', 'lock.icon')
		icon.parse_lock(data.icon, 'lock.icon')
	end

	data.places = base.string_map(data.places, 'lock.places')
	for key, entry in data.places do
		place.parse_lock(entry, `lock.places.{key}`)
	end

	if data.universe ~= nil then
		base.req(data.universe, 'table', 'lock.universe')
		universe.parse_lock(data.universe, 'lock.universe')
	end

	data.configs = base.string_map(data.configs, 'lock.configs')
	for key, entry in data.configs do
		config.parse_lock(entry, `lock.configs.{key}`, key)
	end

	data.notifications = base.string_map(data.notifications, 'lock.notifications')
	for key, entry in data.notifications do
		notification.parse_lock(entry, `lock.notifications.{key}`)
	end

	if data.leaderboards ~= nil then
		base.req(data.leaderboards, 'table', 'lock.leaderboards')
		leaderboards.parse_lock(data.leaderboards, 'lock.leaderboards')
	end
	if data.matchmaking ~= nil then
		base.req(data.matchmaking, 'table', 'lock.matchmaking')
		matchmaking.parse_lock(data.matchmaking, 'lock.matchmaking')
	end

	data.assets = asset.parse_lock(data.assets, 'lock.assets')
	return data
end
local function parse_lock(content: buffer): lock
	return parse_lock_data(serde.decode('yaml', content))
end

-- resource maps both files can hold entries of
local ENTRY_MAPS: { [string]: true } = {
	products = true,
	passes = true,
	places = true,
	configs = true,
	notifications = true,
	thumbnails = true,
	assets = true,
}

-- extended fields replace the ones the extending file doesnt own;
-- owned maps keep their entries and take the extension's other ones, which stay the extension's on save
local function merge_extended(lock: lock, raw: any)
	local shared: any = parse_lock_data(tbl.applied(raw or {}, { version = 1 }))
	local owned = lock.owned or {}
	local inherited: { [string]: { [string]: true } } = {}

	for key, value in shared do
		if key == 'version' or key == 'extends' or key == 'owned' then continue end
		if not owned[key] then
			(lock :: any)[key] = value
			continue
		end
		if not ENTRY_MAPS[key] then continue end

		local entries = (lock :: any)[key]
		inherited[key] = {}
		for entry_key, entry in value do
			if entries[entry_key] ~= nil then continue end
			entries[entry_key] = entry
			inherited[key][entry_key] = true
		end
	end
	lock.inherited = inherited

	local extended: { [string]: true } = {}
	for key in raw or {} do
		if key ~= 'version' then extended[key] = true end
	end
	lock.extended = if next(extended) then extended else nil
end

-- encoding
local function encode_manifest(data: manifest): string
	local out: any = tbl.applied(data, { version = 1 })

	out.thumbnails = data.thumbnails and (base.encode_map(data.thumbnails, thumbnail.encode_input) or {})
	out.icon = data.icon and icon.encode_input(data.icon)
	out.products = base.encode_map(data.products, product.encode_input)
	out.places = base.encode_map(data.places, place.encode_input)
	out.passes = base.encode_map(data.passes, pass.encode_input)
	out.configs = base.encode_map(data.configs, config.encode_input)
	out.notifications = base.encode_map(data.notifications or {}, notification.encode_input)
	out.leaderboards = data.leaderboards and leaderboards.encode_input(data.leaderboards)
	out.matchmaking = data.matchmaking and matchmaking.encode_input(data.matchmaking)

	if data.universe then
		local encoded = universe.encode_input(data.universe)
		out.universe = if next(encoded) == nil then nil else encoded
	end

	return yaml.encode(out)
end
local function encode_lock_data(data: lock): { [string]: any }
	local out: any = tbl.applied(data, { version = 1 })
	out.owned, out.inherited, out.extended = nil, nil, nil

	out.products = base.encode_map(data.products, product.encode_lock_entry)
	out.passes = base.encode_map(data.passes, pass.encode_lock_entry)
	out.thumbnails = base.encode_map(data.thumbnails, thumbnail.encode_lock_entry)
	out.places = base.encode_map(data.places, place.encode_lock_entry)
	out.configs = base.encode_map(data.configs, config.encode_lock_entry)
	out.notifications = if next(data.notifications or {}) then data.notifications else nil
	out.icon = if data.icon then icon.encode_lock_entry(data.icon) else nil
	out.assets = if data.assets and next(data.assets) then data.assets else nil
	return out
end
local function encode_lock(data: lock): string
	return yaml.encode(encode_lock_data(data))
end

-- (own fields, extended fields) of a lock with `extends`; owned maps share only their inherited entries,
-- so the extension gets updates of its entries but never new ones; fields it doesnt hold stay own
local function split_lock(data: lock): ({ [string]: any }, { [string]: any })
	local out = encode_lock_data(data)
	local owned, inherited, extended = data.owned or {}, data.inherited or {}, data.extended
	local own, shared = { version = 1, extends = out.extends }, { version = 1 }

	for key, value in out do
		if key == 'version' or key == 'extends' then continue end
		if not owned[key] and (not extended or extended[key]) then
			shared[key] = value
			continue
		end

		local from_extension = inherited[key]
		if not from_extension then
			own[key] = value
			continue
		end

		local mine, theirs = {}, {}
		for entry_key, entry in value do
			if from_extension[entry_key] then
				theirs[entry_key] = entry
			else
				mine[entry_key] = entry
			end
		end
		own[key] = mine
		shared[key] = theirs
	end
	return own, shared
end

-- resources
local function pull_entry(input: any, entry: any, fields: base.field_map?, configuration_fields: base.field_map?)
	if not entry then return end
	base.apply_declared(input, entry.input, fields)

	local configuration = input.configuration and entry.configuration
	if configuration then base.apply_declared(input.configuration, configuration.input, configuration_fields) end
end

-- cloud values land only on fields `manifest` declares, as reconcile does on the input
local function pull_declared(manifest: manifest, lock: lock)
	for key, input in manifest.products do
		pull_entry(input, lock.products[key])
	end
	for key, input in manifest.passes do
		pull_entry(input, lock.passes[key])
	end
	for key, input in manifest.configs do
		pull_entry(input, lock.configs[key])
	end
	for key, input in manifest.notifications do
		pull_entry(input, lock.notifications[key])
	end
	for key, input in manifest.places do
		pull_entry(input, lock.places[key], place.FIELDS, place_configuration.FIELDS)
	end
	if manifest.universe then
		pull_entry(manifest.universe, lock.universe, universe.FIELDS, universe_configuration.FIELDS)
	end
	if manifest.leaderboards then pull_entry(manifest.leaderboards, lock.leaderboards, leaderboards.FIELDS) end
	if manifest.matchmaking then pull_entry(manifest.matchmaking, lock.matchmaking, matchmaking.FIELDS) end
end

local function build_resources(inputs: manifest, locks: lock): resources
	rekey.orphans(inputs.products, locks.products, product.diff)
	rekey.orphans(inputs.places, locks.places, place.diff)
	rekey.orphans(inputs.passes, locks.passes, pass.diff)

	local universe_entry = inputs.universe and { key = 'universe', input = inputs.universe, lock = locks.universe }

	local places = {}
	for key, input in inputs.places do
		table.insert(places, { key = key, input = input, lock = locks.places[key] })
	end

	local products = {}
	for key, input in inputs.products do
		table.insert(products, { key = key, input = input, lock = locks.products[key] })
	end

	local passes = {}
	for key, input in inputs.passes do
		table.insert(passes, { key = key, input = input, lock = locks.passes[key] })
	end

	-- older manifests/locks predate configs
	inputs.configs = inputs.configs or {}
	locks.configs = locks.configs or {}

	local configs = {}
	for key, input in inputs.configs do
		config.arrange(input, locks.configs[key])
		table.insert(configs, { key = key, input = input, lock = locks.configs[key] })
	end

	inputs.notifications = inputs.notifications or {}
	locks.notifications = locks.notifications or {}
	rekey.orphans(inputs.notifications, locks.notifications, notification.diff)

	local notifications = {}
	for key, input in inputs.notifications do
		table.insert(notifications, { key = key, input = input, lock = locks.notifications[key] })
	end

	local leaderboards_entry = inputs.leaderboards
		and { key = 'leaderboards', input = inputs.leaderboards, lock = locks.leaderboards }
	local matchmaking_entry = inputs.matchmaking
		and { key = 'matchmaking', input = inputs.matchmaking, lock = locks.matchmaking }

	local thumbnails = {}
	for i, input in inputs.thumbnails or {} :: { thumbnail.thumbnail_input } do
		local lock = input.image_file and locks.thumbnails[input.image_file.hash]
		table.insert(thumbnails, { key = input.file or `thumbnail {i}`, input = input, lock = lock })
	end
	local icon_entry = inputs.icon and { key = 'icon', input = inputs.icon, lock = locks.icon }

	return {
		products = products,
		passes = passes,
		thumbnails = thumbnails,
		icon = icon_entry,
		places = places,
		universe = universe_entry,
		configs = configs,
		notifications = notifications,
		leaderboards = leaderboards_entry,
		matchmaking = matchmaking_entry,
		manifest = inputs,
		lock = locks,
	}
end

-- module
return table.freeze {
	parse_manifest = parse_manifest,
	parse_lock = parse_lock,

	create_input = create_input,
	create_state = create_state,

	encode_manifest = encode_manifest,
	encode_lock = encode_lock,
	split_lock = split_lock,
	merge_extended = merge_extended,
	build_resources = build_resources,
	pull_declared = pull_declared,

	diff_thumbnail = thumbnail.diff,
	diff_icon = icon.diff,
	diff_universe = universe.diff,
	diff_product = product.diff,
	diff_place = place.diff,
	diff_pass = pass.diff,
	diff_config = config.diff,

	mask_universe = universe.mask,
	mask_product = product.mask,
	mask_place = place.mask,
	mask_pass = pass.mask,
	mask_config = config.mask,
	mask_notification = notification.mask,
}
