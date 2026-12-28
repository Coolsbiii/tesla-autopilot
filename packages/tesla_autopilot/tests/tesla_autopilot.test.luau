-- Offline tests for Tesla Autopilot, run by VISE's fake game (vise-mod-test).
-- They drive the real package entry: hotkeys, config, road-follow fallback,
-- waypoint arrival and persistence. Pure planning math is tested through
-- plan.luau (the only module with no requires of its own). T.fake only
-- answers inside a test (top-level calls run before the runner handles
-- events), so the fakes are set up in their own first test.

local T = require("vise_test")

T.test("loads and announces itself", function()
    T.logged("Tesla Autopilot loaded")
end)

T.test("heading math follows the GTA radian convention", function()
    local Core = require("tesla_autopilot/core")
    T.equal(Core.clamp(5, 0, 3), 3)
    T.equal(Core.clamp(-2, 0, 3), 0)

    -- Heading 0 faces +Y, +pi/2 faces -X.
    local fx, fy = Core.forward(0.0)
    T.near(fx, 0.0, 0.001)
    T.near(fy, 1.0, 0.001)
    local lx, ly = Core.forward(math.pi / 2)
    T.near(lx, -1.0, 0.001)
    T.near(ly, 0.0, 0.001)

    local x, y = Core.offset(0, 0, 0.0, 2.0, 1.7)
    T.near(x, 1.7, 0.001)
    T.near(y, 2.0, 0.001)

    T.near(Core.angle_delta(0.1, 0.3), 0.2, 0.001)
    T.near(Core.angle_delta(math.pi - 0.1, -math.pi + 0.1), 0.2, 0.001)
    T.near(Core.bearing(0, 0, -10, 0), math.pi / 2, 0.001)
end)

T.test("plan picks the branch that moves toward the destination", function()
    local Plan = require("tesla_autopilot/plan")
    local straight = { x = 0.0, y = 20.0, z = 0.0, h = 0.0, dist = 20.0, turn = 0.0 }
    local left = { x = -18.0, y = 6.0, z = 0.0, h = math.pi / 2, dist = 19.0, turn = math.pi / 2 }
    local right = { x = 18.0, y = 6.0, z = 0.0, h = -math.pi / 2, dist = 19.0, turn = -math.pi / 2 }

    -- Without a destination the straightest road wins.
    local best_open = Plan.pick({ straight, left, right }, nil)
    T.equal(best_open, straight)

    -- With a destination far off to the left (-X), that branch wins.
    local dest = { x = -400.0, y = 20.0, z = 0.0 }
    local best_nav = Plan.pick({ straight, left, right }, dest)
    T.equal(best_nav, left)
    T.truthy(best_nav.to_dest < straight.to_dest)
end)

T.test("lane point sits to the right of a road node and compass maps headings", function()
    local Plan = require("tesla_autopilot/plan")
    local x, y, z = Plan.lane_point({ x = 0.0, y = 0.0, z = 5.0, h = 0.0 }, 1.7)
    T.near(x, 1.7, 0.001)
    T.near(y, 0.0, 0.001)
    T.near(z, 5.0, 0.001)

    local x2, y2 = Plan.lane_point({ x = 0.0, y = 0.0, z = 5.0, h = math.pi / 2 }, 1.7)
    T.near(x2, 0.0, 0.001)
    T.near(y2, 1.7, 0.001)

    T.equal(Plan.compass(0.0), "N")
    T.equal(Plan.compass(math.pi / 2), "W")
    T.equal(Plan.compass(math.pi), "S")
    T.equal(Plan.compass(math.pi * 1.5), "E")

    -- Drive profiles: chill corners gentler and hangs further back than sport.
    local p1, i1 = Plan.profile(1)
    T.equal(p1.id, "chill")
    T.equal(i1, 1)
    T.equal(Plan.profile(99).id, "standard")
    T.truthy(Plan.profile(1).corner < Plan.profile(3).corner)
    T.truthy(Plan.profile(1).follow > Plan.profile(3).follow)
end)

T.test("traffic picks the nearest car ahead in lane and brakes for it", function()
    local Plan = require("tesla_autopilot/plan")
    local nearby = {
        { fwd = 30.0, right = 0.5, speed = 10.0 },
        { fwd = 12.0, right = -0.8, speed = 6.0 },
        { fwd = 8.0, right = 6.0, speed = 5.0 }, -- parked off-lane, ignored
        { fwd = -4.0, right = 0.0, speed = 9.0 }, -- behind us, ignored
    }
    local lead = Plan.lead(nearby)
    T.truthy(lead ~= nil)
    T.near(lead.fwd, 12.0, 0.001)

    -- Plenty of gap: a speed cap, no brake.
    local cap_far, brake_far = Plan.limit(16.0, lead, 18.0)
    T.truthy(cap_far ~= nil and cap_far > 5.0 and cap_far < 16.0)
    T.equal(brake_far, false)

    -- Right on the lead car: full stop and brake.
    local cap_close, brake_close = Plan.limit(16.0, { fwd = 4.6, right = 0.0, speed = 2.0 }, 18.0)
    T.near(cap_close, 0.0, 0.001)
    T.equal(brake_close, true)

    -- No lead: no limit.
    local cap_none = Plan.limit(16.0, nil, 18.0)
    T.equal(cap_none, nil)

    -- Corners cap cruise speed.
    T.truthy(Plan.corner_speed(16.0, 1.2) < 16.0)
    T.near(Plan.corner_speed(16.0, 0.0), 16.0, 0.001)

    -- Loop avoidance drops branches on already-visited nodes and keeps the
    -- original list when everything would be dropped.
    local visited = { { x = 0.0, y = 20.0 } }
    local on_visited = { x = 0.0, y = 21.0 }
    local fresh = { x = 30.0, y = 20.0 }
    local filtered = Plan.filter_visited({ on_visited, fresh }, visited, 5.0)
    T.equal(#filtered, 1)
    T.equal(filtered[1], fresh)
    T.equal(#Plan.filter_visited({ on_visited }, visited, 5.0), 1)
end)

T.test("fake the player ped, the car and the world", function()
    T.fake("PLAYER::PLAYER_PED_ID", "h", 1)
    T.fake("PED::GET_VEHICLE_PED_IS_USING", "h", 2)
    T.fake("ENTITY::DOES_ENTITY_EXIST", "b", true)
    T.fake("ENTITY::GET_ENTITY_COORDS", "v3", 100.0, 200.0, 30.0)
    T.fake("ENTITY::GET_ENTITY_HEADING", "f32", 0.0)
    T.fake("ENTITY::GET_ENTITY_SPEED", "f32", 0.0)
    T.fake("MAP::IS_WAYPOINT_ACTIVE", "b", false)
    T.fake("VISE::_POOL_SNAPSHOT", "i32", 0)
    T.fake("PATH::GET_CLOSEST_VEHICLE_NODE_WITH_HEADING", "b", false)
end)

T.test("Alt+P engages and issues the drive task straight ahead", function()
    T.hold("ALT")
    T.press("P")
    T.wait(700)
    T.release("ALT")

    T.logged("engaged")
    T.assert_called("VEHICLE::SET_VEHICLE_ENGINE_ON")
    local calls = T.calls("TASK::TASK_VEHICLE_DRIVE_STRAIGHT_TO_POINT", "h,h,v3,f32,f32,i32,b")
    T.truthy(#calls > 0)
    local last = calls[#calls]
    T.equal(last[1], 1) -- ped
    T.equal(last[2], 2) -- vehicle
    -- No road nodes in the fake game: the fallback aims 12 m straight ahead.
    T.near(last[3].x, 100.0, 0.5)
    T.near(last[3].y, 212.0, 0.5)
    T.near(last[4], 60.0 / 3.6, 0.2) -- default 60 km/h cruise
end)

T.test("Alt+Z lowers cruise speed, logs it and persists it", function()
    T.hold("ALT")
    T.press("Z")
    T.wait(300)
    T.release("ALT")
    local data = T.storage_read("tesla_autopilot")
    T.near(data["cruise.kmh"], 55.0, 0.01)
    T.logged("cruise 55 km/h")
end)

T.test("Alt+M raises cruise speed back", function()
    T.hold("ALT")
    T.press("M")
    T.wait(300)
    T.release("ALT")
    local data = T.storage_read("tesla_autopilot")
    T.near(data["cruise.kmh"], 60.0, 0.01)
    T.logged("cruise 60 km/h")
end)

T.test("a map waypoint right beside the car ends the trip at the mark", function()
    -- Autopilot is still engaged from the earlier test: switch it off first.
    T.hold("ALT")
    T.press("P")
    T.wait(400)
    T.release("ALT")
    T.logged("disengaged: off")

    T.fake("MAP::IS_WAYPOINT_ACTIVE", "b", true)
    T.fake("MAP::_GET_WAYPOINT_COORDS", "v3", 100.0, 208.0, 30.0)
    -- Engage after the waypoint is live: first control tick sees it already
    -- inside the arrive radius at standstill, stops the task and reports it.
    T.hold("ALT")
    T.press("P")
    T.wait(700)
    T.release("ALT")
    T.logged("disengaged: arrived")
    T.assert_called("VISE::_START_GPS_ROUTE")
    T.assert_called("TASK::CLEAR_PED_TASKS_IMMEDIATELY")
end)

T.test("Alt+P again engages and disengages cleanly, clearing the ped task", function()
    T.fake("MAP::IS_WAYPOINT_ACTIVE", "b", false)
    T.hold("ALT")
    T.press("P")
    T.wait(600)
    T.press("P")
    T.wait(400)
    T.release("ALT")
    local lines = T.log_count("disengaged: off")
    T.truthy(lines > 0)
    T.assert_called("TASK::CLEAR_PED_TASKS_IMMEDIATELY")
end)

T.test("Alt+Q toggles the HUD and Alt+V toggles traffic braking", function()
    T.hold("ALT")
    T.press("Q")
    T.wait(300)
    T.press("V")
    T.wait(300)
    T.release("ALT")
    local data = T.storage_read("tesla_autopilot")
    T.equal(data["hud.show"], false)
    T.equal(data["traffic.aware"], false)
end)

T.test("Alt+B cycles the drive profile and persists it", function()
    T.hold("ALT")
    T.press("B")
    T.wait(300)
    T.release("ALT")
    local data = T.storage_read("tesla_autopilot")
    T.near(data["drive.profile"], 3.0, 0.01)
    T.logged("profile sport")

    T.hold("ALT")
    T.press("B")
    T.wait(300)
    T.release("ALT")
    T.logged("profile chill")
    local data2 = T.storage_read("tesla_autopilot")
    T.near(data2["drive.profile"], 1.0, 0.01)
end)
