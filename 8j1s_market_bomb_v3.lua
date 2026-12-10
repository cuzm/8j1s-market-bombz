
-- 8j1s market bomb
-- Dark / light dashboard and per-rarity limits

local CoreGui = game:GetService("CoreGui")
local RS = game:GetService("ReplicatedStorage")
local UIS = game:GetService("UserInputService")
local TweenService = game:GetService("TweenService")
local Players = game:GetService("Players")

for _, name in ipairs({"VXNQR_AutoBuy", "8j1s_MarketBomb"}) do
    local old = CoreGui:FindFirstChild(name)
    if old then old:Destroy() end
end

local Trade = RS:WaitForChild("Nameroll")
    :WaitForChild("Remotes")
    :WaitForChild("Trade")

if not Trade:IsA("RemoteFunction") then
    warn("[8j1s] Invalid Trade remote")
    return
end

-- Configuration

local CONFIG = {
    IdleRefresh = 5,
    RetryDelay = 8,
    RememberTime = 300,
    StatsRefresh = 0.25,
    LatencyWindow = 500,
    MaxLogEntries = 100,
    MaxHistoryEntries = 100,
    ErrorDelay = 0.5
}

local function rgb(r,g,b) return Color3.fromRGB(r,g,b) end
local THEMES = {
    Dark = {
        bg=rgb(17,18,21), panel=rgb(25,26,30), surface=rgb(34,36,41),
        hover=rgb(47,49,55), border=rgb(66,68,76), accent=rgb(10,132,255),
        text=rgb(245,245,247), muted=rgb(153,155,165), green=rgb(48,209,88),
        red=rgb(255,69,58), yellow=rgb(255,214,10), selected=rgb(36,57,85),
        white=rgb(255,255,255), primaryHover=rgb(0,112,225)
    },
    Light = {
        bg=rgb(245,245,247), panel=rgb(254,254,254), surface=rgb(233,234,238),
        hover=rgb(221,224,230), border=rgb(199,201,208), accent=rgb(0,102,204),
        text=rgb(28,28,30), muted=rgb(100,100,110), green=rgb(20,126,72),
        red=rgb(196,43,53), yellow=rgb(157,99,0), selected=rgb(218,232,252),
        white=rgb(255,255,255), primaryHover=rgb(0,83,175)
    }
}
local themeName = "Dark"
local C = THEMES[themeName]
local perRarityMode = false
local rarityRules = {}
local rarityRows = {}
local rarityRuleError
local refreshRules
local refreshRuleSpending
local applyTheme
local WINDOW_W, WINDOW_H = 720, 680
local PAGE_X, PAGE_Y = 236, 76


local enabled = false
local workerRunning = false
local browsing = false
local workerToken = 0
local currentListings = {}
local selectedRarities = {}
local attempted = {}
local purchased = {}
local logs = {}
local history = {}
local connections = {}

local activeTab = "Control"
local activityFilter = "All"
local soundEnabled = false
local minimized = false
local antiAfkEnabled = true
local antiAfkCount = 0
local antiAfkError = nil

-- Session statistics

local function newStats()
    return {
        scans = 0,
        listings = 0,
        eligible = 0,
        processed = 0,
        attempts = 0,
        bought = 0,
        failed = 0,
        gone = 0,
        errors = 0,
        spent = 0,
        spentByRarity = {},

        scanTotal = 0,
        scanSamples = 0,
        buyTotal = 0,
        buySamples = 0,

        lastScan = nil,
        lastBuy = nil,
        lastCycle = nil,

        samples = {
            browse = {values = {}, next = 1},
            buy = {values = {}, next = 1},
            filter = {values = {}, next = 1}
        },
        started = os.clock()
    }
end

local stats = newStats()

-- Fixed-size rolling buffers. Percentiles are calculated only in the UI.
local function recordLatency(kind, duration)
    local buffer = stats.samples[kind]
    buffer.values[buffer.next] = duration
    buffer.next = buffer.next % CONFIG.LatencyWindow + 1
end

local function latencySummary(buffer)
    local values = table.clone(buffer.values)
    local n = #values
    if n == 0 then return nil end
    table.sort(values)
    local sum = 0
    for _, value in ipairs(values) do sum += value end
    local function percentile(p)
        return values[math.max(1, math.ceil(n * p))]
    end
    return {
        n = n, min = values[1], avg = sum / n,
        p50 = percentile(0.5), p95 = percentile(0.95),
        p99 = percentile(0.99), max = values[n]
    }
end

-- Utilities

local activeTweens = setmetatable({}, {__mode = "k"})
local colorProperties = {BackgroundColor3=true, TextColor3=true, PlaceholderColor3=true, ScrollBarImageColor3=true, Color=true}

local function make(class, props, parent)
    local obj = Instance.new(class)

    for key, value in pairs(props) do
        obj[key] = value
        if colorProperties[key] and typeof(value) == "Color3" then
            obj:SetAttribute("ThemeColor_" .. key, true)
        end
    end

    obj.Parent = parent
    return obj
end

local function corner(parent, radius)
    return make("UICorner", {
        CornerRadius = UDim.new(0, radius or 8)
    }, parent)
end

local function stroke(parent)
    return make("UIStroke", {
        Color = C.border,
        Transparency = 0.60,
        Thickness = 1
    }, parent)
end

local function animate(obj, props, duration)
    local prior = activeTweens[obj]
    if prior then prior:Cancel() end
    local t = TweenService:Create(obj,
        TweenInfo.new(duration or 0.18, Enum.EasingStyle.Quint, Enum.EasingDirection.Out), props)
    activeTweens[obj] = t
    t:Play()
    return t
end

local function connect(signal, callback)
    local connection = signal:Connect(callback)
    table.insert(connections, connection)
    return connection
end

local function formatNumber(value)
    value = tonumber(value) or 0

    if value ~= value
        or value == math.huge
        or value == -math.huge then
        return "--"
    end

    local formatted = string.format("%.0f", value)

    while true do
        local changed

        formatted, changed = formatted:gsub(
            "^(-?%d+)(%d%d%d)",
            "%1,%2"
        )

        if changed == 0 then
            break
        end
    end

    return formatted
end

local function compact(value)
    if value >= 1e15 then
        return string.format("%.2fQa", value / 1e15)
    elseif value >= 1e12 then
        return string.format("%.2fT", value / 1e12)
    elseif value >= 1e9 then
        return string.format("%.2fB", value / 1e9)
    elseif value >= 1e6 then
        return string.format("%.2fM", value / 1e6)
    elseif value >= 1e3 then
        return string.format("%.2fK", value / 1e3)
    end

    return formatNumber(value)
end

local multipliers = {
    k = 1e3,
    m = 1e6,
    b = 1e9,
    t = 1e12,
    qa = 1e15
}

local function parsePrice(text)
    text = tostring(text or "")
        :lower()
        :gsub("[%$, ]", "")

    local number, suffix = text:match(
        "^(%d*%.?%d+)([a-z]*)$"
    )

    number = tonumber(number)

    if not number then return nil end

    if suffix ~= "" then
        local multiplier = multipliers[suffix]
        if not multiplier then return nil end
        number *= multiplier
    end

    if number ~= number
        or number == math.huge
        or number < 0 then
        return nil
    end

    return number
end

local function serverTime()
    local ok, value = pcall(function()
        return workspace:GetServerTimeNow()
    end)

    return ok and value or os.time()
end

local function elapsed(seconds)
    seconds = math.floor(seconds)

    return string.format(
        "%02d:%02d:%02d",
        math.floor(seconds / 3600),
        math.floor(seconds / 60) % 60,
        seconds % 60
    )
end

local function ms(value)
    return value
        and string.format("%.0f ms", value)
        or "--"
end

-- GUI

local gui = make("ScreenGui", {
    Name = "8j1s_MarketBomb",
    ResetOnSpawn = false,
    ZIndexBehavior = Enum.ZIndexBehavior.Sibling
}, CoreGui)

local main = make("Frame", {
    Size = UDim2.fromOffset(WINDOW_W, WINDOW_H),
    Position = UDim2.fromScale(0.5, 0.5),
    AnchorPoint = Vector2.new(0.5, 0.5),
    BackgroundColor3 = C.bg,
    BorderSizePixel = 0,
    ClipsDescendants = true
}, gui)

corner(main, 24)
stroke(main)

local scale = make("UIScale", {
    Scale = 1
}, main)

local function fitScreen()
    local camera = workspace.CurrentCamera

    if camera then
        local viewport = camera.ViewportSize

        scale.Scale = math.max(0.1, math.min(
            1,
            (viewport.X - 24) / WINDOW_W,
            (viewport.Y - 24) / WINDOW_H
        ))
    end
end

fitScreen()

if workspace.CurrentCamera then
    connect(
        workspace.CurrentCamera:GetPropertyChangedSignal(
            "ViewportSize"
        ),
        fitScreen
    )
end

local function label(parent, text, x, y, w, h, size, color)
    return make("TextLabel", {
        Position = UDim2.fromOffset(x, y),
        Size = UDim2.fromOffset(w, h),
        BackgroundTransparency = 1,
        Text = text,
        TextColor3 = color or C.text,
        TextSize = size or 12,
        Font = Enum.Font.Gotham,
        TextXAlignment = Enum.TextXAlignment.Left,
        TextTruncate = Enum.TextTruncate.AtEnd
    }, parent)
end

local function button(parent, text, x, y, w, h, callback)
    local obj = make("TextButton", {
        Position = UDim2.fromOffset(x, y),
        Size = UDim2.fromOffset(w, h),
        BackgroundColor3 = C.surface,
        BorderSizePixel = 0,
        Text = text,
        TextSize = 12,
        Font = Enum.Font.GothamMedium,
        TextColor3 = C.text,
        AutoButtonColor = false
    }, parent)

    corner(obj, 11)

    obj.MouseEnter:Connect(function()
        animate(obj, {
            BackgroundColor3 = obj:GetAttribute("Primary") and C.primaryHover or C.hover
        })
    end)

    obj.MouseLeave:Connect(function()
        animate(obj, {
            BackgroundColor3 = obj:GetAttribute("Primary") and C.accent or C.surface
        })
    end)

    if callback then
        obj.MouseButton1Click:Connect(callback)
    end

    return obj
end

local function input(parent, default, placeholder, x, y, w)
    local obj = make("TextBox", {
        Position = UDim2.fromOffset(x, y),
        Size = UDim2.fromOffset(w, 36),
        BackgroundColor3 = C.surface,
        BorderSizePixel = 0,
        Text = default,
        PlaceholderText = placeholder,
        PlaceholderColor3 = C.muted,
        TextColor3 = C.text,
        Font = Enum.Font.Gotham,
        TextSize = 12,
        ClearTextOnFocus = false,
        TextXAlignment = Enum.TextXAlignment.Left
    }, parent)

    corner(obj, 10)
    local outline = stroke(obj)
    obj.Focused:Connect(function()
        outline.Color = C.accent
        outline.Transparency = 0.1
    end)
    obj.FocusLost:Connect(function()
        outline.Color = C.border
        outline.Transparency = 0.6
    end)

    make("UIPadding", {
        PaddingLeft = UDim.new(0, 10),
        PaddingRight = UDim.new(0, 10)
    }, obj)

    return obj
end

local function section(parent, text, x, y)
    local obj = label(
        parent, text, x, y,
        math.min(410, 428 - x), 18, 12, C.muted
    )

    obj.Font = Enum.Font.GothamMedium
    return obj
end

-- Header

local header = make("Frame", {
    Size = UDim2.new(1, 0, 0, 76),
    BackgroundColor3 = C.panel,
    BorderSizePixel = 0,
    Active = true
}, main)

local logoTile = make("Frame", {
    Position = UDim2.fromOffset(20, 17),
    Size = UDim2.fromOffset(42, 42),
    BackgroundColor3 = C.surface,
    BorderSizePixel = 0
}, header)
corner(logoTile, 13)
stroke(logoTile)

local logo = label(logoTile, "8", 0, 0, 42, 42, 24, C.accent)
logo.Font = Enum.Font.GothamBold
logo.TextXAlignment = Enum.TextXAlignment.Center

local title = label(
    header, "8j1s market bomb", 78, 12,
    340, 30, 23, C.text
)

title.Font = Enum.Font.GothamBold

label(
    header, "Marketplace workspace",
    78, 42, 290, 18, 12, C.muted
)

local themeButton = button(header, "Light mode", 544, 22, 110, 32, function()
    if applyTheme then applyTheme(themeName == "Dark" and "Light" or "Dark") end
end)
local minimizeButton = button(header, "−", 666, 22, 34, 32)

local body = make("Frame", {
    Position = UDim2.fromOffset(0, 76),
    Size = UDim2.new(1, 0, 1, -76),
    BackgroundTransparency = 1
}, main)

local sidebar = make("Frame", {
    Position = UDim2.fromOffset(0, 0),
    Size = UDim2.new(0, 200, 1, 0),
    BackgroundColor3 = C.surface,
    BorderSizePixel = 0
}, body)

make("Frame", {
    Position = UDim2.fromOffset(199, 0),
    Size = UDim2.new(0, 1, 1, 0),
    BackgroundColor3 = C.border,
    BackgroundTransparency = 0.45,
    BorderSizePixel = 0
}, sidebar)

local workspaceLabel = label(sidebar, "WORKSPACE", 20, 17, 160, 20, 10, C.muted)
workspaceLabel.Font = Enum.Font.GothamMedium

local pageTitle = label(body, "Control", PAGE_X, 10, 428, 32, 26, C.text)
pageTitle.Font = Enum.Font.GothamBold

local statusDot = make("Frame", {
    Position = UDim2.fromOffset(PAGE_X, 52),
    Size = UDim2.fromOffset(8, 8),
    BackgroundColor3 = C.muted,
    BorderSizePixel = 0
}, body)

corner(statusDot, 10)

local statusLabel = label(
    body, "Connecting...",
    PAGE_X + 16, 44, 412, 24, 12, C.muted
)

local function setStatus(text, color)
    if not gui.Parent then return end

    color = color or C.muted
    if statusLabel.Text ~= text then statusLabel.Text = text end
    if statusLabel.TextColor3 ~= color then
        statusLabel.TextColor3 = color
        statusDot.BackgroundColor3 = color
    end
end

-- Tab navigation

local pages = {}
local tabButtons = {}

local tabs = {
    "Control",
    "Rarity rules",
    "Statistics",
    "Latency",
    "Activity"
}

local redrawActivity
local refreshStats
local refreshLatency

local function showTab(name, noMotion)
    local changed = activeTab ~= name
    activeTab = name
    pageTitle.Text = name

    for key, page in pairs(pages) do
        page.Visible = key == name
        if key == name then
            page.Position = UDim2.fromOffset(PAGE_X, PAGE_Y + (changed and not noMotion and 8 or 0))
            if changed and not noMotion then
                animate(page, {Position = UDim2.fromOffset(PAGE_X, PAGE_Y)}, 0.24)
            end
        end
    end

    for key, tab in pairs(tabButtons) do
        tab.TextColor3 = key == name and C.text or C.muted
        if noMotion then
            tab.BackgroundColor3 = key == name and C.selected or C.surface
        else
            animate(tab, {BackgroundColor3 = key == name and C.selected or C.surface})
        end
    end

    if name == "Activity" and redrawActivity then
        redrawActivity()
    elseif name == "Statistics" and refreshStats then
        refreshStats()
    elseif name == "Latency" and refreshLatency then
        refreshLatency()
    elseif name == "Rarity rules" and refreshRules then
        refreshRules()
        refreshRuleSpending()
    end
end

for index, name in ipairs(tabs) do
    local tab = button(
        sidebar,
        name,
        14,
        46 + (index - 1) * 48,
        172,
        42,
        function()
            showTab(name)
        end
    )

    tab.TextXAlignment = Enum.TextXAlignment.Left
    make("UIPadding", {PaddingLeft = UDim.new(0, 13)}, tab)
    tabButtons[name] = tab
    -- Restore the selected appearance after the general hover handler.
    tab.MouseLeave:Connect(function()
        animate(tab, {
            BackgroundColor3 = activeTab == name and C.selected or C.surface
        })
    end)

    pages[name] = make("Frame", {
        Position = UDim2.fromOffset(PAGE_X, PAGE_Y),
        Size = UDim2.fromOffset(428, 510),
        BackgroundTransparency = 1,
        Visible = name == "Control"
    }, body)
end

local control = pages.Control
local statistics = pages.Statistics
local activity = pages.Activity
local latency = pages.Latency
local rulesPage = pages["Rarity rules"]

-- Control page

section(control, "Global maximum asking price", 0, 0)

local maxPrice = input(
    control, "1,000,000",
    "Maximum price", 0, 20, 428
)

maxPrice.TextSize = 19
maxPrice.Font = Enum.Font.GothamMedium
maxPrice.Size = UDim2.fromOffset(428, 42)

local presets = {
    {"1K", "1,000"},
    {"10K", "10,000"},
    {"100K", "100,000"},
    {"1M", "1,000,000"},
    {"10M", "10,000,000"}
}

for i, preset in ipairs(presets) do
    button(
        control, preset[1],
        (i - 1) * 87,
        69, 80, 27,
        function()
            maxPrice.Text = preset[2]
        end
    )
end

section(control, "Item name", 0, 108)

local nameFilter = input(
    control, "",
    "Blank = any item name",
    0, 130, 428
)

section(control, "Global rarity selection", 0, 179)

local rarityScroll = make("ScrollingFrame", {
    Position = UDim2.fromOffset(0, 199),
    Size = UDim2.fromOffset(428, 64),
    BackgroundColor3 = C.panel,
    BorderSizePixel = 0,
    CanvasSize = UDim2.fromOffset(0, 0),
    AutomaticCanvasSize = Enum.AutomaticSize.Y,
    ScrollBarThickness = 3,
    ScrollBarImageColor3 = C.accent
}, control)

corner(rarityScroll, 7)

make("UIGridLayout", {
    CellSize = UDim2.fromOffset(98, 26),
    CellPadding = UDim2.fromOffset(6, 4),
    SortOrder = Enum.SortOrder.LayoutOrder
}, rarityScroll)

make("UIPadding", {
    PaddingTop = UDim.new(0, 3),
    PaddingLeft = UDim.new(0, 4)
}, rarityScroll)

local raritySignature = ""
local rarityButtons = {}

local function updateRarityStyles()
    local any = next(selectedRarities) == nil

    for rarity, obj in pairs(rarityButtons) do
        local selected

        if rarity == "Any" then
            selected = any
        else
            selected = selectedRarities[rarity] == true
        end

        obj.TextColor3 = selected
            and C.accent
            or C.muted
        obj.BackgroundColor3 = selected and C.selected or C.surface
    end
end

local function updateRarities(listings)
    local found = {}

    for _, item in pairs(listings) do
        if type(item) == "table"
            and type(item.t) == "string"
            and item.t ~= "" then

            found[item.t] = true
        end
    end

    for rarity in pairs(selectedRarities) do
        found[rarity] = true
    end

    local values = {}

    for rarity in pairs(found) do
        values[#values + 1] = rarity
    end

    table.sort(values)
    table.insert(values, 1, "Any")

    local signature = table.concat(values, "\31")

    if signature == raritySignature then
        return
    end

    raritySignature = signature

    for _, obj in pairs(rarityButtons) do
        obj:Destroy()
    end

    table.clear(rarityButtons)

    for index, rarity in ipairs(values) do
        local obj = button(
            rarityScroll,
            rarity,
            0, 0, 98, 26,
            function()
                if rarity == "Any" then
                    table.clear(selectedRarities)
                else
                    selectedRarities[rarity] =
                        not selectedRarities[rarity]
                        and true
                        or nil
                end

                updateRarityStyles()
            end
        )

        obj.LayoutOrder = index
        rarityButtons[rarity] = obj
        obj.MouseLeave:Connect(function()
            local selected = rarity == "Any" and next(selectedRarities) == nil
                or selectedRarities[rarity] == true
            animate(obj, {BackgroundColor3 = selected and C.selected or C.surface})
        end)
    end

    updateRarityStyles()
end

updateRarities({})

-- Session limits

section(control, "Session budget · 0 = unlimited", 0, 275)
section(control, "Purchase limit", 254, 275)

local budgetInput = input(
    control, "0", "Budget",
    0, 297, 240
)

local quantityInput = input(
    control, "0", "Unlimited",
    254, 297, 174
)

for _, obj in ipairs({
    maxPrice,
    budgetInput,
    quantityInput
}) do
    obj.FocusLost:Connect(function()
        local value = parsePrice(obj.Text)

        -- Preserve fractional values rather than silently rounding limits.
        if value and value == math.floor(value) then
            obj.Text = formatNumber(value)
        end
    end)
end

local soundButton
soundButton = button(
    control,
    "Sound alerts: OFF",
    0, 346, 207, 34,
    function()
        soundEnabled = not soundEnabled
        soundButton.Text = soundEnabled
            and "Sound alerts: ON"
            or "Sound alerts: OFF"
        soundButton.TextColor3 = soundEnabled
            and C.green
            or C.muted
    end
)

local antiAfkButton = button(control, "Anti-AFK: On", 220, 346, 208, 34)

local idleCard = make("Frame", {
    Position = UDim2.new(0, 14, 1, -155),
    Size = UDim2.fromOffset(172, 132),
    BackgroundColor3 = C.panel,
    BorderSizePixel = 0
}, sidebar)
corner(idleCard, 13)
stroke(idleCard)
label(idleCard, "Session activity", 12, 9, 132, 20, 12, C.muted)
local idleState = label(idleCard, "Waiting for idle", 12, 33, 132, 21, 12, C.green)
local idleCount = label(idleCard, "Inputs sent: 0", 12, 57, 132, 18, 11, C.muted)
local idleTest = button(idleCard, "Test Anti-AFK", 10, 87, 152, 32)

local function refreshAntiAfk()
    antiAfkButton.Text = antiAfkEnabled and "Anti-AFK: On" or "Anti-AFK: Off"
    antiAfkButton.TextColor3 = antiAfkEnabled and C.green or C.muted
    idleCount.Text = "Inputs sent: " .. tostring(antiAfkCount)
    if not antiAfkEnabled then
        idleState.Text = "Disabled"
        idleState.TextColor3 = C.muted
    elseif antiAfkError then
        idleState.Text = "Input unavailable"
        idleState.TextColor3 = C.red
    elseif antiAfkCount > 0 then
        idleState.Text = "Last input sent"
        idleState.TextColor3 = C.green
    else
        idleState.Text = "Waiting for idle"
        idleState.TextColor3 = C.green
    end
end

antiAfkButton.MouseButton1Click:Connect(function()
    antiAfkEnabled = not antiAfkEnabled
    antiAfkError = nil
    refreshAntiAfk()
end)
refreshAntiAfk()

-- Optional notification sound.
-- Uses an existing Roblox client sound asset.

local sound = make("Sound", {
    SoundId = "rbxasset://sounds/electronicpingshort.wav",
    Volume = 0.5
}, gui)

local toggle = button(
    control,
    "Start automation",
    0, 394, 428, 48
)

toggle.TextSize = 15
toggle:SetAttribute("Primary", true)
toggle.BackgroundColor3 = C.accent
toggle.TextColor3 = C.white

local function updateToggle()
    toggle.Text = enabled
        and "Stop automation"
        or "Start automation"

    toggle.TextColor3 = C.white
end

-- Per-rarity limits. Blank maximum disables a rarity; budget 0/blank is unlimited.
-- Rules are opt-in and never fall back to global limits while enabled.
local ruleModeButton = button(rulesPage, "", 0, 0, 428, 42)
local ruleHint = label(rulesPage, "", 0, 49, 428, 34, 12, C.muted)
ruleHint.TextWrapped = true
ruleHint.TextTruncate = Enum.TextTruncate.None
local controlModeHint = label(control, "", 0, 448, 428, 30, 12, C.muted)
controlModeHint.TextWrapped = true
controlModeHint.TextTruncate = Enum.TextTruncate.None
label(rulesPage, "Rarity / spent", 10, 90, 135, 20, 11, C.muted)
label(rulesPage, "Max per item", 151, 90, 127, 20, 11, C.muted)
label(rulesPage, "Session budget", 287, 90, 127, 20, 11, C.muted)
local ruleScroll = make("ScrollingFrame", {
    Position = UDim2.fromOffset(0, 116), Size = UDim2.fromOffset(428, 316),
    BackgroundColor3 = C.panel, BorderSizePixel = 0,
    ScrollBarThickness = 3, ScrollBarImageColor3 = C.accent,
    AutomaticCanvasSize = Enum.AutomaticSize.Y, CanvasSize = UDim2.fromOffset(0,0),
    ScrollingDirection = Enum.ScrollingDirection.Y
}, rulesPage)
corner(ruleScroll, 14)
make("UIListLayout", {Padding=UDim.new(0, 6), SortOrder=Enum.SortOrder.LayoutOrder}, ruleScroll)
make("UIPadding", {PaddingTop=UDim.new(0, 8), PaddingBottom=UDim.new(0, 8), PaddingLeft=UDim.new(0, 8), PaddingRight=UDim.new(0, 8)}, ruleScroll)
local ruleFooter = label(rulesPage, "", 0, 440, 428, 42, 12, C.muted)
ruleFooter.TextWrapped = true
ruleFooter.TextTruncate = Enum.TextTruncate.None
local knownRarityOrder = {common=1, uncommon=2, rare=3, epic=4, legendary=5, mythic=6, exotic=7, secret=8}

local function rarityKey(value)
    return type(value) == "string" and value:lower() or ""
end

local function updateRuleMode()
    ruleModeButton.Text = perRarityMode and "Individual rarity limits  ·  ON" or "Individual rarity limits  ·  OFF"
    ruleModeButton.TextColor3 = perRarityMode and C.accent or C.text
    ruleHint.Text = perRarityMode and "Only configured rarities qualify. The overall session budget still applies." or "Enable rarity rules to replace the global price and rarity selection with individual limits."
    controlModeHint.Text = perRarityMode and "Rarity rules active · global price and rarity selection are ignored." or "Global pricing active · customise individual limits in Rarity rules."
end

local function validateRules()
    local errorText
    local count = 0
    for key, row in pairs(rarityRows) do
        local maxText = row.maximum.Text:match("^%s*(.-)%s*$")
        local budgetText = row.budget.Text:match("^%s*(.-)%s*$")
        local maximum = maxText ~= "" and parsePrice(maxText) or nil
        local budget = budgetText == "" and 0 or parsePrice(budgetText)
        if (maxText ~= "" and maximum == nil) or budget == nil then
            errorText = "Invalid limit for " .. row.name
        end
        if maximum ~= nil and budget ~= nil then
            rarityRules[key] = {maximum=maximum, budget=budget}
            count += 1
        else
            rarityRules[key] = nil
        end
    end
    rarityRuleError = errorText or (count == 0 and "Set at least one rarity maximum" or nil)
    ruleFooter.Text = rarityRuleError or (tostring(count) .. " configured · blank max disables · blank or 0 budget = unlimited")
    ruleFooter.TextColor3 = errorText and C.red or C.muted
end

local function addRarityRule(name)
    local key = rarityKey(name)
    if key == "" or key == "any" or rarityRows[key] then return end
    local row = make("Frame", {Size=UDim2.new(1,-4,0,58), BackgroundColor3=C.surface, BorderSizePixel=0,
        LayoutOrder=knownRarityOrder[key] or 100}, ruleScroll)
    corner(row, 10)
    local nameLabel = label(row, name, 8, 6, 125, 21, 13, C.text)
    nameLabel.Font = Enum.Font.GothamMedium
    local spent = label(row, "Spent: 0", 8, 30, 125, 18, 11, C.muted)
    local maxBox = input(row, "", "Off", 139, 11, 124)
    local budgetBox = input(row, "", "Unlimited", 272, 11, 124)
    rarityRows[key] = {name=name, maximum=maxBox, budget=budgetBox, spent=spent}
    for _, field in ipairs({maxBox,budgetBox}) do
        field:GetPropertyChangedSignal("Text"):Connect(validateRules)
        field.FocusLost:Connect(function()
            local number = parsePrice(field.Text)
            if number and number == math.floor(number) then field.Text = formatNumber(number) end
        end)
    end
    validateRules()
end

refreshRules = function()
    for _, item in pairs(currentListings) do
        if type(item) == "table" and type(item.t) == "string" then addRarityRule(item.t) end
    end
end
refreshRuleSpending = function()
    for key, row in pairs(rarityRows) do
        row.spent.Text = "Spent: " .. compact(stats.spentByRarity[key] or 0)
    end
end
-- Initial choices requested by the user; additional tiers are discovered from actual browse data.
addRarityRule("Legendary")
addRarityRule("Mythic")
ruleModeButton.Activated:Connect(function()
    perRarityMode = not perRarityMode
    updateRuleMode()
    validateRules()
end)
updateRuleMode()
validateRules()

-- Statistics page

local statLabels = {}

local function statCell(key, title, index, color)
    local column = (index - 1) % 3
    local row = math.floor((index - 1) / 3)

    local cell = make("Frame", {
        Position = UDim2.fromOffset(
            column * 145,
            row * 72
        ),
        Size = UDim2.fromOffset(138, 64),
        BackgroundColor3 = C.panel,
        BorderSizePixel = 0
    }, statistics)

    corner(cell, 13)
    stroke(cell)

    label(
        cell, title,
        10, 7, 118, 16, 11, C.muted
    )

    local value = label(
        cell, "--",
        10, 27, 118, 28, 21,
        color or C.text
    )

    value.Font = Enum.Font.GothamBold
    statLabels[key] = value
end

statCell("scans", "Total scans", 1, C.accent)
statCell("listings", "Live listings", 2)
statCell("eligible", "Eligible", 3, C.accent)

statCell("bought", "Purchased", 4, C.green)
statCell("failed", "Failed buys", 5, C.red)
statCell("gone", "Unavailable", 6, C.yellow)

statCell("spent", "Total spent", 7, C.green)
statCell("success", "Success rate", 8)
statCell("rate", "Scans / sec", 9, C.accent)

statCell("scan", "Last browse", 10)
statCell("buy", "Last buy", 11)
statCell("cycle", "Last cycle", 12)

statCell("avgScan", "Avg browse", 13)
statCell("avgBuy", "Avg buy", 14)
statCell("errors", "Browse errors", 15, C.red)

local sessionLabel = label(
    statistics,
    "Session: 00:00:00",
    0, 365, 428, 20, 11, C.muted
)

local processedLabel = label(
    statistics,
    "Listings processed: 0",
    0, 386, 428, 20, 11, C.muted
)

refreshStats = function()
    statLabels.scans.Text = formatNumber(stats.scans)
    statLabels.listings.Text = formatNumber(stats.listings)
    statLabels.eligible.Text = formatNumber(stats.eligible)
    statLabels.bought.Text = formatNumber(stats.bought)
    statLabels.failed.Text = formatNumber(stats.failed)
    statLabels.gone.Text = formatNumber(stats.gone)
    statLabels.spent.Text = compact(stats.spent)
    statLabels.errors.Text = formatNumber(stats.errors)

    statLabels.success.Text = stats.attempts > 0
        and string.format(
            "%.1f%%",
            stats.bought / stats.attempts * 100
        )
        or "--"

    statLabels.rate.Text = enabled
        and stats.lastCycle
        and string.format(
            "%.1f",
            1000 / math.max(stats.lastCycle, 1)
        )
        or "--"

    statLabels.scan.Text = ms(stats.lastScan)
    statLabels.buy.Text = ms(stats.lastBuy)
    statLabels.cycle.Text = ms(stats.lastCycle)

    statLabels.avgScan.Text = ms(
        stats.scanSamples > 0
        and stats.scanTotal / stats.scanSamples
        or nil
    )

    statLabels.avgBuy.Text = ms(
        stats.buySamples > 0
        and stats.buyTotal / stats.buySamples
        or nil
    )

    sessionLabel.Text =
        "Session: " .. elapsed(os.clock() - stats.started)

    processedLabel.Text =
        "Listings processed: " .. formatNumber(stats.processed)
end

-- Latency page
-- Last 500 completed requests per category, including failed requests.
-- Filter measures local candidate collection and sorting together.
local latencyLabels = {}
local latencyHead = label(latency, "Request timings", 0, 0, 428, 28, 19, C.text)
latencyHead.Font = Enum.Font.GothamBold
label(latency, "Rolling window · up to 500 samples per metric", 0, 30, 428, 18, 11, C.muted)

local latencyCard = make("Frame", {
    Position = UDim2.fromOffset(0, 62),
    Size = UDim2.fromOffset(428, 308),
    BackgroundColor3 = C.panel,
    BorderSizePixel = 0
}, latency)
corner(latencyCard, 15)
stroke(latencyCard)

local metrics = {
    {"Samples", "n"}, {"Minimum", "min"},
    {"Average", "avg"}, {"Median", "p50"},
    {"P95", "p95"}, {"P99", "p99"},
    {"Maximum", "max"}
}

for index, kind in ipairs({"browse", "buy", "filter"}) do
    local x = 112 + (index - 1) * 103
    local heading = label(latencyCard, kind:sub(1, 1):upper() .. kind:sub(2),
        x, 10, 98, 24, 12, C.accent)
    heading.TextXAlignment = Enum.TextXAlignment.Center
    latencyLabels[kind] = {}
    for row, metric in ipairs(metrics) do
        local value = label(latencyCard, "--", x, 37 + (row - 1) * 37,
            98, 32, 13, C.text)
        value.TextXAlignment = Enum.TextXAlignment.Center
        latencyLabels[kind][metric[2]] = value
    end
end

for row, metric in ipairs(metrics) do
    label(latencyCard, metric[1], 13, 37 + (row - 1) * 37,
        95, 32, 12, C.muted)
    make("Frame", {
        Position = UDim2.fromOffset(12, 35 + (row - 1) * 37),
        Size = UDim2.fromOffset(404, 1),
        BackgroundColor3 = C.border,
        BackgroundTransparency = 0.65,
        BorderSizePixel = 0
    }, latencyCard)
end

label(latency, "All durations in milliseconds. Browse includes idle requests.",
    0, 381, 428, 20, 10, C.muted)
label(latency, "P95/P99 describe slow samples, not server processing time.",
    0, 404, 428, 20, 10, C.muted)

refreshLatency = function()
    for kind, labels in pairs(latencyLabels) do
        local summary = latencySummary(stats.samples[kind])
        for key, obj in pairs(labels) do
            if not summary then
                obj.Text = "--"
            elseif key == "n" then
                obj.Text = tostring(summary.n)
            else
                obj.Text = string.format(kind == "filter" and "%.3f" or "%.1f",
                    summary[key])
            end
        end
    end
end

-- Activity page

local logScroll = make("ScrollingFrame", {
    Position = UDim2.fromOffset(0, 42),
    Size = UDim2.fromOffset(428, 404),
    BackgroundColor3 = C.panel,
    BorderSizePixel = 0,
    ScrollBarThickness = 4,
    ScrollBarImageColor3 = C.accent,
    CanvasSize = UDim2.fromOffset(0, 0),
    AutomaticCanvasSize = Enum.AutomaticSize.Y,
    ScrollingDirection = Enum.ScrollingDirection.Y
}, activity)

corner(logScroll, 8)

make("UIListLayout", {
    Padding = UDim.new(0, 5),
    SortOrder = Enum.SortOrder.LayoutOrder
}, logScroll)

make("UIPadding", {
    PaddingTop = UDim.new(0, 7),
    PaddingBottom = UDim.new(0, 7),
    PaddingLeft = UDim.new(0, 7),
    PaddingRight = UDim.new(0, 7)
}, logScroll)

local activityDirty = true
local logColors = {
    Info = C.accent,
    Purchase = C.green,
    Error = C.red,
    Unavailable = C.yellow
}

local function addLog(kind, message)
    local entry = {
        time = os.date("%H:%M:%S"),
        kind = kind,
        message = tostring(message)
    }

    logs[#logs + 1] = entry

    if #logs > CONFIG.MaxLogEntries then
        table.remove(logs, 1)
    end

    activityDirty = true
end

-- Anti-AFK is event-driven; it does not run inside the marketplace worker.
-- VirtualUser is permission-restricted and may be unavailable in some clients.
local function sendIdleInput()
    if not gui.Parent then return end
    local ok, err = pcall(function()
        local virtualUser = game:GetService("VirtualUser")
        local camera = workspace.CurrentCamera
        virtualUser:CaptureController()
        virtualUser:ClickButton2(Vector2.new(0, 0), camera and camera.CFrame or CFrame.new())
    end)

    if ok then
        antiAfkCount += 1
        antiAfkError = nil
        addLog("Info", "Anti-AFK input sent")
    else
        antiAfkError = tostring(err)
        addLog("Error", "Anti-AFK input failed: " .. antiAfkError)
        warn("[8j1s] Anti-AFK: " .. antiAfkError)
    end

    refreshAntiAfk()
end

if Players.LocalPlayer then
    connect(Players.LocalPlayer.Idled, function()
        if antiAfkEnabled then
            sendIdleInput()
        end
    end)
else
    antiAfkError = "LocalPlayer unavailable"
    refreshAntiAfk()
end

idleTest.MouseButton1Click:Connect(function()
    if antiAfkEnabled then
        sendIdleInput()
    end
end)

local function addHistory(item)
    history[#history + 1] = {
        time = os.date("%H:%M:%S"),
        kind = "Purchase",
        message = tostring(item.n or item.id)
            .. " | "
            .. tostring(item.t or "?")
            .. " | "
            .. formatNumber(item.p)
    }

    if #history > CONFIG.MaxHistoryEntries then
        table.remove(history, 1)
    end

    activityDirty = true
end

redrawActivity = function()
    for _, obj in ipairs(logScroll:GetChildren()) do
        if obj:IsA("Frame") then
            obj:Destroy()
        end
    end

    local source = activityFilter == "History"
        and history
        or logs

    local order = 0

    for i = #source, 1, -1 do
        local entry = source[i]

        if activityFilter == "All"
            or activityFilter == "History"
            or entry.kind == activityFilter then

            order += 1

            local row = make("Frame", {
                Size = UDim2.new(1, -4, 0, 48),
                BackgroundColor3 = C.surface,
                BorderSizePixel = 0,
                LayoutOrder = order
            }, logScroll)

            corner(row, 6)

            local color = logColors[entry.kind] or C.muted

            label(
                row,
                entry.time .. "  |  " .. entry.kind:upper(),
                9, 4, 380, 15, 9, color
            )

            local messageLabel = label(
                row, entry.message, 9, 21, 380, 24, 11, C.text
            )
            messageLabel.TextWrapped = true
            messageLabel.TextTruncate = Enum.TextTruncate.None
            messageLabel.TextYAlignment = Enum.TextYAlignment.Top
        end
    end

    if order == 0 then
        local row = make("Frame", {
            Size = UDim2.new(1, -4, 0, 48),
            BackgroundTransparency = 1
        }, logScroll)

        label(
            row, "No activity to display",
            9, 8, 380, 25, 11, C.muted
        )
    end

    activityDirty = false
end

local filters = {
    {"All", "All"},
    {"Buys", "Purchase"},
    {"Errors", "Error"},
    {"Gone", "Unavailable"},
    {"History", "History"}
}

local filterButtons = {}

for i, info in ipairs(filters) do
    local obj = button(
        activity,
        info[1],
        (i - 1) * 87,
        0, 80, 30,
        function()
            activityFilter = info[2]

            for key, btn in pairs(filterButtons) do
                btn.TextColor3 =
                    key == activityFilter
                    and C.accent
                    or C.muted
            end

            logScroll.CanvasPosition = Vector2.zero
            redrawActivity()
        end
    )

    filterButtons[info[2]] = obj
end

filterButtons.All.TextColor3 = C.accent

button(
    activity,
    "Clear activity",
    0, 456, 428, 34,
    function()
        table.clear(logs)
        redrawActivity()
    end
)

-- Market API
-- Confirmed remote calls only.

local function browse()
    if browsing then
        return nil, "Browse already in progress"
    end

    browsing = true

    local started = os.clock()

    local ok, result = pcall(function()
        return Trade:InvokeServer("browse")
    end)

    browsing = false

    local duration = (os.clock() - started) * 1000

    stats.lastScan = duration
    stats.scanTotal += duration
    stats.scanSamples += 1
    recordLatency("browse", duration)

    if not ok then
        return nil, tostring(result)
    end

    if type(result) ~= "table"
        or result.ok ~= true
        or type(result.list) ~= "table" then
        return nil, "Invalid browse response"
    end

    return result.list
end

local function buy(item)
    local started = os.clock()

    local ok, result = pcall(function()
        return Trade:InvokeServer("buy", item.id)
    end)

    local duration = (os.clock() - started) * 1000

    stats.lastBuy = duration
    stats.buyTotal += duration
    stats.buySamples += 1
    recordLatency("buy", duration)

    if not ok then
        return false, tostring(result), false, true
    end

    if type(result) ~= "table" or type(result.ok) ~= "boolean" then
        return false, "Invalid buy response", false, true
    end

    return result.ok == true,
        tostring(result.reason or "Purchase failed"),
        result.gone == true
end

-- Filters

local function readSettings()
    local maximum = parsePrice(maxPrice.Text)
    local budget = parsePrice(budgetInput.Text)
    local quantity = parsePrice(quantityInput.Text)

    if (not perRarityMode and not maximum) or not budget or not quantity then
        return nil, "Invalid price or session limit"
    end

    if perRarityMode and rarityRuleError then
        return nil, rarityRuleError
    end

    if quantity ~= math.floor(quantity) then
        return nil, "Purchase limit must be a whole number"
    end

    return {
        maximum = maximum,
        useRarityRules = perRarityMode,
        budget = budget,
        quantity = quantity,
        name = nameFilter.Text:lower(),
        anyRarity = next(selectedRarities) == nil
    }
end

local function eligible(item, settings, now)
    if type(item) ~= "table" then return false end

    local id = item.id
    local price = item.p

    if type(id) ~= "string"
        or type(price) ~= "number"
        or price ~= price
        or price == math.huge
        or price < 0 then
        return false
    end

    if purchased[id] then
        return false
    end

    if settings.useRarityRules then
        local key = rarityKey(item.t)
        local rule = rarityRules[key]
        if not rule or price > rule.maximum then return false end
        if rule.budget > 0 and (stats.spentByRarity[key] or 0) + price > rule.budget then
            return false
        end
    elseif price > settings.maximum or (not settings.anyRarity and not selectedRarities[item.t]) then
        return false
    end

    if type(item.e) == "number"
        and item.e <= now then
        return false
    end

    if settings.name ~= ""
        and not tostring(item.n or "")
            :lower()
            :find(settings.name, 1, true) then
        return false
    end

    if settings.budget > 0
        and stats.spent + price > settings.budget then
        return false
    end

    local previous = attempted[id]

    if previous
        and now - previous < CONFIG.RetryDelay then
        return false
    end

    return true
end

local function scanListings(listings, settings)
    local started = os.clock()
    local candidates = {}
    local count = 0
    local now = serverTime()

    for _, item in pairs(listings) do
        count += 1

        if eligible(item, settings, now) then
            candidates[#candidates + 1] = item
        end
    end

    stats.listings = count
    stats.processed += count
    stats.eligible = #candidates

    table.sort(candidates, function(a, b)
        return a.p < b.p
    end)

    recordLatency("filter", (os.clock() - started) * 1000)
    return candidates
end

-- Worker

local runWorker
local setEnabled

local function stopReason(settings)
    if settings.quantity > 0
        and stats.bought >= settings.quantity then
        return "Purchase limit reached"
    end

    if settings.budget > 0
        and stats.spent >= settings.budget then
        return "Session budget reached"
    end

    return nil
end

runWorker = function()
    if workerRunning or not enabled then
        return
    end

    workerRunning = true
    workerToken += 1

    local token = workerToken

    task.spawn(function()
        local lastScanStarted
        local lastPrune = os.clock()
        local consecutiveErrors = 0
        local lastSettingsError

        local function running()
            return enabled
                and gui.Parent ~= nil
                and workerToken == token
        end

        local ok, workerError = xpcall(function()
            while running() do
                if browsing then
                    task.wait()
                    continue
                end

                local settings, settingsError = readSettings()

                if not settings then
                    setStatus(settingsError, C.red)

                    if lastSettingsError ~= settingsError then
                        addLog("Error", settingsError)
                        lastSettingsError = settingsError
                    end

                    task.wait(0.25)
                    continue
                end

                lastSettingsError = nil

                local reason = stopReason(settings)

                if reason then
                    setEnabled(false, reason)
                    break
                end

                local scanStarted = os.clock()

                if lastScanStarted then
                    stats.lastCycle =
                        (scanStarted - lastScanStarted) * 1000
                end

                lastScanStarted = scanStarted

                setStatus("Monitoring marketplace", C.green)

                local listings, err = browse()

                stats.scans += 1

                if not running() then
                    break
                end

                if not listings then
                    consecutiveErrors += 1
                    stats.errors += 1

                    setStatus("Recovering from request error", C.yellow)
                    addLog("Error", err)

                    task.wait(math.min(
                        CONFIG.ErrorDelay * consecutiveErrors,
                        5
                    ))

                    continue
                end

                if consecutiveErrors > 0 then
                    addLog("Info", "Market connection recovered")
                    consecutiveErrors = 0
                end

                currentListings = listings

                settings = readSettings()

                if not settings then
                    continue
                end

                local candidates =
                    scanListings(listings, settings)

                for _, item in ipairs(candidates) do
                    if not running() then break end

                    -- Revalidate current filters and limits
                    -- before each purchase.

                    local liveSettings = readSettings()

                    if not liveSettings then break end

                    local limitReason = stopReason(liveSettings)

                    if limitReason then
                        setEnabled(false, limitReason)
                        break
                    end

                    local now = serverTime()

                    if not eligible(
                        item,
                        liveSettings,
                        now
                    ) then
                        continue
                    end

                    attempted[item.id] = now
                    stats.attempts += 1

                    setStatus(
                        "Purchasing " ..
                        tostring(item.n or item.id),
                        C.accent
                    )

                    local success, reason, gone, uncertain = buy(item)

                    if success then
                        stats.bought += 1
                        stats.spent += item.p
                        local key = rarityKey(item.t)
                        stats.spentByRarity[key] = (stats.spentByRarity[key] or 0) + item.p
                        purchased[item.id] = true

                        addHistory(item)

                        addLog(
                            "Purchase",
                            tostring(item.n or item.id)
                                .. " | "
                                .. tostring(item.t or "?")
                                .. " | "
                                .. formatNumber(item.p)
                        )

                        if soundEnabled and gui.Parent then
                            pcall(function()
                                sound:Play()
                            end)
                        end

                        if running() then
                            setStatus(
                                "Purchase successful",
                                C.green
                            )
                        end

                        break

                    elseif uncertain then
                        stats.failed += 1
                        addLog("Error", "Purchase outcome unknown: " .. tostring(reason))
                        setEnabled(false, "Check inventory before restarting")
                        break

                    elseif gone then
                        stats.gone += 1

                        addLog(
                            "Unavailable",
                            tostring(item.n or item.id)
                                .. " is no longer available"
                        )

                    else
                        stats.failed += 1

                        addLog(
                            "Error",
                            "Buy failed: " .. tostring(reason)
                        )

                        task.wait(CONFIG.ErrorDelay)
                        break
                    end
                end

                if os.clock() - lastPrune >= 30 then
                    local now = serverTime()

                    for id, timestamp in pairs(attempted) do
                        if now - timestamp > CONFIG.RememberTime then
                            attempted[id] = nil
                        end
                    end

                    lastPrune = os.clock()
                end
            end
        end, debug.traceback)

        workerRunning = false

        if not ok then
            warn("[8j1s] " .. tostring(workerError))

            addLog(
                "Error",
                "Worker stopped: " .. tostring(workerError)
            )

            if gui.Parent then
                if enabled and workerToken == token then
                    setStatus(
                        "Recovering worker...",
                        C.yellow
                    )

                    task.delay(1, function()
                        if enabled and gui.Parent then
                            runWorker()
                        end
                    end)
                end
            end
        end

        if gui.Parent
            and enabled
            and workerToken ~= token then

            task.defer(runWorker)
        end
    end)
end

setEnabled = function(value, reason)
    if enabled == value then return end

    enabled = value
    updateToggle()

    if enabled then
        stats.lastCycle = nil

        addLog("Info", "Automation enabled")
        setStatus("Starting scanner", C.accent)
        runWorker()
    else
        workerToken += 1
        stats.eligible = 0

        addLog(
            "Info",
            reason or "Automation disabled"
        )

        setStatus(
            reason or "Automation disabled",
            C.muted
        )
    end
end

toggle.MouseButton1Click:Connect(function()
    setEnabled(not enabled)
end)

-- Reset statistics
-- Prevent resetting session limits during active purchases.

button(
    statistics,
    "Reset session",
    0, 448, 428, 36,
    function()
        if enabled or workerRunning or browsing then
            addLog(
                "Error",
                "Disable automation and wait for requests to finish"
            )

            setStatus(
                "Stop automation before resetting",
                C.yellow
            )

            return
        end

        stats = newStats()
        addLog("Info", "Session statistics reset")
        refreshStats()
    end
)

-- Minimise / restore

minimizeButton.MouseButton1Click:Connect(function()
    minimized = not minimized

    body.Visible = not minimized
    minimizeButton.Text = minimized and "+" or "−"

    animate(main, {
        Size = minimized
            and UDim2.fromOffset(WINDOW_W, 76)
            or UDim2.fromOffset(WINDOW_W, WINDOW_H)
    })
end)

-- Window dragging

local dragging = false
local dragStart
local startPosition

header.InputBegan:Connect(function(inputObject)
    if inputObject.UserInputType
        == Enum.UserInputType.MouseButton1 then

        dragging = true
        dragStart = inputObject.Position
        startPosition = main.Position
    end
end)

connect(UIS.InputChanged, function(inputObject)
    if dragging
        and inputObject.UserInputType
            == Enum.UserInputType.MouseMovement then

        local delta = inputObject.Position - dragStart

        main.Position = UDim2.new(
            startPosition.X.Scale,
            startPosition.X.Offset + delta.X,
            startPosition.Y.Scale,
            startPosition.Y.Offset + delta.Y
        )
    end
end)

connect(UIS.InputEnded, function(inputObject)
    if inputObject.UserInputType
        == Enum.UserInputType.MouseButton1 then

        dragging = false
    end
end)

-- Independent dashboard refresh
-- No UI rebuilding inside the main scan loop.

task.spawn(function()
    local lastLatencyRefresh = 0
    while gui.Parent do
        if not minimized then
            if activeTab == "Statistics" then
                refreshStats()
            elseif activeTab == "Rarity rules" then
                refreshRuleSpending()

            elseif activeTab == "Latency" and os.clock() - lastLatencyRefresh >= 1 then
                lastLatencyRefresh = os.clock()
                refreshLatency()

            elseif activeTab == "Activity"
                and activityDirty then

                redrawActivity()
            end
        end

        task.wait(CONFIG.StatsRefresh)
    end
end)

-- Rarity refresh
-- Kept outside the purchase worker.

task.spawn(function()
    while gui.Parent do
        if not minimized and activeTab == "Control" then
            updateRarities(currentListings)
        elseif not minimized and activeTab == "Rarity rules" then
            refreshRules()
        end

        task.wait(1)
    end
end)

-- Idle marketplace refresh

task.spawn(function()
    while gui.Parent do
        if not enabled
            and not workerRunning
            and not browsing then

            local listings, err = browse()

            if listings and gui.Parent then
                currentListings = listings

                local count = 0

                for _ in pairs(listings) do
                    count += 1
                end

                stats.listings = count

                if not enabled then
                    setStatus("Market connected", C.green)
                end

            elseif err and gui.Parent then
                stats.errors += 1

                if not enabled then
                    setStatus("Market request failed", C.red)
                    addLog("Error", err)
                end
            end
        end

        task.wait(CONFIG.IdleRefresh)
    end
end)

-- Cleanup

gui.Destroying:Connect(function()
    enabled = false
    workerToken += 1

    for _, connection in ipairs(connections) do
        connection:Disconnect()
    end

    table.clear(connections)
end)

-- Theme switch: apply palette to existing instances, then repaint semantic states.
-- Short page/hover/window animations are independent of market requests.
applyTheme = function(name)
    if name == themeName or not THEMES[name] then return end
    local previous = C
    local nextPalette = THEMES[name]
    -- Settle ongoing visual tweens before switching theme. Use nearest previous role
    -- for interpolated hover colors rather than retaining a mixed palette.
    local function roleOf(color)
        local best, distance
        for key, value in pairs(previous) do
            local d = (color.R-value.R)^2 + (color.G-value.G)^2 + (color.B-value.B)^2
            if distance == nil or d < distance then best, distance = key,d end
        end
        return best
    end
    local objects = main:GetDescendants()
    objects[#objects + 1] = main
    for _, obj in ipairs(objects) do
        if obj.Parent then
            local t = activeTweens[obj]
            if t and obj ~= main then t:Cancel() end
            if obj.Parent then
                for property in pairs(colorProperties) do
                    if obj:GetAttribute("ThemeColor_" .. property) then
                        local key = roleOf(obj[property])
                        if key then obj[property] = nextPalette[key] end
                    end
                end
            end
        end
    end
    themeName = name
    C = nextPalette
    logColors.Info, logColors.Purchase, logColors.Error, logColors.Unavailable = C.accent,C.green,C.red,C.yellow
    themeButton.Text = name == "Dark" and "Light mode" or "Dark mode"
    toggle.BackgroundColor3 = C.accent
    toggle.TextColor3 = C.white
    updateToggle()
    updateRarityStyles()
    updateRuleMode()
    validateRules()
    refreshAntiAfk()
    soundButton.TextColor3 = soundEnabled and C.green or C.muted
    for key, btn in pairs(filterButtons) do btn.TextColor3 = key == activityFilter and C.accent or C.muted end
    showTab(activeTab, true)
    local veil = make("Frame", {Size=UDim2.fromScale(1,1), BackgroundColor3=previous.bg,
        BackgroundTransparency=0.18, BorderSizePixel=0, ZIndex=100, Active=false}, main)
    corner(veil, 24)
    local fade = animate(veil, {BackgroundTransparency=1}, 0.24)
    fade.Completed:Connect(function() if veil.Parent then veil:Destroy() end end)
end

-- Initialisation

showTab("Control")
refreshStats()
updateToggle()

addLog("Info", "8j1s market bomb initialized")
setStatus("Connecting to marketplace", C.accent)
