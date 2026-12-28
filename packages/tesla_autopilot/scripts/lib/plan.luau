-- Tesla Autopilot pure planning math: no natives, no requires, safe in any
-- VM (tick, HUD render, offline tests). Breaking the score/lead math out of
-- nav.luau and traffic.luau keeps both of them thin and lets the tests drive
-- this directly.

local Plan = {}

local TWO_PI = math.pi * 2.0

function Plan.clamp(v, lo, hi)
    if type(v) ~= "number" or v ~= v then
        return lo
    end
    if v < lo then
        return lo
    end
    if v > hi then
        return hi
    end
    return v
end

function Plan.normalize(rad)
    if type(rad) ~= "number" or rad ~= rad then
        return 0.0
    end
    local wrapped = rad % TWO_PI
    if wrapped < 0.0 then
        wrapped += TWO_PI
    end
    return wrapped
end

-- Shortest signed delta from `from` to `to` in (-pi, pi].
function Plan.angle_delta(from, to)
    local diff = (to - from) % TWO_PI
    if diff > math.pi then
        diff -= TWO_PI
    end
    return diff
end

function Plan.dist2d(ax, ay, bx, by)
    local dx = bx - ax
    local dy = by - ay
    return math.sqrt(dx * dx + dy * dy)
end

-- GTA heading from a to b: 0 faces +Y, +pi/2 faces -X.
function Plan.bearing(ax, ay, bx, by)
    local dx = bx - ax
    local dy = by - ay
    if dx == 0.0 and dy == 0.0 then
        return 0.0
    end
    return Plan.normalize(math.atan2(-dx, dy))
end

-- Point on the right-hand lane beside a road node centre.
function Plan.lane_point(node, lane_offset)
    local h = node.h or 0.0
    local right_x, right_y = math.cos(h), math.sin(h)
    local off = lane_offset or 0.0
    return node.x + right_x * off, node.y + right_y * off, node.z
end

-- Branch score: straight continuation is cheap, progress toward the
-- destination is worth much more when far away. A destination right beside
-- us lets the turn penalty pick the road instead of a U-turn.
function Plan.score(cand, destination)
    local score = -math.abs(cand.turn or 0.0) * 0.55
    if destination ~= nil then
        local to_dest = Plan.dist2d(cand.x, cand.y, destination.x, destination.y)
        cand.to_dest = to_dest
        score -= to_dest * 0.08
    end
    return score
end

-- Picks the best candidate out of a list (returns nil when empty).
function Plan.pick(cands, destination)
    local best = nil
    local best_score = nil
    for _, cand in ipairs(cands) do
        local s = Plan.score(cand, destination)
        if best == nil or s > best_score then
            best = cand
            best_score = s
        end
    end
    return best
end

-- Half-width of our own lane corridor and standstill gap to the lead car.
Plan.LANE_HALF_WIDTH_M = 2.4
Plan.MIN_GAP_M = 4.5

-- Drops candidates that sit on any recently visited node (loop avoidance while
-- navigating). Keeps the original list when everything was filtered, so a
-- small roundabout still has a branch to pick.
function Plan.filter_visited(cands, visited, radius)
    if visited == nil or #visited == 0 then
        return cands
    end
    local r = radius or 5.0
    local out = {}
    for _, cand in ipairs(cands) do
        local seen = false
        for _, v in ipairs(visited) do
            if Plan.dist2d(cand.x, cand.y, v.x, v.y) < r then
                seen = true
                break
            end
        end
        if not seen then
            out[#out + 1] = cand
        end
    end
    if #out == 0 then
        return cands
    end
    return out
end

-- Picks the closest vehicle ahead inside our lane corridor.
function Plan.lead(vehicles)
    local best = nil
    for _, v in ipairs(vehicles) do
        if v.fwd > 0.5 and math.abs(v.right) <= Plan.LANE_HALF_WIDTH_M then
            if best == nil or v.fwd < best.fwd then
                best = v
            end
        end
    end
    return best
end

-- Speed cap (m/s) and brake flag from the lead car's gap.
-- `follow_dist` is the gap the driver wants at a stop (the TACC set distance).
function Plan.limit(ours_mps, lead, follow_dist)
    if lead == nil then
        return nil, false
    end
    local gap = lead.fwd
    if gap <= Plan.MIN_GAP_M + 0.75 then
        return 0.0, ours_mps > 0.8
    end
    local span = math.max(follow_dist - Plan.MIN_GAP_M, 1.0)
    local ratio = Plan.clamp((gap - Plan.MIN_GAP_M) / span, 0.0, 1.0)
    -- Close the gap gently: stay a touch under the lead's pace.
    local cap = math.min(lead.speed + gap * 0.45, lead.speed * 0.95 + gap * 0.35)
    local target = cap * ratio
    local brake = gap < math.max(6.5, follow_dist * 0.45) and ours_mps > math.max(lead.speed + 1.0, 1.5)
    return math.max(target, 0.0), brake
end

-- Curved-road speed cap: the sharper the heading error, the slower we corner.
function Plan.corner_speed(cruise_mps, heading_error_rad)
    local err = math.abs(heading_error_rad or 0.0)
    local factor = Plan.clamp(1.0 - err * 0.95, 0.35, 1.0)
    return cruise_mps * factor
end

-- Compass point for a heading in radians (GTA: 0 = N, pi/2 = W).
local COMPASS = { "N", "NW", "W", "SW", "S", "SE", "E", "NE" }
function Plan.compass(h)
    local idx = math.floor(Plan.normalize(h) / (math.pi / 4.0) + 0.5) % 8 + 1
    return COMPASS[idx]
end

-- Drive profiles: how hard the car corners and how far it hangs back.
-- `corner` scales the cornering speed cap, `follow` scales the follow
-- distance (the gap kept to a lead car at a stop).
Plan.PROFILES = {
    { id = "chill", label = "CHILL", corner = 0.85, follow = 1.25 },
    { id = "standard", label = "STANDARD", corner = 1.00, follow = 1.00 },
    { id = "sport", label = "SPORT", corner = 1.12, follow = 0.80 },
}

function Plan.profile(id)
    local idx = math.floor(tonumber(id) or 2)
    if idx < 1 or idx > #Plan.PROFILES then
        idx = 2
    end
    return Plan.PROFILES[idx], idx
end

return Plan
