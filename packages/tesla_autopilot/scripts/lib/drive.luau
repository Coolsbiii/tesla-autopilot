-- Tesla Autopilot driving brain: a pure-pursuit controller over the road-node
-- plan, with traffic-aware speed limiting and destination arrival.
--
-- Built on the in-game-verified driving tasks (docs/re-deep/vehicles-driving-traffic):
--   TASK::TASK_VEHICLE_DRIVE_STRAIGHT_TO_POINT(ped, veh, x, y, z, speed, 2.0, 0, false)
--     the ped really drives: throttle up to the speed, steering toward the point.
--     Re-issued at ~5 Hz it followed a moving target smoothly on a curve.
--   TASK::TASK_VEHICLE_TEMP_ACTION(ped, veh, 27, ms)
--     brakes to a stop within 0.5 m of where the task was started.
-- A seated driver with no task brakes harder and harder over time, so the
-- controller always keeps one of the two tasks on the ped while engaged.

local Core = require("@/core")
local Config = require("@/config")
local Nav = require("@/nav")
local Plan = require("@/plan")
local Traffic = require("@/traffic")

local Drive = {}

Drive.CONTROL_PERIOD_S = 0.20 -- 5 Hz drive task refresh
Drive.BRAKE_PERIOD_S = 0.35 -- brake task refresh while held
Drive.BRAKE_HOLD_S = 0.45 -- keep off the throttle this long after a brake
Drive.TARGET_REACH_M = 5.5 -- a road node this close is reached
Drive.TARGET_LOST_M = 42.0 -- target this far away means we are off the plan
Drive.REVALIDATE_S = 2.0 -- re-check the target against the road every so often
Drive.STUCK_MIN_SPEED_MPS = 0.30
Drive.STUCK_GIVE_UP_S = 18.0
Drive.NAG_AFTER_S = 30.0 -- "hands on the wheel" nag, like the real thing
Drive.VISITED_MAX = 24 -- recent road nodes kept for loop avoidance

Drive.info = {
    engaged = false,
    phase = "idle",
    status = "Standby",
    speed_mps = 0.0,
    speed_kmh = 0.0,
    cruise_kmh = 60.0,
    heading = 0.0,
    compass = "N",
    gear = "P",
    turn = "straight",
    nag = false,
    engaged_s = 0.0,
    trip_m = 0.0,
    trip_top_kmh = 0.0,
    profile = "STANDARD",
    x = 0.0,
    y = 0.0,
    z = 0.0,
    steer_error = 0.0,
    road_mode = "idle",
    dest = nil,
    dest_dist = nil,
    eta_s = nil,
    lead_gap = nil,
    lead_speed = nil,
    vehicles = {},
}

local engaged = false
local phase = "idle"
local target = nil
local target_kind = "none" -- "node" | "dest" | "free"
local dest = nil
local dest_active = false
local brake_hold = 0.0
local control_in = 0.0
local scan_in = 0.0
local revalidate_in = 0.0
local stuck_time = 0.0
local stuck_replanned = false
local prev_choice = nil -- the last road node we targeted, to avoid U-turns
local visited = {} -- recent road nodes on this destination trip
local dest_key = nil
local engaged_s = 0.0
local nagged = false
local trip_m = 0.0
local trip_top_kmh = 0.0
local vehicles = {}
local lead = nil
local gps_route_on = false

-- Set by main: receives (name, payload) for "engaged" / "disengaged" / "log".
Drive.on_event = nil

local function event(name, payload)
    local fn = Drive.on_event
    if fn ~= nil then
        pcall(fn, name, payload)
    end
    if vise.events ~= nil and vise.events.emit ~= nil then
        pcall(vise.events.emit, "tesla_autopilot:" .. name, payload)
    end
end

local function get(key)
    return Config.get(key)
end

local function reset_runtime()
    target = nil
    target_kind = "none"
    brake_hold = 0.0
    control_in = 0.0
    revalidate_in = 0.0
    stuck_time = 0.0
    stuck_replanned = false
    prev_choice = nil
    visited = {}
    dest_key = nil
    engaged_s = 0.0
    nagged = false
    trip_m = 0.0
    trip_top_kmh = 0.0
    vehicles = {}
    lead = nil
end

-- ---------------------------------------------------------------------------
-- Target selection
-- ---------------------------------------------------------------------------

local function fallback_point(px, py, pz, ph, speed)
    local look = math.max(12.0, speed * get("steer.lookahead"))
    local fx, fy = Core.forward(ph)
    return { x = px + fx * look, y = py + fy * look, z = pz, h = ph }
end

-- Replans the next target point from the current position.
-- Returns target table, kind ("node" | "dest" | "free") and replan reason.
local function replan(px, py, pz, ph, speed, destination)
    -- Right at the destination: pull over to the shoulder beside the road if
    -- that spot is still inside the arrive radius, otherwise aim straight at
    -- the pin.
    if destination ~= nil and Core.dist2d(px, py, destination.x, destination.y) < 26.0 then
        local tx, ty, tz = destination.x, destination.y, destination.z
        local dnode = Core.nearest_road_node(destination.x, destination.y, destination.z)
        if dnode ~= nil then
            local sx, sy, sz = Plan.lane_point(dnode, get("lane.offset") + 1.1)
            if Core.dist2d(sx, sy, destination.x, destination.y) < get("arrive.radius") - 1.5 then
                tx, ty, tz = sx, sy, sz
            end
        end
        local h = Core.bearing(px, py, tx, ty)
        return { x = tx, y = ty, z = tz, h = h }, "dest"
    end
    local node = Nav.node_ahead(px, py, pz, ph, 8.0)
    if node == nil then
        node = Core.nearest_road_node(px, py, pz)
    end
    if node ~= nil then
        local history = if destination ~= nil then visited else nil
        local next_node = Nav.next_node(node, destination, prev_choice, history)
        if next_node ~= nil then
            prev_choice = next_node
            if destination ~= nil then
                visited[#visited + 1] = next_node
                if #visited > Drive.VISITED_MAX then
                    table.remove(visited, 1)
                end
            end
            return next_node, "node"
        end
        -- No branch found (dead end or sparse grid): keep heading to the node.
        return node, "node"
    end
    return fallback_point(px, py, pz, ph, speed), "free"
end

local function target_point(t)
    if t == nil then
        return nil
    end
    if target_kind == "node" then
        return Nav.lane_point(t, get("lane.offset"))
    end
    return t.x, t.y, t.z
end

-- ---------------------------------------------------------------------------
-- Engage / disengage
-- ---------------------------------------------------------------------------

function Drive.engage(ped, veh)
    if engaged then
        return true
    end
    if ped == nil or veh == nil then
        return false
    end
    Core.call("VEHICLE::SET_VEHICLE_ENGINE_ON", "h,b,b,b->", veh, true, true, false)
    engaged = true
    phase = "cruise"
    reset_runtime()
    revalidate_in = Drive.REVALIDATE_S
    event("engaged", nil)
    return true
end

function Drive.disengage(ped, reason)
    if not engaged then
        return false
    end
    engaged = false
    phase = "idle"
    reset_runtime()
    if ped ~= nil and Core.valid_handle(ped) then
        Core.call("TASK::CLEAR_PED_TASKS_IMMEDIATELY", "h,b,b->", ped, false, false)
    end
    if gps_route_on then
        Nav.hide_route()
        gps_route_on = false
    end
    event("disengaged", reason or "off")
    return true
end

function Drive.is_engaged()
    return engaged
end

-- ---------------------------------------------------------------------------
-- Control tick (only called while engaged, on the control period)
-- ---------------------------------------------------------------------------

local function run_control(ped, veh, px, py, pz, ph, speed)
    -- Destination: the player's own map waypoint while the setting is on.
    local wp = nil
    if get("nav.waypoint") then
        wp = Core.read_waypoint()
    end
    dest = wp
    if dest ~= nil then
        -- A new pin clears the loop-avoidance history (coarse 5 m cell so a
        -- jittering read does not reset the route every tick).
        local key = string.format("%d,%d", math.floor(dest.x / 5.0), math.floor(dest.y / 5.0))
        if key ~= dest_key then
            dest_key = key
            visited = {}
        end
    end
    if dest ~= nil and not gps_route_on then
        gps_route_on = Nav.show_route(dest)
    elseif dest == nil and gps_route_on then
        Nav.hide_route()
        gps_route_on = false
    end

    local arrive_r = get("arrive.radius")
    local dest_dist = nil
    if dest ~= nil then
        dest_dist = Core.dist2d(px, py, dest.x, dest.y)
    end

    -- Arriving: brake to the mark and end the trip.
    if dest ~= nil and dest_dist <= arrive_r then
        if speed <= 0.6 then
            Drive.info.phase = "arrived"
            Drive.disengage(ped, "arrived")
            return
        end
        phase = "stopping"
        Core.call("TASK::TASK_VEHICLE_TEMP_ACTION", "h,h,i32,i32->", ped, veh, 27, 500)
        return
    end

    -- Target bookkeeping.
    revalidate_in -= Drive.CONTROL_PERIOD_S
    local need_replan = target == nil
    if target ~= nil then
        local d = Core.dist2d(px, py, target.x, target.y)
        if d <= Drive.TARGET_REACH_M then
            need_replan = true
        elseif target_kind == "node" and (d > Drive.TARGET_LOST_M or revalidate_in <= 0.0) then
            -- Drifted off or a chance to confirm the branch is still right.
            local check = Core.nearest_road_node(target.x, target.y, target.z)
            if check == nil or Core.dist2d(check.x, check.y, target.x, target.y) > 18.0 or d > Drive.TARGET_LOST_M then
                need_replan = true
            end
        end
    end
    if need_replan then
        target, target_kind = replan(px, py, pz, ph, speed, dest)
        revalidate_in = Drive.REVALIDATE_S
    end

    if target == nil then
        phase = "cruise"
        return
    end

    local tx, ty, tz = target_point(target)
    local bearing = Core.bearing(px, py, tx, ty)
    local err = Core.angle_delta(ph, bearing)

    -- Speed: cruise set point, cornering cap (scaled by drive profile), then
    -- traffic cap (follow distance scaled by drive profile).
    local prof = Config.profile()
    local cruise = Config.cruise_mps()
    local want = Traffic.corner_speed(cruise, err) * prof.corner
    local brake = false
    if get("traffic.aware") and lead ~= nil then
        local cap, lead_brake = Traffic.limit(speed, lead, get("follow.distance") * prof.follow)
        if cap ~= nil and cap < want then
            want = cap
        end
        brake = lead_brake
    end

    -- Brake hold: while it runs no drive task is issued (the brake task wins).
    brake_hold -= Drive.CONTROL_PERIOD_S
    if brake then
        brake_hold = Drive.BRAKE_HOLD_S
        phase = "brake"
        Core.call("TASK::TASK_VEHICLE_TEMP_ACTION", "h,h,i32,i32->", ped, veh, 27, 450)
        return
    end
    if brake_hold > 0.0 then
        phase = "brake"
        -- Nudge the brake task along so it never expires mid-hold.
        Core.call("TASK::TASK_VEHICLE_TEMP_ACTION", "h,h,i32,i32->", ped, veh, 27, 450)
        return
    end

    phase = "cruise"
    local drive_speed = math.max(want, 0.6)
    Core.call(
        "TASK::TASK_VEHICLE_DRIVE_STRAIGHT_TO_POINT",
        "h,h,v3,f32,f32,i32,b->",
        ped,
        veh,
        tx,
        ty,
        tz,
        drive_speed,
        2.0,
        0,
        false
    )

    -- Stuck watch: stopped with a task on and nothing braking means a wall,
    -- a ped, or a plan gone bad. Replan once, then give up cleanly.
    if speed < Drive.STUCK_MIN_SPEED_MPS then
        stuck_time += Drive.CONTROL_PERIOD_S
        if stuck_time >= 8.0 and not stuck_replanned then
            stuck_replanned = true
            target = nil
            event("log", "stuck: replanning")
        end
        if stuck_time >= Drive.STUCK_GIVE_UP_S then
            Drive.disengage(ped, "stuck")
            return
        end
    else
        stuck_time = 0.0
        stuck_replanned = false
    end
end

-- ---------------------------------------------------------------------------
-- Tick: called every frame by main
-- ---------------------------------------------------------------------------

function Drive.tick(ped, veh, step)
    local info = Drive.info
    info.cruise_kmh = Config.get("cruise.kmh")

    if ped == nil or veh == nil then
        if engaged then
            Drive.disengage(ped, "left_vehicle")
        end
        info.engaged = false
        info.phase = "idle"
        info.status = "No vehicle"
        info.road_mode = "idle"
        info.dest = nil
        info.dest_dist = nil
        info.eta_s = nil
        info.lead_gap = nil
        info.lead_speed = nil
        info.vehicles = {}
        return
    end

    local ok_c, px, py, pz = Core.coords(veh)
    local ok_h, ph = Core.heading(veh)
    if not ok_c then
        px, py, pz, ph = info.x, info.y, info.z, info.heading
    elseif not ok_h then
        ph = info.heading
    end
    local speed = Core.speed_mps(veh)
    info.x, info.y, info.z, info.heading = px, py, pz, ph
    info.speed_mps = speed
    info.speed_kmh = speed * 3.6
    info.engaged = engaged
    info.compass = Plan.compass(ph)

    -- Gear: signed forward speed tells drive from reverse; standstill is P.
    local fwd_speed = speed
    local ok_v, vx, vy = Core.call("ENTITY::GET_ENTITY_SPEED_VECTOR", "h,b->v3", veh, false)
    if ok_v and Core.finite(vx) and Core.finite(vy) then
        local fx, fy = Core.forward(ph)
        fwd_speed = vx * fx + vy * fy
    end
    if speed < 0.25 and not engaged then
        info.gear = "P"
    elseif fwd_speed < -0.5 then
        info.gear = "R"
    else
        info.gear = "D"
    end

    -- Nearby vehicles for the HUD and the traffic cap.
    scan_in -= step
    if scan_in <= 0.0 then
        scan_in = Traffic.SCAN_PERIOD_S
        vehicles = Traffic.scan(veh, px, py, pz, ph)
        lead = Traffic.lead(vehicles)
        Drive.info.vehicles = vehicles
        Drive.info.lead_gap = if lead ~= nil then lead.fwd else nil
        Drive.info.lead_speed = if lead ~= nil then lead.speed else nil
    end

    if not engaged then
        info.phase = "idle"
        info.status = "Standby"
        info.road_mode = "idle"
        info.dest = nil
        info.dest_dist = nil
        info.eta_s = nil
        info.steer_error = 0.0
        info.turn = "straight"
        info.nag = false
        info.engaged_s = 0.0
        return
    end

    engaged_s += step
    info.engaged_s = engaged_s
    info.nag = engaged_s >= Drive.NAG_AFTER_S
    -- Trip meters: distance driven under autopilot and the fastest seen.
    trip_m += speed * step
    if info.speed_kmh > trip_top_kmh then
        trip_top_kmh = info.speed_kmh
    end
    info.trip_m = trip_m
    info.trip_top_kmh = trip_top_kmh
    info.profile = Config.profile().label
    if info.nag and not nagged then
        nagged = true
        event("log", "hands on the wheel")
    end

    control_in -= step
    if control_in <= 0.0 then
        control_in = Drive.CONTROL_PERIOD_S
        run_control(ped, veh, px, py, pz, ph, speed)
    end

    info.phase = phase
    info.road_mode = target_kind
    info.dest = dest
    if dest ~= nil then
        info.dest_dist = Core.dist2d(px, py, dest.x, dest.y)
        info.eta_s = info.dest_dist / math.max(speed, 4.0)
    else
        info.dest_dist = nil
        info.eta_s = nil
    end
    if target ~= nil then
        local tx, ty = target_point(target)
        info.steer_error = Core.angle_delta(ph, Core.bearing(px, py, tx, ty))
    else
        info.steer_error = 0.0
    end
    if info.steer_error > 0.30 then
        info.turn = "left"
    elseif info.steer_error < -0.30 then
        info.turn = "right"
    else
        info.turn = "straight"
    end
    info.status = if phase == "brake" then "Braking"
        elseif phase == "stopping" then "Arriving"
        elseif phase == "arrived" then "Arrived"
        else "Driving"
end

-- Unload: stop the car cleanly (never leave a task on a ped we dropped).
function Drive.shutdown(ped)
    if engaged then
        Drive.disengage(ped, "unload")
    end
end

return Drive
