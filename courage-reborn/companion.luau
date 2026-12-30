-- Spawns/despawns the companion Zelda actor whenever Epona has no companion
-- of her own attached, and keeps her visible/hidden and room-synced while
-- she exists.
--
-- Ported from src/mod.cpp's mod_update() spawn-trigger logic
-- (horse->getZeldaActor() == nullptr && !s_hasSpawnedZelda), combined with
-- spawn_zelda_on_horse/remove_spawned_zelda and the
-- on_hozelda_set_matrix_post hide logic (NODRAW substituted for the
-- matrix-scale hide trick) and the room-number sync added for the "lost in
-- same room" bug.
--
-- NOT ported (see PORTING_NOTES.md):
--  * The custom front-of-horse / dual-ride matrix blend position
--    (mDoMtx_stack_c transS/ZXYrotM blend) and the turn-stand lean blend -
--    there's no exposed way to get the address of a nested struct field
--    (e.g. &zelda->current.pos) to pass to a native matrix call, so this
--    relies on Epona's own escort-animation positioning instead.
--  * is_title_screen()/is_always_hidden_cutscene() scene/event-name
--    introspection and the "demo01_03" scripted-remount special case - no
--    confirmed Lua API exposes the running event/cutscene name or the scene
--    manager singleton, so "in a cutscene" is simplified to just
--    horse:checkHorseDemoMode().
--  * The NPC-proxy dialogue system's zelda_talk_event_active() visibility
--    override (out of scope - see dialogue limitations in PORTING_NOTES.md).

local State = require("state")
local Constants = require("constants")
local Settings = require("settings")
local Mixin = require("Augment.Mixin")
local Hook = require("Augment.Hook")
local Actors = require("Courage.Actors")
local ActorClass = require("Courage.ActorClass")

local Companion = {}

local function call(symbol, kinds, values)
    return Mixin.call(symbol, kinds, values, 0)
end

-- Native BOOL/u8/u32-returning methods come back as plain numbers (0/1, or
-- any nonzero flag value for checkStateFlg0-style masks) through the FFI,
-- not Lua booleans - compare against true/false directly and it never
-- matches.
local function callBool(symbol, kinds, values)
    local r = call(symbol, kinds, values)
    return r ~= nil and r ~= 0
end

local function horseInDemoMode()
    if State.horse == nil then
        return false
    end
    return callBool("daHorse_c_checkHorseDemoMode", { "ptr" }, { State.horse })
end

local function horseModelNotDrawn()
    if State.horse == nil then
        return false
    end
    return callBool("daHorse_c_checkHorseCallWait", { "ptr" }, { State.horse })
end

local function horseHasAttachedZelda()
    if State.horse == nil then
        return true
    end
    return call("daHorse_c_getZeldaActor", { "ptr" }, { State.horse }) ~= nil
end

-- Mirrors find_other_hozelda(): is there a (non-ours) HoZelda actor already
-- loaded, e.g. a story/vanilla escort companion? Driven by
-- ActorClass.scan_actors() since there's no exposed native-iteration
-- primitive other than that.
local function storyHoZeldaActive()
    local ok, actors = pcall(function()
        return ActorClass.scan_actors(Constants.AUTO_TARGET_RANGE)
    end)
    if not ok or actors == nil then
        return false
    end
    for i = 1, #actors, 10 do
        local ptr = actors[i]
        local profName = actors[i + 7]
        if profName == Constants.NAME_HOZELDA and ptr ~= State.zelda then
            return true
        end
    end
    return false
end

function Companion.spawn()
    if State.horse == nil or State.hasSpawnedZelda() then
        return
    end

    local ok, result = pcall(function()
        local view = Hook.View("daHorse_c", State.horse)
        return Actors.spawn_id(
            Constants.NAME_HOZELDA,
            State.posX(State.horse),
            State.posY(State.horse),
            State.posZ(State.horse),
            view.shape_angle.y,
            State.roomNo(State.horse)
        )
    end)

    if not ok or result == nil then
        return
    end

    State.zeldaProcId = result
end

function Companion.despawn()
    if not State.hasSpawnedZelda() then
        return
    end

    if State.zelda ~= nil then
        pcall(function()
            ActorClass.remove_actor(State.zelda)
        end)
    end

    State.zeldaProcId = nil
    State.zelda = nil
end

-- Called once per tick from main.luau, after State.refresh().
function Companion.tick()
    if State.horse == nil then
        Companion.despawn()
        return
    end

    local inScriptedCutscene = horseInDemoMode()
    local storyActive = storyHoZeldaActive()
    local modelHidden = horseModelNotDrawn()

    local hide
    if storyActive then
        Companion.despawn()
        hide = false
    elseif inScriptedCutscene then
        hide = not Settings.showInCutscenes()
        if not horseHasAttachedZelda() and not State.hasSpawnedZelda() then
            Companion.spawn()
        end
    elseif modelHidden then
        hide = true
        if not horseHasAttachedZelda() and not State.hasSpawnedZelda() then
            Companion.spawn()
        end
    elseif not horseHasAttachedZelda() and not State.hasSpawnedZelda() then
        hide = false
        Companion.spawn()
    else
        hide = false
    end

    if State.zelda == nil then
        return
    end

    pcall(function()
        local zelda = Hook.View("daHoZelda_c", State.zelda)
        if hide then
            zelda.actor_status = zelda.actor_status | Constants.STATUS_NODRAW
        else
            zelda.actor_status = zelda.actor_status & ~Constants.STATUS_NODRAW
        end

        if State.horse ~= nil then
            State.setRoomNo(State.zelda, State.roomNo(State.horse))
        end
    end)
end

return Companion
