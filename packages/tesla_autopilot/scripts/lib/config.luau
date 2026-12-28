-- Tesla Autopilot settings: defaults live here, changes persist through
-- vise.storage under flat dotted keys so a single value can be restored
-- without a schema. The tick loop reads values through Config.get.

local Config = {}

local Plan = require("@/plan")

local DEFAULTS = {
    ["cruise.kmh"] = 60.0,
    ["follow.distance"] = 18.0,
    ["lane.offset"] = 1.70,
    ["steer.lookahead"] = 0.90,
    ["traffic.aware"] = true,
    ["nav.waypoint"] = true,
    ["arrive.radius"] = 10.0,
    ["hud.show"] = true,
    ["hud.mph"] = false,
    ["hud.scale"] = 1.00,
    ["drive.profile"] = 2.0, -- 1 chill, 2 standard, 3 sport
}

local values = {}

Config.DEFAULTS = DEFAULTS

-- Speed steps the cruise hotkeys walk through when holding the sticky step.
Config.CRUISE_MIN_KMH = 20.0
Config.CRUISE_MAX_KMH = 180.0
Config.CRUISE_STEP_KMH = 5.0

-- A stored value only wins when its type fits the default: a mangled
-- storage entry falls back instead of pushing a string into a slider.
local function coerce(key, value)
    local def = DEFAULTS[key]
    if type(def) == "boolean" then
        if type(value) == "boolean" then
            return value
        end
        return def
    end
    if type(def) == "number" then
        if type(value) == "number" and value == value and value ~= math.huge and value ~= -math.huge then
            return value
        end
        return def
    end
    return def
end

function Config.load()
    for key, def in pairs(DEFAULTS) do
        values[key] = coerce(key, vise.storage.get(key))
        if values[key] == nil then
            values[key] = def
        end
    end
    values["cruise.kmh"] = Config.clamp_cruise(values["cruise.kmh"])
    values["follow.distance"] = math.max(6.0, math.min(40.0, values["follow.distance"]))
    values["lane.offset"] = math.max(0.0, math.min(3.0, values["lane.offset"]))
    values["steer.lookahead"] = math.max(0.30, math.min(2.00, values["steer.lookahead"]))
    values["arrive.radius"] = math.max(5.0, math.min(25.0, values["arrive.radius"]))
    values["hud.scale"] = math.max(0.60, math.min(1.60, values["hud.scale"]))
end

function Config.clamp_cruise(kmh)
    if type(kmh) ~= "number" or kmh ~= kmh then
        return 60.0
    end
    if kmh < Config.CRUISE_MIN_KMH then
        return Config.CRUISE_MIN_KMH
    end
    if kmh > Config.CRUISE_MAX_KMH then
        return Config.CRUISE_MAX_KMH
    end
    return kmh
end

function Config.get(key)
    local v = values[key]
    if v == nil then
        return DEFAULTS[key]
    end
    return v
end

function Config.set(key, value)
    if DEFAULTS[key] == nil then
        return false
    end
    local v = coerce(key, value)
    if key == "cruise.kmh" then
        v = Config.clamp_cruise(v)
    end
    values[key] = v
    vise.storage.set(key, v)
    return true
end

function Config.toggle(key)
    Config.set(key, not Config.get(key))
    return Config.get(key)
end

-- Cruise speed in metres per second (the game's driving task takes m/s).
function Config.cruise_mps()
    return Config.get("cruise.kmh") / 3.6
end

function Config.step_cruise(delta_kmh)
    local next_kmh = Config.clamp_cruise(Config.get("cruise.kmh") + delta_kmh)
    Config.set("cruise.kmh", next_kmh)
    return next_kmh
end

-- The active drive profile table ({ id, label, corner, follow }).
function Config.profile()
    local prof = Plan.profile(Config.get("drive.profile"))
    return prof
end

-- Set or cycle the drive profile: Config.set_profile(n) or no arg to cycle.
function Config.set_profile(index)
    local _, idx = Plan.profile(index)
    if index == nil then
        local _, cur = Plan.profile(Config.get("drive.profile"))
        idx = (cur % #Plan.PROFILES) + 1
    end
    Config.set("drive.profile", idx)
    return Config.profile()
end

return Config
