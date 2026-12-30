-- Shared, per-frame actor-pointer resolution.
--
-- Courage-Reborn's Lua API only ever hands out raw native pointers
-- (lightuserdata) for actors it finds via ActorClass.find_any / find_any_name
-- / ActorClass.scan_actors - there is no "address of a struct field" or
-- "raw pointer from a hook's ctx.self" primitive (verified against
-- pc/src/mod/lua_util.cpp::checkPointer, which requires real lightuserdata).
-- So every module that needs to call a native method on Zelda/Epona/Link
-- goes through this module's cached pointers, refreshed once per tick from
-- main.luau, instead of trying to extract a pointer from inside a hook.

local Player = require("Courage.Player")
local ActorClass = require("Courage.ActorClass")
local Hook = require("Augment.Hook")
local N = require("Augment.Native")
local Constants = require("constants")

local State = {}

-- "current" (an actor_place: pos:cXyz@0, angle:csXyz@12, roomNo:s8@18,
-- field_0x13:u8@19, total 20 bytes) sits at the same universal offset 1452
-- as State.actorView()'s other base fields (include/f_op/f_op_actor.h:245-
-- 249). Unlike cXyz/csXyz themselves, "actor_place" is NOT a struct the AST
-- manifest emits field data for (N.fields("actor_place") returns empty), so
-- View chaining (`actorView.current.pos.x`) fails with a "no field" error.
-- Augment.Native's read/write are plain (pointer, absolute offset, kind)
-- primitives - exactly the same ones View itself is built on - so we use
-- them directly here with the sub-offsets taken straight from the header.
local CURRENT_OFFSET = 1452

function State.posX(ptr) return N.read(ptr, CURRENT_OFFSET + 0, "f32") end
function State.posY(ptr) return N.read(ptr, CURRENT_OFFSET + 4, "f32") end
function State.posZ(ptr) return N.read(ptr, CURRENT_OFFSET + 8, "f32") end
function State.angleX(ptr) return N.read(ptr, CURRENT_OFFSET + 12, "i16") end
function State.angleY(ptr) return N.read(ptr, CURRENT_OFFSET + 14, "i16") end
function State.angleZ(ptr) return N.read(ptr, CURRENT_OFFSET + 16, "i16") end
function State.setAngleX(ptr, v) N.write(ptr, CURRENT_OFFSET + 12, "i16", v) end
function State.setAngleY(ptr, v) N.write(ptr, CURRENT_OFFSET + 14, "i16", v) end
function State.roomNo(ptr) return N.read(ptr, CURRENT_OFFSET + 18, "i8") end
function State.setRoomNo(ptr, v) N.write(ptr, CURRENT_OFFSET + 18, "i8", v) end

-- Reads a raw actor pointer (lightuserdata) out of a daPy_actorKeep_c
-- {mID:u32@0, mActor:ptr@8} embedded at keepOffset on some actor. Views
-- auto-wrap any "ptr"-kind field that declares a C++ view type
-- (readField()'s `f.view ~= ""` branch), and here that declared view is
-- "fopAc_ac_c" - a struct the manifest has no field data for - so chaining
-- `someView.someKeepField.mActor` only ever yields an unusable, fieldless
-- View, never the raw pointer itself. Reading the pointer directly via
-- Augment.Native sidesteps the auto-wrap entirely.
function State.readKeepActor(ptr, keepOffset)
    return N.read(ptr, keepOffset + 8, "ptr")
end

State.zeldaProcId = nil -- fpc_ProcID returned by Actors.spawn_id, cached until despawn.
State.zelda = nil -- raw actor pointer, refreshed every tick while spawned.
State.horse = nil -- raw actor pointer, refreshed every tick (may be nil if not riding Epona).
State.player = nil -- raw actor pointer (Link), refreshed every tick.

function State.hasSpawnedZelda()
    return State.zeldaProcId ~= nil
end

-- Re-resolves cached pointers for this frame. Must run before any other
-- module's tick logic touches State.zelda/horse/player.
function State.refresh()
    State.player = Player.actor()

    if State.zeldaProcId ~= nil then
        State.zelda = ActorClass.find_any(State.zeldaProcId)
        -- The spawn request can still be queued (fpcM_IsCreating-style delay)
        -- or the actor may have been removed by something else entirely; in
        -- both cases find_any simply returns nil and we just wait/no-op.
    else
        State.zelda = nil
    end

    -- NAME_HORSE = fpcNm_HORSE_e. This assumes Epona is a plain "find by
    -- engine name id" actor; unlike ActorClass.scan_actors() this is NOT
    -- limited to a radius around the player and doesn't depend on Epona's
    -- group classification, so it should find her anywhere she's loaded.
    State.horse = ActorClass.find_any_name(Constants.NAME_HORSE)
end

-- Reads an arbitrary actor's universal fopAc_ac_c base fields (current,
-- shape_angle, eyePos, health, actor_status, id) off a raw pointer whose
-- concrete class isn't known (e.g. an enemy found via scan_actors()).
--
-- "fopAc_ac_c" is not itself a struct the generator emits field data for, but
-- every concrete actor class flattens these base fields at IDENTICAL
-- offsets (confirmed across 700 actor classes in the AST manifest: current@
-- 1452, shape_angle@1472, actor_status@1400, eyePos@1572, health@1618,
-- id@12). So any concrete actor struct's field table works equally well for
-- reading them off a pointer of a *different* concrete type - we just use
-- "daPy_py_c" (Link's own class, always present) as a stand-in. Do NOT use
-- this for any field outside that universal base-class set.
function State.actorView(ptr)
    if ptr == nil then
        return nil
    end
    return Hook.View("daPy_py_c", ptr)
end

return State
