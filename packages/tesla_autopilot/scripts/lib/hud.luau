-- Tesla Autopilot menu surface: the vise-menu Extensions page, the overlay
-- settings window, and the Tesla-style driving visualisation HUD.
--
-- Rendering callbacks never touch natives. Slider and button changes are
-- queued in ui_pending / ui_actions and applied by main on the next tick.

local Menu = {}

local ok_bridge, MenuBridge = pcall(require, "menu_bridge")

local bridge = nil
local page = nil

Menu.on = {}
Menu.get = nil -- main sets this to Config.get so the overlay can read settings

-- HUD snapshot, copied from Drive.info on the tick (never written here).
Menu.hud = {
    show = true,
    mph = false,
    scale = 1.0,
    engaged = false,
    phase = "idle",
    status = "Standby",
    speed_kmh = 0.0,
    cruise_kmh = 60.0,
    steer_error = 0.0,
    compass = "N",
    gear = "P",
    turn = "straight",
    nag = false,
    engaged_s = 0.0,
    trip_m = 0.0,
    trip_top_kmh = 0.0,
    profile = "STANDARD",
    road_mode = "idle",
    dest = nil,
    dest_dist = nil,
    eta_s = nil,
    lead_gap = nil,
    lead_speed = nil,
    follow_m = 18.0,
    vehicles = {},
}

local ui_pending = {}
local ui_actions = {}

local function call_hook(name, ...)
    local fn = Menu.on[name]
    if fn ~= nil then
        pcall(fn, ...)
    end
end

function Menu.queue_action(name)
    ui_actions[name] = true
end

-- Hands the queued slider values and button presses to main; the tables are
-- swapped out so a callback writing during the drain cannot be lost.
function Menu.drain_ui()
    local pending = ui_pending
    local actions = ui_actions
    ui_pending = {}
    ui_actions = {}
    return pending, actions
end

if ok_bridge and MenuBridge ~= nil then
    bridge = MenuBridge.new()
    page = bridge:add_menu("tesla_autopilot", "Tesla Autopilot", "Self-driving for your car: lane follow, traffic braking, waypoint navigation, Tesla HUD.")
    Menu.bridge = bridge
    Menu.page = page

    page:add_toggle("hud", "Tesla HUD (Alt+Q)", "Show the driving visualisation and speed panel.", true, function(on)
        call_hook("set_hud", on)
    end)
    page:add_toggle("mph", "Speed in mph", "Show speeds in mph instead of km/h.", false, function(on)
        call_hook("set_mph", on)
    end)
    page:add_toggle("traffic", "Traffic-aware braking", "Slow down and brake for vehicles ahead in your lane.", true, function(on)
        call_hook("set_traffic", on)
    end)
    page:add_toggle("nav", "Navigate to map waypoint (Alt+L)", "Drive to the waypoint you set on the map, then stop there.", true, function(on)
        call_hook("set_nav", on)
    end)

    page:add_action("engage", "Engage / disengage (Alt+P)", "Start or stop Autopilot in the vehicle you are sitting in.", function()
        call_hook("engage_toggle")
    end)
    page:add_action("profile_cycle", "Cycle drive profile (Alt+B)", "Chill / Standard / Sport: cornering speed and follow distance.", function()
        call_hook("profile_cycle")
    end)
    page:add_action("cruise_down", "Cruise speed -5 (Alt+Z)", "Drop the autopilot cruise speed by 5 km/h.", function()
        call_hook("cruise_down")
    end)
    page:add_action("cruise_up", "Cruise speed +5 (Alt+M)", "Raise the autopilot cruise speed by 5 km/h.", function()
        call_hook("cruise_up")
    end)
    page:add_action("clear_dest", "Clear map waypoint (Alt+C)", "Remove the waypoint so the autopilot just follows the road.", function()
        call_hook("clear_dest")
    end)
end

local sync_accum = 0.0

function Menu.poll(dt)
    if bridge == nil then
        return
    end
    bridge:poll()
    sync_accum = sync_accum + dt
    if bridge:is_dirty() and sync_accum >= 0.25 then
        sync_accum = 0.0
        bridge:sync(false)
    end
end

-- Mirrors stored settings onto the menu toggles so the page always shows
-- what is actually applied.
function Menu.reflect(get)
    if page == nil then
        return
    end
    page:set_toggle("hud", get("hud.show"))
    page:set_toggle("mph", get("hud.mph"))
    page:set_toggle("traffic", get("traffic.aware"))
    page:set_toggle("nav", get("nav.waypoint"))
end

-- Overlay window: real sliders for every number (vise.ui.on_menu runs on the
-- render thread, so controls only queue values).
local function slider(id, label, lo, hi, getv)
    local value = getv(id)
    if type(value) ~= "number" then
        value = lo
    end
    local next_value, changed = vise.ui.slider_float(label, value, lo, hi)
    if changed then
        ui_pending[id] = next_value
    end
end

local function toggle(id, label, getv)
    local on, changed = vise.ui.checkbox(label, getv(id) == true)
    if changed then
        ui_pending[id] = on
    end
end

local function draw_window()
    if Menu.get == nil or vise.ui == nil or vise.ui.window == nil then
        return
    end
    local getv = Menu.get
    vise.ui.window("Tesla Autopilot", function()
        local info = Menu.hud
        vise.ui.text(string.format("State: %s   Speed: %.0f km/h", info.status, info.speed_kmh))
        vise.ui.text(string.format("Cruise: %.0f km/h   Road: %s   Profile: %s", info.cruise_kmh, info.road_mode, info.profile or "STANDARD"))
        if info.dest_dist ~= nil then
            vise.ui.text(string.format("Destination: %.0f m   ETA: %.0f s", info.dest_dist, info.eta_s or 0.0))
        end
        vise.ui.text(string.format("Trip: %.2f km   Top: %.0f km/h", (info.trip_m or 0.0) / 1000.0, info.trip_top_kmh or 0.0))
        vise.ui.separator()
        vise.ui.text("Autopilot")
        slider("cruise.kmh", "Cruise speed (km/h)", 20.0, 180.0, getv)
        slider("follow.distance", "Follow distance (m)", 6.0, 40.0, getv)
        slider("lane.offset", "Lane offset (m)", 0.0, 3.0, getv)
        slider("steer.lookahead", "Lookahead (s)", 0.30, 2.00, getv)
        slider("arrive.radius", "Arrive radius (m)", 5.0, 25.0, getv)
        toggle("traffic.aware", "Traffic-aware braking", getv)
        toggle("nav.waypoint", "Navigate to map waypoint (Alt+L)", getv)
        vise.ui.separator()
        vise.ui.text("HUD")
        slider("hud.scale", "HUD scale", 0.60, 1.60, getv)
        toggle("hud.show", "Tesla HUD (Alt+Q)", getv)
        toggle("hud.mph", "Speed in mph", getv)
        vise.ui.separator()
        if vise.ui.button("Engage / disengage (Alt+P)") then
            Menu.queue_action("engage")
        end
        vise.ui.same_line()
        if vise.ui.button("Cruise -5") then
            Menu.queue_action("cruise_down")
        end
        vise.ui.same_line()
        if vise.ui.button("Cruise +5") then
            Menu.queue_action("cruise_up")
        end
        if vise.ui.button("Clear map waypoint (Alt+C)") then
            Menu.queue_action("clear_dest")
        end
        vise.ui.text("Drive profile")
        if vise.ui.button("Chill") then
            Menu.queue_action("profile1")
        end
        vise.ui.same_line()
        if vise.ui.button("Standard") then
            Menu.queue_action("profile2")
        end
        vise.ui.same_line()
        if vise.ui.button("Sport") then
            Menu.queue_action("profile3")
        end
    end, { x = 880, y = 120, w = 380, h = 560, bg = { 0.03, 0.04, 0.06, 0.95 } })
end

if vise.ui ~= nil and vise.ui.on_menu ~= nil then
    vise.ui.on_menu(function()
        pcall(draw_window)
    end)
end

-- ---------------------------------------------------------------------------
-- HUD drawing
-- ---------------------------------------------------------------------------

local function text_px(x, y, text, size, r, g, b, a, weight, align)
    if vise.ui.draw_text_px ~= nil then
        local ok, drew = pcall(vise.ui.draw_text_px, x, y, text, size, r, g, b, a, weight or 0, align or 0)
        if ok and drew == true then
            return
        end
    end
    vise.ui.draw_text(x, y, text, r, g, b, a)
end

local function rect_outline(x, y, w, h, r, g, b, a, rounding, thickness)
    if vise.ui.draw_rect_outline ~= nil then
        pcall(vise.ui.draw_rect_outline, x, y, w, h, r, g, b, a, rounding or 0.0, thickness or 1.5)
    end
end

-- Car drawn from rounded rectangles: Tesla's silhouette, nose pointing up.
local function draw_ego_car(cx, cy, s, engaged)
    local bw, bh = 40.0 * s, 72.0 * s
    local bx, by = cx - bw * 0.5, cy - bh * 0.5
    -- Wheels tucked at the corners.
    vise.ui.draw_rect(bx - 5.0 * s, by + 10.0 * s, 7.0 * s, 15.0 * s, 0.10, 0.11, 0.13, 1.0, 3.0 * s)
    vise.ui.draw_rect(bx + bw - 2.0 * s, by + 10.0 * s, 7.0 * s, 15.0 * s, 0.10, 0.11, 0.13, 1.0, 3.0 * s)
    vise.ui.draw_rect(bx - 5.0 * s, by + bh - 25.0 * s, 7.0 * s, 15.0 * s, 0.10, 0.11, 0.13, 1.0, 3.0 * s)
    vise.ui.draw_rect(bx + bw - 2.0 * s, by + bh - 25.0 * s, 7.0 * s, 15.0 * s, 0.10, 0.11, 0.13, 1.0, 3.0 * s)
    -- Body.
    vise.ui.draw_rect(bx, by, bw, bh, 0.93, 0.95, 0.98, 0.97, 12.0 * s)
    -- Glass: windscreen up top, roof panel, rear glass.
    vise.ui.draw_rect(bx + 5.0 * s, by + 9.0 * s, bw - 10.0 * s, 13.0 * s, 0.12, 0.14, 0.18, 0.95, 5.0 * s)
    vise.ui.draw_rect(bx + 5.0 * s, by + 25.0 * s, bw - 10.0 * s, 22.0 * s, 0.17, 0.19, 0.24, 0.95, 5.0 * s)
    vise.ui.draw_rect(bx + 6.0 * s, by + 51.0 * s, bw - 12.0 * s, 11.0 * s, 0.12, 0.14, 0.18, 0.95, 4.0 * s)
    -- Light bar: blue while the car is driving itself.
    local lr, lg, lb = 0.55, 0.58, 0.64
    if engaged then
        lr, lg, lb = 0.25, 0.62, 1.0
    end
    vise.ui.draw_rect(bx + 7.0 * s, by + 3.0 * s, bw - 14.0 * s, 3.0 * s, lr, lg, lb, 0.95, 1.5 * s)
end

local function draw_vehicle_box(cx, cy, s, lead_flag)
    local bw, bh = 30.0 * s, 46.0 * s
    local bx, by = cx - bw * 0.5, cy - bh * 0.5
    local r, g, b = 0.86, 0.88, 0.93
    if lead_flag then
        r, g, b = 1.00, 0.72, 0.20
    end
    vise.ui.draw_rect(bx, by, bw, bh, r, g, b, 0.22, 6.0 * s)
    rect_outline(bx, by, bw, bh, r, g, b, 0.85, 6.0 * s, 1.5)
end

-- Steering wheel icon: a ring with three spokes, turned by the steering
-- error so the wheel visibly follows the road.
local function draw_wheel(cx, cy, r, angle, engaged, cr, cg, cb)
    local segments = 18
    local prev_x, prev_y = nil, nil
    for i = 0, segments do
        local a = (i / segments) * math.pi * 2.0
        local px = cx + math.cos(a) * r
        local py = cy + math.sin(a) * r
        if prev_x ~= nil then
            vise.ui.draw_line(prev_x, prev_y, px, py, cr, cg, cb, 0.90, 2.5)
        end
        prev_x, prev_y = px, py
    end
    for i = 0, 2 do
        local a = angle + (i / 3.0) * math.pi * 2.0
        vise.ui.draw_line(cx, cy, cx + math.cos(a) * r * 0.82, cy + math.sin(a) * r * 0.82, cr, cg, cb, 0.90, 2.5)
    end
    vise.ui.draw_rect(cx - r * 0.20, cy - r * 0.20, r * 0.40, r * 0.40, cr, cg, cb, 0.95, r * 0.20)
    if not engaged then
        vise.ui.draw_rect(cx - r * 0.5, cy - 1.0, r, 2.0, 0.30, 0.34, 0.42, 0.9, 1.0)
    end
end

-- Turn arrow for the navigation card: straight up, bend left, bend right.
local function draw_turn_arrow(cx, cy, s, turn, r, g, b)
    local function line(x1, y1, x2, y2)
        vise.ui.draw_line(x1, y1, x2, y2, r, g, b, 0.95, 4.0)
    end
    if turn == "left" then
        line(cx + 8.0 * s, cy + 18.0 * s, cx + 8.0 * s, cy - 4.0 * s)
        line(cx + 8.0 * s, cy - 4.0 * s, cx - 14.0 * s, cy - 4.0 * s)
        line(cx - 14.0 * s, cy - 4.0 * s, cx - 6.0 * s, cy - 11.0 * s)
        line(cx - 14.0 * s, cy - 4.0 * s, cx - 6.0 * s, cy + 3.0 * s)
    elseif turn == "right" then
        line(cx - 8.0 * s, cy + 18.0 * s, cx - 8.0 * s, cy - 4.0 * s)
        line(cx - 8.0 * s, cy - 4.0 * s, cx + 14.0 * s, cy - 4.0 * s)
        line(cx + 14.0 * s, cy - 4.0 * s, cx + 6.0 * s, cy - 11.0 * s)
        line(cx + 14.0 * s, cy - 4.0 * s, cx + 6.0 * s, cy + 3.0 * s)
    else
        line(cx, cy + 18.0 * s, cx, cy - 14.0 * s)
        line(cx, cy - 14.0 * s, cx - 8.0 * s, cy - 5.0 * s)
        line(cx, cy - 14.0 * s, cx + 8.0 * s, cy - 5.0 * s)
    end
end

function Menu.draw_hud()
    local hud = Menu.hud
    if not hud.show or vise.ui == nil then
        return
    end
    local vw, vh = 1920.0, 1080.0
    if vise.ui.viewport_size ~= nil then
        local ok, w, h = pcall(vise.ui.viewport_size)
        if ok and type(w) == "number" and type(h) == "number" and w > 0 and h > 0 then
            vw, vh = w, h
        end
    end
    local s = math.max(0.55, math.min(1.25, vh / 1080.0)) * (hud.scale or 1.0)
    local engaged = hud.engaged == true
    local accent_r, accent_g, accent_b = 0.25, 0.62, 1.0
    if hud.phase == "brake" or hud.phase == "stopping" then
        accent_r, accent_g, accent_b = 1.0, 0.72, 0.20
    elseif hud.phase == "arrived" then
        accent_r, accent_g, accent_b = 0.30, 0.86, 0.52
    end

    -- Main visualisation panel, bottom-left.
    local pw, ph = 356.0 * s, 486.0 * s
    local px = 26.0 * s
    local py = vh - ph - 26.0 * s
    vise.ui.draw_rect(px, py, pw, ph, 0.035, 0.042, 0.058, 0.82, 18.0 * s)
    rect_outline(px, py, pw, ph, 0.20, 0.24, 0.32, 0.55, 18.0 * s, 1.0)
    vise.ui.draw_rect(px + 16.0 * s, py, pw - 32.0 * s, 2.0 * s, accent_r, accent_g, accent_b, 0.85, 1.0)

    -- Header: T mark + wordmark + state pill.
    vise.ui.draw_rect(px + 16.0 * s, py + 13.0 * s, 14.0 * s, 3.0 * s, 0.86, 0.90, 0.97, 0.95, 1.5 * s)
    vise.ui.draw_rect(px + 21.5 * s, py + 16.0 * s, 3.0 * s, 11.0 * s, 0.86, 0.90, 0.97, 0.95, 1.0 * s)
    text_px(px + 36.0 * s, py + 14.0 * s, "TESLA  AUTOPILOT", 12.0 * s, 0.82, 0.86, 0.94, 0.95, 2.0, 0)
    local pill_w, pill_h = 96.0 * s, 24.0 * s
    local pill_x = px + pw - pill_w - 14.0 * s
    local pill_y = py + 10.0 * s
    local pr, pg, pb = 0.20, 0.23, 0.30
    if engaged then
        pr, pg, pb = accent_r * 0.35, accent_g * 0.35 + 0.1, accent_b * 0.35 + 0.1
    end
    vise.ui.draw_rect(pill_x, pill_y, pill_w, pill_h, pr, pg, pb, 0.90, 12.0 * s)
    local label = if engaged then string.upper(hud.status) else "STANDBY"
    text_px(pill_x + pill_w * 0.5, pill_y + 5.0 * s, label, 11.0 * s, 1.0, 1.0, 1.0, 0.96, 2.0, 1)
    -- Steering wheel icon between wordmark and pill, turning with the error.
    draw_wheel(px + 208.0 * s, py + 22.0 * s, 12.0 * s, (hud.steer_error or 0.0) * 2.4, engaged, accent_r, accent_g, accent_b)

    -- Driving scene: top-down road with the ego car at the bottom.
    local cx = px + pw * 0.5
    local scene_top = py + 48.0 * s
    text_px(cx, scene_top - 16.0 * s, "HDG  " .. tostring(hud.compass or "N"), 10.0 * s, 0.62, 0.66, 0.76, 0.92, 1.0, 1)
    local scene_h = 252.0 * s
    local ego_y = scene_top + scene_h - 46.0 * s
    local lane_color_r, lane_color_g, lane_color_b = 0.42, 0.46, 0.55
    if engaged then
        lane_color_r, lane_color_g, lane_color_b = 0.25, 0.62, 1.0
    end
    local inner_half = 50.0 * s
    local outer_half = 108.0 * s
    -- Lane lines (solid inner, dashed outer) run up the scene.
    vise.ui.draw_line(cx - inner_half, scene_top, cx - inner_half * 0.72, scene_top + scene_h, lane_color_r, lane_color_g, lane_color_b, 0.55, 2.0)
    vise.ui.draw_line(cx + inner_half, scene_top, cx + inner_half * 0.72, scene_top + scene_h, lane_color_r, lane_color_g, lane_color_b, 0.55, 2.0)
    for i = 0, 4 do
        local y0 = scene_top + (scene_h * 0.2) * i
        local y1 = y0 + scene_h * 0.09
        local f = (scene_top + scene_h - y0) / scene_h
        vise.ui.draw_line(
            cx - outer_half * (0.62 + 0.38 * f),
            y0,
            cx - outer_half * (0.62 + 0.38 * (f - 0.09)),
            y1,
            lane_color_r, lane_color_g, lane_color_b, 0.25, 1.5
        )
        vise.ui.draw_line(
            cx + outer_half * (0.62 + 0.38 * f),
            y0,
            cx + outer_half * (0.62 + 0.38 * (f - 0.09)),
            y1,
            lane_color_r, lane_color_g, lane_color_b, 0.25, 1.5
        )
    end

    -- Surrounding vehicles, projected from car-relative metres.
    local view_range_m = 46.0
    local follow_m = hud.follow_m or 18.0
    local nearest_lead = nil
    for _, v in ipairs(hud.vehicles or {}) do
        if v.fwd > 0.5 and math.abs(v.right) <= 2.4 then
            if nearest_lead == nil or v.fwd < nearest_lead then
                nearest_lead = v.fwd
            end
        end
    end
    for _, v in ipairs(hud.vehicles or {}) do
        if v.fwd > -10.0 and v.fwd < view_range_m and math.abs(v.right) < 11.0 then
            local f = math.max(0.0, math.min(1.0, (v.fwd + 10.0) / (view_range_m + 10.0)))
            local vy = ego_y - f * (scene_h - 60.0 * s)
            local spread = 26.0 + f * 60.0
            local vx = cx + (v.right / 11.0) * spread * s
            local is_lead = v.fwd > 0.5 and math.abs(v.right) <= 2.4 and nearest_lead ~= nil and v.fwd == nearest_lead
            draw_vehicle_box(vx, vy, s, is_lead)
        end
    end
    if nearest_lead ~= nil and nearest_lead <= follow_m then
        -- Distance bar to the car held ahead.
        local bar_w = pw - 60.0 * s
        local fill = math.max(0.04, math.min(1.0, nearest_lead / follow_m))
        vise.ui.draw_rect(px + 30.0 * s, py + ph - 128.0 * s, bar_w, 4.0 * s, 0.20, 0.22, 0.28, 0.9, 2.0 * s)
        vise.ui.draw_rect(px + 30.0 * s, py + ph - 128.0 * s, bar_w * fill, 4.0 * s, 1.0, 0.72, 0.20, 0.95, 2.0 * s)
    end

    draw_ego_car(cx, ego_y, s, engaged)

    -- Speed cluster.
    local use_mph = hud.mph == true
    local speed = hud.speed_kmh or 0.0
    local shown = speed
    local unit = "KM/H"
    if use_mph then
        shown = speed * 0.621371
        unit = "MPH"
    end
    local speed_y = py + ph - 118.0 * s
    text_px(px + 22.0 * s, speed_y, string.format("%.0f", shown), 54.0 * s, 0.98, 0.99, 1.0, 1.0, 2.0, 0)
    text_px(px + 22.0 * s + 78.0 * s, speed_y + 34.0 * s, unit, 11.0 * s, 0.66, 0.70, 0.80, 0.95, 1.0, 0)
    text_px(px + 22.0 * s + 6.0 * s, speed_y + 62.0 * s, "GEAR  " .. tostring(hud.gear or "D"), 12.0 * s, 0.72, 0.76, 0.86, 0.95, 1.0, 0)

    -- Cruise set speed + autosteer bar on the right side of the cluster.
    local rcx = px + pw - 24.0 * s
    text_px(rcx, speed_y + 4.0 * s, "CRUISE", 10.0 * s, 0.62, 0.66, 0.76, 0.95, 1.0, 2)
    local cruise_shown = if use_mph then (hud.cruise_kmh or 0.0) * 0.621371 else (hud.cruise_kmh or 0.0)
    text_px(rcx, speed_y + 18.0 * s, string.format("%.0f", cruise_shown), 26.0 * s, 0.30, 0.78, 1.0, 0.98, 2.0, 2)
    text_px(rcx, speed_y + 52.0 * s, "AUTOSTEER", 10.0 * s, 0.62, 0.66, 0.76, 0.95, 1.0, 2)
    local steer_amt = math.min(1.0, math.abs(hud.steer_error or 0.0) / 0.9)
    local sw, sh = 70.0 * s, 5.0 * s
    local sx = rcx - sw
    local sy = speed_y + 68.0 * s
    vise.ui.draw_rect(sx, sy, sw, sh, 0.18, 0.20, 0.26, 0.9, 2.0 * s)
    if engaged and steer_amt > 0.01 then
        local dir_left = (hud.steer_error or 0.0) < 0.0
        local fillw = sw * steer_amt
        local fillx = if dir_left then sx else sx + sw - fillw
        vise.ui.draw_rect(fillx, sy, fillw, sh, accent_r, accent_g, accent_b, 0.95, 2.0 * s)
    end
    if hud.lead_gap ~= nil then
        text_px(rcx, sy + 10.0 * s, string.format("TACC  %.0f m", hud.lead_gap), 10.0 * s, 1.0, 0.72, 0.20, 0.95, 1.0, 2)
    end

    -- Destination row.
    local row_y = py + ph - 44.0 * s
    if hud.dest_dist ~= nil then
        text_px(px + 22.0 * s, row_y, string.format("DESTINATION  %.0f m", hud.dest_dist), 12.0 * s, 0.30, 0.86, 0.62, 0.98, 2.0, 0)
        local eta = hud.eta_s or 0.0
        text_px(px + pw - 22.0 * s, row_y, string.format("ETA %02d:%02d", math.floor(eta / 60.0), math.floor(eta % 60.0)), 12.0 * s, 0.72, 0.86, 0.98, 0.95, 1.0, 2)
    else
        local hint = if engaged then "Alt+P disengage  ·  Alt+L waypoint" else "Alt+P engage  ·  set a map waypoint"
        text_px(px + 22.0 * s, row_y, hint, 11.0 * s, 0.62, 0.66, 0.76, 0.9, 1.0, 0)
    end
    local foot_y = py + ph - 24.0 * s
    local foot_mode = string.upper(tostring(hud.road_mode or "idle"))
    local foot
    if engaged then
        local top = hud.trip_top_kmh or 0.0
        if use_mph then
            top = top * 0.621371
        end
        foot = string.format(
            "TRIP %.2f km  ·  MAX %.0f  ·  %s  ·  %s",
            (hud.trip_m or 0.0) / 1000.0,
            top,
            tostring(hud.profile or "STANDARD"),
            foot_mode
        )
    else
        foot = string.format("ALT+P ENGAGE  ·  ALT+B PROFILE  ·  ROAD %s", foot_mode)
    end
    text_px(px + 22.0 * s, foot_y, foot, 10.0 * s, 0.48, 0.52, 0.60, 0.9, 0.0, 0)

    -- Top-right navigation card (turn arrow, distance, ETA).
    if hud.dest_dist ~= nil then
        local nw, nh = 236.0 * s, 140.0 * s
        local nx = vw - nw - 26.0 * s
        local ny = 26.0 * s
        vise.ui.draw_rect(nx, ny, nw, nh, 0.035, 0.042, 0.058, 0.82, 18.0 * s)
        rect_outline(nx, ny, nw, nh, 0.20, 0.24, 0.32, 0.55, 18.0 * s, 1.0)
        draw_turn_arrow(nx + 52.0 * s, ny + 62.0 * s, s, hud.turn or "straight", accent_r, accent_g, accent_b)
        text_px(nx + 100.0 * s, ny + 28.0 * s, "DESTINATION", 10.0 * s, 0.62, 0.66, 0.76, 0.95, 1.0, 0)
        text_px(nx + 100.0 * s, ny + 44.0 * s, string.format("%.0f m", hud.dest_dist or 0.0), 26.0 * s, 0.30, 0.86, 0.62, 0.98, 2.0, 0)
        local eta2 = hud.eta_s or 0.0
        text_px(nx + 100.0 * s, ny + 78.0 * s, string.format("ETA %02d:%02d", math.floor(eta2 / 60.0), math.floor(eta2 % 60.0)), 12.0 * s, 0.72, 0.86, 0.98, 0.95, 1.0, 0)
        text_px(nx + 18.0 * s, ny + 114.0 * s, string.format("ROAD %s  ·  HDG %s", string.upper(hud.road_mode or "free"), tostring(hud.compass or "N")), 10.0 * s, 0.62, 0.66, 0.76, 0.9, 0.0, 0)
    end

    -- Top-centre engagement banner.
    local bw, bh = 268.0 * s, 40.0 * s
    local bx = vw * 0.5 - bw * 0.5
    local by = 22.0 * s
    local br, bg, bb = 0.16, 0.18, 0.23
    if engaged then
        br, bg, bb = 0.10, 0.34, 0.72
    end
    local banner = if engaged then ("AUTOPILOT  ·  " .. string.upper(hud.status)) else "AUTOPILOT READY  ·  ALT+P"
    local banner_a = 0.97
    if engaged and hud.nag then
        banner = "AUTOPILOT  ·  KEEP HANDS READY"
        br, bg, bb = 0.42, 0.30, 0.08
        banner_a = 0.55 + 0.45 * math.abs(math.sin((hud.engaged_s or 0.0) * 3.14159 * 1.5))
    end
    vise.ui.draw_rect(bx, by, bw, bh, br, bg, bb, 0.92, 20.0 * s)
    rect_outline(bx, by, bw, bh, accent_r, accent_g, accent_b, 0.65, 20.0 * s, 1.5)
    text_px(bx + bw * 0.5, by + 12.0 * s, banner, 13.0 * s, 0.96, 0.98, 1.0, banner_a, 2.0, 1)
end

if vise.ui ~= nil and vise.ui.on_hud ~= nil then
    vise.ui.on_hud(function()
        pcall(Menu.draw_hud)
    end)
end

return Menu
