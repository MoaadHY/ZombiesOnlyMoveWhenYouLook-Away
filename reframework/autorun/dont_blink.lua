if not string.find(package.path, "reframework/autorun/?.lua", 1, true) then
    package.path = package.path .. ";reframework/autorun/?.lua;reframework/autorun/?/init.lua"
end

local config = require("dont_blink.config")
local bridge = require("dont_blink.sdk_bridge")
local enemies = require("dont_blink.enemies")
local ui = require("dont_blink.ui")

local cfg = config.load()

bridge.install_hooks(
    function(target_go)
        return enemies.on_enemy_hit(target_go, cfg)
    end,
    function(go1, go2)
        enemies.on_grapple(go1, go2)
    end
)

-- An unexpected error must not leave enemies frozen or spam the log every frame:
-- report each distinct error once and put every enemy back to normal.
local last_error = nil
local function guarded(fn, ...)
    local ok, err = pcall(fn, ...)
    if not ok then
        err = tostring(err)
        if err ~= last_error then
            last_error = err
            if log and log.error then log.error("[Don't Blink] " .. err) end
        end
        pcall(enemies.restore_all)
    end
    return ok
end

local was_active = false

local function frame(now)
    bridge.begin_frame()

    if not cfg.enabled then
        was_active = false
        if enemies.has_leftovers() and bridge.is_scene_ready() then
            enemies.sweep_leftovers(now)
        end
        return
    end

    if not bridge.is_gameplay_active() then
        was_active = false
        enemies.restore_all()
        if bridge.is_scene_ready() then
            enemies.sweep_leftovers(now)
        end
        return
    end

    if not was_active then
        -- Coming back from a menu, cutscene or load: rescan spawned enemies right away.
        bridge.invalidate_spawn_cache()
        was_active = true
    end

    enemies.update(now, cfg)
    ui.draw_debug_overlay(cfg)
end

re.on_frame(function()
    local now = os.clock()
    config.flush(cfg, now)
    if not cfg.enabled and not enemies.has_leftovers() then
        return
    end
    guarded(frame, now)
end)

re.on_draw_ui(function()
    ui.draw_menu(cfg)
end)

re.on_script_reset(function()
    pcall(enemies.restore_all)
    -- Ownership records do not survive a reset, so undo leftovers on spawned enemies now.
    pcall(function()
        bridge.begin_frame()
        bridge.invalidate_spawn_cache()
        enemies.sweep_leftovers(os.clock())
    end)
    config.flush(cfg, nil, true)
    bridge.shutdown()
end)
