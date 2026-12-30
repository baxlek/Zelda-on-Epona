-- Shared numeric engine identifiers and tuning constants used across modules.
-- Values are taken from Courage-Reborn's decompiled headers (see PORTING_NOTES.md
-- for exact file/line citations); they are NOT guesses, but they are also not
-- runtime-verified since this port could not be compiled or booted in-game.

local Constants = {}

-- f_pc/f_pc_name.h actor "name" ids (fpcNm_*_e).
Constants.NAME_HORSE = 0xEE
Constants.NAME_HOZELDA = 0x224
Constants.NAME_ALINK = 0xFD

Constants.NAME_E_WB = 0xEF
Constants.NAME_E_SH = 0x1B9
Constants.NAME_E_DB = 0x1C5
Constants.NAME_E_GB = 0x1C8
Constants.NAME_E_HB = 0x1C9
Constants.NAME_E_YD = 0x1CC
Constants.NAME_E_YH = 0x1CD

-- f_op/f_op_actor.h actor group ids (fopAc_*_e).
Constants.GROUP_PLAYER = 1
Constants.GROUP_ENEMY = 2

-- fopAc_Status_e bit (f_op_actor.h): fopAcStts_NODRAW_e = 1 << 24.
Constants.STATUS_NODRAW = 1 << 24

-- HoZelda animation ids used by the auto-target bow state machine
-- (d/actor/d_a_hozelda.cpp / d_a_hozelda.h).
Constants.ANM_SINGLE_RIDE = 0xE
Constants.ANM_BOW_IDLE = 0x1C

-- Horse animation ids (d/actor/d_a_horse.cpp / .h).
Constants.ANM_HORSE_STAND = 0x14
Constants.ANM_HORSE_RUN_DASH = 0x11
Constants.ANM_HORSE_RUN_FAST = 0x12
Constants.ANM_HORSE_RUN_SLOW = 0x13

-- NOTE: these are raw switch literals from set_anm_auto_target()'s
-- horse_anm_idx -> zelda_anm mapping table (src/mod.cpp:689-709); they are
-- NOT the same constants as kAnmHorseExcitement/kAnmHorseExcitement2 below
-- (0x8/0x9), which are an unrelated "is this a spooked animation" check used
-- by the combat-reaction-suppression hooks in follow.luau. The two happen to
-- share the English name "excitement" in the original source but are
-- different numeric ids used for different purposes - do not merge them.
Constants.SETANM_SWITCH_EXCITEMENT_A = 0x15
Constants.SETANM_SWITCH_EXCITEMENT_B = 0x16

-- Combat-reaction-suppression "is this a spooked animation" ids
-- (src/mod.cpp:668-672, kAnmHorseStand/Excitement/Excitement2/Wait01/Lash).
-- kAnmHorseStand (20/0x14) happens to equal Constants.ANM_HORSE_STAND above.
Constants.ANM_HORSE_SPOOK_EXCITEMENT_A = 0x8
Constants.ANM_HORSE_SPOOK_EXCITEMENT_B = 0x9
Constants.ANM_HORSE_WAIT01 = 0x1B
Constants.ANM_HORSE_LASH = 0xE

-- Zelda stage-object actor archive name used to spawn the companion
-- (ActorSpawnParams.res_name in the original mod == "HoZelda" arc).
Constants.HOZELDA_ACTOR_NAME = "HoZelda"

-- Enemy auto-target search (kAutoTargetRange / the bow cone, src/mod.cpp).
Constants.AUTO_TARGET_RANGE = 4000.0
-- Original reads zelda->mpHIO->m.bow_end_angle at runtime; mpHIO is a debug/HIO
-- tuning pointer that may be null outside dev builds, so this port hardcodes a
-- reasonable fixed cone instead of depending on that pointer. See
-- PORTING_NOTES.md.
Constants.AUTO_TARGET_CONE = 0x3000

-- Epona follow-when-dismounted tuning (src/mod.cpp).
Constants.EPONA_FOLLOW_DISTANCE = 1000.0
Constants.EPONA_FOLLOW_RAMP_RANGE = 300.0
Constants.EPONA_FOLLOW_MAX_STICK_VALUE = 0.8
Constants.EPONA_FOLLOW_MAX_DISTANCE = 5000.0
Constants.EPONA_FOLLOW_RESUME_MARGIN = 60.0
Constants.EPONA_FOLLOW_STILL_DISTANCE = 650.0
Constants.EPONA_FOLLOW_IDLE_TURN_MAX = 0x600
Constants.EPONA_FOLLOW_IDLE_TURN_MIN = 0x40
Constants.EPONA_FOLLOW_ALIGNMENT_CONE = 0x3000

-- daHoZelda_c::mGndAcKeep (the daPy_actorKeep_c tracking Zelda's current
-- bow/ground target) and daArrow_c::field_0xa08 (the light-arrow's owner
-- keep), confirmed offsets from the AST manifest. Needed to read their raw
-- mActor pointer directly (see State.readKeepActor) since View auto-wraps
-- that field as an unusable "fopAc_ac_c" view instead of a raw pointer.
Constants.HOZELDA_GND_AC_KEEP_OFFSET = 2184
Constants.ARROW_OWNER_KEEP_OFFSET = 3216

-- d_a_arrow.h:22 (daArrow_c::ARROW_TYPE_LIGHT enum value).
Constants.ARROW_TYPE_LIGHT = 2

return Constants
