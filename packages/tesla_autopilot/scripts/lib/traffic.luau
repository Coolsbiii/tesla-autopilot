-- Tesla Autopilot traffic awareness: reads the vehicle pool snapshot through
-- VISE's own builtins (no raw memory) and puts every nearby vehicle into the
-- player car's frame (forward / right, metres). The pure lead pick, speed cap
-- and brake decision live in plan.luau and are re-exported here.

local Core = require("@/core")
local Plan = require("@/plan")

local Traffic = {}

Traffic.KIND_VEHICLE = 1 -- VISE::_POOL_* Kind enum: 0 ped, 1 vehicle, 2 object
Traffic.MAX_SCAN = 96 -- cap on pool slots read per scan
Traffic.RANGE_M = 80.0 -- vehicles past this are not drawn or followed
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

function Traffic.lead(vehicles)
    return Plan.lead(vehicles)
end

function Traffic.limit(ours_mps, lead, follow_dist)
    return Plan.limit(ours_mps, lead, follow_dist)
end

function Traffic.corner_speed(cruise_mps, heading_error_rad)
    return Plan.corner_speed(cruise_mps, heading_error_rad)
end

return Traffic
