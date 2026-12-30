-- Shared fixed-point angle math matching the engine's s16 angle convention
-- (full circle = 0x10000, 0 = +Z axis, positive turns toward +X), used by
-- several modules to replicate cLib_targetAngleY/cLib_addCalcAngleS/
-- cLib_distanceAngleS/cM_atan2s without needing the address-of a struct
-- field that those native calls would otherwise require.
--
-- Ground truth: SSystem/SComponent/c_lib.cpp:276-307 (addCalcAngleS),
-- :498-500 (targetAngleY), :545-547 (distanceAngleS);
-- SSystem/SComponent/c_math.cpp:132-184 (cM_atan2s, full circle = 0x10000).
--
-- NOT faithfully ported: cLib_addCalcAngleS's per-frame delta-time
-- accumulation (dtStepS) and the eased tapering curve near the target
-- (easedAngleStep) are simplified here to a plain clamped linear step. This
-- should look and feel close but will not bit-match the original's easing.

local Angle = {}

local TWO_PI = 2 * math.pi
local S16_SCALE = 65536.0 / TWO_PI

local function wrapS16(v)
    v = v % 65536
    if v >= 32768 then
        v = v - 65536
    end
    return v
end

-- dx/dz: a destination-minus-origin delta on the XZ plane.
function Angle.atan2S(dx, dz)
    if dx == 0 and dz == 0 then
        return 0
    end
    return wrapS16(math.floor(math.atan2(dx, dz) * S16_SCALE + 0.5))
end

function Angle.targetAngleY(fromX, fromZ, toX, toZ)
    return Angle.atan2S(toX - fromX, toZ - fromZ)
end

function Angle.distanceAngleS(a, b)
    return math.abs(wrapS16(a - b))
end

-- Returns the new angle value (simplified clamped-step approximation of
-- cLib_addCalcAngleS; see header comment).
function Angle.addCalcAngleS(current, target, scale, maxStep, minStep)
    local diff = wrapS16(target - current)
    if diff == 0 then
        return current
    end

    local step
    if scale == 0 then
        step = diff
    else
        step = diff / scale
    end

    if step > 0 and step < minStep then
        step = minStep
    elseif step < 0 and step > -minStep then
        step = -minStep
    end
    if step > maxStep then
        step = maxStep
    elseif step < -maxStep then
        step = -maxStep
    end

    local result = wrapS16(current + step)
    -- Avoid overshoot: if the step would cross the target, snap to it.
    if (diff > 0) ~= (wrapS16(target - result) > 0) then
        result = target
    end
    return result
end

function Angle.clampS16(v, lo, hi)
    if v < lo then
        return lo
    elseif v > hi then
        return hi
    end
    return v
end

return Angle
