# Porting notes: Courage-Reborn build

This directory is a from-scratch Luau port of the native Dusklight mod
(`src/mod.cpp`, `CMakeLists.txt`) for
[Courage-Reborn](https://github.com/Linifadomra/Courage-Reborn), a separate
Twilight Princess PC decompilation project with its own mod loader
(Petrichor) and native-hooking framework (Augment), exposed to mods only as
a Luau/`.crm` scripting API - there is no C++/native plugin path like
Dusklight's. The two builds are completely independent and maintained in
parallel; nothing here touches `src/mod.cpp` or the original CMake build.

**This port is unverified**: it was written entirely against Augment's/
Petrichor's/Courage-Reborn's public source (cloned for research, not vendored
here) and the project's own AST manifest of native symbols/offsets, but it
could not be compiled, loaded, or run in-game in this environment. Treat it
as a best-effort starting point, not a tested release.

## Layout

| File | Purpose |
|---|---|
| `mod.json` | Petrichor mod manifest (`entry: main.luau`). |
| `main.luau` | Entry point class (`mod("ZeldaOnEponaCR")`); wires up every module's hooks in `:init()` and drives the per-tick refresh in `:tick()`. |
| `state.luau` | Shared per-tick actor-pointer cache (Zelda/Epona/Link) plus every low-level `Augment.Native` field read/write helper used to work around the phantom-struct bugs below. |
| `constants.luau` | Engine ids/offsets/tuning constants, with citations. |
| `angle.luau` | Pure-Lua reimplementation of the engine's s16 angle math (`cM_atan2s`, `cLib_addCalcAngleS`-style stepping). |
| `settings.luau` | User-facing toggles, backed by `Petrichor.Storage` instead of Dusklight's `ConfigService`. |
| `companion.luau` | Spawns/despawns/hides the companion Zelda actor, room-number sync. |
| `follow.luau` | Epona "follow when dismounted" + combat-reaction suppression. |
| `targeting.luau` | Zelda's auto-aim-at-nearest-enemy bow behavior. |
| `light_arrow.luau` | Redirects Zelda's Light Arrows at her current bow target; keeps her nocked arrow visible in first person. |

## Two "phantom struct" bugs (read this before touching field access)

Courage-Reborn's `Hook.View(structName, ptr)` system builds field access from
an AST-derived manifest of struct layouts. Two C++ types used **everywhere**
for actor position/identity data are not emitted as struct entries in that
manifest, even though the engine fields that declare them are real and at
real offsets:

1. **`actor_place`** - the type of every actor's `home`/`old`/`current`
   fields (`pos: cXyz`, `angle: csXyz`, `roomNo: s8`, 20 bytes total,
   `include/f_op/f_op_actor.h:245-250`). `someView.current.pos.x` throws a
   "no field" error, because `View("actor_place", ...)` has no registered
   fields to chain through.
2. **`fopAc_ac_c`** - the common actor base class, used as the declared
   `.view` for raw actor-pointer fields like `daPy_actorKeep_c.mActor`. Here
   the failure is silent and worse: `View("fopAc_ac_c", ptr)` does not error
   on construction (an unregistered struct name just yields an empty,
   fieldless view), so `someKeep.mActor` returns a non-nil object that is
   *not* a usable pointer and will never match any later `== otherPtr`
   identity check or support any field read.

Both are worked around in `state.luau` by going around `Hook.View` entirely
and reading/writing through `Augment.Native`'s raw `(pointer, absolute
offset, kind)` primitives instead (`State.posX/Y/Z`, `State.angleX/Y`,
`State.roomNo`, `State.readKeepActor`, etc.). **Any new code that needs an
actor's position/angle/room or a `daPy_actorKeep_c`'s tracked actor pointer
must go through one of these helpers, never through `View` chaining.** If you
add a field access elsewhere in the engine and aren't sure whether its
declared struct type is "real" from Lua's perspective, check whether it
appears in `pc/generated/courage_ast_manifest.json`'s `structs` list before
assuming `View` chaining will work - construction never errors either way,
so a missing struct is not necessarily obvious from testing alone.

## No "address of a field" primitive

Augment's Lua bindings only ever hand out two kinds of pointer: actor
pointers obtained from `Courage.ActorClass`/`Courage.Actors`/`Courage.Player`,
and (for `"ptr"`-kind, view-less function returns only) a hook's `ctx.ret`.
There is no way to take the address of:
* an array element (e.g. `horse->m_tgco_cyl[0]`),
* an embedded (non-pointer) struct member (e.g. `zelda->mSound`), or
* a hook's own `ctx.self` (it is always a `View`, which never exposes its
  underlying pointer - confirmed against Augment's `View()` constructor).

Every "NOT ported" bullet below that mentions "no address-of primitive" is a
consequence of this one limitation. The one place this port works around it
anyway (`light_arrow.luau`) does so by caching a raw pointer from a
**different** hook's `ctx.ret` (`daArrow_c_makeArrow`, whose return is a bare
`ptr` with no struct view attached) and looking it up again later by actor
id - this is a narrow trick, not a general solution, and assumes `makeArrow`
runs once per arrow before `arrowShooting` fires for the same arrow.

## Native BOOL/u8/u32 returns are not Lua booleans

`Mixin.call` returns whatever the manifest says the function returns; for
`BOOL`/`u8`/`u32`-typed predicates (e.g. `checkSingleRide`,
`checkHorseDemoMode`, `checkRodeoMode`) that is a plain Lua number (0 or
nonzero), never `true`/`false`. Comparing the result with `== true` always
evaluates to `false`. Every module works around this with a local
`callBool()` helper (`r ~= nil and r ~= 0`). This does **not** apply to
`Petrichor.Storage.retrieve`, which genuinely returns Lua booleans for
boolean-typed keys.

## Feature-by-feature porting status

### Companion spawn/visibility (`companion.luau`)
Ported: spawn-when-no-companion-attached trigger, NODRAW-bit hide/show (in
place of the original's matrix-scale hide trick), per-tick room-number sync.

Not ported:
* The custom front-of-horse / dual-ride matrix blend position and the
  turn-stand lean blend (needs `&zelda->current.pos` as a native argument -
  no address-of primitive). Falls back to Epona's own escort-animation
  positioning.
* `is_title_screen()`/`is_always_hidden_cutscene()` scene/event-name
  introspection and the scripted-remount special case - no confirmed Lua API
  exposes the running event/cutscene name. Simplified to
  `checkHorseDemoMode()`.
* The NPC-proxy dialogue system's visibility override (out of scope; see
  "Dialogue" below).

### Epona follow-when-dismounted (`follow.luau`)
Ported: synthetic stick-input approach/stop/facing logic, combat-reaction
suppression (search/turn/anim suppression half).

Not ported:
* Clearing an *already-latched* hit reaction
  (`m_tgco_cyl[*].ClrTgHit()`/`m_head_sph.ClrTgHit()`) - these are member
  calls on embedded collision-shape array elements (no address-of
  primitive). Only "don't start a new reaction" is ported; a reaction
  already in progress cannot be force-cleared.
* The "let her rear up if she's about to trample her dismounted rider"
  escape hatch (same array-element-address limitation) - suppression is
  unconditional instead.

### Bow auto-targeting (`targeting.luau`)
Ported: nearest-enemy search/cone/range, animation-state-machine driving via
`Mixin.call`, a simplified head-tracking lerp.

Not ported:
* The per-array-slot animation frame-blend sync (array-element address).
* `mSound.startCreatureSound[...]` bow SFX (embedded struct address).
* HIO debug tuning pointer for the bow cone hysteresis band - replaced by a
  fixed `Constants.AUTO_TARGET_CONE`.
* Ganondorf-specific escort-cutscene/piyo special cases - intentionally
  dropped (this mod generalizes targeting to any enemy).
* `dComIfGp_checkPlayerStatus0`/demo-mode/elec-damage special animation
  branches.
* `setEyeMove`/`clearEyeMove` native head tracking (needs a `cXyz` field
  address) - replaced by a plain Lua lerp into `mNeckAngle`.

### Light Arrow redirect + visibility (`light_arrow.luau`)
Ported: redirect toward the current bow target, first-person
draw-suppression-timer fix. See the address-of caveat above regarding how
the arrow's own raw pointer is obtained; this is the one place in the port
that depends on a hook call-order assumption (`makeArrow` before
`arrowShooting`) that could not be verified at runtime.

### Settings (`settings.luau`)
Ported: the three boolean toggles, now backed by `Petrichor.Storage` instead
of Dusklight's `ConfigService`/mods-panel UI.

Not ported: wiring these into Courage-Reborn's own settings-UI schema API
(`Courage.Settings`/`Courage.UI`) - a separate, more involved API that was
out of scope for this pass. Toggle the stored keys directly
(`Settings.set(key, value)`) until a UI is added.

### Dialogue / NPC-proxy lock-on system
Not ported at all. The original mod's NPC-proxy dialogue/lock-on system
(speaker ids, `dAttention_c` condition-bit latching, lock-on distance-table
overrides, `mCurAngle.y` sync - see this repository's own memory notes on
those subsystems) depends on several more native member-function calls on
embedded/array-element fields than this pass attempted to port, and was
judged out of scope for an initial Courage-Reborn build.

## Build / install

There is no compiled artifact to build here - Petrichor loads `.luau` source
directly. Package this directory (or a zip of it) as the mod's folder
alongside `mod.json`, matching whatever install path Courage-Reborn's
Petrichor build expects for Luau-type mods (see Courage-Reborn's own mod
installation docs). No PC-native build step, CMake, or devkitPPC toolchain
is involved for this build target.
