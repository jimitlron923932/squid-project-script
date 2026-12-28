-- squid project loader
-- key gate -> decrypt -> run

local LINK_URL    = "https://link-center.net/11327754/kORfjqB6q9fI"
local KEYS_URL    = "https://raw.githubusercontent.com/jimitlron923932/squid-project-script/main/keys.txt"
local SCRIPT_URL  = "https://raw.githubusercontent.com/jimitlron923932/squid-project-script/main/script.enc"
local PASSPHRASE  = "rainbow-squid-2026-kmk-x9z4q7w2e5r8t1y6u3i0o9p8-aa"
local KEY_FILE    = "squid_project_key.txt"
local CACHE_HRS   = 24

local Players       = game:GetService("Players")
local TweenService  = game:GetService("TweenService")
local HttpService   = game:GetService("HttpService")
local CoreGui       = game:GetService("CoreGui")
local LocalPlayer   = Players.LocalPlayer

local function log(msg)
    print("[squid] " .. tostring(msg))
end

local function httpGet(url)
    local ok, res = pcall(function() return game:HttpGet(url) end)
    if ok and res and #res > 0 then return res end

    local requester = (syn and syn.request) or http_request or request
    if requester then
        local ok2, resp = pcall(requester, { Url = url, Method = "GET" })
        if ok2 and resp and resp.Body and #resp.Body > 0 then
            return resp.Body
        end
    end
    return nil
end

local function trim(s)
    return (s:gsub("^%s+", ""):gsub("%s+$", ""))
end

local function savedKey()
    if not (isfile and isfile(KEY_FILE)) then return nil end
    local raw = readfile(KEY_FILE)
    local sep = raw:find("|", 1, true)
    if not sep then return nil end
    local ts  = tonumber(raw:sub(1, sep - 1)) or 0
    local key = raw:sub(sep + 1)
    if os.time() - ts > CACHE_HRS * 3600 then return nil end
    return trim(key)
end

local function cacheKey(key)
    if writefile then
        pcall(writefile, KEY_FILE, tostring(os.time()) .. "|" .. key)
    end
end

local function validateKey(key)
    local body = httpGet(KEYS_URL)
    if not body then return false, "keys fetch failed" end
    key = trim(key)
    if key == "" then return false, "empty key" end
    for line in body:gmatch("[^\r\n]+") do
        if trim(line) == key then return true end
    end
    return false, "invalid key"
end

local B64CHARS = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/"
local B64MAP = {}
for i = 1, #B64CHARS do B64MAP[B64CHARS:sub(i, i)] = i - 1 end

local function b64dec(s)
    s = s:gsub("[^%w%+%/%=]", "")
    local pad = 0
    if s:sub(-2) == "==" then pad = 2 elseif s:sub(-1) == "=" then pad = 1 end
    s = s:gsub("=", "")
    local out = {}
    for i = 1, #s, 4 do
        local c1 = B64MAP[s:sub(i, i)]     or 0
        local c2 = B64MAP[s:sub(i + 1, i + 1)] or 0
        local c3 = B64MAP[s:sub(i + 2, i + 2)] or 0
        local c4 = B64MAP[s:sub(i + 3, i + 3)] or 0
        local n  = c1 * 262144 + c2 * 4096 + c3 * 64 + c4
        out[#out + 1] = string.char(math.floor(n / 65536) % 256)
        out[#out + 1] = string.char(math.floor(n / 256)   % 256)
        out[#out + 1] = string.char(n % 256)
    end
    local joined = table.concat(out)
    if pad > 0 then joined = joined:sub(1, #joined - pad) end
    return joined
end

local function keyStream(seed, n)
    local out = table.create(n)
    local a, b, c, d = 0, 0, 0, 0
    for i = 1, #seed do
        a = (a * 131 + string.byte(seed, i)) % 0x100000000
    end
    b = (a * 1664525 + 1013904223) % 0x100000000
    c = (a * 22695477 + 1) % 0x100000000
    d = (a * 214013 + 2531011) % 0x100000000
    for i = 1, n do
        a = (a * 1103515245 + 12345 + b) % 0x100000000
        b = (b * 1664525 + 1013904223 + c) % 0x100000000
        c = (c * 22695477 + 1 + d) % 0x100000000
        d = (d * 214013 + 2531011 + a) % 0x100000000
        out[i] = a % 256
    end
    return out
end

local function decrypt(blob)
    local header, body = blob:match("^(v1)|(%d+)|(.+)$"), nil
    local ver, srcLen, payload = blob:match("^(v1)|(%d+)|(.+)$")
    if ver ~= "v1" then return nil, "bad header" end
    srcLen = tonumber(srcLen) or 0
    local parts = {}
    for chunk in payload:gmatch("[^%.]+") do
        parts[#parts + 1] = b64dec(chunk)
    end
    local cipher = table.concat(parts)
    if #cipher < srcLen then return nil, "truncated cipher" end
    cipher = cipher:sub(1, srcLen)
    local ks = keyStream(PASSPHRASE, srcLen)
    local plain = table.create(srcLen)
    for i = 1, srcLen do
        plain[i] = string.char(bit32.bxor(string.byte(cipher, i), ks[i]))
    end
    return table.concat(plain)
end

local function runScript()
    local blob = httpGet(SCRIPT_URL)
    if not blob then log("script fetch failed"); return end
    local src, err = decrypt(blob)
    if not src then log("decrypt failed - " .. tostring(err)); return end
    local fn, cerr = loadstring(src)
    if not fn then log("compile failed: " .. tostring(cerr)); return end
    local ok, rerr = pcall(fn)
    if not ok then log("runtime error: " .. tostring(rerr)) end
end

local ACCENT = Color3.fromRGB(255, 72, 120)
local BG     = Color3.fromRGB(18, 18, 22)
local CARD   = Color3.fromRGB(26, 26, 32)
local TEXT   = Color3.fromRGB(235, 235, 240)
local MUTED  = Color3.fromRGB(150, 150, 160)

local function newCorner(radius, parent)
    local c = Instance.new("UICorner")
    c.CornerRadius = UDim.new(0, radius)
    c.Parent = parent
    return c
end

local function newStroke(color, thickness, parent)
    local s = Instance.new("UIStroke")
    s.Color = color
    s.Thickness = thickness
    s.Transparency = 0.4
    s.Parent = parent
    return s
end

local function askKey(onSubmit)
    local gui = Instance.new("ScreenGui")
    gui.Name = "SquidProjectKey"
    gui.IgnoreGuiInset = true
    gui.ResetOnSpawn = false
    gui.ZIndexBehavior = Enum.ZIndexBehavior.Sibling
    gui.DisplayOrder = 2147483647
    pcall(function()
        if gethui then gui.Parent = gethui()
        elseif syn and syn.protect_gui then syn.protect_gui(gui); gui.Parent = CoreGui
        else gui.Parent = CoreGui end
    end)
    if not gui.Parent then gui.Parent = LocalPlayer:WaitForChild("PlayerGui") end

    local dim = Instance.new("Frame")
    dim.BackgroundColor3 = Color3.new(0, 0, 0)
    dim.BackgroundTransparency = 1
    dim.Size = UDim2.fromScale(1, 1)
    dim.Parent = gui

    local card = Instance.new("Frame")
    card.AnchorPoint = Vector2.new(0.5, 0.5)
    card.Position = UDim2.fromScale(0.5, 0.52)
    card.Size = UDim2.fromOffset(380, 230)
    card.BackgroundColor3 = CARD
    card.BackgroundTransparency = 1
    card.Parent = gui
    newCorner(10, card)
    local stroke = newStroke(ACCENT, 1.4, card)

    local title = Instance.new("TextLabel")
    title.BackgroundTransparency = 1
    title.Position = UDim2.fromOffset(20, 18)
    title.Size = UDim2.new(1, -40, 0, 22)
    title.Font = Enum.Font.GothamBold
    title.TextSize = 17
    title.TextColor3 = TEXT
    title.TextXAlignment = Enum.TextXAlignment.Left
    title.Text = "Squid Project"
    title.TextTransparency = 1
    title.Parent = card

    local sub = Instance.new("TextLabel")
    sub.BackgroundTransparency = 1
    sub.Position = UDim2.fromOffset(20, 42)
    sub.Size = UDim2.new(1, -40, 0, 16)
    sub.Font = Enum.Font.Gotham
    sub.TextSize = 12
    sub.TextColor3 = MUTED
    sub.TextXAlignment = Enum.TextXAlignment.Left
    sub.Text = "Get your key from the link (copied to clipboard)"
    sub.TextTransparency = 1
    sub.Parent = card

    local linkBox = Instance.new("TextLabel")
    linkBox.Position = UDim2.fromOffset(20, 68)
    linkBox.Size = UDim2.new(1, -40, 0, 32)
    linkBox.BackgroundColor3 = BG
    linkBox.BackgroundTransparency = 1
    linkBox.Font = Enum.Font.Code
    linkBox.TextSize = 12
    linkBox.TextColor3 = ACCENT
    linkBox.TextXAlignment = Enum.TextXAlignment.Center
    linkBox.Text = LINK_URL
    linkBox.TextTransparency = 1
    linkBox.Parent = card
    newCorner(6, linkBox)

    local input = Instance.new("TextBox")
    input.Position = UDim2.fromOffset(20, 112)
    input.Size = UDim2.new(1, -40, 0, 36)
    input.BackgroundColor3 = BG
    input.BackgroundTransparency = 1
    input.Font = Enum.Font.Gotham
    input.TextSize = 13
    input.TextColor3 = TEXT
    input.PlaceholderText = "Paste key here"
    input.PlaceholderColor3 = MUTED
    input.Text = ""
    input.ClearTextOnFocus = false
    input.TextXAlignment = Enum.TextXAlignment.Center
    input.TextTransparency = 1
    input.Parent = card
    newCorner(6, input)
    newStroke(ACCENT, 1, input)

    local status = Instance.new("TextLabel")
    status.BackgroundTransparency = 1
    status.Position = UDim2.fromOffset(20, 152)
    status.Size = UDim2.new(1, -40, 0, 16)
    status.Font = Enum.Font.Gotham
    status.TextSize = 11
    status.TextColor3 = MUTED
    status.TextXAlignment = Enum.TextXAlignment.Center
    status.Text = ""
    status.TextTransparency = 1
    status.Parent = card

    local submit = Instance.new("TextButton")
    submit.Position = UDim2.fromOffset(20, 176)
    submit.Size = UDim2.new(1, -40, 0, 36)
    submit.BackgroundColor3 = ACCENT
    submit.BackgroundTransparency = 1
    submit.Font = Enum.Font.GothamBold
    submit.TextSize = 13
    submit.TextColor3 = Color3.new(1, 1, 1)
    submit.Text = "Submit"
    submit.TextTransparency = 1
    submit.AutoButtonColor = false
    submit.Parent = card
    newCorner(6, submit)

    pcall(function() setclipboard(LINK_URL) end)

    local fadeIn = TweenInfo.new(0.35, Enum.EasingStyle.Quad, Enum.EasingDirection.Out)
    TweenService:Create(dim, fadeIn, { BackgroundTransparency = 0.45 }):Play()
    TweenService:Create(card, fadeIn, { BackgroundTransparency = 0 }):Play()
    for _, obj in ipairs({ title, sub, linkBox, input, submit }) do
        TweenService:Create(obj, fadeIn, { BackgroundTransparency = obj:IsA("TextLabel") and 1 or 0, TextTransparency = 0 }):Play()
    end
    TweenService:Create(status, fadeIn, { TextTransparency = 0 }):Play()

    local closed = false
    local function close(result)
        if closed then return end
        closed = true
        local fadeOut = TweenInfo.new(0.25, Enum.EasingStyle.Quad, Enum.EasingDirection.In)
        TweenService:Create(dim, fadeOut, { BackgroundTransparency = 1 }):Play()
        TweenService:Create(card, fadeOut, { BackgroundTransparency = 1 }):Play()
        for _, obj in ipairs({ title, sub, linkBox, input, submit, status }) do
            TweenService:Create(obj, fadeOut, { BackgroundTransparency = 1, TextTransparency = 1 }):Play()
        end
        task.wait(0.28)
        gui:Destroy()
        onSubmit(result)
    end

    submit.MouseButton1Click:Connect(function()
        status.TextColor3 = MUTED
        status.Text = "Checking..."
        task.wait()
        local ok, err = validateKey(input.Text)
        if ok then
            local key = trim(input.Text)
            cacheKey(key)
            status.TextColor3 = Color3.fromRGB(100, 220, 140)
            status.Text = "Accepted"
            task.wait(0.45)
            close(true)
        else
            status.TextColor3 = Color3.fromRGB(255, 90, 110)
            status.Text = tostring(err or "invalid")
        end
    end)

    input.FocusLost:Connect(function(enter)
        if enter then submit.MouseButton1Click:Fire() end
    end)
end

local cached = savedKey()
if cached then
    local ok = select(1, validateKey(cached))
    if ok then
        runScript()
        return
    end
    pcall(function() if delfile then delfile(KEY_FILE) end end)
end

askKey(function(valid)
    if valid then runScript() end
end)
