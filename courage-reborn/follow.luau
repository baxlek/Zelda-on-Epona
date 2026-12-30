-- Epona "follow when dismounted" (synthetic stick input) and the combat-
-- reaction-suppression hooks that keep her calm/non-reactive while our
-- spawned Zelda is riding solo with auto-targeting enabled.
--
-- Ported from src/mod.cpp's epona_follow_should_engage/
-- on_horse_set_stick_data_post/on_horse_follow_execute_post (fully portable:
-- self-pointer scalar reads/writes + cLib_targetAngleY/cLib_addCalcAngleS
-- reimplemented in angle.luau) and epona_combat_reactions_suppressed plus
-- its five consuming hooks (on_horse_search_enemy_pre,
-- on_horse_proc_turn_init_pre, on_horse_set_single_anime_pre,
-- on_horse_set_neck_anime_pre, on_horse_execute_pre/post).
--
-- NOT ported (see PORTING_NOTES.md):
--  * on_horse_execute_pre's horse->m_tgco_cyl[0..2]/m_head_sph.ClrTgHit()
--    calls - these are member-function calls on array-element/embedded
--    collision-shape members, which need the address of that array element
--    as the native "self" pointer. There is no address-of primitive for
--    array elements or embedded structs exposed to Lua, so this mod cannot
--    clear the horse's already-latched hit-reaction state; only the
--    "don't start a new reaction" half (search/turn/anim suppression) is
--    ported. In practice this should still substantially calm Epona down,
--    just without instantly clearing a reaction already in progress.
--  * is_dismounted_player_tg_hit()'s horse->m_tgco_cyl[*].ChkTgHit()/
--    GetTgHitAc() reads (same array-element-address limitation) - so
--    s_allowRearForDismountedPlayerHit (the "let her rear up if she's about
--    to trample her dismounted rider" escape hatch) could not be ported and
--    is simply never true here; suppression is unconditional whenever
--    combatReactionsSuppressed() is true.
--  * on_horse_talk_face_execute_post (NPC-proxy dialogue head-turn) - out of
--    scope along with the rest of the dialogue/proxy system.

local State = require("state")
local Constants = require("constants")
local Settings = require("settings")
local Angle = require("angle")
local Mixin = require("Augment.Mixin")
local Hook = require("Augment.Hook")

local Follow = {}

local function call(symbol, kinds, values)
    return Mixin.call(symbol, kinds, values, 0)
end

-- Native BOOL/u8/u32-returning methods come back as plain numbers through
-- the FFI, not Lua booleans.
local function callBool(symbol, kinds, values)
    local r = call(symbol, kinds, values)
    return r ~= nil and r ~= 0
end

-- Mirrors is_spawned_zelda_riding_solo(): our own spawned Zelda exists and is
-- the one currently single-riding Epona.
local function spawnedZeldaRidingSolo()
    if State.zelda == nil then
        return false
    end
    local ok, result = pcall(function()
        return callBool("daHoZelda_c_checkSingleRide", { "ptr" }, { State.zelda })
    end)
    return ok and result
end

-- Mirrors epona_combat_reactions_suppressed(). Exposed for targeting.luau's
-- setAnm port (vanilla's own horse_anm_idx==0x14 mapping has a reactions-
-- suppressed-specific branch - see "Zelda bow-sync animation glitch").
function Follow.combatReactionsSuppressed(horsePtr)
    if horsePtr == nil then
        return false
    end
    return Settings.autoTargetEnemies() and spawnedZeldaRidingSolo()
end

local s_followApproaching = true
local s_followFacing = true

-- Mirrors epona_follow_should_engage(). dComIfGp_event_runCheck() (is a
-- cutscene/event currently running at all, engine-wide) has no confirmed
-- Lua equivalent, so that check is dropped here - a minor approximation
-- documented in PORTING_NOTES.md.
local function followShouldEngage(horse, player)
    if horse == nil or player == nil or not Settings.eponaFollowDismounted() then
        s_followApproaching = true
        s_followFacing = true
        return false
    end

    local ok, riding = pcall(function()
        return callBool("daPy_py_c_checkHorseRide", { "ptr" }, { State.player })
    end)
    if not ok then
        return false
    end
    if riding then
        s_followApproaching = true
        s_followFacing = true
        return false
    end

    local ok2, demoOrWait = pcall(function()
        return callBool("daHorse_c_checkHorseDemoMode", { "ptr" }, { State.horse })
            or callBool("daHorse_c_checkHorseCallWait", { "ptr" }, { State.horse })
    end)
    if not ok2 or demoOrWait then
        return false
    end

    -- checkRodeoMode()/checkStateFlg0(FLG0_UNK_10000000) are both simple
    -- scalar-return self-only calls, fully portable.
    local ok3, rodeoOrFlag = pcall(function()
        return callBool("daHorse_c_checkRodeoMode", { "ptr" }, { State.horse })
    end)
    if ok3 and rodeoOrFlag then
        return false
    end

    local dx = State.posX(State.player) - State.posX(State.horse)
    local dz = State.posZ(State.player) - State.posZ(State.horse)
    local distXZ = math.sqrt(dx * dx + dz * dz)
    if distXZ > Constants.EPONA_FOLLOW_MAX_DISTANCE then
        s_followApproaching = true
        s_followFacing = true
        return false
    end

    return true
end

-- Registers all hooks. Call once from main.luau's :init().
function Follow.register(mod)
    mod:after("daHorse_c_setStickData", function(ctx)
        if State.horse == nil or State.player == nil then
            return
        end
        local ok = pcall(function()
            local horse = Hook.View("daHorse_c", State.horse)
            local player = State.actorView(State.player)

            if not followShouldEngage(horse, player) then
                return
            end

            local bearing = Angle.targetAngleY(State.posX(State.horse), State.posZ(State.horse),
                State.posX(State.player), State.posZ(State.player))
            horse.m_padStickAngleY = bearing

            local dx = State.posX(State.player) - State.posX(State.horse)
            local dz = State.posZ(State.player) - State.posZ(State.horse)
            local distXZ = math.sqrt(dx * dx + dz * dz)

            if s_followApproaching then
                if distXZ <= Constants.EPONA_FOLLOW_DISTANCE then
                    s_followApproaching = false
                end
            elseif distXZ > Constants.EPONA_FOLLOW_DISTANCE + Constants.EPONA_FOLLOW_RESUME_MARGIN then
                s_followApproaching = true
            end

            if s_followFacing then
                if distXZ <= Constants.EPONA_FOLLOW_STILL_DISTANCE then
                    s_followFacing = false
                end
            elseif distXZ > Constants.EPONA_FOLLOW_STILL_DISTANCE + Constants.EPONA_FOLLOW_RESUME_MARGIN then
                s_followFacing = true
            end

            local facingError = Angle.distanceAngleS(bearing, horse.shape_angle.y)
            local aligned = facingError <= Constants.EPONA_FOLLOW_ALIGNMENT_CONE

            if not s_followApproaching or not aligned then
                horse.m_padStickValue = 0.0
                return
            end

            local magnitude = (distXZ - Constants.EPONA_FOLLOW_DISTANCE) / Constants.EPONA_FOLLOW_RAMP_RANGE
            if magnitude > Constants.EPONA_FOLLOW_MAX_STICK_VALUE then
                magnitude = Constants.EPONA_FOLLOW_MAX_STICK_VALUE
            elseif magnitude < 0 then
                magnitude = 0
            end
            horse.m_padStickValue = magnitude

            call("daHorse_c_onMoveAccept", { "ptr" }, { State.horse })
        end)
        if not ok then
            return
        end
    end)

    mod:after("daHorse_c_execute", function(ctx)
        if State.horse == nil or State.player == nil then
            return
        end
        pcall(function()
            local horse = Hook.View("daHorse_c", State.horse)
            local player = State.actorView(State.player)

            if not followShouldEngage(horse, player) or not s_followFacing then
                return
            end

            local bearing = Angle.targetAngleY(State.posX(State.horse), State.posZ(State.horse),
                State.posX(State.player), State.posZ(State.player))
            local facingError = Angle.distanceAngleS(bearing, horse.shape_angle.y)
            local aligned = facingError <= Constants.EPONA_FOLLOW_ALIGNMENT_CONE

            if s_followApproaching and aligned then
                return
            end

            local newAngle = Angle.addCalcAngleS(horse.shape_angle.y, bearing, 5,
                Constants.EPONA_FOLLOW_IDLE_TURN_MAX, Constants.EPONA_FOLLOW_IDLE_TURN_MIN)
            horse.shape_angle.y = newAngle
            State.setAngleY(State.horse, newAngle)
            call("daHorse_c_initHorseMtx", { "ptr" }, { State.horse })
        end)

        -- Combat-reaction suppression's "settle back into wait" tail (the
        -- on_horse_execute_post half of epona_combat_reactions_suppressed).
        pcall(function()
            local horse = Hook.View("daHorse_c", State.horse)
            local anmIdx = call("daHorse_c_getAnmIdx", { "ptr", "i32" }, { State.horse, 0 }) or 0xFFFF
            local isSpookedAnime = anmIdx == Constants.ANM_HORSE_SPOOK_EXCITEMENT_A
                or anmIdx == Constants.ANM_HORSE_SPOOK_EXCITEMENT_B
                or anmIdx == Constants.ANM_HORSE_STAND
            if not isSpookedAnime then
                return
            end
            if Follow.combatReactionsSuppressed(State.horse) then
                -- daHorse_c::setSingleAnime has 6 params (unlike
                -- daHoZelda_c's 5-param overload used elsewhere) - the
                -- trailing int has no FFI-visible default, so it must be
                -- passed explicitly (0, matching src/mod.cpp:1090).
                call("daHorse_c_setSingleAnime", { "ptr", "u16", "f32", "f32", "i16", "f32", "i32" },
                    { State.horse, Constants.ANM_HORSE_WAIT01, 1.0, 0.0, -1, 0.0, 0 })
                call("daHorse_c_procWaitInit", { "ptr" }, { State.horse })
            end
        end)
    end)

    -- Pre-hooks that suppress specific combat-reaction entry points while
    -- our Zelda is riding solo with auto-targeting on. s_allowRearFor-
    -- DismountedPlayerHit could not be ported (see file header), so these
    -- are unconditional on combatReactionsSuppressed().
    mod:before("daHorse_searchEnemy", function(ctx)
        if State.horse ~= nil and Follow.combatReactionsSuppressed(State.horse) then
            ctx.cancelled = true
        end
    end)

    mod:before("daHorse_c_procTurnInit", function(ctx)
        if State.horse ~= nil and Follow.combatReactionsSuppressed(State.horse) then
            ctx.cancelled = true
        end
    end)

    mod:before("daHorse_c_setSingleAnime", function(ctx)
        local ok, anmIdx = pcall(function() return ctx.arg0 end)
        if not ok or anmIdx == nil then
            return
        end
        local isSpookedAnime = anmIdx == Constants.ANM_HORSE_STAND
            or anmIdx == Constants.ANM_HORSE_SPOOK_EXCITEMENT_A
            or anmIdx == Constants.ANM_HORSE_SPOOK_EXCITEMENT_B
        if isSpookedAnime and State.horse ~= nil and Follow.combatReactionsSuppressed(State.horse) then
            ctx.cancelled = true
        end
    end)

    mod:before("daHorse_c_setNeckAnime", function(ctx)
        local ok, anmIdx = pcall(function() return ctx.arg0 end)
        if not ok or anmIdx ~= Constants.ANM_HORSE_LASH then
            return
        end
        if State.horse ~= nil and Follow.combatReactionsSuppressed(State.horse) then
            ctx.cancelled = true
        end
    end)

    -- Mirrors on_midna_search_npc_pre: prevents Midna's wolf-transform NPC-
    -- visibility check from treating our spawned Zelda as a blocking NPC.
    mod:before("daMidna_searchNpc", function(ctx)
        local ok, actor = pcall(function() return ctx.i_actor end)
        if not ok or actor == nil or State.zeldaProcId == nil then
            return
        end
        local okId, id = pcall(function() return actor.id end)
        if okId and id == State.zeldaProcId then
            ctx.cancelled = true
        end
    end)
end

return Follow
