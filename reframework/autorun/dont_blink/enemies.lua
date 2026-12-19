local bridge = require("dont_blink.sdk_bridge")
local vision = require("dont_blink.vision")

local M = {}

local tracked = {}
local grapple_until = {}

-- Ownership records that outlive individual entries. If an enemy despawns while we still have
-- it frozen or invincible, the GameObject / HitPoint can be reused by the engine's pools.
-- These maps let a freshly tracked entry know it must undo our leftover changes.
local ts_owned = {}     -- GameObject address -> true while we hold a non-default TimeScale
local inv_owned = {}    -- HitPoint address   -> true while we hold Invincible = true
local no_die_owned = {} -- HitPoint address   -> true while we hold NoDieCharacter = true

local GRAPPLE_HOLD = 0.5
local MELEE_RELEASE_RADIUS = 3.5

M.stats = {
    total_spawned = 0,
    active_in_range = 0,
    frozen = 0,
    sprinting = 0,
    hit_pulsing = 0,
    grappling = 0,
}

local function apply_timescale(entry, scale)
    if scale == -1.0 then
        if entry.modified then
            bridge.restore_timescale(entry.go)
            entry.modified = false
            ts_owned[entry.addr] = nil
        end
    else
        -- Enforced every frame so engine hit-slow or grapple exit cannot overwrite our scale.
        bridge.set_timescale(entry.go, scale)
        entry.modified = true
        ts_owned[entry.addr] = true
    end
    entry.applied_ts = scale
end

-- Flags are only taken when the game is not already holding them, and only flags we took are
-- ever cleared, so enemies the game protects (story or spawn invincibility) keep their protection.
local function apply_invincible(entry, want)
    local hp = entry.hp_obj
    if hp == nil then return end
    local hp_addr = entry.hp_addr
    if want then
        if not entry.applied_inv and not bridge.get_enemy_invincible(hp) then
            bridge.set_enemy_invincible(hp, true)
            entry.applied_inv = true
            if hp_addr ~= nil then inv_owned[hp_addr] = true end
        end
        if not entry.applied_no_die and not bridge.get_enemy_no_die(hp) then
            bridge.set_enemy_no_die(hp, true)
            entry.applied_no_die = true
            if hp_addr ~= nil then no_die_owned[hp_addr] = true end
        end
    else
        if entry.applied_inv then
            bridge.set_enemy_invincible(hp, false)
            entry.applied_inv = false
            if hp_addr ~= nil then inv_owned[hp_addr] = nil end
        end
        if entry.applied_no_die then
            bridge.set_enemy_no_die(hp, false)
            entry.applied_no_die = false
            if hp_addr ~= nil then no_die_owned[hp_addr] = nil end
        end
        entry.frozen_hp = nil
    end
end

local function release(entry, state)
    apply_invincible(entry, false)
    apply_timescale(entry, -1.0)
    entry.state = state
end

function M.restore_all()
    for _, entry in pairs(tracked) do
        local live = false
        if entry.modified or entry.applied_inv or entry.applied_no_die then
            -- Only touch GameObject/HitPoint if its context still owns it this frame; after a scene
            -- unload cached handles may already be destroyed.
            local ok, live_go = bridge.safe_call(entry.ctx, "get_GameObject")
            if ok and live_go ~= nil and bridge.get_address(live_go) == entry.addr then
                entry.go = live_go
                live = true
            end
        end
        if live then
            apply_invincible(entry, false)
            apply_timescale(entry, -1.0)
        end
        entry.state = "RESTORED"
    end
    M.stats.frozen = 0
    M.stats.sprinting = 0
    M.stats.hit_pulsing = 0
    M.stats.grappling = 0
end

-- Called from the HitManager hook. Only records state; the frame loop applies it.
-- Uses the live clock: the frame loop does not run during cutscenes and menus, so its last
-- timestamp can be far in the past when gameplay resumes.
function M.on_enemy_hit(target_go, cfg)
    if not cfg.enabled or cfg.invincible_while_frozen or target_go == nil then
        return
    end
    local entry = tracked[bridge.get_address(target_go)]
    if entry ~= nil and (entry.state == "FROZEN" or entry.state == "HIT_PULSE") then
        entry.hit_pulse_until = os.clock() + (cfg.hit_pulse_duration or 0.16)
    end
end

-- Called from the HitManager grapple hook. Only records state; the frame loop applies it.
function M.on_grapple(go1, go2)
    local now = os.clock()
    local player_addr = bridge.get_address(bridge.get_player_gameobject())
    local pair = { go1, go2 }
    for i = 1, 2 do
        local addr = bridge.get_address(pair[i])
        if addr ~= nil and addr ~= player_addr then
            grapple_until[addr] = now + GRAPPLE_HOLD
        end
    end
end

local function create_entry(info)
    local hp_addr = bridge.get_address(info.hp_obj)
    local entry = {
        ctx = info.ctx,
        ctx_addr = bridge.get_address(info.ctx),
        addr = info.addr,
        go = info.go,
        hp_obj = info.hp_obj,
        hp_addr = hp_addr,
        last_hp = info.cur_hp,
        frozen_hp = nil,
        name = bridge.get_name(info.go),
        is_boss = bridge.is_boss_context(info.ctx),
        state = "INIT",
        modified = (ts_owned[info.addr] == true),
        applied_ts = -1.0,
        -- Leftovers from a previous owner of this pooled HitPoint are ours to undo.
        applied_inv = (hp_addr ~= nil and inv_owned[hp_addr] == true),
        applied_no_die = (hp_addr ~= nil and no_die_owned[hp_addr] == true),
        last_seen_time = -100.0,
        hit_pulse_until = 0.0,
        dist = 999999.0,
        screen_pos = nil,
    }
    tracked[info.addr] = entry
    return entry
end

function M.has_leftovers()
    return next(ts_owned) ~= nil or next(inv_owned) ~= nil or next(no_die_owned) ~= nil
end

-- While the full update is not running (cutscenes, menus, or the mod switched off), a pooled
-- enemy we left frozen or invincible can be respawned by the game. Find those through their
-- live context and put them back to vanilla.
function M.sweep_leftovers(now)
    if not M.has_leftovers() then return end
    local contexts = bridge.get_spawned_enemy_contexts(now)
    for i = 1, #contexts do
        local ctx = contexts[i]
        local ok_g, go = bridge.safe_call(ctx, "get_GameObject")
        if ok_g and go ~= nil then
            local addr = bridge.get_address(go)
            if addr ~= nil and ts_owned[addr] then
                bridge.restore_timescale(go)
                ts_owned[addr] = nil
                tracked[addr] = nil
            end
            if next(inv_owned) ~= nil or next(no_die_owned) ~= nil then
                local _, hp = bridge.safe_call(ctx, "get_HitPoint")
                local hp_addr = bridge.get_address(hp)
                if hp_addr ~= nil and (inv_owned[hp_addr] or no_die_owned[hp_addr]) then
                    if inv_owned[hp_addr] then
                        bridge.set_enemy_invincible(hp, false)
                        inv_owned[hp_addr] = nil
                    end
                    if no_die_owned[hp_addr] then
                        bridge.set_enemy_no_die(hp, false)
                        no_die_owned[hp_addr] = nil
                    end
                    if addr ~= nil then tracked[addr] = nil end
                end
            end
        end
    end
end

function M.update(now, cfg)
    local cam, cam_pos, cam_mat = bridge.get_camera()
    if cam == nil or cam_pos == nil or cam_mat == nil then
        M.restore_all()
        M.sweep_leftovers(now)
        return 0
    end

    local in_damage_action, in_melee_attack, player_pos = bridge.get_player_action_state()

    -- While the player is in a bite/grapple/damage animation, release every enemy so the
    -- paired animation and escape prompt play at normal speed.
    if in_damage_action then
        M.restore_all()
        M.sweep_leftovers(now)
        M.stats.grappling = 1
        return 0
    end

    local sw, sh = bridge.get_screen_size()
    local player_addr = bridge.get_address(bridge.get_player_gameobject())

    local contexts = bridge.get_spawned_enemy_contexts(now)
    local seen_addrs = {}

    local total_spawned = 0
    local active_in_range = 0
    local frozen_count = 0
    local sprint_count = 0
    local pulse_count = 0
    local grapple_count = 0

    for i = 1, #contexts do
        local info = bridge.get_enemy_state(contexts[i])
        if info ~= nil and info.addr ~= nil and not seen_addrs[info.addr] then
            total_spawned = total_spawned + 1
            seen_addrs[info.addr] = true

            local entry = tracked[info.addr]
            if entry == nil then
                entry = create_entry(info)
            else
                entry.go = info.go
                entry.ctx = info.ctx
                local ctx_addr = bridge.get_address(info.ctx)
                if ctx_addr ~= entry.ctx_addr then
                    -- Same GameObject picked up by a different enemy slot (pool reuse).
                    entry.ctx_addr = ctx_addr
                    entry.is_boss = bridge.is_boss_context(info.ctx)
                    entry.name = bridge.get_name(info.go)
                    entry.joint_names = nil
                end
                if info.hp_obj ~= nil and bridge.get_address(info.hp_obj) ~= entry.hp_addr then
                    -- Same GameObject now backed by a different HitPoint (pool reuse).
                    entry.hp_obj = info.hp_obj
                    entry.hp_addr = bridge.get_address(info.hp_obj)
                    entry.applied_inv = (inv_owned[entry.hp_addr] == true)
                    entry.applied_no_die = (no_die_owned[entry.hp_addr] == true)
                    entry.last_hp = info.cur_hp
                    entry.frozen_hp = nil
                end
            end

            -- Fallback for the hit hook: an HP drop while frozen also triggers a hit pulse.
            if not cfg.invincible_while_frozen
                and entry.state == "FROZEN"
                and info.cur_hp ~= nil
                and entry.last_hp ~= nil
                and info.cur_hp < entry.last_hp then
                entry.hit_pulse_until = now + (cfg.hit_pulse_duration or 0.16)
            end
            if info.cur_hp ~= nil then
                entry.last_hp = info.cur_hp
            end

            local dist = vision.distance(cam_pos, info.pos)
            entry.dist = dist
            entry.screen_pos = nil

            local is_grappling = (grapple_until[info.addr] ~= nil and now < grapple_until[info.addr])
            if not is_grappling and in_melee_attack and player_pos ~= nil and info.pos ~= nil then
                if vision.distance(player_pos, info.pos) < MELEE_RELEASE_RADIUS then
                    is_grappling = true
                end
            end

            if info.is_dead then
                release(entry, "DEAD")
            elseif is_grappling then
                release(entry, "GRAPPLE")
                grapple_count = grapple_count + 1
            elseif info.is_suspended or info.is_scripted or not info.op_enable then
                release(entry, "SKIP")
            elseif entry.is_boss and not cfg.affect_bosses then
                release(entry, "BOSS_SKIP")
            elseif info.pos == nil or dist ~= dist or dist > cfg.max_range then
                release(entry, "FAR")
            else
                active_in_range = active_in_range + 1

                if now < entry.hit_pulse_until then
                    release(entry, "HIT_PULSE")
                    pulse_count = pulse_count + 1
                else
                    -- Joint handles are looked up fresh each frame: cached via.Joint handles can
                    -- dangle if the enemy's skeleton is rebuilt (morphing, dismemberment, pooling).
                    -- Only the list of joint names that exist on the rig is cached on the entry.
                    local joints = vision.get_enemy_joints(info.go, entry, now)
                    local visible, in_frustum, sp = vision.check_enemy_visibility(
                        cam_pos, cam_mat, info.pos, joints,
                        player_addr, info.addr, cfg, sw, sh
                    )
                    entry.screen_pos = sp

                    local should_freeze = false
                    if visible then
                        entry.last_seen_time = now
                        should_freeze = true
                    elseif in_frustum and (now - entry.last_seen_time) < (cfg.occlusion_grace or 0.05) then
                        should_freeze = true
                    end

                    if should_freeze then
                        local want_inv = (cfg.invincible_while_frozen == true)
                        apply_invincible(entry, want_inv)
                        if want_inv then
                            if entry.frozen_hp == nil and info.cur_hp ~= nil then
                                entry.frozen_hp = info.cur_hp
                            elseif entry.frozen_hp ~= nil and info.cur_hp ~= nil and info.cur_hp < entry.frozen_hp then
                                bridge.set_enemy_hp(info.hp_obj, entry.frozen_hp)
                                entry.last_hp = entry.frozen_hp
                            end
                        end
                        apply_timescale(entry, 0.0)
                        entry.state = "FROZEN"
                        frozen_count = frozen_count + 1
                    else
                        apply_invincible(entry, false)
                        apply_timescale(entry, cfg.unseen_speed)
                        entry.state = "SPRINT"
                        sprint_count = sprint_count + 1
                    end
                end
            end
        end
    end

    -- Forget despawned entries. We cannot safely call into a GameObject that may already be
    -- destroyed, so any leftover changes stay recorded in ts_owned / inv_owned instead.
    for addr, _ in pairs(tracked) do
        if not seen_addrs[addr] then
            tracked[addr] = nil
            grapple_until[addr] = nil
        end
    end
    for addr, until_t in pairs(grapple_until) do
        if now >= until_t then
            grapple_until[addr] = nil
        end
    end

    M.stats.total_spawned = total_spawned
    M.stats.active_in_range = active_in_range
    M.stats.frozen = frozen_count
    M.stats.sprinting = sprint_count
    M.stats.hit_pulsing = pulse_count
    M.stats.grappling = grapple_count

    return active_in_range
end

function M.get_tracked()
    return tracked
end

return M
