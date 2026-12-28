-- Tesla Autopilot core: safe native wrappers and heading math.
-- Natives are only ever called inside vise.on_tick (VISE contract); every
-- call is wrapped so a missing native or a changed signature never stops
-- the tick handler. GTA VI 1.0.2.1 headings are radians: 0 faces +Y,
-- +pi/2 faces -X; forward is (-sin h, cos h), right is (cos h, sin h).

local Core = {}

Core.LOG_PREFIX = "tesla_autopilot: "

function Core.log(msg)
    vise.log(Core.LOG_PREFIX .. tostring(msg))
end

function Core.natives()
    return vise.native ~= nil and vise.native.available() == true
end

-- Returns true plus the native's return values, or false when the call raised.
function Core.call(name, sig, ...)
    if not Core.natives() then
        return false
    end
    local ok, a, b, c, d = pcall(vise.native.call, name, sig, ...)
    if not ok then
        return false
    end
    return true, a, b, c, d
end

function Core.finite(v)
    return type(v) == "number" and v == v and v ~= math.huge and v ~= -math.huge
end

function Core.clamp(v, lo, hi)
    if not Core.finite(v) then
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

-- dt is clamped so a frame spike cannot blow up a timer or the controller.
function Core.safe_dt(dt)
    if not Core.finite(dt) then
        return 1.0 / 60.0
    end
    return Core.clamp(dt, 0.001, 0.1)
end

-- VISE's handle_valid is "16-byte raw string with at least one non-zero byte".
function Core.valid_handle(handle)
    if type(handle) ~= "string" or #handle ~= 16 then
        return false
    end
    for i = 1, 16 do
        if string.byte(handle, i) ~= 0 then
            return true
        end
    end
    return false
end

-- ---------------------------------------------------------------------------
-- Heading math (radians, GTA convention: 0 = +Y, +pi/2 = -X)
-- ---------------------------------------------------------------------------

local TWO_PI = math.pi * 2.0

function Core.normalize(rad)
    if not Core.finite(rad) then
        return 0.0
    end
    local wrapped = rad % TWO_PI
    if wrapped < 0.0 then
        wrapped += TWO_PI
    end
    return wrapped
end

-- Shortest signed delta from `from` to `to` in (-pi, pi].
function Core.angle_delta(from, to)
    local diff = (to - from) % TWO_PI
    if diff > math.pi then
        diff -= TWO_PI
    end
    return diff
end

-- Heading facing from (ax, ay) toward (bx, by).
function Core.bearing(ax, ay, bx, by)
    local dx = bx - ax
    local dy = by - ay
    if dx == 0.0 and dy == 0.0 then
        return 0.0
    end
    return Core.normalize(math.atan2(-dx, dy))
end

function Core.forward(h)
    return -math.sin(h), math.cos(h)
end

function Core.right(h)
    return math.cos(h), math.sin(h)
end

-- Moves a point along a heading: forward along the nose, right to its side.
function Core.offset(x, y, heading, forward_m, right_m)
    local fx, fy = Core.forward(heading)
    local rx, ry = Core.right(heading)
    local side = right_m or 0.0
    return x + fx * forward_m + rx * side, y + fy * forward_m + ry * side
end

function Core.dist2d(ax, ay, bx, by)
    local dx = bx - ax
    local dy = by - ay
    return math.sqrt(dx * dx + dy * dy)
end

-- ---------------------------------------------------------------------------
-- Entity wrappers
-- ---------------------------------------------------------------------------

function Core.player_ped()
    local ok, ped = Core.call("PLAYER::PLAYER_PED_ID", "->h")
    if not ok or not Core.valid_handle(ped) then
        return nil
    end
    return ped
end

function Core.exists(handle)
    if not Core.valid_handle(handle) then
        return false
    end
    local ok, e = Core.call("ENTITY::DOES_ENTITY_EXIST", "h->b", handle)
    return ok and e == true
end

function Core.coords(entity)
    local ok, x, y, z = Core.call("ENTITY::GET_ENTITY_COORDS", "h,b->v3", entity, true)
    if not ok or not (Core.finite(x) and Core.finite(y) and Core.finite(z)) then
        return false, 0.0, 0.0, 0.0
    end
    return true, x, y, z
end

function Core.heading(entity)
    local ok, h = Core.call("ENTITY::GET_ENTITY_HEADING", "h->f32", entity)
    if not ok or not Core.finite(h) then
        return false, 0.0
    end
    return true, Core.normalize(h)
end

function Core.speed_mps(entity)
    local ok, v = Core.call("ENTITY::GET_ENTITY_SPEED", "h->f32", entity)
    if not ok or not Core.finite(v) then
        return 0.0
    end
    return math.max(v, 0.0)
end

-- The vehicle the ped is sitting in, or nil (16-byte handle)
function Core.vehicle_of(ped)
    if ped == nil then
        return nil
    end
    local ok, veh = Core.call("PED::GET_VEHICLE_PED_IS_USING", "h,b->h", ped, false)
    if not ok or not Core.valid_handle(veh) then
        return nil
    end
    if not Core.exists(veh) then
        return nil
    end
    return veh
end

-- The ped sitting in the driver's seat (seat -1), or nil when the read fails.
function Core.driver_of(veh)
    if veh == nil then
        return nil
    end
    local ok, ped = Core.call("VEHICLE::GET_PED_IN_VEHICLE_SEAT", "h,i32->h", veh, -1)
    if not ok or not Core.valid_handle(ped) then
        return nil
    end
    return ped
end

-- ---------------------------------------------------------------------------
-- Road node + ground queries (call inside vise.on_tick)
-- ---------------------------------------------------------------------------

-- Closest road node to a point: returns { x, y, z, h } or nil.
-- 1.0.2.1 layout: (x, y, z, Vector3* outPosition, float* outHeading, p5).
-- The two out pointers are Luau buffers (vise.native.call aligns them).
-- A position outside the playable Leonida bounds (VISE RE doc: X -10156..4712,
-- Y -8574..10742) is a garbled read, not a node: such a point is refused
-- instead of being driven to.
Core.WORLD_X_MIN = -10156.0
Core.WORLD_X_MAX = 4712.0
Core.WORLD_Y_MIN = -8574.0
Core.WORLD_Y_MAX = 10742.0
Core.WORLD_Z_MIN = -200.0
Core.WORLD_Z_MAX = 2000.0

function Core.in_world(x, y, z)
    if not (Core.finite(x) and Core.finite(y) and Core.finite(z)) then
        return false
    end
    if x < Core.WORLD_X_MIN or x > Core.WORLD_X_MAX then
        return false
    end
    if y < Core.WORLD_Y_MIN or y > Core.WORLD_Y_MAX then
        return false
    end
    if z < Core.WORLD_Z_MIN or z > Core.WORLD_Z_MAX then
        return false
    end
    return true
end

function Core.nearest_road_node(x, y, z)
    if not Core.natives() then
        return nil
    end
    local pos_buf = buffer.create(16)
    local head_buf = buffer.create(4)
    local ok, hit = Core.call(
        "PATH::GET_CLOSEST_VEHICLE_NODE_WITH_HEADING",
        "v3,buf,buf,i32->b",
        x,
        y,
        z,
        pos_buf,
        head_buf,
        0
    )
    if not ok or hit ~= true then
        return nil
    end
    local nx = buffer.readf32(pos_buf, 0)
    local ny = buffer.readf32(pos_buf, 4)
    local nz = buffer.readf32(pos_buf, 8)
    local nh = buffer.readf32(head_buf, 0)
    if not (Core.finite(nx) and Core.finite(ny) and Core.finite(nz) and Core.finite(nh)) then
        return nil
    end
    if nx == 0.0 and ny == 0.0 and nz == 0.0 then
        return nil
    end
    if not Core.in_world(nx, ny, nz) then
        return nil
    end
    return { x = nx, y = ny, z = nz, h = Core.normalize(nh) }
end

-- Map waypoint (the player's own destination pin): returns x, y, z or nil.
function Core.read_waypoint()
    local ok_act, active = Core.call("MAP::IS_WAYPOINT_ACTIVE", "->b")
    if not ok_act or active ~= true then
        return nil
    end
    local ok, x, y, z = Core.call("MAP::_GET_WAYPOINT_COORDS", "->v3")
    if not ok or not (Core.finite(x) and Core.finite(y) and Core.finite(z)) then
        return nil
    end
    if x == 0.0 and y == 0.0 then
        return nil
    end
    return { x = x, y = y, z = z }
end

return Core
