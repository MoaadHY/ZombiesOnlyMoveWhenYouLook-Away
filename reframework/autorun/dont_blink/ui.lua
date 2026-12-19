local config = require("dont_blink.config")
local bridge = require("dont_blink.sdk_bridge")
local enemies = require("dont_blink.enemies")

local M = {}

function M.draw_debug_overlay(cfg)
    if not cfg.debug_overlay then return end
    if draw == nil or draw.text == nil then return end

    local tracked = enemies.get_tracked()
    for _, entry in pairs(tracked) do
        if entry.screen_pos ~= nil
            and (entry.state == "FROZEN" or entry.state == "SPRINT" or entry.state == "HIT_PULSE" or entry.state == "GRAPPLE") then
            local col = 0xFF00FF00
            if entry.state == "SPRINT" then
                col = 0xFF2244FF
            elseif entry.state == "HIT_PULSE" then
                col = 0xFF00FFFF
            elseif entry.state == "GRAPPLE" then
                col = 0xFFFF8800
            end
            local label = string.format("%s [%.1fm]", entry.state, entry.dist or 0)
            pcall(draw.text, label, entry.screen_pos.x, entry.screen_pos.y - 16, col)
        end
    end

    local st = enemies.stats
    local hud = string.format(
        "Don't Blink | Active: %d | Frozen: %d | Sprint: %d | Grapple: %d",
        st.active_in_range, st.frozen, st.sprinting, st.grappling
    )
    pcall(draw.text, hud, 20, 20, 0xFFFFFFFF)
end

local last_ui_error = nil

local function report_ui_error(err)
    err = tostring(err)
    if err ~= last_ui_error then
        last_ui_error = err
        if log and log.error then log.error("[Don't Blink] UI: " .. err) end
    end
end

local function draw_debug(cfg)
    local c
    c, cfg.debug_overlay = imgui.checkbox("Show Debug Overlay", cfg.debug_overlay)

    local st = enemies.stats
    local di = bridge.debug_info
    imgui.text(string.format("Spawned: %d | In Range: %d | Frozen: %d | Sprint: %d | HitPulse: %d | Grapple: %d",
        st.total_spawned, st.active_in_range, st.frozen, st.sprinting, st.hit_pulsing, st.grappling))
    imgui.text(string.format("PauseBits: %s | Demo: %s | DmgAct: %s | DmgCont: %s | Melee: %s",
        tostring(di.pause_bits), tostring(di.is_demo), tostring(di.player_damage_action),
        tostring(di.player_damage_continue), tostring(di.player_melee_attack)))
    imgui.text(string.format("HitHook: %s (%d) last=%s | GrappleHook: %d last=%s",
        tostring(di.hit_hook_name), di.hit_hook_calls, tostring(di.last_hit_go),
        di.grapple_hook_calls, tostring(di.last_grapple_go)))

    if imgui.button("Probe Crosshair Ray Hits") then
        bridge.probe_center_ray()
    end
    for i, h in ipairs(di.last_ray_hits) do
        imgui.text(string.format("  [%d] go=%s layer=%d dist=%.2fm", i, tostring(h.go), h.layer, h.dist))
    end
    return c
end

local function draw_menu_body(cfg)
    local L = config.LIMITS
    local changed = false
    local c

    imgui.text("Version " .. config.VERSION)

    c, cfg.enabled = imgui.checkbox("Enable Don't Blink", cfg.enabled)
    if c then
        changed = true
        if not cfg.enabled then
            enemies.restore_all()
        end
    end

    imgui.text("Presets:")
    if imgui.button("Standard") then
        config.apply_preset(cfg, "Standard")
    end
    imgui.same_line()
    if imgui.button("Nightmare") then
        config.apply_preset(cfg, "Nightmare")
    end
    imgui.same_line()
    if imgui.button("Coil-Head") then
        config.apply_preset(cfg, "Coil-Head")
    end

    imgui.separator()

    c, cfg.unseen_speed = imgui.slider_float("Unseen Speed Multiplier", cfg.unseen_speed,
        L.unseen_speed[1], L.unseen_speed[2], "%.2fx")
    changed = changed or c

    c, cfg.max_range = imgui.slider_float("Max Detection Range (m)", cfg.max_range,
        L.max_range[1], L.max_range[2], "%.0fm")
    changed = changed or c

    c, cfg.screen_margin = imgui.slider_float("Screen Edge Margin", cfg.screen_margin,
        L.screen_margin[1], L.screen_margin[2], "%.2f")
    changed = changed or c

    c, cfg.affect_bosses = imgui.checkbox("Affect Bosses", cfg.affect_bosses)
    changed = changed or c

    c, cfg.invincible_while_frozen = imgui.checkbox("Invincible While Frozen", cfg.invincible_while_frozen)
    changed = changed or c

    imgui.separator()

    if imgui.button("Reset to Defaults") then
        config.reset(cfg)
    end

    if changed then
        config.mark_dirty(os.clock())
    end

    -- Debug section gets its own guard so its tree node is always popped.
    if imgui.tree_node("Debug") then
        local ok, res = pcall(draw_debug, cfg)
        if not ok then
            report_ui_error(res)
        elseif res then
            config.mark_dirty(os.clock())
        end
        imgui.tree_pop()
    end
end

function M.draw_menu(cfg)
    if not imgui.tree_node("Don't Blink") then return end
    -- An error inside the menu must not skip tree_pop, or ImGui aborts with a stack error.
    local ok, err = pcall(draw_menu_body, cfg)
    if not ok then
        report_ui_error(err)
    end
    imgui.tree_pop()
end

return M
