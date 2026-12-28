-- Tesla Autopilot entry. Wires the driving brain, road planning, traffic
-- awareness, the menu surfaces (vise-menu page, overlay settings window,
-- Tesla-style HUD) and the hotkeys. Every native call happens inside the
-- tick handler or an unload handler, as VISE requires.

local Core = require("@/core")
local Config = require("@/config")
local Nav = require("@/nav")
local Drive = require("@/drive")
local Menu = require("@/hud")

local ok_bridge, MenuBridge = pcall(require, "menu_bridge")

local function bind(key, opts)
    if ok_bridge and MenuBridge ~= nil then
        return MenuBridge.bind_key(key, opts)
    end
    return function()
        return vise.input.just_pressed(key)
    end
end

local key_engage = bind("P", { alt = true })
local key_nav = bind("L", { alt = true })
local key_clear = bind("C", { alt = true })
local key_hud = bind("Q", { alt = true })
local key_traffic = bind("V", { alt = true })
local key_profile = bind("B", { alt = true })
local key_speed_down = bind("Z", { alt = true })
local key_speed_up = bind("M", { alt = true })

local function get(key)
    return Config.get(key)
end

local function toast(text)
    if vise.subtitle ~= nil and vise.subtitle.show ~= nil then
        pcall(vise.subtitle.show, text, 2600)
    end
end

local function cruise_toast()
    toast(string.format("Cruise %d km/h", math.floor(Config.get("cruise.kmh") + 0.5)))
end

local function do_toggle_engage(player)
    if Drive.is_engaged() then
        Drive.disengage(player, "off")
        return
    end
    if player == nil then
        toast("No player ped.")
        return
    end
    local veh = Core.vehicle_of(player)
    if veh == nil then
        toast("Get in a vehicle first.")
        return
    end
    local driver = Core.driver_of(veh)
    if driver ~= nil and driver ~= player then
        toast("Take the driver seat first.")
        return
    end
    if Drive.engage(player, veh) then
        return
    end
    toast("Could not engage.")
end

local function do_clear_waypoint()
    local ok = Core.call("MAP::SET_WAYPOINT_OFF", "->")
    if ok then
        toast("Waypoint cleared.")
    else
        toast("No waypoint to clear.")
    end
end

local function do_cruise(delta)
    Config.step_cruise(delta)
    Core.log(string.format("cruise %d km/h", math.floor(Config.get("cruise.kmh") + 0.5)))
    cruise_toast()
end

local function do_profile(index)
    local prof = Config.set_profile(index)
    Core.log("profile " .. tostring(prof.id))
    toast("Drive profile: " .. tostring(prof.label))
end

-- Events from the driving brain: log lines and toasts.
Drive.on_event = function(name, payload)
    if name == "engaged" then
        Core.log("engaged")
        toast("Autopilot engaged.")
    elseif name == "disengaged" then
        local why = tostring(payload or "off")
        Core.log("disengaged: " .. why)
        if why == "arrived" then
            toast("Destination reached.")
        elseif why == "stuck" then
            toast("Autopilot stopped: stuck.")
        elseif why == "left_vehicle" then
            toast("Autopilot off: left the vehicle.")
        else
            toast("Autopilot off.")
        end
    elseif name == "log" then
        Core.log(tostring(payload))
    end
end

-- Button presses queued from the overlay settings window, by name.
local actions = {
    engage = function(player)
        do_toggle_engage(player)
    end,
    cruise_down = function()
        do_cruise(-Config.CRUISE_STEP_KMH)
    end,
    cruise_up = function()
        do_cruise(Config.CRUISE_STEP_KMH)
    end,
    clear_dest = function()
        do_clear_waypoint()
    end,
    profile1 = function()
        do_profile(1)
    end,
    profile2 = function()
        do_profile(2)
    end,
    profile3 = function()
        do_profile(3)
    end,
}

-- vise-menu page hooks (called from Menu.poll on a tick).
Menu.on.set_hud = function(on)
    Config.set("hud.show", on)
end
Menu.on.set_mph = function(on)
    Config.set("hud.mph", on)
end
Menu.on.set_traffic = function(on)
    Config.set("traffic.aware", on)
end
Menu.on.set_nav = function(on)
    Config.set("nav.waypoint", on)
end
Menu.on.engage_toggle = function()
    do_toggle_engage(Core.player_ped())
end
Menu.on.profile_cycle = function()
    do_profile(nil)
end
Menu.on.profile_set = function(index)
    do_profile(index)
end
Menu.on.cruise_down = function()
    do_cruise(-Config.CRUISE_STEP_KMH)
end
Menu.on.cruise_up = function()
    do_cruise(Config.CRUISE_STEP_KMH)
end
Menu.on.clear_dest = function()
    do_clear_waypoint()
end

Menu.get = get

vise.events.on("vise.mods.restore_all", function()
    local player = Core.player_ped()
    Drive.disengage(player, "restore")
end)

-- Other scripts can drive the mod through these exports.
if vise.exports ~= nil and vise.exports.provide ~= nil then
    pcall(vise.exports.provide, "tesla_autopilot.engage", function()
        local player = Core.player_ped()
        local veh = Core.vehicle_of(player)
        if player == nil or veh == nil then
            return false
        end
        return Drive.engage(player, veh)
    end)
    pcall(vise.exports.provide, "tesla_autopilot.disengage", function()
        Drive.disengage(Core.player_ped(), "export")
        return true
    end)
    pcall(vise.exports.provide, "tesla_autopilot.status", function()
        return {
            engaged = Drive.is_engaged(),
            status = Drive.info.status,
            speed_kmh = Drive.info.speed_kmh,
            cruise_kmh = Config.get("cruise.kmh"),
        }
    end)
    pcall(vise.exports.provide, "tesla_autopilot.cruise", function(kmh)
        if type(kmh) ~= "number" then
            return Config.get("cruise.kmh")
        end
        Config.set("cruise.kmh", kmh)
        return Config.get("cruise.kmh")
    end)
    pcall(vise.exports.provide, "tesla_autopilot.set_destination", function(x, y, z)
        if type(x) ~= "number" or type(y) ~= "number" or type(z) ~= "number" then
            return false
        end
        -- Unpacked f32 ABI for HUD::_SET_NEW_WAYPOINT_AT_COORD (1.0.2.1).
        local ok = Core.call("HUD::_SET_NEW_WAYPOINT_AT_COORD", "f32,f32,f32,i32->", x, y, z, 0)
        return ok
    end)
end

Config.load()

-- Copies the live driving snapshot into the HUD table (primitives + the
-- vehicles list reference, replaced whole on every scan, never mutated).
local function publish_hud()
    local src = Drive.info
    local dst = Menu.hud
    dst.show = Config.get("hud.show")
    dst.mph = Config.get("hud.mph")
    dst.scale = Config.get("hud.scale")
    dst.follow_m = Config.get("follow.distance")
    dst.engaged = src.engaged
    dst.phase = src.phase
    dst.status = src.status
    dst.speed_kmh = src.speed_kmh
    dst.cruise_kmh = src.cruise_kmh
    dst.steer_error = src.steer_error
    dst.compass = src.compass
    dst.gear = src.gear
    dst.turn = src.turn
    dst.nag = src.nag
    dst.engaged_s = src.engaged_s
    dst.trip_m = src.trip_m
    dst.trip_top_kmh = src.trip_top_kmh
    dst.profile = src.profile
    dst.road_mode = src.road_mode
    dst.dest = src.dest
    dst.dest_dist = src.dest_dist
    dst.eta_s = src.eta_s
    dst.lead_gap = src.lead_gap
    dst.lead_speed = src.lead_speed
    dst.vehicles = src.vehicles
end

vise.on_tick(function(dt)
    if not Core.natives() then
        return
    end
    local step = Core.safe_dt(dt)

    Menu.poll(step)
    Menu.reflect(get)

    local player = Core.player_ped()

    -- Slider values and button presses from the overlay settings window.
    local pending_values, pending_actions = Menu.drain_ui()
    for key, value in pairs(pending_values) do
        Config.set(key, value)
    end
    for name in pairs(pending_actions) do
        local fn = actions[name]
        if fn ~= nil then
            pcall(fn, player)
        end
    end

    -- Hotkeys
    if key_engage() then
        do_toggle_engage(player)
    end
    if key_nav() then
        local on = Config.toggle("nav.waypoint")
        toast("Navigate to waypoint " .. (if on then "ON" else "OFF"))
    end
    if key_clear() then
        do_clear_waypoint()
    end
    if key_hud() then
        local on = Config.toggle("hud.show")
        toast("Tesla HUD " .. (if on then "ON" else "OFF"))
    end
    if key_traffic() then
        local on = Config.toggle("traffic.aware")
        toast("Traffic-aware braking " .. (if on then "ON" else "OFF"))
    end
    if key_profile() then
        do_profile(nil)
    end
    if key_speed_down() then
        do_cruise(-Config.CRUISE_STEP_KMH)
    end
    if key_speed_up() then
        do_cruise(Config.CRUISE_STEP_KMH)
    end

    if player == nil then
        Drive.tick(nil, nil, step)
        publish_hud()
        return
    end

    local veh = Core.vehicle_of(player)
    Drive.tick(player, veh, step)
    publish_hud()
end)

vise.on_unload(function(reason)
    if reason == "shutdown" then
        return
    end
    local player = Core.player_ped()
    Drive.shutdown(player)
    Nav.hide_route()
end)

Core.log("Tesla Autopilot loaded. Alt+P engage, Alt+L waypoint, Alt+Z/Alt+M speed, Alt+V traffic, Alt+C clear, Alt+Q HUD.")
