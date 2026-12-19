local bridge = require("dont_blink.sdk_bridge")

local M = {}

local HEAD_JOINT_NAMES = { "Head", "head", "Head_0", "Neck_0", "Neck" }
-- Spine_1 is only a stand-in for rigs without Spine_2 (they sit ~0.16 m apart).
local BODY_JOINT_NAMES = { "Spine_2", "Spine_1", "Hip", "R_Arm_Upper", "L_Arm_Upper" }
local IS_HEAD_JOINT = {}
for _, n in ipairs(HEAD_JOINT_NAMES) do IS_HEAD_JOINT[n] = true end
local JOINT_RESCAN_INTERVAL = 1.0
local FALLBACK_OFFSETS = {
    { x = 0.0, y = 1.55, z = 0.0 },
    { x = 0.0, y = 1.15, z = 0.0 },
    { x = 0.0, y = 0.65, z = 0.0 },
    { x = 0.25, y = 1.25, z = 0.0 },
    { x = -0.25, y = 1.25, z = 0.0 },
}

local function vec_dist(a, b)
    local dx = a.x - b.x
    local dy = a.y - b.y
    local dz = a.z - b.z
    return math.sqrt(dx * dx + dy * dy + dz * dz)
end

function M.distance(a, b)
    if a == nil or b == nil then return 999999.0 end
    return vec_dist(a, b)
end

local MAX_JOINT_OFFSET = 4.0
-- Busy areas can put dozens of trigger volumes and characters in front of a wall.
local MAX_CONTACTS = 64

local function add_joint(joints, jname, j)
    if IS_HEAD_JOINT[jname] then joints.head = j end
    if jname == "Spine_2" then joints.spine2 = j end
    joints.list[#joints.list + 1] = j
end

-- Full search over every candidate name. Returns the names that exist on this rig.
local function scan_joints(tr, joints)
    local names = {}
    for _, jname in ipairs(HEAD_JOINT_NAMES) do
        local ok_j, j = bridge.safe_call(tr, "getJointByName", jname)
        if ok_j and j ~= nil then
            names[#names + 1] = jname
            add_joint(joints, jname, j)
            break
        end
    end
    for _, jname in ipairs(BODY_JOINT_NAMES) do
        if not (jname == "Spine_1" and joints.spine2 ~= nil) then
            local ok_j, j = bridge.safe_call(tr, "getJointByName", jname)
            if ok_j and j ~= nil then
                names[#names + 1] = jname
                add_joint(joints, jname, j)
            end
        end
    end
    return names
end

-- `cache` (the enemy's entry) remembers which joint names exist so the full search only runs
-- about once per second; the via.Joint handles themselves are always fetched fresh.
function M.get_enemy_joints(go, cache, now)
    local joints = { head = nil, spine2 = nil, list = {} }
    local ok_t, tr = bridge.safe_call(go, "get_Transform")
    if not ok_t or tr == nil then return joints end

    if cache == nil or now == nil or cache.joint_names == nil or now >= (cache.joint_rescan_at or 0) then
        local names = scan_joints(tr, joints)
        if cache ~= nil then
            cache.joint_names = names
            cache.joint_rescan_at = (now or 0) + JOINT_RESCAN_INTERVAL
        end
        return joints
    end

    local names = cache.joint_names
    for i = 1, #names do
        local jname = names[i]
        local ok_j, j = bridge.safe_call(tr, "getJointByName", jname)
        if ok_j and j ~= nil then
            add_joint(joints, jname, j)
        else
            -- The rig changed under us; search all names again next frame.
            cache.joint_rescan_at = 0
        end
    end
    return joints
end

local function collect_sample_points(base_pos, joints)
    local pts = {}
    local spine2_pos = nil
    if joints and joints.list and #joints.list > 0 then
        for i = 1, #joints.list do
            local j = joints.list[i]
            local ok_p, jpos = bridge.safe_call(j, "get_Position")
            -- Ignore joints that report positions far from the body (stale or detached parts).
            if ok_p and jpos ~= nil
                and (base_pos == nil or vec_dist(jpos, base_pos) <= MAX_JOINT_OFFSET) then
                local pt = { x = jpos.x, y = jpos.y, z = jpos.z }
                pts[#pts + 1] = pt
                if j == joints.spine2 then
                    spine2_pos = pt
                end
            end
        end
        -- If no explicit head/neck joint exists on this rig, synthesize one slightly above Spine_2.
        if joints.head == nil and spine2_pos ~= nil then
            table.insert(pts, 1, { x = spine2_pos.x, y = spine2_pos.y + 0.28, z = spine2_pos.z })
        end
    end
    if #pts == 0 and base_pos ~= nil then
        for i = 1, #FALLBACK_OFFSETS do
            local o = FALLBACK_OFFSETS[i]
            pts[#pts + 1] = {
                x = base_pos.x + o.x,
                y = base_pos.y + o.y,
                z = base_pos.z + o.z,
            }
        end
    end
    return pts
end

-- Solid world geometry (stage collision, walls, doors, static props) sits on layers 0-3.
-- Higher layers are character capsules/hurtboxes (4, 5, 7, 8, 16), area/camera triggers (6),
-- and invisible look-at / interaction volumes (18+), which must not block line-of-sight.
local function is_solid_layer(layer)
    return layer >= 0 and layer <= 3
end

-- Trigger volumes that happen to sit on a solid layer.
local function is_volume_name(go_name)
    if type(go_name) ~= "string" then return false end
    return string.sub(go_name, 1, 8) == "AreaHit_"
        or string.find(go_name, "Trigger", 1, true) ~= nil
end

-- Walk up a few parent transforms to see if a hit collider belongs to the player (weapon/gear)
-- or the target enemy itself (held weapon/prop).
local function classify_hit_owner(cgo, player_addr, enemy_addr)
    if cgo == nil then return nil end
    local caddr = bridge.get_address(cgo)
    if caddr ~= nil then
        if caddr == enemy_addr then return "enemy" end
        if caddr == player_addr then return "player" end
    end

    local ok_t, tr = bridge.safe_call(cgo, "get_Transform")
    if not ok_t or tr == nil then return nil end

    for _ = 1, 4 do
        local ok_p, parent = bridge.safe_call(tr, "get_Parent")
        if not ok_p or parent == nil then break end
        local ok_pg, pgo = bridge.safe_call(parent, "get_GameObject")
        if ok_pg and pgo ~= nil then
            local paddr = bridge.get_address(pgo)
            if paddr ~= nil then
                if paddr == enemy_addr then return "enemy" end
                if paddr == player_addr then return "player" end
            end
        end
        tr = parent
    end
    return nil
end

local function is_point_unobstructed(cam_pos, pt, player_addr, enemy_addr)
    local target_dist = vec_dist(cam_pos, pt)
    if target_dist <= 0.35 then
        return true
    end

    local res = bridge.cast_ray_all(cam_pos, pt)
    if res == nil then
        return true
    end

    local ok_n, num = bridge.safe_call(res, "get_NumContactPoints")
    if not ok_n or type(num) ~= "number" or num <= 0 then
        return true
    end

    local stop_dist = target_dist - 0.25
    -- Contacts are near-sorted. Only solid layers can block, so the many character and
    -- trigger-volume contacts cost a layer read and nothing else.
    for i = 0, math.min(num, MAX_CONTACTS) - 1 do
        local ok_col, col = bridge.safe_call(res, "getContactCollidable", i)
        if ok_col and col ~= nil then
            local layer = -1
            local _, cfi = bridge.safe_call(col, "get_FilterInfo")
            if cfi ~= nil then
                local _, ly = bridge.safe_call(cfi, "get_Layer")
                if type(ly) == "number" then layer = ly end
            end
            if is_solid_layer(layer) then
                local ok_cp, cp = bridge.safe_call(res, "getContactPoint", i)
                local hit_dist = nil
                if ok_cp and cp ~= nil then
                    local ok_p, hpos = pcall(cp.get_field, cp, "Position")
                    if ok_p and hpos ~= nil then
                        hit_dist = vec_dist(cam_pos, hpos)
                    end
                end
                -- First solid hit at (or behind) the target point: nothing solid is in the way.
                if hit_dist ~= nil and hit_dist >= stop_dist then
                    return true
                end

                local _, cgo = bridge.safe_call(col, "get_GameObject")
                local go_name = nil
                if cgo ~= nil then
                    local _, gn = bridge.safe_call(cgo, "get_Name")
                    go_name = gn
                end
                if not is_volume_name(go_name) then
                    local owner = classify_hit_owner(cgo, player_addr, enemy_addr)
                    if owner == "enemy" then
                        return true
                    end
                    if owner ~= "player" then
                        return false
                    end
                end
            end
        end
    end

    return true
end

-- Returns: visible (bool), in_frustum (bool), first_screen_pos (table|nil)
function M.check_enemy_visibility(cam_pos, cam_mat, enemy_pos, joints, player_addr, enemy_addr, cfg, sw, sh)
    if cam_pos == nil or cam_mat == nil or cam_mat[2] == nil or enemy_pos == nil then
        return false, false, nil
    end

    local fwd_x = -cam_mat[2].x
    local fwd_y = -cam_mat[2].y
    local fwd_z = -cam_mat[2].z

    local margin_x = sw * (cfg.screen_margin or 0.02)
    local margin_y = sh * (cfg.screen_margin or 0.02)

    local pts = collect_sample_points(enemy_pos, joints)
    local any_in_frustum = false
    local first_screen = nil

    for i = 1, #pts do
        local pt = pts[i]
        local dx = pt.x - cam_pos.x
        local dy = pt.y - cam_pos.y
        local dz = pt.z - cam_pos.z
        local depth = dx * fwd_x + dy * fwd_y + dz * fwd_z

        if depth > 0.05 then
            local ok_s, sp = pcall(draw.world_to_screen, Vector3f.new(pt.x, pt.y, pt.z))
            if ok_s and sp ~= nil and sp.x ~= nil and sp.y ~= nil then
                if first_screen == nil then
                    first_screen = { x = sp.x, y = sp.y }
                end
                if sp.x >= margin_x and sp.x <= (sw - margin_x)
                    and sp.y >= margin_y and sp.y <= (sh - margin_y) then
                    any_in_frustum = true
                    if is_point_unobstructed(cam_pos, pt, player_addr, enemy_addr) then
                        return true, true, first_screen
                    end
                end
            end
        end
    end

    return false, any_in_frustum, first_screen
end

return M
