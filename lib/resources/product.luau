local cloud = require '@pkg/ro_cloud'
local ctx_log = require '@utils/ctx_log'
local http = require '@utils/http'
local pages = require '@utils/pages'
local tbl = require '@utils/tbl'

local base = require './base'
type input_file = base.input_file
type lock_file = base.lock_file
type api_file = base.api_file

-- defs
export type product_data<F = api_file> = {
	name: string,
	icon_file: F,
	price: number,
	description: string,
	is_for_sale: boolean,
	regional_pricing: boolean,
	store_page_enabled: boolean,
}
export type product_input = {
	name: string,
	icon: string?,
	icon_file: input_file?,
	price: number?,
	description: string?,
	is_for_sale: boolean?,
	regional_pricing: boolean?,
	store_page_enabled: boolean?,

	conflicts: { [string]: any },
	addons: { [string]: any }?,
}
export type product_lock = {
	universe_id: number,
	product_id: number,
	input: product_data<lock_file>,
}

-- validation
local function parse_input(p: any, label: string)
	base.req(p, 'table', label)
	base.req(p.name, 'string', `{label}.name`)
	base.opt(p.icon, 'string', `{label}.icon`)
	base.opt(p.price, 'number', `{label}.price`)
	base.opt(p.description, 'string', `{label}.description`)
	base.opt(p.is_for_sale, 'boolean', `{label}.is_for_sale`)
	base.opt(p.regional_pricing, 'boolean', `{label}.regional_pricing`)
	base.opt(p.store_page_enabled, 'boolean', `{label}.store_page_enabled`)

	base.opt(p.addons, 'table', `{label}.addons`)
	base.opt(p.conflicts, 'table', `{label}.conflicts`)
	p.conflicts = p.conflicts or {}
end

local function parse_lock(entry: any, label: string)
	base.req(entry.universe_id, 'number', `{label}.universe_id`)
	base.req(entry.product_id, 'number', `{label}.product_id`)

	parse_input(entry.input, `{label}.input`)
	entry.input.conflicts = nil
end

local function validate(input: product_input)
	if input.icon and not input.icon_file then ctx_log.warn(`couldnt find icon '{input.icon}'`) end
end

-- encoding
local function encode_input(product: product_input): product_input
	return tbl.subtraction(product, {
		icon_file = true,
		conflicts = next(product.conflicts) == nil or nil,
		addons = product.addons and next(product.addons) == nil or nil,
	})
end

local function encode_lock_entry(product: product_lock): product_lock
	local input = product.input
	local icon_file = base.lock_file_of(input.icon_file)

	return {
		universe_id = product.universe_id,
		product_id = product.product_id,
		input = tbl.applied(input, { icon_file = icon_file }),
	}
end

-- diff
local function diff(from: { [string]: any }, to: { [string]: any }): { [string]: any }
	local out = base.diff_fields(from, to, {
		'name',
		'price',
		'description',
		'is_for_sale',
		'regional_pricing',
		'store_page_enabled',
	})

	out.icon_file = base.diff_file(from.icon_file, to.icon_file)
	return out
end

-- api type
export type product_read = product_data & { universe_id: number, product_id: number }

local function from_api_result(data: cloud.product_data): product_read
	local price_info = data.priceInformation or {} :: any
	return {
		universe_id = data.universeId,
		product_id = data.productId,
		icon_file = { assetid = data.iconImageAssetId },
		name = data.name,
		price = price_info.defaultPriceInRobux,
		description = data.description,
		is_for_sale = data.isForSale,
		store_page_enabled = data.storePageEnabled,
		regional_pricing = table.find(price_info.enabledFeatures or {}, 'RegionalPricing') ~= nil,
	}
end

local function to_api_params(data: product_input): cloud.product_patch
	return {
		name = data.name,
		price = data.price,
		description = data.description,
		imageFile = data.icon_file and data.icon_file.content,
		isForSale = data.is_for_sale,
		isRegionalPricingEnabled = data.regional_pricing,
		storePageEnabled = data.store_page_enabled,
	}
end

local function to_product_lock(read: product_read, input: product_input): product_lock
	local data: any = {
		name = read.name,
		icon_file = {
			assetid = read.icon_file and read.icon_file.assetid,
			hash = input.icon_file and input.icon_file.hash,
		},
		price = read.price,
		description = read.description,
		is_for_sale = read.is_for_sale,
		regional_pricing = read.regional_pricing,
		store_page_enabled = read.store_page_enabled,
	}

	return { universe_id = read.universe_id, product_id = read.product_id, input = data }
end

-- api impl
type session = base.session
type product_path = { universe_id: number, product_id: number }
type universe_path = { universe_id: number }

local function update(session: session, product: product_path, patch: product_input): product_data
	http.call(cloud.product.update, session, product, to_api_params(patch))

	-- PATCH has no body: echo the applied patch
	local confirmed: any = tbl.subtraction(patch, { icon = true, icon_file = true, conflicts = true, addons = true })
	if patch.icon_file then confirmed.icon_file = { hash = patch.icon_file.hash } end
	return confirmed
end

-- cloud state for the lock input: identity lives on the lock itself
local function get(session: session, product: product_path): product_data
	local read = from_api_result(http.call(cloud.product.get, session, product, nil))
	return tbl.subtraction(read, { universe_id = true, product_id = true }) :: any
end

local function list(session: session, universe: universe_path): { product_read }
	local raws = pages.collect_async(function(token)
		local page = http.call(cloud.product.list, session, universe, nil, { pageToken = token })
		return page.developerProducts, page.nextPageToken
	end)

	local reads = {}
	for _, raw in raws do
		table.insert(reads, from_api_result(raw))
	end
	return reads
end

-- names are unique per universe (create 400s on a taken one): a product whose lock got lost is adopted and updated
local function create(session: session, game: universe_path, data: product_input): product_lock
	for _, read in list(session, game) do
		if read.name ~= data.name then continue end

		local path = { universe_id = read.universe_id, product_id = read.product_id }
		local confirmed = update(session, path, data)
		-- icon: the read keeps its asset id, to_product_lock takes the hash from data
		return to_product_lock(tbl.applied(read, tbl.subtraction(confirmed, { icon_file = true })), data)
	end

	local params: any = to_api_params(data)
	local result = from_api_result(http.call(cloud.product.create, session, { universe_id = game.universe_id }, params))

	return to_product_lock(result, data)
end

-- module
return table.freeze {
	parse_input = parse_input,
	parse_lock = parse_lock,
	validate = validate,

	encode_input = encode_input,
	encode_lock_entry = encode_lock_entry,

	diff = diff,
	mask = base.mask,

	stage = base.stage,

	create = create,
	get = get,
	update = update,
	list = list,
	delete = base.unsupported 'developer products cant be deleted through open cloud',
}
