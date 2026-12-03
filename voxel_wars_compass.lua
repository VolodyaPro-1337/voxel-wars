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
