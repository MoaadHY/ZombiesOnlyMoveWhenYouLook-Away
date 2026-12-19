local M = {}

local char_mgr = nil
local gui_mgr = nil
local pause_mgr = nil
local physics_sys = nil
local physics_td = nil

local ray_query = nil
local hooks_installed = false

M.debug_info = {
    pause_bits = 0,
    is_demo = false,
    is_hud_paused = false,
    situation = -1,
    player_damage_action = false,
    player_damage_continue = false,
    player_melee_attack = false,
    hit_hook_name = "none",
    hit_hook_calls = 0,
    grapple_hook_calls = 0,
    last_hit_go = "none",
    last_grapple_go = "none",
    last_ray_hits = {},
}

local function safe_call(obj, method, ...)
    if obj == nil then return false, nil end
    local ok, res = pcall(obj.call, obj, method, ...)
    return ok, res
end

local function safe_field(obj, field)
    if obj == nil then return false, nil end
    local ok, res = pcall(obj.get_field, obj, field)
    return ok, res
end

function M.safe_call(obj, method, ...)
    return safe_call(obj, method, ...)
end

function M.get_address(obj)
    if obj == nil then return nil end
    local ok, addr = pcall(obj.get_address, obj)
    if ok then return addr end
    return tostring(obj)
end

function M.get_type_name(obj)
    if obj == nil then return "" end
    local ok, td = pcall(obj.get_type_definition, obj)
    if not ok or td == nil then return "" end
    local ok2, name = pcall(td.get_full_name, td)
    return (ok2 and name) or ""
end

local function refresh_singletons()
    if char_mgr == nil then
        char_mgr = sdk.get_managed_singleton("app.CharacterManager")
    end
    if gui_mgr == nil then
        gui_mgr = sdk.get_managed_singleton("app.GuiManager")
    end
    if pause_mgr == nil then
        pause_mgr = sdk.get_managed_singleton("app.PauseManager")
    end
    if physics_sys == nil then
        physics_sys = sdk.get_native_singleton("via.physics.System")
        physics_td = sdk.find_type_definition("via.physics.System")
    end
end

-- Managed singletons can be rebuilt (e.g. returning to the title screen and loading a save),
-- so look them up again once per frame instead of holding the first instance forever.
function M.begin_frame()
    char_mgr = sdk.get_managed_singleton("app.CharacterManager")
    gui_mgr = sdk.get_managed_singleton("app.GuiManager")
    pause_mgr = sdk.get_managed_singleton("app.PauseManager")
    refresh_singletons()
end

function M.is_scene_ready()
    refresh_singletons()
    if char_mgr == nil then return false end
    local ok_sr, scene_ready = safe_call(char_mgr, "get_IsSceneReady")
    return not (ok_sr and scene_ready == false)
end

function M.get_name(obj)
    local ok, name = safe_call(obj, "get_Name")
    if ok and type(name) == "string" then return name end
    return "enemy"
end

function M.get_camera()
    local ok, cam = pcall(sdk.get_primary_camera)
    if not ok or cam == nil then return nil, nil, nil end
    local ok_m, mat = safe_call(cam, "get_WorldMatrix")
    if not ok_m or mat == nil then return cam, nil, nil end
    return cam, mat[3], mat
end

function M.get_player_context()
    refresh_singletons()
    if char_mgr == nil then return nil end
    local ok, pctx = safe_call(char_mgr, "get_PlayerContextFast")
    if ok then return pctx end
    return nil
end

function M.get_player_gameobject()
    local pctx = M.get_player_context()
    if pctx == nil then return nil end
    local ok_g, go = safe_call(pctx, "get_GameObject")
    if ok_g then return go end
    return nil
end

-- Returns: in_damage_action (bool), in_melee_attack (bool), player_pos (vec3|nil)
function M.get_player_action_state()
    local pctx = M.get_player_context()
    if pctx == nil then
        M.debug_info.player_damage_action = false
        M.debug_info.player_damage_continue = false
        M.debug_info.player_melee_attack = false
        return false, false, nil
    end

    local _, ppos = safe_call(pctx, "get_Position")
    local _, pcommon = safe_call(pctx, "get_Common")
    if pcommon == nil then
        M.debug_info.player_damage_action = false
        M.debug_info.player_damage_continue = false
        M.debug_info.player_melee_attack = false
        return false, false, ppos
    end

    local _, dmg_act = safe_call(pcommon, "get_IsDamageAction")
    local _, dmg_cont = safe_call(pcommon, "get_IsDamageContinueState")
    local _, melee_act = safe_call(pcommon, "get_IsMeleeAttack")

    local in_dmg = (dmg_act == true)
    local in_melee = (melee_act == true)

    M.debug_info.player_damage_action = in_dmg
    M.debug_info.player_damage_continue = (dmg_cont == true)
    M.debug_info.player_melee_attack = in_melee

    return in_dmg, in_melee, ppos
end

function M.is_gameplay_active()
    refresh_singletons()
    if char_mgr == nil then return false end

    local ok_sr, scene_ready = safe_call(char_mgr, "get_IsSceneReady")
    if ok_sr and scene_ready == false then return false end

    local ok_cs, cs_ready = safe_call(char_mgr, "get_IsReadyToEndOfCutScene")
    if ok_cs and cs_ready == false then return false end

    local pctx = M.get_player_context()
    if pctx == nil then return false end
    local ok_pd, pdead = safe_call(pctx, "get_IsDead")
    if ok_pd and pdead == true then return false end

    if gui_mgr ~= nil then
        local _, is_demo = safe_call(gui_mgr, "get_IsDemoPlaying")
        local _, hud_paused = safe_call(gui_mgr, "get_IsHudPaused")
        local _, situation = safe_call(gui_mgr, "get_CurrentSituationType")
        M.debug_info.is_demo = (is_demo == true)
        M.debug_info.is_hud_paused = (hud_paused == true)
        M.debug_info.situation = situation or -1
        if is_demo == true then return false end
    end

    if pause_mgr ~= nil then
        local ok_pb, bits = safe_field(pause_mgr, "_CurrentPauseTypeBits")
        local pbits = (ok_pb and type(bits) == "number") and bits or 0
        M.debug_info.pause_bits = pbits
        if (pbits & 1) ~= 0 then
            return false
        end
    end

    return true
end

function M.get_enemy_contexts()
    refresh_singletons()
    local out = {}
    if char_mgr == nil then return out end

    local ok, list_obj = safe_call(char_mgr, "get_EnemyContextList")
    if not ok or list_obj == nil then return out end

    local ok_c, count = safe_call(list_obj, "get_Count")
    if ok_c and type(count) == "number" and count > 0 then
        for i = 0, count - 1 do
            local ok_i, item = safe_call(list_obj, "get_Item", i)
            if ok_i and item ~= nil then
                out[#out + 1] = item
            end
        end
    end
    return out
end

-- The context list holds every enemy slot in the stage (200+), but only a handful have a live
-- GameObject at any time. Rescan the full list a few times per second and keep the spawned ones.
local SPAWN_SCAN_INTERVAL = 0.25
local spawned_cache = {}
local last_spawn_scan = -100.0

function M.get_spawned_enemy_contexts(now)
    if (now - last_spawn_scan) >= SPAWN_SCAN_INTERVAL or now < last_spawn_scan then
        last_spawn_scan = now
        local all = M.get_enemy_contexts()
        local out = {}
        for i = 1, #all do
            local ok_g, go = safe_call(all[i], "get_GameObject")
            if ok_g and go ~= nil then
                out[#out + 1] = all[i]
            end
        end
        spawned_cache = out
    end
    return spawned_cache
end

function M.invalidate_spawn_cache()
    spawned_cache = {}
    last_spawn_scan = -100.0
end

function M.is_boss_context(ctx)
    local tname = M.get_type_name(ctx)
    if string.find(tname, "Cp_C", 1, true) ~= nil then
        return true
    end
    if string.find(string.lower(tname), "boss", 1, true) ~= nil then
        return true
    end
    return false
end

function M.get_enemy_state(ctx)
    if ctx == nil then return nil end
    local ok_g, go = safe_call(ctx, "get_GameObject")
    if not ok_g or go == nil then return nil end

    local _, is_dead = safe_call(ctx, "get_IsDead")
    local _, is_suspended = safe_call(ctx, "get_IsSuspended")
    local _, cs_invalid = safe_call(ctx, "get_CutSceneInvalidated")
    local _, event_wait = safe_call(ctx, "get_IsEventWait")
    local _, op_enable = safe_call(ctx, "get_OperationEnable")
    local _, dead_end = safe_call(ctx, "get_IsDeadActionEnd")
    local _, pos = safe_call(ctx, "get_Position")
    local _, hp_obj = safe_call(ctx, "get_HitPoint")

    local cur_hp = nil
    local hp_dead = false
    if hp_obj ~= nil then
        local _, chp = safe_call(hp_obj, "get_CurrentHitPoint")
        if type(chp) == "number" then cur_hp = chp end
        local _, hd = safe_call(hp_obj, "get_IsDead")
        if hd == true then hp_dead = true end
    end

    if pos == nil then
        local ok_t, tr = safe_call(go, "get_Transform")
        if ok_t and tr then
            _, pos = safe_call(tr, "get_Position")
        end
    end

    -- Name and boss type never change for a given context, so enemies.lua caches them per entry.
    return {
        ctx = ctx,
        go = go,
        hp_obj = hp_obj,
        cur_hp = cur_hp,
        addr = M.get_address(go),
        pos = pos,
        is_dead = (is_dead == true) or (dead_end == true) or hp_dead,
        is_suspended = (is_suspended == true),
        is_scripted = (cs_invalid == true) or (event_wait == true),
        op_enable = (op_enable ~= false),
    }
end

function M.set_enemy_invincible(hp_obj, invincible)
    if hp_obj == nil then return end
    safe_call(hp_obj, "set_Invincible", invincible)
end

function M.get_enemy_invincible(hp_obj)
    if hp_obj == nil then return false end
    local ok, v = safe_call(hp_obj, "get_Invincible")
    return ok and v == true
end

function M.set_enemy_no_die(hp_obj, no_die)
    if hp_obj == nil then return end
    safe_call(hp_obj, "set_NoDieCharacter", no_die)
end

function M.get_enemy_no_die(hp_obj)
    if hp_obj == nil then return false end
    local ok, v = safe_call(hp_obj, "get_NoDieCharacter")
    return ok and v == true
end

function M.set_enemy_hp(hp_obj, hp)
    if hp_obj == nil or type(hp) ~= "number" then return end
    safe_call(hp_obj, "set_CurrentHitPoint", math.floor(hp))
end

function M.set_timescale(go, scale)
    if go == nil then return false end
    local ok = safe_call(go, "set_TimeScale", scale)
    return ok
end

function M.restore_timescale(go)
    -- -1.0 tells RE Engine to inherit parent/global TimeScale.
    return M.set_timescale(go, -1.0)
end

local function ensure_ray_query()
    if ray_query ~= nil then return ray_query end
    local ok, q = pcall(sdk.create_instance, "via.physics.CastRayQuery")
    if ok and q ~= nil then
        pcall(q.add_ref, q)
        -- Options and filter live on the query object, so they only need to be set once.
        pcall(q.call, q, "clearOptions")
        pcall(q.call, q, "enableAllHits")
        pcall(q.call, q, "enableNearSort")
        local ok_fi, fi = safe_call(q, "get_FilterInfo")
        if ok_fi and fi ~= nil then
            pcall(fi.call, fi, "set_MaskBits", 0xFFFFFFFF)
        end
        ray_query = q
    end
    return ray_query
end

-- Drops the reference taken in ensure_ray_query (called on script reset).
function M.shutdown()
    if ray_query ~= nil then
        pcall(ray_query.release, ray_query)
        ray_query = nil
    end
end

function M.cast_ray_all(from_pos, to_pos)
    refresh_singletons()
    if physics_sys == nil or physics_td == nil then return nil end
    local q = ensure_ray_query()
    if q == nil then return nil end

    local p_from = Vector3f.new(from_pos.x, from_pos.y, from_pos.z)
    local p_to = Vector3f.new(to_pos.x, to_pos.y, to_pos.z)

    local ok_sr = pcall(q.call, q, "setRay(via.vec3, via.vec3)", p_from, p_to)
    if not ok_sr then
        ok_sr = pcall(q.call, q, "setRay", p_from, p_to)
    end
    if not ok_sr then return nil end

    local ok_cr, res = pcall(sdk.call_native_func, physics_sys, physics_td, "castRay(via.physics.CastRayQuery)", q)
    if not ok_cr then
        ok_cr, res = pcall(sdk.call_native_func, physics_sys, physics_td, "castRay", q)
    end
    if not ok_cr then return nil end
    return res
end

function M.probe_center_ray()
    local cam, cam_pos, mat = M.get_camera()
    if cam == nil or cam_pos == nil or mat == nil or mat[2] == nil then
        return {}
    end
    local fwd = mat[2]
    local to_pos = {
        x = cam_pos.x - fwd.x * 25.0,
        y = cam_pos.y - fwd.y * 25.0,
        z = cam_pos.z - fwd.z * 25.0,
    }
    local res = M.cast_ray_all(cam_pos, to_pos)
    local out = {}
    if res == nil then return out end

    local _, num = safe_call(res, "get_NumContactPoints")
    if type(num) ~= "number" then return out end

    for i = 0, math.min(num - 1, 8) do
        local _, cp = safe_call(res, "getContactPoint", i)
        local _, col = safe_call(res, "getContactCollidable", i)
        local go_name = "nil"
        local layer = -1
        if col then
            local _, cgo = safe_call(col, "get_GameObject")
            if cgo then
                local _, gn = safe_call(cgo, "get_Name")
                if gn then go_name = gn end
            end
            local _, cfi = safe_call(col, "get_FilterInfo")
            if cfi then
                local _, ly = safe_call(cfi, "get_Layer")
                if type(ly) == "number" then layer = ly end
            end
        end
        local dist = -1.0
        if cp then
            local _, pos = safe_field(cp, "Position")
            if pos then
                local dx = pos.x - cam_pos.x
                local dy = pos.y - cam_pos.y
                local dz = pos.z - cam_pos.z
                dist = math.sqrt(dx * dx + dy * dy + dz * dz)
            end
        end
        out[#out + 1] = { go = go_name, layer = layer, dist = dist }
    end
    M.debug_info.last_ray_hits = out
    return out
end

-- Passing an explicit post-hook keeps sdk.hook happy on REFramework builds that expect one.
local function pass_through(retval)
    return retval
end

function M.install_hooks(on_enemy_hit_cb, on_grapple_cb)
    if hooks_installed then return end
    hooks_installed = true

    local hm_td = sdk.find_type_definition("app.HitManager")
    if hm_td == nil then return end

    -- Hook addDamageActionList(app.HitController) for direct hit-pulse / invincible handling
    local dmg_method = hm_td:get_method("addDamageActionList")
    if dmg_method ~= nil then
        M.debug_info.hit_hook_name = "app.HitManager:addDamageActionList"
        pcall(sdk.hook, dmg_method, function(args)
            M.debug_info.hit_hook_calls = M.debug_info.hit_hook_calls + 1
            if args[3] == nil then return end
            local ok_m, hc = pcall(sdk.to_managed_object, args[3])
            if not ok_m or hc == nil then return end
            local ok_g, target_go = safe_call(hc, "get_GameObject")
            if ok_g and target_go ~= nil then
                local _, gn = safe_call(target_go, "get_Name")
                M.debug_info.last_hit_go = gn or "unknown"
                -- Only record the hit here; the frame loop applies any TimeScale change.
                -- "Invincible While Frozen" is handled in enemies.lua through HitPoint flags.
                on_enemy_hit_cb(target_go)
            end
        end, pass_through)
    end

    -- Hook requestGrapple(DamageInfo, HitController, HitController) so bites & finishers never freeze
    local grp_method = hm_td:get_method("requestGrapple")
    if grp_method ~= nil then
        pcall(sdk.hook, grp_method, function(args)
            M.debug_info.grapple_hook_calls = M.debug_info.grapple_hook_calls + 1
            local go1, go2 = nil, nil
            if args[4] ~= nil then
                local ok1, hc1 = pcall(sdk.to_managed_object, args[4])
                if ok1 and hc1 ~= nil then
                    local _, g = safe_call(hc1, "get_GameObject")
                    go1 = g
                end
            end
            if args[5] ~= nil then
                local ok2, hc2 = pcall(sdk.to_managed_object, args[5])
                if ok2 and hc2 ~= nil then
                    local _, g = safe_call(hc2, "get_GameObject")
                    go2 = g
                end
            end
            if go1 ~= nil or go2 ~= nil then
                local _, n1 = safe_call(go1, "get_Name")
                local _, n2 = safe_call(go2, "get_Name")
                M.debug_info.last_grapple_go = tostring(n1) .. " / " .. tostring(n2)
                on_grapple_cb(go1, go2)
            end
        end, pass_through)
    end
end

function M.get_screen_size()
    if imgui and imgui.get_display_size then
        local ok, sz = pcall(imgui.get_display_size)
        if ok and sz and sz.x and sz.y and sz.x > 0 and sz.y > 0 then
            return sz.x, sz.y
        end
    end
    return 1920, 1080
end

return M
