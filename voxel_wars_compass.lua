-- Native Roblox compass. This file returns createCompass(options).
-- Required: options.gui (ScreenGui), options.registry (model -> record),
-- options.bodyParts(model) -> head, root.
-- Optional: config, panel, state, isFriend(record), friendColor, getFriendColor().
-- Contacts: {model, order, allowedFrame, friendFrame, enemyFrame, displayDistance}.
-- compass:update(camera, contacts, os.clock()) updates the widget; compass:destroy() removes it.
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
    for key, value in pairs(defaults) do if config[key] == nil then config[key] = value end end
    local limits = {compassSpan = {90, 360}, compassMaxDots = {4, 40}, compassWidth = {320, 840},
        compassTop = {8, 120}, compassOpacity = {0.25, 1}, maxDistance = {1, 100000}}
    for key, limit in pairs(limits) do
        local value = config[key]
        if type(value) ~= "number" or value ~= value then value = defaults[key] end
        config[key] = math.max(limit[1], math.min(limit[2], value))
    end
    config.compassMaxDots = math.floor(config.compassMaxDots)
    local panel = options.panel or {Visible = false}
    local state = options.state or {}
    local Friends = {is = options.isFriend or function(record) return record.friendFrame == true end}
    assert(type(Friends.is) == "function", "createCompass: isFriend must be a function")
    local friendColor = options.friendColor or Color3.fromRGB(185, 109, 255)
    local getFriendColor = options.getFriendColor
    assert(getFriendColor == nil or type(getFriendColor) == "function", "createCompass: getFriendColor must be a function")
    local Overlay = {}
    function Overlay.bearing(x, z, fallback)
        if x * x + z * z < 1e-8 then return fallback or 0 end
        return math.deg(math.atan2(x, -z)) % 360
    end
    function Overlay.compassX(bearing, heading, span)
        local delta = (bearing - heading + 180) % 360 - 180
        if math.abs(delta) > span * 0.5 then return nil end
        return 0.5 + delta / span
    end
    local self = {nextUpdate = 0, nextTargets = 0, heading = 0, targets = {}, ticks = {}, dots = {},
        dotCorners = {}, dotStrokes = {}, dotBadges = {}, groups = {}, markers = {}}
    local ink = Color3.fromRGB(232, 238, 250)
    local muted = Color3.fromRGB(139, 154, 180)
    local accent = Color3.fromRGB(255, 211, 140)
    local hostile = Color3.fromRGB(255, 102, 117)
    local function create(class, parent, properties)
        local item = Instance.new(class)
        for key, value in pairs(properties) do item[key] = value end
        item.Parent = parent
        return item
    end
    local function set(item, key, value)
        if item[key] ~= value then item[key] = value end
    end
    local function label(parent, name, size, properties)
        properties.Name, properties.TextSize = name, size
        properties.BackgroundTransparency, properties.Font = 1, Enum.Font.GothamBold
        properties.TextColor3, properties.ZIndex = ink, properties.ZIndex or 7
        return create("TextLabel", parent, properties)
    end
    self.root = create("Frame", gui, {Name = "HeadingCompass", AnchorPoint = Vector2.new(0.5, 0),
        Position = UDim2.new(0.5, 0, 0, 18), Size = UDim2.fromOffset(520, 76),
        BackgroundTransparency = 1, BorderSizePixel = 0, ZIndex = 5})
    self.shell = create("Frame", self.root, {Name = "CompassGlass", Position = UDim2.fromOffset(0, 12),
        Size = UDim2.new(1, 0, 1, -12), BackgroundColor3 = Color3.fromRGB(12, 17, 28),
        BackgroundTransparency = 0.18, BorderSizePixel = 0, ZIndex = 5})
    create("UICorner", self.shell, {CornerRadius = UDim.new(0, 10)})
    create("UIStroke", self.shell, {Color = Color3.fromRGB(113, 134, 168), Thickness = 1, Transparency = 0.65})
    self.enemyLabel = label(self.root, "EnemyCount", 9, {Position = UDim2.fromOffset(17, 14),
        Size = UDim2.fromOffset(112, 16), Text = "ENEMIES  00", TextXAlignment = Enum.TextXAlignment.Left})
    self.enemyLabel.TextColor3 = hostile
    self.friendLabel = label(self.root, "FriendCount", 9, {AnchorPoint = Vector2.new(1, 0),
        Position = UDim2.new(1, -17, 0, 14), Size = UDim2.fromOffset(112, 16),
        Text = "FRIENDS  00", TextXAlignment = Enum.TextXAlignment.Right})
    self.badge = create("Frame", self.root, {Name = "HeadingBadge", AnchorPoint = Vector2.new(0.5, 0),
        Position = UDim2.new(0.5, 0, 0, 0), Size = UDim2.fromOffset(112, 29),
        BackgroundColor3 = Color3.fromRGB(18, 24, 37), BackgroundTransparency = 0.06, BorderSizePixel = 0, ZIndex = 8})
    create("UICorner", self.badge, {CornerRadius = UDim.new(0, 7)})
    create("UIStroke", self.badge, {Color = accent, Thickness = 1, Transparency = 0.58})
    self.sectorLabel = label(self.badge, "Cardinal", 12, {Position = UDim2.fromOffset(7, 0),
        Size = UDim2.fromOffset(36, 29), Text = "N", ZIndex = 9})
    self.sectorLabel.TextColor3 = accent
    self.headingLabel = label(self.badge, "Degrees", 17, {Position = UDim2.fromOffset(43, 0),
        Size = UDim2.fromOffset(62, 29), Text = "000°", ZIndex = 9})
    create("Frame", self.root, {Name = "HeadingPointer", AnchorPoint = Vector2.new(0.5, 0.5),
        Position = UDim2.new(0.5, 0, 0, 30), Size = UDim2.fromOffset(5, 5), Rotation = 45,
        BackgroundColor3 = accent, BorderSizePixel = 0, ZIndex = 8})
    self.strip = create("Frame", self.root, {Name = "BearingStrip", Position = UDim2.fromOffset(36, 30),
        Size = UDim2.new(1, -72, 0, 25), BackgroundTransparency = 1, ClipsDescendants = true, BorderSizePixel = 0, ZIndex = 6})
    create("Frame", self.strip, {Name = "Baseline", Position = UDim2.new(0, 0, 1, -1),
        Size = UDim2.new(1, 0, 0, 1), BackgroundColor3 = muted, BackgroundTransparency = 0.78, BorderSizePixel = 0, ZIndex = 6})
    create("Frame", self.strip, {Name = "Center", AnchorPoint = Vector2.new(0.5, 0),
        Position = UDim2.new(0.5, 0, 0, 15), Size = UDim2.fromOffset(1, 10),
        BackgroundColor3 = accent, BorderSizePixel = 0, ZIndex = 7})
    self.contacts = create("Frame", self.root, {Name = "ContactRail", Position = UDim2.fromOffset(36, 55),
        Size = UDim2.new(1, -72, 0, 21), BackgroundTransparency = 1, ClipsDescendants = true, BorderSizePixel = 0, ZIndex = 6})
    self.leftLabel = label(self.root, "TurnLeft", 10, {Position = UDim2.fromOffset(3, 56),
        Size = UDim2.fromOffset(32, 18), Text = "", Visible = false})
    self.rightLabel = label(self.root, "TurnRight", 10, {AnchorPoint = Vector2.new(1, 0),
        Position = UDim2.new(1, -3, 0, 56), Size = UDim2.fromOffset(32, 18), Text = "", Visible = false})
    local cardinal = {[0] = "N", [45] = "NE", [90] = "E", [135] = "SE", [180] = "S", [225] = "SW", [270] = "W", [315] = "NW"}
    for degrees = 0, 355, 5 do
        local major = degrees % 15 == 0
        local tick = create("Frame", self.strip, {Name = "Tick_" .. degrees, AnchorPoint = Vector2.new(0.5, 1),
            Size = UDim2.fromOffset(1, major and 7 or 3), Position = UDim2.new(0, 0, 1, -1),
            BackgroundColor3 = major and ink or muted, BorderSizePixel = 0, Visible = false, ZIndex = 6})
        local caption
        if major then
            caption = label(self.strip, "Degrees_" .. degrees, cardinal[degrees] and 11 or 9, {
                AnchorPoint = Vector2.new(0.5, 0), Size = UDim2.fromOffset(36, 15), Position = UDim2.fromOffset(0, 0),
                Text = cardinal[degrees] or tostring(degrees), Visible = false, ZIndex = 6})
            caption.TextColor3 = cardinal[degrees] and ink or muted
        end
        self.ticks[#self.ticks + 1] = {degrees = degrees, tick = tick, label = caption}
    end
    for index = 1, 40 do
        local dot = create("Frame", self.contacts, {Name = "Contact_" .. index, AnchorPoint = Vector2.new(0.5, 0.5),
            Size = UDim2.fromOffset(6, 6), Position = UDim2.fromOffset(0, 6), BackgroundColor3 = hostile,
            BorderSizePixel = 0, Visible = false, ZIndex = 8})
        self.dotCorners[index] = create("UICorner", dot, {CornerRadius = UDim.new(1, 0)})
        self.dotStrokes[index] = create("UIStroke", dot, {Color = hostile, Thickness = 1, Transparency = 0.6})
        self.dotBadges[index] = label(dot, "Count", 8, {AnchorPoint = Vector2.new(0.5, 0.5),
            Position = UDim2.new(0.5, 0, 0.5, 0), Size = UDim2.fromOffset(14, 14), Text = "", Visible = false, ZIndex = 9})
        self.dotBadges[index].TextColor3 = Color3.fromRGB(14, 17, 26)
        self.dots[index] = dot
    end
    self.sectors = {"N", "NE", "E", "SE", "S", "SW", "W", "NW"}
    function self:update(camera, candidates, now)
        if self.destroyed or not camera then return end
        now = now or os.clock()
        candidates = candidates or {}
        set(self.root, "Visible", config.compass and not panel.Visible)
        if not config.compass or panel.Visible or now < self.nextUpdate then return end
        self.nextUpdate = now + 1 / 30
        if getFriendColor then friendColor = getFriendColor() or friendColor end
        local width = math.max(128, math.min(config.compassWidth or 520, camera.ViewportSize.X - 24))
        local railWidth = math.max(56, width - 72)
        set(self.root, "Size", UDim2.fromOffset(width, 76))
        set(self.root, "Position", UDim2.new(0.5, 0, 0, config.compassTop or 18))
        set(self.shell, "BackgroundTransparency", 1 - (config.compassOpacity or 0.82))
        set(self.friendLabel, "TextColor3", friendColor)
        set(self.enemyLabel, "Visible", width >= 280)
        set(self.friendLabel, "Visible", width >= 280)
        local look, origin = camera.CFrame.LookVector, camera.CFrame.Position
        self.heading = Overlay.bearing(look.X, look.Z, self.heading)
        local sector = self.sectors[math.floor((self.heading + 22.5) / 45) % 8 + 1]
        set(self.sectorLabel, "Text", sector)
        set(self.headingLabel, "Text", string.format("%03d°", math.floor(self.heading + 0.5) % 360))
        for _, entry in ipairs(self.ticks) do
            local x = Overlay.compassX(entry.degrees, self.heading, config.compassSpan)
            set(entry.tick, "Visible", x ~= nil)
            if entry.label then set(entry.label, "Visible", x ~= nil and x > 0.025 and x < 0.975) end
            if x then
                local fade = math.min(0.85, math.max(0, (math.abs(x - 0.5) - 0.35) / 0.15))
                set(entry.tick, "Position", UDim2.new(x, 0, 1, -1))
                set(entry.tick, "BackgroundTransparency", 0.18 + fade * 0.75)
                if entry.label then
                    set(entry.label, "Position", UDim2.new(x, 0, 0, 0))
                    set(entry.label, "TextTransparency", fade)
                end
            end
        end
        if now >= self.nextTargets then
            self.nextTargets = now + 0.1
            table.clear(self.targets)
            for _, record in ipairs(candidates) do
                if record.displayDistance <= config.maxDistance and ((record.friendFrame and config.compassFriends)
                    or (record.enemyFrame and config.compassEnemies)) then
                    self.targets[#self.targets + 1] = record
                end
            end
            table.sort(self.targets, function(a, b)
                if a.friendFrame ~= b.friendFrame then return a.friendFrame end
                if (a == state.lock) ~= (b == state.lock) then return a == state.lock end
                if a.displayDistance ~= b.displayDistance then return a.displayDistance < b.displayDistance end
                return a.order < b.order
            end)
            while #self.targets > config.compassMaxDots do table.remove(self.targets) end
        end
        table.clear(self.groups); table.clear(self.markers)
        local enemies, friends, left, right, leftEnemy, rightEnemy = 0, 0, 0, 0, false, false
        for _, record in ipairs(self.targets) do
            local friend = Friends.is(record)
            local eligible = registry[record.model] == record and record.allowedFrame
                and ((friend and config.compassFriends) or (not friend and record.enemyFrame and config.compassEnemies))
            if eligible then
                local head, root = bodyParts(record.model)
                local part = root or head
                if part then
                    local offset = part.Position - origin
                    if offset.Magnitude <= config.maxDistance and offset.X * offset.X + offset.Z * offset.Z >= 1e-8 then
                        if friend then friends = friends + 1 else enemies = enemies + 1 end
                        local bearing = Overlay.bearing(offset.X, offset.Z)
                        local x = Overlay.compassX(bearing, self.heading, config.compassSpan)
                        if x then
                            -- Aggregate close contacts of the same kind; separate rails keep colors readable.
                            x = math.max(7 / railWidth, math.min(1 - 7 / railWidth, x))
                            local cell = math.floor(x * railWidth / 14) * 2 + (friend and 1 or 0)
                            local marker = self.groups[cell]
                            if marker then
                                marker.count = marker.count + 1
                                marker.locked = marker.locked or record == state.lock
                            else
                                marker = {x = x, friend = friend, count = 1, distance = offset.Magnitude, locked = record == state.lock}
                                self.groups[cell] = marker
                                self.markers[#self.markers + 1] = marker
                            end
                        elseif (bearing - self.heading + 180) % 360 - 180 < 0 then
                            left, leftEnemy = left + 1, leftEnemy or not friend
                        else
                            right, rightEnemy = right + 1, rightEnemy or not friend
                        end
                    end
                end
            end
        end
        set(self.enemyLabel, "Text", string.format(width < 380 and "E  %02d" or "ENEMIES  %02d", enemies))
        set(self.friendLabel, "Text", string.format(width < 380 and "F  %02d" or "FRIENDS  %02d", friends))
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
        for index, dot in ipairs(self.dots) do
            local marker = self.markers[index]
            set(dot, "Visible", marker ~= nil)
            if marker then
                local color = marker.friend and friendColor or (marker.locked and accent or hostile)
                local size = marker.count > 1 and 12 or (marker.locked and 8 or (marker.friend and 8 or (marker.distance < 200 and 7 or 5)))
                set(dot, "Position", UDim2.new(marker.x, 0, 0, marker.friend and 15 or 6))
                set(dot, "BackgroundColor3", color)
                set(dot, "Size", UDim2.fromOffset(size, size))
                set(dot, "Rotation", marker.locked and marker.count == 1 and 45 or 0)
                set(self.dotCorners[index], "CornerRadius", marker.locked and marker.count == 1 and UDim.new(0, 2) or UDim.new(1, 0))
                set(self.dotStrokes[index], "Color", color)
                set(self.dotStrokes[index], "Transparency", marker.locked and 0.15 or 0.62)
                set(self.dotBadges[index], "Visible", marker.count > 1)
                if marker.count > 1 then set(self.dotBadges[index], "Text", tostring(marker.count)) end
            end
        end
    end
    self.config = config
    function self:destroy()
        if self.destroyed then return end
        self.destroyed = true
        self.root:Destroy()
        table.clear(self.targets); table.clear(self.markers); table.clear(self.groups)
    end
    return self
end

return createCompass
