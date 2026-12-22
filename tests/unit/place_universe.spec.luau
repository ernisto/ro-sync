local expect = require '@test/expect'
local mock = require '@test/mock'
local serde = require '@lune/serde'
local sm = require '@test/sync_mock'
local state = require '@lib/state'
local sync = require '@lib/sync'

local base = require '@lib/resources/base'
local place_configuration = require '@lib/resources/place_configuration'
local universe_configuration = require '@lib/resources/universe_configuration'

local HASH_A = string.rep('a', 64)
local HASH_B = string.rep('b', 64)

local opts = sm.DEFAULT_OPTS

-- tests
local run = {}

function run.place_pushes_settings_change()
	local input = sm.make_place_input { display_name = 'New Name' }
	local prev = sm.make_place_lock(sm.make_place_input())

	local api = sm.make_place_api()

	sync.await_reconcile(api, sm.make_place(input, prev), opts)

	expect.eq(api.update.call_count, 1)
	expect.eq(api.update.calls[1][3].display_name, 'New Name')
end

function run.place_skips_when_unchanged()
	local input = sm.make_place_input()
	local prev = sm.make_place_lock(sm.make_place_input())

	local api = sm.make_place_api(nil, { 'create', 'get', 'update' })

	sync.await_reconcile(api, sm.make_place(input, prev), opts)
end

function run.place_records_settings_conflict()
	local input = sm.make_place_input { display_name = 'Local Name' }
	local prev = sm.make_place_lock(sm.make_place_input())

	local api = sm.make_place_api { display_name = 'Cloud Name' }

	sync.await_reconcile(api, sm.make_place(input, prev), opts)
	expect.truthy(input.conflicts.display_name, 'display_name conflict should be recorded')
end

function run.place_creates_when_no_lock()
	local file = sm.make_asset_file(HASH_A)
	local input = sm.make_place_input { file = 'game.rbxl', asset_file = file }

	local api = sm.make_place_api(nil, { 'get', 'update' })
	api.create = mock.fn(function(_, opts, place)
		return {
			universe_id = opts.universe_id,
			place_id = sm.PLACE_ID,
			input = {
				display_name = place.display_name,
				description = place.description,
				server_size = place.server_size,
				asset_file = { hash = place.asset_file.hash },
			},
		}
	end)

	local lock = sync.await_reconcile(api, sm.make_place(input, nil), opts)

	expect.eq(api.create.call_count, 1)
	expect.eq(lock.place_id, sm.PLACE_ID)

	local asset_file = assert(lock.input.asset_file, 'lock should keep the asset_file')
	expect.eq(asset_file.hash, HASH_A)
	expect.falsy(asset_file.content, 'lock should not retain the uploaded file content')
end

function run.place_creates_without_file()
	local input = sm.make_place_input()

	local api = sm.make_place_api(nil, { 'get', 'update' })
	api.create = mock.fn(function(_, opts)
		return { universe_id = opts.universe_id, place_id = sm.PLACE_ID, input = {} }
	end)

	local lock = sync.await_reconcile(api, sm.make_place(input, nil), opts)
	expect.eq(api.create.call_count, 1)
	expect.eq(lock.place_id, sm.PLACE_ID)
end

function run.place_file_pushed_when_hash_differs()
	local new_file = sm.make_asset_file(HASH_B)
	local input = sm.make_place_input { file = 'game.rbxl', asset_file = new_file }
	local prev = sm.make_place_lock(sm.make_place_input { asset_file = sm.make_asset_file(HASH_A) })

	local api = sm.make_place_api()

	sync.await_reconcile(api, sm.make_place(input, prev), opts)
	expect.eq(api.update.calls[1][3].asset_file, new_file)
end

function run.place_file_noop_when_hash_matches()
	local input = sm.make_place_input { file = 'game.rbxl', asset_file = sm.make_asset_file(HASH_A) }
	local prev = sm.make_place_lock(sm.make_place_input { asset_file = sm.make_asset_file(HASH_A) })

	local api = sm.make_place_api(nil, { 'create', 'get', 'update' })

	sync.await_reconcile(api, sm.make_place(input, prev), opts)
end

function run.place_file_never_conflicts()
	local new_file = sm.make_asset_file(HASH_B)
	local input = sm.make_place_input { file = 'game.rbxl', asset_file = new_file }
	local prev = sm.make_place_lock(sm.make_place_input { asset_file = sm.make_asset_file(HASH_A) })

	local api = sm.make_place_api { description = 'Cloud edit' }

	sync.await_reconcile(api, sm.make_place(input, prev), opts)

	expect.falsy(next(input.conflicts), 'file vs settings should not conflict')
	expect.eq(api.update.calls[1][3].asset_file, new_file) -- file still pushed
	expect.eq(input.description, 'Cloud edit') -- cloud settings pulled in
end

function run.universe_pushes_flag_change()
	local input = sm.make_universe_input { desktop = false }
	local prev = sm.make_universe_lock(sm.make_universe_input())

	local api = sm.make_universe_api()

	sync.await_reconcile(api, sm.make_universe(input, prev), opts)
	expect.eq(api.update.calls[1][3].desktop, false)
end

function run.universe_detects_social_link_change()
	local input = sm.make_universe_input { discord = { uri = 'https://discord.gg/x' } }
	local prev = sm.make_universe_lock(sm.make_universe_input())

	local api = sm.make_universe_api()

	sync.await_reconcile(api, sm.make_universe(input, prev), opts)
	expect.eq(api.update.calls[1][3].discord.uri, 'https://discord.gg/x')
end

function run.universe_pull_only_updates_declared_nested_fields()
	local input = sm.make_universe_input { facebook = { title = 'fb' } }
	local prev = sm.make_universe_lock(sm.make_universe_input { facebook = { title = 'fb' } })

	local api = sm.make_universe_api { facebook = { title = 'fb2', uri = 'https://x' }, voice_chat_enabled = true }

	sync.await_reconcile(api, sm.make_universe(input, prev), opts)
	expect.eq(input.facebook.title, 'fb2')
	expect.eq(input.facebook.uri, nil)
	expect.eq(input.voice_chat_enabled, nil)
end

function run.configuration_pull_only_updates_declared_nested_fields()
	local child = sm.make_configuration(
		{ avatar_min_scales = { height = 0.9 } },
		{ universe_id = 1, input = { avatar_min_scales = { height = 0.9 } } }
	)
	local api = sm.make_configuration_api(
		universe_configuration,
		{ avatar_min_scales = { height = 1, width = 1 }, studio_access_to_apis_allowed = true }
	)

	sync.await_reconcile(api, child, opts)
	expect.eq(child.input.avatar_min_scales.height, 1)
	expect.eq(child.input.avatar_min_scales.width, nil)
	expect.eq(child.input.studio_access_to_apis_allowed, nil)
end

function run.pull_declared_skips_undeclared_fields_and_resources()
	local manifest: any = state.create_input { group = 1 }
	manifest.passes.vip = { name = 'VIP', price = 100, icon = 'crown.png', conflicts = {} }
	manifest.places.start = {
		display_name = 'Game',
		file = 'start.rbxl',
		configuration = { allow_copying = false },
		conflicts = {},
	}

	local lock: any = state.create_state(1)
	lock.passes.vip = { pass_id = 2, input = { name = 'VIP', price = 200, is_for_sale = false } }
	lock.passes.other = { pass_id = 3, input = { name = 'Other', price = 1 } }
	lock.places.start = {
		place_id = 4,
		input = { display_name = 'Game 2', server_size = 50 },
		configuration = { input = { allow_copying = true, social_slot_type = 'Automatic' } },
	}

	state.pull_declared(manifest, lock)

	expect.eq(manifest.passes.vip.price, 200)
	expect.eq(manifest.passes.vip.is_for_sale, nil, 'no new fields')
	expect.eq(manifest.passes.vip.icon, 'crown.png', 'local-only fields stay')
	expect.eq(manifest.passes.other, nil, 'no new resources')
	expect.eq(manifest.places.start.display_name, 'Game 2')
	expect.eq(manifest.places.start.server_size, nil)
	expect.eq(manifest.places.start.file, 'start.rbxl')
	expect.eq(manifest.places.start.configuration.allow_copying, true)
	expect.eq(manifest.places.start.configuration.social_slot_type, nil, 'no new configuration fields')
end

function run.unmapped_table_fields_are_pulled_whole()
	local input: any = { audiences = { a = 1 }, conflicts = {} }
	base.apply_declared(input, { audiences = { a = 1, b = 2 } }, universe_configuration.FIELDS)
	expect.eq(input.audiences.b, 2)
end

function run.universe_records_conflict()
	local input = sm.make_universe_input { private_server_price = 100 }
	local prev = sm.make_universe_lock(sm.make_universe_input())

	local api = sm.make_universe_api { private_server_price = 200 }

	sync.await_reconcile(api, sm.make_universe(input, prev), opts)
	expect.truthy(input.conflicts.private_server_price, 'price conflict should be recorded')
end

function run.universe_baselines_from_cloud_without_lock()
	local input = sm.make_universe_input { desktop = false }

	local api = sm.make_universe_api()

	local lock = sync.await_reconcile(api, sm.make_universe(input, nil), opts)

	expect.eq(lock.universe_id, sm.UNIVERSE_ID)
	expect.eq(api.update.calls[1][3].desktop, false) -- manifest change pushed against pulled baseline
end

function run.unsupported_create_still_baselines_from_cloud()
	local api = sm.make_universe_api()
	api.create = base.unsupported 'no create'

	local lock = sync.await_reconcile(api, sm.make_universe(sm.make_universe_input(), nil), opts)

	expect.eq(lock.universe_id, sm.UNIVERSE_ID, 'baselined from get, not created')
	expect.falsy(base.supports(api.create))
	expect.truthy(base.supports(api.get))
end

-- configuration sub-resources
local function universe_config_lock(input: { [string]: any }): any
	return { universe_id = sm.UNIVERSE_ID, input = input }
end

function run.universe_configuration_accepted_push_updates_lock()
	local api = sm.make_configuration_api(universe_configuration, { price = 0 })
	local resource = sm.make_configuration({ price = 100 }, universe_config_lock { price = 0 })

	local lock = sync.await_reconcile(api, resource, opts)
	expect.eq(lock.input.price, 100)
end

function run.universe_configuration_dropped_push_keeps_lock_in_sync()
	local api = sm.make_configuration_api(universe_configuration, { price = 0 })
	local cloud = api.get()
	api.update = mock.fn(function()
		return cloud -- price refused (e.g. not for-sale)
	end)

	local resource = sm.make_configuration({ price = 100 }, universe_config_lock { price = 0 })
	local lock = sync.await_reconcile(api, resource, opts)

	expect.eq(api.update.calls[1][3].price, 100) -- we did push 100
	expect.eq(lock.input.price, 0) -- but lock reflects the dropped result
end

-- no echo from update (returns nothing applied) → lock follows the cloud state
function run.universe_configuration_no_echo_keeps_lock_at_cloud_value()
	local api = sm.make_configuration_api(universe_configuration, { price = 0 })
	api.update = mock.fn(function()
		return {}
	end)

	local resource = sm.make_configuration({ price = 100 }, universe_config_lock { price = 0 })
	expect.eq(sync.await_reconcile(api, resource, opts).input.price, 0)
end

function run.universe_configuration_pushes_avatar_scales()
	local api = sm.make_configuration_api(universe_configuration, {})
	local scales = { height = 1.05, body_type = 0.5 }
	local resource = sm.make_configuration({ avatar_min_scales = scales }, universe_config_lock {})

	sync.await_reconcile(api, resource, opts)
	expect.eq(api.update.calls[1][3].avatar_min_scales, scales)
end

-- place: cloud drops a refused setting → lock follows the applied result
function run.place_configuration_dropped_push_keeps_lock_in_sync()
	local api = sm.make_configuration_api(place_configuration, { allow_copying = false })
	local cloud = api.get()
	api.update = mock.fn(function()
		return cloud -- refused
	end)

	local prev = { universe_id = sm.UNIVERSE_ID, place_id = sm.PLACE_ID, input = { allow_copying = false } }
	local lock = sync.await_reconcile(api, sm.make_configuration({ allow_copying = true }, prev), opts)

	expect.eq(api.update.calls[1][3].allow_copying, true) -- pushed true
	expect.eq(lock.input.allow_copying, false) -- but cloud kept false
end

-- no lock yet: baseline from cloud at the parent's identity, keep that identity in the new lock
function run.place_configuration_baselines_at_parent_path()
	local api = sm.make_configuration_api(place_configuration, { allow_copying = false })
	local path = { universe_id = sm.UNIVERSE_ID, place_id = sm.PLACE_ID }

	local lock = sync.await_reconcile(api, sm.make_configuration({ allow_copying = true }, nil, path), opts)

	expect.eq(api.get.calls[1][2], path)
	expect.eq(lock.place_id, sm.PLACE_ID)
	expect.eq(api.update.calls[1][3].allow_copying, true)
end

-- mapping
function run.configuration_maps_nested_fields_to_api()
	local patch = {
		avatar_min_scales = { body_type = 0.5 },
		permissions = { client_teleport_allowed = false },
	}
	local api = base.to_api(universe_configuration.FIELDS, patch)

	expect.eq(api.universeAvatarMinScales.bodyType, 0.5)
	expect.eq(api.permissions.IsClientTeleportAllowed, false)
	expect.eq(base.from_api(universe_configuration.FIELDS, api).avatar_min_scales.body_type, 0.5)
end

function run.configuration_enums_accept_only_their_names()
	universe_configuration.parse_input({ collision_type = 'OuterBox' }, 'c')
	expect.falsy(pcall(universe_configuration.parse_input, { collision_type = 'Box' }, 'c'))
	expect.falsy(pcall(universe_configuration.parse_input, { collision_type = 1 }, 'c'))
end

function run.avatar_overrides_keyed_by_asset_type()
	local overrides = { face = { asset_id = 7, player_choice = true }, asset_type_99 = { asset_id = 8 } }

	local api
	local confirmed = mock.with_http(function(_, _, body)
		api = body
		return body -- PATCH echoes the applied fields
	end, function()
		local patch: any = { avatar_asset_overrides = overrides, conflicts = {} }
		return universe_configuration.update(nil :: any, { universe_id = sm.UNIVERSE_ID }, patch)
	end)

	local by_type = {}
	for _, o in api.universeAvatarAssetOverrides do
		by_type[o.assetTypeID] = o
	end
	expect.eq(by_type[18].assetID, 7)
	expect.eq(by_type[18].isPlayerChoice, true)
	expect.eq(by_type[99].isPlayerChoice, false)

	local back = confirmed.avatar_asset_overrides
	expect.eq(back.face.asset_id, 7)
	expect.eq(back.asset_type_99.asset_id, 8)

	expect.falsy(pcall(function()
		universe_configuration.parse_input({ avatar_asset_overrides = { hat = { asset_id = 1 } } }, 'c')
	end))
end

-- cloud holding `state`, answering like the v2 PATCH: applies the body, echoes everything
local function with_cloud_configuration(state: { [string]: any }, body: () -> ()): { any }
	local sent = {}
	mock.with_http(function(_, _, patch)
		table.insert(sent, patch)
		for key, value in patch do
			state[key] = value
		end
		return table.clone(state)
	end, function(): any
		body()
		return nil
	end)
	return sent
end

local ENGINE_JSON = [[{ "version": 3, "Future": { "A": 1 }, "AvatarAbilityRules": { "EnableClimbing": false,
	"CharacterControllerMode": 1, "HighFidelityMotionEnabled": false, "NewSetting": 7 },
	"AvatarBodyRules": { "AvatarType": 99, "HeadOverride": 123456789012345, "CustomHeightScale": [ 0.8999999761581421, 1 ] },
	"AvatarCollisionRules": { "CollisionMode": 1, "HitboxSize": [ 2, 5.5, 1 ] } }]]

function run.universe_configuration_pulls_every_avatar_field()
	local read: any
	local sent = with_cloud_configuration({
		engineAvatarSettings = ENGINE_JSON,
		studioAccessToApisAllowed = true,
		universeAvatarMinScales = { height = 0.9, bodyType = 0 },
		universeAvatarAssetOverrides = {
			{ assetID = 0, assetTypeID = 17, isPlayerChoice = true },
			{ assetID = 7, assetTypeID = 18, isPlayerChoice = false },
		},
	}, function()
		read = universe_configuration.get(nil :: any, { universe_id = sm.UNIVERSE_ID })
	end)

	expect.eq(next(sent[1]), nil, 'reading must not change anything')
	expect.eq(read.studio_access_to_apis_allowed, true)
	expect.eq(read.avatar_min_scales.height, 0.9)
	expect.eq(read.avatar_asset_overrides.head, nil, 'player choice is no override')
	expect.eq(read.avatar_asset_overrides.face.asset_id, 7)

	local engine = read.engine_avatar_settings
	expect.eq(engine.ability_rules.character_controller_mode, 'LuaCharacterController')
	expect.eq(engine.ability_rules.high_fidelity_motion_enabled, false)
	expect.eq(engine.collision_rules.hitbox_size[2], 5.5)
	expect.eq(engine.body_rules.custom_height_scale[1], 0.9)
	expect.eq(engine.body_rules.head_override, 123456789012345)
	expect.eq(engine.body_rules.avatar_type, nil, 'unknown enum value')
	universe_configuration.parse_lock({ universe_id = 1, input = read }, 'lock')
end

function run.engine_avatar_settings_push_keeps_the_rest_of_the_cloud()
	local cloud: any = { engineAvatarSettings = ENGINE_JSON }
	local resource = sm.make_configuration({
		engine_avatar_settings = {
			ability_rules = { enable_climbing = true, high_fidelity_motion_enabled = false },
			collision_rules = { collision_mode = 'Legacy' },
		},
	}, nil, { universe_id = sm.UNIVERSE_ID })

	with_cloud_configuration(cloud, function()
		sync.await_reconcile(universe_configuration, resource, opts)
	end)

	local json = serde.decode('json', cloud.engineAvatarSettings)
	expect.eq(json.AvatarAbilityRules.EnableClimbing, true)
	expect.eq(json.AvatarCollisionRules.CollisionMode, 2)
	expect.eq(json.version, 3)
	expect.eq(json.Future.A, 1)
	expect.eq(json.AvatarAbilityRules.NewSetting, 7)
	expect.eq(json.AvatarBodyRules.AvatarType, 99)
	expect.eq(json.AvatarBodyRules.HeadOverride, 123456789012345)
	expect.falsy(next(resource.input.conflicts))
end

function run.partial_nested_fields_settle_after_a_pull()
	local cloud: any = {
		engineAvatarSettings = ENGINE_JSON,
		universeAvatarMinScales = { height = 0.9, width = 0.7 },
		universeAvatarAssetOverrides = { { assetID = 0, assetTypeID = 17, isPlayerChoice = true } },
	}
	local resource = sm.make_configuration({
		avatar_min_scales = { height = 0.9 },
		avatar_asset_overrides = { head = { asset_id = 0, player_choice = true } },
		engine_avatar_settings = { ability_rules = { enable_climbing = false } },
	}, nil, { universe_id = sm.UNIVERSE_ID })

	local sent = with_cloud_configuration(cloud, function()
		sync.await_reconcile(universe_configuration, resource, opts)
	end)
	for _, patch in sent do
		expect.eq(next(patch), nil, 'nothing differs, nothing to push')
	end
end

function run.partial_scales_push_keeps_the_other_scales()
	local cloud: any = { universeAvatarMinScales = { height = 0.9, width = 0.7 } }
	with_cloud_configuration(cloud, function()
		local patch: any = { avatar_min_scales = { height = 1 }, conflicts = {} }
		universe_configuration.update(nil :: any, { universe_id = sm.UNIVERSE_ID }, patch)
	end)
	expect.eq(cloud.universeAvatarMinScales.height, 1)
	expect.eq(cloud.universeAvatarMinScales.width, 0.7)
end

function run.engine_avatar_settings_validates_and_migrates()
	local function parse(settings: any)
		return pcall(universe_configuration.parse_input, { engine_avatar_settings = settings }, 'c')
	end
	expect.truthy(parse { collision_rules = { hitbox_size = { 2, 5, 1 } } })
	expect.falsy(parse { collision_rules = { hitbox_size = { 2, 5 } } })
	expect.falsy(parse { collision_rules = { collision_mode = 'Box' } })
	expect.falsy(parse { ability_rules = { enable_climbing = 1 } })

	local lock: any = { universe_id = 1, input = { engine_avatar_settings = ENGINE_JSON } }
	universe_configuration.parse_lock(lock, 'lock')
	expect.eq(lock.input.engine_avatar_settings.ability_rules.enable_climbing, false)
end

-- cloud reads a place file as `{ assetid, version }`
local function with_cloud_file(api: any, version: number): any
	local get = api.get
	api.get = mock.fn(function(...)
		local read = get(...)
		read.asset_file = { assetid = 1, version = version }
		return read
	end)
	return api
end

local function versioned_file(hash: string, version: number): any
	return { hash = hash, assetid = 1, version = version }
end

function run.place_file_conflicts_when_cloud_has_a_new_version()
	local input = sm.make_place_input { file = 'game.rbxl', asset_file = sm.make_asset_file(HASH_B) }
	local prev = sm.make_place_lock(sm.make_place_input { asset_file = versioned_file(HASH_A, 5) })
	local api = with_cloud_file(sm.make_place_api(), 6)

	sync.await_reconcile(api, sm.make_place(input, prev), opts)

	expect.truthy(input.conflicts.asset_file, 'local and cloud file changes conflict')
	expect.eq(api.update.call_count, 0, 'conflicting file is not pushed')
end

function run.place_file_from_cloud_alone_keeps_the_lock_hash()
	local input =
		sm.make_place_input { file = 'game.rbxl', asset_file = sm.make_asset_file(HASH_A), display_name = 'New' }
	local prev = sm.make_place_lock(sm.make_place_input { asset_file = versioned_file(HASH_A, 5) })
	local api = with_cloud_file(sm.make_place_api(), 6)

	local lock: any = sync.await_reconcile(api, sm.make_place(input, prev), opts)

	expect.falsy(next(input.conflicts))
	expect.eq(api.update.calls[1][3].asset_file, nil, 'unchanged local file is not pushed')
	expect.eq(lock.input.asset_file.version, 6, 'cloud version recorded')
	expect.eq(lock.input.asset_file.hash, HASH_A, 'lock hash kept')
end

function run.place_file_pushes_when_cloud_version_matches()
	local new_file = sm.make_asset_file(HASH_B)
	local input = sm.make_place_input { file = 'game.rbxl', asset_file = new_file }
	local prev = sm.make_place_lock(sm.make_place_input { asset_file = versioned_file(HASH_A, 5) })
	local api = with_cloud_file(sm.make_place_api(), 5)

	sync.await_reconcile(api, sm.make_place(input, prev), opts)

	expect.falsy(next(input.conflicts))
	expect.eq(api.update.calls[1][3].asset_file, new_file)
end

function run.file_versions_only_count_when_both_sides_know_them()
	expect.eq(base.diff_file({ hash = HASH_A } :: any, { assetid = 1, version = 6 } :: any), nil, 'legacy lock')
	expect.truthy(base.diff_file(versioned_file(HASH_A, 5), { assetid = 1, version = 6 } :: any))
	expect.eq(base.diff_file(versioned_file(HASH_A, 5), { assetid = 1, version = 5 } :: any), nil)
	expect.eq((base.lock_file_of(versioned_file(HASH_A, 5)) :: any).version, 5)
end

return run
