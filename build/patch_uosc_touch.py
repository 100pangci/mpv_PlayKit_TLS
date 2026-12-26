"""Install and validate the Windows-only native-touch integration for uosc.

The generic UI-scale patch (build/patch_uosc.py) stays unchanged and continues
to apply to both platforms.  This module adds the Windows-only second stage:

* installs the original Lua modules from scripts/windows/touch/ into
  portable_config/scripts/uosc/lib/playkit_touch/;
* patches main.lua (base scale + touch layout multiplier + adapter loader),
  lib/cursor.lua (touch/mouse hooks), elements/Element.lua (touch visibility)
  elements/Elements.lua (touch proximity policy) and elements/Timeline.lua
  (thumbnail previews while dragging with a finger).

Every modified uosc file receives a distinct versioned marker.  All anchors
and the existing patched state are checked before any file is written; partial
application, missing anchors or duplicate anchors fail loudly with the file,
uosc version and patch site.
"""

from __future__ import annotations

import os
import re
from pathlib import Path

from .common import ROOT, copy_file, fail, log
from .patch_uosc import SCALE_PATCH

TOUCH_MARKER = "-- Modified by mpv PlayKit touch integration"
TOUCH_VERSION = "playkit-touch v1"
TOUCH_DATE = "2026-12-26"
TOUCH_TAG = f"{TOUCH_MARKER} ({TOUCH_VERSION}, {TOUCH_DATE})"

TOUCH_MODULES = ("gestures.lua", "adapter.lua", "hud.lua")
MODULE_DIR = "portable_config/scripts/uosc/lib/playkit_touch"
TOUCH_FILES = [
    f"{MODULE_DIR}/{name}" for name in TOUCH_MODULES
] + ["portable_config/script-opts/playkit_touch.conf"]

UOSC_MAIN = "portable_config/scripts/uosc/main.lua"
UOSC_CURSOR = "portable_config/scripts/uosc/lib/cursor.lua"
UOSC_ELEMENT = "portable_config/scripts/uosc/elements/Element.lua"
UOSC_ELEMENTS = "portable_config/scripts/uosc/elements/Elements.lua"
UOSC_TIMELINE = "portable_config/scripts/uosc/elements/Timeline.lua"
UOSC_TOUCH_PATCHED_FILES = (UOSC_MAIN, UOSC_CURSOR, UOSC_ELEMENT, UOSC_ELEMENTS, UOSC_TIMELINE)

# ---------------------------------------------------------------------------
# main.lua
# ---------------------------------------------------------------------------
MAIN_SCALE_REPLACEMENT = (
    "\t-- Modified by mpv PlayKit on 2026-10-31: `scale=0` selects a factor\n"
    "\t-- derived from the shorter side of the current display (1080p -> 100%)\n"
    "\t-- instead of the OS HiDPI factor, and follows the window when it is moved\n"
    "\t-- to another display.  Non-zero values keep upstream behaviour.\n"
    f"\t{TOUCH_TAG}: keep the computed value as state.base_scale and\n"
    "\t-- apply the Windows touch layout multiplier without cumulative drift.\n"
    "\tlocal user_scale = options.scale\n"
    "\tif user_scale == 0 then\n"
    "\t\tlocal dw = mp.get_property_number('display-width', 0) or 0\n"
    "\t\tlocal dh = mp.get_property_number('display-height', 0) or 0\n"
    "\t\tlocal shorter = math.min(dw, dh)\n"
    "\t\tlocal factor = shorter > 0 and shorter / 1080 or 1\n"
    "\t\tstate.base_scale = (tonumber(string.format('%.2f', factor)) or 1)\n"
    "\t\t\t* (state.fullormaxed and options.scale_fullscreen or 1)\n"
    "\telse\n"
    "\t\tstate.base_scale = (state.hidpi_scale or 1)\n"
    "\t\t\t* (state.fullormaxed and options.scale_fullscreen or user_scale)\n"
    "\tend\n"
    "\tlocal touch_runtime = rawget(_G, 'playkit_touch_runtime')\n"
    "\tlocal touch_layout_scale = (touch_runtime and touch_runtime.layout_scale) or 1\n"
    "\tstate.scale = state.base_scale * touch_layout_scale"
)

MAIN_LOADER_ANCHOR = (
    "-- Initial commit\n"
    "Manager:disable('user', options.disable_elements)\n"
)
MAIN_LOADER_REPLACEMENT = (
    MAIN_LOADER_ANCHOR
    + f"\n{TOUCH_TAG}:\n"
    "-- Load the Windows-only native touch adapter inside uosc's Lua environment\n"
    "-- so touch gestures and uosc control zones share one owner.  Any failure\n"
    "-- leaves the upstream mouse/touch cursor path untouched.\n"
    "if state.platform == 'windows' then\n"
    "\tlocal ok, plugin = pcall(require, 'lib/playkit_touch.adapter')\n"
    "\tif ok and type(plugin) == 'table' and plugin.attach then\n"
    "\t\tlocal attached, err = pcall(plugin.attach)\n"
    "\t\tif not attached then\n"
    "\t\t\tmsg.warn('playkit_touch: disabled after initialization failure: ' .. tostring(err))\n"
    "\t\tend\n"
    "\telse\n"
    "\t\tmsg.warn('playkit_touch: disabled after load failure: ' .. tostring(plugin))\n"
    "\tend\n"
    "end\n"
)

# ---------------------------------------------------------------------------
# lib/cursor.lua
# ---------------------------------------------------------------------------
CURSOR_TRIGGER_ANCHOR = (
    "function cursor:trigger(event, shortcut)\n"
    "\tlocal forward, zone_handled = true, false"
)
CURSOR_TRIGGER_REPLACEMENT = (
    f"{TOUCH_TAG}:\n"
    "-- touch dispatch uses opts.touch so unhandled touch events never fall\n"
    "-- back to mouse key bindings or the mouse autohide timer.\n"
    "function cursor:trigger(event, shortcut, opts)\n"
    "\tlocal touch_mode = opts and opts.touch == true\n"
    "\tlocal forward, zone_handled = true, false"
)

CURSOR_FORWARD_ANCHOR = (
    "\t\t-- Forward unhandled events.\n"
    "\t\tif forward then"
)
CURSOR_FORWARD_REPLACEMENT = (
    f"\t\t-- {TOUCH_TAG}: never forward touch dispatch as a mouse binding.\n"
    "\t\t-- Forward unhandled events.\n"
    "\t\tif forward and not touch_mode then"
)

CURSOR_AUTOHIDE_ANCHOR = (
    "\t-- Refresh cursor autohide timer.\n"
    "\tself:queue_autohide()\n"
    "end"
)
CURSOR_AUTOHIDE_REPLACEMENT = (
    f"\t-- {TOUCH_TAG}: direct touch dispatch uses the touch visibility timer.\n"
    "\t-- Refresh cursor autohide timer.\n"
    "\tif not touch_mode then self:queue_autohide() end\n"
    "end"
)

CURSOR_CREATE_ANCHOR = (
    "function cursor:create_handler(event, shortcut, cb)\n"
    "\treturn function()\n"
    "\t\tif self.disabled then return end\n"
    "\t\tif cb then cb(shortcut) end\n"
    "\t\tself:trigger(event, shortcut)\n"
    "\tend\n"
    "end"
)
CURSOR_CREATE_REPLACEMENT = (
    f"{TOUCH_TAG}:\n"
    "-- Notify the touch adapter before and after real mouse events: the first\n"
    "-- mouse event cancels an uncommitted touch gesture and is dispatched once\n"
    "-- against the visible hitboxes, then the mouse layout is restored.\n"
    "function cursor:create_handler(event, shortcut, cb)\n"
    "\treturn function()\n"
    "\t\tif self.disabled then return end\n"
    "\t\tlocal hooks = rawget(_G, 'playkit_touch_hooks')\n"
    "\t\tif hooks and hooks.before_mouse_event then\n"
    "\t\t\tlocal ok, allow = pcall(hooks.before_mouse_event, event, shortcut)\n"
    "\t\t\tif not ok then\n"
    "\t\t\t\tmsg.error('playkit_touch: ' .. tostring(allow))\n"
    "\t\t\telseif allow == false then\n"
    "\t\t\t\treturn\n"
    "\t\t\tend\n"
    "\t\tend\n"
    "\t\tif cb then cb(shortcut) end\n"
    "\t\tself:trigger(event, shortcut)\n"
    "\t\tif hooks and hooks.after_mouse_event then\n"
    "\t\t\tlocal ok, err = pcall(hooks.after_mouse_event, event, shortcut)\n"
    "\t\t\tif not ok then msg.error('playkit_touch: ' .. tostring(err)) end\n"
    "\t\tend\n"
    "\tend\n"
    "end"
)

CURSOR_MOUSE_ANCHOR = (
    "local function handle_mouse_pos(_, mouse)\n"
    "\tif not mouse or cursor.disabled then return end\n"
    "\tif cursor.last_hover and not mouse.hover then\n"
    "\t\tcursor:leave()\n"
    "\telseif not (cursor.last_hover == false and mouse.hover == false) then -- filters out duplicate mouse out events\n"
    "\t\tcursor:move(mouse.x, mouse.y)\n"
    "\tend\n"
    "\tcursor.last_hover = mouse.hover\n"
    "end"
)
CURSOR_MOUSE_REPLACEMENT = (
    f"{TOUCH_TAG}:\n"
    "-- While touch mode is active the adapter filters suspicious mouse-pos\n"
    "-- callbacks and only lets a real takeover move uosc's cursor.\n"
    "local function handle_mouse_pos(_, mouse)\n"
    "\tdo\n"
    "\t\tlocal hooks = rawget(_G, 'playkit_touch_hooks')\n"
    "\t\tif hooks and hooks.mouse_pos then\n"
    "\t\t\tlocal ok, allow = pcall(hooks.mouse_pos, mouse)\n"
    "\t\t\tif not ok then\n"
    "\t\t\t\tmsg.error('playkit_touch: ' .. tostring(allow))\n"
    "\t\t\t\tallow = true\n"
    "\t\t\tend\n"
    "\t\t\tif not allow then return end\n"
    "\t\tend\n"
    "\tend\n"
    "\tif not mouse or cursor.disabled then return end\n"
    "\tif cursor.last_hover and not mouse.hover then\n"
    "\t\tcursor:leave()\n"
    "\telseif not (cursor.last_hover == false and mouse.hover == false) then -- filters out duplicate mouse out events\n"
    "\t\tcursor:move(mouse.x, mouse.y)\n"
    "\tend\n"
    "\tcursor.last_hover = mouse.hover\n"
    "end"
)

CURSOR_TOUCH_ANCHOR = (
    "local function handle_touch_pos(_, touches)\n"
    "\tif not touches or cursor.disabled then return end\n"
    "\tlocal touch = touches[1]\n"
    "\tif touch then\n"
    "\t\tcursor:move(touch.x, touch.y)\n"
    "\tend\n"
    "end"
)
CURSOR_TOUCH_REPLACEMENT = (
    f"{TOUCH_TAG}:\n"
    "-- When the Windows adapter is active it owns touch-pos entirely; otherwise\n"
    "-- the upstream first-finger cursor path below runs unchanged.\n"
    "local function handle_touch_pos(_, touches)\n"
    "\tlocal hooks = rawget(_G, 'playkit_touch_hooks')\n"
    "\tif hooks and hooks.touch_pos then\n"
    "\t\tlocal ok, handled = pcall(hooks.touch_pos, touches)\n"
    "\t\tif not ok then\n"
    "\t\t\tmsg.error('playkit_touch: ' .. tostring(handled))\n"
    "\t\t\t\thandled = false\n"
    "\t\tend\n"
    "\t\tif handled then return end\n"
    "\tend\n"
    "\tif not touches or cursor.disabled then return end\n"
    "\tlocal touch = touches[1]\n"
    "\tif touch then\n"
    "\t\tcursor:move(touch.x, touch.y)\n"
    "\tend\n"
    "end"
)

CURSOR_ALLOW_AUTOHIDE_ANCHOR = (
    "function cursor:is_autohide_allowed()\n"
    "\treturn options.autohide and (not self.autohide_fs_only or state.fullscreen)\n"
    "\t\tand not self.is_dragging_prevented\n"
    "\t\tand not Menu:is_open()\n"
    "end"
)
CURSOR_ALLOW_AUTOHIDE_REPLACEMENT = (
    "function cursor:is_autohide_allowed()\n"
    f"\t{TOUCH_TAG}: touch mode has its own show/auto-hide/timer state.\n"
    "\tdo\n"
    "\t\tlocal hooks = rawget(_G, 'playkit_touch_hooks')\n"
    "\t\tif hooks and hooks.is_touch_mode and hooks.is_touch_mode() then return false end\n"
    "\tend\n"
    "\treturn options.autohide and (not self.autohide_fs_only or state.fullscreen)\n"
    "\t\tand not self.is_dragging_prevented\n"
    "\t\tand not Menu:is_open()\n"
    "end"
)

# ---------------------------------------------------------------------------
# elements/Element.lua
# ---------------------------------------------------------------------------
ELEMENT_VISIBILITY_ANCHOR = (
    "\treturn anchor_visibility == -1 and 0 or math.max(self.proximity, anchor_visibility, self.min_visibility)\n"
    "end"
)
ELEMENT_VISIBILITY_REPLACEMENT = (
    f"\t{TOUCH_TAG}: touch mode drives control visibility explicitly\n"
    "\t-- instead of letting the last finger position act as mouse hover.\n"
    "\tlocal touch_visibility = 0\n"
    "\tlocal hooks = rawget(_G, 'playkit_touch_hooks')\n"
    "\tif hooks and hooks.element_visibility then\n"
    "\t\ttouch_visibility = hooks.element_visibility(self) or 0\n"
    "\tend\n"
    "\treturn anchor_visibility == -1 and 0 or math.max(self.proximity, anchor_visibility, self.min_visibility, touch_visibility)\n"
    "end"
)

# ---------------------------------------------------------------------------
# elements/Elements.lua
# ---------------------------------------------------------------------------
ELEMENTS_PROXIMITY_ANCHOR = (
    "\t\t\t-- If curtain is open, we disable all elements set to rendered below it\n"
    "\t\t\tif not element.ignores_curtain and element.render_order < curtain_render_order then\n"
    "\t\t\t\telement:reset_proximity()\n"
    "\t\t\telse\n"
    "\t\t\t\telement:update_proximity()\n"
    "\t\t\tend"
)
ELEMENTS_PROXIMITY_REPLACEMENT = (
    "\t\t\t-- If curtain is open, we disable all elements set to rendered below it\n"
    f"\t\t\t-- {TOUCH_TAG}: fingers have no hover; non-menu elements reset\n"
    "\t\t\t-- proximity in touch mode while the menu keeps its modal hit test.\n"
    "\t\t\tif not element.ignores_curtain and element.render_order < curtain_render_order then\n"
    "\t\t\t\telement:reset_proximity()\n"
    "\t\t\telse\n"
    "\t\t\t\tlocal hooks = rawget(_G, 'playkit_touch_hooks')\n"
    "\t\t\t\tif hooks and hooks.ignore_proximity and hooks.ignore_proximity(element) then\n"
    "\t\t\t\t\telement:reset_proximity()\n"
    "\t\t\t\telse\n"
    "\t\t\t\t\telement:update_proximity()\n"
    "\t\t\t\tend\n"
    "\t\t\tend"
)

# Keep upstream cursor geometry, timestamp/rebase handling, thumbnail ownership
# and clearing. Only the distance gate during a touch drag differs.
TIMELINE_THUMB_ANCHOR = (
    "\t\t-- Thumbnail\n"
    "\t\tif not thumbnail.disabled\n"
    "\t\t\tand (not self.pressed or self.pressed.distance < 5)"
)
TIMELINE_THUMB_REPLACEMENT = (
    f"\t\t-- {TOUCH_TAG}: keep thumbnail visible during touch scrubbing.\n"
    "\t\tlocal hooks = rawget(_G, 'playkit_touch_hooks')\n"
    "\t\tlocal preview\n"
    "\t\tif self.pressed and hooks and hooks.timeline_preview then preview = hooks.timeline_preview() end\n"
    "\t\tif preview == nil then preview = not self.pressed or self.pressed.distance < 5 end\n"
    "\t\tif not thumbnail.disabled and preview"
)

PATCH_SITES = {
    UOSC_MAIN: [
        ("base-scale-and-touch-multiplier", SCALE_PATCH, MAIN_SCALE_REPLACEMENT),
        ("adapter-loader", MAIN_LOADER_ANCHOR, MAIN_LOADER_REPLACEMENT),
    ],
    UOSC_CURSOR: [
        ("trigger-touch-option", CURSOR_TRIGGER_ANCHOR, CURSOR_TRIGGER_REPLACEMENT),
        ("trigger-no-mouse-forward", CURSOR_FORWARD_ANCHOR, CURSOR_FORWARD_REPLACEMENT),
        ("trigger-touch-autohide", CURSOR_AUTOHIDE_ANCHOR, CURSOR_AUTOHIDE_REPLACEMENT),
        ("create-handler-hooks", CURSOR_CREATE_ANCHOR, CURSOR_CREATE_REPLACEMENT),
        ("mouse-pos-hook", CURSOR_MOUSE_ANCHOR, CURSOR_MOUSE_REPLACEMENT),
        ("touch-pos-hook", CURSOR_TOUCH_ANCHOR, CURSOR_TOUCH_REPLACEMENT),
        ("autohide-hook", CURSOR_ALLOW_AUTOHIDE_ANCHOR, CURSOR_ALLOW_AUTOHIDE_REPLACEMENT),
    ],
    UOSC_ELEMENT: [
        ("element-visibility", ELEMENT_VISIBILITY_ANCHOR, ELEMENT_VISIBILITY_REPLACEMENT),
    ],
    UOSC_TIMELINE: [
        ("timeline-touch-thumbnail", TIMELINE_THUMB_ANCHOR, TIMELINE_THUMB_REPLACEMENT),
    ],
    UOSC_ELEMENTS: [
        ("elements-proximity", ELEMENTS_PROXIMITY_ANCHOR, ELEMENTS_PROXIMITY_REPLACEMENT),
    ],
}


def install_touch_modules(stage: Path, root: Path = ROOT) -> None:
    """Copy the original Windows touch modules into uosc's lib tree."""
    source_root = root / "scripts" / "windows" / "touch"
    target_root = stage / MODULE_DIR
    for name in TOUCH_MODULES:
        source = source_root / name
        if not source.is_file():
            fail(f"Windows touch module is missing: {source}")
        copy_file(source, target_root / name)
        log(f"installed Windows touch module: {MODULE_DIR}/{name}")
    config = stage / "portable_config" / "script-opts" / "playkit_touch.conf"
    if not config.is_file():
        fail(
            "Windows touch configuration is missing after copying config/windows: "
            f"{config}"
        )


def _uosc_version(text: str) -> str:
    match = re.search(r"local uosc_version = '([^']+)'", text)
    return match.group(1) if match else "unknown"


def _line_number(text: str, needle: str) -> int | None:
    index = text.find(needle)
    if index < 0:
        return None
    return text.count("\n", 0, index) + 1


def _replacement_count(text: str, replacement: str) -> int:
    count = 0
    start = 0
    while True:
        index = text.find(replacement, start)
        if index < 0:
            return count
        count += 1
        start = index + len(replacement)


def _site_state(text: str, sites: list[tuple[str, str, str]]) -> tuple[str, list[str]]:
    """Return ('complete'|'unpatched'|'partial', problems)."""
    complete = 0
    unpatched = 0
    problems: list[str] = []
    marker_count = text.count(TOUCH_MARKER)
    for name, anchor, replacement in sites:
        replacement_count = _replacement_count(text, replacement)
        anchor_count = text.count(anchor)
        if replacement_count == 1:
            complete += 1
        elif replacement_count > 1:
            problems.append(f"site {name}: patched block appears {replacement_count} times")
        elif anchor_count == 1 and marker_count == 0:
            unpatched += 1
        elif anchor_count == 1 and marker_count > 0:
            # Mixed state within one file.
            problems.append(f"site {name}: anchor still unpatched while other touch markers exist")
        elif anchor_count == 0:
            if marker_count > 0 and replacement_count == 0:
                problems.append(f"site {name}: partial or missing patched block (markers={marker_count})")
            else:
                problems.append(f"site {name}: anchor is missing")
        else:
            line = _line_number(text, anchor)
            problems.append(f"site {name}: anchor appears {anchor_count} times (first at line {line})")
    if problems:
        return "partial", problems
    if complete == len(sites):
        return "complete", []
    if unpatched == len(sites):
        return "unpatched", []
    return "partial", ["file has a mix of patched and unpatched sites"]


def patch_uosc_touch(stage: Path) -> None:
    """Apply the Windows-only touch patch to the already scale-patched uosc."""
    main_path = stage / UOSC_MAIN
    if not main_path.is_file():
        fail(f"uosc main.lua is missing: {main_path}")
    main_text = main_path.read_text(encoding="utf-8")
    version = _uosc_version(main_text)
    if "-- Modified by mpv PlayKit" not in main_text:
        fail(
            f"uosc {version}: run build.patch_uosc before the Windows touch patch "
            f"({UOSC_MAIN} still has the unpatched scale anchor)"
        )
    file_texts: dict[str, str] = {UOSC_MAIN: main_text}
    for relative in PATCH_SITES:
        path = stage / relative
        if not path.is_file():
            fail(f"uosc {version}: patched file is missing: {relative}")
        if relative not in file_texts:
            file_texts[relative] = path.read_text(encoding="utf-8")

    states: dict[str, str] = {}
    problems: list[str] = []
    for relative, sites in PATCH_SITES.items():
        state, issues = _site_state(file_texts[relative], sites)
        states[relative] = state
        for issue in issues:
            problems.append(f"{relative}: {issue}")

    if problems:
        fail(
            f"uosc {version}: touch patch failed before writing any file: "
            + "; ".join(problems)
            + "; update build/patch_uosc_touch.py"
        )
    complete = [name for name, state in states.items() if state == "complete"]
    unpatched = [name for name, state in states.items() if state == "unpatched"]
    if complete and unpatched:
        fail(
            f"uosc {version}: touch patch is only partially applied: "
            f"patched={', '.join(sorted(complete))}; unpatched={', '.join(sorted(unpatched))}"
        )
    if not complete and not unpatched:
        fail(f"uosc {version}: touch patch made no progress")
    if complete and not unpatched:
        log(f"uosc {version}: Windows touch patch already applied")
        return

    # All files are unpatched.  Build every replacement in memory first.
    patched: dict[str, str] = {}
    for relative, sites in PATCH_SITES.items():
        text = file_texts[relative]
        for name, anchor, replacement in sites:
            if text.count(anchor) != 1:
                line = _line_number(text, anchor)
                fail(
                    f"uosc {version}: {relative} site {name} anchor changed "
                    f"(count={text.count(anchor)}, line={line}); update build/patch_uosc_touch.py"
                )
            text = text.replace(anchor, replacement)
        patched[relative] = text

    # Stage temp files next to their destinations, then replace.  No file is
    # modified until every anchor/version check above has succeeded.
    temporary: list[tuple[Path, Path]] = []
    try:
        for relative, text in patched.items():
            destination = stage / relative
            temporary_path = destination.with_name(destination.name + ".touch.tmp")
            temporary_path.write_text(text, encoding="utf-8", newline="\n")
            temporary.append((temporary_path, destination))
        for temporary_path, destination in temporary:
            os.replace(temporary_path, destination)
    except OSError as error:
        for temporary_path, _ in temporary:
            try:
                temporary_path.unlink()
            except OSError:
                pass
        fail(f"uosc {version}: failed to write touch-patched files: {error}")
    log(
        f"patched uosc {version}: Windows native touch integration "
        f"({', '.join(PATCH_SITES)})"
    )
