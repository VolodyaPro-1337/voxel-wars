-- Voxel Wars / v21: persistent friend list, purple friend ESP, degree compass.
-- Performance counters stay in memory; no automatic diagnostic disk writes.
-- Manual launch. Insert toggles the menu. X unloads.
local bootstrapEnvironment = type(getgenv) == "function" and getgenv() or getfenv(0)
for _, key in ipairs({"PVoxelWarsCombat", "PVoxelWarsResearch"}) do
    local old = bootstrapEnvironment[key]
    if type(old) == "table" and type(old.unload) == "function" then pcall(old.unload) end
end

local function bootstrapMain()
-- Voxel Wars / Predictive v21. One standalone file.
-- Visible camera aim: closest to crosshair first; world distance breaks visual ties.
-- Players and Humanoid bots; marked non-Humanoid bot rigs with Head + root.
-- Neutral targets are excluded from both ESP and aim, even with team check off.
-- No game module execution: attributes, local profiles, and exported family defaults.
-- Does not intercept shots or weapon input. Insert opens the initially hidden menu.
-- Settings: voxel_wars_settings.json in the executor workspace; Insert toggles GUI.
-- Insert: show/hide GUI. X: unload. No downloads or automatic re-execution.

local Core=(function()
local Core = {}
function Core.newCameraCompensator()
    local pending, baseCamera, baseFrame
    local controller = {}
    function controller:before(camera)
        if pending then
            if pending.camera == camera then camera.CFrame = camera.CFrame * pending.delta end
            pending = nil
        end
    end
    function controller:capture(camera)
        baseCamera, baseFrame = camera, camera.CFrame
    end
    function controller:finish(camera, enabled)
        if enabled and baseCamera == camera and baseFrame then
            local delta = baseFrame:ToObjectSpace(camera.CFrame)
            camera.CFrame = baseFrame
            pending = {camera = camera, delta = delta}
        end
    end
    function controller:frame(camera)
        return baseCamera == camera and baseFrame or camera.CFrame
    end
    function controller:release()
        if pending then
            local item = pending
            pending = nil
            pcall(function() item.camera.CFrame = item.camera.CFrame * item.delta end)
        end
        baseCamera, baseFrame = nil, nil
    end
    return controller
end


return Core

end)()

local AimCore=(function()
local AimCore = {}

function AimCore.normalizeHex(value)
    if type(value) ~= "string" then return nil end
    value = string.upper(value:gsub("^#", ""))
    return string.match(value, "^%x%x%x%x%x%x$") and value or nil
end

function AimCore.hexChannels(value)
    value = AimCore.normalizeHex(value) or "FFFFFF"
    return tonumber(value:sub(1, 2), 16), tonumber(value:sub(3, 4), 16), tonumber(value:sub(5, 6), 16)
end

function AimCore.neutralFlag(value)
    if value == true or value == 1 then return true end
    if value == false or value == 0 then return false end
    if type(value) == "string" then
        value = string.lower(value)
        if value == "1" or value == "true" then return true end
        if value == "0" or value == "false" then return false end
    end
    return nil
end

function AimCore.opponent(mine, theirs, teamCheck)
    if theirs.neutral == true then return false end
    if not teamCheck or mine.neutral == true then return true end
    for _, key in ipairs({"id", "faction", "name", "color"}) do
        if mine[key] ~= nil and theirs[key] ~= nil then
            return tostring(mine[key]) ~= tostring(theirs[key])
        end
    end
    -- Unknown team metadata must not silently exclude otherwise eligible rigs.
    return true
end

-- Only a sufficiently better candidate replaces a still-visible current target.
function AimCore.choose(current, candidates, valid, score, radius, switchMargin)
    local best, bestScore = nil, radius
    local currentScore
    if current and valid(current) then
        local distance = score(current)
        if distance and distance < bestScore then best, bestScore, currentScore = current, distance, distance end
    end
    for _, candidate in ipairs(candidates) do
        if valid(candidate) then
            local distance = score(candidate)
            if distance and distance < bestScore then best, bestScore = candidate, distance end
        end
    end
    if currentScore and best ~= current then
        local tolerance = math.min(2, currentScore * (switchMargin or 0))
        if currentScore - bestScore <= tolerance then return current end
    end
    return best
end

function AimCore.edgeArrow(x, y, depth, width, height, inset)
    local halfX, halfY = width * 0.5, height * 0.5
    if halfX <= inset or halfY <= inset then return nil end
    local dx, dy = x - halfX, y - halfY
    if depth <= 0 then dx, dy = -dx, -dy end
    if math.abs(dx) + math.abs(dy) < 0.001 then dx, dy = 0, 1 end
    local scale = math.min((halfX - inset) / math.max(math.abs(dx), 1e-8),
        (halfY - inset) / math.max(math.abs(dy), 1e-8))
    return halfX + dx * scale, halfY + dy * scale, math.deg(math.atan2(dy, dx)) + 90
end

function AimCore.packEdge(entries, minimum, maximum, gap)
    if #entries == 0 then return end
    table.sort(entries, function(a, b)
        if a.desired == b.desired then return a.order < b.order end
        return a.desired < b.desired
    end)
    gap = math.min(gap, math.max(0, maximum - minimum) / math.max(1, #entries - 1))
    for index, entry in ipairs(entries) do
        entry.position = math.max(minimum, math.min(maximum, entry.desired))
        if index > 1 then entry.position = math.max(entry.position, entries[index - 1].position + gap) end
    end
    entries[#entries].position = math.min(maximum, entries[#entries].position)
    for index = #entries - 1, 1, -1 do
        entries[index].position = math.min(entries[index].position, entries[index + 1].position - gap)
    end
end

function AimCore.motionOffset(velocity, time, motion)
    if not motion then return velocity * time end
    local x, y, z = velocity.X * time, velocity.Y * time, velocity.Z * time
    local horizontalSpeed = math.sqrt(velocity.X * velocity.X + velocity.Z * velocity.Z)
    if motion.braking and horizontalSpeed > 0.1 then
        local acceleration = motion.acceleration
        local rate = (velocity.X * acceleration.X + velocity.Z * acceleration.Z) / horizontalSpeed
        if rate < -0.1 then
            local stop = math.min(time, horizontalSpeed / -rate)
            local distance = math.max(0, horizontalSpeed * stop + 0.5 * rate * stop * stop)
            x, z = velocity.X / horizontalSpeed * distance, velocity.Z / horizontalSpeed * distance
        end
    end
    if motion.airborne then
        y = velocity.Y * time - 0.5 * motion.gravity * time * time
        if motion.floorOffset then y = math.max(y, motion.floorOffset) end
    end
    return Vector3.new(x, y, z)
end

function AimCore.targetScore(worldDistance, screenDistance, fov)
    if screenDistance > fov or fov <= 0 then return nil end
    -- World distance contributes less than 0.001 px, so it cannot pull to a nearer rig.
    local distance = math.max(0, worldDistance)
    return screenDistance + distance / (distance + 1) * 0.001
end

function AimCore.finite(value)
    return type(value) == "number" and value == value and math.abs(value) < math.huge
end

function AimCore.normalName(value)
    return type(value) == "string" and string.lower(value):gsub("[^%w]", "") or ""
end

function AimCore.equipmentType(value)
    local name = AimCore.normalName(value)
    local groups = {
        {"LAUNCHER", {"javelin", "bazooka", "rocket", "launcher"}},
        {"SUPPORT", {"airstrike", "airsupport", "artillery", "mortar", "designator", "binocular", "repair", "medkit"}},
        {"EXPLOSIVE", {"grenade", "molotov", "claymore", "landmine", "pipebomb", "smoke", "explosive", "c4charge"}},
        {"MELEE", {"knife", "hammer", "shovel", "melee"}},
        {"FLAME", {"flamethrower", "flameclient"}},
    }
    if name == "c4" then return "EXPLOSIVE" end
    for _, group in ipairs(groups) do
        for _, token in ipairs(group[2]) do if string.find(name, token, 1, true) then return group[1] end end
    end
    for _, token in ipairs({"джавелин", "Джавелин", "ДЖАВЕЛИН", "базука", "Базука", "БАЗУКА", "авиаудар", "Авиаудар", "АВИАУДАР"}) do
        if type(value) == "string" and string.find(value, token, 1, true) then return "EQUIPMENT" end
    end
    return nil
end

function AimCore.displaySet(candidates, current, limit, distance, maxDistance)
    local ranked, currentEligible = {}, false
    for index, record in ipairs(candidates) do
        local value = distance(record)
        if AimCore.finite(value) and value <= maxDistance then
            table.insert(ranked, {record = record, distance = value, order = record.order or index})
            if record == current then currentEligible = true end
        end
    end
    table.sort(ranked, function(a, b)
        if a.distance == b.distance then return a.order < b.order end
        return a.distance < b.distance
    end)
    local count = limit and math.min(#ranked, math.max(1, math.floor(limit))) or #ranked
    local selected = {}
    for index = 1, count do selected[ranked[index].record] = true end
    -- The active target occupies one slot; the remaining slots go to the nearest rigs.
    if currentEligible and count > 0 and not selected[current] then
        selected[ranked[count].record], selected[current] = nil, true
    end
    return selected, count
end

-- Solve |offset + velocity*t| = speed*t, taking the first future intercept.
function AimCore.interceptTime(offset, velocity, speed, limit)
    if not AimCore.finite(speed) or speed <= 0 then return 0 end -- Hitscan.
    local c = offset:Dot(offset)
    if c < 1e-8 then return 0 end
    local a, b = velocity:Dot(velocity) - speed * speed, 2 * offset:Dot(velocity)
    local time
    if math.abs(a) < 1e-8 * speed * speed then
        if b < -1e-8 then time = -c / b end
    else
        local discriminant = b * b - 4 * a * c
        if discriminant >= 0 then
            local root = math.sqrt(discriminant)
            local q = -0.5 * (b + (b >= 0 and root or -root))
            local first = q / a
            local second = math.abs(q) > 1e-8 and c / q or -1
            if first > 0 then time = first end
            if second > 0 and (not time or second < time) then time = second end
        end
    end
    -- Unreachable targets still get a bounded distance/speed estimate.
    return math.min(time or math.sqrt(c) / speed, limit)
end

function AimCore.predict(origin, point, velocity, speed, latency, limit)
    local delay = math.max(0, math.min(latency, limit))
    local offset = point - origin + velocity * delay
    local flight = AimCore.interceptTime(offset, velocity, speed, limit - delay)
    return point + velocity * (delay + flight), delay + flight
end

function AimCore.response(errorPixels, fov, base, acquiring, adaptive)
    if not adaptive then return base end
    local fraction = math.min(1, math.max(0, errorPixels) / math.max(1, fov))
    return base * (0.65 + 1.35 * fraction * fraction + (acquiring and 0.45 or 0))
end

-- Formulas recovered from ReplicatedStorage.Voxel.Ballistics in the local dump.
function AimCore.flightTime(distance, profile)
    if profile.speed <= 0 then return 0 end
    if profile.mode ~= "CURVE" or profile.drag < 1e-8 then return distance / profile.speed end
    local exponent = profile.drag * math.max(0, distance)
    if exponent > 30 then return math.huge end
    return (math.exp(exponent) - 1) / (profile.drag * profile.speed)
end

function AimCore.fall(time, profile)
    local k = profile.drag * profile.speed
    local x = k * time
    -- Series expansion avoids cancellation near zero drag/time.
    if math.abs(x) < 0.001 then
        return profile.gravity * time * time * (0.5 - x / 6 + x * x / 8)
    end
    return profile.gravity * (time * time / 4 + (x - math.log(1 + x)) / (2 * k * k))
end

function AimCore.travelled(time, profile)
    if profile.mode ~= "CURVE" or profile.drag < 1e-8 then return profile.speed * time end
    return math.log(1 + profile.drag * profile.speed * time) / profile.drag
end

function AimCore.holdover(distance, profile)
    if profile.mode == "RIFLE" then
        return math.max(0, profile.gravity * distance * (distance - profile.zero) / (2 * profile.speed * profile.speed))
    end
    if profile.mode ~= "CURVE" or profile.speed <= 0 then return 0 end
    local fall = AimCore.fall(AimCore.flightTime(distance, profile), profile)
    if profile.zero > 0 then
        fall = fall - distance * AimCore.fall(AimCore.flightTime(profile.zero, profile), profile) / profile.zero
    end
    return fall
end

function AimCore.ballisticPredict(origin, point, velocity, profile, latency, limit, compensateDrop, motion)
    if profile.mode == "CURVE" and profile.speed > 0 then
        local up = Vector3.new(0, 1, 0)
        local function sample(time)
            local lead = math.min(limit, math.max(0, latency) + time)
            local offset = point - origin + AimCore.motionOffset(velocity, lead, motion)
            if compensateDrop then offset = offset + up * AimCore.fall(time, profile) end
            return offset.Magnitude - AimCore.travelled(time, profile), offset, lead
        end
        local low, high = 0, math.min(3, math.max(0.05, AimCore.flightTime((point - origin).Magnitude, profile) * 1.2))
        while sample(high) > 0 and high < 3 do high = math.min(3, high * 1.5) end
        if sample(high) > 0 then return point, 0, false end
        for _ = 1, 25 do
            local middle = (low + high) * 0.5
            if sample(middle) > 0 then low = middle else high = middle end
        end
        local _, launch, lead = sample((low + high) * 0.5)
        if launch.Magnitude < 0.001 then return point, 0, false end
        local direction = launch / launch.Magnitude
        if compensateDrop and profile.zero > 0 then
            -- Invert the game's zeroed() launch direction, including steep shots.
            local height = AimCore.fall(AimCore.flightTime(profile.zero, profile), profile) / profile.zero
            local discriminant = 1 - height * height * (1 - direction.Y * direction.Y)
            if not AimCore.finite(discriminant) or discriminant < 0 then return point, 0, false end
            direction = direction * (height * direction.Y + math.sqrt(discriminant)) - up * height
        end
        return origin + direction * (point - origin + AimCore.motionOffset(velocity, lead, motion)).Magnitude, lead, true
    end
    local time = AimCore.flightTime((point - origin).Magnitude, profile)
    if not AimCore.finite(time) or time > 3 then return point, 0, false end
    local predicted, lead = point, 0
    for _ = 1, 8 do
        lead = math.min(limit, math.max(0, latency) + time)
        predicted = point + AimCore.motionOffset(velocity, lead, motion)
        local distance = (predicted - origin).Magnitude
        local updated = AimCore.flightTime(distance, profile)
        if not AimCore.finite(updated) or updated > 3 then return point, 0, false end
        if math.abs(updated - time) < 0.00005 then time = updated; break end
        time = updated
    end
    lead = math.min(limit, math.max(0, latency) + time)
    predicted = point + AimCore.motionOffset(velocity, lead, motion)
    if compensateDrop and profile.speed > 0 then
        local drop = AimCore.holdover((predicted - origin).Magnitude, profile)
        if not AimCore.finite(drop) or math.abs(drop) > 300 then return point, 0, false end
        predicted = predicted + Vector3.new(0, drop, 0)
    end
    return predicted, lead, true
end

return AimCore

end)()

local Overlay = {}
function Overlay.cleanFriendIds(value)
    local result, count = {}, 0
    if type(value) ~= "table" then return result end
    for key, selected in pairs(value) do
        local id = tostring(key)
        if selected == true and id:match("^%d+$") and tonumber(id) and tonumber(id) > 0 and count < 128 then
            result[id], count = true, count + 1
        end
    end
    return result
end
function Overlay.cleanFriendNames(value)
    local result, count = {}, 0
    if type(value) ~= "table" then return result end
    for key, name in pairs(value) do
        local id = tostring(key)
        if id:match("^%d+$") and type(name) == "string" and #name <= 128 and count < 128 then
            result[id], count = name, count + 1
        end
    end
    return result
end
function Overlay.bearing(x, z, fallback)
    if x * x + z * z < 1e-8 then return fallback or 0 end
    return math.deg(math.atan2(x, -z)) % 360
end
function Overlay.compassX(bearing, heading, span)
    local delta = (bearing - heading + 180) % 360 - 180
    if math.abs(delta) > span * 0.5 then return nil end
    return 0.5 + delta / span
end
local Players = game:GetService("Players")
local RunService = game:GetService("RunService")
local Input = game:GetService("UserInputService")
local Workspace = game:GetService("Workspace")
local HttpService = game:GetService("HttpService")
assert(game.GameId == 10773416193, "Run this script inside Voxel Wars")
local player = assert(Players.LocalPlayer, "Run this on the Roblox client")
local playerGui = player:WaitForChild("PlayerGui")
local environment = type(getgenv) == "function" and getgenv() or getfenv(0)

-- Retire a previous instance before creating any new bindings.
local previousRuntime = environment.PVoxelWarsRuntime
if type(previousRuntime) == "table" and type(previousRuntime.unload) == "function" then
    pcall(previousRuntime.unload)
end
local oldProbe = environment.PVoxelEntryProbe
if type(oldProbe) == "table" and type(oldProbe.stop) == "function" then pcall(oldProbe.stop) end
environment.PVoxelEntryProbe = nil
local oldGui = playerGui:FindFirstChild("PVoxelWars")
if oldGui then oldGui:Destroy() end

local config = {
    esp = true, aim = true, bots = true, noRecoil = true,
    vehicleESP = false, vehicleNames = true, vehicleDistance = 5000,
    vehicleMaxTargets = 12, vehicleFill = 0.1, vehicleColor = "FFB65C",
    vehicleTanks = true, vehicleCars = true, vehicleAir = true, vehicleBoats = true,
    vehicleTeamColors = true, vehicleAllyColor = "50E196", vehicleEnemyColor = "F55F64",
    vehicleAdaptive = true, vehicleNearDistance = 900,
    friendsEnabled = true, friendIds = {}, friendNames = {}, colorFriend = "B96DFF", friendFill = 0.5,
    compass = true, compassEnemies = true, compassFriends = true, compassSpan = 180, compassMaxDots = 24,
    compassWidth = 520, compassTop = 18, compassOpacity = 0.82,
    teamCheck = true, fov = 180, aimSpeed = 35,
    prediction = true, bulletSpeed = -1, aimPart = "SMART",
    autoLatency = true, latency = 0, maxPrediction = 0.45,
    velocityResponse = 22, maxVelocity = 220,
    maxDistance = 2500,
    adaptive = true, ballistics = true, espDetails = true, aimBind = "MouseButton2",
    espNames = false, espHealth = false,
    manualOverride = true, offscreenArrows = true, smartMotion = true, targetStability = true,
    manualPixels = 90, manualWindow = 0.07, switchMargin = 0.12,
    drawFov = true, markTarget = true,
    highlightLock = true, drawLeadLine = true, espLimit = true, espMaxTargets = 15,
    uiScale = 1.45,
    aimMode = "AUTO", firearmsOnly = true,
    arrowSpacing = true, espFill = 0.14,
    distanceFade = true,
    compactHUD = true, hudAnchor = "LEFT", visualPreset = "NEON",
    colorVisible = "50E196", colorHidden = "F55F64", colorTarget = "767EFF", colorAccent = "4E51FA",
}
local settingsPath = "voxel_wars_settings.json"
local settingsMessage, pendingSave = "Settings: defaults", false
local settingsGeneration = {}
environment.PVoxelSettingsGeneration = settingsGeneration
local numberLimits = {
    fov = {30, 600}, aimSpeed = {5, 100}, bulletSpeed = {-1, 12000}, latency = {0, 0.3},
    maxPrediction = {0.05, 2}, velocityResponse = {5, 60}, maxVelocity = {30, 1000},
    maxDistance = {50, 10000},
    manualPixels = {30, 400}, manualWindow = {0.03, 0.15}, switchMargin = {0, 0.4},
    espMaxTargets = {1, 30},
    uiScale = {0.8, 1.8},
    espFill = {0, 0.5}, friendFill = {0.2, 0.8},
    compassSpan = {90, 360}, compassMaxDots = {4, 40},
    compassWidth = {320, 840}, compassTop = {8, 120}, compassOpacity = {0.25, 1},
    vehicleDistance = {50, 10000}, vehicleMaxTargets = {1, 24}, vehicleFill = {0, 0.5}, vehicleNearDistance = {100, 2500},
}
local enumSettings = {
    aimPart = {SMART = true, HEAD = true, CHEST = true},
    aimMode = {AUTO = true, GROUND = true, HELI = true, OFF = true},
    hudAnchor = {LEFT = true, RIGHT = true, BOTTOM = true},
    visualPreset = {NEON = true, ICE = true, EMBER = true, MONO = true, CUSTOM = true},
}
local colorSettings = {colorVisible = true, colorHidden = true, colorTarget = true, colorAccent = true, colorFriend = true, vehicleColor = true, vehicleAllyColor = true, vehicleEnemyColor = true}
local function validBind(name)
    if name == "MouseButton1" or name == "MouseButton2" or name == "MouseButton3" then return true end
    if type(name) ~= "string" or name == "Unknown" or name == "Insert" or name == "X" or name == "Escape" or name == "Delete" then return false end
    local ok, key = pcall(function() return Enum.KeyCode[name] end)
    return ok and key ~= nil
end
local function applySettings(saved)
    if type(saved) ~= "table" then return false end
    for key, default in pairs(config) do
        local value = saved[key]
        if key == "friendIds" then config.friendIds = Overlay.cleanFriendIds(value)
        elseif key == "friendNames" then config.friendNames = Overlay.cleanFriendNames(value)
        elseif type(default) == "boolean" and type(value) == "boolean" then config[key] = value
        elseif numberLimits[key] and AimCore.finite(value) then
            local limits = numberLimits[key]
            config[key] = math.max(limits[1], math.min(limits[2], value))
        elseif enumSettings[key] and type(value) == "string" and enumSettings[key][value] then config[key] = value
        elseif colorSettings[key] and AimCore.normalizeHex(value) then config[key] = AimCore.normalizeHex(value)
        elseif key == "aimBind" and validBind(value) then config[key] = value end
    end
    if config.bulletSpeed < 0 then config.bulletSpeed = -1 end
    return true
end
local function loadSettings()
    if type(readfile) == "function" then
        local ok, data = pcall(function() return HttpService:JSONDecode(readfile(settingsPath)) end)
        if ok and type(data) == "table" and (data.version == 1 or data.version == 2) and applySettings(data.config) then
            settingsMessage = "Settings: loaded from file"; return
        end
    end
    if applySettings(environment.PVoxelWarsSettings) then settingsMessage = "Settings: loaded from memory" end
end
local function saveSettings()
    local snapshot = {}
    for key, value in pairs(config) do snapshot[key] = value end
    environment.PVoxelWarsSettings = snapshot
    if type(writefile) ~= "function" then settingsMessage = "Settings: memory only (file API unavailable)"; return end
    local ok, err = pcall(function() writefile(settingsPath, HttpService:JSONEncode({version = 2, config = snapshot})) end)
    settingsMessage = ok and "Settings: saved" or ("Settings: file save failed: " .. tostring(err))
    if not ok then environment.PVoxelWarsLastError = tostring(err) end
end
local pendingSaveCancelled = false
local function scheduleSave()
    if pendingSave then return end
    pendingSave = true
    task.delay(0.3, function()
        pendingSave = false
        if not pendingSaveCancelled and environment.PVoxelSettingsGeneration == settingsGeneration then saveSettings() end
    end)
end
loadSettings()
local state = {alive = true, lock = nil, focused = true, targetName = "-", lockStatus = "Hold RMB",
    humans = 0, bots = 0, networkDelay = 0, leadTime = 0, speed = 1800}
local registry, connections, highlights, billboards, arrows = {}, {}, {}, {}, {}
local bodyPartsCache = {}
local playerConnections = {}
local compensator = Core.newCameraCompensator()
local renderName = "PVoxelWars21_" .. tostring({})
local runtime = {config = config, state = state, version = 21}
runtime.saveSettings = saveSettings
environment.PVoxelWarsRuntime = runtime
local guiDestroying = false
local Friends = {dirty = true}
function Friends.is(record)
    return config.friendsEnabled and record.owner ~= nil and record.owner ~= player
        and config.friendIds[tostring(record.owner.UserId)] == true
end

local function disconnectAll(bucket)
    if not bucket then return end
    for _, connection in ipairs(bucket) do connection:Disconnect() end
    table.clear(bucket)
end

local function connect(signal, callback)
    local connection = signal:Connect(callback)
    table.insert(connections, connection)
    return connection
end

local gui = Instance.new("ScreenGui")
gui.Name, gui.ResetOnSpawn, gui.IgnoreGuiInset = "PVoxelWars", false, true
gui.DisplayOrder, gui.ZIndexBehavior, gui.Parent = 100, Enum.ZIndexBehavior.Sibling, playerGui
local effects = Instance.new("Folder")
effects.Name, effects.Parent = "PVoxelWarsEffects", Workspace
-- Native Roblox UI. No remote assets, UI libraries, or game module execution.
local UI = (function()
    local UI = {refreshers = {}, pages = {}, tabs = {}, selected = "Aim"}
    local colors = {
        shell = Color3.fromRGB(9, 9, 12), header = Color3.fromRGB(22, 22, 27),
        card = Color3.fromRGB(16, 16, 20), row = Color3.fromRGB(21, 21, 27),
        border = Color3.fromRGB(37, 37, 45), track = Color3.fromRGB(31, 31, 39),
        text = Color3.fromRGB(225, 225, 235), muted = Color3.fromRGB(135, 136, 155),
        accent = Color3.fromRGB(AimCore.hexChannels(config.colorAccent)), knob = Color3.fromRGB(126, 129, 255),
    }
    UI.colors = colors
    local function create(class, parent, properties)
        local item = Instance.new(class)
        for key, value in pairs(properties or {}) do item[key] = value end
        item.Parent = parent
        return item
    end
    local function rounded(item, radius, border)
        create("UICorner", item, {CornerRadius = UDim.new(0, radius or 7)})
        if border then create("UIStroke", item, {Color = colors.border, Thickness = 1, Transparency = 0.15}) end
        return item
    end
    local function frame(parent, name, x, y, width, height, color)
        return create("Frame", parent, {Name = name, Position = UDim2.fromOffset(x, y),
            Size = UDim2.fromOffset(width, height), BackgroundColor3 = color or colors.card, BorderSizePixel = 0})
    end
    local function text(parent, value, x, y, width, height, size, color)
        return create("TextLabel", parent, {Text = value, Position = UDim2.fromOffset(x, y),
            Size = UDim2.fromOffset(width, height), BackgroundTransparency = 1, TextSize = size or 12,
            Font = Enum.Font.Gotham, TextColor3 = color or colors.text, TextXAlignment = Enum.TextXAlignment.Left})
    end
    local function clickable(parent, name, x, y, width, height)
        return create("TextButton", parent, {Name = name, Text = "", Position = UDim2.fromOffset(x, y),
            Size = UDim2.fromOffset(width, height), BackgroundTransparency = 1, BorderSizePixel = 0,
            AutoButtonColor = false, Modal = false})
    end
    UI.panel = rounded(frame(gui, "MenuPanel", 24, 24, 660, 608, colors.shell), 13, true)
    UI.panel.Visible = false
    UI.panel.ZIndex = 20
    UI.scale = create("UIScale", UI.panel, {Scale = 1})
    local header = rounded(frame(UI.panel, "Header", 10, 10, 640, 44, colors.header), 9, true)
    local logo = rounded(frame(header, "Logo", 12, 12, 20, 20, colors.accent), 6)
    UI.logo = logo
    local glyph = text(logo, "V", 0, 0, 20, 20, 12, Color3.new(1, 1, 1))
    glyph.Font, glyph.TextXAlignment = Enum.Font.GothamBold, Enum.TextXAlignment.Center
    UI.title = text(header, "VOXEL WARS", 42, 7, 160, 18, 12)
    UI.title.Font, UI.title.Active = Enum.Font.GothamBold, true
    text(header, "PREDICTIVE  /  v21", 42, 25, 180, 12, 9, colors.muted)
    UI.dragHandle = clickable(header, "DragHandle", 0, 0, 572, 44)
    local liveDot = rounded(frame(header, "LiveDot", 500, 18, 6, 6, Color3.fromRGB(90, 215, 150)), 3)
    text(header, "READY", 514, 12, 62, 20, 9, colors.muted)
    UI.close = rounded(clickable(header, "CloseMenu", 600, 8, 28, 28), 6)
    text(UI.close, "x", 0, 0, 28, 28, 15, colors.muted).TextXAlignment = Enum.TextXAlignment.Center
    local statusBar = rounded(frame(UI.panel, "StatusBar", 12, 510, 636, 34, colors.card), 7, true)
    UI.status = text(statusBar, "Hold MouseButton2 to acquire a target", 12, 0, 612, 34, 10, colors.muted)
    UI.status.TextTruncate = Enum.TextTruncate.AtEnd
    local nav = rounded(frame(UI.panel, "Navigation", 12, 554, 636, 42, colors.header), 8, true)
    UI.footer = text(nav, "Insert  /  Menu", 430, 0, 194, 42, 10, colors.muted)
    UI.footer.TextXAlignment = Enum.TextXAlignment.Right
    for index, name in ipairs({"Aim", "ESP", "Vehicles", "Friends", "Style", "Settings"}) do
        local page = create("ScrollingFrame", UI.panel, {Name = "Page_" .. name,
            Position = UDim2.fromOffset(12, 64), Size = UDim2.fromOffset(636, 434),
            BackgroundTransparency = 1, BorderSizePixel = 0, ScrollBarThickness = 3,
            ScrollBarImageColor3 = colors.accent, ScrollingDirection = Enum.ScrollingDirection.Y,
            CanvasSize = UDim2.fromOffset(0, 434), Visible = name == "Aim", ClipsDescendants = true})
        UI.pages[name] = {frame = page, columns = {0, 0}, sections = {}}
        local tab = rounded(clickable(nav, "Tab_" .. name, 5 + (index - 1) * 70, 5, 66, 32), 6)
        local caption = text(tab, name, 0, 0, 66, 32, 11)
        caption.TextXAlignment, caption.Font = Enum.TextXAlignment.Center, Enum.Font.GothamBold
        UI.tabs[name] = {button = tab, caption = caption}
        connect(tab.Activated, function() UI.selectTab(name) end)
    end
    function UI.closeDropdown()
        for _, connection in ipairs(UI.dropdownConnections or {}) do connection:Disconnect() end
        UI.dropdownConnections = {}
        if UI.dropdown then UI.dropdown:Destroy(); UI.dropdown = nil end
        UI.dropdownOwner = nil
    end
    function UI.stopSlider()
        if UI.slider then UI.slider.section.page.frame.ScrollingEnabled = true end
        UI.slider = nil
    end
    function UI.outsideClick(input)
        if not UI.dropdown then return end
        local kind = input.UserInputType
        if kind ~= Enum.UserInputType.MouseButton1 and kind ~= Enum.UserInputType.Touch then return end
        local point = kind == Enum.UserInputType.Touch and input.Position or Input:GetMouseLocation()
        local function inside(item)
            local position, size = item.AbsolutePosition, item.AbsoluteSize
            return point.X >= position.X and point.X <= position.X + size.X
                and point.Y >= position.Y and point.Y <= position.Y + size.Y
        end
        if not inside(UI.dropdown) and not inside(UI.dropdownOwner) then UI.closeDropdown() end
    end
    function UI.selectTab(name)
        UI.closeDropdown(); UI.stopSlider(); UI.selected = name
        for key, page in pairs(UI.pages) do page.frame.Visible = key == name end
        for key, tab in pairs(UI.tabs) do
            tab.button.BackgroundTransparency = key == name and 0 or 1
            tab.button.BackgroundColor3 = colors.accent
            tab.caption.TextColor3 = key == name and Color3.new(1, 1, 1) or colors.muted
        end
        if UI.refreshFriends then UI.refreshFriends() end
    end
    function UI.refresh()
        if UI.applyPalette then UI.applyPalette() end
        Friends.dirty = true
        if UI.refreshFriends then UI.refreshFriends() end
        for _, refresh in ipairs(UI.refreshers) do refresh() end
        for key, tab in pairs(UI.tabs) do
            tab.button.BackgroundTransparency = key == UI.selected and 0 or 1
            tab.button.BackgroundColor3 = colors.accent
            tab.caption.TextColor3 = key == UI.selected and Color3.new(1, 1, 1) or colors.muted
        end
        UI.footer.Text = "Hold " .. (state.activeBind or config.aimBind) .. "  /  Insert: menu"
    end
    function UI.fit(camera)
        if not camera then return end
        local viewport = camera.ViewportSize
        local scale = math.min(config.uiScale, math.max(0.25, (viewport.X - 24) / 660), math.max(0.25, (viewport.Y - 24) / 608))
        UI.scale.Scale = scale
        if not UI.positioned then
            UI.panel.Position = UDim2.fromOffset(math.max(12, (viewport.X - 660 * scale) * 0.5), math.max(12, (viewport.Y - 608 * scale) * 0.5))
            UI.positioned = true
        else
            local position = UI.panel.Position
            UI.panel.Position = UDim2.fromOffset(math.max(0, math.min(position.X.Offset, viewport.X - 660 * scale)),
                math.max(0, math.min(position.Y.Offset, viewport.Y - 608 * scale)))
        end
    end
    function UI.section(pageName, column, heading, description)
        local page = UI.pages[pageName]
        local card = rounded(frame(page.frame, "Card_" .. heading, column * 324, 0, 308, 40, colors.card), 8, true)
        local title = text(card, heading, 12, 9, 284, 22, 12)
        title.Font = Enum.Font.GothamBold
        local section = {frame = card, page = page, column = column + 1, cursor = 38}
        if description then
            local note = text(card, description, 12, 34, 284, 28, 10, colors.muted)
            note.TextWrapped, note.TextYAlignment = true, Enum.TextYAlignment.Top
            section.cursor = 68
        end
        table.insert(page.sections, section)
        return section
    end
    local function row(section, height, name)
        local item = clickable(section.frame, name, 10, section.cursor, 288, height)
        section.cursor = section.cursor + height
        return item
    end
    function UI.layout()
        for _, page in pairs(UI.pages) do
            page.columns = {0, 0}
            for _, section in ipairs(page.sections) do
                local height = section.cursor + 8
                section.frame.Position = UDim2.fromOffset((section.column - 1) * 324, page.columns[section.column])
                section.frame.Size = UDim2.fromOffset(308, height)
                page.columns[section.column] = page.columns[section.column] + height + 12
            end
            page.frame.CanvasSize = UDim2.fromOffset(0, math.max(434, page.columns[1] - 12, page.columns[2] - 12))
        end
    end
    function UI.toggle(section, caption, key, changed)
        local item = row(section, 31, "Toggle_" .. key)
        text(item, caption, 2, 0, 234, 31, 11, colors.muted)
        local track = rounded(frame(item, "SwitchTrack", 252, 8, 32, 16, colors.track), 8)
        local knob = rounded(frame(track, "SwitchKnob", 3, 3, 10, 10, colors.muted), 5)
        local function refresh()
            track.BackgroundColor3 = config[key] and colors.accent or Color3.fromRGB(7, 7, 10)
            knob.Position = UDim2.fromOffset(config[key] and 19 or 3, 3)
            knob.BackgroundColor3 = config[key] and Color3.fromRGB(218, 218, 255) or Color3.fromRGB(65, 65, 77)
        end
        connect(item.Activated, function() config[key] = not config[key]; refresh(); changed() end)
        table.insert(UI.refreshers, refresh); refresh()
        return item
    end
    function UI.sliderControl(section, caption, key, minimum, maximum, step, format, changed)
        local item = row(section, 53, "Slider_" .. key)
        text(item, caption, 2, 0, 188, 24, 11, colors.muted)
        local value = rounded(text(item, "", 204, 3, 80, 20, 10), 4)
        value.BackgroundTransparency, value.BackgroundColor3 = 0, Color3.fromRGB(8, 8, 11)
        value.TextXAlignment = Enum.TextXAlignment.Center
        local track = rounded(frame(item, "SliderTrack", 3, 34, 278, 4, colors.track), 2)
        local fill = rounded(frame(track, "SliderFill", 0, 0, 1, 4, colors.accent), 2)
        local knob = rounded(frame(track, "SliderKnob", 0, -3, 10, 10, colors.knob), 5)
        knob.AnchorPoint = Vector2.new(0.5, 0)
        local function refresh()
            local fraction = math.max(0, math.min(1, (config[key] - minimum) / (maximum - minimum)))
            fill.Size, knob.Position = UDim2.new(fraction, 0, 0, 4), UDim2.new(fraction, 0, 0, -3)
            value.Text = format and format(config[key]) or tostring(config[key])
            fill.BackgroundColor3, knob.BackgroundColor3 = colors.accent, colors.knob
        end
        local control = {section = section, track = track}
        function control:set(x)
            local width = track.AbsoluteSize.X
            if width <= 0 then return end
            local fraction = math.max(0, math.min(1, (x - track.AbsolutePosition.X) / width))
            local nextValue = math.max(minimum, math.min(maximum, minimum + math.floor((fraction * (maximum - minimum)) / step + 0.5) * step))
            if math.abs(config[key] - nextValue) > step * 0.01 then config[key] = nextValue; refresh(); changed() end
        end
        connect(item.InputBegan, function(input)
            local kind = input.UserInputType
            if kind == Enum.UserInputType.MouseButton1 or kind == Enum.UserInputType.Touch then
                UI.closeDropdown(); UI.stopSlider()
                UI.slider, control.input = control, input
                section.page.frame.ScrollingEnabled = false
                control:set(kind == Enum.UserInputType.Touch and input.Position.X or Input:GetMouseLocation().X)
            end
        end)
        table.insert(UI.refreshers, refresh); refresh()
        return item
    end
    function UI.dragSlider(input)
        local slider = UI.slider
        if not slider then return false end
        if input.UserInputType == Enum.UserInputType.MouseMovement and slider.input.UserInputType == Enum.UserInputType.MouseButton1 then
            slider:set(Input:GetMouseLocation().X); return true
        elseif input == slider.input and input.UserInputType == Enum.UserInputType.Touch then
            slider:set(input.Position.X); return true
        end
        return false
    end
    function UI.select(section, caption, key, values, format, changed)
        local item = row(section, 34, "Select_" .. key)
        text(item, caption, 2, 0, 180, 34, 11, colors.muted)
        local pill = rounded(frame(item, "SelectValue", 181, 6, 103, 22, Color3.fromRGB(8, 8, 11)), 5)
        local value = text(pill, "", 8, 0, 77, 22, 10)
        text(pill, "v", 86, 0, 12, 22, 9, colors.muted)
        local function refresh() value.Text = format and format(config[key]) or tostring(config[key]) end
        connect(item.Activated, function()
            if UI.dropdownOwner == item then UI.closeDropdown(); return end
            UI.closeDropdown(); UI.stopSlider()
            local scale = UI.scale.Scale
            local origin, position = UI.panel.AbsolutePosition, pill.AbsolutePosition
            local x, y = math.max(12, math.min(498, (position.X - origin.X) / scale)), (position.Y - origin.Y) / scale + 25
            local height = #values * 27 + 8
            if y + height > 548 then y = (position.Y - origin.Y) / scale - height - 3 end
            local popup = rounded(frame(UI.panel, "Dropdown_" .. key, x, math.max(56, y), 150, height, colors.header), 6, true)
            popup.ZIndex, UI.dropdown, UI.dropdownOwner = 50, popup, item
            for index, option in ipairs(values) do
                local choice = rounded(clickable(popup, "Option_" .. key .. "_" .. tostring(option), 4, 4 + (index - 1) * 27, 142, 26), 4)
                choice.ZIndex, choice.BackgroundColor3 = 51, colors.accent
                choice.BackgroundTransparency = option == config[key] and 0 or 1
                local caption = text(choice, format and format(option) or tostring(option), 9, 0, 124, 26, 10)
                caption.ZIndex = 52
                local connection = choice.Activated:Connect(function()
                    config[key] = option; UI.closeDropdown(); refresh(); changed()
                end)
                table.insert(UI.dropdownConnections, connection)
            end
        end)
        table.insert(UI.refreshers, refresh); refresh()
        return item
    end
    function UI.color(section, caption, key, changed)
        local item = row(section, 29, "Color_" .. key)
        text(item, caption, 2, 0, 174, 29, 11, colors.muted)
        local field = create("TextBox", item, {Name = "Hex_" .. key, Position = UDim2.fromOffset(180, 4),
            Size = UDim2.fromOffset(74, 22), BackgroundColor3 = Color3.fromRGB(8, 8, 11), BorderSizePixel = 0,
            TextSize = 10, Font = Enum.Font.Gotham, TextColor3 = colors.text, ClearTextOnFocus = false,
            TextXAlignment = Enum.TextXAlignment.Center})
        rounded(field, 4)
        local swatch = rounded(clickable(item, "Palette_" .. key, 266, 7, 16, 16), 5, true)
        swatch.BackgroundTransparency = 0
        local function refresh()
            field.Text = config[key]
            swatch.BackgroundColor3 = Color3.fromRGB(AimCore.hexChannels(config[key]))
        end
        connect(field.FocusLost, function()
            local value = AimCore.normalizeHex(field.Text)
            if value then config[key], config.visualPreset = value, "CUSTOM"; changed() end
            refresh()
        end)
        connect(swatch.Activated, function()
            if UI.dropdownOwner == swatch then UI.closeDropdown(); return end
            UI.closeDropdown(); UI.stopSlider()
            local origin, position, scale = UI.panel.AbsolutePosition, swatch.AbsolutePosition, UI.scale.Scale
            local x = math.max(12, math.min(464, (position.X - origin.X) / scale - 150))
            local y = math.max(56, math.min(448, (position.Y - origin.Y) / scale + 22))
            local popup = rounded(frame(UI.panel, "Dropdown_" .. key, x, y, 184, 90, colors.header), 7, true)
            popup.ZIndex, UI.dropdown, UI.dropdownOwner = 50, popup, swatch
            for index, value in ipairs({"50E196", "F55F64", "767EFF", "4E51FA", "5EC8FF", "FFB65C", "F28DDD", "E1E5F0"}) do
                local choice = rounded(clickable(popup, "Swatch_" .. key .. "_" .. value,
                    9 + ((index - 1) % 4) * 43, 9 + math.floor((index - 1) / 4) * 37, 35, 29), 5)
                choice.ZIndex, choice.BackgroundTransparency = 51, 0
                choice.BackgroundColor3 = Color3.fromRGB(AimCore.hexChannels(value))
                if value == config[key] then
                    create("UIStroke", choice, {Color = Color3.new(1, 1, 1), Thickness = 2, Transparency = 0})
                end
                local connection = choice.Activated:Connect(function()
                    config[key], config.visualPreset = value, "CUSTOM"
                    UI.closeDropdown(); refresh(); changed()
                end)
                table.insert(UI.dropdownConnections, connection)
            end
        end)
        table.insert(UI.refreshers, refresh); refresh()
    end
    function UI.action(section, caption, name, primary, callback)
        local item = rounded(row(section, 34, name), 5)
        item.Size = UDim2.fromOffset(284, 28)
        item.BackgroundTransparency, item.BackgroundColor3 = 0, primary and colors.accent or colors.row
        local label = text(item, caption, 0, 0, 284, 28, 11)
        label.TextXAlignment = Enum.TextXAlignment.Center
        connect(item.Activated, callback)
        if primary then table.insert(UI.refreshers, function() item.BackgroundColor3 = colors.accent end) end
        return item, label
    end
    function UI.note(section, value, height)
        local label = text(section.frame, value, 12, section.cursor + 4, 280, height or 40, 10, colors.muted)
        label.TextWrapped, label.TextYAlignment = true, Enum.TextYAlignment.Top
        section.cursor = section.cursor + (height or 40) + 8
        return label
    end
    function UI.swatch(section, caption, color)
        local item = row(section, 29, "Legend_" .. caption)
        text(item, caption, 2, 0, 240, 29, 11, colors.muted)
        local swatch = rounded(frame(item, "ColorSwatch", 269, 8, 13, 13, type(color) == "function" and color() or color), 5)
        if type(color) == "function" then table.insert(UI.refreshers, function() swatch.BackgroundColor3 = color() end) end
    end
    function UI.friendList(section)
        local search = create("TextBox", section.frame, {Name = "FindPlayer", Position = UDim2.fromOffset(12, section.cursor),
            Size = UDim2.fromOffset(284, 28), Text = "", PlaceholderText = "Search name / @username / ID",
            TextSize = 10, Font = Enum.Font.Gotham, TextColor3 = colors.text, PlaceholderColor3 = colors.muted,
            BackgroundColor3 = colors.row, BorderSizePixel = 0, ClearTextOnFocus = false})
        rounded(search, 5)
        section.cursor = section.cursor + 34
        local list = create("ScrollingFrame", section.frame, {Name = "FriendPlayers",
            Position = UDim2.fromOffset(12, section.cursor), Size = UDim2.fromOffset(284, 282),
            CanvasSize = UDim2.fromOffset(0, 0), BackgroundTransparency = 1, BorderSizePixel = 0,
            ScrollBarThickness = 3, ScrollBarImageColor3 = colors.accent,
            ScrollingDirection = Enum.ScrollingDirection.Y, ClipsDescendants = true})
        section.cursor = section.cursor + 286
        local summary = UI.note(section, "", 30)
        local rows = {}
        function UI.refreshFriends()
            if not UI.panel.Visible or UI.selected ~= "Friends" or not Friends.dirty then return end
            Friends.dirty = false
            local entries, online = {}, {}
            local query = string.lower(search.Text)
            local selectedCount = 0
            for id in pairs(config.friendIds) do selectedCount = selectedCount + 1 end
            for _, other in ipairs(Players:GetPlayers()) do
                if other ~= player then
                    local id = tostring(other.UserId)
                    online[id] = true
                    local name = other.DisplayName .. "  @" .. other.Name
                    if query == "" or string.find(string.lower(name .. " " .. id), query, 1, true) then
                        entries[#entries + 1] = {id = id, name = name, online = true, selected = config.friendIds[id] == true}
                    end
                end
            end
            for id in pairs(config.friendIds) do
                if not online[id] then
                    local name = config.friendNames[id] or ("User " .. id)
                    if query == "" or string.find(string.lower(name .. " " .. id), query, 1, true) then
                        entries[#entries + 1] = {id = id, name = name, online = false, selected = true}
                    end
                end
            end
            table.sort(entries, function(a, b)
                if a.selected ~= b.selected then return a.selected end
                if a.online ~= b.online then return a.online end
                if a.name ~= b.name then return string.lower(a.name) < string.lower(b.name) end
                return a.id < b.id
            end)
            for index, entry in ipairs(entries) do
                local item = rows[index]
                if not item then
                    local button = rounded(clickable(list, "FriendRow_" .. index, 0, (index - 1) * 42, 278, 38), 5)
                    button.BackgroundTransparency = 0
                    local label = text(button, "", 7, 3, 208, 18, 10)
                    label.TextTruncate = Enum.TextTruncate.AtEnd
                    local detail = text(button, "", 7, 21, 208, 13, 9, colors.muted)
                    local tag = text(button, "", 217, 0, 54, 38, 9)
                    tag.TextXAlignment = Enum.TextXAlignment.Center
                    item = {button = button, label = label, detail = detail, tag = tag}
                    rows[index] = item
                    connect(button.Activated, function()
                        local current = item.entry
                        if current then Friends.toggle(current.id, current.name) end
                    end)
                end
                item.entry, item.button.Visible = entry, true
                item.button.BackgroundColor3 = entry.selected and Color3.fromRGB(40, 25, 58) or colors.row
                item.label.Text, item.detail.Text = entry.name, (entry.online and "In server  /  " or "Offline  /  ") .. entry.id
                item.tag.Text = entry.selected and "FRIEND" or "+ ADD"
                item.tag.TextColor3 = entry.selected and Color3.fromRGB(AimCore.hexChannels(config.colorFriend)) or colors.muted
            end
            for index = #entries + 1, #rows do rows[index].entry = nil; rows[index].button.Visible = false end
            list.CanvasSize = UDim2.fromOffset(0, #entries * 42)
            summary.Text = selectedCount .. " selected  /  " .. #entries .. " matching players. Click a row to add or remove."
        end
        connect(search:GetPropertyChangedSignal("Text"), function()
            Friends.dirty = true; UI.refreshFriends()
        end)
    end
    UI.selectTab("Aim"); UI.fit(Workspace.CurrentCamera)
    return UI
end)()
local panel, title, close, status, footer = UI.panel, UI.dragHandle, UI.close, UI.status, UI.footer

local ring = Instance.new("Frame")
ring.Name, ring.AnchorPoint, ring.Active = "AimRadius", Vector2.new(0.5, 0.5), false
ring.BackgroundTransparency, ring.BorderSizePixel, ring.Parent = 1, 0, gui
Instance.new("UICorner", ring).CornerRadius = UDim.new(0.5, 0)
local stroke = Instance.new("UIStroke", ring)
stroke.Color, stroke.Transparency, stroke.Thickness = Color3.fromRGB(220, 230, 245), 0.5, 1
local leadMarker = Instance.new("Frame")
leadMarker.Name, leadMarker.AnchorPoint = "PredictedPoint", Vector2.new(0.5, 0.5)
leadMarker.Size, leadMarker.BackgroundTransparency = UDim2.fromOffset(7, 7), 1
leadMarker.Rotation = 45
leadMarker.BorderSizePixel, leadMarker.Visible, leadMarker.Parent = 0, false, gui
leadMarker.ZIndex = 4
Instance.new("UICorner", leadMarker).CornerRadius = UDim.new(0.5, 0)
local leadStroke = Instance.new("UIStroke", leadMarker)
leadStroke.Color, leadStroke.Thickness = Color3.fromRGB(118, 126, 255), 1.5
local leadLine = Instance.new("Frame")
leadLine.Name, leadLine.AnchorPoint, leadLine.BackgroundColor3 = "PredictionLine", Vector2.new(0, 0.5), Color3.fromRGB(118, 126, 255)
leadLine.BackgroundTransparency, leadLine.BorderSizePixel, leadLine.Visible = 0.15, 0, false
leadLine.ZIndex, leadLine.Parent = 2, gui
Instance.new("UICorner", leadLine).CornerRadius = UDim.new(0, 1)
local leadShadow = Instance.new("Frame")
leadShadow.Name, leadShadow.AnchorPoint, leadShadow.BackgroundColor3 = "PredictionLineShadow", Vector2.new(0, 0.5), Color3.fromRGB(8, 9, 15)
leadShadow.BackgroundTransparency, leadShadow.BorderSizePixel, leadShadow.Visible = 0.3, 0, false
leadShadow.ZIndex, leadShadow.Parent = 1, gui

local function dropLock()
    local bind = state.activeBind or config.aimBind
    state.lock, state.targetName, state.lockStatus = nil, "-", "Hold " .. (bind == "MouseButton1" and "LMB" or bind == "MouseButton2" and "RMB" or bind)
    state.leadTime = 0
    leadMarker.Visible = false
    leadLine.Visible = false
    leadShadow.Visible = false
end
function Friends.toggle(id, name)
    if config.friendIds[id] then
        config.friendIds[id], config.friendNames[id] = nil, nil
    else
        local count = 0; for _ in pairs(config.friendIds) do count = count + 1 end
        if count >= 128 then return end
        config.friendIds[id], config.friendNames[id] = true, name
    end
    Friends.dirty = true
    for _, record in pairs(registry) do
        record.validation, record.nextVisual = nil, 0
        if billboards[record.model] then billboards[record.model].updated = nil end
    end
    dropLock(); scheduleSave(); UI.refresh()
end
local function invalidateRecord(record)
    record.allowedFrame, record.motion, record.validation = false, nil, nil
    local model = record.model
    if highlights[model] then highlights[model].Enabled = false end
    if billboards[model] then billboards[model].gui.Enabled = false end
    if arrows[model] then arrows[model].Visible = false end
    record.arrowX, record.arrowY = nil, nil
    if state.lock == record then dropLock() end
end

local function removeModel(model)
    local record = registry[model]
    if record then disconnectAll(record.lifeConnections) end
    registry[model] = nil
    bodyPartsCache[model] = nil
    if highlights[model] then highlights[model]:Destroy(); highlights[model] = nil end
    if billboards[model] then billboards[model].gui:Destroy(); billboards[model] = nil end
    if arrows[model] then arrows[model]:Destroy(); arrows[model] = nil end
    if state.lock and state.lock.model == model then dropLock() end
end
local function findBasePart(model, names)
    for _, name in ipairs(names) do
        local child = model:FindFirstChild(name)
        if child and child:IsA("BasePart") then return child end
    end
    for _, child in ipairs(model:GetChildren()) do
        if child:IsA("BasePart") then
            for _, name in ipairs(names) do
                if child.Name == name then return child end
            end
        end
    end
    return nil
end
local headPartNames = {"Head", "head"}
local rootPartNames = {"HumanoidRootPart", "RootPart", "Root", "root", "UpperTorso", "Torso"}
local function bodyParts(model)
    local now = os.clock()
    local cached = bodyPartsCache[model]
    if cached and now < cached.expires and (not cached.head or cached.head.Parent == model)
        and (not cached.root or cached.root.Parent == model) then
        return cached.head, cached.root
    end
    local head = findBasePart(model, headPartNames)
    local root = findBasePart(model, rootPartNames) or (model.PrimaryPart and model.PrimaryPart:IsA("BasePart") and model.PrimaryPart or nil)
    bodyPartsCache[model] = {head = head, root = root, expires = now + 0.5}
    return head, root
end
local function markedBot(model)
    for _, name in ipairs({"BotId", "BotID", "IsBot", "Bot", "NPC"}) do
        local value = model:GetAttribute(name)
        if value ~= nil and value ~= false and value ~= 0 then return true end
    end
    if string.find(string.lower(model.Name), "bot", 1, true) then return true end
    local parent = model.Parent
    while parent and parent ~= Workspace do
        local name = string.lower(parent.Name)
        if name == "bots" or name == "botrigs" or name == "npcs" then return true end
        parent = parent.Parent
    end
    return type(model:GetAttribute("Health")) == "number"
end
local function readValue(instance, name)
    if not instance then return nil end
    local value = instance:GetAttribute(name)
    if value ~= nil then return value end
    local child = instance:FindFirstChild(name)
    if child and child:IsA("ValueBase") then return child.Value end
    return nil
end

-- Keep confirmed deaths tied to the exact Humanoid, not a reusable character record.
local deadHumanoids = setmetatable({}, {__mode = "k"})
local retiredCharacters = setmetatable({}, {__mode = "k"})
local deathFlags = {"Dead", "IsDead", "Corpse", "IsCorpse"}
local function deadSubject(subject)
    if not subject then return false end
    for _, name in ipairs(deathFlags) do
        if AimCore.neutralFlag(readValue(subject, name)) == true then return true end
    end
    return false
end
local function deadRecord(record)
    local model, humanoid = record.model, record.humanoid
    if retiredCharacters[model] then return true end
    if humanoid then
        if humanoid.Parent ~= model or deadHumanoids[humanoid] or humanoid.Health <= 0
            or humanoid:GetState() == Enum.HumanoidStateType.Dead then return true end
    else
        local health = tonumber(readValue(model, "Health")) or tonumber(readValue(model, "HP"))
        if AimCore.finite(health) and health <= 0 then return true end
    end
    -- Player metadata and copied Health/Alive attributes do not override a live Humanoid.
    return deadSubject(model) or deadSubject(humanoid)
end

local registrationOrder = 0
local trackVehicle
local VehicleESP
local function registerModel(model, owner)
    if not model or not model:IsA("Model") or not model:IsDescendantOf(Workspace) then return end
    if retiredCharacters[model] then return end
    if trackVehicle then trackVehicle(model) end
    if VehicleESP then VehicleESP:consider(model) end
    if model:FindFirstAncestorOfClass("Tool") then return end
    bodyPartsCache[model] = nil
    local humanoid = model:FindFirstChildOfClass("Humanoid")
    local head, root = bodyParts(model)
    owner = owner or Players:GetPlayerFromCharacter(model)
    if not owner and not humanoid and not (head and root and markedBot(model)) then return end
    local record = registry[model]
    if not record then
        registrationOrder = registrationOrder + 1
        record = {model = model, order = registrationOrder, lifeConnections = {}}; registry[model] = record
    end
    record.owner = owner or record.owner
    record.validation, record.teamCache = nil, nil
    if record.humanoid ~= humanoid then
        disconnectAll(record.lifeConnections)
        record.humanoid = humanoid
        if humanoid then
            local function onUnavailable(confirmedDeath)
                if state.alive and registry[model] == record and record.humanoid == humanoid then
                    if confirmedDeath then deadHumanoids[humanoid] = true end
                    invalidateRecord(record)
                end
            end
            table.insert(record.lifeConnections, humanoid.Died:Connect(function() onUnavailable(true) end))
            table.insert(record.lifeConnections, humanoid.HealthChanged:Connect(function(health)
                if health <= 0 then onUnavailable(false) end
            end))
            table.insert(record.lifeConnections, humanoid.StateChanged:Connect(function(_, nextState)
                if nextState == Enum.HumanoidStateType.Dead then onUnavailable(true) end
            end))
        end
    end
    -- A temporary loading state can recover; only observed death events are latched.
    if deadRecord(record) then invalidateRecord(record) end
end

local function teamInfo(record)
    local now = os.clock()
    local owner = record.owner
    local ownerTeam, ownerNeutral = owner and owner.Team, owner and owner.Neutral
    local cached = record.teamCache
    if cached and now < cached.expires and cached.team == ownerTeam and cached.neutral == ownerNeutral then
        return cached.info
    end
    local subject = record.owner or record.model
    local info = {}
    local neutral = readValue(subject, "Neutral")
    if record.owner and AimCore.neutralFlag(readValue(record.model, "Neutral")) == true then neutral = true end
    if record.humanoid then
        local humanoidNeutral = readValue(record.humanoid, "Neutral")
        if neutral == nil or AimCore.neutralFlag(humanoidNeutral) == true then neutral = humanoidNeutral end
    end
    if neutral == nil and record.owner then neutral = record.owner.Neutral end
    info.neutral = AimCore.neutralFlag(neutral)
    if record.owner and record.owner.Neutral then info.neutral = true end
    local id = readValue(subject, "TeamId") or readValue(subject, "TeamID")
    if type(id) == "number" or type(id) == "string" then info.id = tostring(id) end
    local faction = readValue(subject, "FactionId") or readValue(subject, "Faction")
    if type(faction) == "number" or type(faction) == "string" then info.faction = tostring(faction) end
    local team = readValue(subject, "Team") or readValue(subject, "TeamName")
    if record.owner and record.owner.Team then
        info.name = record.owner.Team.Name
        info.color = tostring(record.owner.Team.TeamColor)
    elseif typeof(team) == "Instance" and team:IsA("Team") then
        info.name, info.color = team.Name, tostring(team.TeamColor)
    elseif type(team) == "number" or (type(team) == "string" and tonumber(team)) then
        info.id = info.id or tostring(team)
    elseif type(team) == "string" then info.name = team end
    if not info.name then
        local name = readValue(subject, "TeamName")
        if type(name) == "string" then info.name = name end
    end
    if info.name and string.lower(info.name) == "neutral" then info.neutral = true end
    record.teamCache = {info = info, team = ownerTeam, neutral = ownerNeutral, expires = now + 0.1}
    return info
end
local localTeamRecord = {owner = player}
local function localTeam()
    if localTeamRecord.model ~= player.Character then
        localTeamRecord.model, localTeamRecord.teamCache = player.Character, nil
    end
    return teamInfo(localTeamRecord)
end

local function valid(record, mine, camera)
    local model, owner = record.model, record.owner
    if owner == player or not model.Parent then return false end
    if owner and owner.Character ~= model then return false end
    if not owner and not config.bots then return false end
    local humanoid = record.humanoid
    -- Health and confirmed deaths are never delayed by the metadata cache.
    if retiredCharacters[model] or (humanoid and (humanoid.Parent ~= model
        or deadHumanoids[humanoid] or humanoid.Health <= 0)) then
        invalidateRecord(record); return false
    end
    local now, cache = os.clock(), record.validation
    local character = player.Character
    local ownerTeam, ownerNeutral = owner and owner.Team, owner and owner.Neutral
    local friend = Friends.is(record)
    if not cache or now >= cache.expires or cache.mine ~= mine or cache.camera ~= camera
        or cache.character ~= character or cache.teamCheck ~= config.teamCheck
        or cache.ownerTeam ~= ownerTeam or cache.ownerNeutral ~= ownerNeutral or cache.friend ~= friend then
        local allowed = model:IsDescendantOf(Workspace)
            and not (character and (model == character or model:IsDescendantOf(character)))
            and not (camera and model:IsDescendantOf(camera))
        if allowed and deadRecord(record) then invalidateRecord(record); return false end
        if allowed then allowed = friend or AimCore.opponent(mine, teamInfo(record), config.teamCheck) end
        cache = {allowed = allowed, mine = mine, camera = camera, character = character,
            teamCheck = config.teamCheck, ownerTeam = ownerTeam, ownerNeutral = ownerNeutral, friend = friend,
            expires = now + 0.1}
        record.validation = cache
    end
    if not cache.allowed then return false end
    local head, root = bodyParts(model)
    return head ~= nil or root ~= nil
end
local rayParams = RaycastParams.new()
rayParams.FilterType, rayParams.IgnoreWater = Enum.RaycastFilterType.Exclude, true
local filterCamera, filterCharacter, filterVehicle
local function updateFilter(camera, context)
    local vehicle = context and ((context.kind == "HELICOPTER" and context.vehicle)
        or (context.seat and (context.seat:FindFirstAncestorOfClass("Model") or context.seat.Parent))) or nil
    if vehicle == Workspace then vehicle = nil end
    if filterCamera == camera and filterCharacter == player.Character and filterVehicle == vehicle then return end
    filterCamera, filterCharacter, filterVehicle = camera, player.Character, vehicle
    local excluded = {effects, camera}
    if player.Character then table.insert(excluded, player.Character) end
    if vehicle then table.insert(excluded, vehicle) end
    rayParams.FilterDescendantsInstances = excluded
end
local function clearSight(camera, record, point)
    local hit = Workspace:Raycast(camera.CFrame.Position, point - camera.CFrame.Position, rayParams)
    return not hit or hit.Instance:IsDescendantOf(record.model)
end

local function finiteVector(value)
    return value and AimCore.finite(value.X) and AimCore.finite(value.Y) and AimCore.finite(value.Z)
end

local function updateMotion(record, now, dt)
    local head, root = bodyParts(record.model)
    local part = root or head
    if not part then record.motion = nil; return end
    local motion, position = record.motion, part.Position
    local physical = part.AssemblyLinearVelocity
    if not finiteVector(physical) or physical.Magnitude > config.maxVelocity then physical = Vector3.zero end
    if not motion or motion.part ~= part then
        motion = {part = part, position = position, time = now, velocity = physical, measured = physical,
            previous = physical, updated = now, acceleration = Vector3.zero}
        record.motion = motion
    end
    local elapsed, delta = now - motion.time, position - motion.position
    if elapsed > 0.3 or delta.Magnitude > math.max(32, config.maxVelocity * elapsed * 2) then
        motion.position, motion.time, motion.velocity, motion.measured = position, now, Vector3.zero, Vector3.zero
        motion.previous, motion.acceleration, motion.braking, motion.airborne = Vector3.zero, Vector3.zero, false, false
        motion.floorOffset, motion.floorY, motion.nextGround, motion.updated = nil, nil, 0, now
        return
    end
    if elapsed >= 1 / 30 then
        local measured = delta / elapsed
        motion.measured = finiteVector(measured) and measured.Magnitude <= config.maxVelocity and measured or Vector3.zero
        motion.position, motion.time = position, now
    end
    -- PivotTo/anchored NPCs may move while reporting zero assembly velocity.
    local velocity = physical
    if part.Anchored or (not record.owner and physical.Magnitude < 0.1 and motion.measured.Magnitude > 0.5) then
        velocity = motion.measured
    end
    local sampleTime = math.max(1 / 240, now - motion.updated)
    local acceleration = (velocity - motion.previous) / sampleTime
    acceleration = Vector3.new(acceleration.X, 0, acceleration.Z)
    if acceleration.Magnitude > 320 then acceleration = acceleration / acceleration.Magnitude * 320 end
    local oldSpeed = Vector2.new(motion.velocity.X, motion.velocity.Z).Magnitude
    local newSpeed = Vector2.new(velocity.X, velocity.Z).Magnitude
    motion.braking = config.smartMotion and newSpeed < oldSpeed * 0.85
    local reversing = motion.velocity.X * velocity.X + motion.velocity.Z * velocity.Z < 0
    local response = config.smartMotion and (motion.braking or reversing) and 80 or config.velocityResponse
    motion.velocity = motion.velocity:Lerp(velocity, 1 - math.exp(-response * math.min(dt, 0.1)))
    motion.acceleration, motion.previous, motion.updated = acceleration, velocity, now
    motion.airborne = config.smartMotion and not part.Anchored and record.humanoid ~= nil
        and record.humanoid.FloorMaterial == Enum.Material.Air
    local gravity = Workspace.Gravity
    motion.gravity = AimCore.finite(gravity) and gravity >= 0 and gravity or 196.2
    if motion.airborne then
        motion.velocity = Vector3.new(motion.velocity.X, velocity.Y, motion.velocity.Z)
        motion.floorOffset = motion.floorY and motion.floorY - position.Y or nil
    else motion.floorOffset, motion.floorY = nil, nil end
end

local groundParams = RaycastParams.new()
groundParams.FilterType, groundParams.IgnoreWater = Enum.RaycastFilterType.Exclude, true
local function updateLanding(record, camera, now)
    local motion = record.motion
    if not motion or not motion.airborne or now < (motion.nextGround or 0) then return end
    motion.nextGround = now + 0.1
    local excluded = {record.model, effects, camera}
    if player.Character then table.insert(excluded, player.Character) end
    groundParams.FilterDescendantsInstances = excluded
    local distance = math.min(160, math.max(16, math.abs(motion.velocity.Y) * 0.7 + motion.gravity * 0.3))
    local hit = Workspace:Raycast(motion.part.Position, Vector3.new(0, -distance, 0), groundParams)
    motion.floorOffset, motion.floorY = nil, nil
    if hit and hit.Position and hit.Normal and hit.Normal.Y >= 0.55 then
        local size = motion.part.Size
        local hip = record.humanoid and record.humanoid.HipHeight or 2
        local standing = (size and size.Y * 0.5 or 1) + (AimCore.finite(hip) and hip or 2)
        if record.humanoid and record.humanoid.RigType == Enum.HumanoidRigType.R6 then
            local leg = record.model:FindFirstChild("Left Leg") or record.model:FindFirstChild("Right Leg")
            if leg and leg:IsA("BasePart") then standing = standing + leg.Size.Y end
        end
        local floor = hit.Position.Y + standing - motion.part.Position.Y
        if floor <= 0.5 then motion.floorOffset, motion.floorY = floor, hit.Position.Y + standing end
    end
end

-- These constants come from the saved bytecode export, never a game module call.
local familyRules = {
    ARClient = {kind = "RIFLE", speed = 1800}, RifleClient = {kind = "RIFLE", speed = 1800},
    DMRClient = {kind = "LINE", speed = 1680}, DMRFamilyClient = {kind = "LINE", speed = 1680},
    SniperClient = {kind = "CURVE", speed = 2150, gravity = 49, drag = 0.0014, zero = 250},
    SniperFamilyClient = {kind = "CURVE", speed = 1700, gravity = 24.525, drag = 0.0014, zero = 250},
    PistolFamilyClient = {kind = "LINE", speed = 0},
    SMGClient = {kind = "LINE", speed = 0}, SMGFamilyClient = {kind = "LINE", speed = 0},
    LMGFamilyClient = {kind = "LINE", speed = 0}, ShotgunClient = {kind = "LINE", speed = 0},
    PistolClient = {kind = "LINE", speed = 0}, HandCannonClient = {kind = "LINE", speed = 0},
}
local localProfiles = {}
if type(readfile) == "function" then
    local ok, profiles = pcall(function() return HttpService:JSONDecode(readfile("voxel_wars_profiles.json")) end)
    if ok and type(profiles) == "table" then localProfiles = profiles end
end
local function numberOr(value, fallback, low, high)
    return AimCore.finite(value) and value >= low and value <= high and value or fallback
end
local function numericAttribute(tool, names)
    for _, name in ipairs(names) do
        local value = tonumber(readValue(tool, name))
        if AimCore.finite(value) then return value end
    end
end
local profileTool, profileStamp, currentProfile = nil, 0, nil
local function weaponProfile(now, context)
    if context and context.kind == "HELICOPTER" then
        local vehicle = context.vehicle
        local speed = vehicle and numericAttribute(vehicle, {"MountedBulletSpeed", "BulletSpeed", "ProjectileSpeed"})
        local source = speed and "VEHICLE ATTRIBUTES" or "MOUNTED HITSCAN FALLBACK"
        if config.bulletSpeed >= 0 then speed, source = config.bulletSpeed, "MANUAL" end
        return {name = "Helicopter / mounted gun", speed = numberOr(speed, 0, 0, 12000),
            gravity = 0, drag = 0, zero = 0, mode = "LINE", source = source}
    end
    local tool = player.Character and player.Character:FindFirstChildOfClass("Tool")
    if not tool then
        profileTool, currentProfile = nil, nil
        return {name = "None", speed = 0, gravity = 0, drag = 0, zero = 0, mode = "LINE", source = "NO WEAPON"}
    end
    if tool ~= profileTool or now >= profileStamp or not currentProfile then
        local rule = {kind = "LINE", speed = 0}
        for name, candidate in pairs(familyRules) do if tool:FindFirstChild(name) then rule = candidate; break end end
        local saved = type(localProfiles[tool.Name]) == "table" and localProfiles[tool.Name] or {}
        local mode = saved.mode == "CURVE" and "CURVE" or saved.mode == "RIFLE" and "RIFLE" or saved.mode == "LINE" and "LINE" or rule.kind
        local speed = numberOr(saved.speed, rule.speed, 0, 12000)
        local gravity = numberOr(saved.gravity, rule.gravity or (mode == "RIFLE" and 49 or 0), 0, 1000)
        local drag = numberOr(saved.drag, rule.drag or 0, 0, 0.05)
        local zero = numberOr(saved.zero, rule.zero or (mode == "RIFLE" and 100 or 0), 0, 5000)
        local explicitSpeed = numericAttribute(tool, {"BulletSpeed", "bulletSpeed", "ProjectileSpeed", "MuzzleVelocity"})
        local explicitGravity = numericAttribute(tool, {"BulletGravity", "bulletGravity", "ProjectileGravity"})
        local explicitDrag = numericAttribute(tool, {"BulletDrag", "bulletDrag", "ProjectileDrag"})
        local explicitZero = numericAttribute(tool, {"BulletZero", "ZeroDistance", "ZeroingDistance"})
        local multiplier = numberOr(numericAttribute(tool, {"GsVelocity"}), 1, 0.1, 10)
        speed = numberOr(explicitSpeed, speed * (mode ~= "RIFLE" and multiplier or 1), 0, 12000)
        gravity = numberOr(explicitGravity, gravity, 0, 1000)
        drag = numberOr(explicitDrag, drag, 0, 0.05)
        zero = numberOr(explicitZero, zero, 0, 5000)
        if mode ~= "RIFLE" and ((explicitGravity and explicitGravity > 0) or (explicitDrag and explicitDrag > 0)) then mode = "CURVE" end
        if speed == 0 then mode = "LINE" end
        currentProfile = {name = tool.Name, speed = speed, gravity = gravity, drag = drag, zero = zero, mode = mode,
            source = explicitSpeed and "ATTRIBUTES" or localProfiles[tool.Name] and "LOCAL PROFILE" or "FAMILY FALLBACK"}
        profileTool, profileStamp = tool, now + 0.25
    end
    if config.bulletSpeed >= 0 then
        local override = {}; for key, value in pairs(currentProfile) do override[key] = value end
        override.speed, override.source = config.bulletSpeed, "MANUAL"
        if override.speed == 0 then override.mode = "LINE" end
        return override
    end
    return currentProfile
end

local nextPingSample = 0
local function updateLatency(now)
    if now < nextPingSample then return end
    nextPingSample = now + 0.5
    local ok, ping = pcall(function() return player:GetNetworkPing() end)
    -- Creator Hub documents GetNetworkPing as RTT in seconds.
    if ok and AimCore.finite(ping) and ping >= 0 then
        state.networkDelay = math.min(ping * 0.5, 0.15)
    else state.networkDelay = 0 end
end

local function aimPoints(record)
    local head, root = bodyParts(record.model)
    local torso = record.model:FindFirstChild("UpperTorso") or record.model:FindFirstChild("Torso")
    if torso and not torso:IsA("BasePart") then torso = nil end
    local chest = torso and torso.Position or root and root.Position + Vector3.new(0, 0.75, 0)
    local headPoint = head and head.Position or chest
    if config.aimPart == "CHEST" then return chest or headPoint end
    if config.aimPart == "HEAD" then return headPoint end
    return headPoint, chest
end

local visibleColor, hiddenColor = Color3.fromRGB(80, 225, 150), Color3.fromRGB(245, 95, 100)
local lockedColor = Color3.fromRGB(118, 126, 255)
local friendColor = Color3.fromRGB(AimCore.hexChannels(config.colorFriend))
local paletteSignature
UI.applyPalette = function()
    local signature = config.colorVisible .. config.colorHidden .. config.colorTarget .. config.colorAccent .. config.colorFriend
    if signature == paletteSignature then return end
    paletteSignature = signature
    visibleColor = Color3.fromRGB(AimCore.hexChannels(config.colorVisible))
    hiddenColor = Color3.fromRGB(AimCore.hexChannels(config.colorHidden))
    lockedColor = Color3.fromRGB(AimCore.hexChannels(config.colorTarget))
    friendColor = Color3.fromRGB(AimCore.hexChannels(config.colorFriend))
    local r, g, b = AimCore.hexChannels(config.colorAccent)
    UI.colors.accent = Color3.fromRGB(r, g, b)
    UI.colors.knob = Color3.fromRGB(r + (255 - r) * 0.3, g + (255 - g) * 0.3, b + (255 - b) * 0.3)
    UI.logo.BackgroundColor3 = UI.colors.accent
    for _, page in pairs(UI.pages) do page.frame.ScrollBarImageColor3 = UI.colors.accent end
    leadStroke.Color, leadLine.BackgroundColor3 = lockedColor, lockedColor
end
local function hideArrow(record, arrow)
    if arrow and arrow.Visible then arrow.Visible = false end
    record.arrowX, record.arrowY = nil, nil
    return false
end
local function updateArrow(record, allowed, camera)
    local arrow = arrows[record.model]
    if not allowed or not config.esp or not config.offscreenArrows then
        return hideArrow(record, arrow)
    end
    local head, root = bodyParts(record.model)
    local part = root or head
    if not part then return hideArrow(record, arrow) end
    local distance = (part.Position - camera.CFrame.Position).Magnitude
    if distance > config.maxDistance then return hideArrow(record, arrow) end
    local screen, onScreen = camera:WorldToViewportPoint(part.Position)
    if onScreen and screen.Z > 0 then return hideArrow(record, arrow) end
    if not finiteVector(screen) then return hideArrow(record, arrow) end
    local size = camera.ViewportSize
    local x, y, rotation = AimCore.edgeArrow(screen.X, screen.Y, screen.Z, size.X, size.Y, 28)
    if not x then return hideArrow(record, arrow) end
    if not arrow then
        arrow = Instance.new("TextLabel")
        arrow.Name, arrow.Text, arrow.Font, arrow.TextSize = "OffscreenDirection", "▲", Enum.Font.GothamBold, 20
        arrow.AnchorPoint, arrow.Size, arrow.BackgroundTransparency = Vector2.new(0.5, 0.5), UDim2.fromOffset(28, 28), 1
        arrow.TextStrokeTransparency, arrow.Active, arrow.ZIndex, arrow.Parent = 0.25, false, 2, gui
        arrows[record.model] = arrow
    end
    arrow.Position, arrow.Rotation, arrow.Visible = UDim2.fromOffset(x, y), rotation, true
    record.arrowX, record.arrowY = x, y
    arrow.TextColor3 = record.friendFrame and friendColor or (record.espVisible and visibleColor or hiddenColor)
    arrow.TextTransparency = 0.05 + (config.distanceFade and math.min(1, distance / config.maxDistance) * 0.25 or 0)
    return true
end
local function spreadArrows(camera)
    if not config.arrowSpacing then return end
    local width, height = camera.ViewportSize.X, camera.ViewportSize.Y
    local groups = {left = {}, right = {}, top = {}, bottom = {}}
    for model, arrow in pairs(arrows) do
        local record = registry[model]
        if arrow.Visible and record and record.arrowX and record.arrowY then
            local x, y = record.arrowX, record.arrowY
            local edge = math.abs(x - 28) < 0.1 and "left" or math.abs(x - width + 28) < 0.1 and "right"
                or math.abs(y - 28) < 0.1 and "top" or "bottom"
            table.insert(groups[edge], {arrow = arrow, desired = (edge == "left" or edge == "right") and y or x,
                order = record.order, x = x, y = y})
        end
    end
    for edge, entries in pairs(groups) do
        local vertical = edge == "left" or edge == "right"
        AimCore.packEdge(entries, 28, (vertical and height or width) - 28, 24)
        for _, entry in ipairs(entries) do
            entry.arrow.Position = UDim2.fromOffset(vertical and entry.x or entry.position, vertical and entry.position or entry.y)
        end
    end
end
local function updateESP(record, allowed, shown, camera, now)
    local model = record.model
    if not allowed or not shown or (not config.esp and not (config.highlightLock and record == state.lock)) then
        if highlights[model] then highlights[model].Enabled = false end
        if billboards[model] then billboards[model].gui.Enabled = false end
        return
    end
    local head, root = bodyParts(model)
    local anchor = head or root
    local distance = anchor and (anchor.Position - camera.CFrame.Position).Magnitude or math.huge
    local friend = record.friendFrame == true
    local locked = config.highlightLock and record == state.lock
    local ordinaryESP = config.esp and shown
    local enabled = allowed and shown and (ordinaryESP or locked) and anchor ~= nil and distance <= config.maxDistance
    local highlight, details = highlights[model], billboards[model]
    if not enabled then
        if highlight then highlight.Enabled = false end
        if details then details.gui.Enabled = false end
        return
    end
    if not highlight then
        highlight = Instance.new("Highlight")
        highlight.OutlineColor, highlight.FillTransparency = Color3.new(1, 1, 1), 0.65
        highlight.DepthMode, highlight.Adornee, highlight.Parent = Enum.HighlightDepthMode.AlwaysOnTop, model, effects
        highlights[model] = highlight
    end
    highlight.Enabled = true
    if not friend and (not record.espSample or now >= record.espSample) then
        record.espSample = now + 0.15
        record.espVisible = clearSight(camera, record, anchor.Position)
        if not record.espVisible and root and root ~= anchor then record.espVisible = clearSight(camera, record, root.Position) end
    end
    local color = friend and friendColor or (record.espVisible and visibleColor or hiddenColor)
    highlight.FillColor, highlight.OutlineColor = color, locked and lockedColor or color
    local fade = config.distanceFade and math.min(1, distance / math.max(1, config.maxDistance)) or 0
    local fill = friend and config.friendFill or config.espFill * (1 - fade * 0.5) * (record.espVisible and 1 or 0.65)
    highlight.FillTransparency, highlight.OutlineTransparency = ordinaryESP and 1 - fill or 1,
        (friend or locked) and 0 or 0.25 + fade * 0.25
    local showDetails = ordinaryESP and (friend or config.espDetails or config.espNames or config.espHealth)
    if details then details.gui.Enabled = showDetails end
    if showDetails and not details then
        local board = Instance.new("BillboardGui")
        board.Name, board.Size, board.AlwaysOnTop = "TargetDetails", UDim2.fromOffset(200, 43), true
        board.StudsOffsetWorldSpace, board.Parent = Vector3.new(0, 2.3, 0), effects
        local text = Instance.new("TextLabel")
        text.Size, text.BackgroundTransparency, text.TextSize = UDim2.new(1, 0, 0, 34), 1, 12
        text.Font, text.TextStrokeTransparency, text.Parent = Enum.Font.GothamBold, 0.5, board
        text.AnchorPoint, text.Position = Vector2.new(0.5, 0), UDim2.new(0.5, 0, 0, 0)
        Instance.new("UICorner", text).CornerRadius = UDim.new(0, 5)
        local border = Instance.new("UIStroke", text)
        border.ApplyStrokeMode, border.Thickness, border.Transparency = Enum.ApplyStrokeMode.Border, 1, 1
        local bar = Instance.new("Frame")
        bar.Position, bar.Size = UDim2.new(0.15, 0, 1, -6), UDim2.new(0.7, 0, 0, 4)
        bar.BackgroundColor3, bar.BorderSizePixel, bar.Parent = Color3.fromRGB(35, 38, 45), 0, board
        local fill = Instance.new("Frame")
        fill.Size, fill.BorderSizePixel, fill.Parent = UDim2.fromScale(1, 1), 0, bar
        details = {gui = board, text = text, fill = fill, bar = bar, border = border}
        billboards[model] = details
    end
    if details then
        details.gui.Enabled, details.gui.Adornee, details.gui.MaxDistance = showDetails, anchor, config.maxDistance
        details.bar.Visible = config.espHealth
        if not details.updated or now >= details.updated then
            details.updated = now + 0.1
            local humanoid = record.humanoid
            local health = humanoid and humanoid.Health or tonumber(readValue(model, "Health"))
            local maxHealth = humanoid and humanoid.MaxHealth or tonumber(readValue(model, "MaxHealth"))
            if not AimCore.finite(health) then health = nil end
            if not AimCore.finite(maxHealth) or maxHealth <= 0 then maxHealth = 100 end
            local ratio = health and math.max(0, math.min(1, health / math.max(1, maxHealth))) or 0
            local name = record.owner and record.owner.DisplayName or "BOT: " .. model.Name
            local rows, metrics = {}, {}
            if friend then table.insert(rows, "FRIEND") end
            if config.espNames then table.insert(rows, name) end
            if friend or config.espDetails then table.insert(metrics, tostring(math.floor(distance + 0.5)) .. (friend and " studs" or "")) end
            if config.espHealth then table.insert(metrics, "HP: " .. (health and tostring(math.ceil(health)) or "--")) end
            if #metrics > 0 then table.insert(rows, table.concat(metrics, " | ")) end
            details.text.Text = table.concat(rows, "\n")
            local longest = 0
            for _, row in ipairs(rows) do longest = math.max(longest, #row) end
            details.text.Size = UDim2.fromOffset(math.min(196, math.max(50, longest * 6.5 + 16)), math.max(20, #rows * 15 + 4))
            details.border.Color = color
            details.text.TextColor3, details.fill.Size = friend and friendColor or Color3.fromRGB(218, 223, 238), UDim2.fromScale(ratio, 1)
            details.text.TextStrokeTransparency = friend and 0.15 or 0.5
            details.gui.Size = UDim2.fromOffset(200, math.max(43, #rows * 15 + 14))
            details.fill.BackgroundColor3 = Color3.fromRGB(255 * (1 - ratio), 220 * ratio, 70)
        end
    end
end

local firearmClients = {
    AssaultRifleClient = true, RifleFamilyClient = true, LMGClient = true,
    MinigunClient = true, CarbineClient = true, SniperRifleClient = true,
}
local function firearm(tool)
    for _, child in ipairs(tool:GetChildren()) do
        if familyRules[child.Name] or firearmClients[child.Name] then return true end
    end
    for _, key in ipairs({"WeaponType", "WeaponClass", "WeaponCategory", "GunType", "Family"}) do
        local value = AimCore.normalName(readValue(tool, key))
        for _, kind in ipairs({"rifle", "sniper", "pistol", "shotgun", "smg", "lmg", "dmr", "minigun", "carbine", "handcannon"}) do
            if string.find(value, kind, 1, true) then return true end
        end
    end
    return AimCore.neutralFlag(readValue(tool, "IsGun")) == true
end
local function excludedEquipment(tool)
    if not tool then return nil end
    local excluded = AimCore.equipmentType(tool.Name)
    if excluded then return excluded end
    for _, key in ipairs({"WeaponType", "WeaponClass", "WeaponCategory", "ToolType", "EquipmentType", "Family"}) do
        excluded = AimCore.equipmentType(readValue(tool, key))
        if excluded then return excluded end
    end
    for _, child in ipairs(tool:GetChildren()) do
        if child:IsA("LocalScript") or child:IsA("ModuleScript") then
            excluded = AimCore.equipmentType(child.Name)
            if child.Name == "AAClient" then excluded = "LAUNCHER" end
            if child.Name == "BuildClient" then excluded = "MELEE" end
            if excluded then return excluded end
        end
    end
    return nil
end
local function instanceAttributes(instance)
    if not instance then return {} end
    local ok, values = pcall(function() return instance:GetAttributes() end)
    return ok and type(values) == "table" and values or {}
end
local function helicopterName(value)
    local name = AimCore.normalName(value)
    for _, token in ipairs({"helicopter", "heli", "rotorcraft", "blackhawk", "apache", "ah64", "uh60", "mi24", "ka52"}) do
        if string.find(name, token, 1, true) then return true end
    end
    return false
end
local function helicopterNode(instance)
    if not instance then return false end
    for _, flag in ipairs({"IsHelicopter", "IsHeli", "InHelicopter", "InHeli", "PilotingHeli"}) do
        if AimCore.neutralFlag(readValue(instance, flag)) == true then return true end
    end
    local values = {instance.Name}
    for _, key in ipairs({"VehicleType", "VehicleKind", "VehicleClass", "VehicleName", "VehicleId", "Kind", "Type", "kind", "type"}) do
        table.insert(values, tostring(readValue(instance, key) or ""))
    end
    for _, value in ipairs(values) do
        if helicopterName(value) then return true end
    end
    if instance:IsA("Model") then
        for _, name in ipairs({"MainRotor", "TailRotor", "RotorHub", "Rotor", "rotor", "RotorMain", "RotorTail"}) do
            if instance:FindFirstChild(name) then return true end
        end
    end
    local parent, depth = instance.Parent, 0
    while parent and parent ~= Workspace and depth < 2 do
        local name = AimCore.normalName(parent.Name)
        if name == "helis" or name == "helicopters" or name == "clienthelis" or name == "helimodels" then return true end
        parent, depth = parent.Parent, depth + 1
    end
    return false
end
local vehicleModels = setmetatable({}, {__mode = "k"})
trackVehicle = function(model)
    if not model or not model:IsA("Model") or model == player.Character or Players:GetPlayerFromCharacter(model) then return end
    local possible = helicopterName(model.Name) or readValue(model, "VehicleId") ~= nil or readValue(model, "VehicleID") ~= nil
    if not possible then
        for key, value in pairs(instanceAttributes(model)) do
            local name = AimCore.normalName(key)
            if (name == "kind" or name == "type" or name == "vehicletype" or name == "vehiclekind") and helicopterName(value) then possible = true end
        end
    end
    local parent, depth = model.Parent, 0
    while parent and parent ~= Workspace and depth < 3 and not possible do
        local name = AimCore.normalName(parent.Name)
        possible = helicopterName(name) or string.find(name, "vehicle", 1, true) ~= nil or string.find(name, "aircraft", 1, true) ~= nil
        parent, depth = parent.Parent, depth + 1
    end
    if possible then vehicleModels[model] = true end
end
VehicleESP = (function()
    local self = {records = {}, anchors = {}, pending = {}, queued = {}, waiting = {}, head = 1, queueTail = 0,
        active = {}, selected = {}, cursor = 1, nextSelection = 0, nextWaiting = 0, destroyed = false}
    local containers = {vehicles=true, clientvehicles=true, vehiclemodels=true, tanks=true, clienttanks=true,
        cars=true, clientcars=true, trucks=true, boats=true, helis=true, helicopters=true, clienthelis=true,
        aircraft=true, jets=true, vehiclefolder=true, clientboats=true, clienthelicopters=true,
        planes=true, clientplanes=true, clientaircraft=true, clientjets=true, apcs=true, ifvs=true,
        armoredvehicles=true, tankmodels=true, carmodels=true, truckmodels=true, boatmodels=true,
        helimodels=true, aircraftmodels=true, clientvehiclemodels=true}
    local rules = {
        {"TANK", {"tank", "mbt", "abrams", "leopard", "challenger", "t72", "t80", "t90"}},
        {"APC", {"apc", "ifv", "btr", "bmp", "bradley", "stryker", "mrap", "armored", "armoured"}},
        {"HELI", {"helicopter", "heli", "rotorcraft", "apache", "blackhawk", "ah64", "uh60", "mi24", "ka52"}},
        {"AIRCRAFT", {"aircraft", "airplane", "plane", "jet", "fighter", "bomber", "gunship"}},
        {"BOAT", {"gunboat", "boat", "ship", "patrolboat"}},
        {"TRUCK", {"truck", "lorry", "transport"}},
        {"CAR", {"humvee", "hmmwv", "jeep", "buggy", "pickup", "sedan", "car", "van"}},
    }
    local kindKeys = {"VehicleType", "VehicleKind", "VehicleClass", "VehicleName", "Kind", "Type", "kind", "type"}
    local function namedKind(value)
        local name = AimCore.normalName(value)
        local words = type(value)=="string" and string.lower(value) or ""
        for _, rule in ipairs(rules) do
            for _, token in ipairs(rule[2]) do
                local short = token=="car" or token=="van" or token=="jet" or token=="ship"
                local match = short and (words:match("%f[%a]"..token.."%f[%A]") or name:match("^"..token.."%d*$"))
                    or (not short and string.find(name, token, 1, true))
                if match then return rule[1] end
            end
        end
    end
    local function blocked(model)
        if not model or not (model:IsA("Model") or model:IsA("BasePart")) or model == effects or model:IsDescendantOf(effects)
            or model:FindFirstAncestorOfClass("Tool") then return true end
        local camera = Workspace.CurrentCamera
        if camera and model:IsDescendantOf(camera) then return true end
        local node, depth = model, 0
        while node and node ~= Workspace and depth < 8 do
            if node:IsA("Model") and Players:GetPlayerFromCharacter(node) then return true end
            local name = AimCore.normalName(node.Name)
            for _, token in ipairs({"preview", "spawner", "spawnpoint", "spawnpad", "template", "wreck", "debris", "projectile", "shell", "bullet", "watertank", "fueltank"}) do
                if string.find(name, token, 1, true) then return true end
            end
            node, depth = node.Parent, depth + 1
        end
        return model:FindFirstChildOfClass("Humanoid") ~= nil
            and (model:FindFirstChild("Head") ~= nil or model:FindFirstChild("HumanoidRootPart") ~= nil)
    end
    local function classify(model)
        if blocked(model) then return nil end
        local name = AimCore.normalName(model.Name)
        if containers[name] then return nil end
        for _, key in ipairs(kindKeys) do
            local kind = namedKind(readValue(model, key))
            if kind then return kind end
        end
        local kind = namedKind(model.Name)
        if kind then return kind end
        if name:match("^vehicle%d*$") then return "VEHICLE" end
        if model:IsA("Model") then
            if (model:FindFirstChild("Turret") or model:FindFirstChild("Cannon"))
                and (model:FindFirstChild("Hull") or model:FindFirstChild("Chassis") or model:FindFirstChild("Tracks")) then return "TANK" end
            if model:FindFirstChild("Wheels") and (model:FindFirstChild("Chassis") or model:FindFirstChild("Body")) then return "CAR" end
            if model:FindFirstChild("MainRotor") or model:FindFirstChild("TailRotor") then return "HELI" end
        end
        for _, flag in ipairs({"IsTank", "IsVehicle", "IsCar", "IsHelicopter"}) do
            if AimCore.neutralFlag(readValue(model, flag)) == true then
                return flag == "IsTank" and "TANK" or flag == "IsCar" and "CAR" or flag == "IsHelicopter" and "HELI" or "VEHICLE"
            end
        end
        if readValue(model, "VehicleId") ~= nil or readValue(model, "VehicleID") ~= nil then return "VEHICLE" end
        if model:FindFirstChildOfClass("VehicleSeat") then return "VEHICLE" end
        local parent = model.Parent
        if parent and containers[AimCore.normalName(parent.Name)] then
            return namedKind(parent.Name) or "VEHICLE"
        end
    end
    local function anchor(model)
        if model:IsA("BasePart") then return model end
        local primary = model.PrimaryPart
        if primary and primary:IsA("BasePart") and primary:IsDescendantOf(model) then return primary end
        for _, name in ipairs({"Chassis", "Hull", "Body", "Main", "Base", "Root", "Engine", "DriverSeat", "VehicleSeat"}) do
            local part = model:FindFirstChild(name)
            if part and part:IsA("BasePart") then return part end
        end
        -- Bounded breadth-first search, only when registering/changing a vehicle.
        local queue, index, visited = {{node=model, depth=0}}, 1, 0
        while index <= #queue and visited < 64 do
            local entry = queue[index]; index = index + 1
            for _, child in ipairs(entry.node:GetChildren()) do
                visited = visited + 1
                if child:IsA("BasePart") then return child end
                if entry.depth < 3 and (child:IsA("Model") or child:IsA("Folder")) then
                    queue[#queue+1] = {node=child,depth=entry.depth+1}
                end
                if visited >= 64 then break end
            end
        end
    end
    local function hide(entry)
        if entry.highlight then entry.highlight.Enabled = false end
        if entry.board then entry.board.Enabled = false end
    end
    function self:remove(model)
        self.waiting[model] = nil
        local entry = self.records[model]
        if not entry then return end
        if entry.highlight then entry.highlight:Destroy() end
        if entry.board then entry.board:Destroy() end
        entry.highlight, entry.board, entry.text = nil, nil, nil
        if entry.changed then entry.changed:Disconnect() end
        if entry.part then self.anchors[entry.part] = nil end
        self.records[model], self.selected[entry] = nil, nil
        self.nextSelection = 0
    end
    self.containerHints=setmetatable({},{__mode="k"})
    function self:partHint(item)
        local name=AimCore.normalName(item.Name)
        if name:match("^vehicle") or name:match("^tank") or name:match("^car%d*$") or name:match("^jeep")
            or name=="hull" or name=="chassis" or name:match("^helicopter") or name:match("^jet%d*$") or name:match("^boat") then return true end
        local parent=item.Parent
        if not parent then return false end
        if self.records[parent] or self.waiting[parent] or self.queued[parent] then return true end
        local hint=self.containerHints[parent]
        if hint==nil then hint=containers[AimCore.normalName(parent.Name)]==true;self.containerHints[parent]=hint end
        return hint
    end
    function self:consider(item)
        if self.destroyed or not item then return end
        local node = (item:IsA("Model") or item:IsA("BasePart")) and item or item:FindFirstAncestorOfClass("Model")
        local depth = 0
        while node and node ~= Workspace and depth < 6 do
            if (node:IsA("Model") or node:IsA("BasePart")) and not self.queued[node] then
                self.queued[node] = true
                self.queueTail = self.queueTail + 1
                self.pending[self.queueTail] = node
            end
            node, depth = node.Parent, depth + 1
        end
    end
    function self:register(candidate)
        if not candidate.Parent or not candidate:IsDescendantOf(Workspace) then self.waiting[candidate]=nil; return end
        local model, kind = candidate, classify(candidate)
        if not kind then self.waiting[candidate]=nil; return end
        local parent, depth = model.Parent, 0
        while parent and parent ~= Workspace and depth < 6 do
            if parent:IsA("Model") then
                local parentKind = classify(parent)
                if parentKind then model, kind = parent, parentKind end
            end
            parent, depth = parent.Parent, depth + 1
        end
        local part = anchor(model)
        if not part then self.waiting[model]=os.clock()+0.5; return end
        self.waiting[model]=nil
        for other in pairs(self.records) do
            if other ~= model and other:IsDescendantOf(model) then self:remove(other) end
        end
        local entry = self.records[model]
        if not entry then
            entry = {model=model}
            self.records[model] = entry
            entry.changed = model.AttributeChanged:Connect(function()
                if state.alive and not self.destroyed then self:consider(model); self.nextSelection=0 end
            end)
        end
        if entry.part and entry.part ~= part then self.anchors[entry.part] = nil end
        entry.part, entry.kind, entry.seats, entry.seatsUpdated = part, kind, nil, 0
        self.anchors[part] = entry
        local name = readValue(model, "VehicleName") or readValue(model, "DisplayName") or model.Name
        entry.name = type(name)=="string" and name:sub(1,64) or model.Name
        if entry.name:match("^%d+$") then entry.name = kind end
        entry.nextVisual, self.nextSelection = 0, 0
    end
    function self:removed(item)
        self:remove(item)
        local entry = self.anchors[item]
        if entry then
            hide(entry); self.anchors[item]=nil; entry.part=nil; self:consider(entry.model)
        end
    end
    local function alive(entry)
        local model = entry.model
        if not model.Parent then return false end
        for _, flag in ipairs({"Destroyed", "IsDestroyed", "Dead"}) do
            if AimCore.neutralFlag(readValue(model, flag)) == true then return false end
        end
        local health = tonumber(readValue(model,"Health")) or tonumber(readValue(model,"HP"))
        return not AimCore.finite(health) or health > 0
    end
    local function category(kind)
        if kind=="TANK" or kind=="APC" then return "vehicleTanks" end
        if kind=="HELI" or kind=="AIRCRAFT" then return "vehicleAir" end
        if kind=="BOAT" then return "vehicleBoats" end
        return "vehicleCars"
    end
    local function collectSeats(entry, now)
        local seats = entry.seats
        local stale = not seats or now >= (entry.seatsUpdated or 0)
        if not stale then
            for _, seat in ipairs(seats) do
                if not seat.Parent then stale = true; break end
            end
        end
        if not stale then return seats end
        local primary, secondary = {}, {}
        local queue, index, visited = {{node = entry.model, depth = 0}}, 1, 0
        while index <= #queue and visited < 128 do
            local nodeEntry = queue[index]; index = index + 1
            for _, child in ipairs(nodeEntry.node:GetChildren()) do
                visited = visited + 1
                if child:IsA("VehicleSeat") or (child:IsA("Seat") and string.find(AimCore.normalName(child.Name), "driver", 1, true)) then
                    primary[#primary + 1] = child
                elseif child:IsA("Seat") then
                    secondary[#secondary + 1] = child
                elseif nodeEntry.depth < 4 and (child:IsA("Model") or child:IsA("Folder")) then
                    queue[#queue + 1] = {node = child, depth = nodeEntry.depth + 1}
                end
                if visited >= 128 then break end
            end
        end
        for _, seat in ipairs(secondary) do primary[#primary + 1] = seat end
        entry.seats, entry.seatsUpdated = primary, now + 1.5
        return primary
    end
    local function relation(entry, mine, now)
        local theirs=teamInfo(entry)
        if theirs.neutral==true or mine.neutral==true then return "UNKNOWN" end
        local function compare(info)
            for _,key in ipairs({"id","faction","name","color"}) do
                local a,b=mine[key],info[key]
                if a~=nil and b~=nil and tostring(a)~="" and tostring(b)~="" and tostring(a)~="0" and tostring(b)~="0" then
                    return tostring(a)==tostring(b) and "ALLY" or "ENEMY"
                end
            end
        end
        local result=compare(theirs)
        if result then return result end
        for _, seat in ipairs(collectSeats(entry, now)) do
            local occupant = seat.Occupant
            if occupant and occupant.Health > 0 and occupant.Parent then
                local rider = Players:GetPlayerFromCharacter(occupant.Parent)
                if rider then
                    local info = teamInfo({owner = rider, model = entry.model})
                    if info.neutral ~= true then
                        local match = compare(info)
                        if match then return match end
                    end
                end
            end
        end
        for _,key in ipairs({"OwnerUserId","DriverUserId","PlayerUserId"}) do
            local id=tonumber(readValue(entry.model,key))
            if AimCore.finite(id) and id>0 then
                local owner=Players:GetPlayerByUserId(id)
                if owner then
                    local info=teamInfo({owner=owner,model=entry.model})
                    if info.neutral~=true then return compare(info) or "UNKNOWN" end
                end
            end
        end
        return "UNKNOWN"
    end
    function self:refreshPalette()
        local signature=config.vehicleColor..config.vehicleAllyColor..config.vehicleEnemyColor
        if signature~=self.paletteSignature then
            self.paletteSignature=signature
            self.unknownColor=Color3.fromRGB(AimCore.hexChannels(config.vehicleColor))
            self.allyColor=Color3.fromRGB(AimCore.hexChannels(config.vehicleAllyColor))
            self.enemyColor=Color3.fromRGB(AimCore.hexChannels(config.vehicleEnemyColor))
        end
    end
    function self:color(entry)
        if config.vehicleTeamColors and entry.relation=="ALLY" then return self.allyColor end
        if config.vehicleTeamColors and entry.relation=="ENEMY" then return self.enemyColor end
        return self.unknownColor
    end
    function self:draw(entry, color)
        local part=entry.part
        if not part or not part.Parent then hide(entry);return end
        local near=not config.vehicleAdaptive or entry.distance<=config.vehicleNearDistance
        entry.near=near
        if near then
            if not entry.highlight then
                entry.highlight=Instance.new("Highlight")
                entry.highlight.Name,entry.highlight.DepthMode="VehicleESP",Enum.HighlightDepthMode.AlwaysOnTop
                entry.highlight.Adornee,entry.highlight.Parent=entry.model,effects
            end
            if entry.color~=color or entry.fill~=config.vehicleFill then
                entry.color,entry.fill=color,config.vehicleFill
                entry.highlight.FillColor,entry.highlight.OutlineColor=color,color
                entry.highlight.FillTransparency,entry.highlight.OutlineTransparency=1-config.vehicleFill,0.05
            end
            entry.highlight.Enabled=true
        elseif entry.highlight then entry.highlight.Enabled=false end
        local needsBoard=not near or config.vehicleNames
        if needsBoard and not entry.board then
            entry.board=Instance.new("BillboardGui")
            entry.board.Name,entry.board.AlwaysOnTop,entry.board.Parent="VehicleDetails",true,effects
            entry.text=Instance.new("TextLabel")
            entry.text.BackgroundTransparency,entry.text.Font,entry.text.TextStrokeTransparency=1,Enum.Font.GothamBold,0.25
            entry.text.Parent=entry.board
            entry.dot=Instance.new("Frame")
            entry.dot.Name,entry.dot.AnchorPoint="VehiclePoint",Vector2.new(0.5,0.5)
            entry.dot.Position,entry.dot.Size=UDim2.new(0.5,0,0,5),UDim2.fromOffset(6,6)
            entry.dot.BorderSizePixel,entry.dot.Parent=0,entry.board
            Instance.new("UICorner",entry.dot).CornerRadius=UDim.new(1,0)
        end
        if entry.board then
            entry.board.Enabled,entry.board.Adornee,entry.board.MaxDistance=needsBoard,part,config.vehicleDistance
            entry.board.Size=near and UDim2.fromOffset(240,36) or UDim2.fromOffset(120,26)
            entry.board.StudsOffsetWorldSpace=Vector3.new(0,math.min(32,part.Size.Y*0.5+3),0)
            entry.dot.Visible,entry.dot.BackgroundColor3=not near,color
            entry.text.Visible=config.vehicleNames
            entry.text.Position=near and UDim2.fromOffset(0,0) or UDim2.fromOffset(0,10)
            entry.text.Size=near and UDim2.fromScale(1,1) or UDim2.new(1,0,0,16)
            entry.text.TextSize=near and 11 or 9
            if config.vehicleNames then
                local distance=math.floor(entry.distance+0.5).." studs"
                local title=entry.name==entry.kind and entry.kind or entry.kind.." | "..entry.name
                local text=near and (title.."\n"..distance) or (entry.kind.." "..distance)
                if entry.text.Text~=text then entry.text.Text=text end
                entry.text.TextColor3=color
            end
        end
    end
    self.toast = Instance.new("TextLabel")
    self.toast.Name, self.toast.AnchorPoint, self.toast.Position = "VehicleESPNotice", Vector2.new(0.5,1), UDim2.new(0.5,0,1,-42)
    self.toast.Size, self.toast.BackgroundColor3, self.toast.BackgroundTransparency = UDim2.fromOffset(226,28), Color3.fromRGB(12,17,28), 0.1
    self.toast.BorderSizePixel, self.toast.Font, self.toast.TextSize = 0, Enum.Font.GothamBold, 11
    self.toast.Visible, self.toast.ZIndex, self.toast.Parent = false, 12, gui
    Instance.new("UICorner", self.toast).CornerRadius = UDim.new(0,6)
    function self:setEnabled(enabled)
        config.vehicleESP = enabled == true
        self.nextSelection = 0
        if not config.vehicleESP then
            for _, entry in pairs(self.records) do hide(entry) end
            table.clear(self.active); table.clear(self.selected)
            state.vehicleCount = 0
        end
        self.toast.Text = config.vehicleESP and "VEHICLE ESP: ON  /  Delete" or "VEHICLE ESP: OFF  /  Delete"
        self.toast.TextColor3 = config.vehicleESP and Color3.fromRGB(AimCore.hexChannels(config.vehicleColor)) or UI.colors.muted
        self.toast.Visible, self.noticeUntil = true, os.clock()+1.5
    end
    function self:step(camera, now)
        if self.destroyed then return end
        if self.noticeUntil and now >= self.noticeUntil then self.toast.Visible=false; self.noticeUntil=nil end
        if now>=self.nextWaiting then
            self.nextWaiting=now+0.25
            local retries=0
            for model,due in pairs(self.waiting) do
                if not model.Parent then self.waiting[model]=nil
                elseif now>=due then
                    self.waiting[model]=now+0.5;self:consider(model);retries=retries+1
                    if retries>=4 then break end
                end
            end
        end
        local started, work = os.clock(), 0
        while self.head <= self.queueTail and work < 8 do
            local model = self.pending[self.head]
            self.pending[self.head], self.head = nil, self.head+1
            self.queued[model] = nil
            self:register(model)
            work = work+1
            if os.clock()-started >= 0.0015 then break end
        end
        if self.head > self.queueTail then table.clear(self.pending); self.head,self.queueTail=1,0 end
        if not config.vehicleESP or not camera then
            if #self.active>0 then
                for _,entry in ipairs(self.active) do hide(entry) end
                table.clear(self.active);table.clear(self.selected)
            end
            state.vehicleCount = 0
            return
        end
        if now >= self.nextSelection then
            self.nextSelection = now+0.25
            local ranked = {}
            local mine=localTeam()
            local detected=0
            for model,entry in pairs(self.records) do
                if not model.Parent then self:remove(model)
                elseif alive(entry) then
                    detected=detected+1
                    if not entry.part or not entry.part.Parent then self:consider(model)
                    else
                        entry.distance=(entry.part.Position-camera.CFrame.Position).Magnitude
                        if entry.distance<=config.vehicleDistance and config[category(entry.kind)] then
                            local team=relation(entry,mine,now)
                            local near=not config.vehicleAdaptive or entry.distance<=config.vehicleNearDistance
                            if entry.relation~=team or entry.near~=near then entry.nextVisual=0 end
                            entry.relation=team
                            ranked[#ranked+1]=entry
                        end
                    end
                end
            end
            table.sort(ranked,function(a,b)
                if a.distance~=b.distance then return a.distance<b.distance end
                return a.name<b.name
            end)
            local selected={}
            for index=1,math.min(#ranked,math.floor(config.vehicleMaxTargets)) do selected[ranked[index]]=true end
            for entry in pairs(self.selected) do if not selected[entry] then hide(entry) end end
            table.clear(self.active)
            for index=1,math.min(#ranked,math.floor(config.vehicleMaxTargets)) do self.active[index]=ranked[index] end
            self.selected=selected
            self.cursor=#self.active>0 and ((self.cursor-1)%#self.active+1) or 1
            state.vehicleCount,state.vehicleDetected=#self.active,detected
        end
        self:refreshPalette()
        local processed, checked, visualStart = 0, 0, os.clock()
        while #self.active>0 and checked<#self.active and processed<2 do
            local entry=self.active[self.cursor]
            self.cursor=self.cursor%#self.active+1
            checked=checked+1
            if self.records[entry.model]~=entry then hide(entry)
            elseif now >= (entry.nextVisual or 0) then
                entry.nextVisual=now+((config.vehicleAdaptive and entry.distance>config.vehicleNearDistance) and 0.4 or 0.1)
                self:draw(entry,self:color(entry))
                processed=processed+1
            end
            if os.clock()-visualStart>=0.001 then break end
        end
    end
    function self:destroy()
        if self.destroyed then return end
        self.destroyed=true
        for model in pairs(self.records) do self:remove(model) end
        self.toast:Destroy()
        table.clear(self.pending);table.clear(self.queued);table.clear(self.waiting);table.clear(self.active);table.clear(self.selected);table.clear(self.anchors)
    end
    runtime.vehicleESPController=self
    self.toast.Text="VOXEL WARS v21  /  Delete: vehicles"
    self.toast.TextColor3=UI.colors.muted
    self.toast.Visible,self.noticeUntil=true,os.clock()+2
    return self
end)()



local nextVehicleSearch = 0
local function findVehicleIds(ids, allowAny)
    if next(ids) == nil then return nil end
    local now = os.clock()
    if now >= nextVehicleSearch then
        nextVehicleSearch = now + 2
        local queue, visited, cursor = {{node = Workspace, depth = 0}}, 0, 1
        while cursor <= #queue and visited < 500 do
            local entry = queue[cursor];cursor = cursor + 1
            for _, child in ipairs(entry.node:GetChildren()) do
                visited = visited + 1
                if child:IsA("Model") then trackVehicle(child) end
                local name = AimCore.normalName(child.Name)
                local container = helicopterName(name) or string.find(name, "vehicle", 1, true)
                    or string.find(name, "aircraft", 1, true) or entry.depth > 0
                if entry.depth < 3 and container and (child:IsA("Model") or child:IsA("Folder")) then
                    table.insert(queue, {node = child, depth = entry.depth + 1})
                end
                if visited >= 500 then break end
            end
        end
    end
    for model in pairs(vehicleModels) do
        if not model.Parent then vehicleModels[model] = nil
        elseif allowAny or helicopterNode(model) then
            local matched = ids[tostring(model.Name)]
            for key, value in pairs(instanceAttributes(model)) do
                local name = AimCore.normalName(key)
                if name == "id" or name == "vehicleid" or name == "heliid" or name == "helicopterid" then
                    if ids[tostring(value)] then matched = true end
                end
            end
            for id in pairs(ids) do
                local name = AimCore.normalName(model.Name)
                if name == "heli" .. id or name == "vehicle" .. id or name == "helicopter" .. id then matched = true end
            end
            if matched then return model end
        end
    end
    return nil
end
local function helicopterContext(character, humanoid, seat, allowAny)
    local subjects, ids, strongHeli = {player}, {}, false
    if character then table.insert(subjects, character) end
    if humanoid then table.insert(subjects, humanoid) end
    for _, subject in ipairs(subjects) do
        local values = instanceAttributes(subject)
        for _, key in ipairs({"RidingVehicle", "Riding", "VehicleId", "VehicleID", "CurrentVehicle", "CurrentVehicleId", "HeliId", "HelicopterId", "VehicleSeat"}) do
            local value = readValue(subject, key)
            if value ~= nil then values[key] = value end
        end
        for key, value in pairs(values) do
            local name = AimCore.normalName(key)
            local riding = (string.find(name, "riding", 1, true) or string.find(name, "vehicle", 1, true)
                or name == "heliid" or name == "helicopterid") and not string.find(name, "seat", 1, true)
            local scalarId = (type(value) == "number" and value > 0)
                or (type(value) == "string" and value ~= "" and value ~= "0" and value ~= "false")
            if riding and scalarId then ids[tostring(value)] = true end
            if type(value) == "string" and (riding or string.find(name, "seat", 1, true)) then
                local id = string.match(value, "^%s*(%d+)%s*[:|,/]%s*%d+%s*$")
                if id then ids[id] = true end
            end
            local heliKey = name == "heliid" or name == "helicopterid" or name == "currentheli" or name == "ridingheli"
            if heliKey and scalarId then strongHeli = true end
        end
    end
    local vehicle = findVehicleIds(ids, allowAny)
    if vehicle then return true, vehicle, "Riding vehicle ID" end
    local node, steps = seat, 0
    while node and node ~= Workspace and steps < 8 do
        if helicopterNode(node) then
            return true, node:IsA("Model") and node or node:FindFirstAncestorOfClass("Model") or node, "Seat hierarchy"
        end
        node, steps = node.Parent, steps + 1
    end
    local camera = Workspace.CurrentCamera
    node, steps = camera and camera.CameraSubject, 0
    while typeof(node) == "Instance" and node ~= Workspace and steps < 6 do
        if node:IsA("Model") and node ~= character and not Players:GetPlayerFromCharacter(node) and helicopterNode(node) then
            return true, node, "Camera subject"
        end
        node, steps = node.Parent, steps + 1
    end
    for _, subject in ipairs(subjects) do
        if subject then
            for _, flag in ipairs({"InHelicopter", "InHeli", "PilotingHeli"}) do
                if AimCore.neutralFlag(readValue(subject, flag)) == true then return true, seat and seat.Parent, "Helicopter flag" end
            end
            for _, key in ipairs({"CurrentVehicle", "VehicleModel", "Vehicle", "VehicleType", "VehicleKind", "RidingVehicle", "VehicleSeat", "SeatPart", "CurrentSeat"}) do
                local value = readValue(subject, key)
                if typeof(value) == "Instance" and helicopterNode(value) then return true, value, "Vehicle reference" end
                if typeof(value) == "Instance" then
                    local model = value:FindFirstAncestorOfClass("Model")
                    if model and helicopterNode(model) then return true, model, "Seat reference" end
                end
                local name = AimCore.normalName(value)
                if string.find(name, "heli", 1, true) or string.find(name, "rotorcraft", 1, true) then return true, seat and seat.Parent, "Vehicle type" end
            end
        end
    end
    if strongHeli then return true, nil, "Helicopter ID" end
    return false, nil, next(ids) and "Vehicle ID unresolved" or "No helicopter state"
end
local aimContextCache
local function aimContext()
    local character = player.Character
    local humanoid = character and character:FindFirstChildOfClass("Humanoid")
    local tool = character and character:FindFirstChildOfClass("Tool")
    local seat = humanoid and humanoid.SeatPart
    local now = os.clock()
    local cache = aimContextCache
    if cache and cache.character == character and cache.tool == tool and cache.seat == seat
        and cache.mode == config.aimMode and cache.gunsOnly == config.firearmsOnly
        and cache.baseBind == config.aimBind and now < cache.expires then return cache end
    local context = {character = character, tool = tool, seat = seat, mode = config.aimMode,
        gunsOnly = config.firearmsOnly, baseBind = config.aimBind, expires = now + 0.15,
        kind = "INFANTRY", bind = config.aimBind, allowed = false, label = "On foot"}
    local excluded = excludedEquipment(tool)
    local subjects = {player}
    if character then table.insert(subjects, character) end
    for _, subject in ipairs(subjects) do
        if subject then
            for _, flag in ipairs({"UsingAirstrike", "AirstrikeTargeting", "InAirstrike", "RocketTargeting"}) do
                if AimCore.neutralFlag(readValue(subject, flag)) == true then excluded = "SUPPORT" end
            end
        end
    end
    if config.aimMode == "OFF" then
        context.kind, context.reason = "OFF", "Aim mode off"
    elseif excluded then
        context.kind, context.reason = "BLOCKED", "Excluded: " .. (tool and tool.Name or excluded)
    else
        local heli, vehicle, detection = helicopterContext(character, humanoid, seat, config.aimMode == "HELI")
        context.detection = detection
        if config.aimMode == "HELI" or (config.aimMode == "AUTO" and heli) then
            vehicle = vehicle or (seat and (seat:FindFirstAncestorOfClass("Model") or seat.Parent))
            context.kind, context.bind, context.allowed, context.vehicle, context.label = "HELICOPTER", "MouseButton1", true, vehicle, "Helicopter"
        elseif tool and (not config.firearmsOnly or firearm(tool)) then
            context.allowed = true
        else context.reason = tool and "Not a firearm: " .. tool.Name or "Equip a firearm" end
    end
    if cache and (cache.kind ~= context.kind or cache.bind ~= context.bind or cache.tool ~= tool
        or cache.vehicle ~= context.vehicle or cache.allowed ~= context.allowed) then
        state.manualReleased, state.mouseWindow, state.mouseX, state.mouseY = false, nil, 0, 0
        dropLock()
    end
    aimContextCache, state.aimContext, state.activeBind = context, context, context.bind
    local bind = context.bind == "MouseButton1" and "LMB" or context.bind == "MouseButton2" and "RMB" or context.bind
    UI.footer.Text = context.allowed and ("Hold " .. bind .. "  /  " .. context.label .. "  /  Insert: menu")
        or "Aim paused  /  Insert: menu"
    return context
end
local function cameraControlAllowed()
    state.controlReason = nil
    if not state.focused then state.controlReason = "Window unfocused"; return false end
    if state.binding then state.controlReason = "Key binding in progress"; return false end
    if panel.Visible then state.controlReason = "Close menu with Insert"; return false end
    if Input:GetFocusedTextBox() ~= nil then state.controlReason = "Text input focused"; return false end
    local character = player.Character
    local humanoid = character and character:FindFirstChildOfClass("Humanoid")
    local camera = Workspace.CurrentCamera
    local context = aimContext()
    if not context.allowed then state.controlReason = context.reason or "Aim unavailable"; return false end
    if not camera then state.controlReason = "No camera"; return false end
    -- Flight avatars may be absent/parked/dead; the helicopter camera is the aim origin.
    if context.kind == "HELICOPTER" then return true end
    if not humanoid or humanoid.Health <= 0 then state.controlReason = "No live on-foot character"; return false end
    if camera.CameraType ~= nil and camera.CameraType ~= Enum.CameraType.Custom then
        state.controlReason = "On-foot camera unavailable"; return false
    end
    return true
end
local function aimKeyDown()
    local bind = aimContext().bind
    if string.sub(bind, 1, 11) == "MouseButton" then
        return Input:IsMouseButtonPressed(Enum.UserInputType[bind])
    end
    return Input:IsKeyDown(Enum.KeyCode[bind])
end
local function heldAim()
    return config.aim and not state.manualReleased and cameraControlAllowed() and aimKeyDown()
end
local function clearManualGesture()
    state.mouseWindow, state.mouseX, state.mouseY = nil, 0, 0
end

local combatHUD = Instance.new("Frame")
combatHUD.Name, combatHUD.Size, combatHUD.BackgroundColor3 = "CombatHUD", UDim2.fromOffset(268, 48), Color3.fromRGB(10, 12, 19)
combatHUD.BackgroundTransparency, combatHUD.BorderSizePixel, combatHUD.Visible, combatHUD.ZIndex, combatHUD.Parent = 1, 0, false, 10, gui
Instance.new("UICorner", combatHUD).CornerRadius = UDim.new(0, 8)
local hudBorder = Instance.new("UIStroke", combatHUD)
hudBorder.Thickness, hudBorder.Transparency = 1, 1
local hudAccent = Instance.new("Frame")
hudAccent.Name, hudAccent.Position, hudAccent.Size = "StatusAccent", UDim2.fromOffset(0, 8), UDim2.fromOffset(3, 32)
hudAccent.BorderSizePixel, hudAccent.ZIndex, hudAccent.Parent = 0, 11, combatHUD
Instance.new("UICorner", hudAccent).CornerRadius = UDim.new(0, 2)
local function hudLabel(name, y, height, size)
    local text = Instance.new("TextLabel")
    text.Name, text.Position, text.Size = name, UDim2.fromOffset(13, y), UDim2.fromOffset(243, height)
    text.BackgroundTransparency, text.TextSize, text.Font, text.ZIndex = 1, size, Enum.Font.Gotham, 11
    text.TextXAlignment, text.TextTruncate, text.Parent = Enum.TextXAlignment.Left, Enum.TextTruncate.AtEnd, combatHUD
    return text
end
local hudTitle, hudDetails = hudLabel("HUDStatus", 5, 20, 12), hudLabel("HUDDetails", 25, 16, 10)
hudTitle.Font = Enum.Font.GothamBold
local function updateCombatHUD(context, dt)
    local pressed = aimKeyDown()
    local excludedFire = not context.allowed and Input:IsMouseButtonPressed(Enum.UserInputType.MouseButton1)
    local show = config.compactHUD and not panel.Visible and state.focused and (pressed or state.manualReleased or excludedFire)
    local opacity = state.hudOpacity or 0
    opacity = opacity + ((show and 1 or 0) - opacity) * (1 - math.exp(-16 * math.min(dt, 0.1)))
    if not config.compactHUD or panel.Visible then opacity = 0 end
    state.hudOpacity, combatHUD.Visible = opacity, opacity > 0.02
    if opacity <= 0.02 then return end
    local now = os.clock()
    if now < (state.nextHUDText or 0) and state.hudAnchor == config.hudAnchor
        and state.hudShow == show and state.hudLock == state.lock
        and state.hudManual == state.manualReleased and state.hudAllowed == context.allowed then
        combatHUD.BackgroundTransparency, hudBorder.Transparency = 1 - 0.9 * opacity, 1 - 0.35 * opacity
        hudTitle.TextTransparency, hudDetails.TextTransparency, hudAccent.BackgroundTransparency = 1 - opacity, 1 - opacity, 1 - opacity
        return
    end
    state.nextHUDText, state.hudAnchor = now + 0.1, config.hudAnchor
    state.hudShow, state.hudLock, state.hudManual, state.hudAllowed = show, state.lock, state.manualReleased, context.allowed
    if config.hudAnchor == "RIGHT" then combatHUD.Position = UDim2.new(1, -292, 0, 104)
    elseif config.hudAnchor == "BOTTOM" then combatHUD.Position = UDim2.new(0.5, -134, 1, -112)
    else combatHUD.Position = UDim2.fromOffset(24, 104) end
    local bind = context.bind == "MouseButton1" and "LMB" or context.bind == "MouseButton2" and "RMB" or context.bind
    local color, title, detail = visibleColor, "SEARCHING", bind .. "  /  " .. context.label .. "  /  ESP " .. (state.visualCount or 0)
    if not config.aim then color, title, detail = UI.colors.muted, "AIM OFF", "Enable aim in the menu"
    elseif state.manualReleased then color, title, detail = Color3.fromRGB(235, 182, 105), "MANUAL CONTROL", "Release " .. bind .. " to resume"
    elseif not context.allowed then color, title, detail = hiddenColor, "AIM PAUSED", context.reason or "Equipment excluded"
    elseif state.controlReason then color, title, detail = UI.colors.muted, "AIM PAUSED", state.controlReason
    elseif state.lock then
        color, title = lockedColor, "TARGET LOCKED"
        detail = bind .. "  /  Lead " .. math.floor(state.leadTime * 1000 + 0.5) .. " ms  /  ESP " .. (state.visualCount or 0)
    end
    hudTitle.Text, hudDetails.Text, hudTitle.TextColor3 = title, detail, color
    hudDetails.TextColor3, hudAccent.BackgroundColor3, hudBorder.Color = Color3.fromRGB(177, 185, 206), color, color
    combatHUD.BackgroundTransparency, hudBorder.Transparency = 1 - 0.9 * opacity, 1 - 0.35 * opacity
    hudTitle.TextTransparency, hudDetails.TextTransparency, hudAccent.BackgroundTransparency = 1 - opacity, 1 - opacity, 1 - opacity
end

local nextFlightDiagnostic = 0
local function flightDiagnostic(context, now)
    -- Opt-in only: executor file RPCs can stall the entire client.
    if not runtime.flightDiagnostics then return end
    if type(writefile) ~= "function" or now < nextFlightDiagnostic then return end
    if not Input:IsMouseButtonPressed(Enum.UserInputType.MouseButton1) then return end
    if context.kind ~= "HELICOPTER" and (context.allowed or config.aimMode ~= "AUTO") then return end
    nextFlightDiagnostic = now + 3
    local function attributes(instance)
        local result = {}
        for key, value in pairs(instanceAttributes(instance)) do
            local name = AimCore.normalName(key)
            if string.find(name, "vehicle", 1, true) or string.find(name, "riding", 1, true)
                or string.find(name, "seat", 1, true) or string.find(name, "heli", 1, true)
                or name == "kind" or name == "type" or name == "id" then
                if type(value) == "number" or type(value) == "boolean" or type(value) == "string" then result[key] = value end
            end
        end
        return result
    end
    local camera, character = Workspace.CurrentCamera, player.Character
    local humanoid = character and character:FindFirstChildOfClass("Humanoid")
    local data = {version = 21, time = os.time(), mode = config.aimMode, context = context.kind,
        allowed = context.allowed, detection = context.detection, reason = context.reason,
        controlReason = state.controlReason, status = state.lockStatus, bind = context.bind,
        focused = state.focused, menuOpen = panel.Visible, manualPaused = state.manualReleased == true,
        characterPresent = character ~= nil, health = humanoid and humanoid.Health,
        seat = humanoid and humanoid.SeatPart and humanoid.SeatPart.Name,
        cameraType = camera and tostring(camera.CameraType),
        vehicle = context.vehicle and context.vehicle.Name, hasTarget = state.lock ~= nil,
        players = state.humans, bots = state.bots,
        playerAttributes = attributes(player), characterAttributes = attributes(character),
        vehicleAttributes = attributes(context.vehicle)}
    if not context.vehicle then
        data.vehicleCandidates = {}
        for model in pairs(vehicleModels) do
            if model.Parent and #data.vehicleCandidates < 16 then
                table.insert(data.vehicleCandidates, {name = model.Name, attributes = attributes(model)})
            end
        end
    end
    task.defer(function()
        if state.alive then pcall(function() writefile("voxel_wars_flight_status.json", HttpService:JSONEncode(data)) end) end
    end)
end

local function unwatchPlayer(other)
    Friends.dirty = true
    disconnectAll(playerConnections[other])
    playerConnections[other] = nil
    -- Character may already be nil on departure; remove every owned record.
    for model, record in pairs(registry) do
        if record.owner == other then
            retiredCharacters[model] = true
            removeModel(model)
        end
    end
end
local function watchPlayer(other)
    Friends.dirty = true
    if not state.alive or playerConnections[other] then return end
    local bucket = {}
    playerConnections[other] = bucket
    table.insert(bucket, other.CharacterAdded:Connect(function(model)
        if state.alive and playerConnections[other] == bucket then
            retiredCharacters[model] = nil
            registerModel(model, other)
        end
    end))
    table.insert(bucket, other.CharacterRemoving:Connect(function(model)
        retiredCharacters[model] = true
        removeModel(model)
    end))
    if other.Character then
        retiredCharacters[other.Character] = nil
        registerModel(other.Character, other)
    end
end
for _, other in ipairs(Players:GetPlayers()) do watchPlayer(other) end
connect(Players.PlayerAdded, watchPlayer)
connect(Players.PlayerRemoving, unwatchPlayer)
connect(Workspace.DescendantAdded, function(item)
    if item:IsA("VehicleSeat") or item:IsA("Seat") or (item:IsA("BasePart") and
        (item.Name=="Chassis" or item.Name=="Hull" or item.Name=="Body" or item.Name=="Engine" or item.Name=="DriverSeat"))
        or item:IsA("ValueBase") or (item:IsA("BasePart") and VehicleESP:partHint(item)) then VehicleESP:consider(item) end
    if item:IsA("Humanoid") then registerModel(item.Parent)
    elseif item:IsA("Model") then registerModel(item)
    elseif item:IsA("BasePart") and (item.Name == "Head" or item.Name == "head"
        or item.Name == "HumanoidRootPart" or item.Name == "Root") then
        local model = item:FindFirstAncestorOfClass("Model")
        if model then registerModel(model) end
    end
end)
connect(Workspace.DescendantRemoving, function(item)
    VehicleESP:removed(item)
    if registry[item] then removeModel(item) end
end)

-- One incremental scan. New rigs are handled by DescendantAdded afterward.
task.defer(function()
    local stack, work = {Workspace}, 0
    while state.alive and #stack > 0 do
        local container = table.remove(stack)
        for _, child in ipairs(container:GetChildren()) do
            if child:IsA("Model") or child:IsA("Folder") then
                if child:IsA("Model") then registerModel(child) end
                table.insert(stack, child)
            elseif child:IsA("BasePart") and VehicleESP:partHint(child) then
                VehicleESP:consider(child)
            end
            work = work + 1
            if work % 200 == 0 then task.wait(); if not state.alive then return end end
        end
    end
end)

local Compass = (function()
    local createCompass = (function()
-- Native Roblox compass. This file returns createCompass(options).
-- Required: options.gui (ScreenGui), options.registry (model -> record),
-- options.bodyParts(model) -> head, root.
-- Optional: config, panel, state, isFriend(record), friendColor, getFriendColor().
-- Contacts: {model, order, allowedFrame, friendFrame, enemyFrame, displayDistance}.
-- compass:update(camera, contacts, os.clock()) draws a frame; compass:destroy() removes it.
-- No input hooks, automatic render connections, file IO, downloads or world scans.

local function createCompass(options)
    assert(type(options) == "table", "createCompass: options table required")
    local gui = assert(options.gui, "createCompass: options.gui required")
    local registry = assert(options.registry, "createCompass: options.registry required")
    assert(type(registry) == "table", "createCompass: registry must be a table")
    local bodyParts = options.bodyParts
    assert(type(bodyParts) == "function", "createCompass: bodyParts(model) callback required")
    local config = options.config or {}
    assert(type(config) == "table", "createCompass: config must be a table")

    local defaults = {compass = true, compassEnemies = true, compassFriends = true,
        compassSpan = 180, compassMaxDots = 24, compassWidth = 520, compassTop = 18,
        compassOpacity = 0.82, maxDistance = 2500}
    local limits = {compassSpan = {90, 360}, compassMaxDots = {4, 40}, compassWidth = {320, 840},
        compassTop = {8, 120}, compassOpacity = {0.25, 1}, maxDistance = {1, 100000}}
    -- Settings can be changed live from a menu, so numbers are clamped on every read too.
    local function setting(key)
        local value, limit = config[key], limits[key]
        if type(value) ~= "number" or value ~= value then value = defaults[key] end
        return math.max(limit[1], math.min(limit[2], value))
    end
    for key, value in pairs(defaults) do if config[key] == nil then config[key] = value end end
    for key in pairs(limits) do config[key] = setting(key) end
    config.compassMaxDots = math.floor(config.compassMaxDots)

    local panel = options.panel or {Visible = false}
    local state = options.state or {}
    local isFriend = options.isFriend or function(record) return record.friendFrame == true end
    assert(type(isFriend) == "function", "createCompass: isFriend must be a function")
    local friendColor = options.friendColor or Color3.fromRGB(185, 109, 255)
    local getFriendColor = options.getFriendColor
    assert(getFriendColor == nil or type(getFriendColor) == "function", "createCompass: getFriendColor must be a function")

    local ink = Color3.fromRGB(236, 240, 247)
    local muted = Color3.fromRGB(132, 145, 168)
    local accent = Color3.fromRGB(255, 206, 120)
    local hostile = Color3.fromRGB(255, 92, 108)
    local glass = Color3.fromRGB(9, 12, 19)
    local hostileHex = hostile:ToHex()
    local TRACK_LIMIT = 128 -- nearest contacts followed per frame

    local self = {nextTargets = 0, heading = 0, targets = {}, ticks = {}, dots = {},
        dotCorners = {}, dotStrokes = {}, dotBadges = {}, markers = {}, config = config,
        sectors = {"N", "NE", "E", "SE", "S", "SW", "W", "NW"}}
    local kinds = {} -- record -> true for a friend, false for an enemy
    local sortLock, lastLock = nil, nil

    -- Cache properties owned by this widget: unchanged draws need no native property reads.
    local propertyCache = {}
    local function create(class, parent, properties)
        local item = Instance.new(class)
        local cached = {}
        for key, value in pairs(properties) do item[key], cached[key] = value, value end
        propertyCache[item] = cached
        item.Parent = parent
        return item
    end
    local function set(item, key, value)
        local cached = propertyCache[item]
        if cached[key] ~= value then item[key], cached[key] = value, value end
    end
    local function label(parent, name, size, properties)
        properties.Name, properties.TextSize = name, size
        properties.BackgroundTransparency = 1
        properties.Font = properties.Font or Enum.Font.GothamMedium
        properties.TextColor3 = properties.TextColor3 or ink
        properties.ZIndex = properties.ZIndex or 7
        return create("TextLabel", parent, properties)
    end
    local function fadeEdges(parent, inset)
        return create("UIGradient", parent, {Transparency = NumberSequence.new({
            NumberSequenceKeypoint.new(0, 1), NumberSequenceKeypoint.new(inset, 0),
            NumberSequenceKeypoint.new(1 - inset, 0), NumberSequenceKeypoint.new(1, 1)})})
    end

    -- Layout, 76 px tall: heading badge on top, degree scale, then the contact rail.
    self.root = create("Frame", gui, {Name = "HeadingCompass", AnchorPoint = Vector2.new(0.5, 0),
        Position = UDim2.new(0.5, 0, 0, config.compassTop), Size = UDim2.fromOffset(config.compassWidth, 76),
        BackgroundTransparency = 1, BorderSizePixel = 0, ZIndex = 5})
    self.shell = create("Frame", self.root, {Name = "CompassGlass", Position = UDim2.fromOffset(0, 10),
        Size = UDim2.new(1, 0, 1, -10), BackgroundColor3 = glass,
        BackgroundTransparency = 1 - config.compassOpacity, BorderSizePixel = 0, ZIndex = 5})
    fadeEdges(self.shell, 0.1)

    self.enemyLabel = label(self.root, "EnemyCount", 10, {Position = UDim2.fromOffset(14, 12),
        Size = UDim2.fromOffset(120, 14), Text = "", RichText = true, TextColor3 = muted,
        TextXAlignment = Enum.TextXAlignment.Left})
    self.friendLabel = label(self.root, "FriendCount", 10, {AnchorPoint = Vector2.new(1, 0),
        Position = UDim2.new(1, -14, 0, 12), Size = UDim2.fromOffset(120, 14), Text = "", RichText = true,
        TextColor3 = muted, TextXAlignment = Enum.TextXAlignment.Right})

    self.badge = create("Frame", self.root, {Name = "HeadingBadge", AnchorPoint = Vector2.new(0.5, 0),
        Position = UDim2.new(0.5, 0, 0, 0), Size = UDim2.fromOffset(92, 22),
        BackgroundColor3 = glass, BackgroundTransparency = 0.05, BorderSizePixel = 0, ZIndex = 8})
    create("UICorner", self.badge, {CornerRadius = UDim.new(0, 4)})
    create("UIStroke", self.badge, {Color = accent, Thickness = 1, Transparency = 0.7})
    self.sectorLabel = label(self.badge, "Cardinal", 12, {Size = UDim2.new(0.5, -3, 1, 0), Text = "N",
        Font = Enum.Font.GothamBold, TextColor3 = accent, TextXAlignment = Enum.TextXAlignment.Right, ZIndex = 9})
    self.headingLabel = label(self.badge, "Degrees", 14, {Position = UDim2.new(0.5, 3, 0, 0),
        Size = UDim2.new(0.5, -3, 1, 0), Text = "000°", Font = Enum.Font.GothamBold,
        TextXAlignment = Enum.TextXAlignment.Left, ZIndex = 9})
    -- The badge covers the top half of this square, the rest reads as a caret.
    create("Frame", self.root, {Name = "HeadingPointer", AnchorPoint = Vector2.new(0.5, 0.5),
        Position = UDim2.new(0.5, 0, 0, 22), Size = UDim2.fromOffset(6, 6), Rotation = 45,
        BackgroundColor3 = accent, BorderSizePixel = 0, ZIndex = 7})

    self.strip = create("Frame", self.root, {Name = "BearingStrip", Position = UDim2.fromOffset(36, 26),
        Size = UDim2.new(1, -72, 0, 24), BackgroundTransparency = 1, ClipsDescendants = true,
        BorderSizePixel = 0, ZIndex = 6})
    local baseline = create("Frame", self.strip, {Name = "Baseline", Position = UDim2.new(0, 0, 1, -1),
        Size = UDim2.new(1, 0, 0, 1), BackgroundColor3 = muted, BackgroundTransparency = 0.75,
        BorderSizePixel = 0, ZIndex = 6})
    fadeEdges(baseline, 0.12)
    create("Frame", self.strip, {Name = "Center", AnchorPoint = Vector2.new(0.5, 1),
        Position = UDim2.new(0.5, 0, 1, 0), Size = UDim2.fromOffset(2, 11),
        BackgroundColor3 = accent, BorderSizePixel = 0, ZIndex = 8})

    self.contacts = create("Frame", self.root, {Name = "ContactRail", Position = UDim2.fromOffset(36, 52),
        Size = UDim2.new(1, -72, 0, 24), BackgroundTransparency = 1, ClipsDescendants = true,
        BorderSizePixel = 0, ZIndex = 6})
    self.leftLabel = label(self.root, "TurnLeft", 11, {Position = UDim2.fromOffset(2, 30),
        Size = UDim2.fromOffset(32, 40), Text = "", Font = Enum.Font.GothamBold,
        TextStrokeTransparency = 0.75, Visible = false})
    self.rightLabel = label(self.root, "TurnRight", 11, {AnchorPoint = Vector2.new(1, 0),
        Position = UDim2.new(1, -2, 0, 30), Size = UDim2.fromOffset(32, 40), Text = "",
        Font = Enum.Font.GothamBold, TextStrokeTransparency = 0.75, Visible = false})

    local names = {[0] = "N", [45] = "NE", [90] = "E", [135] = "SE", [180] = "S", [225] = "SW", [270] = "W", [315] = "NW"}
    for degrees = 0, 355, 5 do
        local entry = {degrees = degrees}
        entry.tick = create("Frame", self.strip, {Name = "Tick_" .. degrees, AnchorPoint = Vector2.new(0.5, 1),
            Position = UDim2.new(0, 0, 1, -1), Size = UDim2.fromOffset(1, 3), BackgroundColor3 = muted,
            BorderSizePixel = 0, Visible = false, ZIndex = 6})
        if degrees % 15 == 0 then
            local name = names[degrees]
            entry.label = label(self.strip, "Degrees_" .. degrees, name and (degrees % 90 == 0 and 12 or 10) or 9, {
                AnchorPoint = Vector2.new(0.5, 0), Position = UDim2.fromOffset(0, 1), Size = UDim2.fromOffset(32, 13),
                Text = name or tostring(degrees), Font = name and Enum.Font.GothamBold or Enum.Font.GothamMedium,
                TextColor3 = name and ink or muted, Visible = false, ZIndex = 6})
        end
        self.ticks[#self.ticks + 1] = entry
    end

    for index = 1, 40 do
        local dot = create("Frame", self.contacts, {Name = "Contact_" .. index, AnchorPoint = Vector2.new(0.5, 0.5),
            Position = UDim2.fromOffset(0, 8), Size = UDim2.fromOffset(6, 6), BackgroundColor3 = hostile,
            BorderSizePixel = 0, Visible = false, ZIndex = 8})
        self.dotCorners[index] = create("UICorner", dot, {CornerRadius = UDim.new(1, 0)})
        self.dotStrokes[index] = create("UIStroke", dot, {Color = hostile, Thickness = 1, Transparency = 0.6})
        self.dotBadges[index] = label(dot, "Count", 8, {AnchorPoint = Vector2.new(0.5, 0.5),
            Position = UDim2.fromScale(0.5, 0.5), Size = UDim2.fromOffset(14, 14), Text = "",
            Font = Enum.Font.GothamBold, TextColor3 = glass, Visible = false, ZIndex = 9})
        self.dots[index] = dot
    end

    -- 0° is -Z, angles grow clockwise when seen from above.
    local function bearing(x, z)
        return math.deg(math.atan2(x, -z)) % 360
    end
    -- Position on the strip (0..1) or nil when outside the span; delta < 0 means to the left.
    local function offsetOf(degrees, heading, span)
        local delta = (degrees - heading + 180) % 360 - 180
        if math.abs(delta) > span * 0.5 then return nil, delta end
        return 0.5 + delta / span, delta
    end
    local function readHeading(frame, fallback)
        local look = frame.LookVector
        if look.X * look.X + look.Z * look.Z > 0.0025 then return bearing(look.X, look.Z) end
        -- Looking straight up or down: the right vector still lies flat.
        local right = frame.RightVector
        if right and right.X * right.X + right.Z * right.Z > 0.0025 then return bearing(right.Z, -right.X) end
        return fallback
    end

    local function eligible(record, friend)
        return registry[record.model] == record and record.allowedFrame
            and ((friend and config.compassFriends) or (not friend and record.enemyFrame and config.compassEnemies))
    end
    local function distanceOf(record)
        local value = record.displayDistance
        if type(value) == "number" and value == value then return value end
        return math.huge
    end
    local function byPriority(a, b)
        if (a == sortLock) ~= (b == sortLock) then return a == sortLock end
        local da, db = distanceOf(a), distanceOf(b)
        if da ~= db then return da < db end
        return (tonumber(a.order) or 0) < (tonumber(b.order) or 0)
    end
    local function refreshTargets(candidates, maxDistance)
        table.clear(self.targets)
        table.clear(kinds)
        for _, record in ipairs(candidates) do
            local distance = record.displayDistance
            if type(distance) ~= "number" or distance <= maxDistance then
                local friend = isFriend(record) and true or false
                if eligible(record, friend) then
                    kinds[record] = friend
                    self.targets[#self.targets + 1] = record
                end
            end
        end
        sortLock = state.lock
        table.sort(self.targets, byPriority)
        for index = #self.targets, TRACK_LIMIT + 1, -1 do
            kinds[self.targets[index]] = nil
            self.targets[index] = nil
        end
    end
    -- Targets come in priority order, so the lock and the nearest contacts get markers first.
    -- The lock never merges; others join a same-side marker closer than `merge`.
    local function place(record, friend, x, distance, maxDots, merge)
        local locked = record == state.lock
        if not locked then
            for _, marker in ipairs(self.markers) do
                if marker.friend == friend and not marker.locked and math.abs(marker.x - x) < merge then
                    marker.count = marker.count + 1
                    return
                end
            end
        end
        if #self.markers < maxDots then
            self.markers[#self.markers + 1] = {x = x, friend = friend, count = 1, distance = distance,
                locked = locked, record = record}
        end
    end

    function self:update(camera, candidates, now)
        if self.destroyed or not camera then return end
        now = now or os.clock()
        candidates = candidates or {}
        local visible = config.compass and not panel.Visible
        set(self.root, "Visible", visible and true or false)
        if not visible then return end
        if getFriendColor then friendColor = getFriendColor() or friendColor end

        local span, maxDistance = setting("compassSpan"), setting("maxDistance")
        local maxDots, opacity = math.floor(setting("compassMaxDots")), setting("compassOpacity")
        local width = math.max(128, math.min(setting("compassWidth"), camera.ViewportSize.X - 24))
        local railWidth = width - 72
        set(self.root, "Size", UDim2.fromOffset(width, 76))
        set(self.root, "Position", UDim2.new(0.5, 0, 0, setting("compassTop")))
        set(self.shell, "BackgroundTransparency", 1 - opacity)
        set(self.badge, "BackgroundTransparency", (1 - opacity) * 0.4)

        local frame = camera.CFrame
        self.heading = readHeading(frame, self.heading)
        local rounded = math.floor(self.heading + 0.5) % 360
        set(self.sectorLabel, "Text", self.sectors[math.floor((rounded + 22.5) / 45) % 8 + 1])
        set(self.headingLabel, "Text", string.format("%03d°", rounded))

        -- Scale density follows the space: wide spans and narrow screens drop minor ticks and labels.
        local pixelsPerDegree = railWidth / span
        local tickStep = pixelsPerDegree * 5 >= 6 and 5 or (pixelsPerDegree * 15 >= 6 and 15 or 45)
        local labelStep = pixelsPerDegree * 15 >= 30 and 15 or (pixelsPerDegree * 45 >= 30 and 45 or 90)
        for _, entry in ipairs(self.ticks) do
            local degrees = entry.degrees
            local x = degrees % tickStep == 0 and offsetOf(degrees, self.heading, span) or nil
            local labelled = x ~= nil and degrees % labelStep == 0
            set(entry.tick, "Visible", x ~= nil)
            if entry.label then set(entry.label, "Visible", labelled and x > 0.03 and x < 0.97) end
            if x then
                local fade = math.min(1, math.max(0, (math.abs(x - 0.5) - 0.36) / 0.14))
                local cardinal = degrees % 90 == 0
                local base = cardinal and 0.05 or (labelled and 0.3 or 0.55)
                set(entry.tick, "Position", UDim2.new(x, 0, 1, -1))
                set(entry.tick, "Size", UDim2.fromOffset(1, cardinal and 8 or (labelled and 6 or 3)))
                set(entry.tick, "BackgroundColor3", (cardinal or labelled) and ink or muted)
                set(entry.tick, "BackgroundTransparency", base + (1 - base) * fade)
                if entry.label then
                    set(entry.label, "Position", UDim2.new(x, 0, 0, 1))
                    set(entry.label, "TextTransparency", fade)
                end
            end
        end

        -- The list is rebuilt 10 times a second, or at once when the lock changes or the clock jumps back.
        if now >= self.nextTargets or self.nextTargets - now > 0.2 or state.lock ~= lastLock then
            self.nextTargets = now + 0.1
            lastLock = state.lock
            refreshTargets(candidates, maxDistance)
        end

        table.clear(self.markers)
        table.clear(kinds)
        local enemies, friends, left, right, leftEnemy, rightEnemy = 0, 0, 0, 0, false, false
        -- Count the full supplied roster using its current distance metadata. The 128 cap
        -- applies only to live part/position sampling and marker rendering, not the totals.
        for _, record in ipairs(candidates) do
            local friend = isFriend(record) and true or false
            if eligible(record, friend) and distanceOf(record) <= maxDistance then
                kinds[record] = friend
                if friend then friends = friends + 1 else enemies = enemies + 1 end
            end
        end
        local origin = frame.Position
        local edge, merge = 7 / railWidth, 12 / railWidth
        for _, record in ipairs(self.targets) do
            local friend = kinds[record]
            if friend ~= nil and eligible(record, friend) then
                local head, root = bodyParts(record.model)
                local part = root or head
                if part then
                    local offset = part.Position - origin
                    local distance = offset.Magnitude
                    if distance <= maxDistance and offset.X * offset.X + offset.Z * offset.Z >= 1e-8 then
                        local x, delta = offsetOf(bearing(offset.X, offset.Z), self.heading, span)
                        if x then
                            place(record, friend, math.max(edge, math.min(1 - edge, x)), distance, maxDots, merge)
                        elseif delta < 0 then
                            left, leftEnemy = left + 1, leftEnemy or not friend
                        else
                            right, rightEnemy = right + 1, rightEnemy or not friend
                        end
                    end
                end
            end
        end

        local narrow = width < 380
        set(self.enemyLabel, "Visible", config.compassEnemies and width >= 280 and true or false)
        set(self.friendLabel, "Visible", config.compassFriends and width >= 280 and true or false)
        set(self.enemyLabel, "Text", string.format('%s  <font color="#%s">%02d</font>',
            narrow and "E" or "ENEMIES", hostileHex, enemies))
        set(self.friendLabel, "Text", string.format('<font color="#%s">%02d</font>  %s',
            friendColor:ToHex(), friends, narrow and "F" or "FRIENDS"))
        set(self.leftLabel, "Visible", left > 0)
        set(self.rightLabel, "Visible", right > 0)
        if left > 0 then
            set(self.leftLabel, "Text", "‹ " .. left)
            set(self.leftLabel, "TextColor3", leftEnemy and hostile or friendColor)
        end
        if right > 0 then
            set(self.rightLabel, "Text", right .. " ›")
            set(self.rightLabel, "TextColor3", rightEnemy and hostile or friendColor)
        end

        -- Enemies: solid dots, larger when close. Friends: rings. Groups: filled with a count. Lock: diamond.
        for index, dot in ipairs(self.dots) do
            local marker = self.markers[index]
            set(dot, "Visible", marker ~= nil)
            if marker then
                local group, locked, friend = marker.count > 1, marker.locked, marker.friend
                local ring = friend and not group and not locked
                local color = locked and accent or (friend and friendColor or hostile)
                local size = locked and 8 or (group and 13 or (friend and 7 or (marker.distance < 200 and 7 or 5)))
                local fade = (locked or group) and 0 or math.min(0.55, marker.distance / maxDistance * 0.55)
                set(dot, "Position", UDim2.new(marker.x, 0, 0, friend and 17 or 8))
                set(dot, "Size", UDim2.fromOffset(size, size))
                set(dot, "Rotation", locked and 45 or 0)
                set(dot, "ZIndex", locked and 10 or 8)
                set(dot, "BackgroundColor3", color)
                set(dot, "BackgroundTransparency", ring and 1 or fade)
                set(self.dotCorners[index], "CornerRadius", locked and UDim.new(0, 2) or UDim.new(1, 0))
                set(self.dotStrokes[index], "Color", color)
                set(self.dotStrokes[index], "Thickness", ring and 1.5 or 1)
                set(self.dotStrokes[index], "Transparency", (locked or ring) and fade * 0.6 or 0.6)
                set(self.dotBadges[index], "Visible", group)
                if group then set(self.dotBadges[index], "Text", tostring(marker.count)) end
            end
        end
    end

    function self:destroy()
        if self.destroyed then return end
        self.destroyed = true
        self.root:Destroy()
        table.clear(self.targets); table.clear(self.markers); table.clear(kinds); table.clear(propertyCache)
    end
    return self
end

return createCompass

    end)()
    return createCompass({gui = gui, registry = registry, bodyParts = bodyParts,
        config = config, panel = panel, state = state,
        isFriend = function(record) return record.friendFrame == true end,
        getFriendColor = function() return friendColor end})
end)()

local visualPresets = {
    NEON = {colorVisible = "50E196", colorHidden = "F55F64", colorTarget = "767EFF", colorAccent = "4E51FA", espFill = 0.14},
    ICE = {colorVisible = "5EC8FF", colorHidden = "6B879F", colorTarget = "D5F5FF", colorAccent = "4BBBDD", espFill = 0.1},
    EMBER = {colorVisible = "FFB65C", colorHidden = "BC6460", colorTarget = "FFF0D6", colorAccent = "E59946", espFill = 0.12},
    MONO = {colorVisible = "D5DBE7", colorHidden = "7C8395", colorTarget = "B2BCFF", colorAccent = "858FA8", espFill = 0.08},
}
local function applyVisualPreset(name)
    for key, value in pairs(visualPresets[name] or visualPresets.NEON) do config[key] = value end
    config.visualPreset = visualPresets[name] and name or "NEON"
end
local function changed()
    UI.closeDropdown(); dropLock(); scheduleSave(); UI.refresh()
end
local function refreshGUI() UI.refresh() end
local function integer(value) return tostring(math.floor(value + 0.5)) end
local function decimals(value) return string.format("%.2f", value) end
local acquisition = UI.section("Aim", 0, "Acquisition")
UI.select(acquisition, "Aim mode", "aimMode", {"AUTO", "GROUND", "HELI", "OFF"},
    function(value)
        return value == "AUTO" and "Auto" or value == "GROUND" and "On foot" or value == "HELI" and "Heli / LMB" or "Off"
    end, changed)
UI.toggle(acquisition, "Enable aim", "aim", changed)
UI.sliderControl(acquisition, "FOV", "fov", 30, 600, 1, function(value) return integer(value) .. " px" end, changed)
UI.sliderControl(acquisition, "Max distance", "maxDistance", 50, 10000, 50, function(value) return integer(value) .. " studs" end, changed)
UI.select(acquisition, "Target bone", "aimPart", {"SMART", "HEAD", "CHEST"},
    function(value) return value == "SMART" and "Smart" or value == "HEAD" and "Head" or "Chest" end, changed)
local filters = UI.section("Aim", 0, "Filters")
UI.toggle(filters, "Team check", "teamCheck", changed)
UI.toggle(filters, "Include bots", "bots", changed)
UI.toggle(filters, "Firearms only", "firearmsOnly", changed)
UI.toggle(filters, "Stable target selection", "targetStability", changed)
UI.sliderControl(filters, "Switch margin (max 2 px)", "switchMargin", 0, 0.4, 0.01,
    function(value) return integer(value * 100) .. "%" end, changed)
local motion = UI.section("Aim", 1, "Motion")
UI.toggle(motion, "Movement prediction", "prediction", changed)
UI.toggle(motion, "Adaptive smoothing", "adaptive", changed)
UI.sliderControl(motion, "Aim response", "aimSpeed", 5, 100, 1, integer, changed)
UI.toggle(motion, "Braking / jump prediction", "smartMotion", changed)
UI.sliderControl(motion, "Prediction limit", "maxPrediction", 0.05, 2, 0.01,
    function(value) return decimals(value) .. " s" end, changed)
local control = UI.section("Aim", 1, "Control")
UI.toggle(control, "Manual mouse override", "manualOverride", changed)
UI.sliderControl(control, "Override threshold", "manualPixels", 30, 400, 5,
    function(value) return integer(value) .. " px" end, changed)
UI.toggle(control, "Camera recoil compensation", "noRecoil", changed)
local visuals = UI.section("ESP", 0, "Player visuals")
UI.toggle(visuals, "Enable ESP", "esp", changed)
UI.toggle(visuals, "Show distance", "espDetails", changed)
UI.toggle(visuals, "Show names", "espNames", changed)
UI.toggle(visuals, "Show health", "espHealth", changed)
UI.toggle(visuals, "Limit displayed targets", "espLimit", changed)
UI.sliderControl(visuals, "Maximum targets", "espMaxTargets", 1, 30, 1, integer, changed)
do
    local function vehicleChanged()
        VehicleESP.nextSelection=0
        for _,entry in pairs(VehicleESP.records) do entry.nextVisual=0 end
        changed()
    end
    local display=UI.section("Vehicles",0,"Vehicle display")
    UI.toggle(display,"Vehicle ESP / Delete","vehicleESP",function()
        VehicleESP:setEnabled(config.vehicleESP);vehicleChanged()
    end)
    UI.toggle(display,"Show labels","vehicleNames",vehicleChanged)
    UI.sliderControl(display,"Vehicle distance","vehicleDistance",50,10000,50,
        function(value) return integer(value).." studs" end,vehicleChanged)
    UI.sliderControl(display,"Maximum vehicles","vehicleMaxTargets",1,24,1,integer,vehicleChanged)
    UI.toggle(display,"Adaptive detail","vehicleAdaptive",vehicleChanged)
    UI.sliderControl(display,"Full detail within","vehicleNearDistance",100,2500,50,
        function(value) return integer(value).." studs" end,vehicleChanged)
    UI.vehicleStatus=UI.note(display,"Vehicle ESP off / Delete toggles",42)
    local filters=UI.section("Vehicles",1,"Categories")
    UI.toggle(filters,"Tanks / APCs","vehicleTanks",vehicleChanged)
    UI.toggle(filters,"Cars / trucks / other","vehicleCars",vehicleChanged)
    UI.toggle(filters,"Aircraft / helicopters","vehicleAir",vehicleChanged)
    UI.toggle(filters,"Boats","vehicleBoats",vehicleChanged)
    local colors=UI.section("Vehicles",1,"Vehicle colors")
    UI.toggle(colors,"Use known team colors","vehicleTeamColors",vehicleChanged)
    UI.color(colors,"Allied vehicles","vehicleAllyColor",vehicleChanged)
    UI.color(colors,"Enemy vehicles","vehicleEnemyColor",vehicleChanged)
    UI.color(colors,"Unknown / default","vehicleColor",vehicleChanged)
    UI.sliderControl(colors,"Near highlight fill","vehicleFill",0,0.5,0.01,
        function(value) return integer(value*100).."%" end,vehicleChanged)
    UI.note(colors,"Teams use explicit metadata or owner UserId. Unknown allegiance keeps the default color.",42)
end
local visibility = UI.section("ESP", 0, "Visibility colors")
UI.swatch(visibility, "Visible", function() return visibleColor end)
UI.swatch(visibility, "Occluded", function() return hiddenColor end)
UI.swatch(visibility, "Current target", function() return lockedColor end)
UI.swatch(visibility, "Selected friend", function() return friendColor end)
UI.note(visibility, "Enemies follow line of sight. Selected friends keep their own bright color.", 26)
local directions = UI.section("ESP", 1, "Offscreen")
UI.toggle(directions, "Direction arrows", "offscreenArrows", changed)
UI.note(directions, "Shows direction at the screen edge. Arrows contain no names or health.", 40)
local compassPanel = UI.section("ESP", 1, "Compass")
UI.toggle(compassPanel, "Show degree compass", "compass", changed)
UI.toggle(compassPanel, "Enemy dots", "compassEnemies", changed)
UI.toggle(compassPanel, "Friend dots", "compassFriends", changed)
UI.select(compassPanel, "Visible angle", "compassSpan", {120, 180, 240, 360}, function(value) return integer(value) .. " deg" end, changed)
UI.sliderControl(compassPanel, "Maximum dots", "compassMaxDots", 4, 40, 1, integer, changed)
UI.sliderControl(compassPanel, "Width", "compassWidth", 320, 840, 20, function(value) return integer(value) .. " px" end, changed)
UI.sliderControl(compassPanel, "Top offset", "compassTop", 8, 120, 2, function(value) return integer(value) .. " px" end, changed)
UI.sliderControl(compassPanel, "Background opacity", "compassOpacity", 0.25, 1, 0.01,
    function(value) return integer(value * 100) .. "%" end, changed)
UI.note(compassPanel, "Red: enemies. Purple: friends. Gold diamond: locked target. Numbers group nearby contacts; side arrows count contacts outside the visible arc. North = -Z.", 70)
local friendPlayers = UI.section("Friends", 0, "Friend list")
UI.friendList(friendPlayers)
local friendStyle = UI.section("Friends", 1, "Friend visuals")
UI.toggle(friendStyle, "Enable selected friends", "friendsEnabled", changed)
UI.color(friendStyle, "Friend purple", "colorFriend", changed)
UI.sliderControl(friendStyle, "Friend fill brightness", "friendFill", 0.2, 0.8, 0.01,
    function(value) return integer(value * 100) .. "%" end, changed)
UI.note(friendStyle, "Selected teammates bypass team check for ESP. They show FRIEND above distance and are excluded from aim.", 56)
UI.note(friendStyle, "Selections are saved by UserId and survive respawns and rejoining. ESP must be enabled to see chams.", 44)
UI.action(friendStyle, "Clear friend list", "ClearFriends", false, function()
    config.friendIds, config.friendNames = {}, {}
    Friends.dirty = true
    for _, record in pairs(registry) do record.validation, record.nextVisual = nil, 0 end
    changed()
end)
local indicators = UI.section("ESP", 1, "Aim indicators")
UI.toggle(indicators, "Draw FOV", "drawFov", changed)
UI.toggle(indicators, "Mark predicted point", "markTarget", changed)
UI.toggle(indicators, "Highlight current target", "highlightLock", changed)
UI.toggle(indicators, "Draw prediction line", "drawLeadLine", changed)
local palettePanel = UI.section("Style", 0, "Palette")
UI.select(palettePanel, "Visual preset", "visualPreset", {"NEON", "ICE", "EMBER", "MONO"},
    function(value) return value == "CUSTOM" and "Custom" or value:sub(1, 1) .. value:sub(2):lower() end,
    function() applyVisualPreset(config.visualPreset); changed() end)
UI.color(palettePanel, "Visible players", "colorVisible", changed)
UI.color(palettePanel, "Occluded players", "colorHidden", changed)
UI.color(palettePanel, "Locked target", "colorTarget", changed)
UI.color(palettePanel, "Menu accent", "colorAccent", changed)
UI.note(palettePanel, "Enter six HEX digits or open a color swatch. Presets affect appearance only.", 32)
local hudPanel = UI.section("Style", 0, "Combat HUD")
UI.toggle(hudPanel, "Compact status HUD", "compactHUD", changed)
UI.select(hudPanel, "Position", "hudAnchor", {"LEFT", "RIGHT", "BOTTOM"},
    function(value) return value == "LEFT" and "Top left" or value == "RIGHT" and "Top right" or "Bottom" end, changed)
UI.note(hudPanel, "Shows lock, manual override and pause reasons while the aim key is held.", 32)
local overlayStyle = UI.section("Style", 1, "Actor overlay")
UI.toggle(overlayStyle, "Space out edge arrows", "arrowSpacing", changed)
UI.toggle(overlayStyle, "Fade with distance", "distanceFade", changed)
UI.sliderControl(overlayStyle, "Highlight fill", "espFill", 0, 0.5, 0.01,
    function(value) return integer(value * 100) .. "%" end, changed)
local visualPreferences = UI.section("Style", 1, "Preferences")
UI.action(visualPreferences, "Reset appearance", "ResetAppearance", false, function()
    applyVisualPreset("NEON")
    config.arrowSpacing, config.distanceFade = true, true
    config.compactHUD, config.hudAnchor = true, "LEFT"
    changed()
end)
UI.note(visualPreferences, "Restores the default palette and overlay style. Aim and filters keep their settings.", 32)
local inputSettings = UI.section("Settings", 0, "Input")
local bindButton, bindCaption = UI.action(inputSettings, "", "BindAim", false,
    function() state.binding = true; dropLock(); UI.refresh() end)
table.insert(UI.refreshers, function()
    bindCaption.Text = state.binding and "Press a key or mouse button..." or "On-foot key: " .. config.aimBind
    bindButton.BackgroundColor3 = state.binding and UI.colors.accent or UI.colors.row
end)
UI.note(inputSettings, "Insert: menu  /  Delete: vehicles  /  Escape: cancel rebinding.", 32)
UI.sliderControl(inputSettings, "Override gesture window", "manualWindow", 0.03, 0.15, 0.005,
    function(value) return integer(value * 1000) .. " ms" end, changed)
UI.toggle(inputSettings, "Automatic ping compensation", "autoLatency", changed)
UI.sliderControl(inputSettings, "Extra prediction delay", "latency", 0, 0.3, 0.005,
    function(value) return integer(value * 1000) .. " ms" end, changed)
local preferences = UI.section("Settings", 0, "Preferences")
UI.select(preferences, "Menu scale", "uiScale", {0.8, 1, 1.15, 1.3, 1.45, 1.6, 1.8},
    function(value) return integer(value * 100) .. "%" end, function() UI.fit(Workspace.CurrentCamera); changed() end)
UI.action(preferences, "Save settings", "SaveSettings", true, saveSettings)
UI.action(preferences, "Load settings", "LoadSettings", false, function() loadSettings(); dropLock(); UI.refresh() end)
UI.settingsLabel = UI.note(preferences, settingsMessage, 22)
local ballisticsPanel = UI.section("Settings", 1, "Ballistics")
UI.toggle(ballisticsPanel, "Compensate drop / zeroing", "ballistics", changed)
UI.select(ballisticsPanel, "Bullet speed", "bulletSpeed", {-1, 0, 900, 1700, 1800, 2150, 3000},
    function(value) return value < 0 and "Auto" or value == 0 and "Hitscan" or integer(value) end, changed)
UI.note(ballisticsPanel, "Auto uses weapon attributes or a local profile. A fallback is marked below.", 40)
local diagnostics = UI.section("Settings", 1, "Active weapon")
UI.diagnostics = UI.note(diagnostics, "Waiting for weapon...", 128)
UI.layout(); UI.refresh()

local dragging, dragStart, panelStart = false, nil, nil
connect(title.InputBegan, function(input)
    if input.UserInputType == Enum.UserInputType.MouseButton1 then
        dragging, dragStart, panelStart = true, Input:GetMouseLocation(), panel.Position
    end
end)
connect(Input.InputChanged, function(input)
    if UI.dragSlider(input) then return end
    if dragging and input.UserInputType == Enum.UserInputType.MouseMovement then
        local delta = Input:GetMouseLocation() - dragStart
        panel.Position = UDim2.new(panelStart.X.Scale, panelStart.X.Offset + delta.X,
            panelStart.Y.Scale, panelStart.Y.Offset + delta.Y)
    end
    if input.UserInputType == Enum.UserInputType.MouseMovement and not dragging then
        if config.manualOverride and heldAim() and state.lock and finiteVector(input.Delta) then
            local now = os.clock()
            if not state.mouseWindow or now - state.mouseWindow > config.manualWindow then
                clearManualGesture(); state.mouseWindow = now
            end
            state.mouseX, state.mouseY = state.mouseX + input.Delta.X, state.mouseY + input.Delta.Y
            if state.mouseX * state.mouseX + state.mouseY * state.mouseY >= config.manualPixels * config.manualPixels then
                state.manualReleased = true
                dropLock()
                state.lockStatus = "MANUAL CONTROL / release aim key"
                clearManualGesture()
            end
        else clearManualGesture() end
    end
end)
connect(Input.InputEnded, function(input)
    if UI.slider and (input.UserInputType == Enum.UserInputType.MouseButton1 or input == UI.slider.input) then UI.stopSlider() end
    if input.UserInputType == Enum.UserInputType.MouseButton1 then dragging = false end
    local bind = aimContext().bind
    if input.UserInputType.Name == bind or input.KeyCode.Name == bind then
        state.manualReleased = false; clearManualGesture(); dropLock()
    end
end)
connect(Input.WindowFocused, function() state.focused = true end)
connect(Input.WindowFocusReleased, function()
    state.focused, dragging = false, false
    UI.stopSlider(); UI.closeDropdown(); dropLock()
end)
connect(Input.InputBegan, function(input, processed)
    UI.outsideClick(input)
    if not processed and input.KeyCode==Enum.KeyCode.Delete and Input:GetFocusedTextBox()==nil then
        VehicleESP:setEnabled(not config.vehicleESP)
        scheduleSave(); UI.refresh()
        return
    end
    if input.KeyCode == Enum.KeyCode.Escape and not state.binding then UI.closeDropdown() end
    if state.binding then
        if input.KeyCode == Enum.KeyCode.Escape then state.binding = false; refreshGUI(); return end
        local name = input.UserInputType == Enum.UserInputType.Keyboard and input.KeyCode.Name or input.UserInputType.Name
        if validBind(name) then
            config.aimBind, state.binding = name, false
            dropLock(); refreshGUI(); scheduleSave()
        end
        return
    end
    if not processed and Input:GetFocusedTextBox() == nil and input.KeyCode == Enum.KeyCode.Insert then
        panel.Visible = not panel.Visible
        UI.stopSlider(); UI.closeDropdown(); UI.fit(Workspace.CurrentCamera)
        if UI.refreshFriends then UI.refreshFriends() end
    end
    if not processed and Input:GetFocusedTextBox() == nil and input.KeyCode == Enum.KeyCode.X then runtime.unload() end
end)

runtime.unload = function()
    if not state.alive then return end
    state.alive = false
    pendingSaveCancelled = true
    UI.stopSlider(); UI.closeDropdown()
    saveSettings()
    for _, suffix in ipairs({"Before", "Capture", "After", "Aim"}) do
        RunService:UnbindFromRenderStep(renderName .. suffix)
    end
    compensator:release()
    Compass:destroy()
    VehicleESP:destroy()
    disconnectAll(connections)
    for other in pairs(playerConnections) do unwatchPlayer(other) end
    for model in pairs(registry) do removeModel(model) end
    effects:Destroy()
    if not guiDestroying then gui:Destroy() end
    if environment.PVoxelWarsRuntime == runtime then environment.PVoxelWarsRuntime = nil end
end
connect(close.Activated, runtime.unload)
connect(gui.Destroying, function() guiDestroying = true; runtime.unload() end)

runtime.performance = {started = os.clock(), callbacks = {}, phases = {}, frames = 0,
    frameTime = 0, worstFrame = 0, stalls = 0}
local function recordCost(bucket, name, elapsed)
    local item = bucket[name]
    if not item then item = {count = 0, total = 0, peak = 0}; bucket[name] = item end
    item.count, item.total, item.peak = item.count + 1, item.total + elapsed, math.max(item.peak, elapsed)
end
connect(RunService.Heartbeat, function()
    if not state.alive or runtime.vehicleESPFaulted then return end
    local started = os.clock()
    local ok, err = pcall(VehicleESP.step, VehicleESP, Workspace.CurrentCamera, started)
    recordCost(runtime.performance.phases, "vehicle ESP", os.clock()-started)
    if not ok then
        runtime.vehicleESPFaulted = true
        environment.PVoxelWarsLastVehicleError = tostring(err)
        VehicleESP:setEnabled(false)
        warn("[PVoxelWars] vehicle ESP stopped: "..tostring(err))
    end
end)
local function bindRender(name, priority, callback)
    RunService:BindToRenderStep(name, priority, function(...)
        if not state.alive then return end
        local started = os.clock()
        local ok, err = pcall(callback, ...)
        recordCost(runtime.performance.callbacks, name, os.clock() - started)
        if not ok then
            state.lastError = tostring(err)
            environment.PVoxelWarsLastError = state.lastError
            runtime.unload()
            if type(warn) == "function" then warn("[PVoxelWars] stopped after an error: " .. state.lastError) end
        end
    end)
end
bindRender(renderName .. "Before", Enum.RenderPriority.Camera.Value - 4, function()
    if state.alive and Workspace.CurrentCamera then compensator:before(Workspace.CurrentCamera) end
end)
bindRender(renderName .. "Capture", Enum.RenderPriority.Camera.Value + 2, function()
    if state.alive and Workspace.CurrentCamera then compensator:capture(Workspace.CurrentCamera) end
end)
bindRender(renderName .. "After", Enum.RenderPriority.Camera.Value + 4, function()
    if state.alive and Workspace.CurrentCamera then
        -- Camera aim also replaces the displayed kick. Replay it before the
        -- game's inverse step next frame, just like the working v3 compensation.
        compensator:finish(Workspace.CurrentCamera, (config.noRecoil and cameraControlAllowed()) or heldAim())
    end
end)

local statusElapsed, lastCamera, lastCharacter = 0, nil, nil
local nextVisualUpdate, nextTargetSearch = 0, 0
local visualQueue, previousDisplayed, visualCursor = {}, {}, 1
local candidates = {}
local function hideVisual(record)
    local model = record.model
    if highlights[model] then highlights[model].Enabled = false end
    if billboards[model] then billboards[model].gui.Enabled = false end
    if arrows[model] then arrows[model].Visible = false end
    record.arrowX, record.arrowY = nil, nil
end
bindRender(renderName .. "Aim", Enum.RenderPriority.Last.Value + 1, function(dt)
    if not state.alive then return end
    local frameStats = runtime.performance
    frameStats.frames, frameStats.frameTime = frameStats.frames + 1, frameStats.frameTime + dt
    frameStats.worstFrame = math.max(frameStats.worstFrame, dt)
    if dt > 0.05 then frameStats.stalls = frameStats.stalls + 1 end
    local phaseStarted = os.clock()
    local camera = Workspace.CurrentCamera
    if not camera then dropLock(); return end
    if camera ~= lastCamera or player.Character ~= lastCharacter then
        dropLock()
        nextTargetSearch, nextVisualUpdate = 0, 0
        for _, record in pairs(registry) do record.motion, record.validation = nil, nil end
        lastCamera, lastCharacter = camera, player.Character
    end
    local now = os.clock()
    local context = aimContext()
    if not config.manualOverride or not aimKeyDown() then state.manualReleased = false; clearManualGesture() end
    updateLatency(now)
    local profile = weaponProfile(now, context)
    state.speed, state.profile = profile.speed, profile
    leadMarker.Visible, leadLine.Visible, leadShadow.Visible, state.leadTime = false, false, false, 0
    local center, mine = camera.ViewportSize / 2, localTeam()
    table.clear(candidates)
    local tracking = heldAim()
    recordCost(frameStats.phases, "context/profile", os.clock() - phaseStarted)
    phaseStarted = os.clock()
    updateFilter(camera, context)
    local humanCount, botCount = 0, 0
    for model, record in pairs(registry) do
        if not model.Parent then
            removeModel(model)
        else
            local allowed = valid(record, mine, camera)
            record.allowedFrame = allowed
            record.friendFrame = Friends.is(record)
            record.targetableFrame = allowed and not record.friendFrame
            record.enemyFrame = allowed and not record.friendFrame and AimCore.opponent(mine, teamInfo(record), true)
            if allowed then
                table.insert(candidates, record)
                local head, root = bodyParts(model)
                local anchor = root or head
                record.displayDistance = anchor and (anchor.Position - camera.CFrame.Position).Magnitude or math.huge
                if tracking and record.targetableFrame and config.prediction and record.displayDistance <= config.maxDistance then
                    local sample = record == state.lock
                    if not sample and now >= (record.nextMotionSample or 0) and anchor then
                        local projected, onScreen = camera:WorldToViewportPoint(anchor.Position)
                        local delta = Vector2.new(projected.X, projected.Y) - center
                        sample = onScreen and projected.Z > 0 and delta.Magnitude <= config.fov + 48
                        record.nextMotionSample = now + 1 / 30
                    end
                    if sample then
                        local elapsed = record.motion and now - record.motion.updated or dt
                        updateMotion(record, now, elapsed)
                        record.nextMotionSample = now + 1 / 30
                    end
                end
                if record.owner then humanCount = humanCount + 1 else botCount = botCount + 1 end
            end
        end
    end
    state.humans, state.bots = humanCount, botCount
    recordCost(frameStats.phases, "registry/motion", os.clock() - phaseStarted)
    phaseStarted = os.clock()
    if tracking then
        local observations = {}
        local function observe(record)
            if observations[record] then return observations[record] end
            local observation = {visible = false}
            observations[record] = observation
            local first, second = aimPoints(record)
            for _, point in ipairs({first, second}) do
                if finiteVector(point) and (point - camera.CFrame.Position).Magnitude <= config.maxDistance then
                    local screen, onScreen = camera:WorldToViewportPoint(point)
                    local distance = (Vector2.new(screen.X, screen.Y) - center).Magnitude
                    if onScreen and screen.Z > 0 and distance <= config.fov then
                        local visible = clearSight(camera, record, point)
                        if not observation.point or (visible and (not observation.visible or distance < observation.distance)) then
                            observation.point, observation.distance, observation.visible = point, distance, visible
                            observation.worldDistance = (point - camera.CFrame.Position).Magnitude
                        end
                    end
                end
            end
            return observation
        end
        -- Reacquire at 20 Hz; observe and move the active camera target every frame.
        if state.lock and (not state.lock.targetableFrame or not observe(state.lock).visible) then
            state.lock, nextTargetSearch = nil, 0
        end
        if now >= nextTargetSearch then
            nextTargetSearch = now + 0.05
            local previousLock = state.lock
            state.lock = AimCore.choose(state.lock, candidates,
                function(record) return record.targetableFrame == true end,
                function(record)
                    local observation = observe(record)
                    if not observation.visible then return nil end
                    return AimCore.targetScore(observation.worldDistance, observation.distance, config.fov)
                end, math.huge, config.targetStability and config.switchMargin or 0)
            if state.lock ~= previousLock then state.acquiredAt = now end
        end
        if state.lock then
            local observation = observe(state.lock)
            local point = observation.point
            state.targetName = state.lock.owner and state.lock.owner.DisplayName or ("BOT: " .. state.lock.model.Name)
            if observation.visible and point and (point - camera.CFrame.Position).Magnitude > 0.01 then
                local predicted = point
                local response = AimCore.response(observation.distance, config.fov, config.aimSpeed,
                    now - (state.acquiredAt or now) < 0.18, config.adaptive)
                state.response = response
                if config.prediction and (not state.lock.motion or state.lock.motion.updated ~= now) then
                    local elapsed = state.lock.motion and now - state.lock.motion.updated or dt
                    updateMotion(state.lock, now, elapsed)
                end
                if config.prediction and state.lock.motion then
                    if config.smartMotion then updateLanding(state.lock, camera, now) end
                    local latency = config.latency + (config.autoLatency and state.networkDelay or 0)
                    -- Counter the steady tracking lag introduced by camera smoothing.
                    latency = latency + 1 / response + math.min(dt, 1 / 30) * 0.5
                    predicted, state.leadTime = AimCore.ballisticPredict(camera.CFrame.Position, point,
                        state.lock.motion.velocity, profile, latency, config.maxPrediction, config.ballistics,
                        config.smartMotion and state.lock.motion or nil)
                    -- Do not steer into an obstruction crossed only by the lead point.
                    if not clearSight(camera, state.lock, predicted) then predicted, state.leadTime = point, 0 end
                elseif config.ballistics and profile.speed > 0 then
                    predicted = AimCore.ballisticPredict(camera.CFrame.Position, point,
                        Vector3.zero, profile, 0, config.maxPrediction, true)
                end
                if finiteVector(predicted) and (predicted - camera.CFrame.Position).Magnitude > 0.01 then
                    local goal = CFrame.lookAt(camera.CFrame.Position, predicted, camera.CFrame.UpVector)
                    camera.CFrame = camera.CFrame:Lerp(goal, 1 - math.exp(-response * math.min(dt, 0.1)))
                    local screen, onScreen = camera:WorldToViewportPoint(predicted)
                    leadMarker.Position = UDim2.fromOffset(screen.X, screen.Y)
                    leadMarker.Visible = config.markTarget and (config.prediction or config.ballistics) and onScreen and screen.Z > 0
                    if config.drawLeadLine and (config.prediction or config.ballistics) and onScreen and screen.Z > 0 then
                        local actual, actualOnScreen = camera:WorldToViewportPoint(point)
                        local delta = Vector2.new(screen.X - actual.X, screen.Y - actual.Y)
                        if actualOnScreen and actual.Z > 0 and delta.Magnitude >= 1 then
                            leadLine.Position, leadLine.Size = UDim2.fromOffset(actual.X, actual.Y), UDim2.fromOffset(delta.Magnitude, 1)
                            leadLine.Rotation, leadLine.Visible = math.deg(math.atan2(delta.Y, delta.X)), true
                        end
                    end
                end
                state.lockStatus = config.prediction and "VISIBLE / PREDICT" or "VISIBLE"
            end
        else state.targetName, state.lockStatus = "-", "No visible target in FOV" end
    else
        nextTargetSearch = 0
        dropLock()
        if not config.aim then state.lockStatus = "Aim disabled"
        elseif not context.allowed then state.lockStatus = context.reason or "Aim unavailable"
        elseif state.manualReleased then state.lockStatus = "MANUAL CONTROL / release aim key" end
        if config.aim and context.allowed and not state.manualReleased and state.controlReason then state.lockStatus = state.controlReason end
    end
    recordCost(frameStats.phases, "selection/tracking", os.clock() - phaseStarted)
    phaseStarted = os.clock()
    -- Rank at 10 Hz; update a rotating batch, avoiding a full overlay burst in one frame.
    if now >= nextVisualUpdate then
        nextVisualUpdate = now + 0.1
        local displayed, displayedCount = {}, 0
        if config.esp then
            displayed, displayedCount = AimCore.displaySet(candidates, config.highlightLock and state.lock or nil,
                config.espLimit and config.espMaxTargets or nil, function(record) return record.displayDistance end, config.maxDistance)
            -- Explicit friends stay visible even when the ordinary nearest-target limit is full.
            for _, record in ipairs(candidates) do
                if record.friendFrame and record.displayDistance <= config.maxDistance and not displayed[record] then
                    displayed[record], displayedCount = true, displayedCount + 1
                end
            end
        elseif config.highlightLock and state.lock then
            displayed[state.lock], displayedCount = true, 1
        end
        state.visualCount = displayedCount
        for record in pairs(previousDisplayed) do
            if not displayed[record] then hideVisual(record) end
        end
        table.clear(visualQueue)
        for record in pairs(displayed) do table.insert(visualQueue, record) end
        table.sort(visualQueue, function(a, b) return a.order < b.order end)
        previousDisplayed = displayed
        visualCursor = #visualQueue > 0 and ((visualCursor - 1) % #visualQueue + 1) or 1
    end
    local visualStarted, processed, checked = os.clock(), 0, 0
    while #visualQueue > 0 and checked < #visualQueue and processed < 3 do
        local record = visualQueue[visualCursor]
        visualCursor = visualCursor % #visualQueue + 1
        checked = checked + 1
        if registry[record.model] ~= record or not record.allowedFrame then
            hideVisual(record)
        elseif now >= (record.nextVisual or 0) then
            record.nextVisual = now + 1 / 15
            updateESP(record, true, true, camera, now)
            processed = processed + 1
        end
        -- A single native call can exceed this budget; do not start another afterwards.
        if os.clock() - visualStarted >= 0.0015 then break end
    end
    if config.esp and config.offscreenArrows then
        local hasArrows = false
        for _, record in ipairs(visualQueue) do
            if registry[record.model] == record and record.allowedFrame then
                if updateArrow(record, true, camera) then hasArrows = true end
            end
        end
        if hasArrows then spreadArrows(camera) end
    else
        for model, arrow in pairs(arrows) do
            if arrow.Visible then arrow.Visible = false end
            local record = registry[model]
            if record then record.arrowX, record.arrowY = nil, nil end
        end
    end
    recordCost(frameStats.phases, "ESP/arrows", os.clock() - phaseStarted)
    phaseStarted = os.clock()
    Compass:update(camera, candidates, now)
    recordCost(frameStats.phases, "compass", os.clock() - phaseStarted)
    phaseStarted = os.clock()
    updateCombatHUD(context, dt)
    leadShadow.Visible = leadLine.Visible
    if leadLine.Visible then
        leadShadow.Position, leadShadow.Size, leadShadow.Rotation = leadLine.Position, UDim2.fromOffset(leadLine.Size.X.Offset, 3), leadLine.Rotation
    end
    ring.Position, ring.Size = UDim2.fromOffset(center.X, center.Y), UDim2.fromOffset(config.fov * 2, config.fov * 2)
    ring.Visible = config.aim and config.drawFov and context.allowed
    stroke.Color, stroke.Transparency = state.lock and lockedColor or Color3.fromRGB(155, 163, 189), state.lock and 0.35 or 0.72
    if runtime.flightDiagnostics then flightDiagnostic(context, now) end
    statusElapsed = statusElapsed + dt
    if statusElapsed >= 0.2 and panel.Visible then
        statusElapsed = 0
        UI.fit(camera)
        local lead = math.floor(state.leadTime * 1000 + 0.5)
        status.Text = state.lockStatus .. "  |  " .. humanCount .. " players / " .. botCount .. " bots  |  Lead " .. lead .. " ms"
            .. "  |  ESP " .. state.visualCount
        status.TextColor3 = state.manualReleased and Color3.fromRGB(235, 182, 105)
            or state.lock and visibleColor or UI.colors.muted
        UI.diagnostics.Text = "Weapon: " .. profile.name .. "\nProfile: " .. profile.source
            .. "\nModel: " .. profile.mode .. "\nSpeed: " .. (state.speed == 0 and "Hitscan" or tostring(state.speed))
            .. "\nGravity: " .. profile.gravity .. "   Drag: " .. profile.drag .. "\nZero: " .. profile.zero
            .. "\nAim: " .. context.label .. " / " .. context.bind
            .. "\nDetection: " .. (context.detection or context.reason or "Manual")
        UI.settingsLabel.Text = settingsMessage
        UI.vehicleStatus.Text=not config.vehicleESP and "Vehicle ESP off / Delete toggles" or
            ((state.vehicleCount or 0).." shown / "..(state.vehicleDetected or 0).." detected")
        if UI.refreshFriends then UI.refreshFriends() end
    end
    recordCost(frameStats.phases, "HUD/UI", os.clock() - phaseStarted)
end)

end
bootstrapMain()
