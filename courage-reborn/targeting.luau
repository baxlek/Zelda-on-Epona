-- Reimplements daHoZelda_c::setAnm()'s "who should Zelda aim her bow at"
-- behavior as a full :replace() hook, driving animation blending and the
-- draw/shoot/arrow state machine through Mixin.call on the same scalar-arg
-- native methods the original Dusklight mod used.
--
-- This exists because vanilla's own setAnm() hardcodes its bow-targeting to a
-- single Ganondorf actor (b_gnd_class* casts + checkPiyo/checkRide/
-- checkZeldaEndDemoCut calls), so it can't just be "steered" at an arbitrary
-- enemy via field writes alone - see d/actor/d_a_hozelda.cpp:427+.
--
-- NOT ported (see PORTING_NOTES.md for why):
--  * The mFrameCtrl[i]/mAnmRatioPack[i] per-array-slot frame sync that keeps
--    the dual-ride animation blend from popping when switching anim sets -
--    there is no way to get the address of an array element's nested field
--    to call native methods on it.
--  * zelda->mSound.startCreatureSound[Level](...) bow SFX - mSound is an
--    embedded struct, not a pointer, and the same "no address-of" limitation
--    applies.
--  * zelda->mpHIO->m.bow_start_angle/bow_end_angle (a debug/HIO tuning
--    pointer that may not exist outside dev builds) - replaced by a fixed
--    Constants.AUTO_TARGET_CONE for both the enter/exit thresholds, so the
--    small hysteresis band the original had is lost.
--  * The Ganondorf-specific escort-cutscene/piyo special cases - these are
--    intentionally dropped, matching this mod's whole point of generalizing
--    bow-targeting to any enemy.
--  * dComIfGp_checkPlayerStatus0/getDemoMode/checkHorseElecDamage special
--    animation branches (specific cutscene/stun edge cases).
--  * setEyeMove/clearEyeMove-based head tracking (needs the address of a
--    cXyz field to pass as a native pointer argument - not obtainable from
--    Lua). Replaced with a plain Lua lerp straight into mNeckAngle.

local State = require("state")
local Constants = require("constants")
local Settings = require("settings")
local Hook = require("Augment.Hook")
local Mixin = require("Augment.Mixin")
local ActorClass = require("Courage.ActorClass")
local Follow = require("follow")

local Targeting = {}

local kArrowWaitFrames = 20
local kDrawAnimSpeedMultiplier = 1.6

-- Target actor pointer, cached each tick by findTarget() and consumed by
-- setAnmAutoTarget() in the same frame.
local s_backwardBowTarget = false

local function call(symbol, kinds, values)
    return Mixin.call(symbol, kinds, values, 0)
end

-- Native BOOL/u8/u32-returning methods come back as plain numbers through
-- the FFI, not Lua booleans.
local function callBool(symbol, kinds, values)
    local r = call(symbol, kinds, values)
    return r ~= nil and r ~= 0
end

local function horseAnmToZeldaAnm(horseAnmIdx, reactionsSuppressed)
    if horseAnmIdx == Constants.ANM_HORSE_STAND then
        return reactionsSuppressed and Constants.ANM_BOW_IDLE or 0x16
    elseif horseAnmIdx == Constants.SETANM_SWITCH_EXCITEMENT_A then
        return 0x18
    elseif horseAnmIdx == Constants.SETANM_SWITCH_EXCITEMENT_B then
        return 0x19
    elseif horseAnmIdx == 0xC then
        return 0x14
    elseif horseAnmIdx == 0xB then
        return 0x12
    elseif horseAnmIdx == 0xA then
        return 0x13
    elseif horseAnmIdx == Constants.ANM_HORSE_RUN_DASH then
        return 0xF
    elseif horseAnmIdx == Constants.ANM_HORSE_RUN_FAST or horseAnmIdx == Constants.ANM_HORSE_RUN_SLOW then
        return Constants.ANM_SINGLE_RIDE
    elseif horseAnmIdx == 0xFFFF then
        return 0xFFFF
    else
        return Constants.ANM_BOW_IDLE
    end
end

-- Finds the nearest, living, non-excluded enemy within range/cone, mirroring
-- judge_nearest_enemy/find_nearest_enemy (src/mod.cpp) but driven by
-- ActorClass.scan_actors() instead of the native fopAcIt_Judge iterator
-- (there is no exposed Lua actor-iteration primitive other than scan_actors,
-- which is itself implemented on top of fopAcIt_Judge natively - see
-- pc/src/mod/api/actor_class.cpp).
--
-- NOTE: scan_actors() is centered on the *player's* position/radius, not
-- Zelda's - this is a (hopefully minor) approximation since Zelda normally
-- rides right alongside/on Link anyway.
local kExcludedEnemyNames = {
    [Constants.NAME_E_WB] = true,
    [Constants.NAME_E_DB] = true,
    [Constants.NAME_E_YD] = true,
    [Constants.NAME_E_HB] = true,
    [Constants.NAME_E_YH] = true,
    [Constants.NAME_E_GB] = true,
}

local function referenceAngleY(zeldaView, dualRide, horseView)
    if dualRide and horseView ~= nil then
        return horseView.shape_angle.y
    end
    return zeldaView.shape_angle.y
end

local function angleDiff(a, b)
    -- Wraps into signed 16-bit range like the native s16 arithmetic this
    -- mirrors (cLib_targetAngleY/cLib_distanceAngleS style wraparound).
    local d = (a - b) % 65536
    if d >= 32768 then
        d = d - 65536
    end
    return d
end

local function findNearestEnemy(zeldaView, refAngleY, behind)
    local best, bestDistSq = nil, nil
    local maxDistSq = Constants.AUTO_TARGET_RANGE * Constants.AUTO_TARGET_RANGE
    local maxAngle = Constants.AUTO_TARGET_CONE

    local ok, actors = pcall(function()
        return ActorClass.scan_actors(Constants.AUTO_TARGET_RANGE)
    end)
    if not ok or actors == nil then
        return nil
    end

    for i = 1, #actors, 10 do
        local ptr = actors[i]
        local group = actors[i + 6]
        local profName = actors[i + 7]
        local health = actors[i + 9]
        local x, y, z = actors[i + 2], actors[i + 3], actors[i + 4]

        if group == Constants.GROUP_ENEMY and not kExcludedEnemyNames[profName] and health ~= nil and health > 0 then
            local dx = x - State.posX(State.zelda)
            local dz = z - State.posZ(State.zelda)
            local distSq = dx * dx + dz * dz

            local bearing = math.deg(math.atan2(dx, dz)) -- atan2(x, z) matches cLib's Z-forward convention
            local bearingUnits = (bearing / 360.0) * 65536.0
            local seenAngleY = math.abs(angleDiff(bearingUnits, refAngleY))
            if behind then
                seenAngleY = math.abs(32768 - seenAngleY)
            end

            if distSq <= maxDistSq and seenAngleY <= maxAngle then
                if best == nil or distSq < bestDistSq then
                    best = ptr
                    bestDistSq = distSq
                end
            end
        end
    end

    return best
end

-- Replicates daPy_actorKeep_c::setData()/clearData() (mID @ offset 0, mActor
-- @ offset 8 - confirmed via the AST manifest) as plain field writes, since
-- there's no "get a proc id from a pointer" call needed here: ActorClass.id_of
-- gives us that directly.
local function setActorKeep(view, actor)
    if actor == nil then
        view.mID = 0
        view.mActor = nil
        return
    end
    local id = ActorClass.id_of(actor)
    view.mID = id or 0
    view.mActor = actor
end

-- Registers the daHoZelda_c::setAnm/setNeckAngle interception. Uses a
-- :before() hook with ctx.cancelled (not :replace()) deliberately: these
-- symbols fire for EVERY HoZelda actor in the game, including the vanilla
-- escort/cutscene Zelda (see src/mod.cpp's find_other_hozelda()), and there
-- is no confirmed-safe way to invoke "the original implementation" from Lua
-- once a :replace() hook is installed for the same symbol (Mixin.call on a
-- hooked symbol may simply re-enter the same hook dispatcher). A :before()
-- hook that only sets ctx.cancelled=true for our own spawned Zelda leaves
-- vanilla's behavior completely untouched for every other HoZelda instance,
-- matching on_hozelda_set_anm_replace's "is_spawned_zelda(zelda) ?
-- custom logic : g_orig(zelda)" branch without needing a g_orig equivalent.
function Targeting.register(mod)
    mod:before("daHoZelda_c_setAnm", function(ctx)
        if State.zeldaProcId == nil or not Settings.autoTargetEnemies() then
            return
        end
        if ctx.self == nil or ctx.self.id ~= State.zeldaProcId then
            return
        end

        local ok = pcall(Targeting.setAnmAutoTargetUnsafe)
        -- Whether or not our logic succeeded, skip vanilla's own setAnm for
        -- our own Zelda: vanilla hardcodes bow-targeting to Ganondorf (see
        -- file header), so letting it run would fight with our state.
        ctx.cancelled = true
        if not ok then
            -- Degrade gracefully: this frame's animation state just doesn't
            -- update instead of crashing the hook dispatcher.
        end
    end)

    mod:before("daHoZelda_c_setNeckAngle", function(ctx)
        if State.zeldaProcId == nil then
            return
        end
        if ctx.self == nil or ctx.self.id ~= State.zeldaProcId then
            return
        end

        pcall(Targeting.updateNeckAngleUnsafe)
        ctx.cancelled = true
    end)
end

function Targeting.setAnmAutoTargetUnsafe()
    if State.zelda == nil or State.horse == nil or State.player == nil then
        return
    end

    local zelda = Hook.View("daHoZelda_c", State.zelda)
    local horse = Hook.View("daHorse_c", State.horse)

    local reactionsSuppressed = Follow.combatReactionsSuppressed(State.horse)

    local anmIdx = { 0, 0, 0 }
    for i = 0, 2 do
        local horseAnmIdx = call("daHorse_c_getAnmIdx", { "ptr", "i32" }, { State.horse, i })
        anmIdx[i + 1] = horseAnmToZeldaAnm(horseAnmIdx or 0xFFFF, reactionsSuppressed)
    end

    local targetActor = State.readKeepActor(State.zelda, Constants.HOZELDA_GND_AC_KEEP_OFFSET)
    local targetSeenAngleY = 0
    if targetActor ~= nil then
        local dualRideForRef = callBool("daPy_py_c_checkHorseRide", { "ptr" }, { State.player })
        local refAngleY = referenceAngleY(zelda, dualRideForRef, horse)
        local dx = State.posX(targetActor) - State.posX(State.zelda)
        local dz = State.posZ(targetActor) - State.posZ(State.zelda)
        local bearing = math.deg(math.atan2(dx, dz))
        local bearingUnits = (bearing / 360.0) * 65536.0
        targetSeenAngleY = math.abs(angleDiff(bearingUnits, refAngleY))
    end

    local bowModeAngleY = s_backwardBowTarget and math.abs(32768 - targetSeenAngleY) or targetSeenAngleY

    local targetVulnerable = false
    if targetActor ~= nil then
        local targetView = State.actorView(targetActor)
        targetVulnerable = (targetView.health or 0) > 0
    end

    if (anmIdx[1] == Constants.ANM_SINGLE_RIDE or anmIdx[1] == Constants.ANM_BOW_IDLE)
        and zelda.field_0x6da == 0 and zelda.mDamageInit == 0 and zelda.field_0x6dd == 0
        and targetActor ~= nil and targetVulnerable
        and (bowModeAngleY < Constants.AUTO_TARGET_CONE
            or (zelda.mBowMode ~= 0 and bowModeAngleY < Constants.AUTO_TARGET_CONE)) then
        zelda.mBowMode = 1
    else
        zelda.mBowMode = 0
    end

    local dualRide = callBool("daPy_py_c_checkHorseRide", { "ptr" }, { State.player })
    zelda.mIsSingleRide = dualRide and 0 or 1

    if not dualRide then
        if anmIdx[1] == 0x16 then
            anmIdx[1] = 0x17
        else
            anmIdx[1] = 0x1B
        end
    end

    local soloBowMode = zelda.mIsSingleRide ~= 0 and zelda.mBowMode ~= 0

    local blendRate = call("daHorse_c_getBlendRate", { "ptr" }, { State.horse }) or 1.0
    local morfFrame = call("daHorse_c_getMorfFrame", { "ptr" }, { State.horse }) or 0.0

    if (anmIdx[1] ~= Constants.ANM_BOW_IDLE and anmIdx[1] ~= Constants.ANM_SINGLE_RIDE and not soloBowMode) then
        call("daHoZelda_c_resetUpperAnime", { "ptr" }, { State.zelda })
        if zelda.field_0x6e4[1] ~= anmIdx[1] then
            call("daHoZelda_c_setSingleAnime", { "ptr", "u16", "f32", "f32", "i16", "f32" },
                { State.zelda, anmIdx[1], 1.0, 0.0, -1, morfFrame })
        end
        call("daHoZelda_c_deleteArrow", { "ptr" }, { State.zelda })
    elseif zelda.mBowMode ~= 0 then
        local upperAnm = 0xFFFF
        if zelda.mUpperAnmID == 9 then
            upperAnm = 0x1A
            zelda.mAnmTimer = kArrowWaitFrames
        elseif zelda.mUpperAnmID == 0xA then
            if zelda.mAnmTimer == 0 then
                upperAnm = 9
                call("daHoZelda_c_setBowBck", { "ptr", "u16" }, { State.zelda, 0xC })
                call("daHoZelda_c_shootArrow", { "ptr" }, { State.zelda })
            end
        elseif zelda.mUpperAnmID == 8 then
            if zelda.mAnmTimer == 0 then
                upperAnm = 0xA
                zelda.mAnmTimer = kArrowWaitFrames
            end
        elseif zelda.mUpperAnmID == 0x1A then
            if zelda.mAnmTimer == 0 then
                -- Best-effort: daArrow_c::makeArrow(owner, type) is declared
                -- inside daArrow_c but can only be called as
                -- daArrow_c::makeArrow(zelda, 2) in the original C++, which
                -- means it is a static factory despite the AST manifest
                -- tagging it "member": the calling convention here (no
                -- explicit self slot) is an educated guess, not a confirmed
                -- fact - see PORTING_NOTES.md.
                local arrow = Mixin.call("daArrow_c_makeArrow", { "ptr", "u16" }, { State.zelda, 2 }, -1)
                if arrow ~= nil then
                    local id = ActorClass.id_of(arrow)
                    zelda.mArrowAcKeep.mID = id or 0
                    zelda.mArrowAcKeep.mActor = arrow
                    upperAnm = 8
                    call("daHoZelda_c_setBowBck", { "ptr", "u16" }, { State.zelda, 0xB })
                end
            end
        else
            upperAnm = 0x1A
            zelda.mAnmTimer = 0
        end

        if upperAnm ~= 0xFFFF then
            call("daHoZelda_c_setUpperAnime", { "ptr", "u16" }, { State.zelda, upperAnm })
            call("daHoZelda_c_setSingleAnime", { "ptr", "u16", "f32", "f32", "i16", "f32" },
                { State.zelda, anmIdx[1], 1.0, 0.0, -1, 4.0 })
        end
    else
        if zelda.field_0x6dd ~= 0 then
            zelda.field_0x6dd = 0
            call("daHoZelda_c_setNormalFace", { "ptr" }, { State.zelda })
        end

        if zelda.mBowMode ~= 0 or zelda.field_0x6da ~= 0 then
            call("daHoZelda_c_resetUpperAnime", { "ptr" }, { State.zelda })
        end

        if anmIdx[2] == 0xFFFF then
            anmIdx[2] = anmIdx[1]
        end

        if zelda.field_0x6e4[2] ~= anmIdx[2] or zelda.field_0x6e4[1] ~= anmIdx[1] then
            call("daHoZelda_c_setDoubleAnime", { "ptr", "f32", "f32", "f32", "u16", "u16", "f32" },
                { State.zelda, blendRate, 1.0, 1.0, anmIdx[1], anmIdx[2], morfFrame })
        end

        call("daHoZelda_c_deleteArrow", { "ptr" }, { State.zelda })
    end
end

-- Mirrors zelda_targeting_reference_angle_y + find_nearest_enemy, called
-- from the HoZeldaExecute pre-hook equivalent (main.luau's tick, before
-- setAnmAutoTarget) so mGndAcKeep is current for this frame's setAnm.
function Targeting.refreshTarget()
    if State.zelda == nil or not Settings.autoTargetEnemies() then
        if State.zelda ~= nil then
            pcall(function()
                setActorKeep(Hook.View("daHoZelda_c", State.zelda).mGndAcKeep, nil)
            end)
        end
        s_backwardBowTarget = false
        return
    end

    pcall(function()
        local zelda = Hook.View("daHoZelda_c", State.zelda)
        local dualRide = State.player ~= nil
            and callBool("daPy_py_c_checkHorseRide", { "ptr" }, { State.player })
        local refAngleY = referenceAngleY(zelda, dualRide, State.horse ~= nil and Hook.View("daHorse_c", State.horse) or nil)

        local target = findNearestEnemy(zelda, refAngleY, false)
        local backward = false
        if target == nil and dualRide then
            target = findNearestEnemy(zelda, refAngleY, true)
            backward = target ~= nil
        end

        setActorKeep(zelda.mGndAcKeep, target)
        s_backwardBowTarget = backward
    end)
end

-- Approximates set_neck_angle_auto_target (src/mod.cpp) without
-- setEyeMove/clearEyeMove (which need the address of a cXyz field): just
-- lerps mNeckAngle.x/y toward a plain Lua-computed target angle. Called from
-- the setNeckAngle :before() hook registered in Targeting.register().
function Targeting.updateNeckAngleUnsafe()
    if State.zelda == nil then
        return
    end

    local zelda = Hook.View("daHoZelda_c", State.zelda)
    local targetX, targetY = 0, 0

    local target = State.readKeepActor(State.zelda, Constants.HOZELDA_GND_AC_KEEP_OFFSET)
    if target ~= nil and callBool("daHoZelda_c_checkSingleRide", { "ptr" }, { State.zelda }) then
        local t = State.actorView(target)
        local dx = t.eyePos.x - zelda.field_0x6f8.x
        local dz = t.eyePos.z - zelda.field_0x6f8.z
        local dy = t.eyePos.y - zelda.field_0x6f8.y
        targetY = math.deg(math.atan2(dx, dz)) / 360.0 * 65536.0 - zelda.shape_angle.y
        targetX = math.deg(math.atan2(dy, math.sqrt(dx * dx + dz * dz))) / 360.0 * 65536.0
    end

    targetX = math.max(-10000, math.min(8000, targetX))
    targetY = math.max(-20000, math.min(20000, targetY))

    zelda.mNeckAngle.x = math.floor(zelda.mNeckAngle.x + (targetX - zelda.mNeckAngle.x) / 3)
    zelda.mNeckAngle.y = math.floor(zelda.mNeckAngle.y + (targetY - zelda.mNeckAngle.y) / 3)
end

return Targeting
