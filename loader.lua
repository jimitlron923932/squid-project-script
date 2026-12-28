-- Squid Project key gate + auto-loader (encrypted payload).
--   loadstring(game:HttpGet("https://raw.githubusercontent.com/jimitlron923932/squid-project-script/main/loader.lua"))()

local LINK_URL   = "LINK_URL   = "https://link-center.net/11327754/kORfjqB6q9fI""
local KEYS_URL   = "https://raw.githubusercontent.com/jimitlron923932/squid-project-script/main/keys.txt"
local SCRIPT_URL = "https://raw.githubusercontent.com/jimitlron923932/squid-project-script/main/script.enc"
local PASSPHRASE = "rainbow-squid-2026-kmk-x9z4q7w2e5r8t1y6u3i0o9p8-aa"
local KEY_FILE   = "squid_project_key.txt"
local CACHE_HRS  = 24

local Players    = game:GetService("Players")
local TweenService = game:GetService("TweenService")
local lp = Players.LocalPlayer

local function httpGet(url)
    local ok, body = pcall(game.HttpGet, game, url)
    if ok and type(body) == "string" and #body > 0 then return body end
    local rq = request or http_request or (syn and syn.request)
    if rq then
        local ok2, r = pcall(rq, { Url = url, Method = "GET" })
        if ok2 and type(r) == "table" and type(r.Body) == "string" and #r.Body > 0 then return r.Body end
    end
    return nil
end

local function savedKey()
    if not (isfile and isfile(KEY_FILE)) then return nil end
    local ok, raw = pcall(readfile, KEY_FILE)
    if not ok or type(raw) ~= "string" then return nil end
    local ts, key = raw:match("^(%d+)|(.+)$")
    ts = tonumber(ts)
    if not ts or not key or os.time() - ts > CACHE_HRS * 3600 then return nil end
    return key
end
local function storeKey(key) pcall(function() writefile(KEY_FILE, os.time() .. "|" .. key) end) end

local function validateKey(key)
    if not key or key == "" then return false, "no key entered" end
    local list = httpGet(KEYS_URL)
    if not list then return false, "key server unreachable" end
    key = key:gsub("%s+", "")
    for line in list:gmatch("[^\r\n]+") do
        if line:gsub("%s+", "") == key then return true end
    end
    return false, "invalid key"
end

local B64I = {}; do local B = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/"
    for i = 1, #B do B64I[B:sub(i, i)] = i - 1 end end
local function b64dec(s)
    s = s:gsub("[^%w%+/=]", "")
    local pad = 0
    if s:sub(-2) == "==" then pad = 2 elseif s:sub(-1) == "=" then pad = 1 end
    s = s:gsub("=", "A")
    local out = {}
    for i = 1, #s, 4 do
        local a, b, c, d = B64I[s:sub(i, i)], B64I[s:sub(i+1, i+1)], B64I[s:sub(i+2, i+2)], B64I[s:sub(i+3, i+3)]
        local n = a * 262144 + b * 4096 + c * 64 + d
        out[#out + 1] = string.char(math.floor(n / 65536) % 256, math.floor(n / 256) % 256, n % 256)
    end
    local r = table.concat(out)
    return r:sub(1, #r - pad)
end

local function keyStream(seed, n)
    local out, a, b, c, d = table.create(n), 0, 0, 0, 0
    for i = 1, #seed do a = (a * 131 + string.byte(seed, i)) % 0x100000000 end
    b, c, d = (a * 1664525 + 1013904223) % 0x100000000, (a * 22695477 + 1) % 0x100000000, (a * 214013 + 2531011) % 0x100000000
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
    local size = tonumber(blob:match("^v1|(%d+)|"))
    local body = blob:match("^v1|%d+|(.+)$")
    if not size or not body then return nil end
    local parts = {}
    for p in body:gmatch("[^.]+") do parts[#parts + 1] = b64dec(p) end
    local cipher = table.concat(parts):sub(1, size)
    local ks = keyStream(PASSPHRASE, #cipher)
    local out = table.create(#cipher)
    for i = 1, #cipher do out[i] = string.char(bit32.bxor(string.byte(cipher, i), ks[i])) end
    return table.concat(out)
end

local function runScript()
    local blob = httpGet(SCRIPT_URL)
    if not blob then warn("[squid] could not fetch script"); return end
    local src = decrypt(blob)
    if not src then warn("[squid] decrypt failed - passphrase mismatch?"); return end
    local fn, cerr = loadstring(src)
    if not fn then warn("[squid] compile failed: " .. tostring(cerr)); return end
    local ok, rerr = pcall(fn)
    if not ok then warn("[squid] runtime: " .. tostring(rerr)) end
end

local function askKey()
    local result, done
    local gui = Instance.new("ScreenGui")
    gui.Name = "SquidKeyGate"; gui.ResetOnSpawn = false; gui.IgnoreGuiInset = true; gui.DisplayOrder = 1000
    local ok = pcall(function() gui.Parent = gethui and gethui() or game:GetService("CoreGui") end)
    if not ok then gui.Parent = lp:WaitForChild("PlayerGui") end
    local shade = Instance.new("Frame", gui)
    shade.Size = UDim2.fromScale(1, 1); shade.BackgroundColor3 = Color3.new(0, 0, 0)
    shade.BackgroundTransparency = 1; shade.BorderSizePixel = 0
    TweenService:Create(shade, TweenInfo.new(0.25), { BackgroundTransparency = 0.45 }):Play()
    local panel = Instance.new("Frame", gui)
    panel.AnchorPoint = Vector2.new(0.5, 0.5); panel.Position = UDim2.fromScale(0.5, 0.5)
    panel.Size = UDim2.fromOffset(380, 240); panel.BackgroundColor3 = Color3.fromRGB(16, 16, 22); panel.BorderSizePixel = 0
    Instance.new("UICorner", panel).CornerRadius = UDim.new(0, 12)
    local stroke = Instance.new("UIStroke", panel)
    stroke.Color = Color3.fromRGB(255, 72, 120); stroke.Thickness = 1.5; stroke.Transparency = 0.2
    local function label(txt, y, h, size, font, color)
        local l = Instance.new("TextLabel", panel)
        l.Position = UDim2.fromOffset(16, y); l.Size = UDim2.new(1, -32, 0, h)
        l.BackgroundTransparency = 1; l.Text = txt; l.TextColor3 = color
        l.Font = font; l.TextSize = size
        l.TextXAlignment = Enum.TextXAlignment.Left; l.TextYAlignment = Enum.TextYAlignment.Top; l.TextWrapped = true
        return l
    end
    label("SQUID PROJECT - KEY REQUIRED", 14, 22, 14, Enum.Font.GothamBlack, Color3.fromRGB(240, 240, 248))
    label("1. The link has been copied to your clipboard.\n2. Open it, complete the steps, copy the key.\n3. Paste it below and press Submit.", 42, 56, 12, Enum.Font.Gotham, Color3.fromRGB(170, 170, 185))
    local input = Instance.new("TextBox", panel)
    input.Position = UDim2.fromOffset(16, 110); input.Size = UDim2.new(1, -32, 0, 34)
    input.BackgroundColor3 = Color3.fromRGB(28, 28, 38); input.BorderSizePixel = 0
    input.Text = ""; input.PlaceholderText = "paste your key here"
    input.PlaceholderColor3 = Color3.fromRGB(110, 110, 130); input.TextColor3 = Color3.fromRGB(240, 240, 248)
    input.Font = Enum.Font.Code; input.TextSize = 13; input.ClearTextOnFocus = false
    Instance.new("UICorner", input).CornerRadius = UDim.new(0, 8)
    local ip = Instance.new("UIPadding", input); ip.PaddingLeft = UDim.new(0, 10); ip.PaddingRight = UDim.new(0, 10)
    local status = label("waiting for key...", 150, 18, 11, Enum.Font.Gotham, Color3.fromRGB(160, 160, 180))
    local function mkBtn(text, anchor, posX, color)
        local b = Instance.new("TextButton", panel)
        b.AnchorPoint = Vector2.new(anchor, 1); b.Position = UDim2.new(anchor, posX, 1, -16)
        b.Size = UDim2.fromOffset(150, 34); b.BackgroundColor3 = color
        b.Text = text; b.TextColor3 = Color3.new(1, 1, 1)
        b.Font = Enum.Font.GothamBold; b.TextSize = 13; b.AutoButtonColor = true
        Instance.new("UICorner", b).CornerRadius = UDim.new(0, 8)
        return b
    end
    local copyBtn   = mkBtn("Copy Link Again", 0, 16, Color3.fromRGB(42, 42, 56))
    local submitBtn = mkBtn("Submit", 1, -16, Color3.fromRGB(255, 72, 120))
    local function doCopy()
        pcall(function() setclipboard(LINK_URL) end)
        pcall(function() game:GetService("StarterGui"):SetCore("SendNotification", { Title = "Squid Project", Text = "Key link copied. Open your browser.", Duration = 6 }) end)
    end
    doCopy(); copyBtn.MouseButton1Click:Connect(doCopy)
    local function tryKey()
        local k = input.Text
        status.Text = "checking key..."; status.TextColor3 = Color3.fromRGB(160, 160, 180)
        submitBtn.AutoButtonColor = false; submitBtn.BackgroundColor3 = Color3.fromRGB(100, 100, 120)
        task.spawn(function()
            local ok, reason = validateKey(k)
            if ok then
                status.Text = "key accepted, loading script..."; status.TextColor3 = Color3.fromRGB(80, 220, 140)
                storeKey(k:gsub("%s+", "")); task.wait(0.4); result = k; done = true
            else
                status.Text = "rejected: " .. tostring(reason); status.TextColor3 = Color3.fromRGB(255, 90, 110)
                submitBtn.AutoButtonColor = true; submitBtn.BackgroundColor3 = Color3.fromRGB(255, 72, 120)
            end
        end)
    end
    submitBtn.MouseButton1Click:Connect(tryKey)
    input.FocusLost:Connect(function(enter) if enter then tryKey() end end)
    while not done do task.wait(0.1) end
    TweenService:Create(panel, TweenInfo.new(0.2), { BackgroundTransparency = 1 }):Play()
    TweenService:Create(shade, TweenInfo.new(0.2), { BackgroundTransparency = 1 }):Play()
    task.wait(0.25); gui:Destroy(); return result
end

local key = savedKey()
if key and validateKey(key) then runScript(); return end
if askKey() then runScript() end
