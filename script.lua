-- Squid menu: speed + extended reach + kill aura | made by kmk
-- Reach: hooks the knife's GetPartBoundsInBox check (client side) and widens it in front of you.
-- Aura: fires the knife's own DamageEvent(weapon, part) at every player inside the aura range, no swing needed.
-- Speed: small per-frame CFrame step, never touches WalkSpeed. Everything starts OFF.
-- Exclusion: players picked in the menu are skipped by reach and the aura (stored by UserId).
-- Push: the game's F push runs inside an Actor (PlayerGui.Controls), a separate Luau VM, so the push hook is installed there
--       with run_on_actor and driven over a comm channel; hooks in the main VM never see that script's calls.
-- Jump rope: the game's A / D balance prompt is client side (Gui["Jump Rope"].Keys.Left / .Right); the Game page can press it for you.
-- Noclip: client side only (character parts stop colliding). Catches falls out of the map, stops at kill zones, and moves you out of walls when it is switched off.
local env = getgenv and getgenv() or _G
if env.__MilkSquid then pcall(env.__MilkSquid.destroy) end

local Players = game:GetService("Players")
local UIS = game:GetService("UserInputService")
local RunService = game:GetService("RunService")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local lp = Players.LocalPlayer

local CONFIG = {
	BoostDefault = 6, BoostMax = 30,
	ReachDefault = 10, ReachMin = 4, ReachMax = 500,  -- studs (cap raised; the server decides what it accepts)
	WidthDefault = 7, WidthMin = 3, WidthMax = 60,    -- box width/height (aim forgiveness)
	TargetsDefault = 5, TargetsMax = 20,
	-- kill aura
	AuraRangeDefault = 25, AuraRangeMin = 5, AuraRangeMax = 500, -- studs, measured root to root
	AuraTargetsDefault = 5, AuraTargetsMax = 20,
	AuraShotGap = 0.03,   -- seconds between DamageEvent shots inside one round (same gap the reach hook uses)
	MenuKey = Enum.KeyCode.Delete,
}
local MAIN_H = 620

local S = {
	speed = false, boost = CONFIG.BoostDefault,
	noclip = false, noclipStatus = "noclip off",
	reach = false, reachLen = CONFIG.ReachDefault, reachWidth = CONFIG.WidthDefault,
	multi = true, maxTargets = CONFIG.TargetsDefault, around = true,
	aura = false, auraRange = CONFIG.AuraRangeDefault, auraTargets = CONFIG.AuraTargetsDefault,
	auraDry = false, auraStatus = "aura off",
	push = false, pushLen = 12, pushWidth = 4, pushAround = true, pushMulti = true, pushTargets = 3, pushAway = true, safeOn = false, safeHp = 30, safeHas = false, safeX = 0, safeY = 0, safeZ = 0, safeStatus = "no safe spot saved yet", pushStatus = "push reach off",
	antiPush = false, antiPushStatus = "anti-push off", antiSafe = false, antiSafeSpeed = 6, antiSafeHits = 0, antiSafeStatus = "anti push safe off",
	tpStatus = "pick a player and press TP",
	bypass = false, bypassHold = 0.04, bypassOffset = 3, bypassStatus = "bypass off",
	gongAuto = false, gongDry = false, gongPace = 1000, gongStatus = "auto gonggi off",
	last = "no swing yet", hooked = false,
	excluded = {}, -- [UserId] = true: reach and aura never touch these players
}
local conns, syncs = {}, {}
local hbConn, auraConn, gui, main
local noclipOff -- assigned by the noclip block; panic() and destroy() call it so noclip really turns off
local flyOff -- assigned by the fly block; panic() and destroy() call it so the fly really turns off
local AP = {} -- anti-push entry points (AP.set, AP.off), filled by the anti-push block; one local because the chunk is near Luau's 200-local limit

local fireServer = Instance.new("RemoteEvent").FireServer

local function syncAll() for _, f in ipairs(syncs) do f() end end

----------------------------------------------------------------- reach
-- find other characters' parts inside the extended box, nearest first
local function pickTargets(gpb, findFirst, rootCF, L, W, params, myChar, around)
	local boxCF, boxSize
	if around then
		boxCF, boxSize = rootCF, Vector3.new(L * 2, L * 2, L * 2)
	else
		boxCF, boxSize = rootCF * CFrame.new(0, 0, -(L / 2)), Vector3.new(W, W, L)
	end
	local parts = gpb(workspace, boxCF, boxSize, params)
	local origin = rootCF.Position
	local picked = {}
	for _, p in ipairs(parts) do
		local d = (p.Position - origin).Magnitude
		if not around or d <= L then
			local a = p.Parent
			for _ = 1, 3 do
				if not a or a == workspace then break end
				if a ~= myChar and findFirst(a, "Humanoid") then
					table.insert(picked, { part = p, char = a, d = d })
					break
				end
				a = a.Parent
			end
		end
	end
	table.sort(picked, function(x, y) return x.d < y.d end)
	local out, perChar, seen = table.create(#picked), {}, {}
	for i, e in ipairs(picked) do
		out[i] = e.part
		if not seen[e.char] then
			seen[e.char] = true
			table.insert(perChar, { char = e.char, part = e.part, d = e.d })
		end
	end
	return out, (picked[1] and picked[1].d or nil), perChar
end

local function installHook()
	if env.__MilkSquidHooked then return true end
	if typeof(hookmetamethod) ~= "function" or typeof(getnamecallmethod) ~= "function" or typeof(checkcaller) ~= "function" then
		return false
	end
	local gpb = workspace.GetPartBoundsInBox
	local findFirst = game.FindFirstChild
	local fire = fireServer
	local old
	local function handler(self, ...)
		local method = getnamecallmethod()
		local R = env.__MilkSquidReach
		if R and not checkcaller() then
			if method == "GetPartBoundsInBox" and R.reach and self == workspace then
				local ok, res = pcall(function(cf, size, params)
					if typeof(params) ~= "OverlapParams" then return nil end
					-- only the knife's check: its filter excludes workspace.GAME
					local isWeapon = false
					local gameFolder = findFirst(workspace, "GAME")
					for _, f in ipairs(params.FilterDescendantsInstances) do
						if f == gameFolder then isWeapon = true break end
					end
					if not isWeapon then return nil end
					local myChar = lp.Character
					local root = myChar and findFirst(myChar, "HumanoidRootPart")
					if not root then return nil end
					local targets, nearest, perChar = pickTargets(gpb, findFirst, root.CFrame, R.reachLen, R.reachWidth, params, myChar, R.around)
					if #targets > 0 then
						R.pending = perChar
						R.last = string.format("swing: %d player(s) in reach, nearest %.1f studs", #perChar, nearest)
						return targets
					end
					R.pending = nil
					R.last = "swing: nothing in extended reach"
					return nil
				end, ...)
				local cb = R.onUpdate
				if cb then task.defer(cb) end
				if ok and res then return res end
				if setnamecallmethod then setnamecallmethod(method) end
			elseif method == "FireServer" and self.Name == "DamageEvent" then
				local remote = self
				local weapon, firstPart = ...
				pcall(function()
					local myChar = lp.Character
					local root = myChar and findFirst(myChar, "HumanoidRootPart")
					local pending = R.pending
					R.pending = nil
					if root and typeof(firstPart) == "Instance" then
						R.sent = string.format("hit sent on %s at %.1f studs", firstPart.Parent and firstPart.Parent.Name or "?", (firstPart.Position - root.Position).Magnitude)
					end
					-- the knife already sends the nearest player; send the rest of the swing's targets too
					if R.reach and R.multi and pending and #pending > 1 then
						local lastIdx = math.min(#pending, R.maxTargets)
						if lastIdx > 1 then
							task.spawn(function()
								for i = 2, lastIdx do
									fire(remote, weapon, pending[i].part)
									task.wait(0.03)
								end
							end)
							R.sent = (R.sent or "") .. string.format(" + %d more", lastIdx - 1)
						end
					end
				end)
				local cb = R.onUpdate
				if cb then task.defer(cb) end
				if setnamecallmethod then setnamecallmethod(method) end
			end
		end
		return old(self, ...)
	end
	old = hookmetamethod(game, "__namecall", newcclosure and newcclosure(handler) or handler)
	env.__MilkSquidHooked = true
	return true
end

----------------------------------------------------------------- player exclusion layer
-- Sits on top of the reach hook. While reach is on it (1) adds excluded players' characters to the knife's
-- overlap filter, so neither the knife nor the widened box can see them, and (2) drops any DamageEvent aimed at them.
-- The hook is installed once per session and calls the current load's functions through env.__MilkSquidExcl.
local getByUserId = Players.GetPlayerByUserId
local getFromCharacter = Players.GetPlayerFromCharacter

-- the excluded Player that owns this part (walks up through accessories/tools), or nil
local function excludedOwner(part)
	if typeof(part) ~= "Instance" then return nil end
	local a = part.Parent
	for _ = 1, 4 do
		if not a or a == workspace then return nil end
		local pl = getFromCharacter(Players, a)
		if pl then return S.excluded[pl.UserId] and pl or nil end
		a = a.Parent
	end
	return nil
end

-- copy of the knife's OverlapParams with every excluded character added to the Exclude filter; nil = leave as is
local function withExclusions(params)
	if typeof(params) ~= "OverlapParams" or params.FilterType ~= Enum.RaycastFilterType.Exclude then return nil end
	local filter = params.FilterDescendantsInstances
	local gameFolder = game.FindFirstChild(workspace, "GAME")
	local isWeapon = false
	for _, f in ipairs(filter) do
		if f == gameFolder then isWeapon = true break end
	end
	if not isWeapon then return nil end
	local merged = table.clone(filter)
	for userId in pairs(S.excluded) do
		local pl = getByUserId(Players, userId)
		local ch = pl and pl.Character
		if ch then table.insert(merged, ch) end
	end
	local np = OverlapParams.new()
	np.FilterType = params.FilterType
	np.FilterDescendantsInstances = merged
	np.MaxParts = params.MaxParts
	np.CollisionGroup = params.CollisionGroup
	np.RespectCanCollide = params.RespectCanCollide
	return np
end

env.__MilkSquidExcl = { owner = excludedOwner, filter = withExclusions }

local function installExclusionLayer()
	if env.__MilkSquidExclLayer then return true end
	if typeof(hookmetamethod) ~= "function" or typeof(getnamecallmethod) ~= "function" or typeof(checkcaller) ~= "function" then
		return false
	end
	local old
	local function handler(self, ...)
		local R = env.__MilkSquidReach
		local X = env.__MilkSquidExcl
		if R and X and R.reach and next(R.excluded) ~= nil and not checkcaller() then
			local method = getnamecallmethod()
			if method == "GetPartBoundsInBox" and self == workspace then
				local cf, size, params = ...
				local ok, np = pcall(X.filter, params)
				if setnamecallmethod then setnamecallmethod(method) end
				if ok and np then return old(self, cf, size, np) end
			elseif method == "FireServer" and self.Name == "DamageEvent" then
				local _, part = ...
				local ok, owner = pcall(X.owner, part)
				if setnamecallmethod then setnamecallmethod(method) end
				if ok and owner then
					R.last = "blocked hit: " .. owner.Name .. " is excluded"
					local cb = R.onUpdate
					if cb then task.defer(cb) end
					return
				end
			end
		end
		return old(self, ...)
	end
	old = hookmetamethod(game, "__namecall", newcclosure and newcclosure(handler) or handler)
	env.__MilkSquidExclLayer = true
	return true
end

----------------------------------------------------------------- kill aura
-- The knife is a MeshPart named "Weapon" parented to the character, with a LocalScript "WeaponScript" inside.
local function currentWeapon()
	local c = lp.Character
	local w = c and c:FindFirstChild("Weapon")
	if w and w:IsA("BasePart") and w:FindFirstChild("WeaponScript") then return w end
	return nil
end

-- the knife's own cooldown, read from Weapon.Configuration attribute "Cooldown"
local function weaponCooldown(w)
	local cfg = w:FindFirstChild("Configuration")
	local cd = cfg and cfg:GetAttribute("Cooldown")
	if typeof(cd) == "number" and cd > 0 and cd < 60 then return cd end
	return nil
end

local function canAttack()
	local gs = ReplicatedStorage:FindFirstChild("GAMESETTINGS")
	return gs ~= nil and gs:GetAttribute("CanAttack") == true
end

-- every other living player inside the aura range, nearest first, capped to maxTargets
local function auraTargets(range, maxN)
	local myChar = lp.Character
	local root = myChar and myChar:FindFirstChild("HumanoidRootPart")
	if not root then return {} end
	local origin = root.Position
	local found = {}
	for _, p in ipairs(Players:GetPlayers()) do
		if p ~= lp and not S.excluded[p.UserId] then
			local c = p.Character
			local hum = c and c:FindFirstChildOfClass("Humanoid")
			local tr = c and (c:FindFirstChild("HumanoidRootPart") or c:FindFirstChild("Head"))
			if hum and tr and hum.Health > 0 and not c:FindFirstChildOfClass("ForceField") then
				local d = (tr.Position - origin).Magnitude
				if d <= range then
					table.insert(found, { name = p.Name, part = tr, d = d })
				end
			end
		end
	end
	table.sort(found, function(a, b) return a.d < b.d end)
	for i = #found, maxN + 1, -1 do found[i] = nil end
	return found
end

local function setAuraStatus(msg)
	if S.auraStatus ~= msg then S.auraStatus = msg; task.defer(syncAll) end
end

local auraNext, auraBusy = 0, false

-- Server distance bypass: before firing a damage/push/pole packet, stamp my HRP CFrame next to the target so the server's
-- own distance check reads a position inside its window. We yield one physics tick to let the position replicate, fire, yield
-- again so the server consumes the packet against the stamped position, then restore. Skipped if root is anchored (invisible
-- ghost owns the body) or no valid target. The call-site passes a `fire()` closure that performs the actual FireServer.
local function myRoot() local c = lp.Character; return c and c:FindFirstChild("HumanoidRootPart") end
local function bypassFire(targetHrp, fire)
	if not S.bypass then fire(); return end
	local root = myRoot()
	if not root or root.Anchored then fire(); return end
	if typeof(targetHrp) ~= "Instance" or not targetHrp:IsA("BasePart") or not targetHrp.Parent then fire(); return end
	local save = root.CFrame
	local tc = targetHrp.CFrame
	local back = tc.LookVector * -math.max(S.bypassOffset, 0.5)
	local hold = math.max(S.bypassHold, 0)
	root.CFrame = tc + back + Vector3.new(0, 0.2, 0)
	if hold > 0 then task.wait(hold) else RunService.Heartbeat:Wait() end
	fire()
	if hold > 0 then task.wait(hold) else RunService.Heartbeat:Wait() end
	if root.Parent then root.CFrame = save end
	S.bypassStatus = string.format("bypass: stamped at %.1f studs", (tc.Position - save.Position).Magnitude)
end

local function auraStep()
	if not S.aura or auraBusy then return end
	local now = os.clock()
	if now < auraNext then return end
	local w = currentWeapon()
	if not w then setAuraStatus("aura on: no weapon equipped") return end
	local cd = weaponCooldown(w)
	if not cd then setAuraStatus("aura on: weapon cooldown unreadable") return end
	if not canAttack() then setAuraStatus("aura on: attacks disabled right now") return end
	local remote = ReplicatedStorage:FindFirstChild("DamageEvent")
	if not remote or not remote:IsA("RemoteEvent") then setAuraStatus("aura on: DamageEvent missing") return end
	local list = auraTargets(S.auraRange, S.auraTargets)
	if #list == 0 then setAuraStatus(string.format("aura on: nobody within %d studs", S.auraRange)) return end
	auraNext = now + cd
	if S.auraDry then
		setAuraStatus(string.format("DRY RUN: would hit %d, nearest %s at %.1f studs", #list, list[1].name, list[1].d))
		return
	end
	auraBusy = true
	setAuraStatus(string.format("aura: hitting %d, nearest %s at %.1f studs", #list, list[1].name, list[1].d))
	task.spawn(function()
		pcall(function()
			for i, t in ipairs(list) do
				if not S.aura or not t.part.Parent then break end
				local hrp = t.char and t.char:FindFirstChild("HumanoidRootPart")
				bypassFire(hrp, function() fireServer(remote, w, t.part) end)
				if i < #list then task.wait(CONFIG.AuraShotGap) end
			end
		end)
		auraBusy = false
	end)
end

-- single-target any-range kill. Reuses currentWeapon / DamageEvent / canAttack, forces the teleport-stamp bypass regardless of
-- S.bypass so distance checks always see the HRP stamped next to the victim. Fires the weapon's cooldown-count worth of shots
-- in case the server damage handler needs multiple to deplete health.
----------------------------------------------------------------- speed
local function parts()
	local c = lp.Character
	if not c then return end
	return c:FindFirstChild("HumanoidRootPart"), c:FindFirstChildOfClass("Humanoid")
end

local function setSpeed(on) S.speed = on; syncAll() end
local function setBoost(v) S.boost = math.clamp(v, 0, CONFIG.BoostMax); syncAll() end
local function setReach(on)
	if on and not S.hooked then S.last = "reach unavailable: executor can't hook"; syncAll() return end
	S.reach = on
	syncAll()
end
local function setReachLen(v) S.reachLen = math.clamp(v, CONFIG.ReachMin, CONFIG.ReachMax); syncAll() end
local function setReachWidth(v) S.reachWidth = math.clamp(v, CONFIG.WidthMin, CONFIG.WidthMax); syncAll() end
local function setMulti(on) S.multi = on; syncAll() end
local function setAround(on) S.around = on; syncAll() end
local function setMaxTargets(v) S.maxTargets = math.clamp(v, 1, CONFIG.TargetsMax); syncAll() end
local function setAura(on)
	S.aura = on
	auraNext = 0
	S.auraStatus = on and "aura on" or "aura off"
	syncAll()
end
local function setAuraRange(v) S.auraRange = math.clamp(v, CONFIG.AuraRangeMin, CONFIG.AuraRangeMax); syncAll() end
local function setAuraTargets(v) S.auraTargets = math.clamp(v, 1, CONFIG.AuraTargetsMax); syncAll() end
local function setAuraDry(on) S.auraDry = on; syncAll() end
local function panic()
	S.speed, S.reach, S.aura, S.push, S.bypass = false, false, false, false, false
	S.auraStatus = "aura off"
	S.bypassStatus = "bypass off"
	if noclipOff then noclipOff() end
	if flyOff then flyOff() end
	if AP.off then AP.off() end
	if AP.ggOff then AP.ggOff() end
	if AP.invOff then AP.invOff() end
	syncAll()
end

hbConn = RunService.Heartbeat:Connect(function(dt)
	if not S.speed then return end
	local root, hum = parts()
	if not root or not hum or hum.Health <= 0 then return end
	local md = hum.MoveDirection
	if md.Magnitude > 0.1 then root.CFrame = root.CFrame + md.Unit * S.boost * math.min(dt, 0.1) end
end)

auraConn = RunService.Heartbeat:Connect(function()
	local ok, err = pcall(auraStep)
	if not ok then S.aura = false; auraBusy = false; setAuraStatus("aura stopped: " .. tostring(err)) end
end)

----------------------------------------------------------------- push reach
-- F push: the game's Controller does workspace:Blockcast(root.CFrame, (0.5,0.5,0.5), look * 5, params) and, when that
-- hits a player, PushEvent:FireServer(player, lookVector, "Push"). We swap the 5-stud cast for one that finds players
-- in range and give the game a real hit on the nearest, so the push goes out normally. Others in range get extra pushes.
local PUSH = { LenMin = 5, LenMax = 150, WidthMin = 1, WidthMax = 30, TargetsMax = 10 }
local bc = workspace.Blockcast

local function pushCandidates(rootCF, L, W, around)
	local list = {}
	local origin = rootCF.Position
	for _, p in ipairs(Players:GetPlayers()) do
		if p ~= lp and not S.excluded[p.UserId] then
			local char = p.Character
			local hrp = char and char:FindFirstChild("HumanoidRootPart")
			local hum = char and char:FindFirstChildOfClass("Humanoid")
			if hrp and hum and hum.Health > 0 then
				local d = (hrp.Position - origin).Magnitude
				local ok
				if around then
					ok = d <= L
				else
					local rel = rootCF:PointToObjectSpace(hrp.Position)
					ok = rel.Z < 0 and -rel.Z <= L and math.abs(rel.X) <= W / 2 + 1 and math.abs(rel.Y) <= W / 2 + 3
				end
				if ok then table.insert(list, { player = p, char = char, hrp = hrp, d = d }) end
			end
		end
	end
	table.sort(list, function(a, b) return a.d < b.d end)
	return list
end

local function pushUpdate()
	local cb = S.onUpdate
	if cb then task.defer(cb) end
end

-- returns: "return", value  |  "args", a1, a2, a3  |  nil (leave the call alone)
local function pushImpl(self, method, ...)
	if not S.push then return nil end
	if method == "Blockcast" and self == workspace then
		local cf, size, dir, params = ...
		if typeof(cf) ~= "CFrame" or typeof(size) ~= "Vector3" or typeof(dir) ~= "Vector3" or typeof(params) ~= "RaycastParams" then return nil end
		if size ~= Vector3.new(0.5, 0.5, 0.5) or math.abs(dir.Magnitude - 5) > 0.05 then return nil end
		local gameFolder = workspace:FindFirstChild("GAME")
		local isPush = false
		for _, f in ipairs(params.FilterDescendantsInstances) do
			if f == gameFolder then isPush = true break end
		end
		if not isPush then return nil end
		local list = pushCandidates(cf, S.pushLen, S.pushWidth, S.pushAround)
		if #list == 0 then
			S.pushPending = nil
			S.pushStatus = "push: nobody in range"
			pushUpdate()
			return nil
		end
		local t = list[1]
		local to = t.hrp.Position - cf.Position
		local rp = RaycastParams.new()
		rp.FilterType = Enum.RaycastFilterType.Include
		rp.FilterDescendantsInstances = { t.char }
		local res = bc(workspace, cf, size, to.Unit * (to.Magnitude + 4), rp)
		if not res then
			S.pushPending = nil
			S.pushStatus = "push: cast missed"
			pushUpdate()
			return nil
		end
		S.pushPending = {}
		for i = 2, math.min(#list, S.pushTargets) do table.insert(S.pushPending, list[i]) end
		S.pushStatus = string.format("push: %s at %.1f studs (%d in range)", t.player.Name, t.d, #list)
		pushUpdate()
		return "return", res
	elseif method == "FireServer" and self.Name == "PushEvent" then
		local a1, a2, a3 = ...
		if a3 ~= "Push" or typeof(a1) ~= "Instance" then return nil end
		local myChar = lp.Character
		local root = myChar and myChar:FindFirstChild("HumanoidRootPart")
		if not root then return nil end
		local pending = S.pushPending
		S.pushPending = nil
		local function away(hrp)
			local v = hrp.Position - root.Position
			v = Vector3.new(v.X, 0, v.Z)
			if v.Magnitude > 0.01 and S.pushAway then return v.Unit end
			return a2
		end
		if S.pushMulti and pending and #pending > 0 then
			local remote = self
			task.spawn(function()
				for _, e in ipairs(pending) do
					fireServer(remote, e.player, away(e.hrp), "Push")
					task.wait(0.03)
				end
			end)
			S.pushStatus = (S.pushStatus or "") .. string.format(" + %d more", #pending)
			pushUpdate()
		end
		local hrp = a1.Character and a1.Character:FindFirstChild("HumanoidRootPart")
		if hrp and S.pushAway then return "args", a1, away(hrp), a3 end
		return nil
	end
	return nil
end

local function installPushLayer()
	env.__MilkSquidPushImpl = pushImpl -- the latest loaded code always wins, even though the hook below installs once
	if env.__MilkSquidPushHooked then return true end
	if typeof(hookmetamethod) ~= "function" or typeof(getnamecallmethod) ~= "function" or typeof(checkcaller) ~= "function" then
		return false
	end
	local old
	local function handler(self, ...)
		local method = getnamecallmethod()
		local impl = env.__MilkSquidPushImpl
		if impl and (method == "Blockcast" or method == "FireServer") and not checkcaller() then
			local ok, kind, v1, v2, v3 = pcall(impl, self, method, ...)
			if setnamecallmethod then setnamecallmethod(method) end
			if ok then
				if kind == "return" then return v1 end
				if kind == "args" then return old(self, v1, v2, v3) end
			end
		end
		return old(self, ...)
	end
	old = hookmetamethod(game, "__namecall", newcclosure and newcclosure(handler) or handler)
	env.__MilkSquidPushHooked = true
	return true
end

----------------------------------------------------------------- push reach inside the Controller's actor
-- Runs inside the Actor VM. Receives its config and the exclusion list over the comm channel, reports status back.
local PUSH_ACTOR_SRC = [[
local chId = ...
local env = getgenv()
local Players = game:GetService("Players")
local lp = Players.LocalPlayer
local ev = get_comm_channel(chId)

local P = env.__MilkPushActor
if not P then
	P = { cfg = { push = false, len = 12, width = 4, around = true, multi = true, targets = 3, away = true, bypass = false, bypassHold = 0.04, bypassOffset = 3 }, excluded = {} }
	env.__MilkPushActor = P
end
if P.conn then P.conn:Disconnect() end
P.ev, P.pending = ev, nil
P.conn = ev.Event:Connect(function(kind, data)
	if kind == "cfg" and type(data) == "table" then
		for k, v in pairs(data) do P.cfg[k] = v end
		if not P.cfg.push then P.pending = nil end
	elseif kind == "unlock" then
		if P.unlockNow then P.unlockNow("push unlocked on request") end
	elseif kind == "reset" then
		P.pending = nil
		ev:Fire("ready", env.__MilkPushActorHooked == true)
	elseif kind == "excluded" and type(data) == "table" then
		local set = {}
		for _, id in ipairs(data) do set[id] = true end
		P.excluded = set
	end
end)

local fireServer = Instance.new("RemoteEvent").FireServer
local bc = workspace.Blockcast
local function say(msg) local e = P.ev; if e then e:Fire("status", msg) end end
-- Stamp my root at the target's CFrame while a packet goes out so the server's distance check sees me in range.
-- Called from inside a task.spawn / task.defer where yielding is fine. Restores position after the fire.
local function actorStamp(targetHrp, fire)
	if not P.cfg.bypass then fire(); return end
	local root = lp.Character and lp.Character:FindFirstChild("HumanoidRootPart")
	if not root or root.Anchored then fire(); return end
	if typeof(targetHrp) ~= "Instance" or not targetHrp:IsA("BasePart") or not targetHrp.Parent then fire(); return end
	local save = root.CFrame
	local tc = targetHrp.CFrame
	local back = tc.LookVector * -math.max(P.cfg.bypassOffset or 3, 0.5)
	local hold = math.max(P.cfg.bypassHold or 0.04, 0)
	root.CFrame = tc + back + Vector3.new(0, 0.2, 0)
	if hold > 0 then task.wait(hold) else task.wait() end
	fire()
	if hold > 0 then task.wait(hold) else task.wait() end
	if root.Parent then root.CFrame = save end
end

local function candidates(rootCF, L, W, around)
	local list = {}
	local origin = rootCF.Position
	for _, p in ipairs(Players:GetPlayers()) do
		if p ~= lp and not P.excluded[p.UserId] then
			local char = p.Character
			local hrp = char and char:FindFirstChild("HumanoidRootPart")
			local hum = char and char:FindFirstChildOfClass("Humanoid")
			if hrp and hum and hum.Health > 0 then
				local d = (hrp.Position - origin).Magnitude
				local ok
				if around then
					ok = d <= L
				else
					local rel = rootCF:PointToObjectSpace(hrp.Position)
					ok = rel.Z < 0 and -rel.Z <= L and math.abs(rel.X) <= W / 2 + 1 and math.abs(rel.Y) <= W / 2 + 3
				end
				if ok then table.insert(list, { player = p, char = char, hrp = hrp, d = d }) end
			end
		end
	end
	table.sort(list, function(a, b) return a.d < b.d end)
	return list
end

-- returns: "return", value | "args", a1, a2, a3 | "block" | nil (leave the call alone)
local function impl(self, method, ...)
	local C = P.cfg
	if not C.push then return nil end
	if method == "Blockcast" and self == workspace then
		local cf, size, dir, params = ...
		if typeof(cf) ~= "CFrame" or typeof(size) ~= "Vector3" or typeof(dir) ~= "Vector3" or typeof(params) ~= "RaycastParams" then return nil end
		-- the push's own cast: 0.5 cube, 5 studs forward, filter excludes workspace.GAME
		if size ~= Vector3.new(0.5, 0.5, 0.5) or math.abs(dir.Magnitude - 5) > 0.05 then return nil end
		local gameFolder = workspace:FindFirstChild("GAME")
		local isPush = false
		for _, f in ipairs(params.FilterDescendantsInstances) do
			if f == gameFolder then isPush = true break end
		end
		if not isPush then return nil end
		local list = candidates(cf, C.len, C.width, C.around)
		if #list == 0 then
			P.pending = nil
			say("push: nobody in range")
			return nil
		end
		local t = list[1]
		local to = t.hrp.Position - cf.Position
		if to.Magnitude < 0.01 then return nil end
		local rp = RaycastParams.new()
		rp.FilterType = Enum.RaycastFilterType.Include
		rp.FilterDescendantsInstances = { t.char }
		local res = bc(workspace, cf, size, to.Unit * (to.Magnitude + 4), rp)
		if not res then
			P.pending = nil
			say("push: cast missed")
			return nil
		end
		P.pending = {}
		for i = 2, math.min(#list, C.targets) do table.insert(P.pending, list[i]) end
		say(string.format("push: %s at %.1f studs (%d in range)", t.player.Name, t.d, #list))
		return "return", res
	elseif method == "FireServer" and self.Name == "PushEvent" then
		local a1, a2, a3 = ...
		if a3 ~= "Push" or typeof(a1) ~= "Instance" then return nil end
		if a1.ClassName == "Player" and P.excluded[a1.UserId] then
			P.pending = nil
			say("push blocked: " .. a1.Name .. " is excluded")
			return "block"
		end
		local root = lp.Character and lp.Character:FindFirstChild("HumanoidRootPart")
		if not root then return nil end
		local pending = P.pending
		P.pending = nil
		local remote = self
		local dry = C.dry == true
		-- Measured: the server rejects any push vector longer than 1, and a second push inside the cooldown changes nothing.
		-- One push per target is all that can be sent.
		-- flat direction from me to the target, taken at the moment of sending
		local function awayFrom(r, hrp, fallback)
			local v = hrp.Position - r.Position
			v = Vector3.new(v.X, 0, v.Z)
			if v.Magnitude > 0.01 and C.away then return v.Unit end
			return fallback
		end
		local mainHrp = a1.Character and a1.Character:FindFirstChild("HumanoidRootPart")
		local mainDir = mainHrp and awayFrom(root, mainHrp, a2) or a2
		local mainName = a1.Name
		local watch = { { name = mainName, hrp = mainHrp } }
		-- measures how fast each pushed player actually leaves, so the hit count can be judged by what really happens
		local function watchLaunch()
			task.spawn(function()
				local peaks, t0 = {}, os.clock()
				while os.clock() - t0 < 0.8 do
					for i, w in ipairs(watch) do
						if w.hrp and w.hrp.Parent then
							local v = w.hrp.AssemblyLinearVelocity
							local s = Vector3.new(v.X, 0, v.Z).Magnitude
							if s > (peaks[i] or 0) then peaks[i] = s end
						end
					end
					task.wait()
				end
				local parts = {}
				for i, w in ipairs(watch) do parts[#parts + 1] = string.format("%s %.0f", w.name, peaks[i] or 0) end
				say(string.format("push, launch speed (studs/s): %s", table.concat(parts, ", ")))
			end)
		end
		local wantExtras = C.multi and pending and #pending > 0
		if wantExtras then
			-- The game's own push goes out first (the target you are aiming at). Everything else follows in the same frame,
			-- nearest first, with no gaps: the server sees one volley instead of pushes trickling in over several frames.
			task.defer(function()
				local names = {}
				local rootNow = lp.Character and lp.Character:FindFirstChild("HumanoidRootPart")
				if rootNow and wantExtras then
					for _, e in ipairs(pending) do
						local hrp = e.char and e.char:FindFirstChild("HumanoidRootPart")
						if e.player.Parent and not P.excluded[e.player.UserId] and hrp then
							if not dry then
								local d = awayFrom(rootNow, hrp, mainDir)
								fireServer(remote, e.player, d, "Push")
							end
							table.insert(names, e.player.Name)
							table.insert(watch, { name = e.player.Name, hrp = hrp })
						end
					end
				end
				if dry then
					say(string.format("dry run: %s first, then %d same frame (%s), nothing sent", mainName, #names, table.concat(names, ", ")))
				else
					say(string.format("push sent: %s + %d more", mainName, #names))
					watchLaunch()
				end
			end)
		elseif dry then
			say("dry run: " .. mainName .. " only, nothing sent")
		else
			say("push sent: " .. mainName)
			watchLaunch()
		end
		if dry then return "block" end
		if mainHrp and C.away then return "args", a1, mainDir, a3 end
		return nil
	end
	return nil
end

env.__MilkPushActorImpl = impl -- the latest loaded code always wins, the hook below installs once per VM
if not env.__MilkPushActorHooked
	and typeof(hookmetamethod) == "function" and typeof(getnamecallmethod) == "function" and typeof(checkcaller) == "function" then
	local old
	local function handler(self, ...)
		local method = getnamecallmethod()
		local f = env.__MilkPushActorImpl
		if f and (method == "Blockcast" or method == "FireServer") and not checkcaller() then
			local ok, kind, v1, v2, v3 = pcall(f, self, method, ...)
			if setnamecallmethod then setnamecallmethod(method) end
			if ok then
				if kind == "return" then return v1 end
				if kind == "args" then return old(self, v1, v2, v3) end
				if kind == "block" then return end
			end
		end
		return old(self, ...)
	end
	old = hookmetamethod(game, "__namecall", newcclosure and newcclosure(handler) or handler)
	env.__MilkPushActorHooked = true
end
-- push-lock watchdog ------------------------------------------------------------------------------------------------
-- The game's PushFunction keeps a local flag (its first upvalue) that blocks F until its own wait loop ends. If that loop
-- never finishes, the flag stays true and F is dead until the next game. The flag is cleared here once it outlives the
-- game's own cooldown. Local to this client, the server keeps its own state.
local WATCH_MARGIN = 2 -- seconds past the game's cooldown before a still-set flag counts as stuck
local lockFns, lockFnsAt = {}, 0
local function findPushFns()
	local list = {}
	local ok, gc = pcall(getgc, false)
	if not ok or type(gc) ~= "table" then return list end
	for _, f in ipairs(gc) do
		if type(f) == "function" then
			local okI, info = pcall(debug.getinfo, f)
			if okI and info and info.name == "PushFunction" and string.find(tostring(info.short_src), "Controller", 1, true) then
				table.insert(list, f)
			end
		end
	end
	return list
end
local function lockedFns()
	local age = os.clock() - lockFnsAt
	if age > 5 or (#lockFns == 0 and age > 3) then lockFns = findPushFns(); lockFnsAt = os.clock() end
	local locked = {}
	for _, f in ipairs(lockFns) do
		local ok, ups = pcall(debug.getupvalues, f)
		if ok and type(ups) == "table" and ups[1] == true then table.insert(locked, f) end
	end
	return locked
end
local function cooldownSeconds()
	local gs = game:GetService("ReplicatedStorage"):FindFirstChild("GAMESETTINGS")
	local cd = gs and gs:GetAttribute("PushCooldownTime")
	return typeof(cd) == "number" and cd or 10
end
local function releaseUi()
	pcall(function()
		local b = game:GetService("ContextActionService"):GetButton("Push")
		if b then b.Visible = true end
		lp.PlayerGui.Gui.WeaponCooldown.Bar.PushBar.Size = UDim2.fromScale(0, 1)
	end)
end
function P.unlockNow(reason)
	local n = 0
	for _, f in ipairs(lockedFns()) do
		if pcall(debug.setupvalue, f, 1, false) then n += 1 end
	end
	if lp:GetAttribute("PushCooldown") then pcall(function() lp:SetAttribute("PushCooldown", nil) end) end
	if n > 0 then
		releaseUi()
		say(reason)
	elseif string.find(reason, "request", 1, true) then
		say("push lock was already clear")
	end
	return n
end
P.watchGen = (P.watchGen or 0) + 1
local gen = P.watchGen
task.spawn(function()
	local since
	while P.watchGen == gen do
		task.wait(0.5)
		if P.cfg.push and #lockedFns() > 0 then
			since = since or os.clock()
			local limit = cooldownSeconds() + WATCH_MARGIN
			if os.clock() - since > limit then
				since = nil
				P.unlockNow(string.format("push unlocked: the game's cooldown flag was stuck for over %d s", limit))
			end
		else
			since = nil
		end
	end
end)

ev:Fire("ready", env.__MilkPushActorHooked == true)
]]

local pushChannelId, pushChannelEvent
local pushActors = {} -- [Actor] = true once the layer is installed in it. Strong on purpose: a weak table lost the entry every few frames and the actor was entered again and again. Holds only the current Actor.
local sentCfgKey, sentExclKey

local function findControllerActor()
	local pg = lp:FindFirstChild("PlayerGui")
	local controls = pg and pg:FindFirstChild("Controls")
	local ctl = controls and controls:FindFirstChild("Controller")
	if ctl and ctl:IsA("LocalScript") then
		local ok, actor = pcall(function() return ctl:GetActor() end)
		if ok and actor then return actor end
	end
	return nil
end

local pushLog = {}
local function pushLogAdd(msg)
	table.insert(pushLog, string.format("%.1f %s", os.clock() % 10000, msg))
	if #pushLog > 40 then table.remove(pushLog, 1) end
end

local pushCooldownSets, lastPushTargetMsg = 0, nil -- PushCooldown turning on is the server's sign that it accepted a push
local function checkPushAccepted()
	local info = lastPushTargetMsg or "target unknown"
	local before = pushCooldownSets
	task.delay(0.7, function()
		local accepted = pushCooldownSets > before
		local mainName = string.match(info, "^push: (.-) at ")
		local mainPlayer = mainName and game.Players:FindFirstChild(mainName)
		if mainPlayer and mainPlayer:GetAttribute("Falling") then accepted = true end
		local name = string.match(info, "^push: (.-) at ")
		local p = name and game.Players:FindFirstChild(name)
		local extra = p and string.format("target Won=%s PushCooldown=%s", tostring(p:GetAttribute("Won")), tostring(p:GetAttribute("PushCooldown"))) or "target not found"
		pushLogAdd((accepted and "server ACCEPTED the push: " or "server IGNORED the push (no PushCooldown within 0.7 s): ") .. info .. " | " .. extra)
		if not accepted then
			S.pushStatus = "server ignored that push: " .. info .. " | " .. extra
			syncAll()
		end
	end)
end
local pushMsgCount, lastPushMsgAt = 0, 0 -- messages seen from the hook: tells whether a push ever reached it
local function sendPushState(force)
	local ev = pushChannelEvent
	if not ev then return end
	local cfg = { push = S.push, len = S.pushLen, width = S.pushWidth, around = S.pushAround, multi = S.pushMulti, targets = S.pushTargets, away = S.pushAway, dry = S.pushDry == true, bypass = S.bypass == true, bypassHold = S.bypassHold, bypassOffset = S.bypassOffset }
	local key = table.concat({ tostring(cfg.push), tostring(cfg.len), tostring(cfg.width), tostring(cfg.around), tostring(cfg.multi), tostring(cfg.targets), tostring(cfg.away), tostring(cfg.dry), tostring(cfg.bypass), tostring(cfg.bypassHold), tostring(cfg.bypassOffset) }, "|")
	if force or key ~= sentCfgKey then sentCfgKey = key; ev:Fire("cfg", cfg) end
	local ids = {}
	for id in pairs(S.excluded) do table.insert(ids, id) end
	table.sort(ids)
	local exclKey = table.concat(ids, ",")
	if force or exclKey ~= sentExclKey then sentExclKey = exclKey; ev:Fire("excluded", ids) end
end
table.insert(syncs, function() sendPushState(false) end)

local function installPushActor(actor)
	if pushActors[actor] or not pushChannelId then return end
	table.clear(pushActors)
	pushActors[actor] = true
	local ok, err = pcall(run_on_actor, actor, PUSH_ACTOR_SRC, pushChannelId)
	if not ok then
		pushActors[actor] = nil
		S.pushStatus = "push reach: could not enter the game's controller (" .. tostring(err) .. ")"
		syncAll()
	end
end

-- the Controls actor can be rebuilt (respawn), so look again whenever the character or the actor appears
local function scanPushActor()
	task.spawn(function()
		local deadline = os.clock() + 20
		while os.clock() < deadline do
			local actor = findControllerActor()
			if actor then installPushActor(actor) return end
			task.wait(0.25)
		end
	end)
end

local function startPushActor()
	if typeof(run_on_actor) ~= "function" or typeof(create_comm_channel) ~= "function" then return false end
	pushChannelId, pushChannelEvent = create_comm_channel()
	table.insert(conns, pushChannelEvent.Event:Connect(function(kind, a)
		if kind == "status" and type(a) == "string" then
			S.pushStatus = a
			pushMsgCount += 1
			if string.sub(a, 1, 6) == "push: " and string.find(a, " at ", 1, true) then lastPushTargetMsg = a end
			if string.find(a, "push sent", 1, true) then checkPushAccepted() end
			lastPushMsgAt = os.clock()
			if string.find(a, "push sent", 1, true) or string.find(a, "launch speed", 1, true) then pushLogAdd(a) end
			syncAll()
		elseif kind == "ready" then
			S.pushActorReady = a == true
			if S.push and string.find(S.pushStatus, "installing", 1, true) then S.pushStatus = "push reach on, press F" end
			sendPushState(true)
			syncAll()
		end
	end))
	scanPushActor()
	table.insert(conns, lp.CharacterAdded:Connect(scanPushActor))
	local pg = lp:FindFirstChild("PlayerGui")
	if pg then
		table.insert(conns, pg.ChildAdded:Connect(function(c) if c.Name == "Controls" then scanPushActor() end end))
	end
	return true
end

local function stopPushActor()
	local ev = pushChannelEvent
	if ev then pcall(function() ev:Fire("cfg", { push = false }) end) end
	pushChannelEvent, pushChannelId = nil, nil
end

local function setPush(on)
	if on and not env.__MilkSquidPushHooked then
		S.pushStatus = "push reach unavailable: executor can't hook"
		syncAll()
		return
	end
	S.push = on
	S.pushPending = nil
	local waiting = on and pushChannelEvent and findControllerActor() and not S.pushActorReady
	S.pushStatus = on and (waiting and "push reach on, installing controller hook..." or "push reach on, press F") or "push reach off"
	syncAll()
end
local function setPushAround(on) S.pushAround = on; syncAll() end
local function setPushLen(v) S.pushLen = math.clamp(v, PUSH.LenMin, PUSH.LenMax); syncAll() end
local function setPushWidth(v) S.pushWidth = math.clamp(v, PUSH.WidthMin, PUSH.WidthMax); syncAll() end
local function setPushMulti(on) S.pushMulti = on; syncAll() end
local function setBypass(on) S.bypass = on; S.bypassStatus = on and "bypass on" or "bypass off"; syncAll() end
local function setBypassHold(v) S.bypassHold = math.clamp(v, 0, 0.2); syncAll() end
local function setBypassOffset(v) S.bypassOffset = math.clamp(v, 0.5, 15); syncAll() end
local function setPushTargets(v) S.pushTargets = math.clamp(v, 1, PUSH.TargetsMax); syncAll() end
local function setPushAway(on) S.pushAway = on; syncAll() end
-- push recovery: the game's push stays locked until the server clears this player's PushCooldown attribute. If it never does,
-- F is dead until respawn, so a stuck flag is cleared here (local only: the server keeps its own state).
local PUSH_STUCK_MARGIN = 1.5 -- seconds past the game's own cooldown before a still-set PushCooldown counts as stuck
local function pushCooldownSeconds()
	local gs = ReplicatedStorage:FindFirstChild("GAMESETTINGS")
	local cd = gs and gs:GetAttribute("PushCooldownTime")
	return typeof(cd) == "number" and cd or 10
end
-- the hook lives inside the Controller's Actor; if the game rebuilds the Controller the old Actor keeps answering but no longer
-- sees any push, so the live Actor is looked up again and entered when it is a new one
local function ensurePushHook()
	if not S.push or not pushChannelId then return end
	local actor = findControllerActor()
	if actor and not pushActors[actor] then
		pushLogAdd("controller actor changed, installing the push hook again")
		S.pushStatus = "controller was rebuilt, installing the push hook again"
		installPushActor(actor)
		syncAll()
	end
end
-- after an unstick: drop any half-finished push state in the hook, resend the settings, and make sure the hook still answers
local function resetPushHook()
	if not S.push then return end
	ensurePushHook()
	if pushChannelEvent then pushChannelEvent:Fire("reset") end
	sendPushState(true)
	S.pushActorReady = false -- the actor answers "ready" while its hook is still installed
	task.delay(1.5, function()
		if S.push and not S.pushActorReady then
			pushLogAdd("push hook did not answer after unstick, installing it again")
			S.pushStatus = "push hook missing after unstick, installing it again"
			local api = getgenv().__MilkSquid
			if api and api.scanPushActor then pcall(api.scanPushActor) end
			syncAll()
		end
	end)
end
local cooldownSetAt, releaseSentAt
local function noteFlag(name)
	local v = lp:GetAttribute(name)
	pushLogAdd(name .. " -> " .. tostring(v))
	if name == "PushCooldown" then cooldownSetAt = v and os.clock() or nil end
	if name == "PushCooldown" and v then pushCooldownSets += 1 end
	if name == "PushCooldown" and not v and releaseSentAt then
		pushLogAdd(string.format("SERVER RELEASED the push cooldown %.1f s after the get-up message", os.clock() - releaseSentAt))
		S.pushStatus = "server released your push cooldown after the get-up message"
		releaseSentAt = nil
	end
	S.pushFlags = string.format("flags: PushCooldown=%s  PushDisabled=%s", tostring(lp:GetAttribute("PushCooldown")), tostring(lp:GetAttribute("PushDisabled")))
	syncAll()
end
local function unstickPush()
	local cleared = {}
	local pe = ReplicatedStorage:FindFirstChild("PushEvent")
	if pe then pcall(fireServer, pe, nil, nil, "GetUp") end
	for _, n in ipairs({ "PushCooldown", "PushDisabled" }) do
		if lp:GetAttribute(n) then lp:SetAttribute(n, nil); table.insert(cleared, n) end
	end
	resetPushHook()
	if pushChannelEvent then pushChannelEvent:Fire("unlock") end
	local msg = #cleared > 0 and ("push unstuck: cleared " .. table.concat(cleared, ", "))
		or "push flags were already clear; the controller was told to release its own lock too"
	pushLogAdd(msg)
	S.pushStatus = msg
	syncAll()
end
if lp:GetAttribute("PushCooldown") then cooldownSetAt = os.clock() end
table.insert(conns, lp:GetAttributeChangedSignal("PushCooldown"):Connect(function() noteFlag("PushCooldown") end))
table.insert(conns, lp:GetAttributeChangedSignal("PushDisabled"):Connect(function() noteFlag("PushDisabled") end))
local UIS = game:GetService("UserInputService")
local lastHookHeal = 0
table.insert(conns, UIS.InputBegan:Connect(function(input)
	if input.KeyCode ~= Enum.KeyCode.F or not S.push or UIS:GetFocusedTextBox() then return end
	local before = pushMsgCount
	task.delay(0.7, function()
		if not S.push or pushMsgCount ~= before then return end -- the hook saw this push
		local gs = ReplicatedStorage:FindFirstChild("GAMESETTINGS")
		local hrp = lp.Character and lp.Character:FindFirstChild("HumanoidRootPart")
		local gatesOpen = gs and gs:GetAttribute("PushEnabled") and not lp:GetAttribute("PushCooldown") and not lp:GetAttribute("PushDisabled") and hrp and not hrp.Anchored
		-- inside the game's own cooldown F is ignored on purpose, so only look when a push should have fired
		if not gatesOpen or os.clock() - lastPushMsgAt < pushCooldownSeconds() + 1 then return end
		if os.clock() - lastHookHeal < 5 then return end
		lastHookHeal = os.clock()
		local actor = findControllerActor()
		pushLogAdd(string.format("F pressed with the game's gates open but the hook saw no push (actor found=%s, hook installed=%s)", tostring(actor ~= nil), tostring(actor ~= nil and pushActors[actor] == true)))
		if actor then
			pushActors[actor] = nil -- enter the Controller again so the hook is refreshed
			installPushActor(actor)
			resetPushHook()
		end
		S.pushStatus = "F was pressed but the push hook saw no push: re-entered the controller, press F again"
		syncAll()
	end)
end))
local lastStuckCheck = 0
table.insert(conns, RunService.Heartbeat:Connect(function()
	local now = os.clock()
	if now - lastStuckCheck < 0.5 then return end
	lastStuckCheck = now
	ensurePushHook()
	if not S.push or not lp:GetAttribute("PushCooldown") then return end
	if not cooldownSetAt then cooldownSetAt = now end
	if now - cooldownSetAt > pushCooldownSeconds() + PUSH_STUCK_MARGIN then
		local waited = now - cooldownSetAt
		if not releaseSentAt then
			-- a pushed player sends this when they get up; if the victim died the server never gets it and keeps the cooldown
			releaseSentAt = now
			local pe = ReplicatedStorage:FindFirstChild("PushEvent")
			if pe then pcall(fireServer, pe, nil, nil, "GetUp") end
			pushLogAdd(string.format("PushCooldown still set %.0f s after the push: sent the get-up message to ask the server to release it", waited))
			S.pushStatus = "push cooldown stuck: asked the server to release it"
			syncAll()
			return
		end
		if now - releaseSentAt < 1.5 then return end
		releaseSentAt = nil
		pushLogAdd("server did not release the cooldown after the get-up message, clearing it locally")
		lp:SetAttribute("PushCooldown", nil)
		resetPushHook()
		local msg = string.format("push unstuck: PushCooldown was still set %.0f s after the push", waited)
		pushLogAdd(msg)
		S.pushStatus = msg
		syncAll()
	end
end))

local function setPushDry(on) S.pushDry = on == true; syncAll() end -- test switch: runs the whole push but sends nothing


----------------------------------------------------------------- movement: safe noclip
-- Client side only: the character's parts stop colliding (the Humanoid keeps switching them back on, so it is redone before every
-- physics step). Nothing is sent to the server and nothing the server can read changes, so to the server this is ordinary walking:
-- no extra speed, no remote, no teleport while it works. Hardening so it cannot cost you the round:
--   * a fall out of the map (pit, void, below FallenPartsDestroyHeight) is caught and you are put back on the last safe spot,
--   * parts that look like kill zones (by name, or a kill script inside them) are treated as walls you cannot enter,
--   * switching it off inside a wall moves you to the nearest free spot instead of leaving you stuck or flung.
local NOCLIP = {
	FallRescueDepth = 12, -- studs below the last safe spot before a fall is rescued (only when no safe ground is close below)
	GroundLook = 30,      -- safe ground this close below you means you will just land, so no rescue
	VoidMargin = 30,      -- always rescue this far above the game's FallenPartsDestroyHeight
	SafeEvery = 0.15,     -- seconds between samples of the last safe spot
	DangerEvery = 0.05,   -- seconds between kill-zone checks
	DangerReach = 2,      -- studs added around the body when checking for kill zones
	ExitSearch = 40,      -- studs the exit search may move you when noclip is switched off inside geometry
	RescueGap = 0.5,      -- minimum seconds between two rescues
	BodySize = Vector3.new(2.2, 4.6, 1.6), -- box that asks "is the character inside something solid"
	DangerWords = { "kill", "death", "lava", "acid", "hurt", "deadly", "damage" }, -- anywhere in a name
	DangerWholeWords = { "void", "impact" },                                     -- only as a separate word
}

local dangerCache = setmetatable({}, { __mode = "k" })
local function nameIsDanger(name)
	local n = string.lower(name)
	for _, w in ipairs(NOCLIP.DangerWords) do
		if string.find(n, w, 1, true) then return true end
	end
	for _, w in ipairs(NOCLIP.DangerWholeWords) do
		if string.find(n, "%f[%a]" .. w .. "%f[%A]") then return true end
	end
	return false
end
local function isDanger(part)
	local c = dangerCache[part]
	if c ~= nil then return c end
	local bad = nameIsDanger(part.Name)
	if not bad then
		for _, child in ipairs(part:GetChildren()) do
			if child:IsA("LuaSourceContainer") and nameIsDanger(child.Name) then bad = true break end
		end
	end
	dangerCache[part] = bad
	return bad
end

local function solidOverlapParams(char)
	local op = OverlapParams.new()
	op.FilterType = Enum.RaycastFilterType.Exclude
	op.FilterDescendantsInstances = { char }
	pcall(function() op.RespectCanCollide = true end)
	return op
end
local function overlapsSolid(cf, size, char)
	local op = solidOverlapParams(char)
	op.MaxParts = 1
	return #workspace:GetPartBoundsInBox(cf, size, op) > 0
end
local function groundParams(char)
	local rp = RaycastParams.new()
	rp.FilterType = Enum.RaycastFilterType.Exclude
	rp.FilterDescendantsInstances = { char }
	pcall(function() rp.RespectCanCollide = true end)
	return rp
end
-- true when ground that is not a kill zone lies within `dist` studs below the position
local function safeGroundBelow(pos, char, dist)
	local hit = workspace:Raycast(pos, Vector3.new(0, -dist, 0), groundParams(char))
	return hit ~= nil and not isDanger(hit.Instance)
end
-- the first kill-zone-looking part touching the body (plus a margin), or nil
local function dangerNear(cf, char)
	local op = OverlapParams.new()
	op.FilterType = Enum.RaycastFilterType.Exclude
	op.FilterDescendantsInstances = { char }
	local m = NOCLIP.DangerReach * 2
	for _, p in ipairs(workspace:GetPartBoundsInBox(cf, NOCLIP.BodySize + Vector3.new(m, m, m), op)) do
		if isDanger(p) then return p end
	end
	return nil
end
-- the closest spot to cf where the body is clear of solids and ground is right below; nil when there is none within ExitSearch
local function findFreeSpot(cf, char)
	if not overlapsSolid(cf, NOCLIP.BodySize, char) then return cf end
	local offsets = {}
	for r = 1, 12 do
		for i = 0, 7 do
			local a = i * math.pi / 4
			table.insert(offsets, Vector3.new(math.cos(a) * r, 0, math.sin(a) * r))
		end
	end
	for dy = 1, NOCLIP.ExitSearch do table.insert(offsets, Vector3.new(0, dy, 0)) end
	table.sort(offsets, function(a, b) return a.Magnitude < b.Magnitude end)
	for _, off in ipairs(offsets) do
		local c = cf + off
		if not overlapsSolid(c, NOCLIP.BodySize, char) and safeGroundBelow(c.Position, char, 8) then return c end
	end
	return nil
end

local ncConn, ncChar, ncAdded, ncRemoved, ncDirty
local ncParts, ncOrig = {}, {}
local ncSafe, ncSafeAt, ncDangerAt, ncRescueAt = nil, 0, 0, 0

local function ncCollect(char)
	table.clear(ncParts)
	for _, d in ipairs(char:GetDescendants()) do
		if d:IsA("BasePart") then
			table.insert(ncParts, d)
			if ncOrig[d] == nil then ncOrig[d] = d.CanCollide end
		end
	end
	ncDirty = false
end
local function ncBind(char)
	ncChar = char
	table.clear(ncOrig)
	if ncAdded then ncAdded:Disconnect() end
	if ncRemoved then ncRemoved:Disconnect() end
	ncCollect(char)
	ncAdded = char.DescendantAdded:Connect(function(d)
		if d:IsA("BasePart") then
			table.insert(ncParts, d)
			if ncOrig[d] == nil then ncOrig[d] = d.CanCollide end
		end
	end)
	ncRemoved = char.DescendantRemoving:Connect(function(d) if d:IsA("BasePart") then ncDirty = true end end)
end

local function ncTeleport(cf)
	local char = lp.Character
	local root = char and char:FindFirstChild("HumanoidRootPart")
	if not root then return end
	root.CFrame = cf
	root.AssemblyLinearVelocity = Vector3.zero
	root.AssemblyAngularVelocity = Vector3.zero
end
local function ncRescue(msg)
	if not ncSafe then return end
	ncRescueAt = os.clock()
	ncTeleport(ncSafe + Vector3.new(0, 0.5, 0))
	S.noclipStatus = msg
	task.defer(syncAll)
end

local function noclipStep()
	local char = lp.Character
	local root = char and char:FindFirstChild("HumanoidRootPart")
	local hum = char and char:FindFirstChildOfClass("Humanoid")
	if not root or not hum or hum.Health <= 0 then return end
	if char ~= ncChar then ncBind(char) end
	for i = 1, #ncParts do
		local p = ncParts[i]
		if p.CanCollide then p.CanCollide = false end
	end
	local t = os.clock()
	-- remember the last spot that was solid ground, clear of geometry and of kill zones
	if t - ncSafeAt >= NOCLIP.SafeEvery then
		ncSafeAt = t
		if ncDirty then ncCollect(char) end
		if hum.FloorMaterial ~= Enum.Material.Air and not overlapsSolid(root.CFrame, NOCLIP.BodySize, char) and not dangerNear(root.CFrame, char) then
			ncSafe = root.CFrame
		end
	end
	if not ncSafe or t - ncRescueAt < NOCLIP.RescueGap then return end
	-- falling out of the map
	local y = root.Position.Y
	local depth = ncSafe.Position.Y - y
	if y < workspace.FallenPartsDestroyHeight + NOCLIP.VoidMargin
		or (depth > NOCLIP.FallRescueDepth and not safeGroundBelow(root.Position, char, NOCLIP.GroundLook)) then
		ncRescue(string.format("rescued from a fall: you were %.0f studs below the last safe spot", depth))
		return
	end
	-- kill zones are walls
	if t - ncDangerAt >= NOCLIP.DangerEvery then
		ncDangerAt = t
		local bad = dangerNear(root.CFrame, char)
		if bad then ncRescue("stopped at " .. bad.Name .. ": it looks like a kill zone") end
	end
end

local function stopNoclip(msg, characterGone)
	if ncConn then ncConn:Disconnect(); ncConn = nil end
	if ncAdded then ncAdded:Disconnect(); ncAdded = nil end
	if ncRemoved then ncRemoved:Disconnect(); ncRemoved = nil end
	local char = ncChar
	local root = (not characterGone) and char and char.Parent and char:FindFirstChild("HumanoidRootPart") or nil
	if root then
		-- never hand collisions back while inside something solid
		local ok, free = pcall(findFreeSpot, root.CFrame, char)
		if ok and free then
			if free ~= root.CFrame then
				msg = string.format("%s, moved %.1f studs out of the wall", msg, (free.Position - root.Position).Magnitude)
				ncTeleport(free)
			end
		elseif ncSafe then
			msg = msg .. ", no free spot near you so you were put back on the last safe spot"
			ncTeleport(ncSafe + Vector3.new(0, 0.5, 0))
		else
			msg = msg .. ", you are still inside geometry: walk out before relying on collisions"
		end
	end
	for part, was in pairs(ncOrig) do
		if part.Parent then part.CanCollide = was end
	end
	table.clear(ncOrig); table.clear(ncParts)
	ncChar, ncSafe = nil, nil
	S.noclip = false
	S.noclipStatus = msg
end

local function setNoclip(on)
	on = on == true
	if on == S.noclip then return end
	if on then
		local char = lp.Character
		local root = char and char:FindFirstChild("HumanoidRootPart")
		local hum = char and char:FindFirstChildOfClass("Humanoid")
		if not root or not hum or hum.Health <= 0 then
			S.noclipStatus = "noclip needs a living character"
			syncAll()
			return
		end
		ncSafe, ncSafeAt, ncRescueAt, ncDangerAt = nil, 0, 0, 0
		ncBind(char)
		if hum.FloorMaterial ~= Enum.Material.Air and not overlapsSolid(root.CFrame, NOCLIP.BodySize, char) and not dangerNear(root.CFrame, char) then
			ncSafe = root.CFrame
		end
		S.noclip = true
		S.noclipStatus = ncSafe and "noclip on, safe spot saved" or "noclip on, airborne: the safe spot is saved when you land"
		ncConn = RunService.Stepped:Connect(function()
			local ok, err = pcall(noclipStep)
			if not ok then S.noclipStatus = "noclip error: " .. tostring(err) end
		end)
	else
		stopNoclip("noclip off")
	end
	syncAll()
end
noclipOff = function() if S.noclip then setNoclip(false) end end
table.insert(conns, lp.CharacterAdded:Connect(function()
	if S.noclip then stopNoclip("noclip turned off: you respawned", true); syncAll() end
end))

----------------------------------------------------------------- movement: fly
-- Velocity driven, not teleport driven. Every physics step the character's real AssemblyLinearVelocity is set, so the position the
-- server receives is exactly what that velocity produces. Nothing is anchored, PlatformStand and WalkSpeed are not touched, no
-- remote is fired and no instance is added to the character.
-- The server's movement rules are not readable from the client, so this cannot know them. It watches itself instead: when the
-- character's real displacement in a frame differs from what the velocity should have produced (a server correction or a teleport),
-- that is counted. A few of them inside the window cut the speed, more of them stop the fly.
--   * paused while the game anchors you (cutscenes, round start), stopped on death and respawn,
--   * stopped at parts that look like kill zones (same check as noclip), never lets you sink into the void.
local FLY = {
	SpeedDefault = 30, SpeedMin = 5, SpeedMax = 120, -- studs per second (untuned starting values)
	SpeedKeyStep = 5,          -- = and - change the speed by this much
	Smoothing = 12,            -- how quickly the velocity follows the input (higher = snappier)
	RubberTolerance = 8,       -- studs of unexplained movement in one frame, on top of what a wall can explain, that count as a correction
	RubberWindow = 5,          -- seconds the corrections are counted over
	RubberSlow = 3,            -- corrections inside the window that cut the speed
	RubberStop = 6,            -- corrections inside the window that stop the fly
	SlowFactor = 0.7,          -- the speed is multiplied by this on each cut
	DangerEvery = 0.1,         -- seconds between kill-zone checks
	LandSpeed = 20,            -- studs per second of the gentle descent when the fly is switched off in the air
	LandTimeout = 15,          -- seconds after which a gentle landing gives up and releases you
	VoidMargin = 20,           -- studs above FallenPartsDestroyHeight where the fly starts climbing instead of sinking (this map's floor is about 60 above it)
}
S.fly, S.flySpeed, S.flyStatus = false, FLY.SpeedDefault, "fly off"

local flyStepConn, flyBeatConn, flyChar, flyPrev
local flyVel = Vector3.zero
local flyEvents = {}
local flySlowedAt, flyDangerAt = 0, 0
local flyLanding, flyLandUntil = false, 0

local function setFlyStatus(msg)
	if S.flyStatus ~= msg then S.flyStatus = msg; task.defer(syncAll) end
end

-- pure: camera relative input to a world space velocity in studs per second
local function flyTarget(camCF, fwd, rgt, up, speed)
	local d = camCF.LookVector * fwd + camCF.RightVector * rgt + Vector3.yAxis * up
	if d.Magnitude < 1e-3 then return Vector3.zero end
	return d.Unit * speed
end

local function stopFly(msg, characterGone)
	if flyStepConn then flyStepConn:Disconnect(); flyStepConn = nil end
	if flyBeatConn then flyBeatConn:Disconnect(); flyBeatConn = nil end
	local char = flyChar
	local root = (not characterGone) and char and char.Parent and char:FindFirstChild("HumanoidRootPart") or nil
	if root then root.AssemblyLinearVelocity = Vector3.zero end -- never hand the character back at flying speed
	flyChar, flyPrev, flyLanding = nil, nil, false
	flyVel = Vector3.zero
	table.clear(flyEvents)
	S.fly = false
	S.flyStatus = msg
	task.defer(syncAll)
end

local function flyPhysicsStep(dt)
	local char = lp.Character
	local root = char and char:FindFirstChild("HumanoidRootPart")
	local hum = char and char:FindFirstChildOfClass("Humanoid")
	if not root or not hum or hum.Health <= 0 or char ~= flyChar then
		stopFly("fly turned off: the character changed or died")
		return
	end
	if root.Anchored then
		flyVel = Vector3.zero
		setFlyStatus("fly paused: the game anchored you (cutscene or round start)")
		return
	end
	local cam = workspace.CurrentCamera
	if not cam then return end
	local fwd, rgt, up = 0, 0, 0
	if not UIS:GetFocusedTextBox() then
		if UIS:IsKeyDown(Enum.KeyCode.W) then fwd += 1 end
		if UIS:IsKeyDown(Enum.KeyCode.S) then fwd -= 1 end
		if UIS:IsKeyDown(Enum.KeyCode.D) then rgt += 1 end
		if UIS:IsKeyDown(Enum.KeyCode.A) then rgt -= 1 end
		if UIS:IsKeyDown(Enum.KeyCode.Space) then up += 1 end
		if UIS:IsKeyDown(Enum.KeyCode.LeftControl) then up -= 1 end
	end
	local target = flyTarget(cam.CFrame, fwd, rgt, up, S.flySpeed)
	if flyLanding then
		if hum.FloorMaterial ~= Enum.Material.Air or os.clock() > flyLandUntil then
			stopFly("fly off: landed")
			return
		end
		target = Vector3.new(0, -FLY.LandSpeed, 0)
	end
	if root.Position.Y < workspace.FallenPartsDestroyHeight + FLY.VoidMargin then
		target = Vector3.new(target.X, math.max(target.Y, S.flySpeed), target.Z)
		setFlyStatus("fly: close to the void, climbing")
	elseif not flyLanding and S.flyStatus ~= "fly on" then
		setFlyStatus("fly on")
	end
	flyVel = flyVel:Lerp(target, 1 - math.exp(-FLY.Smoothing * math.min(dt, 0.1)))
	-- gravity still acts for part of the physics step: half a frame of it is added back so hovering really hovers
	root.AssemblyLinearVelocity = flyVel + Vector3.new(0, workspace.Gravity * math.min(dt, 0.1) * 0.5, 0)
end

local function flyAfterPhysics(dt)
	local char = lp.Character
	local root = char and char:FindFirstChild("HumanoidRootPart")
	if not root or char ~= flyChar then return end
	local now = os.clock()
	local pos = root.Position
	if flyPrev and dt > 0 and dt < 0.25 and not root.Anchored then
		local expected = flyVel * dt
		-- a wall can only take movement away, so what a wall can explain is added to the tolerance
		if (pos - flyPrev - expected).Magnitude > FLY.RubberTolerance + expected.Magnitude then
			table.insert(flyEvents, now)
		end
	end
	flyPrev = pos
	while flyEvents[1] and now - flyEvents[1] > FLY.RubberWindow do table.remove(flyEvents, 1) end
	if #flyEvents >= FLY.RubberStop then
		stopFly(string.format("fly stopped: your position was pulled back %d times in %d s, use a lower speed", #flyEvents, FLY.RubberWindow))
		return
	elseif #flyEvents >= FLY.RubberSlow and now - flySlowedAt > FLY.RubberWindow then
		flySlowedAt = now
		S.flySpeed = math.max(FLY.SpeedMin, math.floor(S.flySpeed * FLY.SlowFactor))
		setFlyStatus(string.format("fly: %d corrections in %d s, speed cut to %d", #flyEvents, FLY.RubberWindow, S.flySpeed))
	end
	if now - flyDangerAt >= FLY.DangerEvery then
		flyDangerAt = now
		local bad = dangerNear(root.CFrame, char)
		if bad then stopFly("fly stopped at " .. bad.Name .. ": it looks like a kill zone") end
	end
end

local function setFly(on)
	on = on == true
	if on == S.fly then return end
	if on then
		local char = lp.Character
		local root = char and char:FindFirstChild("HumanoidRootPart")
		local hum = char and char:FindFirstChildOfClass("Humanoid")
		if not root or not hum or hum.Health <= 0 then
			S.flyStatus = "fly needs a living character"
			syncAll()
			return
		end
		flyChar, flyPrev, flyVel = char, nil, Vector3.zero
		flySlowedAt, flyDangerAt = 0, 0
		table.clear(flyEvents)
		S.fly = true
		S.flyStatus = "fly on"
		flyStepConn = RunService.Stepped:Connect(function(_, dt)
			local ok, err = pcall(flyPhysicsStep, dt)
			if not ok then stopFly("fly error: " .. tostring(err)) end
		end)
		flyBeatConn = RunService.Heartbeat:Connect(function(dt)
			local ok, err = pcall(flyAfterPhysics, dt)
			if not ok then stopFly("fly error: " .. tostring(err)) end
		end)
	else
		local char = lp.Character
		local root = char and char:FindFirstChild("HumanoidRootPart")
		local hum = char and char:FindFirstChildOfClass("Humanoid")
		if hum and root and char == flyChar and not flyLanding and not root.Anchored and hum.FloorMaterial == Enum.Material.Air then
			-- airborne: lower the character gently instead of dropping it from flying height; toggling again stops at once
			flyLanding, flyLandUntil = true, os.clock() + FLY.LandTimeout
			S.flyStatus = "fly landing: lowering you gently, toggle again to stop at once"
		else
			stopFly("fly off")
		end
	end
	syncAll()
end
local function setFlySpeed(v)
	S.flySpeed = math.clamp(math.floor((tonumber(v) or FLY.SpeedDefault) + 0.5), FLY.SpeedMin, FLY.SpeedMax)
	syncAll()
end
flyOff = function() if S.fly then stopFly("fly off"); syncAll() end end -- panic and destroy never wait for a landing
table.insert(conns, lp.CharacterAdded:Connect(function()
	if S.fly then stopFly("fly turned off: you respawned", true); syncAll() end
end))

----------------------------------------------------------------- anti push
-- The game applies a push on the VICTIM's own client: PlayerGui.Controls.Controller connects PushEvent.OnClientEvent (inside the
-- Controls actor), and that handler calls ApplyImpulse and puts the humanoid into FallingDown. The connection lives in the actor's VM,
-- so it is disabled from there (run_on_actor + comm channel). While it is disabled a push from another player never moves you.
-- Enable() puts it back when the toggle goes off or the menu is destroyed. Verified only against a simulated incoming push.
do
local ANTIPUSH_ACTOR_SRC = [[
local chId = ...
local ev = get_comm_channel(chId)
local RS = game:GetService("ReplicatedStorage")
local env = getgenv()
local A = env.__MilkAntiPush
if A then
	if A.conn then A.conn:Disconnect() end
	if A.beat then A.beat:Disconnect() end
end
A = { on = false, acc = 0 }
env.__MilkAntiPush = A
local function apply()
	local pe = RS:FindFirstChild("PushEvent")
	if not pe then return 0, 0 end
	local n, k = 0, 0
	for _, c in ipairs(getconnections(pe.OnClientEvent)) do
		-- only the game's own Controller handler; handlers made by other scripts are left alone
		local okS, src = pcall(function() return debug.info(c.Function, "s") end)
		local isGame = okS and type(src) == "string" and src:find("Controls.Controller", 1, true) ~= nil
		if isGame then
			n += 1
			local ok = pcall(function() if A.on then c:Disable() else c:Enable() end end)
			if ok then k += 1 end
		end
	end
	return n, k
end
local function report()
	local n, k = apply()
	if not A.on then ev:Fire("anti", "anti-push off") return end
	if n == 0 then ev:Fire("anti", "anti-push waiting: the game's push handler was not found yet")
	elseif k == n then ev:Fire("anti", "anti-push on: " .. n .. " push handler(s) blocked")
	else ev:Fire("anti", "anti-push partly on: " .. k .. " of " .. n .. " handlers blocked") end
end
A.conn = ev.Event:Connect(function(kind, data)
	if kind == "cfg" and type(data) == "table" then
		A.on = data.on == true
		report()
	end
end)
A.beat = game:GetService("RunService").Heartbeat:Connect(function(dt)
	if not A.on then return end
	A.acc += dt
	if A.acc < 1 then return end
	A.acc = 0
	apply() -- catches a handler the Controller connects after we started
end)
ev:Fire("ready", true)
]]

local antiChannelId, antiChannelEvent, antiStarted
local antiActors = {}
local sentAntiOn

local function sendAntiState(force)
	if not antiChannelEvent then return end
	if force or sentAntiOn ~= S.antiPush then
		sentAntiOn = S.antiPush
		antiChannelEvent:Fire("cfg", { on = S.antiPush })
	end
end
table.insert(syncs, function() sendAntiState(false) end)

local function installAntiActor(actor)
	if antiActors[actor] or not antiChannelId then return end
	table.clear(antiActors)
	antiActors[actor] = true
	local ok, err = pcall(run_on_actor, actor, ANTIPUSH_ACTOR_SRC, antiChannelId)
	if not ok then
		antiActors[actor] = nil
		S.antiPushStatus = "anti-push: could not enter the game's controller (" .. tostring(err) .. ")"
		syncAll()
	end
end

-- the Controls actor can be rebuilt (respawn), so look again whenever the character or the actor appears
local function scanAntiActor()
	task.spawn(function()
		local deadline = os.clock() + 20
		while os.clock() < deadline and S.antiPush do
			local actor = findControllerActor()
			if actor then installAntiActor(actor) return end
			task.wait(0.25)
		end
	end)
end

local function startAntiActor()
	if antiStarted then return true end
	if typeof(run_on_actor) ~= "function" or typeof(create_comm_channel) ~= "function" or typeof(getconnections) ~= "function" then return false end
	antiStarted = true
	antiChannelId, antiChannelEvent = create_comm_channel()
	table.insert(conns, antiChannelEvent.Event:Connect(function(kind, a)
		if kind == "anti" and type(a) == "string" then
			S.antiPushStatus = a
			syncAll()
		elseif kind == "ready" then
			sendAntiState(true)
		end
	end))
	table.insert(conns, lp.CharacterAdded:Connect(function() if S.antiPush then scanAntiActor(); AP.bind() end end))
	local pg = lp:FindFirstChild("PlayerGui")
	if pg then
		table.insert(conns, pg.ChildAdded:Connect(function(c) if c.Name == "Controls" and S.antiPush then scanAntiActor() end end))
	end
	return true
end

-- A push that the server accepts sets character attribute Ragdoll=true. The game's own handler (now disabled) is what sends
-- PushEvent:FireServer(nil, nil, "GetUp") about 2 s later, so without it you stay ragdolled. Send that same message at once.
local ragConn
local ragBusy = false
local function unbindRagdoll()
	if ragConn then ragConn:Disconnect(); ragConn = nil end
end
local function onRagdoll(char)
	if ragBusy or char:GetAttribute("Ragdoll") ~= true then return end
	ragBusy = true
	task.spawn(function()
		local tries = 0
		while S.antiPush and char.Parent and char:GetAttribute("Ragdoll") == true and tries < 6 do
			tries += 1
			local pe = ReplicatedStorage:FindFirstChild("PushEvent")
			if pe then pcall(fireServer, pe, nil, nil, "GetUp") end
			S.antiGetUps = (S.antiGetUps or 0) + 1
			syncAll()
			task.wait(0.5)
		end
		ragBusy = false
	end)
end
local function bindRagdoll()
	unbindRagdoll()
	local char = lp.Character
	if not char then return end
	ragConn = char:GetAttributeChangedSignal("Ragdoll"):Connect(function() onRagdoll(char) end)
	onRagdoll(char)
end

local HEAVY_PP = PhysicalProperties.new(100, 0.3, 0.5, 100, 1)
local LIGHT_PP = PhysicalProperties.new(0.7, 0.3, 0.5, 1, 1)
local heavyConn = nil
local function applyHeavy(char, pp)
	if not char then return end
	local hrp = char:FindFirstChild("HumanoidRootPart")
	if hrp and hrp:IsA("BasePart") then pcall(function() hrp.CustomPhysicalProperties = pp end) end
end
local function bindHeavy()
	if heavyConn then pcall(function() heavyConn:Disconnect() end); heavyConn = nil end
	applyHeavy(lp.Character, HEAVY_PP)
	heavyConn = lp.CharacterAdded:Connect(function(char)
		task.wait(0.2)
		if S.antiPush then applyHeavy(char, HEAVY_PP) end
	end)
end
local function unbindHeavy()
	if heavyConn then pcall(function() heavyConn:Disconnect() end); heavyConn = nil end
	applyHeavy(lp.Character, LIGHT_PP)
end
local function setAntiPush(on)
	on = on == true
	if on == S.antiPush then return end
	if on and S.antiSafe and AP.safeSet then AP.safeSet(false) end -- full anti push and safe mode are alternatives
	if on then
		if not startAntiActor() then
			S.antiPushStatus = "anti-push needs run_on_actor, create_comm_channel and getconnections"
			syncAll()
			return
		end
		S.antiPush = true
		S.antiPushStatus = "anti-push: installing in the game's controller..."
		local actor = findControllerActor()
		if actor then installAntiActor(actor) else scanAntiActor() end
		bindRagdoll()
		bindHeavy()
		sendAntiState(true)
	else
		S.antiPush = false
		S.antiPushStatus = "anti-push off"
		unbindRagdoll()
		unbindHeavy()
		sendAntiState(true)
	end
	syncAll()
end
AP.set = setAntiPush
AP.bind = bindRagdoll
AP.off = function() if S.poleAura and AP.poleSet then AP.poleSet(false) end if S.antiPush then setAntiPush(false) end if S.antiSafe and AP.safeSet then AP.safeSet(false) end if S.ssgAuto and AP.ssgSet then AP.ssgSet(false) end if AP.ssgTapSet and S.ssgTap then AP.ssgTapSet(false) end end -- panic and destroy call this
end

----------------------------------------------------------------- anti push safe
-- The game's own PushEvent handler stays enabled, so the fall animation and ragdoll still play. That handler launches you with
-- HumanoidRootPart:ApplyImpulse(dir * 800 + (0, 500, 0)). While a push is active (a PushEvent with a direction, or character
-- attribute Ragdoll == true) this block caps your velocity every physics step: sideways and upward speed may not exceed the
-- slider value. Falling speed (downwards) is never touched, so you still drop normally.
do
local SAFE = {
	Window = 3,        -- seconds after a push event during which the cap is applied even if Ragdoll has not replicated yet
	SpeedMin = 0, SpeedMax = 30,
}
local st = { on = false, untilT = 0, trimmed = false, peak = 0, pre = nil, beat = nil, ev = nil, evWait = false }
local function disconnectAll()
	for _, k in ipairs({ "pre", "beat", "ev" }) do
		if st[k] then st[k]:Disconnect(); st[k] = nil end
	end
end
local function clampNow()
	local char = lp.Character
	local root = char and char:FindFirstChild("HumanoidRootPart")
	if not root then return end
	local active = os.clock() < st.untilT or char:GetAttribute("Ragdoll") == true
	if not active then
		if st.trimmed then
			st.trimmed = false
			S.antiSafeStatus = string.format("anti push safe on: last push launched at %.0f studs/s, held to %.0f", st.peak, S.antiSafeSpeed)
			S.antiSafeHits = (S.antiSafeHits or 0) + 1
			st.peak = 0
			syncAll()
		end
		return
	end
	local cap = math.clamp(S.antiSafeSpeed or 6, SAFE.SpeedMin, SAFE.SpeedMax)
	local v = root.AssemblyLinearVelocity
	local h = Vector3.new(v.X, 0, v.Z)
	local hm = h.Magnitude
	local ny = v.Y
	local changed = false
	if hm > cap then
		h = hm > 0 and h.Unit * cap or h
		changed = true
	end
	if ny > cap then ny = cap; changed = true end
	if changed then
		local mag = math.sqrt(hm * hm + math.max(v.Y, 0) ^ 2)
		if mag > st.peak then st.peak = mag end
		st.trimmed = true
		root.AssemblyLinearVelocity = Vector3.new(h.X, ny, h.Z)
	end
end
local function hookEvent()
	if st.ev or not st.on then return end
	local pe = ReplicatedStorage:FindFirstChild("PushEvent")
	if not pe then
		if st.evWait then return end
		st.evWait = true
		task.spawn(function()
			local e = ReplicatedStorage:WaitForChild("PushEvent", 20)
			st.evWait = false
			if e and st.on then hookEvent() end
		end)
		return
	end
	st.ev = pe.OnClientEvent:Connect(function(dir)
		-- a direction means a push is being applied to you; no direction is the stand-up message
		if dir ~= nil then st.untilT = os.clock() + SAFE.Window end
	end)
end
local function setSafe(on)
	on = on == true
	if on == S.antiSafe then return end
	if on then
		if S.antiPush and AP.set then AP.set(false) end -- full anti push would block the handler this mode relies on
		S.antiSafe = true
		st.on = true
		st.untilT, st.trimmed, st.peak = 0, false, 0
		hookEvent()
		st.pre = RunService.PreSimulation:Connect(clampNow)
		st.beat = RunService.Heartbeat:Connect(clampNow)
		S.antiSafeStatus = "anti push safe on: pushes only nudge you"
	else
		S.antiSafe = false
		st.on = false
		disconnectAll()
		S.antiSafeStatus = "anti push safe off"
	end
	syncAll()
end
AP.safeSet = setSafe
AP.safeMax = SAFE.SpeedMax
end

----------------------------------------------------------------- teleport to player
-- Moves you next to the chosen player. The landing spot is checked before anything moves: body clear of solids, ground (not a
-- kill zone) right below, no kill zone touching the body, using the same helpers as noclip. No spot found means nothing happens.
do
local TP = {
	Radii = { 4, 6, 9 },            -- studs from the target's root, tried nearest first
	Steps = 8,                       -- directions per radius; the first is directly behind the target
	GroundLook = 8,                  -- ground must be this close below the landing spot
	WallGap = 1.6,                   -- no solid wall closer than this to the landing spot (horizontal)
	HeadRoom = 3,                    -- free space above the landing spot
}
-- Ray based clearance. Not GetPartBoundsInBox: the lobby's wall meshes have 135 stud bounding boxes, so a box test reports
-- "inside a solid" in open floor. Solid = CanCollide parts only.
local function spotClear(pos, tpos, char, tchar)
	local rp = RaycastParams.new()
	rp.FilterType = Enum.RaycastFilterType.Exclude
	rp.FilterDescendantsInstances = { char, tchar }
	pcall(function() rp.RespectCanCollide = true end)
	-- a straight horizontal line from the target to the spot must be free, so the spot is on the target's side of any wall
	if workspace:Raycast(tpos, pos - tpos, rp) then return false end
	for i = 0, 7 do
		local a = i * math.pi / 4
		if workspace:Raycast(pos, Vector3.new(math.cos(a), 0, math.sin(a)) * TP.WallGap, rp) then return false end
	end
	if workspace:Raycast(pos, Vector3.new(0, TP.HeadRoom, 0), rp) then return false end
	return true
end
function AP.tp(p)
	local char = lp.Character
	local root = char and char:FindFirstChild("HumanoidRootPart")
	local hum = char and char:FindFirstChildOfClass("Humanoid")
	if not root or not hum or hum.Health <= 0 then S.tpStatus = "teleport needs a living character"; syncAll() return false end
	if root.Anchored then S.tpStatus = "you are frozen right now (anchored), teleport skipped"; syncAll() return false end
	if not p or not p.Parent then S.tpStatus = "that player left"; syncAll() return false end
	local tchar = p.Character
	local troot = tchar and tchar:FindFirstChild("HumanoidRootPart")
	if not troot then S.tpStatus = p.Name .. " has no character right now"; syncAll() return false end
	local tp = troot.Position
	local back = -troot.CFrame.LookVector
	back = Vector3.new(back.X, 0, back.Z)
	back = back.Magnitude > 0.01 and back.Unit or Vector3.new(0, 0, 1)
	for _, r in ipairs(TP.Radii) do
		for i = 0, TP.Steps - 1 do
			local a = i * (2 * math.pi / TP.Steps)
			local dir = CFrame.Angles(0, a, 0) * back
			local pos = tp + dir * r
			local cf = CFrame.lookAt(pos, Vector3.new(tp.X, pos.Y, tp.Z))
			if spotClear(pos, tp, char, tchar)
				and safeGroundBelow(pos, char, TP.GroundLook)
				and not dangerNear(cf, char) then
				char:PivotTo(cf)
				root.AssemblyLinearVelocity = Vector3.zero
				root.AssemblyAngularVelocity = Vector3.zero
				S.tpStatus = string.format("teleported next to %s (%d studs away)", p.Name, r)
				syncAll()
				return true
			end
		end
	end
	S.tpStatus = "no safe spot next to " .. p.Name .. " (walls, no ground or a kill zone), you were not moved"
	syncAll()
	return false
end
end

----------------------------------------------------------------- exclusion setters
-- S.excluded[UserId] = true marks a player as skipped by reach, push and the aura. The player rows, "Clear exclusions" and the menu API call these.
do
	function AP.setExcluded(userId, on)
		if type(userId) ~= "number" then return end
		S.excluded[userId] = on == true or nil
		syncAll()
	end
	function AP.clearExclusions()
		table.clear(S.excluded)
		syncAll()
	end
	function AP.exclusionSummary()
		local n = 0
		for _ in pairs(S.excluded) do n += 1 end
		if n == 0 then return "nobody excluded" end
		return n .. " player(s) excluded"
	end
end

----------------------------------------------------------------- game: auto gonggi (Six-Legged Pentathlon)
-- Gonggi is decided on the client: the game's Gonggi routine fires MiniGameEvent:FireServer("Reset") at the start, "Scramble" after each
-- of rounds 1 to 3, and "Won" after round 4. The server answers "Scrambled" (and "Play" after the start).
-- Recorded real run (server side): Gonggi 0.00 s | Scrambled+Play +0.23 | Scrambled +13.9 | +6.8 | +7.3 | WonPenath set +3.4 (about 31.5 s).
-- Observed live: sending Scramble, Scramble, Scramble, Won from the main script (about 64 s after Play) got a Scrambled reply to each
-- Scramble within 0.22 s, and WonPenath = true 0.20 s after Won. Whether faster gaps are also accepted has not been tried.
-- The stage is followed from the moment the menu is loaded, so switching the toggle on in the middle of a stage continues from the
-- server's own Scrambled count. Do not click in the stage while it runs.
do
local GG = {
	Delays = { 13.7, 6.7, 7.2, 3.3 }, -- seconds: Play -> 1st Scramble, Scrambled -> 2nd, -> 3rd, last Scrambled -> Won (from the recording)
	Jitter = 0.08,                    -- +- fraction randomised on every gap
	ScrambledTimeout = 6,             -- seconds to wait for the server's "Scrambled" before giving up
	MinWait = 0.3,                    -- never send sooner than this after switching on
}
local log = {}
local function logAdd(msg)
	log[#log + 1] = string.format("%.2f %s", os.clock() % 10000, msg)
	if #log > 40 then table.remove(log, 1) end
end
local ggRun, remote = 0, nil
local scrambled, inStage, playSeen, running, lastAt, wonSent = 0, false, false, false, 0, false

local function say(text) S.gongStatus = text; syncAll() end
local function send(...)
	if S.gongDry or not remote then return end
	pcall(fireServer, remote, ...)
end

-- Scramble messages still owed: the first Scrambled belongs to the start ("Reset"), every later one answers a Scramble
local function done() return math.max(0, scrambled - 1) end

local function sequence(gen)
	running = true
	local function alive() return gen == ggRun and S.gongAuto end
	local function pause(sec)
		local d = sec * (1 + (math.random() * 2 - 1) * GG.Jitter)
		local t0 = os.clock()
		while os.clock() - t0 < d do
			if not alive() then return false end
			task.wait(0.1)
		end
		return true
	end
	while done() < 3 do
		local i = done() + 1
		-- time already spent since the last server message counts towards the gap
		local gap = GG.Delays[i] / math.max(S.gongPace, 20) * 100 - (os.clock() - lastAt)
		gap = math.max(gap, GG.MinWait)
		say(string.format("round %d: sending Scramble in %.0f s", i, gap))
		if not pause(gap) then running = false return end
		local before = scrambled
		logAdd("send Scramble " .. i .. (S.gongDry and " (dry)" or ""))
		send("Scramble")
		if S.gongDry then
			scrambled += 1; lastAt = os.clock() -- a dry run has no server reply, so count it as answered
		else
			local t0 = os.clock()
			while scrambled == before and os.clock() - t0 < GG.ScrambledTimeout do
				if not alive() then running = false return end
				task.wait(0.05)
			end
			if scrambled == before then say("server did not answer Scramble " .. i .. ", stopped"); logAdd("no Scrambled after round " .. i); running = false return end
		end
	end
	say("last round: waiting before Won")
	if not pause(GG.Delays[4] / math.max(S.gongPace, 20) * 100) then running = false return end
	logAdd("send Won" .. (S.gongDry and " (dry)" or ""))
	send("Won")
	wonSent = true
	if S.gongDry then
		say("dry run finished (nothing was sent)")
	else
		say("Won sent, waiting for the server")
		local t0 = os.clock()
		while lp:GetAttribute("WonPenath") ~= true and os.clock() - t0 < 4 and gen == ggRun do task.wait(0.1) end
		if lp:GetAttribute("WonPenath") == true then
			say(string.format("Gonggi cleared (the server confirmed after %.1f s)", os.clock() - t0))
			logAdd("WonPenath confirmed")
		elseif gen == ggRun then
			say("Won sent but the server did not confirm: lower the pace slider and try the next stage")
			logAdd("no WonPenath after Won")
		end
	end
	running = false
end

local function maybeStart()
	if S.gongAuto and inStage and playSeen and not running and not wonSent then
		logAdd(string.format("starting from %d Scramble(s) already answered", done()))
		task.spawn(sequence, ggRun)
	end
end

-- The game hides your own character locally at the start of Gonggi (Functions_Local Hide: every BasePart Transparency = 1) and shows it again
-- only when ITS Gonggi routine ends. A stage cleared by messages never reaches that, so the visibility is restored here from a snapshot
-- taken while you are visible. Local only: the other players never see this change either way.
local snap, alive = {}, true
table.insert(conns, { Disconnect = function() alive = false end })
local function snapshot()
	local c = lp.Character
	if not c then return end
	local t, anyHidden = {}, false
	for _, d in ipairs(c:GetDescendants()) do
		if d:IsA("BasePart") then
			if d.Name ~= "HumanoidRootPart" and d.Transparency >= 0.99 then anyHidden = true end
			t[d] = d.Transparency
		end
	end
	if not anyHidden then snap = t end
end
task.spawn(function()
	while alive do
		if not inStage then pcall(snapshot) end
		task.wait(1)
	end
end)
local function restoreVisible()
	local c = lp.Character
	if not c then return 0 end
	local n = 0
	for _, d in ipairs(c:GetDescendants()) do
		if d:IsA("BasePart") and d.Name ~= "HumanoidRootPart" and d.Transparency >= 0.99 and (snap[d] or 0) < 0.99 then
			d.Transparency = snap[d] or 0
			n += 1
		end
	end
	return n
end

local function onMini(a1)
	if a1 == "Gonggi" then
		inStage, playSeen, wonSent, scrambled, lastAt = true, false, false, 0, os.clock()
		ggRun += 1
		running = false
		logAdd("stage Gonggi started")
		if S.gongAuto then say("Gonggi started, waiting for the game's own start") end
	elseif a1 == "Scrambled" then
		scrambled += 1; lastAt = os.clock()
		logAdd("server: Scrambled (" .. scrambled .. ")")
	elseif a1 == "Play" then
		playSeen = true; lastAt = os.clock()
		logAdd("server: Play")
		maybeStart()
	elseif a1 == nil then
		if inStage then logAdd("stage ended") end
		inStage, playSeen = false, false
		-- give the game's own cleanup a moment, then show the character again if it is still hidden
		task.delay(0.8, function()
			local n = restoreVisible()
			if n > 0 then logAdd("restored " .. n .. " hidden part(s) of your character") end
		end)
		ggRun += 1
		running = false
		if S.gongAuto then say("stage over, waiting for the next Gonggi") end
	end
end

local function watch(r)
	if r.Name ~= "MiniGameEvent" or not r:IsA("RemoteEvent") or remote == r then return end
	remote = r
	table.insert(conns, r.OnClientEvent:Connect(onMini))
	logAdd("watching " .. r:GetFullName())
end
-- followed from load on (cleaned up by destroy), so the toggle can be switched on in the middle of a stage
for _, d in ipairs(ReplicatedStorage:GetDescendants()) do watch(d) end
table.insert(conns, ReplicatedStorage.DescendantAdded:Connect(watch))

local function setGonggi(on)
	on = on == true
	if on == S.gongAuto then return end
	S.gongAuto = on
	if on then
		if inStage and playSeen then
			say(string.format("joined a running stage after %d Scramble(s)", done()))
			maybeStart()
		else
			say("armed, waiting for the next Gonggi stage")
		end
	else
		ggRun += 1
		running = false
		say("auto gonggi off")
	end
end
AP.ggSet = setGonggi
AP.ggRestore = function() local n = restoreVisible(); S.gongStatus = n > 0 and ("restored " .. n .. " hidden part(s)") or "your character is already visible"; syncAll() end
AP.ggOff = function() if S.gongAuto then setGonggi(false) end end
AP.ggDry = function(v) S.gongDry = v == true; syncAll() end
AP.ggPace = function(v) S.gongPace = math.clamp(math.floor(v), 20, 1000); syncAll() end
AP.ggTest = { snapshot = snapshot, log = log, cfg = GG, onMini = onMini, state = function() return { scrambled = scrambled, inStage = inStage, playSeen = playSeen, running = running, wonSent = wonSent } end }
end

----------------------------------------------------------------- ui kit
local T = {
	bg = Color3.fromRGB(11, 11, 16), sidebar = Color3.fromRGB(15, 15, 21), panel = Color3.fromRGB(29, 27, 40),
	card = Color3.fromRGB(21, 21, 30), accent = Color3.fromRGB(255, 72, 120), accent2 = Color3.fromRGB(80, 200, 255),
	violet = Color3.fromRGB(150, 90, 255),
	text = Color3.fromRGB(238, 238, 246), sub = Color3.fromRGB(140, 140, 160), off = Color3.fromRGB(44, 44, 58),
	good = Color3.fromRGB(80, 220, 140),
}
AP.TS = game:GetService("TweenService")
-- tween when the menu is on screen, set directly while it is still being built
AP.tw = function(inst, t, props)
	if inst:IsDescendantOf(game) then AP.TS:Create(inst, TweenInfo.new(t, Enum.EasingStyle.Quad, Enum.EasingDirection.Out), props):Play()
	else for k, v in pairs(props) do inst[k] = v end end
end
AP.grad = function(p, c0, c1, rot) local g = Instance.new("UIGradient"); g.Color = ColorSequence.new(c0, c1); g.Rotation = rot or 0; g.Parent = p; return g end

local function new(class, props, parent)
	local i = Instance.new(class)
	for k, v in pairs(props) do i[k] = v end
	i.Parent = parent
	return i
end
local function corner(p, r) new("UICorner", { CornerRadius = UDim.new(0, r) }, p) end
local function pad(p, a) new("UIPadding", { PaddingTop = UDim.new(0, a), PaddingBottom = UDim.new(0, a), PaddingLeft = UDim.new(0, a), PaddingRight = UDim.new(0, a) }, p) end
local function list(p, gap) return new("UIListLayout", { Padding = UDim.new(0, gap), SortOrder = Enum.SortOrder.LayoutOrder }, p) end
local function isPress(i) return i.UserInputType == Enum.UserInputType.MouseButton1 or i.UserInputType == Enum.UserInputType.Touch end

local activeDrag
table.insert(conns, UIS.InputChanged:Connect(function(i)
	if activeDrag and (i.UserInputType == Enum.UserInputType.MouseMovement or i.UserInputType == Enum.UserInputType.Touch) then
		activeDrag(i.Position)
	end
end))
table.insert(conns, UIS.InputEnded:Connect(function(i) if isPress(i) then activeDrag = nil end end))

local function card(parent, order, full, col)
	local pc = AP.cols and AP.cols[parent]
	local target = parent
	if pc then
		if full then target = pc.footer
		elseif col then target = pc[col]
		else target = (#pc[1]:GetChildren() <= #pc[2]:GetChildren()) and pc[1] or pc[2] end
	end
	local c = new("Frame", { Size = UDim2.new(1, 0, 0, 0), AutomaticSize = Enum.AutomaticSize.Y, BackgroundColor3 = Color3.new(1, 1, 1), BorderSizePixel = 0, LayoutOrder = order or 0 }, target)
	corner(c, 10); pad(c, 12); list(c, 9)
	AP.grad(c, Color3.fromRGB(27, 26, 38), Color3.fromRGB(19, 19, 27), 90)
	new("UIStroke", { Color = Color3.new(1, 1, 1), Transparency = 0.93, Thickness = 1, ApplyStrokeMode = Enum.ApplyStrokeMode.Border }, c)
	if pc and col and not full then AP.forced = AP.forced or {}; AP.forced[col] = AP.forced[col] or {}; table.insert(AP.forced[col], c)
	elseif pc and not full then table.insert(AP.cardList[parent], c) end
	return c
end

local function heading(parent, text, order)
	local row = new("Frame", { Size = UDim2.new(1, 0, 0, 24), BackgroundTransparency = 1, LayoutOrder = order }, parent)
	local pill = new("Frame", { Size = UDim2.fromOffset(4, 14), Position = UDim2.fromOffset(0, 2), BackgroundColor3 = Color3.new(1, 1, 1), BorderSizePixel = 0 }, row)
	corner(pill, 2)
	AP.grad(pill, T.accent, T.violet, 90)
	new("TextLabel", { Size = UDim2.new(1, -12, 0, 18), Position = UDim2.fromOffset(12, 0), BackgroundTransparency = 1, Text = string.upper(text), TextColor3 = T.text, Font = Enum.Font.GothamBlack, TextSize = 12, TextXAlignment = Enum.TextXAlignment.Left }, row)
	new("Frame", { AnchorPoint = Vector2.new(0, 1), Position = UDim2.new(0, 0, 1, 0), Size = UDim2.new(1, 0, 0, 1), BackgroundColor3 = Color3.new(1, 1, 1), BackgroundTransparency = 0.92, BorderSizePixel = 0 }, row)
end

local function toggle(parent, text, get, set, order)
	local row = new("Frame", { Size = UDim2.new(1, 0, 0, 28), BackgroundTransparency = 1, LayoutOrder = order }, parent)
	new("TextLabel", { Size = UDim2.new(1, -58, 1, 0), BackgroundTransparency = 1, Text = text, TextColor3 = T.text, Font = Enum.Font.GothamMedium, TextSize = 13, TextXAlignment = Enum.TextXAlignment.Left }, row)
	local sw = new("TextButton", { AnchorPoint = Vector2.new(1, 0.5), Position = UDim2.new(1, 0, 0.5, 0), Size = UDim2.fromOffset(46, 24), Text = "", AutoButtonColor = false, BackgroundColor3 = T.off }, row)
	corner(sw, 12)
	local stroke = new("UIStroke", { Color = Color3.new(1, 1, 1), Transparency = 0.9, Thickness = 1, ApplyStrokeMode = Enum.ApplyStrokeMode.Border }, sw)
	local knob = new("Frame", { Size = UDim2.fromOffset(18, 18), BackgroundColor3 = Color3.new(1, 1, 1), BorderSizePixel = 0 }, sw)
	corner(knob, 9)
	local function sync()
		local on = get()
		AP.tw(sw, 0.16, { BackgroundColor3 = on and T.accent or T.off })
		AP.tw(knob, 0.16, { Position = on and UDim2.new(1, -21, 0.5, -9) or UDim2.new(0, 3, 0.5, -9), BackgroundColor3 = on and Color3.new(1, 1, 1) or Color3.fromRGB(170, 170, 185) })
		stroke.Color = on and T.accent or Color3.new(1, 1, 1)
		stroke.Transparency = on and 0.45 or 0.9
	end
	sw.MouseButton1Click:Connect(function() set(not get()) end)
	table.insert(syncs, sync); sync()
	return row
end

local function slider(parent, text, min, max, step, get, set, order)
	local row = new("Frame", { Size = UDim2.new(1, 0, 0, 44), BackgroundTransparency = 1, LayoutOrder = order }, parent)
	new("TextLabel", { Size = UDim2.new(1, -60, 0, 18), BackgroundTransparency = 1, Text = text, TextColor3 = T.sub, Font = Enum.Font.GothamMedium, TextSize = 12, TextXAlignment = Enum.TextXAlignment.Left, TextTruncate = Enum.TextTruncate.AtEnd }, row)
	local val = new("TextLabel", { AnchorPoint = Vector2.new(1, 0), Position = UDim2.new(1, 0, 0, 0), Size = UDim2.fromOffset(50, 18), BackgroundColor3 = T.accent, BackgroundTransparency = 0.82, Text = "", TextColor3 = T.accent, Font = Enum.Font.GothamBold, TextSize = 12 }, row)
	corner(val, 6)
	local hit = new("TextButton", { Position = UDim2.new(0, 0, 0, 22), Size = UDim2.new(1, 0, 0, 20), BackgroundTransparency = 1, Text = "", AutoButtonColor = false }, row)
	local track = new("Frame", { AnchorPoint = Vector2.new(0, 0.5), Position = UDim2.new(0, 0, 0.5, 0), Size = UDim2.new(1, 0, 0, 6), BackgroundColor3 = T.off, BorderSizePixel = 0 }, hit)
	corner(track, 3)
	local fill = new("Frame", { Size = UDim2.new(0, 0, 1, 0), BackgroundColor3 = Color3.new(1, 1, 1), BorderSizePixel = 0 }, track)
	corner(fill, 3)
	AP.grad(fill, T.accent, T.violet, 0)
	local knob = new("Frame", { Size = UDim2.fromOffset(16, 16), BackgroundColor3 = Color3.new(1, 1, 1), BorderSizePixel = 0 }, track)
	corner(knob, 8)
	new("UIStroke", { Color = T.accent, Thickness = 2 }, knob)
	local function sync()
		local v = get()
		local a = (v - min) / (max - min)
		fill.Size = UDim2.new(a, 0, 1, 0)
		knob.Position = UDim2.new(a, -8, 0.5, -8)
		val.Text = tostring(v)
	end
	local function fromX(x)
		local a = math.clamp((x - track.AbsolutePosition.X) / math.max(track.AbsoluteSize.X, 1), 0, 1)
		local v = min + math.floor((a * (max - min)) / step + 0.5) * step
		set(math.clamp(v, min, max))
	end
	hit.InputBegan:Connect(function(i)
		if isPress(i) then
			fromX(i.Position.X)
			activeDrag = function(pos) fromX(pos.X) end
		end
	end)
	table.insert(syncs, sync); sync()
	return row
end

local function button(parent, text, cb, order, danger)
	local base = danger and Color3.fromRGB(176, 52, 70) or Color3.fromRGB(42, 42, 56)
	local hover = danger and Color3.fromRGB(210, 66, 86) or Color3.fromRGB(58, 56, 76)
	local b = new("TextButton", { Size = UDim2.new(1, 0, 0, 32), BackgroundColor3 = base, Text = text, TextColor3 = T.text, Font = Enum.Font.GothamBold, TextSize = 13, AutoButtonColor = false, LayoutOrder = order }, parent)
	corner(b, 8)
	local st = new("UIStroke", { Color = Color3.new(1, 1, 1), Transparency = 0.92, Thickness = 1, ApplyStrokeMode = Enum.ApplyStrokeMode.Border }, b)
	b.MouseEnter:Connect(function() AP.tw(b, 0.12, { BackgroundColor3 = hover }); st.Color = T.accent; st.Transparency = 0.55 end)
	b.MouseLeave:Connect(function() AP.tw(b, 0.12, { BackgroundColor3 = base }); st.Color = Color3.new(1, 1, 1); st.Transparency = 0.92 end)
	b.MouseButton1Down:Connect(function() AP.tw(b, 0.06, { BackgroundColor3 = T.accent }) end)
	b.MouseButton1Up:Connect(function() AP.tw(b, 0.12, { BackgroundColor3 = hover }) end)
	b.MouseButton1Click:Connect(cb)
	return b
end

local function note(parent, text, order, getText)
	local l = new("TextLabel", { Size = UDim2.new(1, 0, 0, 0), AutomaticSize = Enum.AutomaticSize.Y, BackgroundTransparency = 1, TextWrapped = true, TextXAlignment = Enum.TextXAlignment.Left, TextYAlignment = Enum.TextYAlignment.Top, TextColor3 = T.sub, Font = Enum.Font.Gotham, TextSize = 11, Text = text, LayoutOrder = order }, parent)
	if getText then table.insert(syncs, function() l.Text = getText() end) end
	return l
end

----------------------------------------------------------------- window
gui = new("ScreenGui", { Name = "ProjectCheatsMenu", ResetOnSpawn = false, DisplayOrder = 50 })
do -- window size: as large as the screen allows (wide enough for two columns of cards), never below the old 620 x 420
	local okV, vp = pcall(function() return workspace.CurrentCamera.ViewportSize end)
	vp = okV and vp or Vector2.new(900, 600)
	AP.winW = math.clamp(math.floor(vp.X - 80), 620, 960)
	AP.winH = math.clamp(math.floor(vp.Y - 80), 420, 760)
end
main = new("Frame", { Name = "Main", Size = UDim2.fromOffset(AP.winW, AP.winH), Position = UDim2.new(0.5, -AP.winW // 2, 0.5, -AP.winH // 2), BackgroundColor3 = Color3.new(1, 1, 1), BorderSizePixel = 0, Active = true, ClipsDescendants = true }, gui)
corner(main, 12)
AP.grad(main, Color3.fromRGB(15, 14, 21), Color3.fromRGB(8, 8, 12), 90)
do
	local st = new("UIStroke", { Color = Color3.new(1, 1, 1), Thickness = 1.5, Transparency = 0.15, ApplyStrokeMode = Enum.ApplyStrokeMode.Border }, main)
	AP.grad(st, T.accent, T.violet, 45)
end

local topbar = new("Frame", { Size = UDim2.new(1, 0, 0, 44), BackgroundColor3 = T.sidebar, BorderSizePixel = 0 }, main)
do -- logo mark, title, author chip, accent line under the bar
	local logo = new("Frame", { Position = UDim2.fromOffset(12, 8), Size = UDim2.fromOffset(28, 28), BackgroundColor3 = Color3.new(1, 1, 1), BorderSizePixel = 0 }, topbar)
	corner(logo, 8)
	AP.grad(logo, T.accent, T.violet, 45)
	new("TextLabel", { Size = UDim2.fromScale(1, 1), BackgroundTransparency = 1, Text = "PC", TextColor3 = Color3.new(1, 1, 1), Font = Enum.Font.GothamBlack, TextSize = 12 }, logo)
	new("TextLabel", { Position = UDim2.fromOffset(50, 6), Size = UDim2.new(0, 200, 0, 18), BackgroundTransparency = 1, Text = "PROJECT CHEATS", TextColor3 = T.text, Font = Enum.Font.GothamBlack, TextSize = 15, TextXAlignment = Enum.TextXAlignment.Left }, topbar)
	new("TextLabel", { Position = UDim2.fromOffset(50, 24), Size = UDim2.new(0, 200, 0, 14), BackgroundTransparency = 1, Text = "made by kmk", TextColor3 = T.accent, Font = Enum.Font.GothamMedium, TextSize = 11, TextXAlignment = Enum.TextXAlignment.Left }, topbar)
	local line = new("Frame", { AnchorPoint = Vector2.new(0, 1), Position = UDim2.new(0, 0, 1, 0), Size = UDim2.new(1, 0, 0, 2), BackgroundColor3 = Color3.new(1, 1, 1), BorderSizePixel = 0 }, topbar)
	AP.grad(line, T.accent, T.violet, 0)
end

local minimized = false
local body -- forward ref
local function barBtn(txt, x, cb, hoverCol)
	local b = new("TextButton", { AnchorPoint = Vector2.new(1, 0.5), Position = UDim2.new(1, x, 0.5, -1), Size = UDim2.fromOffset(28, 24), BackgroundColor3 = Color3.fromRGB(34, 34, 46), Text = txt, TextColor3 = T.text, Font = Enum.Font.GothamBold, TextSize = 14, AutoButtonColor = false }, topbar)
	corner(b, 7)
	b.MouseEnter:Connect(function() AP.tw(b, 0.12, { BackgroundColor3 = hoverCol }) end)
	b.MouseLeave:Connect(function() AP.tw(b, 0.12, { BackgroundColor3 = Color3.fromRGB(34, 34, 46) }) end)
	b.MouseButton1Click:Connect(cb)
end
barBtn("-", -44, function()
	minimized = not minimized
	body.Visible = not minimized
	main.Size = minimized and UDim2.fromOffset(AP.winW, 44) or UDim2.fromOffset(AP.winW, AP.curH or AP.winH)
end, Color3.fromRGB(58, 56, 76))
barBtn("x", -10, function() main.Visible = false end, Color3.fromRGB(190, 55, 70))

topbar.InputBegan:Connect(function(i)
	if isPress(i) then
		local startMouse, startPos = i.Position, main.Position
		activeDrag = function(pos)
			local d = pos - startMouse
			main.Position = UDim2.new(startPos.X.Scale, startPos.X.Offset + d.X, startPos.Y.Scale, startPos.Y.Offset + d.Y)
		end
	end
end)

body = new("Frame", { Position = UDim2.fromOffset(0, 44), Size = UDim2.new(1, 0, 1, -44), BackgroundTransparency = 1 }, main)

local sidebar = new("Frame", { Size = UDim2.new(0, 164, 1, 0), BackgroundColor3 = T.sidebar, BorderSizePixel = 0 }, body)
new("Frame", { AnchorPoint = Vector2.new(1, 0), Position = UDim2.new(1, 0, 0, 0), Size = UDim2.new(0, 1, 1, 0), BackgroundColor3 = Color3.new(1, 1, 1), BackgroundTransparency = 0.93, BorderSizePixel = 0 }, sidebar)
local sideList = new("Frame", { Size = UDim2.new(1, 0, 1, -50), Position = UDim2.fromOffset(0, 8), BackgroundTransparency = 1 }, sidebar)
pad(sideList, 8); list(sideList, 4)
do -- footer: the menu key
	local keyName = "Delete"
	pcall(function() keyName = CONFIG.MenuKey.Name end)
	local f = new("Frame", { AnchorPoint = Vector2.new(0, 1), Position = UDim2.new(0, 8, 1, -8), Size = UDim2.new(1, -16, 0, 34), BackgroundColor3 = T.panel, BorderSizePixel = 0 }, sidebar)
	corner(f, 8)
	new("TextLabel", { Size = UDim2.fromScale(1, 1), BackgroundTransparency = 1, Text = "Hide / show menu:  " .. string.upper(keyName), TextColor3 = T.sub, Font = Enum.Font.GothamMedium, TextSize = 10 }, f)
end

local content = new("Frame", { Position = UDim2.fromOffset(164, 0), Size = UDim2.new(1, -164, 1, 0), BackgroundTransparency = 1 }, body)
local scrollPad = new("Frame", { Size = UDim2.fromScale(1, 1), BackgroundTransparency = 1 }, content)
pad(scrollPad, 12)

local pages, order = {}, {}
local function page(name)
	local scroll = new("ScrollingFrame", { Size = UDim2.fromScale(1, 1), BackgroundTransparency = 1, BorderSizePixel = 0, ScrollBarThickness = 4, ScrollBarImageColor3 = T.accent, ScrollBarImageTransparency = 0.35, CanvasSize = UDim2.new(), AutomaticCanvasSize = Enum.AutomaticSize.Y, Visible = false }, scrollPad)
	list(scroll, 8)
	-- two columns of cards side by side, a footer for full-width cards underneath; AP.balance spreads the cards over the columns
	local row = new("Frame", { Name = "Columns", Size = UDim2.new(1, 0, 0, 0), AutomaticSize = Enum.AutomaticSize.Y, BackgroundTransparency = 1, LayoutOrder = 1 }, scroll)
	new("UIListLayout", { FillDirection = Enum.FillDirection.Horizontal, Padding = UDim.new(0, 8), SortOrder = Enum.SortOrder.LayoutOrder }, row)
	local function column(o)
		local f = new("Frame", { Name = "Column" .. o, Size = UDim2.new(0.5, -4, 0, 0), AutomaticSize = Enum.AutomaticSize.Y, BackgroundTransparency = 1, LayoutOrder = o }, row)
		list(f, 8)
		return f
	end
	local footer = new("Frame", { Name = "Footer", Size = UDim2.new(1, 0, 0, 0), AutomaticSize = Enum.AutomaticSize.Y, BackgroundTransparency = 1, LayoutOrder = 2 }, scroll)
	list(footer, 8)
	AP.cols = AP.cols or {}; AP.cardList = AP.cardList or {}
	AP.cols[scroll] = { column(1), column(2), footer = footer }
	AP.cardList[scroll] = {}
	pages[name] = scroll
	table.insert(order, name)
	return scroll
end

local navBtns = {}
local function showPage(name)
	AP.activePage = name
	for n, s in pairs(pages) do s.Visible = (n == name) end
	for n, b in pairs(navBtns) do
		local on = n == name
		AP.tw(b, 0.14, { BackgroundTransparency = on and 0 or 1 })
		AP.tw(b.TextLabel, 0.14, { TextColor3 = on and T.text or T.sub })
		AP.tw(b.Indicator, 0.14, { BackgroundTransparency = on and 0 or 1 })
		AP.tw(b.Dot, 0.14, { BackgroundColor3 = on and T.accent or T.off })
	end
end

-- the icon argument is no longer used: the old glyphs showed as empty boxes, the menu now draws a dot and an accent bar instead
local function navItem(name, icon, order_)
	local b = new("TextButton", { Size = UDim2.new(1, 0, 0, 38), BackgroundColor3 = T.panel, BackgroundTransparency = 1, Text = "", AutoButtonColor = false, LayoutOrder = order_ }, sideList)
	corner(b, 8)
	local ind = new("Frame", { Name = "Indicator", Position = UDim2.fromOffset(0, 9), Size = UDim2.fromOffset(3, 20), BackgroundColor3 = T.accent, BackgroundTransparency = 1, BorderSizePixel = 0 }, b)
	corner(ind, 2)
	local dot = new("Frame", { Name = "Dot", Position = UDim2.fromOffset(16, 15), Size = UDim2.fromOffset(8, 8), BackgroundColor3 = T.off, BorderSizePixel = 0 }, b)
	corner(dot, 4)
	new("TextLabel", { Name = "TextLabel", Size = UDim2.new(1, -40, 1, 0), Position = UDim2.fromOffset(34, 0), BackgroundTransparency = 1, Text = name, TextColor3 = T.sub, Font = Enum.Font.GothamBold, TextSize = 13, TextXAlignment = Enum.TextXAlignment.Left }, b)
	b.MouseEnter:Connect(function() if AP.activePage ~= name then AP.tw(b, 0.1, { BackgroundTransparency = 0.6 }) end end)
	b.MouseLeave:Connect(function() if AP.activePage ~= name then AP.tw(b, 0.1, { BackgroundTransparency = 1 }) end end)
	b.MouseButton1Click:Connect(function() showPage(name) end)
	navBtns[name] = b
	return b
end

----------------------------------------------------------------- pages
local pMovement = page("Movement")
navItem("Movement", "➤", 1)
local movementCard = card(pMovement, 1)
heading(movementCard, "Speed boost", 1)
toggle(movementCard, "Enabled", function() return S.speed end, setSpeed, 2)
slider(movementCard, "Boost (extra studs/s)", 0, CONFIG.BoostMax, 1, function() return S.boost end, setBoost, 3)

local noclipCard = card(pMovement, 2)
heading(noclipCard, "Noclip (safe)", 1)
toggle(noclipCard, "Enabled", function() return S.noclip end, setNoclip, 2)
note(noclipCard, "", 3, function() return S.noclipStatus end)
note(noclipCard, "Walk through walls and objects. Client side only, no speed change and nothing sent to the server. A fall out of the map is caught and you are put back on the last safe spot, kill zones act as walls, and switching it off inside a wall moves you out. Round rules (rope hits, guns, red light) still apply.", 4)

local pCombat = page("Combat")
navItem("Combat", "⚔", 2)
local reachCard = card(pCombat, 1)
heading(reachCard, "Extended reach (knife)", 1)
toggle(reachCard, "Enabled", function() return S.reach end, setReach, 2)
toggle(reachCard, "360 mode (hit all around)", function() return S.around end, setAround, 3)
slider(reachCard, "Reach (studs)", CONFIG.ReachMin, CONFIG.ReachMax, 1, function() return S.reachLen end, setReachLen, 4)
slider(reachCard, "Hit width", CONFIG.WidthMin, CONFIG.WidthMax, 1, function() return S.reachWidth end, setReachWidth, 5)
toggle(reachCard, "Hit multiple players", function() return S.multi end, setMulti, 6)
slider(reachCard, "Max targets per swing", 1, CONFIG.TargetsMax, 1, function() return S.maxTargets end, setMaxTargets, 7)
note(reachCard, "", 8, function() return S.last .. (S.sent and ("\n" .. S.sent) or "") end)
note(reachCard, "Swing your knife as normal. The server may refuse far or extra hits, so raise reach slowly.", 9)

local pPush = page("Push")
navItem("Push", "⇢", 3)
local pushCard = card(pPush, 1)
heading(pushCard, "Extended push (F)", 1)
toggle(pushCard, "Enabled", function() return S.push end, setPush, 2)
toggle(pushCard, "360 push (hit all around)", function() return S.pushAround end, setPushAround, 3)
slider(pushCard, "Push range (studs)", PUSH.LenMin, PUSH.LenMax, 1, function() return S.pushLen end, setPushLen, 4)
slider(pushCard, "Push width (forward mode)", PUSH.WidthMin, PUSH.WidthMax, 1, function() return S.pushWidth end, setPushWidth, 5)
toggle(pushCard, "Push multiple players", function() return S.pushMulti end, setPushMulti, 6)
slider(pushCard, "Max push targets", 1, PUSH.TargetsMax, 1, function() return S.pushTargets end, setPushTargets, 7)
toggle(pushCard, "Push away from me", function() return S.pushAway end, setPushAway, 8)
note(pushCard, "", 10, function() return S.pushStatus end)
note(pushCard, "Press F as normal. The game only pushes when F is off cooldown. Push strength is fixed by the server: it rejects any push vector longer than the game's own, and ignores repeated pushes inside the cooldown.", 13)
note(pushCard, "", 11, function() return S.pushFlags or "" end)
button(pushCard, "Unstick push", unstickPush, 12)
note(pushCard, "The server only accepts a push from about 6.5 studs, whatever the range slider says.", 14)

do
local antiCard = card(pPush, 2)
heading(antiCard, "Anti push", 1)
toggle(antiCard, "Enabled", function() return S.antiPush end, AP.set, 2)
note(antiCard, "", 3, function() return S.antiPushStatus end)
note(antiCard, "", 5, function() return "stand-ups sent: " .. tostring(S.antiGetUps or 0) end)
note(antiCard, "Other players' pushes no longer move you or knock you down. Your own F push keeps working. Turn it off to be pushable again.", 4)
end

do
local safeCard = card(pPush, 3)
heading(safeCard, "Anti push safe", 1)
toggle(safeCard, "Enabled", function() return S.antiSafe end, function(v) AP.safeSet(v) end, 2)
slider(safeCard, "Max drift speed (studs/s)", 0, 30, 1, function() return S.antiSafeSpeed end, function(v) S.antiSafeSpeed = math.clamp(math.floor(v + 0.5), 0, 30); syncAll() end, 3)
note(safeCard, "", 4, function() return S.antiSafeStatus end)
note(safeCard, "", 5, function() return "pushes softened: " .. tostring(S.antiSafeHits or 0) end)
note(safeCard, "The push animation and fall still play, but your sideways and upward speed is held to the slider value while you are being pushed, so you only move a little. Lower is less movement. Turns full Anti push off while on.", 6)
end

local auraCard = card(pCombat, 2)
heading(auraCard, "Kill aura", 1)
toggle(auraCard, "Enabled", function() return S.aura end, setAura, 2)
slider(auraCard, "Aura range (studs)", CONFIG.AuraRangeMin, CONFIG.AuraRangeMax, 1, function() return S.auraRange end, setAuraRange, 3)
slider(auraCard, "Max targets per round", 1, CONFIG.AuraTargetsMax, 1, function() return S.auraTargets end, setAuraTargets, 4)
toggle(auraCard, "Dry run (no damage sent)", function() return S.auraDry end, setAuraDry, 5)
note(auraCard, "", 6, function() return S.auraStatus end)
note(auraCard, "Needs the knife equipped. Fires once per cooldown at every player in range, nearest first.", 7)

local bypassCard = card(pCombat, 3)
heading(bypassCard, "Server range bypass", 1)
toggle(bypassCard, "Enabled (teleport-stamp per hit)", function() return S.bypass end, setBypass, 2)
slider(bypassCard, "Stamp hold (seconds)", 0, 0.2, 0.005, function() return S.bypassHold end, setBypassHold, 3)
slider(bypassCard, "Stand-off behind target (studs)", 0.5, 15, 0.5, function() return S.bypassOffset end, setBypassOffset, 4)
note(bypassCard, "", 5, function() return S.bypassStatus end)
note(bypassCard, "Micro-teleports you next to the target the moment each damage (aura) and pole packet goes out, then snaps you back. Beats the server's distance check for those two. Push is left alone (no teleport) because the server reads your replicated HRP position for push and only movement changes that. Disabled while invisible (ghost) is on so your real body stays hidden.", 6)

local pPlayers = page("Players")
navItem("Players", "☰", 5)
local exclCard = card(pPlayers, 1)
heading(exclCard, "Player exclusion", 1)
AP.exclQuery = ""
AP.exclSearch = new("TextBox", { Size = UDim2.new(1, 0, 0, 30), BackgroundColor3 = Color3.fromRGB(14, 14, 20), BorderSizePixel = 0, Text = "", PlaceholderText = "Search player (name or display name)", PlaceholderColor3 = T.sub, TextColor3 = T.text, Font = Enum.Font.Gotham, TextSize = 12, TextXAlignment = Enum.TextXAlignment.Left, ClearTextOnFocus = false, LayoutOrder = 2 }, exclCard)
corner(AP.exclSearch, 8); pad(AP.exclSearch, 10)
AP.exclStroke = new("UIStroke", { Color = Color3.new(1, 1, 1), Transparency = 0.9, Thickness = 1, ApplyStrokeMode = Enum.ApplyStrokeMode.Border }, AP.exclSearch)
AP.exclSearch.Focused:Connect(function() AP.exclStroke.Color = T.accent; AP.exclStroke.Transparency = 0.2 end)
AP.exclSearch.FocusLost:Connect(function() AP.exclStroke.Color = Color3.new(1, 1, 1); AP.exclStroke.Transparency = 0.9 end)
local exclList = new("ScrollingFrame", { Size = UDim2.new(1, 0, 0, 184), BackgroundColor3 = Color3.fromRGB(14, 14, 20), BorderSizePixel = 0, ScrollBarThickness = 4, ScrollBarImageColor3 = T.accent, ScrollBarImageTransparency = 0.35, CanvasSize = UDim2.new(), AutomaticCanvasSize = Enum.AutomaticSize.Y, LayoutOrder = 3 }, exclCard)
corner(exclList, 8); pad(exclList, 6)
new("UIStroke", { Color = Color3.new(1, 1, 1), Transparency = 0.93, Thickness = 1, ApplyStrokeMode = Enum.ApplyStrokeMode.Border }, exclList)
list(exclList, 5).SortOrder = Enum.SortOrder.Name
local emptyLabel = new("TextLabel", { Name = "~empty", Size = UDim2.new(1, 0, 0, 24), BackgroundTransparency = 1, Text = "No other players in this server", TextColor3 = T.sub, Font = Enum.Font.Gotham, TextSize = 11 }, exclList)

local exclRows = {}
-- shows only the rows that match the search text, and the right "nothing here" message
local function refreshEmpty()
	local q = string.lower(AP.exclQuery or "")
	local shown = 0
	for _, r in pairs(exclRows) do
		local v = q == "" or string.find(r.key, q, 1, true) ~= nil
		r.btn.Visible = v
		if v then shown += 1 end
	end
	if next(exclRows) == nil then
		emptyLabel.Text = "No other players in this server"
		emptyLabel.Visible = true
	elseif shown == 0 then
		emptyLabel.Text = "No player matches your search"
		emptyLabel.Visible = true
	else
		emptyLabel.Visible = false
	end
end
AP.exclSearch:GetPropertyChangedSignal("Text"):Connect(function() AP.exclQuery = AP.exclSearch.Text; refreshEmpty() end)
local function removeRow(p)
	local r = exclRows[p]
	if r then exclRows[p] = nil; r.btn:Destroy() end
	refreshEmpty(); syncAll()
end
table.insert(syncs, function()
	for _, r in pairs(exclRows) do
		local ex = S.excluded[r.userId] == true
		r.btn.BackgroundColor3 = ex and Color3.fromRGB(52, 26, 40) or Color3.fromRGB(28, 28, 40)
		r.stroke.Color = ex and T.accent or Color3.new(1, 1, 1)
		r.stroke.Transparency = ex and 0.45 or 0.93
		r.mark.Visible = ex
		r.ex.Text = ex and "UNEX" or "EX"
		r.ex.BackgroundColor3 = ex and Color3.fromRGB(190, 60, 70) or Color3.fromRGB(52, 52, 70)
	end
end)
local function addRow(p)
	if p == lp or exclRows[p] then return end
	local userId = p.UserId
	local btn = new("TextButton", { Name = string.lower(p.Name), Size = UDim2.new(1, 0, 0, 34), BackgroundColor3 = Color3.fromRGB(28, 28, 40), Text = "", AutoButtonColor = false }, exclList)
	corner(btn, 8)
	local stroke = new("UIStroke", { Color = Color3.new(1, 1, 1), Transparency = 0.93, Thickness = 1, ApplyStrokeMode = Enum.ApplyStrokeMode.Border }, btn)
	-- round initial badge in a colour taken from the name
	local hue = (string.byte(p.Name, 1) * 7 + #p.Name * 13) % 100 / 100
	local badge = new("Frame", { Position = UDim2.fromOffset(8, 4), Size = UDim2.fromOffset(26, 26), BackgroundColor3 = Color3.fromHSV(hue, 0.55, 0.9), BorderSizePixel = 0 }, btn)
	corner(badge, 13)
	-- the initial stays until the player's Roblox headshot has loaded, then the headshot replaces it
	local initial = new("TextLabel", { Size = UDim2.fromScale(1, 1), BackgroundTransparency = 1, Text = string.upper(string.sub(p.DisplayName, 1, 1)), TextColor3 = Color3.new(1, 1, 1), Font = Enum.Font.GothamBlack, TextSize = 12 }, badge)
	local face = new("ImageLabel", { Size = UDim2.fromScale(1, 1), BackgroundColor3 = Color3.fromRGB(20, 20, 30), BackgroundTransparency = 1, BorderSizePixel = 0, Image = string.format("rbxthumb://type=AvatarHeadShot&id=%d&w=100&h=100", userId), ZIndex = 2 }, badge)
	corner(face, 13)
	task.spawn(function()
		-- IsLoaded stays false for rbxthumb images, so ask the content provider; swap only on a successful fetch
		local okP, status
		okP = pcall(function()
			game:GetService("ContentProvider"):PreloadAsync({ face }, function(_, st) status = st end)
		end)
		if okP and status == Enum.AssetFetchStatus.Success and face.Parent then
			face.BackgroundTransparency = 0
			initial.Visible = false
		end
	end)
	local label = p.DisplayName == p.Name and p.Name or string.format("%s (@%s)", p.DisplayName, p.Name)
	new("TextLabel", { Size = UDim2.new(1, -212, 1, 0), Position = UDim2.fromOffset(42, 0), BackgroundTransparency = 1, Text = label, TextColor3 = T.text, Font = Enum.Font.GothamMedium, TextSize = 12, TextXAlignment = Enum.TextXAlignment.Left, TextTruncate = Enum.TextTruncate.AtEnd }, btn)
	local mark = new("TextLabel", { AnchorPoint = Vector2.new(1, 0.5), Position = UDim2.new(1, -112, 0.5, 0), Size = UDim2.fromOffset(66, 18), BackgroundColor3 = T.accent, BackgroundTransparency = 0.8, Text = "EXCLUDED", TextColor3 = T.accent, Font = Enum.Font.GothamBold, TextSize = 9, Visible = false }, btn)
	corner(mark, 5)
	btn.MouseButton1Click:Connect(function() AP.setExcluded(userId, not S.excluded[userId]) end)
	local tpBtn = new("TextButton", { AnchorPoint = Vector2.new(1, 0.5), Position = UDim2.new(1, -8, 0.5, 0), Size = UDim2.fromOffset(40, 22), BackgroundColor3 = Color3.new(1, 1, 1), Text = "TP", TextColor3 = Color3.new(1, 1, 1), Font = Enum.Font.GothamBold, TextSize = 11, AutoButtonColor = true, ZIndex = 2 }, btn)
	corner(tpBtn, 6)
	AP.grad(tpBtn, T.accent, T.violet, 0)
	tpBtn.MouseButton1Click:Connect(function() AP.tp(p) end)
	local exBtn = new("TextButton", { AnchorPoint = Vector2.new(1, 0.5), Position = UDim2.new(1, -54, 0.5, 0), Size = UDim2.fromOffset(50, 22), BackgroundColor3 = Color3.fromRGB(52, 52, 70), Text = "EX", TextColor3 = Color3.new(1, 1, 1), Font = Enum.Font.GothamBold, TextSize = 11, AutoButtonColor = true, ZIndex = 2 }, btn)
	corner(exBtn, 6)
	exBtn.MouseButton1Click:Connect(function() AP.setExcluded(userId, not S.excluded[userId]) end)
	exclRows[p] = { btn = btn, mark = mark, userId = userId, ex = exBtn, stroke = stroke, key = string.lower(p.Name .. " " .. p.DisplayName) }
	refreshEmpty(); syncAll()
end
table.insert(conns, Players.PlayerAdded:Connect(addRow))
table.insert(conns, Players.PlayerRemoving:Connect(removeRow))
for _, p in ipairs(Players:GetPlayers()) do addRow(p) end

button(exclCard, "Clear exclusions", AP.clearExclusions, 4)
note(exclCard, "", 5, AP.exclusionSummary)
note(exclCard, "Excluded players are skipped by reach, push and the aura. Kept by user id, so a rejoin stays excluded.", 6)
note(exclCard, "", 7, function() return S.tpStatus end)
note(exclCard, "TP puts you next to that player, on checked ground, never inside a wall or a kill zone. EX excludes or un-excludes that player (clicking the name does the same), TP teleports. The search box above the list filters by name or display name.", 8)

----------------------------------------------------------------- game: glass bridge esp
-- Same logic as the Squid Hub glass ESP: every part named "Glass" under workspace.GAME["Glass Stepping Stones"].Glass that has
-- no TouchTransmitter gets a green highlight. Highlights are tagged so they can be removed again.
local GLASS_TAG = "ProjectGlassESP"
local glassHighlights = {}
local glassOn, glassStatus = false, "off"

local function clearGlassESP()
	for _, h in ipairs(glassHighlights) do pcall(function() h:Destroy() end) end
	table.clear(glassHighlights)
end

local function applyGlassESP()
	local gameFolder = workspace:FindFirstChild("GAME")
	local stones = gameFolder and gameFolder:FindFirstChild("Glass Stepping Stones")
	local glass = stones and stones:FindFirstChild("Glass")
	if not glass then return false end
	for _, descendant in ipairs(glass:GetDescendants()) do
		if descendant:IsA("BasePart") and descendant.Name == "Glass" then
			if not descendant:FindFirstChildOfClass("TouchTransmitter") then
				local highlight = Instance.new("Highlight")
				highlight.Name = GLASS_TAG
				highlight.Adornee = descendant
				highlight.FillColor = Color3.fromRGB(0, 255, 0)
				highlight.OutlineColor = Color3.fromRGB(255, 255, 255)
				highlight.Parent = descendant
				table.insert(glassHighlights, highlight)
			end
		end
	end
	return true
end

local function setGlassESP(on)
	clearGlassESP()
	glassOn = on
	if on then
		if applyGlassESP() then
			glassStatus = string.format("marking %d safe pane(s)", #glassHighlights)
		else
			glassOn = false
			glassStatus = "the glass bridge isn't loaded yet, switch it on again when the round starts"
		end
	else
		glassStatus = "off"
	end
	syncAll()
end

local pGame = page("Game")
navItem("Game", "◈", 6)
do -- Season 2 on the left, Season 1 on the right; the bar above them hides or shows a season, the other one then takes the whole width
	local pc = AP.cols[pGame]
	local bar = new("Frame", { Name = "SeasonBar", Size = UDim2.new(1, 0, 0, 30), BackgroundTransparency = 1, LayoutOrder = 0 }, pGame)
	new("UIListLayout", { FillDirection = Enum.FillDirection.Horizontal, Padding = UDim.new(0, 8), SortOrder = Enum.SortOrder.LayoutOrder }, bar)
	AP.seasonHidden = {}
	local function relayout()
		local h1, h2 = AP.seasonHidden[1] == true, AP.seasonHidden[2] == true
		pc[1].Visible, pc[2].Visible = not h1, not h2
		local both = not h1 and not h2
		pc[1].Size = (both and UDim2.new(0.5, -4, 0, 0)) or UDim2.new(1, 0, 0, 0)
		pc[2].Size = (both and UDim2.new(0.5, -4, 0, 0)) or UDim2.new(1, 0, 0, 0)
	end
	local function header(col, name, o)
		local b = new("TextButton", { Name = "SeasonHeader" .. col, Size = UDim2.new(0.5, -4, 1, 0), BackgroundColor3 = T.card, TextColor3 = T.accent, Font = Enum.Font.GothamBold, TextSize = 12, AutoButtonColor = true, LayoutOrder = o, Text = name .. "   [hide]" }, bar)
		corner(b, 8)
		new("UIStroke", { Color = T.accent, Transparency = 0.6, Thickness = 1, ApplyStrokeMode = Enum.ApplyStrokeMode.Border }, b)
		b.MouseButton1Click:Connect(function()
			AP.seasonHidden[col] = not AP.seasonHidden[col]
			b.Text = name .. (AP.seasonHidden[col] and "   [show]" or "   [hide]")
			relayout()
		end)
	end
	header(1, "SEASON 2", 1)
	header(2, "SEASON 1", 2)
end
local glassCard = card(pGame, 1, false, 2)
heading(glassCard, "Glass bridge ESP", 1)
toggle(glassCard, "Enabled", function() return glassOn end, setGlassESP, 2)
note(glassCard, "", 3, function() return glassStatus end)
note(glassCard, "Highlights the safe panes (the ones with no touch trigger). Switch it on once the glass bridge has loaded.", 4)

----------------------------------------------------------------- game: auto dalgona
-- The hub version only fired ReplicatedStorage.WinDalgona. The game's own win routine (the local function WinDalgona inside
-- GameModule_Local) also restores the camera, un-hides every player, brings the arena back and closes the cookie UI, so this
-- finds that live routine inside the Controls actor and runs it instead. It exists only while the cookie is being cut.
local DALGONA = { auto = false, status = "idle" }
local dalgonaChannelId, dalgonaChannelEvent

local DALGONA_COMMON = [[
local chId = ...
local env = getgenv()
local ev = get_comm_channel(chId)
local lp = game:GetService("Players").LocalPlayer
local function say(m) ev:Fire("status", m) end
local function activeWins()
	local list = {}
	local ok, gc = pcall(getgc, false)
	if not ok or type(gc) ~= "table" then return list end
	for _, f in ipairs(gc) do
		if type(f) == "function" then
			local okI, info = pcall(debug.getinfo, f)
			if okI and info and info.name == "WinDalgona" and string.find(tostring(info.short_src), "GameModule_Local", 1, true) then
				local okU, ups = pcall(debug.getupvalues, f)
				if okU and type(ups) == "table" then
					for _, v in ipairs(ups) do
						if typeof(v) == "Instance" then
							local d = v:FindFirstChild("Dalgona")
							if d and d:IsA("ScreenGui") and d.Enabled == true then table.insert(list, f) break end
						end
					end
				end
			end
		end
	end
	return list
end
]]

local DALGONA_WIN_SRC = DALGONA_COMMON .. [[
local list = activeWins()
if #list == 0 then
	say("dalgona isn't running right now: start cutting the cookie first, then press again")
	return
end
for _, f in ipairs(list) do task.spawn(f) end
say("dalgona won through the game's own win routine, so the camera, players and arena restore by themselves")
]]

local DALGONA_AUTO_SRC = DALGONA_COMMON .. [[
env.__ProjectDalgonaGen = (env.__ProjectDalgonaGen or 0) + 1
local gen = env.__ProjectDalgonaGen
say("auto dalgona armed, waiting for the cookie to open")
task.spawn(function()
	while env.__ProjectDalgonaGen == gen do
		task.wait(0.75)
		if #activeWins() > 0 then
			task.wait(0.5)
			local list = activeWins()
			for _, f in ipairs(list) do task.spawn(f) end
			if #list > 0 then say("auto dalgona: won through the game's own win routine") end
			task.wait(5)
		end
	end
end)
]]

local DALGONA_STOP_SRC = [[
local chId = ...
getgenv().__ProjectDalgonaGen = (getgenv().__ProjectDalgonaGen or 0) + 1
get_comm_channel(chId):Fire("status", "auto dalgona off")
]]

-- for when a round already left you stuck (for example after the hub's remote-only win)
local DALGONA_FIX_SRC = DALGONA_COMMON .. [[
local mods = lp.PlayerGui.Controls.Controller.Modules
local done = {}
local function try(name, f)
	local ok, err = pcall(f)
	done[#done + 1] = name .. (ok and " ok" or (" failed: " .. tostring(err)))
end
local FL, CF, CM
try("modules", function()
	FL = require(mods["🔸Functions_Local"])
	CF = require(mods["📸 CameraFunctions"])
	CM = require(mods["🖱️ CursorModule"])
end)
if FL then try("players", function() FL.HideAll(false) end) end
if FL then try("arena", function()
	local g = game:GetService("ReplicatedStorage"):FindFirstChild("GAME")
	local folder = g and g.Value
	local pg = folder and folder:FindFirstChild("PlayGround")
	if pg then FL.HideFolder(pg, 0) end
end) end
if CM then try("cursor", function() CM:Disable() end) end
try("ui", function()
	local gui = lp.PlayerGui:FindFirstChild("Gui")
	local d = gui and gui:FindFirstChild("Dalgona")
	if d then d.Enabled = false end
	lp:GetMouse().Icon = ""
end)
if CF then try("camera", function() CF.resetcam() end) end
task.wait(0.8)
-- the game restores the transparency it saved, but a second hide overwrites that save with 1, so anyone still invisible is fixed here
local BODY = { Head = true, UpperTorso = true, LowerTorso = true, LeftUpperArm = true, LeftLowerArm = true, LeftHand = true,
	RightUpperArm = true, RightLowerArm = true, RightHand = true, LeftUpperLeg = true, LeftLowerLeg = true, LeftFoot = true,
	RightUpperLeg = true, RightLowerLeg = true, RightFoot = true, Torso = true }
BODY["Left Arm"], BODY["Right Arm"], BODY["Left Leg"], BODY["Right Leg"] = true, true, true, true
local fixed = 0
for _, p in ipairs(game:GetService("Players"):GetPlayers()) do
	local ch = p.Character
	if ch then
		for _, part in ipairs(ch:GetChildren()) do
			if part:IsA("BasePart") and BODY[part.Name] and part.Transparency >= 1 then
				part.Transparency = 0
				fixed += 1
			elseif part:IsA("Accessory") then
				local h = part:FindFirstChild("Handle")
				if h and h.Transparency >= 1 then h.Transparency = 0; fixed += 1 end
			end
		end
		local head = ch:FindFirstChild("Head")
		local face = head and head:FindFirstChildOfClass("Decal")
		if face and face.Transparency >= 1 then face.Transparency = 0; fixed += 1 end
	end
end
say("cookie view released: " .. table.concat(done, ", ") .. (fixed > 0 and (", un-hid " .. fixed .. " more part(s)") or ""))
]]

local function ensureDalgonaChannel()
	if dalgonaChannelEvent then return true end
	if typeof(create_comm_channel) ~= "function" or typeof(run_on_actor) ~= "function" then return false end
	dalgonaChannelId, dalgonaChannelEvent = create_comm_channel()
	table.insert(conns, dalgonaChannelEvent.Event:Connect(function(kind, a)
		if kind == "status" and type(a) == "string" then
			DALGONA.status = a
			syncAll()
		end
	end))
	return true
end

local function runInControls(code)
	if not ensureDalgonaChannel() then
		DALGONA.status = "this executor can't run code inside the game's controller (run_on_actor is missing)"
		syncAll()
		return false
	end
	local actor = findControllerActor()
	if not actor then
		DALGONA.status = "the game's controller isn't ready yet, try again in a moment"
		syncAll()
		return false
	end
	local ok, err = pcall(run_on_actor, actor, code, dalgonaChannelId)
	if not ok then
		DALGONA.status = "could not enter the game's controller: " .. tostring(err)
		syncAll()
	end
	return ok
end

local function setDalgonaAuto(on)
	if on then
		if runInControls(DALGONA_AUTO_SRC) then DALGONA.auto = true end
	else
		DALGONA.auto = false
		if dalgonaChannelId then runInControls(DALGONA_STOP_SRC) end
		DALGONA.status = "auto dalgona off"
	end
	syncAll()
end

local dalgonaCard = card(pGame, 2, false, 2)
heading(dalgonaCard, "Auto Dalgona", 1)
toggle(dalgonaCard, "Auto win when the cookie opens", function() return DALGONA.auto end, setDalgonaAuto, 2)
button(dalgonaCard, "Win dalgona now", function() runInControls(DALGONA_WIN_SRC) end, 3)
button(dalgonaCard, "Fix stuck cookie view / invisible players", function() runInControls(DALGONA_FIX_SRC) end, 4)
note(dalgonaCard, "", 5, function() return DALGONA.status end)
note(dalgonaCard, "Wins through the game's own routine, so the camera, players and arena restore on their own. The fix button is for when a round already left you stuck.", 6)

----------------------------------------------------------------- game: auto jump rope balance (A / D prompts)
-- GameModule_Local's "Jump Rope" routine: landing with a 5 stud ray down hitting workspace.GAME["Jump Rope"].MinigameHitbox starts
-- the balance minigame. It shows 1-2 prompts, each randomly Keys.Left (A) or Keys.Right (D), sets the WalkSpeed "Slowness" attribute to
-- 100 and waits on UserInputService.InputBegan for exactly that key (no timer, no remote, a wrong key only plays an error effect).
-- A prompt is live while its key image is Visible and tweened up to scale 1; after a correct key it is tweened back to scale 0.
local JUMPROPE = { auto = false, status = "off", cleared = 0, delayMs = 120 }
local ROPE = {
	ActiveSize = 0.9, -- the key image tweens from 0.01 up to 1 when a prompt shows, anything above this counts as live
	RetryGap = 0.35,  -- seconds to wait for a prompt to clear before pressing again
	MaxAttempts = 4,  -- presses per prompt (keyboard and signal alternate)
	ScanGap = 0.5,    -- seconds between searches for the prompt UI while it isn't found
	FailPause = 2,    -- seconds before a prompt that would not clear is tried again
}
local ROPE_KEYS = {
	Left = { key = Enum.KeyCode.A, pad = Enum.KeyCode.ButtonL1, name = "A" },
	Right = { key = Enum.KeyCode.D, pad = Enum.KeyCode.ButtonR1, name = "D" },
}
local ropeVIM = select(2, pcall(function() return game:GetService("VirtualInputManager") end))
if typeof(ropeVIM) ~= "Instance" then ropeVIM = nil end
local ropeConn, ropeImgs, ropeScanAt = nil, nil, 0
local ropeBusy = {} -- [side] = os.clock() until which the prompt is being handled or paused

local function ropeFind()
	local pg = lp:FindFirstChild("PlayerGui")
	local g = pg and pg:FindFirstChild("Gui")
	local jr = g and g:FindFirstChild("Jump Rope")
	local keys = jr and jr:FindFirstChild("Keys")
	if not keys then return nil end
	local found = {}
	for side in pairs(ROPE_KEYS) do
		local k = keys:FindFirstChild(side)
		local img = k and k:FindFirstChild("image")
		if not (img and img:IsA("GuiObject")) then return nil end
		found[side] = img
	end
	return found
end

local function ropeActive(img)
	return img.Parent ~= nil and img.Visible and img.Size.X.Scale >= ROPE.ActiveSize
end

-- one press of the key a prompt asks for; returns how it was sent, or nil when nothing could be sent
local function ropePress(side, img, attempt)
	local k = ROPE_KEYS[side]
	local pad = false
	pcall(function() pad = UIS.PreferredInput == Enum.PreferredInput.Gamepad end)
	if not UIS.KeyboardEnabled and not pad then -- touch: the game also accepts a tap on the key image
		if typeof(firesignal) == "function" and pcall(firesignal, img.MouseButton1Click) then return "tap" end
		return nil
	end
	-- the game's handler only reads UserInputType and KeyCode, so the signal path hands it exactly those
	if pad or attempt % 2 == 0 or not ropeVIM then
		if typeof(firesignal) ~= "function" then return nil end
		local fake = {
			UserInputType = pad and Enum.UserInputType.Gamepad1 or Enum.UserInputType.Keyboard,
			KeyCode = pad and k.pad or k.key,
			UserInputState = Enum.UserInputState.Begin,
		}
		return pcall(firesignal, UIS.InputBegan, fake, false) and "signal" or nil
	end
	ropeVIM:SendKeyEvent(true, k.key, false, game)
	task.wait(0.03)
	ropeVIM:SendKeyEvent(false, k.key, false, game)
	return "keyboard"
end

local function ropeSolve(side, img)
	local shownAt = os.clock()
	task.wait(JUMPROPE.delayMs / 1000) -- the game connects its key listener in the same frame it shows the prompt
	local waited = 0
	while JUMPROPE.auto and UIS:GetFocusedTextBox() and waited < 3 do task.wait(0.1); waited += 0.1 end
	for attempt = 1, ROPE.MaxAttempts do
		if not JUMPROPE.auto then return end
		if not ropeActive(img) then
			JUMPROPE.status = string.format("the %s prompt was already cleared", ROPE_KEYS[side].name)
			syncAll()
			return
		end
		local how = ropePress(side, img, attempt)
		local t0 = os.clock()
		while JUMPROPE.auto and ropeActive(img) and os.clock() - t0 < ROPE.RetryGap do task.wait() end
		if not ropeActive(img) then
			JUMPROPE.cleared += 1
			JUMPROPE.status = string.format("cleared the %s prompt (%s, try %d) %.2f s after it showed, %d cleared so far", ROPE_KEYS[side].name, how or "?", attempt, os.clock() - shownAt, JUMPROPE.cleared)
			syncAll()
			return
		end
	end
	if JUMPROPE.auto and ropeActive(img) then
		JUMPROPE.status = string.format("the %s prompt did not clear after %d tries, press it yourself", ROPE_KEYS[side].name, ROPE.MaxAttempts)
		syncAll()
	end
end

local function ropeStep()
	local now = os.clock()
	if not ropeImgs or not ropeImgs.Left.Parent or not ropeImgs.Right.Parent then
		if now < ropeScanAt then return end
		ropeScanAt = now + ROPE.ScanGap
		ropeImgs = ropeFind()
		if not ropeImgs then return end
	end
	for side, img in pairs(ropeImgs) do
		if (ropeBusy[side] or 0) <= now and ropeActive(img) then
			ropeBusy[side] = math.huge
			task.spawn(function()
				local ok, err = pcall(ropeSolve, side, img)
				if not ok then JUMPROPE.status = "error: " .. tostring(err); syncAll() end
				ropeBusy[side] = ropeActive(img) and (os.clock() + ROPE.FailPause) or 0
			end)
		end
	end
end

local function setRopeAuto(on)
	if ropeConn then ropeConn:Disconnect(); ropeConn = nil end
	table.clear(ropeBusy)
	JUMPROPE.auto = on == true
	if JUMPROPE.auto then
		if not ropeVIM and typeof(firesignal) ~= "function" then
			JUMPROPE.auto = false
			JUMPROPE.status = "this executor can't simulate input (no VirtualInputManager and no firesignal)"
		else
			ropeImgs, ropeScanAt = nil, 0
			ropeConn = RunService.Heartbeat:Connect(function()
				local ok, err = pcall(ropeStep)
				if not ok then JUMPROPE.status = "error: " .. tostring(err) end
			end)
			JUMPROPE.status = "armed, waiting for the balance prompt (it appears when you land on the bridge edge)"
		end
	else
		JUMPROPE.status = "off"
	end
	syncAll()
end
local function setRopeDelay(v) JUMPROPE.delayMs = math.clamp(math.floor(v), 0, 500); syncAll() end

local ropeCard = card(pGame, 3, false, 1)
heading(ropeCard, "Auto Jump Rope balance (A / D)", 1)
toggle(ropeCard, "Auto press the A / D prompts", function() return JUMPROPE.auto end, setRopeAuto, 2)
slider(ropeCard, "Reaction delay (ms)", 0, 500, 10, function() return JUMPROPE.delayMs end, setRopeDelay, 3)
note(ropeCard, "", 4, function() return JUMPROPE.status end)
note(ropeCard, "Landing on the bridge edge makes the game ask for A or D and hold you almost still until it gets that key. This presses it for you. The prompt is client side only, nothing is sent to the server.", 5)

do
local gongCard = card(pGame, 4, false, 1)
heading(gongCard, "Auto Gonggi (Pentathlon)", 1)
toggle(gongCard, "Auto complete Gonggi", function() return S.gongAuto end, AP.ggSet, 2)
toggle(gongCard, "Dry run (log only, send nothing)", function() return S.gongDry end, AP.ggDry, 3)
slider(gongCard, "Pace (% of a real run)", 20, 1000, 10, function() return S.gongPace end, AP.ggPace, 4)
note(gongCard, "", 5, function() return S.gongStatus end)
button(gongCard, "Show my character again", AP.ggRestore, 7)
note(gongCard, "Switch it on any time, then leave the stage alone. It sends the same Scramble, Scramble, Scramble, Won messages the game sends, starting at once by default (pace 1000%, about 3 s in total). A real run took about 31 s at 100%. If the status says the server did not confirm, lower the pace.", 6)
end

;(function() -- invisible (ghost): your real body waits far away, a local copy of you walks the map
local INV = { on = false, busy = false }
AP.inv = INV
S.invStatus = "invisible off"
local HIDE = Vector3.new(4000, 0, 4000) -- where the real body waits, same height as the floor you left, on a platform only you have
local G = { conns = {}, tracks = {} }
local function say(msg) S.invStatus = msg; syncAll() end
local function animId(char, folder)
	local a = char:FindFirstChild("Animate")
	local f = a and a:FindFirstChild(folder)
	local an = f and f:FindFirstChildOfClass("Animation")
	if an and an.AnimationId ~= "" then return an.AnimationId end
end

local function cleanup()
	for _, c in ipairs(G.conns) do pcall(function() c:Disconnect() end) end
	G.conns = {}
	for _, t in pairs(G.tracks) do pcall(function() t:Stop(0) end) end
	G.tracks = {}
	if G.ghost then pcall(function() G.ghost:Destroy() end) end
	if G.platform then pcall(function() G.platform:Destroy() end) end
	G.ghost, G.ghostHum, G.ghostRoot, G.platform, G.cur = nil, nil, nil, nil, nil
	local cam = workspace.CurrentCamera
	if cam and G.realHum and G.realHum.Parent then cam.CameraSubject = G.realHum end
	if G.realRoot and G.realRoot.Parent then G.realRoot.Anchored = false end
	INV.on = false
end

-- where the real body goes when you turn it off: the ghost's spot, if it is safe ground, otherwise where you started
local function exitCF()
	local gr = G.ghostRoot
	if not (G.ghost and G.ghost.Parent and gr and gr.Parent) then return nil, "the copy of you was gone" end
	local pos = gr.Position
	if pos.Y < workspace.FallenPartsDestroyHeight + 30 then return nil, "the copy of you was below the map" end
	local rp = RaycastParams.new()
	rp.FilterType = Enum.RaycastFilterType.Exclude
	rp.FilterDescendantsInstances = { G.ghost, G.realChar, G.platform }
	if not workspace:Raycast(pos + Vector3.new(0, 2, 0), Vector3.new(0, -12, 0), rp) then return nil, "there was no ground under the copy of you" end
	if workspace:Raycast(pos, Vector3.new(0, 3, 0), rp) then return nil, "there was no room above the copy of you" end
	local cf = CFrame.new(pos + Vector3.new(0, 0.3, 0)) * gr.CFrame.Rotation
	local okD, danger = pcall(dangerNear, cf, G.realChar)
	if okD and danger then return nil, "the copy of you stood next to a danger zone" end
	return cf
end

local function disable(reason, noTeleport)
	if INV.busy then return end
	INV.busy = true
	local cf, why
	if not noTeleport then
		cf, why = exitCF()
		if not cf then cf = G.home end
	end
	local char, root = G.realChar, G.realRoot
	cleanup()
	if not noTeleport and cf and root and root.Parent and char and char.Parent then
		char:PivotTo(cf)
		root.AssemblyLinearVelocity = Vector3.zero
		root.AssemblyAngularVelocity = Vector3.zero
	end
	INV.busy = false
	if noTeleport then say("invisible off: " .. tostring(reason))
	elseif why then say("invisible off, back at your start spot because " .. why)
	else say("invisible off: you are where the copy of you stood") end
end
INV.disable = disable

local function enable()
	local char = lp.Character
	local root, hum = parts()
	if not (char and root and hum and hum.Health > 0) then say("invisible: no living character") return end
	if root.Anchored then say("invisible: your character is anchored right now") return end
	INV.busy = true
	G = { conns = {}, tracks = {}, realChar = char, realRoot = root, realHum = hum, home = root.CFrame, startHp = hum.Health }
	local prev = char.Archivable
	char.Archivable = true
	local okC, ghost = pcall(function() return char:Clone() end)
	char.Archivable = prev
	if not okC or not ghost then INV.busy = false say("invisible: could not copy your character") return end
	for _, d in ipairs(ghost:GetDescendants()) do
		if d:IsA("LuaSourceContainer") or d.Name == "HitBox" or d:IsA("Sound") then d:Destroy() end
	end
	ghost.Name = "InvisGhost"
	local gh = ghost:FindFirstChildOfClass("Humanoid")
	local gr = ghost:FindFirstChild("HumanoidRootPart")
	if not (gh and gr) then ghost:Destroy() INV.busy = false say("invisible: the copy had no humanoid") return end
	gh.DisplayDistanceType = Enum.HumanoidDisplayDistanceType.None
	gh.BreakJointsOnDeath = false
	pcall(function() gh:SetStateEnabled(Enum.HumanoidStateType.Dead, false) end)
	ghost:PivotTo(G.home)
	ghost.Parent = workspace
	G.ghost, G.ghostHum, G.ghostRoot = ghost, gh, gr
	local animator = gh:FindFirstChildOfClass("Animator") or Instance.new("Animator", gh)
	for _, key in ipairs({ "idle", "walk", "run", "jump", "fall" }) do
		local id = animId(char, key)
		if id then
			local a = Instance.new("Animation")
			a.AnimationId = id
			local okT, tr = pcall(function() return animator:LoadAnimation(a) end)
			if okT and tr then tr.Priority = Enum.AnimationPriority.Core; G.tracks[key] = tr end
		end
	end
	-- the waiting spot: a platform only you have, so the real body stands (no falling state) instead of hanging in the air
	local hp = G.home.Position + HIDE
	local top = G.home.Position.Y - (hum.HipHeight + root.Size.Y / 2)
	local plat = Instance.new("Part")
	plat.Name = "InvisPlatform"; plat.Anchored = true; plat.Size = Vector3.new(60, 4, 60); plat.Transparency = 0.6
	plat.CFrame = CFrame.new(hp.X, top - 2, hp.Z)
	plat.Parent = workspace
	G.platform = plat
	G.hiddenCF = CFrame.new(hp.X, G.home.Position.Y, hp.Z) * G.home.Rotation
	char:PivotTo(G.hiddenCF)
	root.AssemblyLinearVelocity = Vector3.zero
	task.wait(0.35) -- let the real body land on the platform before it is held still
	if not (char.Parent and root.Parent and hum.Health > 0) then cleanup() INV.busy = false say("invisible: your character changed while starting") return end
	root.Anchored = true
	local cam = workspace.CurrentCamera
	if cam then cam.CameraSubject = gh end
	table.insert(G.conns, RunService.RenderStepped:Connect(function()
		if not G.ghost then return end
		if not (G.ghost.Parent and gh.Parent and char.Parent and hum.Parent) then disable("the character changed", true) return end
		if hum.Health <= 0 then disable("you died", true) return end
		if hum.Health > G.startHp then G.startHp = hum.Health end
		if hum.Health < G.startHp - 10 then disable("turned off, your health dropped while hidden") return end
		if gr.Position.Y < workspace.FallenPartsDestroyHeight + 30 then disable("turned off, the copy of you fell below the map") return end
		-- the real body drifted while held (the game still nudges it): put it back so it never leaves its platform
		if not root.Anchored then root.Anchored = true end
		if (root.Position - G.hiddenCF.Position).Magnitude > 1.5 then
			char:PivotTo(G.hiddenCF)
			root.AssemblyLinearVelocity = Vector3.zero
		end
		local c = workspace.CurrentCamera
		if c and c.CameraSubject ~= gh then c.CameraSubject = gh end
		if hum.WalkSpeed > 0 then gh.WalkSpeed = hum.WalkSpeed end
		gh:Move(hum.MoveDirection, false)
		local v = gr.AssemblyLinearVelocity
		local flat = Vector3.new(v.X, 0, v.Z).Magnitude
		local air = gh.FloorMaterial == Enum.Material.Air
		local want = air and (v.Y > 1 and "jump" or "fall") or (flat > 0.5 and (flat > 14 and "run" or "walk") or "idle")
		if not G.tracks[want] then want = "idle" end
		if want ~= G.cur then
			if G.cur and G.tracks[G.cur] then G.tracks[G.cur]:Stop(0.2) end
			if G.tracks[want] then G.tracks[want]:Play(0.2) end
			G.cur = want
		end
		if (want == "walk" or want == "run") and G.tracks[want] then G.tracks[want]:AdjustSpeed(math.clamp(flat / 14.5, 0.3, 3)) end
	end))
	table.insert(G.conns, UIS.JumpRequest:Connect(function()
		if G.ghostHum and G.ghostHum.FloorMaterial ~= Enum.Material.Air and not UIS:GetFocusedTextBox() then G.ghostHum:ChangeState(Enum.HumanoidStateType.Jumping) end
	end))
	table.insert(G.conns, lp.CharacterAdded:Connect(function() disable("you respawned", true) end))
	INV.on = true
	INV.busy = false
	say("invisible on: others cannot see you, you walk as a copy of yourself")
end

INV.set = function(on)
	on = on == true
	if on == INV.on or INV.busy then return end
	task.spawn(function()
		local ok, err = pcall(on and enable or disable, "you turned it off")
		if not ok then
			INV.busy = false
			if G.realRoot then pcall(disable, "error") end
			say("invisible error: " .. tostring(err))
		end
	end)
end
AP.invOff = function() if INV.on then INV.set(false) end end

local invCard = card(pMovement, 9)
heading(invCard, "Invisible (ghost)", 1)
toggle(invCard, "Enabled", function() return INV.on end, function(on) INV.set(on) end, 2)
note(invCard, "", 3, function() return S.invStatus end)
note(invCard, "Your real body stands still far away on a platform only you have, so nobody sees you where you walk. You walk as a local copy of yourself. Turning it off puts you where the copy stands (or where you started if that is not safe ground). While it is on: speed, fly, noclip, push, reach and aura act on the hidden body, not the copy. Nobody can be hit by you and the game still thinks you stand at the hidden spot, so anything that checks your position only sees you again when you turn it off.", 4)
-- safe spot: when your health falls to the chosen value you are moved to the spot you saved
local SAFE = { cooldownUntil = 0 }
local function safePos() return Vector3.new(S.safeX, S.safeY, S.safeZ) end
local function goSafe(reason)
	local root, hum = parts()
	if not (root and hum and hum.Health > 0) or root.Anchored then return false end
	local rp = RaycastParams.new()
	rp.FilterType = Enum.RaycastFilterType.Exclude
	rp.FilterDescendantsInstances = { lp.Character }
	if not workspace:Raycast(safePos() + Vector3.new(0, 2, 0), Vector3.new(0, -12, 0), rp) then
		S.safeStatus = "safe spot skipped: there is no ground there (a different map?)"
		return false
	end
	lp.Character:PivotTo(CFrame.new(safePos()) * root.CFrame.Rotation)
	root.AssemblyLinearVelocity = Vector3.zero
	S.safeStatus = reason
	return true
end
AP.safeSave = function()
	local root = parts()
	if not root then S.safeStatus = "no character to save a spot from" syncAll() return end
	if AP.inv and AP.inv.on then S.safeStatus = "turn invisible mode off before saving a spot" syncAll() return end
	local p = root.Position
	S.safeX, S.safeY, S.safeZ, S.safeHas = p.X, p.Y, p.Z, true
	S.safeStatus = string.format("safe spot saved at (%.0f, %.0f, %.0f)", p.X, p.Y, p.Z)
	syncAll()
end
table.insert(conns, RunService.Heartbeat:Connect(function()
	if not (S.safeOn and S.safeHas) then return end
	local now = os.clock()
	if now < SAFE.cooldownUntil then return end
	local root, hum = parts()
	if not (root and hum) or hum.Health <= 0 or hum.Health > S.safeHp then return end
	if AP.inv and AP.inv.on then return end
	if (root.Position - safePos()).Magnitude < 6 then SAFE.cooldownUntil = now + 2 return end
	SAFE.cooldownUntil = now + 3
	goSafe(string.format("moved to your safe spot at %d HP", hum.Health))
	syncAll()
end))

local safeCard = card(pMovement, 10)
heading(safeCard, "Safe spot", 1)
toggle(safeCard, "Enabled", function() return S.safeOn end, function(on) S.safeOn = on == true; syncAll() end, 2)
slider(safeCard, "Move me when my health is at or below", 5, 95, 1, function() return S.safeHp end, function(v) S.safeHp = math.clamp(math.floor(v + 0.5), 5, 95); syncAll() end, 3)
button(safeCard, "Save my position as the safe spot", AP.safeSave, 4)
button(safeCard, "Go to the safe spot now", function()
	if not S.safeHas then S.safeStatus = "no safe spot saved yet" syncAll() return end
	goSafe("moved to your safe spot")
	syncAll()
end, 5)
button(safeCard, "Clear the safe spot", function() S.safeHas = false; S.safeStatus = "safe spot cleared"; syncAll() end, 6)
note(safeCard, "", 7, function() return S.safeStatus end)
note(safeCard, "Stand where you want to be safe, press Save, then turn it on. When your health drops to the chosen value you are moved there, then it waits 3 seconds before it can move you again. A hit that takes you from above the value to zero in one go cannot be stopped.", 8)

-- RIP V2: the option from the pasted hub (theme list and loader as in that file). Press-to-load only: never automatic, never saved.
local RIP = { themes = { "Light", "Dark", "Red", "Mocha", "Aqua", "Jester" }, idx = 1, status = "not loaded", busy = false }
local RIP_URL = "https://raw.githubusercontent.com/CasperFlyModz/discord.gg-rips/main/SquidProject.lua"
local ripCard = card(pGame, 99, true)
heading(ripCard, "RIP V2", 1)
local themeBtn
themeBtn = button(ripCard, "Theme: " .. RIP.themes[RIP.idx], function()
	RIP.idx = RIP.idx % #RIP.themes + 1
	themeBtn.Text = "Theme: " .. RIP.themes[RIP.idx]
end, 2)
button(ripCard, "Load RIP V2", function()
	if RIP.busy then return end
	RIP.busy = true
	RIP.status = "downloading..."
	syncAll()
	task.spawn(function()
		local theme = RIP.themes[RIP.idx]
		local okG, src = pcall(function() return game:HttpGet(RIP_URL) end)
		if not okG then
			local rq = request or http_request
			if rq then
				local okR, r = pcall(rq, { Url = RIP_URL, Method = "GET" })
				if okR and type(r) == "table" and type(r.Body) == "string" then okG, src = true, r.Body else src = src .. " / " .. tostring(r) end
			end
		end
		if not okG or type(src) ~= "string" or #src < 200 then
			local why = tostring(src)
			if why:lower():find("authentication", 1, true) then
				why = "your executor refused the download (authentication is unavailable in this session). Sign in or activate it in Madium, then press Load again."
			end
			RIP.status = "could not download the script: " .. why:sub(1, 160)
			RIP.busy = false
			syncAll()
			return
		end
		local fn, cerr = loadstring(src)
		if not fn then
			RIP.status = "the downloaded script did not compile: " .. tostring(cerr):sub(1, 80)
			RIP.busy = false
			syncAll()
			return
		end
		_G.Theme = theme
		-- as in the pasted hub: the loaded script cannot write to the clipboard for its first 5 seconds
		local oldSet, oldTo
		local function block() return nil end
		if typeof(hookfunction) == "function" then
			if typeof(setclipboard) == "function" then local o, f = pcall(hookfunction, setclipboard, block) if o then oldSet = f end end
			if typeof(toclipboard) == "function" then local o, f = pcall(hookfunction, toclipboard, block) if o then oldTo = f end end
		end
		local runOk, runErr = true, nil
		task.spawn(function() runOk, runErr = pcall(fn) end)
		task.wait(5)
		if oldSet then pcall(hookfunction, setclipboard, oldSet) end
		if oldTo then pcall(hookfunction, toclipboard, oldTo) end
		RIP.status = runOk and ("RIP V2 started, theme " .. theme) or ("RIP V2 error: " .. tostring(runErr):sub(1, 80))
		RIP.busy = false
		syncAll()
	end)
end, 3)
note(ripCard, "", 4, function() return RIP.status end)
note(ripCard, "Loads RIP V2 from github.com/CasperFlyModz/discord.gg-rips with the theme above. That script is Luraph-obfuscated, so its contents cannot be read. It only runs when you press the button and is not saved in the config.", 5)
end)()

;(function() -- Mingle auto lock: own function scope, the main chunk is out of local registers
-- Facts from the recorded game: your character gets the attribute "Room" once the door closes behind you;
-- Rooms.<n>.Room has the attribute "InRoom" (player count); Mingle has "MingleNumber" (players needed);
-- Rooms.<n>.LockAttachment.Prompt is the lock button (T, hold 0.05 s, 1.98 studs); Rooms.<n>.Door.PromptAttachment.DoorPrompt
-- is disabled once the room is locked.
local MG = { tries = {}, busy = false, nextTry = 0, nextTick = 0 }
S.mgAuto = S.mgAuto == true
if S.mgUseGame == nil then S.mgUseGame = true end
S.mgTarget = math.clamp(tonumber(S.mgTarget) or 2, 1, 10)
if S.mgClose == nil then S.mgClose = true end
S.mgStatus = "off"
local MAX_TRIES, TRY_GAP = 3, 1.2

local function setStatus(t) if S.mgStatus ~= t then S.mgStatus = t; syncAll() end end
local function refs()
	local g = workspace:FindFirstChild("GAME")
	local m = g and g:FindFirstChild("Mingle")
	local map = m and m:FindFirstChild("Map")
	return m, map and map:FindFirstChild("Rooms")
end
local function roomObjs(rooms, id)
	local model = rooms and rooms:FindFirstChild(tostring(id))
	if not model then return end
	local part = model:FindFirstChild("Room")
	local la = model:FindFirstChild("LockAttachment")
	local lock = la and la:FindFirstChildOfClass("ProximityPrompt")
	local door = model:FindFirstChild("Door")
	local dp = door and door:FindFirstChild("DoorPrompt", true)
	return model, part, la, lock, dp
end

-- Moving helpers. The old code went to the door itself (which can be outside the room) and then set your position back once; if the
-- game moved you in between, or the first press was only slow to show, you could stay outside. Now: wait for a slow confirmation
-- first, stay inside the room's Hitbox while pressing, and check afterwards that you are really back (retry for 1.5 s).
local function inBox(hb, pos)
	local l = hb.CFrame:PointToObjectSpace(pos)
	local h = hb.Size / 2
	return math.abs(l.X) <= h.X and math.abs(l.Y) <= h.Y and math.abs(l.Z) <= h.Z
end
local function roomOf(inst)
	local m = inst
	while m and m.Parent and m.Parent.Name ~= "Rooms" do m = m.Parent end
	return m and m.Parent and m.Parent.Name == "Rooms" and m or nil
end
local function clampIntoBox(hb, pos)
	local l = hb.CFrame:PointToObjectSpace(pos)
	local h = hb.Size / 2
	l = Vector3.new(math.clamp(l.X, -h.X + 1, h.X - 1), math.clamp(l.Y, -h.Y, h.Y), math.clamp(l.Z, -h.Z + 1, h.Z - 1))
	return hb.CFrame:PointToWorldSpace(l)
end
local function waitFor(cond, t)
	local t0 = os.clock()
	while os.clock() - t0 < t do
		if cond() then return true end
		task.wait(0.05)
	end
	return cond()
end
local function goBack(root, back)
	local t0 = os.clock()
	repeat
		if not root.Parent then return false end
		root.CFrame = back
		root.AssemblyLinearVelocity = Vector3.zero
		task.wait(0.15)
		if root.Parent and (root.Position - back.Position).Magnitude < 2 then return true end
	until os.clock() - t0 > 1.5
	return root.Parent ~= nil and (root.Position - back.Position).Magnitude < 2
end

local function attemptLock(id, la, lock, dp)
	MG.busy = true
	MG.tries[id] = (MG.tries[id] or 0) + 1
	MG.nextTry = os.clock() + TRY_GAP
	task.spawn(function()
		local ok, err = pcall(fireproximityprompt, lock)
		waitFor(function() return dp.Enabled == false end, 1.2)
		if not ok then
			setStatus("could not fire the lock button: " .. tostring(err):sub(1, 60))
		elseif dp.Enabled == false then
			setStatus("room " .. id .. " locked")
		else
			-- the server did not take it from here: stand on the lock button for a moment, press it, go back
			local root = parts()
			if root and la.Parent then
				local back = root.CFrame
				root.CFrame = la.CFrame
				task.wait(0.2)
				pcall(fireproximityprompt, lock)
				waitFor(function() return dp.Enabled == false end, 1.2)
				goBack(root, back)
				if dp.Enabled == false then setStatus("room " .. id .. " locked (moved next to the lock)")
				else setStatus("lock attempt " .. MG.tries[id] .. " did not lock room " .. id) end
			end
		end
		MG.busy = false
	end)
end

-- Closing: the game only sets your "Room" attribute and the InRoom count AFTER the door closes (recorded 0.4 s late),
-- so before that the players inside are counted by position inside the room's invisible Hitbox part.
local function inHitbox(hb, root)
	local l = hb.CFrame:PointToObjectSpace(root.Position)
	local h = hb.Size / 2
	return math.abs(l.X) <= h.X and math.abs(l.Y) <= h.Y and math.abs(l.Z) <= h.Z
end
local function roomAtMe(rooms)
	local root = parts()
	if not root then return end
	for _, model in ipairs(rooms:GetChildren()) do
		local hb = model:IsA("Model") and model:FindFirstChild("Hitbox")
		if hb and inHitbox(hb, root) then return model end
	end
end
local function countInside(model)
	local hb = model:FindFirstChild("Hitbox")
	if not hb then return 0 end
	local n = 0
	for _, p in ipairs(game:GetService("Players"):GetPlayers()) do
		local c = p.Character
		local r = c and c:FindFirstChild("HumanoidRootPart")
		local h = c and c:FindFirstChildOfClass("Humanoid")
		if r and h and h.Health > 0 and inHitbox(hb, r) then n += 1 end
	end
	return n
end
local function attemptClose(key, lock, dp)
	MG.busy = true
	MG.tries[key] = (MG.tries[key] or 0) + 1
	MG.nextTry = os.clock() + TRY_GAP
	task.spawn(function()
		local ok, err = pcall(fireproximityprompt, dp)
		-- the lock button only turns on once the server has closed the door; give a slow server up to 1.8 s before moving you at all
		local closed = waitFor(function() return lock.Enabled end, 1.8)
		if not ok then
			setStatus("could not press the door: " .. tostring(err):sub(1, 60))
		elseif closed then
			setStatus("door closed")
		else
			local root = parts()
			local att = dp.Parent
			local model = roomOf(dp)
			local hb = model and model:FindFirstChild("Hitbox")
			if root and att and att:IsA("Attachment") then
				local back = root.CFrame
				-- go to the point of the room nearest to the door, so you never leave the room while the door shuts
				local pos = hb and clampIntoBox(hb, att.WorldPosition) or att.WorldPosition
				root.CFrame = CFrame.new(pos.X, hb and back.Position.Y or pos.Y, pos.Z) * (back - back.Position)
				root.AssemblyLinearVelocity = Vector3.zero
				task.wait(0.25)
				pcall(fireproximityprompt, dp)
				local ok2 = waitFor(function() return lock.Enabled end, 1.8)
				local returned = goBack(root, back)
				setStatus((ok2 and "door closed (moved next to the door)" or ("close attempt " .. MG.tries[key] .. " did not close the door")) .. (returned and "" or "; could not move you back"))
			end
		end
		MG.busy = false
	end)
end

local function tick()
	if not S.mgAuto then if S.mgStatus ~= "off" then setStatus("off") end return end
	if MG.busy then return end
	local m, rooms = refs()
	if not m then setStatus("Mingle is not loaded") return end
	local ch = lp.Character
	local id = ch and ch:GetAttribute("Room")
	-- the "Room" attribute can already be set while the door is still open, so the room is taken from it
	-- when present and from your position (Hitbox) otherwise; closing is handled in both cases
	local cmodel = (id ~= nil and rooms:FindFirstChild(tostring(id))) or roomAtMe(rooms)
	if S.mgClose and cmodel then
		local _, _, _, lock, dp = roomObjs(rooms, cmodel.Name)
		local target = S.mgUseGame and tonumber(m:GetAttribute("MingleNumber")) or S.mgTarget
		if lock and dp and target and target >= 1 and dp.Enabled and not lock.Enabled then
			local count = countInside(cmodel)
			local key = "c" .. cmodel.Name
			if count > target then setStatus("room " .. cmodel.Name .. " has " .. count .. " inside but needs " .. target) return end
			if count < target then setStatus("room " .. cmodel.Name .. ": " .. count .. " / " .. target .. " inside, door open") return end
			if (MG.tries[key] or 0) >= MAX_TRIES then setStatus("room " .. cmodel.Name .. ": stopped closing after " .. MAX_TRIES .. " tries") return end
			if os.clock() < MG.nextTry then return end
			setStatus("room " .. cmodel.Name .. ": " .. count .. " / " .. target .. ", closing the door")
			attemptClose(key, lock, dp)
			return
		end
	end
	if id == nil then table.clear(MG.tries); setStatus("waiting: you are not in a room") return end
	local model, part, la, lock, dp = roomObjs(rooms, id)
	if not (model and part and lock and dp) then setStatus("room " .. tostring(id) .. " objects not found") return end
	local target = S.mgUseGame and tonumber(m:GetAttribute("MingleNumber")) or S.mgTarget
	if not target or target < 1 then setStatus("waiting for the players needed number") return end
	local count = tonumber(part:GetAttribute("InRoom")) or 0
	if dp.Enabled == false then setStatus("room " .. id .. " is locked or closed for entry") return end
	if not lock.Enabled then setStatus("room " .. id .. ": door is open, waiting for it to close") return end
	if count > target then setStatus("room " .. id .. " has " .. count .. " but needs " .. target) return end
	if count < target then setStatus("room " .. id .. ": " .. count .. " / " .. target) return end
	if (MG.tries[id] or 0) >= MAX_TRIES then setStatus("room " .. id .. ": stopped after " .. MAX_TRIES .. " tries") return end
	if os.clock() < MG.nextTry then return end
	setStatus("room " .. id .. ": " .. count .. " / " .. target .. ", locking")
	attemptLock(id, la, lock, dp)
end
table.insert(conns, RunService.Heartbeat:Connect(function()
	local now = os.clock()
	if now < MG.nextTick then return end
	MG.nextTick = now + 0.1
	local ok, err = pcall(tick)
	if not ok then setStatus("error: " .. tostring(err):sub(1, 70)) end
end))

local mgCard = card(pGame, 9, false, 1)
heading(mgCard, "Mingle auto lock", 1)
toggle(mgCard, "Enabled", function() return S.mgAuto end, function(on) S.mgAuto = on == true; if not S.mgAuto then table.clear(MG.tries) end syncAll() end, 2)
toggle(mgCard, "Also close the door at the number", function() return S.mgClose end, function(on) S.mgClose = on == true; syncAll() end, 3)
toggle(mgCard, "Use the number the game asks for", function() return S.mgUseGame end, function(on) S.mgUseGame = on == true; syncAll() end, 4)
slider(mgCard, "Players needed (when the game number is off)", 1, 10, 1, function() return S.mgTarget end, function(v) S.mgTarget = math.clamp(math.floor(v + 0.5), 1, 10); syncAll() end, 5)
button(mgCard, "Lock my room now", function()
	local m, rooms = refs()
	local id = lp.Character and lp.Character:GetAttribute("Room")
	if not (m and id ~= nil) then setStatus("you are not in a room") return end
	local _, _, la, lock, dp = roomObjs(rooms, id)
	if not (lock and dp) then setStatus("room objects not found") return end
	if MG.busy then return end
	attemptLock(id, la, lock, dp)
end, 6)
note(mgCard, "", 7, function() return S.mgStatus end)
note(mgCard, "Inside your room, while the door is open, the players inside are counted and the door is closed when their number equals the number needed. Once the door is closed and the game count matches, the lock button is pressed for you. It does nothing if the room has too few or too many players, and it stops after 3 failed tries per round.", 8)
end)()

;(function() -- Sky Squid Game: auto grab pole (own function scope: the main chunk is out of local registers)
-- Measured in the game: each pole is workspace.GAME["Sky Squid Game"].Shapes.<shape>.Weapon (a MeshPart with attributes Pole and
-- WeaponName) with a child ProximityPrompt "Grab" (key E, hold 1 s, reach 2 to 4 studs, no line of sight needed). Triggering
-- it moves the pole into your character as "Weapon". Only the prompts that are Enabled can be grabbed; that changes during the game.
-- With HoldDuration set to 0 for the call, fireproximityprompt gave the pole in 0.05 s instead of 1 s.
if S.ssgReturn == nil then S.ssgReturn = true end
S.ssgAuto = S.ssgAuto == true
S.ssgGrabs = S.ssgGrabs or 0
S.ssgStatus = S.ssgStatus or "auto grab pole off"
local GRAB = {
	MaxTries = 6,          -- per pole prompt, then it is left alone until the game makes a new one
	RetryGap = 0.35,       -- seconds between attempts
	LandOffset = 1.2,      -- studs from the pole when teleporting next to it
	ReachMargin = 0.6,     -- teleport when farther than the prompt's reach minus this
	WaitForPole = 0.6,     -- seconds to wait for the pole to appear after a trigger
	ReturnDelay = 0.12,    -- pause before going back to where you were
}
local st = { busy = false, nextAt = 0, tries = {}, force = false }
-- Grab safe: wait for the round start. Recorded: the timer label PlayerGui.DontReset.Timer is hidden (and frozen) outside a round; when
-- the round begins it becomes visible showing "00:59" in the same instant GAMESETTINGS.SpawnWeapon is set and CanAttack turns true
-- (0.04 s later), then counts 00:58, 00:57 ... and is hidden again about 13 s later. The Square grab prompt was already enabled before
-- the timer appeared, which is why the grab has to wait for the timer. "Ready" = label visible and showing 59 s or less, then the
-- chosen extra delay (default 0).
if S.ssgSafe == nil then S.ssgSafe = true end
if S.ssgTp == nil then S.ssgTp = true end
S.ssgSafeDelay = math.clamp(tonumber(S.ssgSafeDelay) or 0, 0, 10)
local TM = { since = nil, armed = false, armedAt = 0, sg = nil }
local function timerLabel()
	local pg = lp:FindFirstChild("PlayerGui")
	local d = pg and pg:FindFirstChild("DontReset")
	return d and d:FindFirstChild("Timer")
end
local function safeReady()
	-- once the round has started, grabbing again (the pole goes back to its shape when its holder is knocked out) must not wait for
	-- a new 00:59; the guard re-arms when the Sky Squid Game folder is rebuilt or after 120 s
	local g = workspace:FindFirstChild("GAME")
	local sg = g and g:FindFirstChild("Sky Squid Game")
	if sg ~= TM.sg or os.clock() - TM.armedAt > 120 then TM.sg, TM.armed = sg, false end
	if TM.armed then return true end
	local lbl = timerLabel()
	if not lbl then TM.since = nil return false, "waiting: round timer not found" end
	local m, sec = lbl.Text:match("^%s*(%d+):(%d+)%s*$")
	local total = m and (tonumber(m) * 60 + tonumber(sec))
	if not (lbl.Visible and total and total <= 59) then
		TM.since = nil
		return false, "waiting for the round timer to show 00:59"
	end
	TM.since = TM.since or os.clock()
	local left = S.ssgSafeDelay - (os.clock() - TM.since)
	if left > 0 then return false, string.format("timer started, grabbing in %.1f s", left) end
	TM.armed, TM.armedAt = true, os.clock()
	return true
end
local function setStatus(t) if S.ssgStatus ~= t then S.ssgStatus = t; syncAll() end end
local function shapesFolder()
	local g = workspace:FindFirstChild("GAME")
	local sg = g and g:FindFirstChild("Sky Squid Game")
	return sg and sg:FindFirstChild("Shapes")
end
local function polePart(w)
	if w:IsA("BasePart") then return w end
	return w:FindFirstChildWhichIsA("BasePart", true)
end
local function waitPole(char, t)
	local t0 = os.clock()
	while os.clock() - t0 < t do
		if char:FindFirstChild("Weapon") then return os.clock() - t0 end
		task.wait()
	end
	return nil
end
local function trigger(prompt)
	local old = prompt.HoldDuration
	pcall(function() prompt.HoldDuration = 0 end)
	local ok = typeof(fireproximityprompt) == "function" and pcall(fireproximityprompt, prompt)
	pcall(function() prompt.HoldDuration = old end)
	return ok
end
local function attempt(char, root, cand)
	local prompt, part = cand.prompt, cand.part
	st.tries[prompt] = (st.tries[prompt] or 0) + 1
	local home, homePart, homeRel
	local limit = math.max(prompt.MaxActivationDistance - GRAB.ReachMargin, 0.8)
	if cand.static and S.ssgTp and (root.Position - part.Position).Magnitude > limit then
		home = root.CFrame
		local rpf = RaycastParams.new()
		rpf.FilterType = Enum.RaycastFilterType.Exclude
		rpf.FilterDescendantsInstances = { char }
		local hitF = workspace:Raycast(root.Position, Vector3.new(0, -8, 0), rpf)
		if hitF and hitF.Instance and not hitF.Instance:IsA("Terrain") then homePart, homeRel = hitF.Instance, hitF.Instance.CFrame:ToObjectSpace(home) end
		local away = Vector3.new(root.Position.X - part.Position.X, 0, root.Position.Z - part.Position.Z)
		away = away.Magnitude > 0.1 and away.Unit or Vector3.new(1, 0, 0)
		-- land on the ground next to the pole (a pole's own height can be at floor level, which put you inside the floor)
		local land = part.Position + away * math.min(GRAB.LandOffset, limit)
		local rpg = RaycastParams.new()
		rpg.FilterType = Enum.RaycastFilterType.Exclude
		rpg.FilterDescendantsInstances = { char, part.Parent }
		local ground = workspace:Raycast(land + Vector3.new(0, 6, 0), Vector3.new(0, -20, 0), rpg)
		local hum = char:FindFirstChildOfClass("Humanoid")
		if not (ground and hum) then home = nil; setStatus(cand.name .. " pole: no ground next to it, not moving you") return end
		root.CFrame = CFrame.new(land.X, ground.Position.Y + hum.HipHeight + root.Size.Y / 2, land.Z)
		root.AssemblyLinearVelocity = Vector3.zero
		root.AssemblyAngularVelocity = Vector3.zero
		task.wait(0.2) -- the server needs to receive the new position before the trigger arrives; 2 frames was too short
	end
	local t0 = os.clock()
	local got = S.ssgTap and trigger(prompt) and waitPole(char, GRAB.WaitForPole)
	if not got then
		-- not fired by the executor, or the server wanted the real hold: hold the prompt for its own duration
		pcall(function() prompt:InputHoldBegin() end)
		task.wait(prompt.HoldDuration + 0.1)
		pcall(function() prompt:InputHoldEnd() end)
		got = waitPole(char, GRAB.WaitForPole)
	end
	if got then
		table.clear(st.tries)
		S.ssgGrabs += 1
		setStatus(string.format("grabbed the %s pole in %.0f ms", cand.name, (os.clock() - t0) * 1000))
	else
		setStatus(string.format("%s pole: no pole after try %d", cand.name, st.tries[prompt]))
	end
	if home and S.ssgReturn and root.Parent and (got or st.tries[prompt] >= GRAB.MaxTries) then
		task.wait(GRAB.ReturnDelay)
		-- go back to the same spot on whatever you stood on: an elevator platform may have moved while you were away
		if homePart and homePart.Parent then root.CFrame = homePart.CFrame * homeRel else root.CFrame = home end
	end
end
local function tick()
	if st.busy then return end
	if not (S.ssgAuto or st.force) then return end
	if os.clock() < st.nextAt then return end
	local char = lp.Character
	local root = char and char:FindFirstChild("HumanoidRootPart")
	local hum = char and char:FindFirstChildOfClass("Humanoid")
	if not (root and hum) or hum.Health <= 0 then setStatus("waiting for your character") return end
	if char:FindFirstChild("Weapon") then st.force = false; table.clear(st.tries); setStatus("you are holding a pole") return end
	if root.Anchored or char:GetAttribute("Ragdoll") == true then st.ragAt = os.clock(); setStatus("waiting: you are frozen or knocked down") return end
	if st.ragAt and os.clock() - st.ragAt < 1.5 then setStatus("waiting: just got up") return end
	if S.ssgSafe and not st.force then
		local ready, why = safeReady()
		if not ready then setStatus(why) return end
	end
	local folder = shapesFolder()
	if not folder then st.force = false; setStatus("Sky Squid Game is not loaded") return end
	local best, bestD, farFloor
	if os.clock() - (st.listAt or 0) > 1 then
		st.listAt = os.clock()
		st.list = {}
		local sgf = folder.Parent
		for _, d in ipairs(sgf:GetDescendants()) do
			if d:IsA("ProximityPrompt") and d.Name == "Grab" and d.Parent and d.Parent:GetAttribute("Pole") then
				table.insert(st.list, d)
			end
		end
	end
	for _, prompt in ipairs(st.list or {}) do
		local w = prompt.Parent
		local part = w and w.Parent and polePart(w)
		if part and prompt.Parent and prompt.Enabled and (st.tries[prompt] or 0) < GRAB.MaxTries then
			-- a pole still in its shape sits anchored; one that has been dropped is loose or moving: then you must be in reach, no teleport
			local static = part.Anchored and part.AssemblyLinearVelocity.Magnitude < 0.5
			local d = (root.Position - part.Position).Magnitude
			local inReach = d <= prompt.MaxActivationDistance - 0.15
			if static and not S.ssgTp and not inReach then
				farFloor = farFloor or (w.Parent.Name .. " pole")
			elseif static or inReach then
				if not bestD or d < bestD then best, bestD = { prompt = prompt, part = part, name = (w.Parent and w.Parent.Name) or "pole", static = static }, d end
			else
				farFloor = farFloor or (w.Parent.Name .. " pole")
			end
		end
	end
	if not best then
		setStatus(farFloor and ("a " .. farFloor .. " is out of reach: walk up to it, you will not be moved") or (S.ssgAuto and "waiting for a pole to become available" or "no pole is available right now"))
		st.force = false
		return
	end
	st.force = false
	st.busy = true
	st.nextAt = os.clock() + GRAB.RetryGap
	task.spawn(function()
		local ok, err = pcall(attempt, char, root, best)
		if not ok then setStatus("error: " .. tostring(err):sub(1, 70)) end
		st.busy = false
	end)
end
table.insert(conns, RunService.Heartbeat:Connect(function()
	local ok, err = pcall(tick)
	if not ok then setStatus("error: " .. tostring(err):sub(1, 70)) end
end))
getgenv().__SsgGrabState = st
-- Tap to grab: the grab prompts are made instant (HoldDuration 0) on your side. Measured: the server took a grab with a 0 s hold
-- from fireproximityprompt, so a normal tap of E should work the same way. Prompts are re-checked ten times a second because the
-- game makes a new Grab prompt whenever a pole goes back to its shape.
if S.ssgTap == nil then S.ssgTap = true end
local orig = setmetatable({}, { __mode = "k" })
S.ssgTapCount = 0
local function tapPass(restore)
	local folder = shapesFolder()
	if not folder then return end
	for _, shape in ipairs(folder:GetChildren()) do
		local w = shape:FindFirstChild("Weapon")
		local p = w and w:FindFirstChild("Grab")
		if p and p:IsA("ProximityPrompt") then
			if restore then
				if orig[p] then pcall(function() p.HoldDuration = orig[p] end); orig[p] = nil end
			elseif p.HoldDuration ~= 0 then
				if orig[p] == nil then orig[p] = p.HoldDuration end
				pcall(function() p.HoldDuration = 0 end)
				S.ssgTapCount += 1
			end
		end
	end
end
local nextTap = 0
table.insert(conns, RunService.Heartbeat:Connect(function()
	if not S.ssgTap or os.clock() < nextTap then return end
	nextTap = os.clock() + 0.1
	pcall(tapPass, false)
end))
AP.ssgTapSet = function(on)
	S.ssgTap = on == true
	if not S.ssgTap then pcall(tapPass, true) end
	syncAll()
end
AP.ssgSet = function(on) S.ssgAuto = on == true; if not S.ssgAuto then table.clear(st.tries); setStatus("auto grab pole off") else setStatus("auto grab pole on") end syncAll() end

local ssgCard = card(pGame, 10, false, 1)
heading(ssgCard, "Sky Squid: auto grab pole", 1)
toggle(ssgCard, "Enabled", function() return S.ssgAuto end, function(on) AP.ssgSet(on) end, 2)
toggle(ssgCard, "Tap E to grab (no hold)", function() return S.ssgTap end, function(on) AP.ssgTapSet(on) end, 3)
toggle(ssgCard, "Grab safe: only after the timer has started", function() return S.ssgSafe end, function(on) S.ssgSafe = on == true; syncAll() end, 4)
slider(ssgCard, "Seconds to wait after the timer starts", 0, 10, 0.5, function() return S.ssgSafeDelay end, function(v) S.ssgSafeDelay = math.clamp(v, 0, 10); syncAll() end, 5)
toggle(ssgCard, "Move me to poles still in their shape", function() return S.ssgTp end, function(on) S.ssgTp = on == true; syncAll() end, 5.5)
toggle(ssgCard, "Return to my spot after grabbing", function() return S.ssgReturn end, function(on) S.ssgReturn = on == true; syncAll() end, 6)
button(ssgCard, "Grab a pole now", function() st.force = true; table.clear(st.tries) end, 7)
note(ssgCard, "", 8, function() return S.ssgStatus end)
note(ssgCard, "", 9, function() return "poles grabbed: " .. tostring(S.ssgGrabs) end)
note(ssgCard, "As soon as a pole's grab prompt is enabled, you are moved next to it if you are out of reach, the grab is sent without the 1 second hold, and you are moved back. It does nothing while you already hold a pole, and stops after 6 failed tries per pole. With grab safe on, auto grab waits until the round timer is counting and has run for the seconds set above; the Grab a pole now button ignores this.", 10)
-- Pole aura (extended pole hitbox, all directions). Measured: the game's own pole attack casts 6.5 studs forward and then sends
-- PushEvent:FireServer(player, lookVector, "Pole"); the server accepted that call at 6 and at 30 studs, and a 40 stud shot on one
-- other player did not hit (one shot only, not a confirmed limit). So this sends the same call for the nearest player inside the
-- range, in any direction, whenever you hold the pole, the attack window is open (GAMESETTINGS.CanAttack) and the pole is not cooling down.
if S.poleBox == nil then S.poleBox = true end
if S.pole360 == nil then S.pole360 = true end
S.poleWindow = S.poleWindow == true
S.poleFov = math.clamp(tonumber(S.poleFov) or 90, 20, 180)
S.poleAura = S.poleAura == true
S.poleRange = math.clamp(tonumber(S.poleRange) or 25, 7, 40)
S.poleStatus = "pole hitbox ready"
S.poleHits = 0
local PA = { nextFire = 0, nextTick = 0 }
local function poleStatus(t) if S.poleStatus ~= t then S.poleStatus = t; syncAll() end end
local function poleShoot(manual)
	local char = lp.Character
	local root = char and char:FindFirstChild("HumanoidRootPart")
	local hum = char and char:FindFirstChildOfClass("Humanoid")
	if not (root and hum) or hum.Health <= 0 then poleStatus("waiting for your character") return end
	local w = char:FindFirstChild("Weapon")
	if not (w and w:GetAttribute("Pole")) then poleStatus("waiting: you are not holding a pole") return end
	local RS = game:GetService("ReplicatedStorage")
	local gsv = RS:FindFirstChild("GAMESETTINGS")
	if S.poleWindow and not (gsv and gsv:GetAttribute("CanAttack") == true) then poleStatus("waiting: the attack window is closed") return end
	if char:GetAttribute("Ragdoll") == true then poleStatus("waiting: you are knocked down") return end
	if w:GetAttribute("CoolDown") or os.clock() < PA.nextFire then poleStatus("pole cooling down") return end
	local best, bestD
	for _, p in ipairs(game:GetService("Players"):GetPlayers()) do
		if p ~= lp and not S.excluded[p.UserId] then
			local c = p.Character
			local r = c and c:FindFirstChild("HumanoidRootPart")
			local h = c and c:FindFirstChildOfClass("Humanoid")
			if r and h and h.Health > 0 and c:GetAttribute("Ragdoll") ~= true then
				local d = (r.Position - root.Position).Magnitude
				local inArc = true
				if not S.pole360 then
					local fl = Vector3.new(root.CFrame.LookVector.X, 0, root.CFrame.LookVector.Z)
					local to = Vector3.new(r.Position.X - root.Position.X, 0, r.Position.Z - root.Position.Z)
					if fl.Magnitude > 0.01 and to.Magnitude > 0.01 then
						inArc = math.deg(math.acos(math.clamp(fl.Unit:Dot(to.Unit), -1, 1))) <= S.poleFov / 2
					end
				end
				if inArc and d <= S.poleRange and (not bestD or d < bestD) then best, bestD = { p = p, r = r }, d end
			end
		end
	end
	if not best then poleStatus(string.format("pole: nobody within %d studs", S.poleRange)) return end
	local v = best.r.Position - root.Position
	v = Vector3.new(v.X, 0, v.Z)
	if v.Magnitude < 0.01 then v = root.CFrame.LookVector end
	local cfg = w:FindFirstChild("Configuration")
	local cd = cfg and tonumber(cfg:GetAttribute("Cooldown")) or 2
	PA.nextFire = os.clock() + math.max(cd, 2.5) + 0.1
	local poleEv = RS:WaitForChild("PushEvent")
	task.spawn(function()
		bypassFire(best.r, function() poleEv:FireServer(best.p, v.Unit, "Pole") end)
	end)
	S.poleHits += 1
	poleStatus(string.format("%s: fired at %s, %.1f studs", manual and "pole hitbox" or "auto hit", best.p.Name, bestD))
end
local function poleTick()
	if not S.poleAura then return end
	poleShoot(false)
end
table.insert(conns, RunService.Heartbeat:Connect(function()
	if os.clock() < PA.nextTick then return end
	PA.nextTick = os.clock() + 0.1
	local ok, err = pcall(poleTick)
	if not ok then poleStatus("error: " .. tostring(err):sub(1, 70)) end
end))
-- Extended hitbox: the game attacks on a left click (MouseButton1) or ButtonR2 while the pole is in hand. On that input, the call is
-- sent for the nearest player inside the range in any direction, ahead of the game's own 6.5 stud cast (the server ignores the second
-- call during the cooldown). Clicks that land on this menu are ignored.
local UIS = game:GetService("UserInputService")
local GuiService = game:GetService("GuiService")
local function overMenu()
	local gui = getgenv().__MilkSquid and getgenv().__MilkSquid.gui
	if not (gui and gui.Enabled) then return false end
	local m = UIS:GetMouseLocation()
	local y = gui.IgnoreGuiInset and m.Y or m.Y - GuiService:GetGuiInset().Y
	local ok, objs = pcall(function() return gui:GetGuiObjectsAtPosition(m.X, y) end)
	if not (ok and objs) then return false end
	for _, o in ipairs(objs) do if o.Visible and o.BackgroundTransparency < 1 then return true end end
	return false
end
table.insert(conns, UIS.InputBegan:Connect(function(input)
	if not S.poleBox then return end
	if input.UserInputType ~= Enum.UserInputType.MouseButton1 and input.KeyCode ~= Enum.KeyCode.ButtonR2 then return end
	if overMenu() then return end
	local ok, err = pcall(poleShoot, true)
	if not ok then poleStatus("error: " .. tostring(err):sub(1, 70)) end
end))
AP.poleSet = function(on) S.poleAura = on == true; if not S.poleAura then poleStatus("auto hit off") end syncAll() end
heading(ssgCard, "Pole hitbox and auto hit", 11)
toggle(ssgCard, "Extended hitbox: your click reaches the range, all directions", function() return S.poleBox end, function(on) S.poleBox = on == true; syncAll() end, 12)
toggle(ssgCard, "Auto hit: fires without clicking", function() return S.poleAura end, function(on) AP.poleSet(on) end, 13)
toggle(ssgCard, "Only inside the attack window (stricter)", function() return S.poleWindow end, function(on) S.poleWindow = on == true; syncAll() end, 13.4)
toggle(ssgCard, "All directions (360 degrees)", function() return S.pole360 end, function(on) S.pole360 = on == true; syncAll() end, 13.5)
slider(ssgCard, "Front arc when 360 is off (degrees)", 20, 180, 5, function() return S.poleFov end, function(v) S.poleFov = math.clamp(math.floor(v / 5 + 0.5) * 5, 20, 180); syncAll() end, 13.6)
slider(ssgCard, "Pole range (studs)", 7, 40, 1, function() return S.poleRange end, function(v) S.poleRange = math.clamp(math.floor(v + 0.5), 7, 40); syncAll() end, 14)
note(ssgCard, "", 15, function() return S.poleStatus end)
note(ssgCard, "", 16, function() return "pole shots sent: " .. tostring(S.poleHits) end)
note(ssgCard, "Extended hitbox: when you click to attack with the pole, the nearest player inside the range gets hit in any direction, not only the 6.5 studs in front of you. Auto hit does the same without a click and can be turned off on its own. With 360 off, only players inside the front arc (the way your character faces) are hit. Both need the pole in hand and the attack window open. Tested at 6 and 30 studs; the server's limit is not found yet. Players on your exclusion list are skipped.", 17)
end)()

;(function() -- Marbles auto-winner: ReplicatedStorage.WagerEvent:FireServer(n) is the only remote.
-- Pair folder lives at workspace.Marbles.<folder> with attributes Player1 and Player2.
-- Server pushes state on the LocalPlayer: MyTurn (bool), Wagering (bool), Marbles (count), Won (bool).
-- Wagering==true  -> you are the HIDER: pick how many marbles to hide. Fires n once.
-- Wagering==false -> you are the GUESSER: fire a number whose parity matches the hider's hidden count.
-- Leak scan reads every attribute on the pair folder and the opponent player for "wager" / "hidden"
-- / "amount" / "pick" keys. When one is numeric the parity is known and the guess becomes deterministic.
-- Without a leak the fallback is parity 1 (ODD), and the hider stake is clamped to a safe floor.
S.mbAuto = S.mbAuto == true
S.mbStake = math.clamp(tonumber(S.mbStake) or 1, 1, 10)
S.mbFallback = S.mbFallback or "odd"
S.mbStatus = "marbles auto-winner off"
S.mbWins = S.mbWins or 0
S.mbFolder = nil
local MB = { lastFire = 0, folder = nil, opp = nil, conns = {}, leakHits = 0 }
local function mbSetStatus(t) if S.mbStatus ~= t then S.mbStatus = t; syncAll() end end
local function mbMyMarbles() return tonumber(lp:GetAttribute("Marbles")) or 0 end
local function mbFire(n)
	local we = ReplicatedStorage:FindFirstChild("WagerEvent")
	if not we then mbSetStatus("marbles: WagerEvent missing") return false end
	if os.clock() - MB.lastFire < 0.4 then return false end
	MB.lastFire = os.clock()
	pcall(fireServer, we, n)
	S.mbStatus = string.format("fired WagerEvent(%d)", n)
	syncAll()
	return true
end
local function mbReadLeak()
	if MB.opp then
		local n = tonumber(MB.opp:GetAttribute("MyNumber"))
		if n and n > 0 then return n, "opp.MyNumber" end
	end
	if MB.folder then
		for k, v in pairs(MB.folder:GetAttributes()) do
			if type(v) == "number" and k:lower() ~= "player1" and k:lower() ~= "player2" then
				return v, "folder."..k
			end
		end
	end
	return nil
end
local function mbPickHider()
	local n = mbMyMarbles()
	if n <= 1 then return 1 end
	return math.min(math.max(S.mbStake, 1), n - 1)
end
local function mbPickGuess()
	local leak, src = mbReadLeak()
	local n = mbMyMarbles()
	if n <= 0 then return 1 end
	if leak then
		MB.leakHits += 1
		mbSetStatus(string.format("LEAK %s=%d (match parity)", src, leak))
		if leak % 2 == 0 then return math.min(2, n) end
		return 1
	end
	if S.mbFallback == "even" then return math.min(2, n) end
	return 1
end
local function mbClassify()
	local pg = lp:FindFirstChild("PlayerGui")
	local gui = pg and pg:FindFirstChild("Gui")
	local marb = gui and gui:FindFirstChild("Marbles")
	local tl = marb and marb:FindFirstChild("TextLabel")
	local txt = tl and tl.Text or ""
	if #txt < 5 then return nil end
	local head = txt:sub(1, 5)
	if head:sub(1,4) == "Wait" then return nil end
	if head:sub(1,3) == "How" then return "hider" end
	if head:sub(1,5) == "Wager" then return "guesser" end
	return nil
end
local function mbAct()
	if not S.mbAuto then return end
	if lp:GetAttribute("MyTurn") ~= true then return end
	if lp:GetAttribute("Won") == true then return end
	if os.clock() - (MB.lastFire or 0) < 1.0 then return end
	local role = mbClassify()
	if not role then return end
	if role == "hider" then
		local n = mbPickHider()
		mbSetStatus(string.format("hider: wager %d of %d", n, mbMyMarbles()))
		mbFire(n)
	else
		local g = mbPickGuess()
		mbSetStatus(string.format("guesser: fire %d of %d", g, mbMyMarbles()))
		mbFire(g)
	end
end
local function mbBindFolder(folder)
	if MB.folder == folder then return end
	MB.folder = folder
	S.mbFolder = folder:GetFullName()
	local p1 = folder:GetAttribute("Player1")
	local p2 = folder:GetAttribute("Player2")
	local oppName = (p1 == lp.Name) and p2 or p1
	MB.opp = oppName and Players:FindFirstChild(oppName) or nil
	mbSetStatus(string.format("marbles pair: me=%s opp=%s", lp.Name, tostring(oppName)))
	table.insert(MB.conns, folder.AttributeChanged:Connect(function(name)
		if S.mbAuto then mbAct() end
	end))
	if MB.opp then
		table.insert(MB.conns, MB.opp.AttributeChanged:Connect(function(name)
			if S.mbAuto and lp:GetAttribute("MyTurn") == true and lp:GetAttribute("Wagering") ~= true then mbAct() end
		end))
	end
	task.defer(mbAct)
end
local function mbScan()
	local m = workspace:FindFirstChild("Marbles")
	if not m then return end
	for _, c in ipairs(m:GetChildren()) do
		if c:GetAttribute("Player1") == lp.Name or c:GetAttribute("Player2") == lp.Name then mbBindFolder(c) end
	end
end
local function mbClear()
	for _, c in ipairs(MB.conns) do pcall(function() c:Disconnect() end) end
	table.clear(MB.conns)
	MB.folder, MB.opp = nil, nil
	S.mbFolder = nil
end
table.insert(conns, workspace.ChildAdded:Connect(function(c)
	if c.Name == "Marbles" then
		mbScan()
		table.insert(MB.conns, c.ChildAdded:Connect(mbScan))
		table.insert(MB.conns, c.ChildRemoved:Connect(function()
			if MB.folder and not MB.folder.Parent then mbClear() end
		end))
	end
end))
local existingM = workspace:FindFirstChild("Marbles")
if existingM then
	mbScan()
	table.insert(MB.conns, existingM.ChildAdded:Connect(mbScan))
end
table.insert(conns, lp:GetAttributeChangedSignal("MyTurn"):Connect(function() if S.mbAuto then mbAct() end end))
table.insert(conns, lp:GetAttributeChangedSignal("Wagering"):Connect(function() if S.mbAuto then mbAct() end end))
local function mbHookTextLabel()
	local pg = lp:FindFirstChild("PlayerGui"); if not pg then return end
	local gui = pg:FindFirstChild("Gui"); if not gui then return end
	local marb = gui:FindFirstChild("Marbles"); if not marb then return end
	local tl = marb:FindFirstChild("TextLabel"); if not tl then return end
	if MB.tlHook then return end
	MB.tlHook = tl:GetPropertyChangedSignal("Text"):Connect(function() if S.mbAuto then mbAct() end end)
	table.insert(MB.conns, MB.tlHook)
end
mbHookTextLabel()
task.spawn(function()
	while true do task.wait(2); if not MB.tlHook then mbHookTextLabel() end end
end)
table.insert(conns, lp:GetAttributeChangedSignal("Won"):Connect(function()
	if lp:GetAttribute("Won") == true then S.mbWins = S.mbWins + 1; syncAll() end
end))
MB.hbAcc = 0
table.insert(conns, RunService.Heartbeat:Connect(function(dt)
	if not S.mbAuto then return end
	MB.hbAcc = MB.hbAcc + dt
	if MB.hbAcc < 0.35 then return end
	MB.hbAcc = 0
	if lp:GetAttribute("MyTurn") ~= true then return end
	if lp:GetAttribute("Won") == true then return end
	if os.clock() - (MB.lastFire or 0) < 1.2 then return end
	mbAct()
end))
AP.mbSet = function(on)
	S.mbAuto = on == true
	S.mbStatus = on and "marbles auto-winner on, waiting for your turn" or "marbles auto-winner off"
	syncAll()
	if on then task.defer(mbAct) end
end

S.prResist = false
S.prStatus = "push resist off"
local PR = { conn = nil }
local function prSafeToAnchor(hum)
	local st = hum:GetState()
	if st == Enum.HumanoidStateType.Freefall or st == Enum.HumanoidStateType.Jumping or st == Enum.HumanoidStateType.FallingDown or st == Enum.HumanoidStateType.Flying or st == Enum.HumanoidStateType.Swimming or st == Enum.HumanoidStateType.Climbing or st == Enum.HumanoidStateType.Dead then return false end
	if hum.Sit then return false end
	if hum.FloorMaterial == Enum.Material.Air then return false end
	return true
end
local function prTick()
	local char = lp.Character; if not char then return end
	local hum = char:FindFirstChildOfClass("Humanoid")
	local hrp = char:FindFirstChild("HumanoidRootPart")
	if not hum or not hrp then return end
	local idle = hum.MoveDirection.Magnitude < 0.01 and not hum.Jump and prSafeToAnchor(hum)
	if idle then
		if not hrp.Anchored then hrp.Anchored = true end
	else
		if hrp.Anchored then hrp.Anchored = false end
	end
end
AP.prSet = function(on)
	S.prResist = on == true
	if PR.conn then pcall(function() PR.conn:Disconnect() end); PR.conn = nil end
	if S.prResist then
		PR.conn = RunService.Heartbeat:Connect(prTick)
		S.prStatus = "push resist on (anchor when idle on ground)"
	else
		local char = lp.Character; local hrp = char and char:FindFirstChild("HumanoidRootPart")
		if hrp and hrp.Anchored then hrp.Anchored = false end
		S.prStatus = "push resist off"
	end
	syncAll()
end
local prCard = card(pMovement, 20, false, 2)
heading(prCard, "Push resist", 1)
toggle(prCard, "Enabled", function() return S.prResist end, function(on) AP.prSet(on) end, 2)
note(prCard, "", 3, function() return S.prStatus end)
note(prCard, "Zeroes your horizontal velocity every physics step when you aren't giving any move input. Other players shoving into your back no longer walk you forward. Your own movement still works because the clamp only runs when MoveDirection is zero.", 4)

local mbCard = card(pGame, 11, false, 2)
heading(mbCard, "Marbles auto-winner", 1)
toggle(mbCard, "Enabled", function() return S.mbAuto end, function(on) AP.mbSet(on) end, 2)
slider(mbCard, "Hider stake (safe floor)", 1, 10, 1, function() return S.mbStake end, function(v) S.mbStake = math.clamp(math.floor(v + 0.5), 1, 10); syncAll() end, 3)
note(mbCard, "", 4, function() return S.mbStatus end)
note(mbCard, "", 5, function() return string.format("wins: %d | leak hits: %d | pair: %s", S.mbWins, MB.leakHits, S.mbFolder or "none") end)
note(mbCard, "Fires ReplicatedStorage.WagerEvent on your turn. As HIDER it wagers the stake amount (clamped to marbles-1). As GUESSER it scans the pair folder and the opponent for any client-visible attribute carrying the hider's number. When found the guess matches parity, deterministic win. When nothing leaks it falls back to parity 1 (ODD), 50/50. Marbles rules: match parity = win the wager from opponent, mismatch = lose it to them.", 6)
end)()

local pKeys = page("Keys")
navItem("Keys", "⌨", 7)
local keysCard = card(pKeys, 1)
heading(keysCard, "Keybinds", 1)
;(function() -- own function scope: the main chunk is out of local registers
local HttpService = game:GetService("HttpService")
local CFG_FILE = "Squid_Reach\\config.json"
local CFG_BACKUP = "project cheats\\config.json" -- second copy next to the script: the first folder has disappeared between sessions before
local BINDS = {
	{ id = "speed", name = "Speed boost", key = "V", run = function() setSpeed(not S.speed) end },
	{ id = "reach", name = "Extended reach (knife)", key = "R", run = function() setReach(not S.reach) end },
	{ id = "aura", name = "Kill aura", key = "K", run = function() setAura(not S.aura) end },
	{ id = "push", name = "Extended push", key = "G", run = function() setPush(not S.push) end },
	{ id = "antipush", name = "Anti push", run = function() AP.set(not S.antiPush) end },
	{ id = "pushresist", name = "Push resist (velocity clamp)", run = function() AP.prSet(not S.prResist) end },
	{ id = "antisafe", name = "Anti push safe", run = function() AP.safeSet(not S.antiSafe) end },
	{ id = "ssggrab", name = "Auto grab pole (Sky Squid)", run = function() AP.ssgSet(not S.ssgAuto) end },
	{ id = "poleaura", name = "Pole auto hit", run = function() AP.poleSet(not S.poleAura) end },
	{ id = "noclip", name = "Noclip", key = "N", run = function() setNoclip(not S.noclip) end },
	{ id = "glass", name = "Glass ESP", run = function() setGlassESP(not glassOn) end },
	{ id = "dalgona", name = "Auto Dalgona", run = function() setDalgonaAuto(not DALGONA.auto) end },
	{ id = "rope", name = "Auto jump rope", run = function() setRopeAuto(not JUMPROPE.auto) end },
	{ id = "safespot", name = "Safe spot on / off", run = function() S.safeOn = not S.safeOn; syncAll() end },
	{ id = "safesave", name = "Save safe spot here", run = function() if AP.safeSave then AP.safeSave() end end },
	{ id = "mingle", name = "Mingle auto lock on / off", run = function() S.mgAuto = not S.mgAuto; syncAll() end },
	{ id = "marbles", name = "Marbles auto-winner", run = function() AP.mbSet(not S.mbAuto) end },
	{ id = "invisible", name = "Invisible (ghost)", run = function() AP.inv.set(not AP.inv.on) end },
	{ id = "gonggi", name = "Auto Gonggi", run = function() AP.ggSet(not S.gongAuto) end },
	{ id = "panic", name = "Panic (everything off)", key = "P", run = function() panic() end },
	{ id = "menu", name = "Show / hide menu", key = "Delete", menu = true },
}
local DEFAULT_KEYS = { speed = "V", reach = "R", aura = "K", push = "G", noclip = "N", fly = "B", panic = "P", menu = "Delete" }
AP.binds = BINDS
AP.keyMap = {}
local rowButtons = {}
local function rebuildMap()
	table.clear(AP.keyMap)
	for _, b in ipairs(BINDS) do
		if b.key and b.run then
			local kc = Enum.KeyCode[b.key]
			if kc then AP.keyMap[kc] = b.run end
		end
		if b.menu then CONFIG.MenuKey = b.key and Enum.KeyCode[b.key] or Enum.KeyCode.Delete end
	end
end
local function refreshRows()
	for _, b in ipairs(BINDS) do
		local btn = rowButtons[b.id]
		if btn and AP.capturing ~= b then btn.Text = b.key or "none" end
	end
end
local function setBind(b, keyName)
	if keyName then
		for _, o in ipairs(BINDS) do if o ~= b and o.key == keyName then o.key = nil end end
	end
	b.key = keyName
	rebuildMap(); refreshRows()
end
local function capture(b)
	if AP.capturing then return end
	AP.capturing = b
	rowButtons[b.id].Text = "press a key..."
	local c
	c = UIS.InputBegan:Connect(function(input)
		if input.UserInputType ~= Enum.UserInputType.Keyboard then return end
		if UIS:GetFocusedTextBox() then return end
		c:Disconnect()
		local kc = input.KeyCode
		if kc == Enum.KeyCode.Escape then
			-- cancelled
		elseif kc == Enum.KeyCode.Backspace then
			setBind(b, nil)
		elseif kc ~= Enum.KeyCode.Unknown then
			setBind(b, kc.Name)
		end
		task.defer(function() AP.capturing = nil; refreshRows() end)
	end)
	table.insert(conns, c)
end
for i, b in ipairs(BINDS) do
	local row = new("Frame", { Size = UDim2.new(1, 0, 0, 30), BackgroundTransparency = 1, LayoutOrder = 10 + i }, keysCard)
	new("TextLabel", { Size = UDim2.new(1, -110, 1, 0), BackgroundTransparency = 1, Text = b.name, TextColor3 = T.text, Font = Enum.Font.GothamMedium, TextSize = 13, TextXAlignment = Enum.TextXAlignment.Left }, row)
	local btn = new("TextButton", { AnchorPoint = Vector2.new(1, 0.5), Position = UDim2.new(1, 0, 0.5, 0), Size = UDim2.fromOffset(100, 24), BackgroundColor3 = Color3.fromRGB(14, 14, 20), Text = b.key or "none", TextColor3 = b.key and T.text or T.sub, Font = Enum.Font.GothamBold, TextSize = 12, AutoButtonColor = false }, row)
	corner(btn, 7)
	local capStroke = new("UIStroke", { Color = Color3.new(1, 1, 1), Transparency = 0.86, Thickness = 1, ApplyStrokeMode = Enum.ApplyStrokeMode.Border }, btn)
	btn.MouseEnter:Connect(function() capStroke.Color = T.accent; capStroke.Transparency = 0.4 end)
	btn.MouseLeave:Connect(function() if AP.capturing ~= b then capStroke.Color = Color3.new(1, 1, 1); capStroke.Transparency = 0.86 end end)
	btn:GetPropertyChangedSignal("Text"):Connect(function()
		local waiting = btn.Text == "press a key..."
		btn.TextColor3 = waiting and T.accent or (b.key and T.text or T.sub)
		capStroke.Color = waiting and T.accent or Color3.new(1, 1, 1)
		capStroke.Transparency = waiting and 0.1 or 0.86
	end)
	btn.MouseButton1Click:Connect(function() capture(b) end)
	rowButtons[b.id] = btn
end
rebuildMap()
note(keysCard, "Click a key box, then press the key you want. Backspace clears it, Escape cancels. A key can only belong to one feature. Fixed keys: [ and ] change the speed boost amount.", 40)

-- config: every setting, the binds and the exclusion list, saved to Squid_Reach\config.json and loaded at start ------------
local NUM = { "boost", "reachLen", "reachWidth", "maxTargets", "auraRange", "auraTargets", "pushLen", "pushWidth", "pushTargets", "flySpeed", "gongPace", "safeHp", "safeX", "safeY", "safeZ", "mgTarget", "antiSafeSpeed", "ssgSafeDelay", "poleRange", "poleFov", "bypassHold", "bypassOffset" }
local BOOL = { "multi", "around", "pushAround", "pushMulti", "pushAway", "cfgEnable", "safeHas", "mgUseGame", "mgClose", "ssgReturn", "ssgTap", "ssgSafe", "ssgTp", "poleAura", "poleBox", "pole360", "poleWindow", "bypass" }
if S.cfgEnable == nil then S.cfgEnable = true end
local TOGGLES = {
	{ "speed", function() return S.speed end, function(v) setSpeed(v) end },
	{ "reach", function() return S.reach end, function(v) setReach(v) end },
	{ "aura", function() return S.aura end, function(v) setAura(v) end },
	{ "push", function() return S.push end, function(v) setPush(v) end },
	{ "antiPush", function() return S.antiPush end, function(v) AP.set(v) end },
	{ "antiSafe", function() return S.antiSafe end, function(v) AP.safeSet(v) end },
	{ "ssgAuto", function() return S.ssgAuto end, function(v) AP.ssgSet(v) end },
	{ "ssgTap", function() return S.ssgTap end, function(v) AP.ssgTapSet(v) end },
	{ "ssgSafe", function() return S.ssgSafe end, function(v) S.ssgSafe = v == true end },
	{ "ssgTp", function() return S.ssgTp end, function(v) S.ssgTp = v == true end },
	{ "poleAura", function() return S.poleAura end, function(v) AP.poleSet(v) end },
	{ "poleBox", function() return S.poleBox end, function(v) S.poleBox = v == true end },
	{ "pole360", function() return S.pole360 end, function(v) S.pole360 = v == true end },
	{ "poleWindow", function() return S.poleWindow end, function(v) S.poleWindow = v == true end },
	{ "noclip", function() return S.noclip end, function(v) setNoclip(v) end },
	{ "glass", function() return glassOn end, function(v) setGlassESP(v) end },
	{ "dalgona", function() return DALGONA.auto end, function(v) setDalgonaAuto(v) end },
	{ "rope", function() return JUMPROPE.auto end, function(v) setRopeAuto(v) end },
	{ "gonggi", function() return S.gongAuto end, function(v) AP.ggSet(v) end },
	{ "safe", function() return S.safeOn end, function(v) S.safeOn = v == true; syncAll() end },
	{ "mingle", function() return S.mgAuto end, function(v) S.mgAuto = v == true; syncAll() end },
	{ "bypass", function() return S.bypass end, function(v) setBypass(v) end },
}
local lastJson, cfgStatus = nil, "no config file yet, it is created on the first change"
local function collect()
	local d = { version = 1, values = {}, toggles = {}, binds = {}, excluded = {} }
	for _, k in ipairs(NUM) do d.values[k] = S[k] end
	for _, k in ipairs(BOOL) do d.values[k] = S[k] == true end
	d.values.ropeDelay = JUMPROPE.delayMs
	for _, t in ipairs(TOGGLES) do d.toggles[t[1]] = t[2]() == true end
	for _, b in ipairs(BINDS) do d.binds[b.id] = b.key or false end
	for id in pairs(S.excluded) do table.insert(d.excluded, id) end
	table.sort(d.excluded)
	return d
end
local function saveNow(force)
	local ok, js = pcall(function() return HttpService:JSONEncode(collect()) end)
	if not ok then cfgStatus = "save failed: " .. tostring(js) return false end
	if not force and js == lastJson then return true end
	local w, err = pcall(writefile, CFG_FILE, js)
	local w2 = pcall(writefile, CFG_BACKUP, js)
	if not w and not w2 then cfgStatus = "save failed: " .. tostring(err) return false end
	lastJson = js
	cfgStatus = "saved " .. os.date("%H:%M:%S")
	return true
end
local function applyConfig(d, applyToggles)
	if type(d) ~= "table" then return false end
	local v = type(d.values) == "table" and d.values or {}
	for _, k in ipairs(NUM) do if type(v[k]) == "number" then S[k] = v[k] end end
	for _, k in ipairs(BOOL) do if type(v[k]) == "boolean" then S[k] = v[k] end end
	if type(v.ropeDelay) == "number" then JUMPROPE.delayMs = math.clamp(math.floor(v.ropeDelay), 0, 500) end
	if type(d.excluded) == "table" then
		table.clear(S.excluded)
		for _, id in ipairs(d.excluded) do if type(id) == "number" then S.excluded[id] = true end end
	end
	if type(d.binds) == "table" then
		for _, b in ipairs(BINDS) do
			local val = d.binds[b.id]
			if val == false then b.key = nil elseif type(val) == "string" and Enum.KeyCode[val] then b.key = val end
		end
		rebuildMap(); refreshRows()
	end
	if S.safeHas then S.safeStatus = string.format("safe spot saved at (%.0f, %.0f, %.0f)", S.safeX, S.safeY, S.safeZ) end
	syncAll()
	if applyToggles and S.cfgEnable and type(d.toggles) == "table" then
		for _, t in ipairs(TOGGLES) do
			if d.toggles[t[1]] == true and t[2]() ~= true then
				local ok, err = pcall(t[3], true)
				if not ok then cfgStatus = "could not restore " .. t[1] .. ": " .. tostring(err) end
			end
		end
		syncAll()
	end
	return true
end
local function readCfg()
	local okR, raw = pcall(function()
		if isfile(CFG_FILE) then return readfile(CFG_FILE) end
		if isfile(CFG_BACKUP) then return readfile(CFG_BACKUP) end
	end)
	if not okR or not raw then return nil, "no config file" end
	local okD, d = pcall(function() return HttpService:JSONDecode(raw) end)
	if not okD then return nil, "config file is damaged, it will be replaced on the next save" end
	return d
end
AP.cfgSave = function() saveNow(true); syncAll() end
AP.cfgLoad = function()
	local d, why = readCfg()
	if d then applyConfig(d, true); cfgStatus = "loaded " .. os.date("%H:%M:%S") else cfgStatus = why end
	syncAll()
end
AP.cfgReset = function()
	for _, b in ipairs(BINDS) do b.key = DEFAULT_KEYS[b.id] end
	rebuildMap(); refreshRows(); saveNow(true); syncAll()
end
AP.cfgCollect = collect

local cfgCard = card(pKeys, 2)
heading(cfgCard, "Config (auto saved, auto loaded)", 1)
note(cfgCard, "", 2, function() return cfgStatus end)
toggle(cfgCard, "Turn saved features back on at load", function() return S.cfgEnable end, function(on) S.cfgEnable = on == true; syncAll() end, 3)
button(cfgCard, "Save now", AP.cfgSave, 4)
button(cfgCard, "Load saved config", AP.cfgLoad, 5)
button(cfgCard, "Reset binds to default", AP.cfgReset, 6)
note(cfgCard, "Every change is written to Squid_Reach\\config.json within 2 seconds: all sliders and switches, which features were on, the exclusion list and every key bind. The same file is read when the script starts.", 7)

-- load at start: values and binds at once, the on/off switches after the rest of the script is running
local first = readCfg()
if first then applyConfig(first, false); cfgStatus = "loaded saved config" end
local alive = true
table.insert(conns, { Disconnect = function() alive = false end })
task.spawn(function()
	task.wait(4)
	if not alive then return end
	if first then
		applyConfig(first, true)
		cfgStatus = "loaded saved config, features restored"
	end
	saveNow(true)
	while alive do
		task.wait(2)
		if alive then pcall(saveNow, false) end
	end
end)
end)()

local panicCard = card(pPlayers, 2)
button(panicCard, "PANIC - turn everything off", panic, 1, true)

showPage("Movement")

----------------------------------------------------------------- binds
local function onKey(input, gpe)
	local k = input.KeyCode
	if AP.capturing then return end
	-- menu key works even if the game "processed" the key, but never while typing in a text box
	if k == CONFIG.MenuKey and not UIS:GetFocusedTextBox() then
		main.Visible = not main.Visible
		return
	end
	if gpe then return end
	local act = AP.keyMap and AP.keyMap[k]
	if act then act()
	elseif k == Enum.KeyCode.RightBracket then setBoost(S.boost + 1)
	elseif k == Enum.KeyCode.LeftBracket then setBoost(S.boost - 1)
	end
end
table.insert(conns, UIS.InputBegan:Connect(onKey))
table.insert(conns, lp.CharacterAdded:Connect(function() S.speed = false; auraNext = 0; syncAll() end))


do
	local ok, hui = pcall(function() return gethui and gethui() end)
	if not pcall(function() gui.Parent = (ok and hui) or lp:WaitForChild("PlayerGui") end) then
		gui.Parent = lp:WaitForChild("PlayerGui")
	end
end

S.hooked = installHook()
if S.hooked then installExclusionLayer() end
installPushLayer()
startPushActor()
if not S.hooked then S.last = "reach unavailable: executor can't hook" end
S.onUpdate = syncAll
env.__MilkSquidReach = S
syncAll()

local function destroy()
	pcall(clearGlassESP)
	pcall(function() if DALGONA.auto then setDalgonaAuto(false) end end)
	pcall(function() if JUMPROPE.auto then setRopeAuto(false) end end)
	pcall(function() if noclipOff then noclipOff() end end)
	pcall(function() if flyOff then flyOff() end end)
	pcall(function() if AP.off then AP.off() end end)
	pcall(function() if AP.ggOff then AP.ggOff() end end)
	pcall(function() if AP.inv and AP.inv.on then AP.inv.disable("menu closed") end end)
	S.speed, S.reach, S.aura = false, false, false
	S.push = false
	stopPushActor()
	env.__MilkSquidPushImpl = nil
	env.__MilkSquidReach = nil -- hook stays installed but becomes a pass-through
	env.__MilkSquidExcl = nil
	if hbConn then hbConn:Disconnect() end
	if auraConn then auraConn:Disconnect() end
	for _, c in ipairs(conns) do c:Disconnect() end
	table.clear(conns); table.clear(syncs)
	if gui then gui:Destroy() end
	env.__MilkSquid = nil
end

env.__MilkSquid = {
	destroy = destroy, state = S, panic = panic, gui = gui, setGlassESP = setGlassESP, dalgona = DALGONA, setRopeAuto = setRopeAuto, setRopeDelay = setRopeDelay, rope = JUMPROPE, runInControls = runInControls, setDalgonaAuto = setDalgonaAuto, winSrc = DALGONA_WIN_SRC, fixSrc = DALGONA_FIX_SRC, glassCount = function() return #glassHighlights end, onKey = onKey,
	setNoclip = setNoclip, setFly = setFly, setAntiPush = AP.set, setGonggi = AP.ggSet, gonggiTest = AP.ggTest, teleportTo = function(p) return AP.tp(p) end, setFlySpeed = setFlySpeed, flyTest = { cfg = FLY, target = flyTarget, events = function() return #flyEvents end }, noclipTest = { isDanger = isDanger, overlapsSolid = overlapsSolid, findFreeSpot = findFreeSpot, dangerNear = dangerNear, safeGroundBelow = safeGroundBelow, safe = function() return ncSafe end, cfg = NOCLIP },
	setReach = setReach, setAround = setAround, setReachLen = setReachLen, setReachWidth = setReachWidth, setSpeed = setSpeed, setBoost = setBoost,
	setAura = setAura, setAuraRange = setAuraRange, setAuraTargets = setAuraTargets, setAuraDry = setAuraDry,
	setExcluded = AP.setExcluded, clearExclusions = AP.clearExclusions, exclusion = env.__MilkSquidExcl,
	setPush = setPush, setPushLen = setPushLen, setPushAround = setPushAround, setPushMulti = setPushMulti, setPushAway = setPushAway, setPushDry = setPushDry, setPushHits = setPushHits, unstickPush = unstickPush, pushLog = pushLog,
	pushImpl = pushImpl, pushCandidates = pushCandidates,
	scanPushActor = scanPushActor, pushActorReady = function() return S.pushActorReady == true end,
	-- test hook: who the aura would hit right now, nothing is sent
	auraProbe = function(range, maxN)
		local l = auraTargets(range or S.auraRange, maxN or S.auraTargets)
		local out = {}
		for i, t in ipairs(l) do out[i] = string.format("%s %.1f", t.name, t.d) end
		return out
	end,
	-- test hook: same target picking the knife hook uses, with a caller-supplied aim
	probe = function(rootCF, L, W, around)
		local char = lp.Character
		local params = OverlapParams.new()
		params.FilterType = Enum.RaycastFilterType.Exclude
		params.FilterDescendantsInstances = { char, workspace:FindFirstChild("GAME") }
		return pickTargets(workspace.GetPartBoundsInBox, game.FindFirstChild, rootCF, L, W, params, char, around)
	end,
}

;(function() -- keep the loader queued for the next teleport (lobby to game), so it loads there without Superbia
	local LOADER = [==[-- Project Cheats auto load: runs on join, only acts in the Squid Project games
task.spawn(function()
	local SCRIPT = "project cheats\\script.lua"
	local PLACES = { [105999690555565] = true, [108337045990449] = true } -- lobby, Dormitory - Season2
	local UNIVERSE = 6942875911 -- game.GameId of the lobby
	if not (PLACES[game.PlaceId] or game.GameId == UNIVERSE) then return end
	if not game:IsLoaded() then game.Loaded:Wait() end
	local Players = game:GetService("Players")
	local lp = Players.LocalPlayer
	while not lp do task.wait(0.2); lp = Players.LocalPlayer end
	if not lp.Character then lp.CharacterAdded:Wait() end
	task.wait(3) -- let the game's own scripts finish setting up
	local cur = getgenv().__MilkSquid
	if cur and cur.gui and cur.gui.Parent then return end -- the menu is really there already
	if not (isfile and isfile(SCRIPT)) then warn("[auto load] missing " .. SCRIPT) return end
	local fn, err = loadstring(readfile(SCRIPT))
	if not fn then warn("[auto load] script did not compile: " .. tostring(err)) return end
	local ok, e = pcall(fn)
	if not ok then warn("[auto load] script error: " .. tostring(e)) end
end)
]==]
	local q = (typeof(queue_on_teleport) == "function" and queue_on_teleport) or (typeof(queueonteleport) == "function" and queueonteleport)
	if not q then return end
	local function queue() pcall(q, LOADER) end
	queue()
	table.insert(conns, lp.OnTeleport:Connect(queue))
end)()

;(function() -- spread each page's cards over its two columns, by measured height (runs after the layout has sized the cards)
	AP.balance = function()
		for page, pc in pairs(AP.cols or {}) do
			local cards = AP.cardList[page]
			table.sort(cards, function(a, b) return a.LayoutOrder < b.LayoutOrder end)
			local heights = {}
			for i, c in ipairs(cards) do
				-- a card with nothing in it (only its layout objects) is hidden instead of taking space
				local empty = true
				for _, ch in ipairs(c:GetChildren()) do
					if not (ch:IsA("UIListLayout") or ch:IsA("UIPadding") or ch:IsA("UICorner") or ch:IsA("UIStroke") or ch:IsA("UIGradient")) then empty = false break end
				end
				c.Visible = not empty
				heights[i] = empty and 0 or (c.AbsoluteSize.Y + 8)
			end
			local h = { 0, 0 }
			for i, c in ipairs(cards) do
				local k = h[1] <= h[2] and 1 or 2
				if c.Parent ~= pc[k] then c.Parent = pc[k] end
				h[k] += heights[i]
			end
		end
	end
	local function fit() -- the window is only as tall as the page that is showing (up to the maximum), so there is no empty space under the cards
		if minimized then return end
		for page in pairs(AP.cols or {}) do
			if page.Visible then
				local h = math.clamp(44 + page:FindFirstChildOfClass("UIListLayout").AbsoluteContentSize.Y + 24, 260, AP.winH)
				AP.curH = h
				main.Size = UDim2.fromOffset(AP.winW, h)
			end
		end
	end
	for page in pairs(AP.cols or {}) do
		table.insert(conns, page:FindFirstChildOfClass("UIListLayout"):GetPropertyChangedSignal("AbsoluteContentSize"):Connect(fit))
		table.insert(conns, page:GetPropertyChangedSignal("Visible"):Connect(function() fit(); task.delay(0.15, fit) end))
	end
	task.delay(0.7, fit)
	task.delay(0.6, function() pcall(AP.balance) end)
	task.delay(4, function() pcall(AP.balance) end)
end)()
