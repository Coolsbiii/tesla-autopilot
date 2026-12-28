-- Tesla Autopilot road planning: probes the game's road-node network ahead of
-- a node and scores the branches by heading continuation and (when a map
-- waypoint or destination is set) distance to the destination.
--
-- The probe only needs PATH::GET_CLOSEST_VEHICLE_NODE_WITH_HEADING (position +
-- road heading out): no node ids, no raw memory, no route table. Each probe
-- point is placed ~14 m from the node in a fan of headings, and the closest
-- node to each probe point is the next node along that road branch.

local Core = require("@/core")

local Nav = {}

Nav.PROBE_ANGLES_DEG = { 0.0, 24.0, -24.0, 48.0, -48.0, 86.0, -86.0 }
Nav.PROBE_STEP_M = 14.0
Nav.PROBE_FAR_STEP_M = 26.0
Nav.MIN_HOP_M = 4.0
Nav.MAX_HOP_M = 34.0
Nav.DEDUPE_M = 3.0
Nav.MIN_FORWARD_COS = -0.10 -- reject branches that face back down the road
Nav.MIN_LANE_COS = 0.34 -- branch road heading must roughly follow its direction

local DEG = math.pi / 180.0

-- A point on the right-hand lane beside a road node centre.
function Nav.lane_point(node, lane_offset)
    local x, y = Core.offset(node.x, node.y, node.h, 0.0, lane_offset or 0.0)
    return x, y, node.z
end

-- Probes the node's neighbourhood and returns distinct reachable next nodes.
function Nav.candidates_from_node(node)
    local out = {}
    if node == nil then
        return out
    end
    local function probe(angle_deg, step)
        local h = node.h + angle_deg * DEG
        local px, py = Core.offset(node.x, node.y, h, step, 0.0)
        local cand = Core.nearest_road_node(px, py, node.z)
        if cand == nil then
            return
        end
        local d = Core.dist2d(node.x, node.y, cand.x, cand.y)
        if d < Nav.MIN_HOP_M or d > Nav.MAX_HOP_M then
            return
        end
        local travel = Core.bearing(node.x, node.y, cand.x, cand.y)
        -- The road through the candidate must run along the way we'd travel.
        if math.cos(Core.angle_delta(travel, cand.h)) < Nav.MIN_LANE_COS then
            return
        end
        -- Don't pick a branch that goes back the way we came.
        if math.cos(Core.angle_delta(node.h, travel)) < Nav.MIN_FORWARD_COS then
            return
        end
        for _, existing in ipairs(out) do
            if Core.dist2d(existing.x, existing.y, cand.x, cand.y) < Nav.DEDUPE_M then
                return
            end
        end
        out[#out + 1] = {
            x = cand.x,
            y = cand.y,
            z = cand.z,
            h = cand.h,
            dist = d,
            turn = Core.angle_delta(node.h, cand.h),
        }
    end
    for _, angle in ipairs(Nav.PROBE_ANGLES_DEG) do
        probe(angle, Nav.PROBE_STEP_M)
    end
    probe(0.0, Nav.PROBE_FAR_STEP_M)
    return out
end

-- Scores one candidate: straight continuation is cheap, progress toward the
-- destination is worth much more when far away (so routes bend toward it),
-- while a destination right beside us lets the turn penalty pick the road.
function Nav.score(cand, destination)
    local score = -math.abs(cand.turn or 0.0) * 0.55
    if destination ~= nil then
        local to_dest = Core.dist2d(cand.x, cand.y, destination.x, destination.y)
        cand.to_dest = to_dest
        score -= to_dest * 0.08
    end
    return score
end

-- Picks the best candidate out of a list (returns nil when empty).
function Nav.pick(cands, destination)
    local best = nil
    local best_score = nil
    for _, cand in ipairs(cands) do
        local s = Nav.score(cand, destination)
        if best == nil or s > best_score then
            best = cand
            best_score = s
        end
    end
    return best
end

-- Chooses the next node to drive to, from a starting node.
function Nav.next_node(from_node, destination)
    if from_node == nil then
        return nil
    end
    local cands = Nav.candidates_from_node(from_node)
    return Nav.pick(cands, destination)
end

-- Finds the node ahead of a position along a heading (or nil when off grid).
function Nav.node_ahead(x, y, z, heading, ahead_m)
    local fx, fy = Core.forward(heading)
    return Core.nearest_road_node(x + fx * ahead_m, y + fy * ahead_m, z)
end

-- ---------------------------------------------------------------------------
-- GPS route drawing (VISE builtin, slot 2 keeps clear of missions and the
-- player's own waypoint). Best-effort: a build without it just skips it.
-- ---------------------------------------------------------------------------

Nav.GPS_SLOT = 2
Nav.GPS_COLOR = 0x0490DEB3 -- mission pink, the HUD's objective colour

function Nav.show_route(destination)
    if destination == nil then
        return false
    end
    local ok, dispatched = Core.call(
        "VISE::_START_GPS_ROUTE",
        "i32,u32,u32,v3,h->i32",
        Nav.GPS_SLOT,
        Nav.GPS_COLOR,
        0,
        destination.x,
        destination.y,
        destination.z,
        string.rep("\0", 16)
    )
    return ok and dispatched == 1
end

function Nav.hide_route()
    Core.call("PATH::_STOP_ROUTE_IN_GPS_SLOT", "i32->", Nav.GPS_SLOT)
end

return Nav
