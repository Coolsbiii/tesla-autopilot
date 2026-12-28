-- Tesla Autopilot traffic awareness: reads the vehicle pool snapshot through
-- VISE's own builtins (no raw memory), puts every nearby vehicle into the
-- player car's frame (forward / right, metres), and turns a lead car into a
-- speed cap and a brake request.

local Core = require("@/core")

local Traffic = {}

Traffic.KIND_VEHICLE = 1 -- VISE::_POOL_* Kind enum: 0 ped, 1 vehicle, 2 object
Traffic.MAX_SCAN = 96 -- cap on pool slots read per scan
Traffic.RANGE_M = 80.0 -- vehicles past this are not drawn or followed
Traffic.LANE_HALF_WIDTH_M = 2.4 -- half-width of our own lane corridor
Traffic.MIN_GAP_M = 4.5 -- standstill gap to the car in front
Traffic.SCAN_PERIOD_S = 0.25 -- pool scan rate

-- Scans nearby vehicles -> array of { x, y, z, heading, speed, fwd, right, gap }.
-- `self_veh` and anything without valid coordinates are skipped.
function Traffic.scan(self_veh, px, py, pz, pheading)
    local list = {}
    local ok_count, count = Core.call("VISE::_POOL_SNAPSHOT", "i32->i32", Traffic.KIND_VEHICLE)
    if not ok_count or type(count) ~= "number" or count <= 0 then
        return list
    end
    local n = math.floor(count)
    if n > Traffic.MAX_SCAN then
        n = Traffic.MAX_SCAN
    end
    local fx, fy = Core.forward(pheading)
    local rx, ry = Core.right(pheading)
    for i = 0, n - 1 do
        local ok_h, h = Core.call("VISE::_POOL_SNAPSHOT_AT", "i32,i32->h", Traffic.KIND_VEHICLE, i)
        if ok_h and Core.valid_handle(h) and h ~= self_veh then
            local ok_c, x, y, z = Core.coords(h)
            if ok_c then
                local dx = x - px
                local dy = y - py
                local fwd = dx * fx + dy * fy
                local right = dx * rx + dy * ry
                local planar = math.sqrt(fwd * fwd + right * right)
                if planar <= Traffic.RANGE_M then
                    local ok_hd, hd = Core.heading(h)
                    list[#list + 1] = {
                        x = x,
                        y = y,
                        z = z,
                        heading = if ok_hd then hd else 0.0,
                        speed = Core.speed_mps(h),
                        fwd = fwd,
                        right = right,
                        gap = fwd,
                    }
                end
            end
        end
    end
    return list
end

-- Pure: picks the closest vehicle ahead inside our lane corridor.
function Traffic.lead(vehicles)
    local best = nil
    for _, v in ipairs(vehicles) do
        if v.fwd > 0.5 and math.abs(v.right) <= Traffic.LANE_HALF_WIDTH_M then
            if best == nil or v.fwd < best.fwd then
                best = v
            end
        end
    end
    return best
end

-- Pure: speed cap (m/s) and brake flag from the lead car's gap.
-- `follow_dist` is the gap the driver wants at a stop (the TACC set distance).
function Traffic.limit(ours_mps, lead, follow_dist)
    if lead == nil then
        return nil, false
    end
    local gap = lead.fwd
    if gap <= Traffic.MIN_GAP_M then
        return 0.0, ours_mps > 0.8
    end
    local span = math.max(follow_dist - Traffic.MIN_GAP_M, 1.0)
    local ratio = Core.clamp((gap - Traffic.MIN_GAP_M) / span, 0.0, 1.0)
    -- Close the gap gently: always stay a touch under the lead's pace.
    local cap = math.min(lead.speed + math.max(gap - Traffic.MIN_GAP_M, 0.0) * 0.45, lead.speed * 0.95 + gap * 0.35)
    local target = cap * ratio + 0.0
    local brake = gap < math.max(6.5, follow_dist * 0.45) and ours_mps > math.max(lead.speed + 1.0, 1.5)
    return math.max(target, 0.0), brake
end

-- Curved-road speed cap: the sharper the heading error, the slower we corner.
function Traffic.corner_speed(cruise_mps, heading_error_rad)
    local err = math.abs(heading_error_rad or 0.0)
    local factor = Core.clamp(1.0 - err * 0.95, 0.35, 1.0)
    return cruise_mps * factor
end

return Traffic
