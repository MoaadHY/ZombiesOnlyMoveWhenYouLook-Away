local M = {}

M.VERSION = "1.0.0"

local CONFIG_FILE = "dont_blink.json"
-- Slider drags change values every frame; write the file once things settle instead.
local SAVE_DELAY = 0.5
local dirty_since = nil

M.DEFAULTS = {
    enabled = true,
    unseen_speed = 2.75,
    max_range = 35.0,
    screen_margin = 0.02,
    occlusion_grace = 0.05,
    hit_pulse_duration = 0.16,
    affect_bosses = false,
    invincible_while_frozen = false,
    debug_overlay = false,
}

M.PRESETS = {
    Standard = {
        unseen_speed = 2.75,
        affect_bosses = false,
        invincible_while_frozen = false,
    },
    Nightmare = {
        unseen_speed = 3.50,
        affect_bosses = true,
        invincible_while_frozen = false,
    },
    ["Coil-Head"] = {
        unseen_speed = 3.00,
        affect_bosses = false,
        invincible_while_frozen = true,
    },
}

-- Valid ranges for numeric settings; hand-edited or corrupted JSON gets clamped into these.
-- The UI sliders use the same ranges.
local LIMITS = {
    unseen_speed = { 1.0, 5.0 },
    max_range = { 5.0, 100.0 },
    screen_margin = { 0.0, 0.3 },
    occlusion_grace = { 0.0, 0.5 },
    hit_pulse_duration = { 0.05, 1.0 },
}
M.LIMITS = LIMITS

local function sanitize(cfg)
    for k, range in pairs(LIMITS) do
        local v = cfg[k]
        -- v ~= v catches NaN
        if type(v) ~= "number" or v ~= v then
            v = M.DEFAULTS[k]
        end
        cfg[k] = math.max(range[1], math.min(range[2], v))
    end
    return cfg
end

local function copy_defaults()
    local cfg = {}
    for k, v in pairs(M.DEFAULTS) do
        cfg[k] = v
    end
    return cfg
end

function M.load()
    local cfg = copy_defaults()
    if json and json.load_file then
        local ok, loaded = pcall(json.load_file, CONFIG_FILE)
        if ok and type(loaded) == "table" then
            for k, default_val in pairs(M.DEFAULTS) do
                if type(loaded[k]) == type(default_val) then
                    cfg[k] = loaded[k]
                end
            end
        end
    end
    return sanitize(cfg)
end

function M.save(cfg)
    dirty_since = nil
    if json and json.dump_file then
        pcall(json.dump_file, CONFIG_FILE, cfg)
    end
end

function M.mark_dirty(now)
    dirty_since = now
end

-- Saves pending changes once SAVE_DELAY has passed since the last one (or right away if forced).
function M.flush(cfg, now, force)
    if dirty_since == nil then return end
    if force or now == nil or now < dirty_since or (now - dirty_since) >= SAVE_DELAY then
        M.save(cfg)
    end
end

function M.apply_preset(cfg, preset_name)
    local preset = M.PRESETS[preset_name]
    if not preset then return end
    for k, v in pairs(preset) do
        cfg[k] = v
    end
    M.save(cfg)
end

function M.reset(cfg)
    for k, v in pairs(M.DEFAULTS) do
        cfg[k] = v
    end
    M.save(cfg)
end

return M
