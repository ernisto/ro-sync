local cloud = require '@pkg/ro_cloud'
local http = require '@utils/http'
local tbl = require '@utils/tbl'

local base = require './base'

local endpoints = cloud.matchmaking

-- defs
-- custom matchmaking of a universe. Names are the identity (unique in the universe), so no id is kept in the lock
-- https://create.roblox.com/docs/matchmaking/customize-matchmaking
export type matchmaking_input = { [string]: any, conflicts: { [string]: any } }
export type matchmaking_lock = { universe_id: number, input: { [string]: any } }
export type place_ids = { [string]: number } -- by manifest key

-- value of `places` for one that uses roblox's own configuration
local DEFAULT = 'default'

local DATA_TYPES = { 'Bool', 'Number', 'String' }
local VALUE_FIELDS: { [string]: string } = { Bool = 'boolValue', Number = 'numericValue', String = 'stringValue' }
local LUA_TYPES: { [string]: string } = { Bool = 'boolean', Number = 'number', String = 'string' }

local PLAYER_ATTRIBUTE: base.field_map = {
	type = { 'dataType', DATA_TYPES },
	default = { 'defaultValue', 'any' },
	data_store = { 'dataStoreName', 'string' },
	scope = { 'scope', 'string' },
	key_template = { 'keyTemplate', 'string' }, -- `{UserId}` stands for the player's id
	value_path = { 'valuePath', 'string' }, -- json path, for values that are tables
}
local SERVER_ATTRIBUTE: base.field_map = {
	type = { 'dataType', DATA_TYPES },
	default = { 'constant', 'any' },
	default_from = { 'playerAttributeReference', 'string' }, -- player attribute the server starts with
}
local WEIGHTS: base.field_map = {
	occupancy = { 'Occupancy', 'number' },
	age = { 'Age', 'number' },
	language = { 'Language', 'number' },
	latency = { 'Latency', 'number' },
	preferred_players = { 'PreferredPlayers', 'number' }, -- `Friends` in creator hub
	voice_chat = { 'VoiceChat', 'number' },
	device_type = { 'DeviceType', 'number' },
	play_history = { 'PlayHistory', 'number' },
	text_chat = { 'TextChat', 'number' },
}
local SIGNAL: base.field_map = {
	kind = {
		'customSignalType',
		{ 'PlayerCategorical', 'ServerCategorical', 'PlayerNumerical', 'ServerNumerical' },
	},
	weight = { 'weight', 'number' },
	description = { 'description', 'string' },
	attribute = { 'attribute', 'string' }, -- player attribute of Player* kinds, server attribute of Server* ones
	-- PlayerCategorical: gather players sharing the value or mix them
	distribution = { 'curveType', { 'Cluster', 'Diversify' } },
	aggregation = { 'aggregationFunction', { 'Average', 'Median', 'Sum' } }, -- PlayerNumerical
	max_difference = { 'maxRelevantDifference', 'number' }, -- *Numerical: scores 0 from there on
	-- what the server is compared to: a constant, else the joining player
	constant = { 'constantValue', 'any' },
	compare_to = { 'playerAttribute', 'string' }, -- Server*: the joining player's attribute
}
local CONFIGURATION: base.field_map = {
	weights = { 'signalWeights', 'table', WEIGHTS },
	signals = { 'customSignals', 'table', base.map_of(SIGNAL) },
}
local FIELDS: base.field_map = {
	player_attributes = { 'player_attributes', 'table', base.map_of(PLAYER_ATTRIBUTE) },
	server_attributes = { 'server_attributes', 'table', base.map_of(SERVER_ATTRIBUTE) },
	configurations = { 'configurations', 'table', base.map_of(CONFIGURATION) },
	places = { 'places', 'table', base.map_of(nil) }, -- { [place key]: configuration name }
}

local CURVES: { [string]: string } = { Cluster = 'PositiveLinear', Diversify = 'NegativeLinear' }
local SIGNAL_CONFIGS: { [string]: string } = {
	PlayerCategorical = 'playerCategoricalSignalConfiguration',
	ServerCategorical = 'serverCategoricalSignalConfiguration',
	PlayerNumerical = 'playerNumericalSignalConfiguration',
	ServerNumerical = 'serverNumericalSignalConfiguration',
}

-- validation
local function parse_fields(input: any, label: string)
	base.parse_mapped(input, FIELDS, label)

	for name, attribute in base.string_map(input.player_attributes, `{label}.player_attributes`) do
		base.validate_map(attribute, PLAYER_ATTRIBUTE, `{label}.player_attributes.{name}`)
	end
	for name, attribute in base.string_map(input.server_attributes, `{label}.server_attributes`) do
		base.validate_map(attribute, SERVER_ATTRIBUTE, `{label}.server_attributes.{name}`)
	end
	for name, configuration in base.string_map(input.configurations, `{label}.configurations`) do
		base.validate_map(configuration, CONFIGURATION, `{label}.configurations.{name}`)
		for signal_name, signal in base.string_map(configuration.signals, `{label}.configurations.{name}.signals`) do
			base.validate_map(signal, SIGNAL, `{label}.configurations.{name}.signals.{signal_name}`)
		end
	end
	for key, name in input.places or {} do
		base.req(name, 'string', `{label}.places.{key}`)
	end
end

local function check_default(attribute: any, label: string)
	base.check(attribute.type ~= nil, `{label}.type is required`)

	local expected = LUA_TYPES[attribute.type]
	base.check(
		attribute.default == nil or type(attribute.default) == expected,
		`{label}.default must be {expected} for type {attribute.type}, got {type(attribute.default)}`
	)
end

local function check_signal(signal: any, label: string)
	base.check(signal.kind ~= nil, `{label}.kind is required`)
	base.req(signal.attribute, 'string', `{label}.attribute`)
	base.check(signal.constant == nil or signal.compare_to == nil, `{label} sets both constant and compare_to`)

	if signal.kind == 'PlayerCategorical' then
		base.check(signal.distribution ~= nil, `{label}.distribution is required for {signal.kind}`)
		return
	end
	if string.match(signal.kind, 'Numerical$') then
		base.opt(signal.constant, 'number', `{label}.constant`)
		base.req(signal.max_difference, 'number', `{label}.max_difference`)
	else
		base.opt(signal.constant, 'string', `{label}.constant`)
	end
	if signal.kind == 'PlayerNumerical' then
		base.check(signal.aggregation ~= nil, `{label}.aggregation is required for {signal.kind}`)
		base.check(
			(signal.aggregation == 'Sum') == (signal.constant ~= nil),
			`{label}: aggregation Sum is compared to a constant, the others to the joining player`
		)
	else
		base.check(signal.constant ~= nil or signal.compare_to ~= nil, `{label} needs constant or compare_to`)
	end
end

local function parse_input(input: any, label: string)
	parse_fields(input, label)

	for name, attribute in input.player_attributes or {} do
		local at = `{label}.player_attributes.{name}`
		check_default(attribute, at)
		base.req(attribute.data_store, 'string', `{at}.data_store`)
		base.req(attribute.key_template, 'string', `{at}.key_template`)
	end
	for name, attribute in input.server_attributes or {} do
		local at = `{label}.server_attributes.{name}`
		check_default(attribute, at)
		base.check(
			(attribute.default == nil) ~= (attribute.default_from == nil),
			`{at} must set exactly one of default/default_from`
		)
	end
	for name, configuration in input.configurations or {} do
		base.check(name ~= DEFAULT, `{label}.configurations.{name}: reserved name`)
		for signal_name, signal in configuration.signals or {} do
			check_signal(signal, `{label}.configurations.{name}.signals.{signal_name}`)
		end
	end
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
type ids = { [string]: string } -- by name
type cloud_state = {
	data: { [string]: any },
	player_ids: ids,
	server_ids: ids,
	configuration_ids: ids,
}

local function key_of(map: { [string]: string }, value: string?): string?
	for key, v in map do
		if v == value then return key end
	end
	return nil
end

local function name_of(ids: ids, reference: any): string?
	return reference and key_of(ids, reference.id)
end

local function reference_to(ids: ids, name: string?, what: string): any
	if not name then return nil end
	return { id = ids[name] or error(`matchmaking has no {what} attribute '{name}'`, 0) }
end

local function value_from_api(value: any): any
	return value and value[VALUE_FIELDS[value.type]]
end

local function value_to_api(data_type: string, value: any): any
	return if value == nil then nil else { type = data_type, [VALUE_FIELDS[data_type]] = value }
end

local function player_attribute_from_api(raw: any): { [string]: any }
	local location = raw.attributeValueLocation or {}
	local out = base.from_api(PLAYER_ATTRIBUTE, tbl.applied(raw, location.dataStoreLocation or {}))
	out.default = value_from_api(raw.defaultValue)
	return out
end

local function player_attribute_to_api(attribute: { [string]: any }): any
	return {
		defaultValue = value_to_api(attribute.type, attribute.default),
		attributeValueLocation = {
			locationCase = 'DataStoreLocation',
			dataStoreLocation = {
				dataStoreName = attribute.data_store,
				scope = attribute.scope,
				keyTemplate = attribute.key_template,
				valuePath = attribute.value_path,
			},
		},
	}
end

local function server_attribute_from_api(raw: any, player_ids: ids): { [string]: any }
	local source = raw.defaultValue or {}
	return {
		type = raw.dataType,
		default = value_from_api(source.constant),
		default_from = name_of(player_ids, source.playerAttributeReference),
	}
end

local function server_attribute_to_api(attribute: { [string]: any }, player_ids: ids): any
	local from = attribute.default_from
	return {
		defaultValue = {
			sourceCase = if from then 'PlayerAttributeReference' else 'Constant',
			constant = if from then nil else value_to_api(attribute.type, attribute.default),
			playerAttributeReference = reference_to(player_ids, from, 'player'),
		},
	}
end

local function signal_from_api(raw: any, player_ids: ids, server_ids: ids): { [string]: any }?
	local field = SIGNAL_CONFIGS[raw.customSignalType]
	if not field then return nil end -- a kind this version doesnt know

	local config = raw[field] or {}
	local is_player = string.match(raw.customSignalType, '^Player') ~= nil
	local compares_player = string.match(config.comparisonType or '', 'ToPlayer$') ~= nil
	return {
		kind = raw.customSignalType,
		weight = raw.weight,
		description = raw.description,
		attribute = if is_player
			then name_of(player_ids, config.playerAttribute)
			else name_of(server_ids, config.serverAttribute),
		distribution = key_of(CURVES, config.curveType),
		aggregation = config.aggregation and config.aggregation.aggregationFunction,
		max_difference = config.maxRelevantDifference,
		constant = if compares_player then nil else config.constantValue,
		compare_to = if compares_player and not is_player then name_of(player_ids, config.playerAttribute) else nil,
	}
end

local function signal_to_api(name: string, signal: { [string]: any }, state: cloud_state): any
	local is_player = string.match(signal.kind, '^Player') ~= nil
	local comparison = if string.match(signal.kind, 'Numerical$') then 'AbsoluteDifferentTo' else 'EqualityTo'

	local config: any = {
		playerAttribute = reference_to(
			state.player_ids,
			if is_player then signal.attribute else signal.compare_to,
			'player'
		),
		serverAttribute = if is_player then nil else reference_to(state.server_ids, signal.attribute, 'server'),
		maxRelevantDifference = signal.max_difference,
		constantValue = signal.constant,
	}
	if signal.kind == 'PlayerCategorical' then
		config.curveType = CURVES[signal.distribution]
	else
		config.comparisonType = comparison .. (if signal.constant ~= nil then 'Constant' else 'Player')
	end
	if signal.aggregation then config.aggregation = { aggregationFunction = signal.aggregation } end

	return {
		name = name,
		weight = signal.weight or 1,
		description = signal.description,
		customSignalType = signal.kind,
		[SIGNAL_CONFIGS[signal.kind]] = config,
	}
end

-- api impl
type session = base.session
type universe_path = { universe_id: number }

local function read(session: session, universe: universe_path, place_ids: place_ids): cloud_state
	local path = { universe_id = universe.universe_id }
	local data: { [string]: any } = { player_attributes = {}, server_attributes = {}, configurations = {}, places = {} }
	local player_ids: ids, server_ids: ids, configuration_ids: ids = {}, {}, {}

	for _, raw in
		(http.call(endpoints.list_player_attributes, session, path, nil).playerAttributeSchema or {}) :: { any }
	do
		player_ids[raw.name] = raw.id
		data.player_attributes[raw.name] = player_attribute_from_api(raw)
	end
	for _, raw in
		(http.call(endpoints.list_server_attributes, session, path, nil).serverAttributeSchema or {}) :: { any }
	do
		server_ids[raw.name] = raw.id
		data.server_attributes[raw.name] = server_attribute_from_api(raw, player_ids)
	end

	for _, raw in (http.call(endpoints.list_configurations, session, path, nil).scoringConfigurations or {}) :: { any } do
		configuration_ids[raw.name] = raw.id

		local weights, signals = {}, {}
		for field, spec in WEIGHTS do
			local entry = (raw.signalWeights or {})[spec[1]]
			weights[field] = entry and entry.weight
		end
		for name, signal in raw.customSignals or {} do
			signals[name] = signal_from_api(signal, player_ids, server_ids)
		end
		data.configurations[raw.name] = { weights = weights, signals = signals }
	end

	local assigned = http.call(endpoints.list_places, session, path, nil).placeScoringConfigurations or {}
	for key, place_id in place_ids do
		local configuration = assigned[tostring(place_id)]
		data.places[key] = if configuration then configuration.name else DEFAULT
	end

	return { data = data, player_ids = player_ids, server_ids = server_ids, configuration_ids = configuration_ids }
end

local function push_attribute(
	session: session,
	universe_id: number,
	name: string,
	attribute: { [string]: any },
	changes: { [string]: any },
	id: string?,
	payload: any,
	create: any,
	update: any
)
	if id then
		base.check(
			changes.type == nil,
			`matchmaking attribute '{name}' already exists with another type, it cant change`
		)
		local body = tbl.applied(payload, { attributeId = id })
		http.call(update, session, { universe_id = universe_id, attribute_id = id }, body)
		return
	end
	local body = tbl.applied(payload, { universeId = universe_id, name = name, dataType = attribute.type })
	http.call(create, session, { universe_id = universe_id }, body)
end

local function push_configuration(
	session: session,
	universe_id: number,
	name: string,
	changes: { [string]: any },
	state: cloud_state
)
	local id = state.configuration_ids[name]
	local current = state.data.configurations[name] or { weights = {}, signals = {} }
	local wanted = base.merge_map(current, changes, CONFIGURATION)

	local weights = base.to_api(WEIGHTS, wanted.weights)
	if not id then
		local defaults = http.call(endpoints.get_default_weights, session, { universe_id = universe_id }, nil).weights
		weights = tbl.applied(defaults, weights)
		local created = http.call(endpoints.create_configuration, session, { universe_id = universe_id }, {
			universeId = universe_id,
			name = name,
			matchmakingSignalWeights = weights,
			customSignalWeights = {},
		})
		id = created.scoringConfiguration.id
		state.configuration_ids[name] = id
	end

	local reweighted = changes.weights ~= nil and state.data.configurations[name] ~= nil
	for signal_name, signal_changes in changes.signals or {} do
		local signal, exists = wanted.signals[signal_name], current.signals[signal_name] ~= nil
		if signal_changes.weight or not exists then reweighted = true end
		if exists and next(tbl.subtraction(signal_changes, { weight = true })) == nil then continue end

		-- the comparison is one or the other
		if signal_changes.compare_to then signal.constant = nil end
		if signal_changes.constant ~= nil then signal.compare_to = nil end

		local body = {
			scoringConfigurationId = id,
			signalConfiguration = signal_to_api(signal_name, signal, state),
		}
		if exists then
			local path =
				{ universe_id = universe_id, configuration_id = id, signal_name = cloud.web.encode(signal_name) }
			http.call(endpoints.update_signal, session, path, body)
		else
			http.call(endpoints.create_signal, session, { universe_id = universe_id, configuration_id = id }, body)
		end
	end

	-- the signal endpoints ignore `weight`, only the configuration sets it
	if not reweighted then return end
	local signal_weights = {}
	for signal_name, signal in wanted.signals do
		signal_weights[signal_name] = signal.weight or 1
	end
	http.call(endpoints.update_configuration, session, { universe_id = universe_id, configuration_id = id }, {
		scoringConfigurationId = id,
		name = name,
		matchmakingSignalWeights = weights,
		customSignalWeights = signal_weights,
	})
end

-- a step that raises leaves the previous ones applied: names are the identity, so the next run goes on from there
local function push(
	session: session,
	universe: universe_path,
	patch: { [string]: any },
	place_ids: place_ids
): { [string]: any }
	local universe_id = universe.universe_id
	local state = read(session, universe, place_ids)

	for name, changes in patch.player_attributes or {} do
		local wanted = base.merge_map(state.data.player_attributes[name] or {}, changes, PLAYER_ATTRIBUTE)
		local payload = player_attribute_to_api(wanted)
		local create, update = endpoints.create_player_attribute, endpoints.update_player_attribute
		push_attribute(session, universe_id, name, wanted, changes, state.player_ids[name], payload, create, update)
	end
	-- the ones just created are referenced by id from here on
	if patch.player_attributes then state = read(session, universe, place_ids) end

	for name, changes in patch.server_attributes or {} do
		local wanted = base.merge_map(state.data.server_attributes[name] or {}, changes, SERVER_ATTRIBUTE)
		if changes.default ~= nil then wanted.default_from = nil end
		local payload = server_attribute_to_api(wanted, state.player_ids)
		local create, update = endpoints.create_server_attribute, endpoints.update_server_attribute
		push_attribute(session, universe_id, name, wanted, changes, state.server_ids[name], payload, create, update)
	end
	if patch.server_attributes then state = read(session, universe, place_ids) end

	for name, changes in patch.configurations or {} do
		push_configuration(session, universe_id, name, changes, state)
	end

	for key, name in patch.places or {} do
		local place_id = place_ids[key] or error(`matchmaking.places.{key}: no such place in this universe`, 0)
		if name == DEFAULT then
			http.call(endpoints.reset_place, session, { universe_id = universe_id, place_id = place_id }, nil)
			continue
		end
		local id = state.configuration_ids[name] or error(`matchmaking has no configuration '{name}'`, 0)
		local body = { placeId = place_id, scoringConfigurationId = id }
		http.call(endpoints.set_place, session, { universe_id = universe_id }, body)
	end

	return read(session, universe, place_ids).data
end

-- module
local unsupported = {
	create = base.unsupported 'matchmaking is one resource per universe, it always exists',
	list = base.unsupported 'matchmaking is one resource per universe, nothing to list',
	delete = base.unsupported 'matchmaking isnt deleted by ro-sync, remove configurations in creator hub',
}

-- `places` is written by manifest key: get/update need the ids those have in the target universe
local function with_places(place_ids: place_ids)
	return table.freeze(tbl.applied(unsupported :: any, {
		FIELDS = FIELDS,
		diff = diff,

		get = function(session: session, universe: universe_path): { [string]: any }
			return read(session, universe, place_ids).data
		end,
		update = function(
			session: session,
			universe: universe_path,
			patch: { [string]: any }
		): ({ [string]: any }, string?)
			return push(session, universe, patch, place_ids)
		end,
	}))
end

return table.freeze {
	FIELDS = FIELDS,

	parse_input = parse_input,
	parse_lock = parse_lock,
	encode_input = base.encode_mapped,

	diff = diff,
	mask = base.mask,

	with_places = with_places,
}
