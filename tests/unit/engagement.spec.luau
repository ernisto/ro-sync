local codegen = require '@lib/codegen'
local expect = require '@test/expect'
local import = require '@lib/import'
local leaderboards = require '@lib/resources/leaderboards'
local matchmaking = require '@lib/resources/matchmaking'
local notification = require '@lib/resources/notification'
local serde = require '@lune/serde'
local sm = require '@test/sync_mock'
local state = require '@lib/state'
local sync = require '@lib/sync'
local sync_logger = require '@lib/sync_logger'

local opts = sm.DEFAULT_OPTS
local PLACE_IDS = { start = 11, arena = 22 }

type call = { method: string, url: string, body: any }

-- helpers
-- answers `http.call` by `METHOD url-suffix` patterns, records what isnt a GET
local function with_cloud(
	respond: (method: string, url: string, body: any, query: any) -> any,
	body: () -> ()
): { call }
	local http = require '@utils/http'
	local real_call = http.call
	local writes: { call } = {}

	http.call = function(endpoint: any, _session, path: any, payload, query): any
		local url = string.gsub(endpoint.base, '{([%w_]+)}', function(name)
			return tostring(path[name])
		end)
		if endpoint.method ~= 'GET' then
			table.insert(writes, { method = endpoint.method, url = url, body = payload })
		end
		return respond(endpoint.method, url, payload, query)
	end :: any

	local ok, err = pcall(body :: any)
	http.call = real_call
	if not ok then error(err, 0) end
	return writes
end

local function single(input: any): any
	input.conflicts = input.conflicts or {}
	return { key = 'single', input = input, lock = nil }
end

-- in-memory configs repository
local function configs_cloud(published: { [string]: any })
	local draft
	return function(method: string, url: string, body: any): any
		expect.truthy(string.find(url, 'LeaderboardsConfig', 1, true), 'wrong repository')
		if string.match(url, '/full$') then
			local entries = {}
			for key, value in published do
				entries[key] = { value = value }
			end
			return { entries = entries }
		end
		if method == 'GET' then error('404 Not Found', 0) end
		if string.match(url, '/publish$') then
			for key, value in draft.entries do
				published[key] = value
			end
			return { configVersion = 1 }
		end
		draft = if type(body) == 'string' then serde.decode('json', body) else body
		return { draftHash = 'h' }
	end
end

-- in-memory matchmaking api
local function matchmaking_cloud(data: any): (string, string, any) -> any
	data = {
		players = data.players or {},
		servers = data.servers or {},
		configs = data.configs or {},
		places = data.places or {},
	}
	local ids = 0
	local function add(list: any, entry: any): any
		ids += 1
		entry.id = `id{ids}`
		table.insert(list, entry)
		return entry
	end
	local function find(list: any, id: string): any
		for _, entry in list do
			if entry.id == id then return entry end
		end
		error(`404 {id}`, 0)
	end
	local function merge(entry: any, body: any)
		for key, value in body do
			entry[key] = value
		end
		return {}
	end

	return function(method: string, full_url: string, body: any): any
		local url = string.match(full_url, '/matchmaking/(.*)$') :: string
		if method == 'GET' then
			if string.match(url, '^player%-attributes') then return { playerAttributeSchema = data.players } end
			if string.match(url, '^server%-attributes') then return { serverAttributeSchema = data.servers } end
			if string.match(url, 'default%-weights$') then return { weights = { Occupancy = 2, Latency = 3 } } end
			if string.match(url, '/places$') then
				local out = {}
				for place_id, id in data.places do
					out[place_id] = find(data.configs, id)
				end
				return { placeScoringConfigurations = out }
			end
			return { scoringConfigurations = data.configs }
		end

		local attribute_kind, attribute_id: any = string.match(url, '^(%a+)%-attribute/?(.*)$')
		if attribute_kind then
			local list = if attribute_kind == 'player' then data.players else data.servers
			if attribute_id == '' then return add(list, table.clone(body)) end
			return merge(find(list, attribute_id), body)
		end

		if url == 'scoring-configuration/place' then
			data.places[tostring(body.placeId)] = body.scoringConfigurationId
			return {}
		end
		local place_id = string.match(url, 'place/(%d+)$')
		if place_id then
			data.places[place_id] = nil
			return {}
		end

		local id, rest = string.match(url, '^scoring%-configuration/?([^/]*)(.*)$')
		if id ~= '' and rest ~= '' then
			-- like roblox, `weight` is ignored here
			local signals = find(data.configs, id :: string).customSignals
			local signal = table.clone(body.signalConfiguration)
			local previous = signals[signal.name]
			signal.weight = if previous then previous.weight else 0
			signals[signal.name] = signal
			return {}
		end

		local weights = {}
		for name, weight in body.matchmakingSignalWeights do
			weights[name] = { weight = weight, signalType = name }
		end
		if id ~= '' then
			local config = find(data.configs, id :: string)
			config.signalWeights = weights
			for name, weight in body.customSignalWeights do
				config.customSignals[name].weight = weight
			end
			return {}
		end
		return {
			scoringConfiguration = add(data.configs, { name = body.name, signalWeights = weights, customSignals = {} }),
		}
	end
end

local function make_matchmaking(): any
	return {
		player_attributes = {
			elo = { type = 'Number', default = 1000, data_store = 'elo', key_template = '{UserId}' },
		},
		server_attributes = {
			mode = { type = 'String', default = 'casual' },
			start_elo = { type = 'Number', default_from = 'elo' },
		},
		configurations = {
			ranked = {
				weights = { occupancy = 5 },
				signals = {
					['close skill'] = {
						kind = 'PlayerNumerical',
						attribute = 'elo',
						aggregation = 'Average',
						max_difference = 500,
						weight = 4,
					},
					is_ranked = { kind = 'ServerCategorical', attribute = 'mode', constant = 'ranked' },
				},
			},
		},
		places = { arena = 'ranked', start = 'default' },
	}
end

local run = {}

-- notifications
function run.notification_create_adopts_by_name()
	local writes = with_cloud(function(method, url, _, query)
		if string.match(url, 'list$') then
			-- two pages
			if query.Cursor then
				return {
					notificationStringConfigs = { { id = 'b', name = 'Crops', content = 'old' } },
					nextPageCursor = '',
				}
			end
			return { notificationStringConfigs = { { id = 'a', name = 'Other', content = 'x' } }, nextPageCursor = 'p2' }
		end
		if method == 'GET' then
			expect.eq(query.Id, 'b')
			return { id = 'b', name = 'Crops', content = 'new' }
		end
		return {}
	end, function()
		local input: any = { name = 'Crops', content = 'new', conflicts = {} }
		local lock = notification.create(nil :: any, { universe_id = 1 }, input)
		expect.eq(lock.notification_id, 'b')
		expect.eq(lock.input.content, 'new')
	end)
	expect.eq(#writes, 1)
	expect.eq(writes[1].body.id, 'b')
end

function run.notification_is_created_and_generated_with_string_id()
	local writes = with_cloud(function(_, url)
		return if string.match(url, 'list$') then { notificationStringConfigs = {} } else { id = 'uuid-1' }
	end, function()
		local input: any = { name = 'Crops', content = 'Ready!', conflicts = {} }
		local lock: any = state.create_state(1)
		lock.notifications.crops = notification.create(nil :: any, { universe_id = 1 }, input)
		lock.notifications.pending = notification.stage(input, nil)

		local code = codegen.generate(lock)
		expect.truthy((string.find(code, 'notification_id: string', 1, true)))
		expect.truthy((string.find(code, 'crops = { notification_id = "uuid-1"', 1, true)))
		expect.truthy((string.find(code, 'pending = { notification_id = "-1"', 1, true)))
	end)
	expect.eq(writes[1].body.universeId, 1)
end

-- leaderboards
function run.leaderboards_push_publishes_once_and_settles()
	local published =
		{ other = { leaderboard_name = 'Wins', unit = 'wins', ordered_data_store = { name = 'wins' } } } :: any
	local input = {
		active = 'kills',
		boards = { kills = { name = 'Kills', unit = 'kills', data_store = 'kills_v1' } },
	}
	local resource = single(input)

	-- the last diff is what gets logged as pushed
	local applied: any
	local api: any = table.clone(leaderboards :: any)
	api.diff = function(from, to)
		applied = leaderboards.diff(from, to)
		return applied
	end

	local writes = with_cloud(configs_cloud(published), function()
		resource.lock = sync.await_reconcile(api, resource, opts)
	end)
	expect.eq(#writes, 2) -- draft + publish
	expect.eq(applied.boards.kills.unit, 'kills', 'pushed changes are reported')
	expect.eq(published.leaderboard_config_kills.ordered_data_store.name, 'kills_v1')
	expect.eq(published.leaderboard_config_kills.ordered_data_store.key_mapping_template, 'Player_{UserId}')
	expect.eq(published.leaderboard_config_kills.scope, 'global')
	expect.eq(published['meta::active_leaderboards'][1], 'leaderboard_config_kills')
	expect.eq(published.other.unit, 'wins', 'undeclared boards stay')

	writes = with_cloud(configs_cloud(published), function()
		sync.await_reconcile(leaderboards, resource, opts)
	end)
	expect.eq(#writes, 0)
end

function run.leaderboards_none_sends_an_empty_list()
	local published = { ['meta::active_leaderboards'] = { 'leaderboard_config_kills' } } :: any
	local writes = with_cloud(configs_cloud(published), function()
		leaderboards.update(nil :: any, { universe_id = 1 }, { active = 'none' })
	end)
	expect.eq(writes[1].body, '{"entries":{"meta::active_leaderboards":[]}}')
end

function run.leaderboards_partial_change_keeps_the_board()
	local published = {
		leaderboard_config_kills = {
			leaderboard_name = 'Kills',
			unit = 'kills',
			scope = 'season1',
			ordered_data_store = { name = 'a', key_mapping_template = 'u_{UserId}' },
		},
	} :: any
	with_cloud(configs_cloud(published), function()
		leaderboards.update(nil :: any, { universe_id = 1 }, { boards = { kills = { data_store = 'b' } } })
	end)
	expect.eq(published.leaderboard_config_kills.ordered_data_store.name, 'b')
	expect.eq(published.leaderboard_config_kills.ordered_data_store.key_mapping_template, 'u_{UserId}')
	expect.eq(published.leaderboard_config_kills.scope, 'season1')
end

function run.leaderboards_validates_active()
	local boards = { kills = { name = 'Kills', unit = 'k', data_store = 'd' } }
	expect.truthy(pcall(leaderboards.parse_input, { active = 'none' }, 'l'))
	expect.truthy(pcall(leaderboards.parse_input, { active = 'kills', boards = boards }, 'l'))
	expect.falsy(pcall(leaderboards.parse_input, { active = 'wins', boards = boards }, 'l'))
	expect.falsy(pcall(leaderboards.parse_input, { boards = { kills = { name = 'Kills' } } }, 'l'))
end

-- matchmaking
function run.matchmaking_pushes_in_order_and_settles()
	local data: any = { players = {}, servers = {}, configs = {}, places = {} }
	local respond = matchmaking_cloud(data)
	local api = matchmaking.with_places(PLACE_IDS)
	local input = make_matchmaking()
	matchmaking.parse_input(input, 'm')
	local resource = single(input)

	local writes = with_cloud(respond, function()
		resource.lock = sync.await_reconcile(api, resource, opts)
	end)

	local elo_id, mode_id = data.players[1].id, nil
	for _, attribute in data.servers do
		if attribute.name == 'mode' then
			mode_id = attribute.id
		else
			expect.eq(attribute.defaultValue.playerAttributeReference.id, elo_id)
		end
	end
	local config = data.configs[1]
	expect.eq(config.signalWeights.Occupancy.weight, 5)
	expect.eq(config.signalWeights.Latency.weight, 3, 'roblox default kept')
	expect.eq(config.customSignals['close skill'].weight, 4)
	expect.eq(config.customSignals.is_ranked.weight, 1, 'default')

	local skill = config.customSignals['close skill'].playerNumericalSignalConfiguration
	expect.eq(skill.playerAttribute.id, elo_id)
	expect.eq(skill.comparisonType, 'AbsoluteDifferentToPlayer')
	local ranked = config.customSignals.is_ranked.serverCategoricalSignalConfiguration
	expect.eq(ranked.serverAttribute.id, mode_id)
	expect.eq(ranked.comparisonType, 'EqualityToConstant')
	expect.eq(data.places['22'], config.id)
	expect.eq(writes[#writes].body.placeId, 22, 'places come last')

	writes = with_cloud(respond, function()
		sync.await_reconcile(api, resource, opts)
	end)
	expect.eq(#writes, 0, 'second sync has nothing to push')
	matchmaking.parse_lock(resource.lock, 'lock')
end

function run.matchmaking_updates_only_what_changed()
	local respond = matchmaking_cloud {}
	local api = matchmaking.with_places(PLACE_IDS)
	local resource = single(make_matchmaking())
	with_cloud(respond, function()
		resource.lock = sync.await_reconcile(api, resource, opts)
	end)

	resource.input.configurations.ranked.signals['close skill'].weight = 9
	resource.input.places.arena = 'default'
	local writes = with_cloud(respond, function()
		resource.lock = sync.await_reconcile(api, resource, opts)
	end)
	expect.eq(#writes, 2)
	expect.eq(writes[1].method, 'PATCH')
	expect.eq(writes[1].body.customSignalWeights['close skill'], 9)
	expect.eq(writes[1].body.customSignalWeights.is_ranked, 1)
	expect.eq(writes[1].body.matchmakingSignalWeights.Occupancy, 5)
	expect.eq(writes[2].method, 'DELETE')
	expect.eq(resource.lock.input.places.arena, 'default')
end

function run.matchmaking_signal_edit_keeps_its_weight()
	local data: any = { configs = {} }
	local respond = matchmaking_cloud(data)
	local api = matchmaking.with_places(PLACE_IDS)
	local resource = single(make_matchmaking())
	local writes = with_cloud(respond, function()
		resource.lock = sync.await_reconcile(api, resource, opts)
		resource.input.configurations.ranked.signals['close skill'].max_difference = 50
		sync.await_reconcile(api, resource, opts)
	end)
	local last = writes[#writes]
	expect.truthy((string.match(last.url, '/signals/close%%20skill$')), last.url)
	expect.eq(last.body.signalConfiguration.playerNumericalSignalConfiguration.maxRelevantDifference, 50)
	expect.eq(data.configs[1].customSignals['close skill'].weight, 4)
end

function run.matchmaking_attribute_type_cant_change()
	local respond = matchmaking_cloud {}
	local api = matchmaking.with_places(PLACE_IDS)
	with_cloud(respond, function()
		local create: any = { server_attributes = { mode = { type = 'String', default = 'a' } } }
		api.update(nil, { universe_id = 1 }, create)
		local change: any = { server_attributes = { mode = { type = 'Number', default = 1 } } }
		expect.falsy(pcall(api.update, nil, { universe_id = 1 }, change))
	end)
end

function run.matchmaking_validates()
	local function parses(edit: (any) -> ()): boolean
		local input = make_matchmaking()
		edit(input)
		return (pcall(matchmaking.parse_input, input, 'm'))
	end
	expect.truthy(parses(function() end))
	expect.falsy(parses(function(input)
		input.player_attributes.elo.default = 'high'
	end))
	expect.falsy(parses(function(input)
		input.server_attributes.mode.default_from = 'elo'
	end))
	expect.falsy(parses(function(input)
		input.configurations.ranked.signals['close skill'].aggregation = 'Sum' -- needs a constant
	end))
	expect.falsy(parses(function(input)
		input.configurations.ranked.signals.is_ranked.constant = nil
	end))
	expect.falsy(parses(function(input)
		input.configurations.ranked.weights.occupancy = 'a lot'
	end))
end

function run.a_failed_first_fetch_counts_as_an_error()
	local manifest: any = state.create_input { group = 1 }
	manifest.leaderboards = { active = 'none', conflicts = {} }
	local before = sync_logger.summary.errors
	with_cloud(function()
		error('403 Scope not authorized.', 0)
	end, function()
		sync.await_reconcile_all(state.build_resources(manifest, state.create_state(1)), opts :: any)
	end)
	local counted = sync_logger.summary.errors - before
	sync_logger.summary.errors = before
	expect.eq(counted, 1)
end

-- import and files
function run.import_adopts_undeclared_entries()
	local published = {
		leaderboard_config_wins = {
			leaderboard_name = 'Wins',
			unit = 'w',
			scope = 'global',
			ordered_data_store = { name = 'wins' },
		},
	} :: any
	local resources: any = state.build_resources(state.create_input { group = 1 }, state.create_state(1))
	local function import_boards()
		with_cloud(configs_cloud(published), function()
			import.await_import_leaderboards(leaderboards, nil :: any, 1, resources)
		end)
	end

	import_boards()
	expect.eq(resources.manifest.leaderboards.boards.wins.data_store, 'wins')
	expect.eq(resources.manifest.leaderboards.active, nil, 'nothing active')

	resources.manifest.leaderboards.boards.wins.unit = 'mine'
	import_boards()
	expect.eq(resources.manifest.leaderboards.boards.wins.unit, 'mine', 'declared entries stay')

	local empty: any = state.build_resources(state.create_input { group = 1 }, state.create_state(1))
	with_cloud(configs_cloud {}, function()
		import.await_import_leaderboards(leaderboards, nil :: any, 1, empty)
	end)
	expect.eq(empty.manifest.leaderboards, nil)
end

function run.manifest_and_lock_round_trip()
	local manifest: any = state.create_input { group = 1 }
	manifest.notifications.crops = { name = 'Crops', content = 'Ready!', conflicts = {} }
	manifest.leaderboards = { active = 'none', conflicts = {} }
	manifest.matchmaking = make_matchmaking()
	manifest.matchmaking.conflicts = {}

	local parsed: any = state.parse_manifest(buffer.fromstring(state.encode_manifest(manifest)))
	expect.eq(parsed.notifications.crops.content, 'Ready!')
	expect.eq(parsed.leaderboards.active, 'none')
	expect.eq(parsed.matchmaking.configurations.ranked.signals['close skill'].weight, 4)

	local lock: any = state.create_state(1)
	lock.notifications.crops =
		{ universe_id = 1, notification_id = 'x', input = { name = 'Crops', content = 'Ready!' } }
	lock.matchmaking = { universe_id = 1, input = make_matchmaking() }
	local parsed_lock: any = state.parse_lock(buffer.fromstring(state.encode_lock(lock)))
	expect.eq(parsed_lock.notifications.crops.notification_id, 'x')
	expect.eq(parsed_lock.matchmaking.input.places.arena, 'ranked')
end

return run
