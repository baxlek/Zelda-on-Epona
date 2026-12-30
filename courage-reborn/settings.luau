-- Persistent settings, backed by Petrichor's per-mod JSON key/value store
-- (Petrichor.Storage: store/retrieve/save/clear/clear_all/default). This
-- replaces the original Dusklight build's ConfigService cvars + mods panel
-- UI; Courage-Reborn's settings UI helper (Courage.Settings/Courage.UI) was
-- not wired up here since it is a separate, more involved UI-schema API -
-- see PORTING_NOTES.md.

local Storage = require("Petrichor.Storage")

local Settings = {}

-- All three default to false, matching the original mod's
-- ConfigVarDesc.default_bool values (src/mod.cpp register_var calls).
Storage.default("showInCutscenes", false)
Storage.default("autoTargetEnemies", false)
Storage.default("eponaFollowDismounted", false)

function Settings.showInCutscenes()
    return Storage.retrieve("showInCutscenes") == true
end

function Settings.autoTargetEnemies()
    return Storage.retrieve("autoTargetEnemies") == true
end

function Settings.eponaFollowDismounted()
    return Storage.retrieve("eponaFollowDismounted") == true
end

function Settings.set(key, value)
    Storage.store(key, value)
    Storage.save()
end

return Settings
