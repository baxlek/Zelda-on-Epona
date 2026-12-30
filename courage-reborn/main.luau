-- Petrichor mod entry point. Mirrors src/mod.cpp's hook registration (done
-- once at module-load time via DEFINE_HOOK/static initializers) and its
-- mod_update() per-frame driver, but through Petrichor's class-based
-- lifecycle (see Petrichor.Mod / standard.luau's mod() helper: this file
-- must `return` the class itself, not an instance - the native loader calls
-- .new() for us, which auto-invokes :init()).
local State = require("state")
local Companion = require("companion")
local Targeting = require("targeting")
local Follow = require("follow")
local LightArrow = require("light_arrow")

local ZeldaOnEponaCR = mod("ZeldaOnEponaCR")

function ZeldaOnEponaCR:init()
    Targeting.register(self)
    Follow.register(self)
    LightArrow.register(self)
end

function ZeldaOnEponaCR:tick()
    State.refresh()
    Companion.tick()
end

function ZeldaOnEponaCR:shutdown()
    Companion.despawn()
end

return ZeldaOnEponaCR
