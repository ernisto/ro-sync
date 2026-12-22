local base = require './base'
local serde = require '@lune/serde'
local tbl = require '@utils/tbl'

-- defs
-- `engineAvatarSettings`: a json string mirroring the engine's Avatar*Rules classes, enums stored by value.
-- spec: { api name, kind, nested map?, list length? }, enum names are listed in value order from 0
local SCHEMA_VERSION = 3
local AVATAR_RULES: base.field_map = {
	avatar_type = { 'AvatarType', { 'R6', 'R15', 'PlayerChoice' } },
}
local BODY_RULES: base.field_map = {
	appearance_mode = { 'AppearanceMode', { 'PlayerChoice', 'CustomParts', 'CustomBody' } },
	avatar_type = { 'AvatarType', { 'R6', 'R15', 'PlayerChoice' } },
	build_mode = { 'BuildMode', { 'PlayerChoice', 'CustomBuild' } },
	custom_body_bundle_id = { 'CustomBodyBundleId', 'number' },
	custom_body_type = { 'CustomBodyType', { 'AvatarReference', 'BundleId' } },
	custom_body_type_scale = { 'CustomBodyTypeScale', 'table', nil, 2 },
	custom_build_body_type = { 'CustomBuildBodyType', 'table', nil, 2 },
	custom_build_head = { 'CustomBuildHead', 'table', nil, 2 },
	custom_build_height = { 'CustomBuildHeight', 'table', nil, 2 },
	custom_build_proportions = { 'CustomBuildProportions', 'table', nil, 2 },
	custom_build_width = { 'CustomBuildWidth', 'table', nil, 2 },
	custom_eyebrow_enabled = { 'CustomEyebrowEnabled', 'boolean' },
	custom_eyebrow_id = { 'CustomEyebrowId', 'number' },
	custom_eyelash_enabled = { 'CustomEyelashEnabled', 'boolean' },
	custom_eyelash_id = { 'CustomEyelashId', 'number' },
	custom_face_enabled = { 'CustomFaceEnabled', 'boolean' },
	custom_face_id = { 'CustomFaceId', 'number' },
	custom_head_enabled = { 'CustomHeadEnabled', 'boolean' },
	custom_head_id = { 'CustomHeadId', 'number' },
	custom_head_scale = { 'CustomHeadScale', 'table', nil, 2 },
	custom_height = { 'CustomHeight', 'table', nil, 2 },
	custom_height_scale = { 'CustomHeightScale', 'table', nil, 2 },
	custom_left_arm_enabled = { 'CustomLeftArmEnabled', 'boolean' },
	custom_left_arm_id = { 'CustomLeftArmId', 'number' },
	custom_left_leg_enabled = { 'CustomLeftLegEnabled', 'boolean' },
	custom_left_leg_id = { 'CustomLeftLegId', 'number' },
	custom_mood_enabled = { 'CustomMoodEnabled', 'boolean' },
	custom_mood_id = { 'CustomMoodId', 'number' },
	custom_proportions_scale = { 'CustomProportionsScale', 'table', nil, 2 },
	custom_right_arm_enabled = { 'CustomRightArmEnabled', 'boolean' },
	custom_right_arm_id = { 'CustomRightArmId', 'number' },
	custom_right_leg_enabled = { 'CustomRightLegEnabled', 'boolean' },
	custom_right_leg_id = { 'CustomRightLegId', 'number' },
	custom_torso_enabled = { 'CustomTorsoEnabled', 'boolean' },
	custom_torso_id = { 'CustomTorsoId', 'number' },
	custom_width_scale = { 'CustomWidthScale', 'table', nil, 2 },
	custom_world_height = { 'CustomWorldHeight', 'table', nil, 2 },
	head_override = { 'HeadOverride', 'number' },
	keep_player_head = { 'KeepPlayerHead', 'boolean' },
	left_arm_override = { 'LeftArmOverride', 'number' },
	left_leg_override = { 'LeftLegOverride', 'number' },
	right_arm_override = { 'RightArmOverride', 'number' },
	right_leg_override = { 'RightLegOverride', 'number' },
	scale_mode = { 'ScaleMode', { 'PlayerChoice', 'CustomScale' } },
	torso_override = { 'TorsoOverride', 'number' },
}
local COLLISION_RULES: base.field_map = {
	body_parts_collidable_on_death = { 'BodyPartsCollidableOnDeath', 'boolean' },
	collision_mode = { 'CollisionMode', { 'Default', 'SingleCollider', 'Legacy' } },
	hit_and_touch_detection_mode = { 'HitAndTouchDetectionMode', { 'UseParts', 'UseCollider', 'UseHitbox' } },
	hitbox_size = { 'HitboxSize', 'table', nil, 3 },
	legacy_collision_mode = { 'LegacyCollisionMode', { 'R6Colliders', 'InnerBoxColliders' } },
	single_collider_size = { 'SingleColliderSize', 'table', nil, 3 },
	touch_and_query_detection_mode = {
		'TouchAndQueryDetectionMode',
		{ 'UseParts', 'UseCollider', 'UseHitbox' },
	},
}
local ABILITY_RULES: base.field_map = {
	character_controller_mode = { 'CharacterControllerMode', { 'LegacyHumanoid', 'LuaCharacterController' } },
	enable_climbing = { 'EnableClimbing', 'boolean' },
	enable_crouching = { 'EnableCrouching', 'boolean' },
	enable_falling_down = { 'EnableFallingDown', 'boolean' },
	enable_getting_up = { 'EnableGettingUp', 'boolean' },
	enable_holding = { 'EnableHolding', 'boolean' },
	enable_jumping = { 'EnableJumping', 'boolean' },
	enable_reaching = { 'EnableReaching', 'boolean' },
	enable_running = { 'EnableRunning', 'boolean' },
	enable_sitting = { 'EnableSitting', 'boolean' },
	enable_sprinting = { 'EnableSprinting', 'boolean' },
	enable_swimming = { 'EnableSwimming', 'boolean' },
	enable_turning = { 'EnableTurning', 'boolean' },
	high_fidelity_motion_enabled = { 'HighFidelityMotionEnabled', 'boolean' },
}
local ANIMATION_RULES: base.field_map = {
	animation_clips_mode = { 'AnimationClipsMode', { 'PlayerChoice', 'CustomClips' } },
	animation_packs_mode = { 'AnimationPacksMode', { 'PlayerChoice', 'StandardR15', 'StandardR6' } },
	cheer_emote_override = { 'CheerEmoteOverride', 'number' },
	climb_animation_override = { 'ClimbAnimationOverride', 'number' },
	custom_climb_animation_enabled = { 'CustomClimbAnimationEnabled', 'boolean' },
	custom_climb_animation_id = { 'CustomClimbAnimationId', 'number' },
	custom_fall_animation_enabled = { 'CustomFallAnimationEnabled', 'boolean' },
	custom_fall_animation_id = { 'CustomFallAnimationId', 'number' },
	custom_idle_alt1_animation_enabled = { 'CustomIdleAlt1AnimationEnabled', 'boolean' },
	custom_idle_alt1_animation_id = { 'CustomIdleAlt1AnimationId', 'number' },
	custom_idle_alt2_animation_enabled = { 'CustomIdleAlt2AnimationEnabled', 'boolean' },
	custom_idle_alt2_animation_id = { 'CustomIdleAlt2AnimationId', 'number' },
	custom_idle_animation_enabled = { 'CustomIdleAnimationEnabled', 'boolean' },
	custom_idle_animation_id = { 'CustomIdleAnimationId', 'number' },
	custom_jump_animation_enabled = { 'CustomJumpAnimationEnabled', 'boolean' },
	custom_jump_animation_id = { 'CustomJumpAnimationId', 'number' },
	custom_run_animation_enabled = { 'CustomRunAnimationEnabled', 'boolean' },
	custom_run_animation_id = { 'CustomRunAnimationId', 'number' },
	custom_swim_animation_enabled = { 'CustomSwimAnimationEnabled', 'boolean' },
	custom_swim_animation_id = { 'CustomSwimAnimationId', 'number' },
	custom_swim_idle_animation_enabled = { 'CustomSwimIdleAnimationEnabled', 'boolean' },
	custom_swim_idle_animation_id = { 'CustomSwimIdleAnimationId', 'number' },
	custom_walk_animation_enabled = { 'CustomWalkAnimationEnabled', 'boolean' },
	custom_walk_animation_id = { 'CustomWalkAnimationId', 'number' },
	dance2_emote_override = { 'Dance2EmoteOverride', 'number' },
	dance3_emote_override = { 'Dance3EmoteOverride', 'number' },
	dance_emote_override = { 'DanceEmoteOverride', 'number' },
	fall_animation_override = { 'FallAnimationOverride', 'number' },
	idle_alt_animation_override = { 'IdleAltAnimationOverride', 'number' },
	idle_animation_override = { 'IdleAnimationOverride', 'number' },
	jump_animation_override = { 'JumpAnimationOverride', 'number' },
	laugh_emote_override = { 'LaughEmoteOverride', 'number' },
	mood_animation_override = { 'MoodAnimationOverride', 'number' },
	point_emote_override = { 'PointEmoteOverride', 'number' },
	run_animation_override = { 'RunAnimationOverride', 'number' },
	swim_animation_override = { 'SwimAnimationOverride', 'number' },
	swim_idle_animation_override = { 'SwimIdleAnimationOverride', 'number' },
	walk_animation_override = { 'WalkAnimationOverride', 'number' },
	wave_emote_override = { 'WaveEmoteOverride', 'number' },
}
local ACCESSORY_RULES: base.field_map = {
	accessory_mode = { 'AccessoryMode', { 'PlayerChoice', 'CustomLimit' } },
	back_accessory_override = { 'BackAccessoryOverride', 'number' },
	custom_accessory_mode = { 'CustomAccessoryMode', { 'PlayerChoice', 'CustomAccessories' } },
	custom_back_accessory_enabled = { 'CustomBackAccessoryEnabled', 'boolean' },
	custom_back_accessory_id = { 'CustomBackAccessoryId', 'number' },
	custom_face_accessory_enabled = { 'CustomFaceAccessoryEnabled', 'boolean' },
	custom_face_accessory_id = { 'CustomFaceAccessoryId', 'number' },
	custom_front_accessory_enabled = { 'CustomFrontAccessoryEnabled', 'boolean' },
	custom_front_accessory_id = { 'CustomFrontAccessoryId', 'number' },
	custom_hair_accessory_enabled = { 'CustomHairAccessoryEnabled', 'boolean' },
	custom_hair_accessory_id = { 'CustomHairAccessoryId', 'number' },
	custom_head_accessory_enabled = { 'CustomHeadAccessoryEnabled', 'boolean' },
	custom_head_accessory_id = { 'CustomHeadAccessoryId', 'number' },
	custom_neck_accessory_enabled = { 'CustomNeckAccessoryEnabled', 'boolean' },
	custom_neck_accessory_id = { 'CustomNeckAccessoryId', 'number' },
	custom_shoulder_accessory_enabled = { 'CustomShoulderAccessoryEnabled', 'boolean' },
	custom_shoulder_accessory_id = { 'CustomShoulderAccessoryId', 'number' },
	custom_waist_accessory_enabled = { 'CustomWaistAccessoryEnabled', 'boolean' },
	custom_waist_accessory_id = { 'CustomWaistAccessoryId', 'number' },
	enable_emissives = { 'EnableEmissives', 'boolean' },
	enable_sound = { 'EnableSound', 'boolean' },
	enable_spawn_effects = { 'EnableSpawnEffects', 'boolean' },
	enable_vfx = { 'EnableVFX', 'boolean' },
	face_accessory_override = { 'FaceAccessoryOverride', 'number' },
	front_accessory_override = { 'FrontAccessoryOverride', 'number' },
	hair_accessory_override = { 'HairAccessoryOverride', 'number' },
	head_accessory_override = { 'HeadAccessoryOverride', 'number' },
	limit_bounds = { 'LimitBounds', 'table', nil, 3 },
	limit_method = { 'LimitMethod', { 'Scale', 'Remove', 'PreviewScale', 'PreviewRemove' } },
	neck_accessory_override = { 'NeckAccessoryOverride', 'number' },
	shoulder_accessory_override = { 'ShoulderAccessoryOverride', 'number' },
	waist_accessory_override = { 'WaistAccessoryOverride', 'number' },
}
local CLOTHING_RULES: base.field_map = {
	classic_pants_override = { 'ClassicPantsOverride', 'number' },
	classic_shirt_override = { 'ClassicShirtOverride', 'number' },
	classic_t_shirt_override = { 'ClassicTShirtOverride', 'number' },
	clothing_mode = { 'ClothingMode', { 'PlayerChoice', 'CustomLimit' } },
	custom_classic_pants_accessory_enabled = { 'CustomClassicPantsAccessoryEnabled', 'boolean' },
	custom_classic_pants_accessory_id = { 'CustomClassicPantsAccessoryId', 'number' },
	custom_classic_shirts_accessory_enabled = { 'CustomClassicShirtsAccessoryEnabled', 'boolean' },
	custom_classic_shirts_accessory_id = { 'CustomClassicShirtsAccessoryId', 'number' },
	custom_classic_t_shirts_accessory_enabled = { 'CustomClassicTShirtsAccessoryEnabled', 'boolean' },
	custom_classic_t_shirts_accessory_id = { 'CustomClassicTShirtsAccessoryId', 'number' },
	custom_clothing_mode = { 'CustomClothingMode', { 'PlayerChoice', 'CustomClothing' } },
	custom_dress_skirt_accessory_enabled = { 'CustomDressSkirtAccessoryEnabled', 'boolean' },
	custom_dress_skirt_accessory_id = { 'CustomDressSkirtAccessoryId', 'number' },
	custom_jacket_accessory_enabled = { 'CustomJacketAccessoryEnabled', 'boolean' },
	custom_jacket_accessory_id = { 'CustomJacketAccessoryId', 'number' },
	custom_left_shoes_accessory_enabled = { 'CustomLeftShoesAccessoryEnabled', 'boolean' },
	custom_left_shoes_accessory_id = { 'CustomLeftShoesAccessoryId', 'number' },
	custom_pants_accessory_enabled = { 'CustomPantsAccessoryEnabled', 'boolean' },
	custom_pants_accessory_id = { 'CustomPantsAccessoryId', 'number' },
	custom_right_shoes_accessory_enabled = { 'CustomRightShoesAccessoryEnabled', 'boolean' },
	custom_right_shoes_accessory_id = { 'CustomRightShoesAccessoryId', 'number' },
	custom_shirt_accessory_enabled = { 'CustomShirtAccessoryEnabled', 'boolean' },
	custom_shirt_accessory_id = { 'CustomShirtAccessoryId', 'number' },
	custom_shorts_accessory_enabled = { 'CustomShortsAccessoryEnabled', 'boolean' },
	custom_shorts_accessory_id = { 'CustomShortsAccessoryId', 'number' },
	custom_sweater_accessory_enabled = { 'CustomSweaterAccessoryEnabled', 'boolean' },
	custom_sweater_accessory_id = { 'CustomSweaterAccessoryId', 'number' },
	custom_t_shirt_accessory_enabled = { 'CustomTShirtAccessoryEnabled', 'boolean' },
	custom_t_shirt_accessory_id = { 'CustomTShirtAccessoryId', 'number' },
	dress_skirt_accessory_override = { 'DressSkirtAccessoryOverride', 'number' },
	jacket_accessory_override = { 'JacketAccessoryOverride', 'number' },
	left_shoe_accessory_override = { 'LeftShoeAccessoryOverride', 'number' },
	limit_bounds = { 'LimitBounds', 'table', nil, 3 },
	pants_accessory_override = { 'PantsAccessoryOverride', 'number' },
	right_shoe_accessory_override = { 'RightShoeAccessoryOverride', 'number' },
	shirt_accessory_override = { 'ShirtAccessoryOverride', 'number' },
	shorts_accessory_override = { 'ShortsAccessoryOverride', 'number' },
	sweater_accessory_override = { 'SweaterAccessoryOverride', 'number' },
	t_shirt_accessory_override = { 'TShirtAccessoryOverride', 'number' },
}
local FIELDS: base.field_map = {
	avatar_rules = { 'AvatarRules', 'table', AVATAR_RULES },
	body_rules = { 'AvatarBodyRules', 'table', BODY_RULES },
	collision_rules = { 'AvatarCollisionRules', 'table', COLLISION_RULES },
	ability_rules = { 'AvatarAbilityRules', 'table', ABILITY_RULES },
	animation_rules = { 'AvatarAnimationRules', 'table', ANIMATION_RULES },
	accessory_rules = { 'AvatarAccessoryRules', 'table', ACCESSORY_RULES },
	clothing_rules = { 'AvatarClothingRules', 'table', CLOTHING_RULES },
}

-- helpers
local function each_leaf(
	groups: { [string]: any },
	fn: (group: { [string]: any }, field: string, spec: base.field_spec) -> ()
)
	for key, group_spec in FIELDS do
		local group = groups[key]
		if type(group) ~= 'table' then continue end

		for field, spec in group_spec[3] do
			if group[field] ~= nil then fn(group, field, spec) end
		end
	end
end

-- the engine saves float32: 0.9 comes back as 0.8999999761581421. Ids are integers, kept exact
local function rounded(n: number): number
	return if n % 1 == 0 then n else math.round(n * 1e5) / 1e5
end

local function parse_json(json: string?): { [string]: any }
	return if json == nil or json == '' then {} else serde.decode('json', json)
end

-- validation
local function validate(settings: { [string]: any }?, label: string)
	if not settings then return end

	each_leaf(settings, function(group, field, spec)
		local length = spec[4]
		if not length then return end

		local list = group[field]
		local ok = #list == length
		for _, n in list do
			ok = ok and type(n) == 'number'
		end
		base.check(ok, `{label}: {field} must be a list of {length} numbers`)
	end)
end

-- api mapping
-- settings and enum values this version doesnt know are left out, `encode` keeps them on the cloud
local function decode(json: string?): { [string]: any }?
	if json == nil or json == '' then return nil end

	local out = base.from_api(FIELDS, parse_json(json))
	each_leaf(out, function(group, field, spec)
		local kind, value = spec[2], group[field]
		if type(kind) == 'table' then
			group[field] = kind[value + 1]
		elseif kind == 'number' then
			group[field] = rounded(value)
		elseif kind == 'table' then
			group[field] = { rounded(value[1]), rounded(value[2]), value[3] and rounded(value[3]) }
		end
	end)
	return out
end

-- the api replaces the whole string: `settings` go over what the cloud holds
local function encode(settings: { [string]: any }, cloud_json: string?): string
	local groups = {}
	for key, group in settings do
		groups[key] = table.clone(group)
	end
	each_leaf(groups, function(group, field, spec)
		if type(spec[2]) == 'table' then group[field] = assert(table.find(spec[2], group[field])) - 1 end
	end)

	local out = parse_json(cloud_json)
	out.version = out.version or SCHEMA_VERSION
	for name, group in base.to_api(FIELDS, groups) do
		out[name] = tbl.applied(out[name] or {}, group)
	end
	return serde.encode('json', out)
end

-- module
return table.freeze {
	FIELDS = FIELDS,
	validate = validate,
	decode = decode,
	encode = encode,
}
