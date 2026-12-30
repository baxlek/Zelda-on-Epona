-- Ports two small daArrow_c post-hooks from src/mod.cpp:
--  * on_arrow_shooting_post: when our spawned Zelda fires a Light Arrow
--    while auto-targeting is on, redirects it toward her current bow target
--    (zelda->mGndAcKeep.getActor()->eyePos) instead of wherever she was
--    visually aiming.
--  * on_arrow_execute_post: keeps her nocked Light Arrow visible in first
--    person by zeroing the draw-suppression timer every tick (see the
--    "light arrow first-person visibility" fact for why vanilla hides it).
--
-- The redirect hook needs the arrow's own RAW pointer (to read current.pos
-- and write current.angle.x/y, both inside the phantom "actor_place" type -
-- see state.luau's header comment), but a hook's ctx.self is only ever a
-- View, which never exposes its underlying pointer (View's __index has no
-- escape hatch - confirmed against pc/src/mod/luau/augment_hook.luau's
-- View() constructor). daArrow_c_makeArrow, however, is confirmed via the
-- AST manifest to return a bare "ptr" with no struct view attached, so
-- ctx.ret there IS the genuine raw pointer (ctxMeta's "ret" handler only
-- auto-wraps "struct:X"-kind returns; a plain "ptr" kind falls through to
-- N.read(raw.ret, 0, "ptr")). We cache that pointer by actor id and look it
-- up again from the (View-only) arrowShooting hook.
--
-- This assumes makeArrow runs once, before arrowShooting, for a given arrow
-- id - true for a freshly fired arrow, but unverified for any pooled-reuse
-- case Courage-Reborn might have that Dusklight's TP decomp didn't. See
-- PORTING_NOTES.md.
local State = require("state")
local Constants = require("constants")
local Settings = require("settings")
local Angle = require("angle")

local LightArrow = {}

-- id -> raw arrow pointer, populated by daArrow_c_makeArrow's :after hook.
local s_arrowPointers = {}

local function isOurLightArrow(selfView)
    if selfView == nil or State.zeldaProcId == nil then
        return false
    end
    if selfView.mArrowType ~= Constants.ARROW_TYPE_LIGHT then
        return false
    end
    -- daPy_actorKeep_c is a real manifest struct (unlike fopAc_ac_c), so
    -- reading its mID sub-field through View works fine; this mirrors
    -- is_spawned_zelda()'s "owner->id == s_spawnedZeldaId" check without
    -- ever needing the owner's own raw pointer.
    return selfView.field_0xa08.mID == State.zeldaProcId
end

function LightArrow.register(mod)
    mod:after("daArrow_c_makeArrow", function(ctx)
        local ptr = ctx.ret
        if ptr == nil then
            return
        end
        local id = State.actorView(ptr).id
        if id ~= nil then
            s_arrowPointers[id] = ptr
        end
    end)

    mod:after("daArrow_c_~daArrow_c", function(ctx)
        if ctx.self ~= nil then
            s_arrowPointers[ctx.self.id] = nil
        end
    end)

    mod:after("daArrow_c_arrowShooting", function(ctx)
        if not Settings.autoTargetEnemies() or not isOurLightArrow(ctx.self) then
            return
        end

        pcall(function()
            local arrowPtr = s_arrowPointers[ctx.self.id]
            if arrowPtr == nil then
                return
            end

            local targetPtr = State.readKeepActor(State.zelda, Constants.HOZELDA_GND_AC_KEEP_OFFSET)
            if targetPtr == nil then
                return
            end
            local target = State.actorView(targetPtr)

            local dx = target.eyePos.x - State.posX(arrowPtr)
            local dy = target.eyePos.y - State.posY(arrowPtr)
            local dz = target.eyePos.z - State.posZ(arrowPtr)
            local len = math.sqrt(dx * dx + dy * dy + dz * dz)
            if len < 1.0 then
                return
            end

            local horizLen = math.sqrt(dx * dx + dz * dz)
            -- cXyz::atan2sY_XZ() = cM_atan2s(-y, absXZ()); atan2sX_Z() =
            -- cM_atan2s(x, z). Angle.atan2S(a, b) == cM_atan2s(a, b).
            State.setAngleX(arrowPtr, -Angle.atan2S(-dy, horizLen))
            local angleY = Angle.atan2S(dx, dz)
            State.setAngleY(arrowPtr, angleY)

            local arrow = ctx.self
            arrow.shape_angle.y = angleY

            -- cXyz::normalizeZP(): by this point len >= 1.0 is guaranteed
            -- (checked above), so this is just a plain normalize.
            local flySpeed = arrow.field_0x99c
            arrow.speed.x = (dx / len) * flySpeed
            arrow.speed.y = (dy / len) * flySpeed
            arrow.speed.z = (dz / len) * flySpeed
        end)
    end)

    mod:after("daArrow_c_execute", function(ctx)
        if not isOurLightArrow(ctx.self) then
            return
        end
        -- field_0x942 is a plain u8 directly on daArrow_c (not part of the
        -- phantom actor_place type), so this plain View write needs no
        -- raw-pointer workaround.
        ctx.self.field_0x942 = 0
    end)
end

return LightArrow
