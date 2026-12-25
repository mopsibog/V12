--!nocheck
-- ============================================================================
-- MOPSI-Hub v12 | Fresh Clean Architecture on Musaget Ui
-- Built for zero idle overhead (0 RunService conns at rest), weak phones,
-- and zero thermal throttling on flagship devices.
-- ============================================================================

local UI_URL = "https://raw.githubusercontent.com/mopsibog/V12/refs/heads/main/MusagetUI.luau"
local IMAGE_URL = "https://raw.githubusercontent.com/mopsibog/MOPSI-Hub/main/mops.jpg"
local BASE_DIR = "MOPSI-Hub"
local CONFIG_FILE = BASE_DIR .. "/v12_config.json"
local IMAGE_FILE = BASE_DIR .. "/mops.jpg"
local VERSION = "v12"

-- ============================================================================
-- 1. Environment & Single-Instance Guard
-- ============================================================================

local function getEnv()
	if type(getgenv) == "function" then
		local ok, e = pcall(getgenv)
		if ok and type(e) == "table" then return e end
	end
	return _G
end

local ENV = getEnv()

if type(ENV.MOPSI_LOADING) == "number" and (os.clock() - ENV.MOPSI_LOADING) < 25 then
	warn("[MOPSI-Hub] Загрузка уже идёт...")
	return
end

if ENV.MOPSI_INSTANCE and type(ENV.MOPSI_INSTANCE.Unload) == "function" then
	pcall(ENV.MOPSI_INSTANCE.Unload, ENV.MOPSI_INSTANCE)
end

ENV.MOPSI_LOADING = os.clock()

local Players = game:GetService("Players")
local RunService = game:GetService("RunService")
local UserInputService = game:GetService("UserInputService")
local HttpService = game:GetService("HttpService")
local TeleportService = game:GetService("TeleportService")
local StatsService = game:GetService("Stats")
local Lighting = game:GetService("Lighting")
local LocalizationService = game:GetService("LocalizationService")
local TextService = game:GetService("TextService")
local Debris = game:GetService("Debris")
local StarterGui = game:GetService("StarterGui")
local GuiService = game:GetService("GuiService")
local InsertService = game:GetService("InsertService")
local TweenService = game:GetService("TweenService")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

if not game:IsLoaded() then
	pcall(function() game.Loaded:Wait() end)
end

local LP = Players.LocalPlayer
while not LP do
	task.wait(0.05)
	LP = Players.LocalPlayer
end

local CAP = {
	hasFS = (type(isfolder) == "function" and type(makefolder) == "function"
		and type(isfile) == "function" and type(readfile) == "function"
		and type(writefile) == "function"),
	hasDel = (type(delfile) == "function"),
	hasClip = (type(setclipboard) == "function" or type(toclipboard) == "function"
		or (type(Clipboard) == "table" and type(Clipboard.set) == "function")),
	getAsset = (type(getcustomasset) == "function" and getcustomasset)
		or (type(getsynasset) == "function" and getsynasset) or nil,
	httpReq = (type(request) == "function" and request)
		or (type(http_request) == "function" and http_request)
		or (type(syn) == "table" and type(syn.request) == "function" and syn.request)
		or (type(fluxus) == "table" and type(fluxus.request) == "function" and fluxus.request) or nil,
}

local function setClip(text)
	if type(setclipboard) == "function" then
		return pcall(setclipboard, text)
	elseif type(toclipboard) == "function" then
		return pcall(toclipboard, text)
	elseif type(Clipboard) == "table" and type(Clipboard.set) == "function" then
		return pcall(Clipboard.set, text)
	end
	return false
end

local function fetchUrl(url, cacheBust)
	local fullUrl = url
	if cacheBust ~= false then
		local sep = url:find("?", 1, true) and "&" or "?"
		fullUrl = url .. sep .. "t=" .. tostring(os.time())
	end
	local ok, body = pcall(function() return game:HttpGet(fullUrl) end)
	if ok and type(body) == "string" and body ~= "" then
		return body
	end
	if CAP.httpReq then
		local rOk, res = pcall(CAP.httpReq, { Url = fullUrl, Method = "GET" })
		if rOk and type(res) == "table" and type(res.Body) == "string" and res.Body ~= "" then
			if res.StatusCode == nil or (res.StatusCode >= 200 and res.StatusCode < 300) then
				return res.Body
			end
		end
	end
	return nil
end

local function ensureDir()
	if CAP.hasFS and not isfolder(BASE_DIR) then
		pcall(makefolder, BASE_DIR)
	end
end

-- ============================================================================
-- 2. Scopes (Deterministic Lifecycle & Zero Leaks)
-- ============================================================================

local Scope = {}
Scope.__index = Scope

function Scope.new()
	return setmetatable({ _conns = {}, _insts = {}, _fns = {}, _subs = {}, _dead = false }, Scope)
end

function Scope:addConn(conn)
	if not conn then return nil end
	if self._dead then
		pcall(function() conn:Disconnect() end)
		return nil
	end
	table.insert(self._conns, conn)
	return conn
end

function Scope:addInstance(inst)
	if not inst then return nil end
	if self._dead then
		pcall(function() inst:Destroy() end)
		return nil
	end
	table.insert(self._insts, inst)
	return inst
end

function Scope:addFn(fn)
	if type(fn) ~= "function" then return nil end
	if self._dead then
		pcall(fn)
		return nil
	end
	table.insert(self._fns, fn)
	return fn
end

function Scope:sub()
	local child = Scope.new()
	if self._dead then
		child._dead = true
	else
		table.insert(self._subs, child)
	end
	return child
end

function Scope:clean()
	for i = #self._subs, 1, -1 do
		local s = self._subs[i]
		self._subs[i] = nil
		s:clean()
	end
	for i = #self._fns, 1, -1 do
		local fn = self._fns[i]
		self._fns[i] = nil
		pcall(fn)
	end
	for i = #self._conns, 1, -1 do
		local c = self._conns[i]
		self._conns[i] = nil
		pcall(function() c:Disconnect() end)
	end
	for i = #self._insts, 1, -1 do
		local inst = self._insts[i]
		self._insts[i] = nil
		if inst then pcall(function() inst:Destroy() end) end
	end
end

function Scope:destroy()
	self._dead = true
	self:clean()
end

-- ============================================================================
-- 3. Scheduler (1 Connection Per Phase, Hz Throttling, Auto-Disconnect)
-- ============================================================================

local function zeroPartVel(p)
	if not p then return end
	p.Velocity = Vector3.zero
	p.RotVelocity = Vector3.zero
	pcall(function()
		p.AssemblyLinearVelocity = Vector3.zero
		p.AssemblyAngularVelocity = Vector3.zero
	end)
end

local Scheduler = {
	_phases = {
		RenderStepped = { jobs = {}, list = {}, conn = nil, active = 0 },
		Heartbeat = { jobs = {}, list = {}, conn = nil, active = 0 },
		Stepped = { jobs = {}, list = {}, conn = nil, active = 0 },
	},
	_nextId = 0,
	_stopped = false,
}

local function syncPhaseConn(name, phase)
	if phase.active <= 0 then
		phase.active = 0
		if phase.conn then
			pcall(function() phase.conn:Disconnect() end)
			phase.conn = nil
		end
		return
	end
	if phase.conn or Scheduler._stopped then return end
	phase.conn = RunService[name]:Connect(function(dt)
		local list = phase.list
		local now = os.clock()
		local dirty = false
		for i = 1, #list do
			local job = list[i]
			if not job.active then
				dirty = true
			else
				local run = true
				if job.interval > 0 then
					if (now - job.lastRun) < job.interval then
						run = false
					else
						local elapsed = now - job.lastRun
						job.lastRun = now
						dt = elapsed
					end
				end
				if run then
					local ok, err = pcall(job.fn, dt, now)
					if ok then
						job.errors = 0
					else
						job.errors = job.errors + 1
						if (now - job.lastWarn) >= 2 then
							job.lastWarn = now
							warn("[MOPSI-Hub] Scheduler(" .. tostring(job.name) .. "): " .. tostring(err))
						end
						if job.errors >= 10 then
							job.active = false
							phase.active = math.max(0, phase.active - 1)
							dirty = true
							if type(job.onFail) == "function" then
								pcall(job.onFail, err)
							end
						end
					end
				end
			end
		end
		if dirty then
			local w = 0
			for i = 1, #list do
				if list[i].active then
					w = w + 1
					list[w] = list[i]
				else
					phase.jobs[list[i].id] = nil
				end
			end
			for i = #list, w + 1, -1 do list[i] = nil end
			if phase.active <= 0 and phase.conn then
				phase.active = 0
				phase.conn:Disconnect()
				phase.conn = nil
			end
		end
	end)
end

function Scheduler:bind(phaseName, jobName, fn, hz, onFail)
	local phase = self._phases[phaseName]
	if not phase or type(fn) ~= "function" or self._stopped then return nil end
	self._nextId = self._nextId + 1
	local id = self._nextId
	local interval = (type(hz) == "number" and hz > 0) and (1 / hz) or 0
	local job = {
		id = id,
		name = jobName or ("job_" .. tostring(id)),
		fn = fn,
		interval = interval,
		lastRun = 0,
		lastWarn = 0,
		errors = 0,
		active = true,
		onFail = onFail,
	}
	phase.jobs[id] = job
	table.insert(phase.list, job)
	phase.active = phase.active + 1
	syncPhaseConn(phaseName, phase)
	return {
		Disconnect = function()
			if not job.active then return end
			job.active = false
			phase.active = math.max(0, phase.active - 1)
			if phase.active == 0 then
				table.clear(phase.list)
				table.clear(phase.jobs)
				syncPhaseConn(phaseName, phase)
			end
		end,
	}
end

function Scheduler:activeCount()
	local total = 0
	for _, p in pairs(self._phases) do
		total = total + p.active
	end
	return total
end

function Scheduler:activeConns()
	local n = 0
	for _, p in pairs(self._phases) do
		if p.conn then n = n + 1 end
	end
	return n
end

function Scheduler:stopAll()
	self._stopped = true
	for _, p in pairs(self._phases) do
		for i = 1, #p.list do p.list[i].active = false end
		p.active = 0
		table.clear(p.list)
		table.clear(p.jobs)
		if p.conn then
			pcall(function() p.conn:Disconnect() end)
			p.conn = nil
		end
	end
end

-- ============================================================================
-- 4. Hub Core Object & Caches (Zero Scanning in Hot Loops)
-- ============================================================================

local CoreScope = Scope.new()
local CharScope = CoreScope:sub()

local Hub = {
	Version = VERSION,
	Unloaded = false,
	Unloading = false,
	CoreScope = CoreScope,
	CharScope = CharScope,
	Scheduler = Scheduler,
	Features = {},
	FeatureOrder = {},
	Cache = {
		Character = nil,
		Humanoid = nil,
		HRP = nil,
		Animate = nil,
		Animator = nil,
		Camera = workspace.CurrentCamera,
		Players = {},      -- [Player] = { name, display, label, char, hum, hrp }
		PlayerLabels = {}, -- sorted array of "@user (Display)"
		Orig = {},
		OrigAnims = {},
	},
	_playerListeners = {},
	_langListeners = {},
	_charListeners = {},
	_wlSet = {},
	_targetPlayer = nil,
	_targetCharConn = nil,
	_targetHighlight = nil,
	desiredFOV = nil,
	desiredGravity = nil,
	desiredHipHeight = nil,
	desiredSit = false,
	zoomLevel = 0,
	zoomActiveFP = false,
	activeFlingTarget = nil,
	UI = nil,
	Window = nil,
}
ENV.MOPSI_INSTANCE = Hub
Hub.zeroPartVel = zeroPartVel

function Hub.getInvisClone()
	local m = Hub._invisModel
	return (m and m.Parent) and m or nil
end

function Hub.getActiveChar()
	return Hub.getInvisClone() or Hub.Cache.Character or LP.Character
end

function Hub.getActiveHum()
	local ch = Hub.getActiveChar()
	if ch == Hub.Cache.Character and Hub.Cache.Humanoid and Hub.Cache.Humanoid.Parent == ch then
		return Hub.Cache.Humanoid
	end
	return ch and ch:FindFirstChildOfClass("Humanoid") or nil
end

function Hub.getActiveHRP()
	local ch = Hub.getActiveChar()
	if ch == Hub.Cache.Character and Hub.Cache.HRP and Hub.Cache.HRP.Parent == ch then
		return Hub.Cache.HRP
	end
	return ch and ch:FindFirstChild("HumanoidRootPart") or nil
end

function Hub.parsePlayerFromLabel(label)
	if type(label) ~= "string" then return nil end
	local uname = label:match("^@([%w_]+)")
	if not uname then return nil end
	return Players:FindFirstChild(uname)
end

function Hub.registerFeature(id, disableFn)
	if type(id) ~= "string" or type(disableFn) ~= "function" then return nil end
	local feat = { id = id, active = false, disable = disableFn }
	if not Hub.Features[id] then
		table.insert(Hub.FeatureOrder, id)
	end
	Hub.Features[id] = feat
	return feat
end

local function captureOrigAnims(char)
	if not char then return end
	if next(Hub.Cache.OrigAnims) ~= nil then return end
	-- Reuse true originals preserved across reloads for this exact character
	if ENV.MOPSI_ORIG_ANIMS_CHAR == char and type(ENV.MOPSI_ORIG_ANIMS) == "table" and next(ENV.MOPSI_ORIG_ANIMS) ~= nil then
		Hub.Cache.OrigAnims = ENV.MOPSI_ORIG_ANIMS
		return
	end
	local anim = char:FindFirstChild("Animate")
	if not anim then return end
	local function grab(path, childName)
		local folder = anim:FindFirstChild(path)
		local obj = folder and (childName and folder:FindFirstChild(childName) or folder:FindFirstChildOfClass("Animation"))
		if obj and obj:IsA("Animation") then
			return obj.AnimationId
		end
		return nil
	end
	local function grabWeight(childName)
		local folder = anim:FindFirstChild("idle")
		local obj = folder and folder:FindFirstChild(childName)
		local wt = obj and obj:FindFirstChild("Weight")
		return wt and tonumber(wt.Value) or nil
	end
	local function grabList(path)
		local folder = anim:FindFirstChild(path)
		if not folder then return nil end
		local map = {}
		local chs = folder:GetChildren()
		for i = 1, #chs do
			if chs[i]:IsA("Animation") then
				map[chs[i].Name] = chs[i].AnimationId
			end
		end
		return next(map) ~= nil and map or nil
	end
	local captured = {
		idle1 = grab("idle", "Animation1"),
		idle2 = grab("idle", "Animation2"),
		idle1Weight = grabWeight("Animation1"),
		idle2Weight = grabWeight("Animation2"),
		pose = grab("pose"),
		walk = grab("walk"),
		run = grab("run"),
		jump = grab("jump"),
		climb = grab("climb"),
		fall = grab("fall"),
		swim = grab("swim"),
		swimidle = grab("swimidle"),
		wave = grab("wave"),
		laugh = grab("laugh"),
		cheer = grab("cheer"),
		point = grab("point"),
		sit = grab("sit"),
		dance = grabList("dance"),
		dance2 = grabList("dance2"),
		dance3 = grabList("dance3"),
	}
	if captured.idle1 or captured.walk or captured.run then
		Hub.Cache.OrigAnims = captured
		ENV.MOPSI_ORIG_ANIMS_CHAR = char
		ENV.MOPSI_ORIG_ANIMS = captured
	end
end

local function captureOriginals()
	local hum = Hub.Cache.Humanoid
	local cam = workspace.CurrentCamera
	Hub.Cache.Orig = {
		WalkSpeed = hum and hum.WalkSpeed or 16,
		JumpPower = hum and hum.JumpPower or 50,
		HipHeight = hum and hum.HipHeight or 0,
		Gravity = workspace.Gravity,
		FPDH = workspace.FallenPartsDestroyHeight,
		FOV = cam and cam.FieldOfView or 70,
		MaxZoom = LP.CameraMaxZoomDistance,
		Ambient = Lighting.Ambient,
		OutdoorAmbient = Lighting.OutdoorAmbient,
		Brightness = Lighting.Brightness,
		ClockTime = Lighting.ClockTime,
		FogEnd = Lighting.FogEnd,
		FogStart = Lighting.FogStart,
		FogColor = Lighting.FogColor,
		ColorShift_Top = Lighting.ColorShift_Top,
		ColorShift_Bottom = Lighting.ColorShift_Bottom,
		ExposureCompensation = Lighting.ExposureCompensation,
		ShadowSoftness = Lighting.ShadowSoftness,
	}
	captureOrigAnims(Hub.Cache.Character or LP.Character)
end

local function rebuildPlayerLabels()
	local labels = {}
	for plr, info in pairs(Hub.Cache.Players) do
		if plr ~= LP and plr.Parent then
			table.insert(labels, info.label)
		end
	end
	table.sort(labels)
	Hub.Cache.PlayerLabels = labels
	for i = 1, #Hub._playerListeners do
		pcall(Hub._playerListeners[i], labels)
	end
end

local function trackPlayer(plr)
	if not plr or plr == LP then return end
	local info = {
		player = plr,
		name = plr.Name,
		display = plr.DisplayName,
		label = "@" .. plr.Name .. " (" .. plr.DisplayName .. ")",
		char = plr.Character,
		hum = plr.Character and plr.Character:FindFirstChildOfClass("Humanoid") or nil,
		hrp = plr.Character and plr.Character:FindFirstChild("HumanoidRootPart") or nil,
	}
	Hub.Cache.Players[plr] = info
	CoreScope:addConn(plr.CharacterAdded:Connect(function(ch)
		if Hub.Unloaded then return end
		info.char = ch
		info.hum = ch:FindFirstChildOfClass("Humanoid")
		info.hrp = ch:FindFirstChild("HumanoidRootPart")
		task.defer(function()
			if not Hub.Unloaded and info.char == ch then
				info.hum = ch:FindFirstChildOfClass("Humanoid")
				info.hrp = ch:FindFirstChild("HumanoidRootPart")
			end
		end)
	end))
	CoreScope:addConn(plr.CharacterRemoving:Connect(function()
		info.char = nil
		info.hum = nil
		info.hrp = nil
	end))
end

local function onCharacterAdded(char)
	CharScope:clean()
	Hub.Cache.Character = char
	Hub.Cache.Humanoid = char and char:FindFirstChildOfClass("Humanoid") or nil
	Hub.Cache.HRP = char and char:FindFirstChild("HumanoidRootPart") or nil
	Hub.Cache.Animate = char and char:FindFirstChild("Animate") or nil
	Hub.Cache.Animator = Hub.Cache.Humanoid and Hub.Cache.Humanoid:FindFirstChild("Animator") or nil
	Hub.Cache.Camera = workspace.CurrentCamera
	if char and not Hub.Cache.Humanoid then
		task.defer(function()
			if Hub.Unloaded or Hub.Cache.Character ~= char then return end
			Hub.Cache.Humanoid = char:FindFirstChildOfClass("Humanoid")
			Hub.Cache.HRP = char:FindFirstChild("HumanoidRootPart")
			Hub.Cache.Animate = char:FindFirstChild("Animate")
			Hub.Cache.Animator = Hub.Cache.Humanoid and Hub.Cache.Humanoid:FindFirstChild("Animator") or nil
			if next(Hub.Cache.Orig) == nil then captureOriginals() end
			if next(Hub.Cache.OrigAnims) == nil then captureOrigAnims(char) end
			for i = 1, #Hub._charListeners do
				pcall(Hub._charListeners[i], char, Hub.Cache.Humanoid, Hub.Cache.HRP)
			end
		end)
	else
		if next(Hub.Cache.Orig) == nil then captureOriginals() end
		if next(Hub.Cache.OrigAnims) == nil then captureOrigAnims(char) end
		for i = 1, #Hub._charListeners do
			pcall(Hub._charListeners[i], char, Hub.Cache.Humanoid, Hub.Cache.HRP)
		end
	end
end

if LP.Character then onCharacterAdded(LP.Character) end
CoreScope:addConn(LP.CharacterAdded:Connect(onCharacterAdded))
CoreScope:addConn(workspace:GetPropertyChangedSignal("CurrentCamera"):Connect(function()
	Hub.Cache.Camera = workspace.CurrentCamera
end))

for _, p in ipairs(Players:GetPlayers()) do trackPlayer(p) end
rebuildPlayerLabels()

CoreScope:addConn(Players.PlayerAdded:Connect(function(p)
	if Hub.Unloaded then return end
	trackPlayer(p)
	rebuildPlayerLabels()
end))
CoreScope:addConn(Players.PlayerRemoving:Connect(function(p)
	Hub.Cache.Players[p] = nil
	rebuildPlayerLabels()
end))

-- Anti-AFK (lightweight, single event)
local VirtualUser = nil
pcall(function() VirtualUser = game:GetService("VirtualUser") end)
if VirtualUser then
	CoreScope:addConn(LP.Idled:Connect(function()
		if Hub.Unloaded then return end
		local cam = Hub.Cache.Camera
		if cam then
			pcall(function()
				VirtualUser:Button2Down(Vector2.new(0, 0), cam.CFrame)
				task.wait(0.8)
				VirtualUser:Button2Up(Vector2.new(0, 0), cam.CFrame)
			end)
		end
	end))
end

CoreScope:addConn(LP.OnTeleport:Connect(function(state)
	if Hub.Unloaded then return end
	if state == Enum.TeleportState.Started and type(queue_on_teleport) == "function" then
		pcall(queue_on_teleport, "repeat task.wait() until game:IsLoaded() getgenv().Teleported = true")
	end
end))

-- ============================================================================
-- 5. Config (Defaults, Validation, Coalesced Save, Base64 Export/Import)
-- ============================================================================

local function detectDefaultLanguage()
	local ok, loc = pcall(function() return LocalizationService.RobloxLocaleId end)
	if ok and type(loc) == "string" and loc:lower():sub(1, 2) == "ru" then
		return "Русский"
	end
	return "English"
end

local DEFAULT_SETTINGS = {
	Language = detectDefaultLanguage(),
	Theme = "Darker",
	Colors = {
		Primary = { 16, 16, 18 },
		Secondary = { 26, 26, 30 },
		Accent = { 96, 205, 255 },
	},
	MenuFont = "RobotoMono",
	Transparency = 0,
	NotifyScale = 100,
	HideHotkeys = false,
	FloatingStats = false,
	FloatingStatsPos = nil,
	MenuKeybind = "RightAlt",
	WindowPos = nil,
	WindowSize = nil,
	Favorites = {},
	Hotkeys = {},
	FloatingHotkeys = {},
	FloatingEnabled = {},
	DropdownLayout = nil,
	WhiteList = {},
	Waypoints = {},
	AnimFavorites = { Emotes = {}, AnimPacks = {}, Sky = {} },
	-- Trolling
	TargetHighlight = true,
	TargetHighlightColor = { 255, 215, 0 },
	HitboxSize = 10,
	HitboxTransparency = 70,
	HitboxPart = "HumanoidRootPart",
	OrbitRadius = 5,
	OrbitSpeed = 5,
	-- Visual
	ESP = false,
	ESP2 = false,
	ESP_Names = false,
	ESP_Health = false,
	ESP_Distance = true,
	ESPColor = { 255, 60, 60 },
	ESPTextColor = { 255, 255, 255 },
	Crosshair = false,
	CrosshairColor = { 0, 255, 140 },
	CrosshairSize = 10,
	FreeCamSpeed = 60,
	Day = false,
	FullBright = false,
	Xray = false,
	RTXShaders = false,
	RTXFogEnd = 1000,
	RTXCustomColor = false,
	RTXColor = { 160, 90, 210 },
	CustomSky = false,
	SkyType = "Sunset",
	SkyCustomId = "",
	WeatherEffect = false,
	WeatherType = "LightRain",
	-- Movement
	WalkSpeed = 16,
	TPWalk = false,
	TPWalkSpeed = 40,
	JumpPower = 50,
	FlySpeed = 50,
	CFrameFly = false,
	CFrameFlySpeed = 60,
	Noclip = false,
	Platform = false,
	InfJump = false,
	BunnyHop = false,
	FrogJump = false,
	FrogPower = 60,
	WallClimb = false,
	WalkOnWater = false,
	NoWater = false,
	VehicleFlySpeed = 80,
	VehicleSpeed = 100,
	ClickTeleport = false,
	-- Animations (R15)
	SelectedAnimation = "",
	LastEmote = "",
	AnimationSpeed = 1,
	EmoteMovePlayback = true,
	CustomAnim = {
		Name = "",
		Idle = 0,
		Idle2 = 0,
		Idle3 = 0,
		Walk = 0,
		Run = 0,
		Jump = 0,
		Climb = 0,
		Fall = 0,
		Swim = 0,
		SwimIdle = 0,
		Wave = 0,
		Laugh = 0,
		Cheer = 0,
		Point = 0,
		Sit = 0,
		Dance = 0,
		Dance2 = 0,
		Dance3 = 0,
		Weight = 9,
		Weight2 = 1,
	},
	-- BABFT
	AutoFarm = false,
	BabftFarmSpeed = 5,
	-- MM2
	MM2_RoleESP = false,
	MM2_ShowInnocents = false,
	MM2_GunESP = false,
	MM2_GunNotify = true,
	MM2_AutoGrabGun = false,
	MM2_WallCheck = true,
	MM2_AimLock = false,
	MM2_AimSmooth = 8,
	MM2_AimRange = 500,
	MM2_AimBone = "Head",
	MM2_FOVCircle = false,
	MM2_FOVRadius = 120,
	MM2_TriggerBot = false,
	MM2_TriggerRange = 300,
	MM2_AutoFire = false,
	MM2_SilentAim = false,
	MM2_AutoKillMurderer = false,
	MM2_MobileShootBtn = false,
	MM2_MobileShootPos = nil,
	MM2_AutoKnifeThrow = false,
	MM2_KnifeAura = false,
	MM2_KnifeRange = 12,
	MM2_AutoFarm = false,
	MM2_FastFarm = false,
	MM2_FastFarmDelay = 110,
	MM2_FarmSpeed = 20,
	MM2_BagReset = false,
	MM2_BagShoot = false,
	MM2_BagFlingKill = false,
	MM2_BagKillAll = false,
	MM2_FloatingInfo = false,
	MM2_FloatingInfoPos = nil,
	MM2_FloatingInfoSize = nil,
	-- Misc (Другое)
	AntiVoid = false,
	AntiFling = false,
	AntiFloodVoidV2 = false,
	AntiKill = false,
	NoFallDamage = false,
	Refresh = false,
	Spin = false,
	SpinSpeed = 10,
	InvisShowBody = false,
	ChatSpam = false,
	SpamMessage = "MOPSI-Hub",
	SpamDelay = 1000,
}

local function deepCopy(v)
	if type(v) ~= "table" then return v end
	local out = {}
	for k, val in pairs(v) do out[k] = deepCopy(val) end
	return out
end

local function deepMerge(defaults, incoming)
	local out = deepCopy(defaults)
	if type(incoming) ~= "table" then return out end
	for k, v in pairs(incoming) do
		if type(defaults[k]) == "table" and type(v) == "table" then
			-- Preserve arrays as-is when default is an empty list
			if next(defaults[k]) == nil then
				out[k] = deepCopy(v)
			else
				out[k] = deepMerge(defaults[k], v)
			end
		elseif defaults[k] == nil or type(v) == type(defaults[k]) then
			out[k] = deepCopy(v)
		end
	end
	return out
end

local function rgbArrToColor3(arr, fallback)
	if type(arr) == "table" and type(arr[1]) == "number" and type(arr[2]) == "number" and type(arr[3]) == "number" then
		return Color3.fromRGB(
			math.clamp(math.floor(arr[1] + 0.5), 0, 255),
			math.clamp(math.floor(arr[2] + 0.5), 0, 255),
			math.clamp(math.floor(arr[3] + 0.5), 0, 255)
		)
	end
	return fallback
end

local function color3ToRgbArr(c)
	return {
		math.clamp(math.floor(c.R * 255 + 0.5), 0, 255),
		math.clamp(math.floor(c.G * 255 + 0.5), 0, 255),
		math.clamp(math.floor(c.B * 255 + 0.5), 0, 255),
	}
end

local Settings = deepCopy(DEFAULT_SETTINGS)
if CAP.hasFS and isfile(CONFIG_FILE) then
	local okR, raw = pcall(readfile, CONFIG_FILE)
	if okR and type(raw) == "string" and raw ~= "" then
		local okD, dec = pcall(HttpService.JSONDecode, HttpService, raw)
		if okD and type(dec) == "table" then
			Settings = deepMerge(DEFAULT_SETTINGS, dec)
		end
	end
end

-- Sanitize key bounds
if Settings.Language ~= "English" and Settings.Language ~= "Русский" then
	Settings.Language = detectDefaultLanguage()
end
Settings.Transparency = math.clamp(tonumber(Settings.Transparency) or 0, 0, 80)
Settings.NotifyScale = math.clamp(tonumber(Settings.NotifyScale) or 100, 50, 180)
if type(Settings.MenuKeybind) ~= "string" or Settings.MenuKeybind == "" or not Enum.KeyCode[Settings.MenuKeybind] then
	Settings.MenuKeybind = "RightAlt"
end
if type(Settings.WhiteList) ~= "table" then Settings.WhiteList = {} end
if type(Settings.Favorites) ~= "table" then Settings.Favorites = {} end
if type(Settings.Hotkeys) ~= "table" then Settings.Hotkeys = {} end
if type(Settings.FloatingHotkeys) ~= "table" then Settings.FloatingHotkeys = {} end
-- Transient MM2 toggles reset on fresh load (matches legacy behavior)
Settings.MM2_AutoFarm = false
Settings.MM2_FastFarm = false
Settings.MM2_AutoFire = false
Settings.MM2_AutoKillMurderer = false
Settings.MM2_AutoKnifeThrow = false
Settings.MM2_KnifeAura = false
Settings.BabftFarmSpeed = math.max(1, tonumber(Settings.BabftFarmSpeed) or 5)
Settings.MM2_FarmSpeed = (type(Settings.MM2_FarmSpeed) == "number" and Settings.MM2_FarmSpeed >= 1 and Settings.MM2_FarmSpeed < math.huge and Settings.MM2_FarmSpeed == Settings.MM2_FarmSpeed) and Settings.MM2_FarmSpeed or 20
Settings.MM2_FastFarmDelay = math.max(0, tonumber(Settings.MM2_FastFarmDelay) or 110)
Settings.MM2_AimSmooth = math.clamp(math.floor((tonumber(Settings.MM2_AimSmooth) or 8) + 0.5), 1, 30)
Settings.MM2_AimRange = math.clamp(math.floor((tonumber(Settings.MM2_AimRange) or 500) + 0.5), 50, 1000)
Settings.MM2_FOVRadius = math.clamp(math.floor((tonumber(Settings.MM2_FOVRadius) or 120) + 0.5), 40, 500)
Settings.MM2_TriggerRange = math.clamp(math.floor((tonumber(Settings.MM2_TriggerRange) or 300) + 0.5), 20, 500)
Settings.MM2_KnifeRange = math.clamp(math.floor((tonumber(Settings.MM2_KnifeRange) or 12) + 0.5), 5, 30)
Settings.SpinSpeed = tonumber(Settings.SpinSpeed) or 10
Settings.SpamDelay = math.max(0, tonumber(Settings.SpamDelay) or 1000)
if type(Settings.SpamMessage) ~= "string" then Settings.SpamMessage = "MOPSI-Hub" end
if Settings.MM2_AimBone ~= "Head" and Settings.MM2_AimBone ~= "Torso" then
	Settings.MM2_AimBone = "Head"
end

Hub.Settings = Settings
ENV.Settings = Settings

function Hub.rebuildWlSet()
	table.clear(Hub._wlSet)
	for i = 1, #Settings.WhiteList do
		local name = Settings.WhiteList[i]
		if type(name) == "string" and name ~= "" then
			Hub._wlSet[name] = true
		end
	end
end
Hub.rebuildWlSet()

function Hub.isWhitelisted(name)
	return Hub._wlSet[name] == true
end

local saveQueued = false
local function writeConfigNow()
	if not CAP.hasFS then return false end
	ensureDir()
	local okEnc, json = pcall(HttpService.JSONEncode, HttpService, Settings)
	if not okEnc or type(json) ~= "string" then return false end
	return pcall(writefile, CONFIG_FILE, json)
end

function Hub:SaveConfig()
	if self.Unloading or saveQueued then return end
	saveQueued = true
	task.delay(0.35, function()
		saveQueued = false
		if not self.Unloading then writeConfigNow() end
	end)
end

-- Base64 helpers for config export/import
local B64 = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/"
local function b64Encode(data)
	return ((data:gsub(".", function(x)
		local r, b = "", x:byte()
		for i = 8, 1, -1 do r = r .. (b % 2 ^ i - b % 2 ^ (i - 1) > 0 and "1" or "0") end
		return r
	end) .. "0000"):gsub("%d%d%d?%d?%d?%d?", function(x)
		if #x < 6 then return "" end
		local c = 0
		for i = 1, 6 do c = c + (x:sub(i, i) == "1" and 2 ^ (6 - i) or 0) end
		return B64:sub(c + 1, c + 1)
	end) .. ({ "", "==", "=" })[#data % 3 + 1])
end

local function b64Decode(data)
	data = data:gsub("[^" .. B64 .. "=]", "")
	return (data:gsub(".", function(x)
		if x == "=" then return "" end
		local r, f = "", (B64:find(x, 1, true) - 1)
		for i = 6, 1, -1 do r = r .. (f % 2 ^ i - f % 2 ^ (i - 1) > 0 and "1" or "0") end
		return r
	end):gsub("%d%d%d?%d?%d?%d?%d?%d?", function(x)
		if #x ~= 8 then return "" end
		local c = 0
		for i = 1, 8 do c = c + (x:sub(i, i) == "1" and 2 ^ (8 - i) or 0) end
		return string.char(c)
	end))
end

local function sanitizeExport(v, depth)
	if depth > 6 then return nil end
	local t = type(v)
	if t == "boolean" or t == "number" or t == "string" then return v end
	if t == "table" then
		local out = {}
		for k, val in pairs(v) do
			if type(k) == "string" or type(k) == "number" then
				local sv = sanitizeExport(val, depth + 1)
				if sv ~= nil then out[k] = sv end
			end
		end
		return out
	end
	return nil
end

-- ============================================================================
-- 6. Compact i18n Helper (RU / EN)
-- ============================================================================

local function isRu()
	return Settings.Language == "Русский"
end

local function L(ru, en)
	return isRu() and ru or en
end

local function formatKeyShort(keyName)
	local SHORT = {
		RightAlt = "RAlt", LeftAlt = "LAlt", RightControl = "RCtrl", LeftControl = "LCtrl",
		RightShift = "RShift", LeftShift = "LShift", Backspace = "Back", Return = "Enter",
		Insert = "Ins", Delete = "Del", PageUp = "PgUp", PageDown = "PgDn", CapsLock = "Caps",
	}
	if type(keyName) ~= "string" or keyName == "" then return "Key" end
	if SHORT[keyName] then return SHORT[keyName] end
	local kp = keyName:match("^Keypad(.+)$")
	return kp and ("N" .. kp) or keyName
end

-- ============================================================================
-- 7. Load MusagetUI v1.5
-- ============================================================================

local uiSource = fetchUrl(UI_URL, true)
if not uiSource then
	ENV.MOPSI_LOADING = nil
	warn("[MOPSI-Hub] Не удалось загрузить MusagetUI.luau")
	return
end

local uiChunk, uiCompileErr = loadstring(uiSource)
if not uiChunk then
	ENV.MOPSI_LOADING = nil
	warn("[MOPSI-Hub] Ошибка компиляции MusagetUI.luau: " .. tostring(uiCompileErr))
	return
end

local okUi, MusagetUI = pcall(uiChunk)
if not okUi or type(MusagetUI) ~= "table" or type(MusagetUI.new) ~= "function" then
	ENV.MOPSI_LOADING = nil
	warn("[MOPSI-Hub] Ошибка инициализации MusagetUI: " .. tostring(MusagetUI))
	return
end

-- Resolve initial colors
local presetFallback = MusagetUI.Presets[Settings.Theme] or MusagetUI.Presets.Darker
local initColors = {
	Primary = rgbArrToColor3(Settings.Colors.Primary, presetFallback.Primary),
	Secondary = rgbArrToColor3(Settings.Colors.Secondary, presetFallback.Secondary),
	Accent = rgbArrToColor3(Settings.Colors.Accent, presetFallback.Accent),
	Text = Settings.Colors.Text and rgbArrToColor3(Settings.Colors.Text, nil) or nil,
}

local ui = MusagetUI.new({
	GuiName = "MOPSI12_Hub",
	Theme = Settings.Theme,
	Colors = initColors,
	Font = MusagetUI.Fonts[Settings.MenuFont] and Settings.MenuFont or "RobotoMono",
	Transparency = Settings.Transparency / 100,
	NotifyScale = Settings.NotifyScale / 100,
	HideHotkeys = Settings.HideHotkeys == true,
	Favorites = Settings.Favorites,
	Hotkeys = Settings.Hotkeys,
	FloatingHotkeys = Settings.FloatingHotkeys,
	FloatingEnabled = Settings.FloatingEnabled,
	DropdownLayout = Settings.DropdownLayout,
	DropdownFavorites = Settings.AnimFavorites,
	OnFavoriteChange = function(favs)
		Settings.Favorites = favs
		Hub:SaveConfig()
	end,
	OnHotkeyChange = function(hks)
		Settings.Hotkeys = hks
		Hub:SaveConfig()
	end,
	OnFloatingHotkeyChange = function(fhks)
		Settings.FloatingHotkeys = fhks
		Hub:SaveConfig()
	end,
	OnFloatingEnabledChange = function(fe)
		Settings.FloatingEnabled = fe
		Hub:SaveConfig()
	end,
	OnDropdownLayoutChange = function(layout)
		Settings.DropdownLayout = layout
		Hub:SaveConfig()
	end,
	OnDropdownFavoriteChange = function(_, _, allFavs)
		Settings.AnimFavorites = allFavs
		Hub:SaveConfig()
	end,
})
Hub.UI = ui

local function notify(title, text, kind, dur)
	if Hub.Unloaded or not ui or ui.Destroyed then return end
	ui:Notify({ Title = title, Content = text, Type = kind or "info", Duration = dur or 3 })
end
Hub.Notify = notify

-- ============================================================================
-- 8. Deterministic Unload
-- ============================================================================

local stopFloatingStats = nil

function Hub:Unload()
	if self.Unloaded then return end
	self.Unloading = true
	if saveQueued then
		saveQueued = false
		writeConfigNow()
	end
	self.Unloaded = true

	if stopFloatingStats then pcall(stopFloatingStats) end
	Scheduler:stopAll()

	for i = 1, #self.FeatureOrder do
		local feat = self.Features[self.FeatureOrder[i]]
		if feat and feat.active and type(feat.disable) == "function" then
			pcall(feat.disable)
			feat.active = false
		end
	end

	-- Restore world & character defaults cleanly
	pcall(function()
		local orig = Hub.Cache.Orig
		if orig then
			if orig.Gravity ~= nil then workspace.Gravity = orig.Gravity end
			if orig.FPDH ~= nil then workspace.FallenPartsDestroyHeight = orig.FPDH end
			local cam = workspace.CurrentCamera
			if cam then
				if orig.FOV ~= nil then cam.FieldOfView = orig.FOV end
				cam.CameraType = Enum.CameraType.Custom
				local hum = Hub.Cache.Humanoid
				if hum and hum.Parent then cam.CameraSubject = hum end
			end
			if orig.MaxZoom ~= nil then LP.CameraMaxZoomDistance = orig.MaxZoom end
			if orig.Ambient then Lighting.Ambient = orig.Ambient end
			if orig.OutdoorAmbient then Lighting.OutdoorAmbient = orig.OutdoorAmbient end
			if orig.Brightness ~= nil then Lighting.Brightness = orig.Brightness end
			if orig.ClockTime ~= nil then Lighting.ClockTime = orig.ClockTime end
			if orig.FogEnd ~= nil then Lighting.FogEnd = orig.FogEnd end
			if orig.FogStart ~= nil then Lighting.FogStart = orig.FogStart end
			if orig.FogColor then Lighting.FogColor = orig.FogColor end
			if orig.ColorShift_Top then Lighting.ColorShift_Top = orig.ColorShift_Top end
			if orig.ColorShift_Bottom then Lighting.ColorShift_Bottom = orig.ColorShift_Bottom end
			if orig.ExposureCompensation ~= nil then Lighting.ExposureCompensation = orig.ExposureCompensation end
			if orig.ShadowSoftness ~= nil then Lighting.ShadowSoftness = orig.ShadowSoftness end
		end
		local ch = LP.Character
		local hum = ch and ch:FindFirstChildOfClass("Humanoid")
		if hum then
			if orig and orig.WalkSpeed ~= nil then hum.WalkSpeed = orig.WalkSpeed end
			if orig and orig.JumpPower ~= nil then hum.JumpPower = orig.JumpPower end
			if orig and orig.HipHeight ~= nil then hum.HipHeight = orig.HipHeight end
			hum.PlatformStand = false
			hum.AutoRotate = true
		end
	end)

	CharScope:destroy()
	CoreScope:destroy()

	-- Restore original animations AFTER CoreScope disconnects AnimationPlayed speed hook,
	-- and reboot Animate across real frames so Roblox reliably drops old tracks and starts default idle
	pcall(function()
		local ch = LP.Character
		if not ch then return end
		local hum = ch:FindFirstChildOfClass("Humanoid")
		local oa = (next(Hub.Cache.OrigAnims) ~= nil and Hub.Cache.OrigAnims)
			or (ENV.MOPSI_ORIG_ANIMS_CHAR == ch and ENV.MOPSI_ORIG_ANIMS)
			or nil
		local animate = ch:FindFirstChild("Animate")
		local animator = hum and (hum:FindFirstChildOfClass("Animator") or hum) or nil
		if animate then animate.Disabled = true end
		if animator then
			pcall(function()
				local tracks = animator:GetPlayingAnimationTracks()
				for i = 1, #tracks do
					pcall(function() tracks[i]:AdjustSpeed(1) end)
					pcall(function() tracks[i]:Stop(0) end)
				end
			end)
		end
		if animate and oa and next(oa) ~= nil then
			local function put(folderName, childName, val)
				if type(val) ~= "string" then return end
				local folder = animate:FindFirstChild(folderName)
				local obj = folder and (childName and folder:FindFirstChild(childName) or folder:FindFirstChildOfClass("Animation"))
				if obj and obj:IsA("Animation") then obj.AnimationId = val end
			end
			local function putList(folderName, map)
				if type(map) ~= "table" then return end
				local folder = animate:FindFirstChild(folderName)
				if not folder then return end
				for name, aid in pairs(map) do
					local obj = folder:FindFirstChild(name)
					if obj and obj:IsA("Animation") then obj.AnimationId = aid end
				end
			end
			put("idle", "Animation1", oa.idle1)
			put("idle", "Animation2", oa.idle2)
			local idleFolder = animate:FindFirstChild("idle")
			if idleFolder then
				local a1 = idleFolder:FindFirstChild("Animation1")
				local w1 = a1 and a1:FindFirstChild("Weight")
				if w1 and oa.idle1Weight ~= nil then w1.Value = oa.idle1Weight end
				local a2 = idleFolder:FindFirstChild("Animation2")
				local w2 = a2 and a2:FindFirstChild("Weight")
				if w2 and oa.idle2Weight ~= nil then w2.Value = oa.idle2Weight end
			end
			put("pose", nil, oa.pose)
			put("walk", nil, oa.walk)
			put("run", nil, oa.run)
			put("jump", nil, oa.jump)
			put("climb", nil, oa.climb)
			put("fall", nil, oa.fall)
			put("swim", nil, oa.swim)
			put("swimidle", nil, oa.swimidle)
			put("wave", nil, oa.wave)
			put("laugh", nil, oa.laugh)
			put("cheer", nil, oa.cheer)
			put("point", nil, oa.point)
			put("sit", nil, oa.sit)
			putList("dance", oa.dance)
			putList("dance2", oa.dance2)
			putList("dance3", oa.dance3)
		end
		if animate then
			local savedWS = hum and hum.WalkSpeed or nil
			task.spawn(function()
				task.wait()
				if animate.Parent then
					animate.Disabled = false
				end
				task.wait()
				if hum and hum.Parent and savedWS and savedWS ~= 0 then
					hum.WalkSpeed = 0
					task.wait()
					if hum.Parent and hum.WalkSpeed == 0 then
						hum.WalkSpeed = savedWS
					end
				end
				if animator then
					pcall(function()
						local tracks = animator:GetPlayingAnimationTracks()
						for i = 1, #tracks do
							pcall(function() tracks[i]:AdjustSpeed(1) end)
						end
					end)
				end
			end)
		end
	end)

	if self.UI and not self.UI.Destroyed then
		pcall(self.UI.Destroy, self.UI)
	end

	if ENV.MOPSI_INSTANCE == self then ENV.MOPSI_INSTANCE = nil end
	ENV.MOPSI_LOADING = nil
	ENV.AlreadyLoaded = nil
end

-- ============================================================================
-- 9. Window Setup + Async Banner Asset (mops.jpg)
-- ============================================================================

local winPos = nil
if type(Settings.WindowPos) == "table" and type(Settings.WindowPos[1]) == "number" and type(Settings.WindowPos[2]) == "number" then
	winPos = UDim2.fromOffset(Settings.WindowPos[1], Settings.WindowPos[2])
end
local winSize = nil
if type(Settings.WindowSize) == "table" and type(Settings.WindowSize[1]) == "number" and type(Settings.WindowSize[2]) == "number" then
	winSize = UDim2.fromOffset(Settings.WindowSize[1], Settings.WindowSize[2])
end

local win = ui:CreateWindow({
	Title = "MOPSI-Hub",
	Version = VERSION,
	Author = "by @FAUSTssg",
	BrandText = "Musaget UI v" .. tostring(MusagetUI.Version),
	MinimizeKey = Enum.KeyCode[Settings.MenuKeybind] or Enum.KeyCode.RightAlt,
	Position = winPos,
	Size = winSize,
	ColumnThreshold = 620,
	TwoColumnThreshold = 420,
	ShowCounter = true,
	ConfirmClose = true,
	ConfirmCloseTitle = L("Выгрузка", "Unload"),
	ConfirmCloseText = L("Вы действительно хотите закрыть меню и выгрузить скрипт?", "Are you sure you want to close the menu and unload the script?"),
	ConfirmYesText = L("Выгрузить", "Unload"),
	ConfirmNoText = L("Отмена", "Cancel"),
	OnStateChange = function(st)
		Settings.WindowPos = st.Position
		Settings.WindowSize = st.Size
		Hub:SaveConfig()
	end,
	OnClose = function()
		Hub:Unload()
	end,
})
Hub.Window = win

local bannerImgCtrl = nil
local function loadBannerAsync()
	if not CAP.getAsset or not CAP.hasFS then return end
	task.spawn(function()
		ensureDir()
		local valid = false
		if isfile(IMAGE_FILE) then
			local okR, data = pcall(readfile, IMAGE_FILE)
			if okR and type(data) == "string" and #data > 1000 and data:sub(1, 2) == "\255\216" then
				valid = true
			end
		end
		if not valid then
			local raw = fetchUrl(IMAGE_URL, true)
			if raw and #raw > 1000 and raw:sub(1, 2) == "\255\216" then
				valid = pcall(writefile, IMAGE_FILE, raw)
			end
		end
		if valid and not Hub.Unloaded then
			local okA, asset = pcall(CAP.getAsset, IMAGE_FILE)
			if okA and type(asset) == "string" and asset ~= "" then
				if bannerImgCtrl then bannerImgCtrl:SetImage(asset) end
				win:SetMobileImage(asset)
			end
		end
	end)
end

-- ============================================================================
-- 10. Floating FPS & Ping Pill (Uses Hub Scheduler @ ~3Hz, Global Drag)
-- ============================================================================

do
	local statsGui = nil
	local statsPill = nil
	local statsLbl = nil
	local statsJob = nil
	local statsConns = {}
	local curW, curH = 92, 22
	local PAD_X = 7

	local function getVP()
		local c = Hub.Cache.Camera or workspace.CurrentCamera
		return c and c.ViewportSize or Vector2.new(1280, 720)
	end

	local function clampPill(x, y, w, h)
		local vp = getVP()
		w = w or curW
		h = h or curH
		return math.clamp(math.floor(x + 0.5), 6, math.max(6, vp.X - w - 6)),
			math.clamp(math.floor(y + 0.5), 6, math.max(6, vp.Y - h - 6))
	end

	local function fitPillToText(text)
		local tw = math.ceil(#text * 6.8)
		local ok, sz = pcall(function()
			return TextService:GetTextSize(text, 12, ui.Font, Vector2.new(400, 40))
		end)
		if ok and sz and sz.X > 0 then
			tw = math.ceil(sz.X)
		end
		local nw = math.max(44, tw + PAD_X * 2)
		if nw ~= curW and statsPill and statsPill.Parent then
			local prevCenter = statsPill.Position.X.Offset + curW * 0.5
			curW = nw
			statsPill.Size = UDim2.fromOffset(curW, curH)
			local nx, ny = clampPill(prevCenter - curW * 0.5, statsPill.Position.Y.Offset, curW, curH)
			statsPill.Position = UDim2.fromOffset(nx, ny)
		end
	end

	local function readPingMs()
		local okS, val = pcall(function()
			return StatsService.Network.ServerStatsItem["Data Ping"]:GetValue()
		end)
		if okS and type(val) == "number" and val == val then
			return math.max(0, math.floor(val + 0.5))
		end
		local okP, lpPing = pcall(function() return LP:GetNetworkPing() * 1000 end)
		if okP and type(lpPing) == "number" and lpPing == lpPing then
			return math.max(0, math.floor(lpPing + 0.5))
		end
		return 0
	end

	stopFloatingStats = function()
		if statsJob then statsJob:Disconnect(); statsJob = nil end
		for i = #statsConns, 1, -1 do
			pcall(function() statsConns[i]:Disconnect() end)
			statsConns[i] = nil
		end
		if statsGui then pcall(function() statsGui:Destroy() end); statsGui = nil end
		statsPill = nil
		statsLbl = nil
	end

	local function startFloatingStats()
		if statsGui and statsGui.Parent then return end
		stopFloatingStats()
		local parent = ui.GUI and ui.GUI.Parent or LP:FindFirstChildOfClass("PlayerGui")
		if not parent then return end
		local old = parent:FindFirstChild("MOPSI12_Stats")
		if old then pcall(function() old:Destroy() end) end

		statsGui = Instance.new("ScreenGui")
		statsGui.Name = "MOPSI12_Stats"
		statsGui.IgnoreGuiInset = true
		statsGui.ResetOnSpawn = false
		statsGui.DisplayOrder = 15
		statsGui.Parent = parent

		local initText = string.format("-- FPS | %d ms", readPingMs())
		curW = 92
		local vp = getVP()
		local ix = Settings.FloatingStatsPos and Settings.FloatingStatsPos.X or math.floor((vp.X - curW) * 0.5)
		local iy = Settings.FloatingStatsPos and Settings.FloatingStatsPos.Y or 8
		ix, iy = clampPill(ix, iy, curW, curH)

		-- Non-interactive Frame (Active = false) so taps pass STRAIGHT through to buttons underneath!
		statsPill = Instance.new("Frame")
		statsPill.Size = UDim2.fromOffset(curW, curH)
		statsPill.Position = UDim2.fromOffset(ix, iy)
		statsPill.BackgroundColor3 = ui.Palette.Primary
		statsPill.BackgroundTransparency = 0.25
		statsPill.BorderSizePixel = 0
		statsPill.Active = false
		statsPill.Parent = statsGui

		local st = Instance.new("UIStroke")
		st.ApplyStrokeMode = Enum.ApplyStrokeMode.Border
		st.Color = ui.Palette.Accent
		st.Thickness = 1
		st.Transparency = 0.3
		st.Parent = statsPill

		statsLbl = Instance.new("TextLabel")
		statsLbl.Size = UDim2.fromScale(1, 1)
		statsLbl.BackgroundTransparency = 1
		statsLbl.Font = ui.Font
		statsLbl.TextSize = 12
		statsLbl.TextColor3 = ui.Palette.HeaderText
		statsLbl.Text = initText
		statsLbl.Active = false
		statsLbl.Parent = statsPill

		fitPillToText(initText)

		-- Click-through drag: only grabs when NOT hitting a real UI button underneath (gp == false)
		table.insert(statsConns, UserInputService.InputBegan:Connect(function(inp, gp)
			if gp or Hub.Unloaded or not statsPill or not statsPill.Parent then return end
			if inp.UserInputState ~= Enum.UserInputState.Begin then return end
			if inp.UserInputType ~= Enum.UserInputType.MouseButton1 and inp.UserInputType ~= Enum.UserInputType.Touch then return end
			local p = inp.Position
			local ax, ay = statsPill.AbsolutePosition.X, statsPill.AbsolutePosition.Y
			local aw, ah = statsPill.AbsoluteSize.X, statsPill.AbsoluteSize.Y
			if p.X < ax - 4 or p.X > ax + aw + 4 or p.Y < ay - 4 or p.Y > ay + ah + 4 then return end
			local sx, sy = statsPill.Position.X.Offset, statsPill.Position.Y.Offset
			ui:_beginDrag(inp, {
				deadzone = 6,
				immediate = false,
				onMove = function(pos, startMouse)
					if not statsPill or not statsPill.Parent then return end
					local d = pos - startMouse
					local nx, ny = clampPill(sx + d.X, sy + d.Y, curW, curH)
					statsPill.Position = UDim2.fromOffset(nx, ny)
				end,
				onEnd = function(_, started)
					if started and statsPill and statsPill.Parent then
						Settings.FloatingStatsPos = { X = statsPill.Position.X.Offset, Y = statsPill.Position.Y.Offset }
						Hub:SaveConfig()
					end
				end,
			})
		end))

		-- Count frames via lightweight counter, update text & tight width at ~3Hz
		local frames = 0
		local lastT = os.clock()
		local lastTxt = initText
		local fpsConn = RunService.RenderStepped:Connect(function()
			frames = frames + 1
		end)
		table.insert(statsConns, fpsConn)

		statsJob = Scheduler:bind("Heartbeat", "floating_stats", function()
			if Hub.Unloaded or not Settings.FloatingStats or not statsLbl then
				stopFloatingStats()
				return
			end
			local now = os.clock()
			local elapsed = now - lastT
			if elapsed >= 0.35 then
				local fps = math.clamp(math.floor(frames / elapsed + 0.5), 0, 999)
				frames = 0
				lastT = now
				local txt = string.format("%d FPS | %d ms", fps, readPingMs())
				if txt ~= lastTxt then
					lastTxt = txt
					statsLbl.Text = txt
					fitPillToText(txt)
				end
				statsPill.BackgroundColor3 = ui.Palette.Primary
				st.Color = ui.Palette.Accent
				statsLbl.TextColor3 = ui.Palette.HeaderText
				statsLbl.Font = ui.Font
			end
		end, 3)
	end

	function Hub:SyncFloatingStats()
		if self.Unloaded then stopFloatingStats(); return end
		if Settings.FloatingStats == true then startFloatingStats() else stopFloatingStats() end
	end
end

-- ============================================================================
-- 11. Tab 1: Главная (Home)
-- ============================================================================

local HomeTab = win:AddTab({ Title = L("Главная", "Home"), Icon = "home", Lazy = false })

local InfoSec = HomeTab:AddSection(L("О скрипте", "About"))
InfoSec:AddParagraph({
	Title = L("Кодером скрипта является @FAUSTssg", "Script coded by @FAUSTssg"),
	Content = L("Скрипт полностью бесплатный. Все обновления и поддержка только в официальных каналах.", "This script is completely free. Updates and support are only in official channels."),
})
InfoSec:AddParagraph({
	Title = L("Помоги стать лучше!", "Help improve MOPSI!"),
	Content = L("Вы можете предложить свою идею для MOPSI-Hub в Telegram или Discord.", "You can suggest ideas for MOPSI-Hub in Telegram or Discord."),
})
InfoSec:AddCollapsible({
	Title = L("Список изменений (v12)", "Changelog (v12)"),
	DefaultOpen = false,
	Items = isRu() and {
		"- Новая база ядра с 0 активных RunService-циклов в простое",
		"- Новый интерфейс Musaget Ui v1.5 без анимаций и лагов",
		"- 3 настраиваемых цвета (Primary / Secondary / Accent) через HSV-пикер",
		"- Сетка разделов 1 / 2 / 3 колонки и плавный ресайз",
		"- Плавающие перетаскиваемые хоткеи избранного с подсветкой акцентом",
		"- Иконки rbxassetid вместо эмодзи и юникода",
		"- Виртуализация Dropdown и List (работает на 1000+ элементов)",
		"- Чистая выгрузка с полным удалением всех соединений",
	} or {
		"- Fresh core with 0 active RunService connections at idle",
		"- New Musaget Ui v1.5 with zero animations and minimal overhead",
		"- 3 customizable colors (Primary / Secondary / Accent) via HSV picker",
		"- Adaptive 1 / 2 / 3 column layout and zero-jank resize",
		"- Floating draggable/resizable favorite hotkey cards with accent glow",
		"- Native rbxassetid icons instead of emoji/unicode",
		"- Virtualized Dropdown and List (smooth at 1000+ items)",
		"- Clean unload removing all connections and registries",
	},
})

local StatusSec = HomeTab:AddSection(L("Статус и баннер", "Status & Banner"))
bannerImgCtrl = StatusSec:AddImage({ Title = "MOPSI-Hub", Image = "", Height = 110 })
local featStatus = StatusSec:AddStatus({ Title = L("Функции", "Features"), Text = "0/0", State = "ok" })
local schedStatus = StatusSec:AddStatus({ Title = L("Циклы (RunService)", "Loops (RunService)"), Text = "0", State = "ok" })
local themeStatus = StatusSec:AddStatus({ Title = L("Тема", "Theme"), Text = ui.ThemeName, State = "info" })
StatusSec:AddButton({
	Title = L("Обновить статус", "Refresh Status"),
	Callback = function()
		local ld, tot = ui:GetFeatureCount()
		featStatus:SetStatus(tostring(ld) .. "/" .. tostring(tot), "ok")
		schedStatus:SetStatus(tostring(Scheduler:activeCount()) .. " (" .. tostring(Scheduler:activeConns()) .. " conn)", "ok")
		themeStatus:SetStatus(ui.ThemeName, "info")
	end,
})

local SocialSec = HomeTab:AddSection(L("Следите за обновлениями!", "Follow Updates!"))
SocialSec:AddButton({
	Title = "Telegram: @mopsihub",
	Description = "t.me/mopsihub",
	Callback = function()
		if setClip("https://t.me/mopsihub") then
			notify(L("Успех", "Success"), L("Ссылка на Telegram скопирована!", "Telegram link copied!"), "ok")
		else
			notify(L("Ошибка", "Error"), L("Буфер обмена недоступен", "Clipboard unavailable"), "err")
		end
	end,
})
SocialSec:AddButton({
	Title = "Discord: MOPSI-Hub",
	Description = "discord.gg/utfmMpSwj",
	Callback = function()
		if setClip("https://discord.gg/utfmMpSwj") then
			notify(L("Успех", "Success"), L("Ссылка на Discord скопирована!", "Discord link copied!"), "ok")
		else
			notify(L("Ошибка", "Error"), L("Буфер обмена недоступен", "Clipboard unavailable"), "err")
		end
	end,
})

-- ============================================================================
-- 12. Tab 2: Избранное (Favorites)
-- ============================================================================

local FavTab = win:AddTab({ Title = L("Избранное", "Favorites"), Icon = "star", IsFavorites = true })

local FavSec = FavTab:AddSection(L("Избранные функции", "Favorite Features"))
FavSec:AddParagraph({
	Title = L("Подсказка", "Tip"),
	Content = L(
		"Нажмите на звезду у функции, чтобы добавить её сюда (хоткей на экране НЕ включается сам). Включите хоткей кнопкой HK справа от функции. Нажмите на звезду здесь, чтобы убрать функцию и её хоткей.",
		"Click the star on a feature to pin it here (no floating hotkey spawns automatically). Toggle its floating hotkey with the HK button. Click the star here to remove both."
	),
})

local FavCtrlSec = FavTab:AddSection(L("Управление", "Controls"))
local showHotkeysSetToggle = nil
local showHotkeysFavToggle = FavCtrlSec:AddToggle({
	Title = L("Показывать плавающие хоткеи", "Show Floating Hotkeys"),
	Default = Settings.HideHotkeys ~= true,
	Callback = function(v)
		Settings.HideHotkeys = not (v == true)
		ui:SetHideHotkeys(Settings.HideHotkeys)
		if showHotkeysSetToggle then showHotkeysSetToggle:SetValue(v == true, true) end
		Hub:SaveConfig()
	end,
})
FavCtrlSec:AddButton({
	Title = L("Очистить всё избранное", "Clear All Favorites"),
	Callback = function()
		local copy = ui:GetFavorites()
		for i = 1, #copy do ui:ToggleFavorite(copy[i]) end
		notify(L("Избранное", "Favorites"), L("Список избранного очищен", "Favorites cleared"), "info")
	end,
})

-- ============================================================================
-- 13. Tab 3: Троллинг (Trolling)
-- ============================================================================

local TrollTab = win:AddTab({ Title = L("Троллинг", "Trolling"), Icon = "skull" })

do
	local function getTargetHighlightColor()
		return rgbArrToColor3(Settings.TargetHighlightColor, Color3.fromRGB(255, 215, 0))
	end

	local function destroyTargetHighlight()
		if Hub._targetHighlight then
			pcall(function() Hub._targetHighlight:Destroy() end)
			Hub._targetHighlight = nil
		end
	end

	local function attachTargetHighlight(char)
		destroyTargetHighlight()
		if Hub.Unloaded or Settings.TargetHighlight == false or not char or not char.Parent then return end
		local hl = Instance.new("Highlight")
		hl.Name = "MOPSI12_TargetHL"
		hl.FillColor = getTargetHighlightColor()
		hl.FillTransparency = 0.5
		hl.OutlineColor = Color3.new(0, 0, 0)
		hl.OutlineTransparency = 0
		hl.Adornee = char
		hl.Parent = char
		Hub._targetHighlight = hl
	end

	function Hub.setTargetHighlight(plr)
		if Hub._targetCharConn then
			pcall(function() Hub._targetCharConn:Disconnect() end)
			Hub._targetCharConn = nil
		end
		destroyTargetHighlight()
		Hub._targetPlayer = (plr and plr.Parent) and plr or nil
		if not Hub._targetPlayer then return end
		local target = Hub._targetPlayer
		Hub._targetCharConn = target.CharacterAdded:Connect(function(newChar)
			if Hub.Unloaded or Hub._targetPlayer ~= target then return end
			attachTargetHighlight(newChar)
		end)
		if target.Character then attachTargetHighlight(target.Character) end
	end

	function Hub.updateTargetHighlightColor()
		if Hub._targetHighlight and Hub._targetHighlight.Parent then
			Hub._targetHighlight.FillColor = getTargetHighlightColor()
		end
	end

	CoreScope:addConn(Players.PlayerRemoving:Connect(function(plr)
		if Hub._targetPlayer == plr then Hub.setTargetHighlight(nil) end
	end))
	CoreScope:addFn(function()
		if Hub._targetCharConn then
			pcall(function() Hub._targetCharConn:Disconnect() end)
			Hub._targetCharConn = nil
		end
		destroyTargetHighlight()
		Hub._targetPlayer = nil
	end)

	-- Section 1: Выбор цели
	local TargetSec = TrollTab:AddSection(L("Выбор цели", "Target Selection"))
	local targetDD = TargetSec:AddDropdown({
		Title = L("Выберите игрока", "Select Player"),
		Options = Hub.Cache.PlayerLabels,
		Default = "",
		Searchable = true,
		Callback = function(label)
			local plr = Hub.parsePlayerFromLabel(label)
			Hub.setTargetHighlight(plr)
		end,
	})
	table.insert(Hub._playerListeners, function(labels)
		if targetDD then targetDD:SetOptions(labels) end
	end)

	TargetSec:AddButton({
		Title = L("Обновить список игроков", "Refresh Player List"),
		Callback = function()
			rebuildPlayerLabels()
			notify(L("Игроки", "Players"), L("Список обновлён: ", "List refreshed: ") .. tostring(#Hub.Cache.PlayerLabels), "info", 2)
		end,
	})
	TargetSec:AddToggle({
		Title = L("Подсветка цели", "Target Highlight"),
		Default = Settings.TargetHighlight ~= false,
		Callback = function(v)
			Settings.TargetHighlight = v == true
			Hub.setTargetHighlight(Hub._targetPlayer)
			Hub:SaveConfig()
		end,
	})
	TargetSec:AddColorPicker({
		Title = L("Цвет подсветки цели", "Target Highlight Color"),
		Default = getTargetHighlightColor(),
		LiveUpdate = true,
		Callback = function(col)
			Settings.TargetHighlightColor = color3ToRgbArr(col)
			Hub.updateTargetHighlightColor()
			Hub:SaveConfig()
		end,
	})

	-- Section 2: Действия
	local ActSec = TrollTab:AddSection(L("Действия", "Actions"))
	ActSec:AddButton({
		Title = L("Телепорт", "Teleport"),
		Callback = function()
			local target = Hub._targetPlayer
			if not target or not target.Parent then
				notify(L("Ошибка", "Error"), L("Игрок не выбран", "No player selected"), "err")
				return
			end
			local tHrp = target.Character and target.Character:FindFirstChild("HumanoidRootPart")
			local myHrp = Hub.getActiveHRP()
			if not tHrp or not myHrp then
				notify(L("Ошибка", "Error"), L("HumanoidRootPart не найден", "HumanoidRootPart not found"), "err")
				return
			end
			myHrp.CFrame = tHrp.CFrame
			notify(L("Успех", "Success"), L("Телепортирован к @", "Teleported to @") .. target.Name, "ok", 2.5)
		end,
	})
	ActSec:AddButton({
		Title = L("Осмотреть", "Inspect"),
		Callback = function()
			local target = Hub._targetPlayer
			if not target or not target.Parent then
				notify(L("Ошибка", "Error"), L("Игрок не выбран", "No player selected"), "err")
				return
			end
			pcall(function()
				GuiService:CloseInspectMenu()
				GuiService:InspectPlayerFromUserId(target.UserId)
			end)
			notify(L("Осмотр", "Inspect"), "@" .. target.Name, "info", 2)
		end,
	})

	-- Spectate (zero Lighting markers, 10Hz Scheduler)
	local spectateJob = nil
	local spectateName = ""
	local spectateFeat = nil
	local function stopSpectate(silent)
		if spectateFeat then spectateFeat.active = false end
		if spectateJob then spectateJob:Disconnect(); spectateJob = nil end
		local cam = Hub.Cache.Camera or workspace.CurrentCamera
		local hum = Hub.getActiveHum()
		if cam and (hum or Hub.getActiveChar()) then
			cam.CameraSubject = hum or Hub.getActiveChar()
		end
		if not silent and spectateName ~= "" then
			notify(L("Наблюдение", "Spectate"), L("Остановлено: ", "Stopped: ") .. spectateName, "info", 2)
		end
		spectateName = ""
	end
	spectateFeat = Hub.registerFeature("spectate", function() stopSpectate(true) end)

	ActSec:AddToggle({
		Title = L("Наблюдать", "Spectate"),
		Default = false,
		Callback = function(on)
			if not on then stopSpectate(false); return end
			local target = Hub._targetPlayer
			if not target or not target.Parent or not target.Character then
				notify(L("Ошибка", "Error"), L("Игрок не найден", "Player not found"), "err")
				return
			end
			stopSpectate(true)
			spectateFeat.active = true
			spectateName = target.DisplayName .. " (@" .. target.Name .. ")"
			local cam = Hub.Cache.Camera or workspace.CurrentCamera
			if cam then
				cam.CameraSubject = target.Character:FindFirstChildOfClass("Humanoid") or target.Character
			end
			spectateJob = Scheduler:bind("Heartbeat", "spectate", function()
				if Hub.Unloaded or not target or not target.Parent then
					stopSpectate(false)
					return
				end
				local c = Hub.Cache.Camera or workspace.CurrentCamera
				if c and target.Character then
					local subj = target.Character:FindFirstChildOfClass("Humanoid") or target.Character
					if c.CameraSubject ~= subj then c.CameraSubject = subj end
				end
			end, 10)
			notify(L("Наблюдение", "Spectate"), spectateName, "ok", 2.5)
		end,
	})

	-- Hitbox Expander (12Hz Scheduler, Hub.Cache.Players, O(1) wlSet)
	local hitboxJob = nil
	local savedHitboxes = {}
	local hitboxFeat = nil

	local function restoreHbPart(part)
		local orig = savedHitboxes[part]
		if orig and part and part.Parent then
			pcall(function()
				part.Size = orig.Size
				part.Transparency = orig.Transparency
				part.Material = orig.Material
				part.Color = orig.Color
				part.CanCollide = orig.CanCollide
				part.Massless = orig.Massless
			end)
		end
		savedHitboxes[part] = nil
	end

	local function restoreAllHitboxes()
		for part in pairs(savedHitboxes) do restoreHbPart(part) end
		table.clear(savedHitboxes)
	end

	local function stopHitbox()
		if hitboxFeat then hitboxFeat.active = false end
		if hitboxJob then hitboxJob:Disconnect(); hitboxJob = nil end
		restoreAllHitboxes()
	end
	hitboxFeat = Hub.registerFeature("hitbox_expander", stopHitbox)

	ActSec:AddToggle({
		Title = "Hitbox Expander",
		Default = false,
		Callback = function(on)
			if not on then stopHitbox(); return end
			stopHitbox()
			hitboxFeat.active = true
			local activeParts = {}
			hitboxJob = Scheduler:bind("Heartbeat", "hitbox_expander", function()
				if Hub.Unloaded or not hitboxFeat.active then stopHitbox(); return end
				table.clear(activeParts)
				local targetName = (Settings.HitboxPart == "Head") and "Head" or "HumanoidRootPart"
				local sz = math.max(0.1, tonumber(Settings.HitboxSize) or 10)
				local trans = math.clamp((tonumber(Settings.HitboxTransparency) or 70) / 100, 0, 1)
				local szVec = Vector3.new(sz, sz, sz)
				local hbCol = Color3.fromRGB(255, 80, 80)
				for plr, info in pairs(Hub.Cache.Players) do
					if plr ~= LP and plr.Parent and not Hub._wlSet[info.name] and info.char and info.hum and info.hum.Health > 0 then
						local part = (targetName == "HumanoidRootPart") and info.hrp or info.char:FindFirstChild("Head")
						if part and part:IsA("BasePart") and part.Parent then
							activeParts[part] = true
							if not savedHitboxes[part] then
								savedHitboxes[part] = {
									Size = part.Size,
									Transparency = part.Transparency,
									Material = part.Material,
									Color = part.Color,
									CanCollide = part.CanCollide,
									Massless = part.Massless,
								}
							end
							part.Size = szVec
							part.Transparency = trans
							part.Material = Enum.Material.Neon
							part.Color = hbCol
							part.CanCollide = false
							part.Massless = true
						end
					end
				end
				for part in pairs(savedHitboxes) do
					if not activeParts[part] then restoreHbPart(part) end
				end
			end, 12)
		end,
	})

	local hbSizeSlider = ActSec:AddSlider({
		Title = L("Размер хитбокса", "Hitbox Size"),
		Min = 2, Max = 30, Step = 1,
		Default = math.clamp(tonumber(Settings.HitboxSize) or 10, 2, 30),
		Callback = function(v)
			Settings.HitboxSize = v
			Hub:SaveConfig()
		end,
	})
	ActSec:AddInput({
		Title = L("Ввести размер хитбокса", "Enter Hitbox Size"),
		Placeholder = L("Число", "Number"),
		Numeric = true,
		ClearOnSubmit = true,
		Callback = function(raw)
			local n = tonumber(raw)
			if n and n > 0 then
				Settings.HitboxSize = n
				hbSizeSlider:SetValue(math.clamp(n, 2, 30), true)
				Hub:SaveConfig()
			end
		end,
	})
	ActSec:AddSlider({
		Title = L("Прозрачность хитбокса", "Hitbox Transparency"),
		Min = 0, Max = 100, Step = 5,
		Default = math.clamp(tonumber(Settings.HitboxTransparency) or 70, 0, 100),
		Suffix = "%",
		Callback = function(v)
			Settings.HitboxTransparency = v
			Hub:SaveConfig()
		end,
	})
	ActSec:AddDropdown({
		Title = L("Часть хитбокса", "Hitbox Part"),
		Options = { "HumanoidRootPart", "Head" },
		Default = (Settings.HitboxPart == "Head") and "Head" or "HumanoidRootPart",
		Callback = function(pick)
			if pick == "HumanoidRootPart" or pick == "Head" then
				Settings.HitboxPart = pick
				restoreAllHitboxes()
				Hub:SaveConfig()
			end
		end,
	})

	-- Follow (Scheduler)
	local followJob = nil
	local followFeat = Hub.registerFeature("follow", function()
		if followJob then followJob:Disconnect(); followJob = nil end
	end)
	ActSec:AddToggle({
		Title = L("Следовать", "Follow"),
		Default = false,
		Callback = function(on)
			if followJob then followJob:Disconnect(); followJob = nil end
			followFeat.active = on == true
			if not on then return end
			followJob = Scheduler:bind("Heartbeat", "follow", function()
				local target = Hub._targetPlayer
				local tHrp = target and target.Parent and target.Character and target.Character:FindFirstChild("HumanoidRootPart")
				local myHrp = Hub.getActiveHRP()
				if tHrp and myHrp then myHrp.CFrame = tHrp.CFrame end
			end)
		end,
	})

	-- Section 3: Fling
	local FlingSec = TrollTab:AddSection("Fling")

	local function getSafeMinY()
		local fpdh = workspace.FallenPartsDestroyHeight
		return ((type(fpdh) == "number" and fpdh == fpdh) and fpdh or -500) + 15
	end

	local function flingPlayer(target, silent)
		if Hub.Unloaded or not target or not target.Parent or target == LP then return end
		if Hub._wlSet[target.Name] then
			if not silent then notify(L("Отказ", "Blocked"), L("Игрок в белом списке", "Player is whitelisted"), "warn") end
			return
		end
		local char = LP.Character
		local hum = char and char:FindFirstChildOfClass("Humanoid")
		local hrp = hum and hum.RootPart
		local tChar = target.Character
		if not char or not hum or not hrp or not tChar then return end
		local tHum = tChar:FindFirstChildOfClass("Humanoid")
		local tHrp = tHum and tHum.RootPart
		local tHead = tChar:FindFirstChild("Head")
		local acc = tChar:FindFirstChildOfClass("Accessory")
		local tHandle = acc and acc:FindFirstChild("Handle")
		if tHum and tHum.Sit then
			if not silent then notify(L("Ошибка", "Error"), L("Цель сидит", "Target is sitting"), "err") end
			return
		end
		local targetPart = nil
		if tHrp and tHead then
			targetPart = ((tHrp.Position - tHead.Position).Magnitude > 5) and tHead or tHrp
		else
			targetPart = tHrp or tHead or tHandle
		end
		if not targetPart then
			if not silent then notify(L("Ошибка", "Error"), L("У цели нет подходящей части", "Target missing root/head"), "err") end
			return
		end

		local savedFPDH = Hub.Cache.Orig.FPDH
		if savedFPDH == nil then savedFPDH = workspace.FallenPartsDestroyHeight end
		local oldPos = hrp.Velocity.Magnitude < 50 and hrp.CFrame or (Hub._flingOldPos or hrp.CFrame)
		Hub._flingOldPos = oldPos
		Hub.activeFlingTarget = target
		local cam = Hub.Cache.Camera or workspace.CurrentCamera
		local bv = nil

		local function setPos(part, offsetCF, angleCF)
			if not hrp or not hrp.Parent or not part or not part.Parent then return end
			local cf = CFrame.new(part.Position) * offsetCF * angleCF
			hrp.CFrame = cf
			if char.Parent then pcall(function() char:SetPrimaryPartCFrame(cf) end) end
			local lv = Vector3.new(90000000, 900000000, 90000000)
			local av = Vector3.new(900000000, 900000000, 900000000)
			hrp.Velocity = lv
			hrp.RotVelocity = av
			pcall(function()
				hrp.AssemblyLinearVelocity = lv
				hrp.AssemblyAngularVelocity = av
			end)
		end

		local ok, err = pcall(function()
			if cam then cam.CameraSubject = targetPart end
			workspace.FallenPartsDestroyHeight = 0 / 0
			bv = Instance.new("BodyVelocity")
			bv.Name = "MOPSI12_FlingBV"
			bv.Velocity = Vector3.new(900000000, 900000000, 900000000)
			bv.MaxForce = Vector3.new(math.huge, math.huge, math.huge)
			bv.Parent = hrp
			hum:SetStateEnabled(Enum.HumanoidStateType.Seated, false)

			local t0 = os.clock()
			local ang = 0
			repeat
				if Hub.Unloaded or not hrp.Parent or not hum.Parent or hum.Health <= 0 then break end
				if not targetPart.Parent or targetPart.Parent ~= tChar or target.Character ~= tChar or not target.Parent then break end
				local spd = targetPart.Velocity.Magnitude
				local md = tHum and tHum.MoveDirection or Vector3.zero
				if spd < 50 then
					ang = ang + 100
					local r = math.rad(ang)
					local lead = md * (spd / 1.25)
					setPos(targetPart, CFrame.new(0, 1.5, 0) + lead, CFrame.Angles(r, 0, 0)); task.wait()
					setPos(targetPart, CFrame.new(0, -1.5, 0) + lead, CFrame.Angles(r, 0, 0)); task.wait()
					setPos(targetPart, CFrame.new(2.25, 1.5, -2.25) + lead, CFrame.Angles(r, 0, 0)); task.wait()
					setPos(targetPart, CFrame.new(-2.25, -1.5, 2.25) + lead, CFrame.Angles(r, 0, 0)); task.wait()
				else
					local ws = tHum and tHum.WalkSpeed or 16
					setPos(targetPart, CFrame.new(0, 1.5, ws), CFrame.Angles(math.rad(90), 0, 0)); task.wait()
					setPos(targetPart, CFrame.new(0, -1.5, -ws), CFrame.Angles(0, 0, 0)); task.wait()
					setPos(targetPart, CFrame.new(0, 1.5, spd / 1.25), CFrame.Angles(math.rad(90), 0, 0)); task.wait()
					setPos(targetPart, CFrame.new(0, -1.5, -spd / 1.25), CFrame.Angles(0, 0, 0)); task.wait()
				end
			until targetPart.Velocity.Magnitude > 500 or (tHum and tHum.Sit) or (os.clock() - t0) > 2
		end)

		if bv then pcall(function() bv:Destroy() end) end
		pcall(function() hum:SetStateEnabled(Enum.HumanoidStateType.Seated, true) end)
		if cam and hum.Parent then cam.CameraSubject = hum end

		local parts = {}
		if char.Parent then
			for _, ch in ipairs(char:GetChildren()) do
				if ch:IsA("BasePart") then table.insert(parts, ch) end
			end
		end
		local rt0 = os.clock()
		repeat
			if Hub.Unloaded or not hrp.Parent or not hum.Parent or hum.Health <= 0 then break end
			local backCF = oldPos * CFrame.new(0, 0.5, 0)
			hrp.CFrame = backCF
			if char.Parent then pcall(function() char:SetPrimaryPartCFrame(backCF) end) end
			pcall(function() hum:ChangeState(Enum.HumanoidStateType.GettingUp) end)
			for i = 1, #parts do zeroPartVel(parts[i]) end
			task.wait()
		until (hrp.Position - oldPos.Position).Magnitude < 25 or (os.clock() - rt0) > 2.2

		workspace.FallenPartsDestroyHeight = savedFPDH
		if Hub.activeFlingTarget == target then Hub.activeFlingTarget = nil end
		if not ok then warn("[MOPSI-Hub] Fling error: " .. tostring(err)) end
	end
	Hub.flingPlayer = flingPlayer

	FlingSec:AddButton({
		Title = L("Fling (Выбранный)", "Fling (Selected)"),
		Callback = function()
			if Hub._targetPlayer and Hub._targetPlayer.Parent then
				task.spawn(flingPlayer, Hub._targetPlayer, false)
			else
				notify(L("Ошибка", "Error"), L("Игрок не выбран", "No player selected"), "err")
			end
		end,
	})

	local flingAllBusy = false
	FlingSec:AddButton({
		Title = "Fling All",
		Callback = function()
			if flingAllBusy then return end
			flingAllBusy = true
			task.spawn(function()
				local targets = {}
				for plr, info in pairs(Hub.Cache.Players) do
					if plr ~= LP and plr.Parent and not Hub._wlSet[info.name] and info.hrp and info.hum and info.hum.Health > 0 and not info.hum.Sit then
						table.insert(targets, plr)
					end
				end
				for i = 1, #targets do
					if Hub.Unloaded then break end
					flingPlayer(targets[i], true)
				end
				flingAllBusy = false
			end)
		end,
	})

	local loopFlingOn = false
	local loopFlingToken = 0
	local loopFlingFeat = Hub.registerFeature("loop_fling_all", function()
		loopFlingOn = false
		loopFlingToken = loopFlingToken + 1
	end)
	FlingSec:AddToggle({
		Title = "Loop Fling All",
		Default = false,
		Callback = function(on)
			loopFlingOn = on == true
			loopFlingFeat.active = loopFlingOn
			loopFlingToken = loopFlingToken + 1
			local myToken = loopFlingToken
			if not loopFlingOn then return end
			task.spawn(function()
				while loopFlingOn and loopFlingToken == myToken and not Hub.Unloaded do
					local targets = {}
					for plr, info in pairs(Hub.Cache.Players) do
						if plr ~= LP and plr.Parent and not Hub._wlSet[info.name] and info.hrp and info.hum and info.hum.Health > 0 and not info.hum.Sit then
							table.insert(targets, plr)
						end
					end
					for i = 1, #targets do
						if not loopFlingOn or loopFlingToken ~= myToken or Hub.Unloaded then break end
						flingPlayer(targets[i], true)
					end
					task.wait(0.5)
				end
			end)
		end,
	})

	-- Walk-Fling v1 & v2 (cached BasePart list, mutual exclusion, clean recovery)
	local wfMode = nil -- nil | "v1" | "v2"
	local wfToken = 0
	local wfSafeCF = nil
	local wfRecJob = nil
	local wfPartsCache = {}
	local wfCachedChar = nil
	local wfToggle1, wfToggle2

	local function getCharParts(char)
		if char ~= wfCachedChar then
			wfCachedChar = char
			table.clear(wfPartsCache)
			if char then
				for _, d in ipairs(char:GetDescendants()) do
					if d:IsA("BasePart") then table.insert(wfPartsCache, d) end
				end
			end
		end
		return wfPartsCache
	end

	local function zeroCharVel(char)
		local list = getCharParts(char)
		for i = 1, #list do
			local p = list[i]
			if p.Parent then zeroPartVel(p) end
		end
	end

	local function clampSafePos(hrp)
		if not hrp or not wfSafeCF then return end
		local pos = hrp.Position
		if pos ~= pos or pos.Y <= getSafeMinY() or math.abs(pos.Y) >= 50000 or (pos - wfSafeCF.Position).Magnitude > 250 then
			hrp.CFrame = wfSafeCF
		end
	end

	local function recoverWalkFling(tok)
		if wfRecJob then wfRecJob:Disconnect(); wfRecJob = nil end
		local char = LP.Character
		local hrp = char and char:FindFirstChild("HumanoidRootPart")
		local hum = char and char:FindFirstChildOfClass("Humanoid")
		zeroCharVel(char)
		clampSafePos(hrp)
		if hum then
			hum.PlatformStand = false
			local st = hum:GetState()
			if st == Enum.HumanoidStateType.StrafingNoPhysics or st == Enum.HumanoidStateType.Physics then
				pcall(function() hum:ChangeState(Enum.HumanoidStateType.Running) end)
			end
		end
		local ticks = 3
		wfRecJob = Scheduler:bind("Stepped", "walkfling_recover", function()
			if wfMode ~= nil or wfToken ~= tok or ticks <= 0 then
				if wfRecJob then wfRecJob:Disconnect(); wfRecJob = nil end
				return
			end
			ticks = ticks - 1
			local c2 = LP.Character
			local h2 = c2 and c2:FindFirstChild("HumanoidRootPart")
			local hm2 = c2 and c2:FindFirstChildOfClass("Humanoid")
			if not c2 or not h2 or not hm2 or hm2.Health <= 0 then
				if wfRecJob then wfRecJob:Disconnect(); wfRecJob = nil end
				return
			end
			zeroCharVel(c2)
			clampSafePos(h2)
		end)
	end

	local wfFeat = Hub.registerFeature("walk_fling", function()
		wfMode = nil
		wfToken = wfToken + 1
		recoverWalkFling(wfToken)
	end)

	local function startWalkFling(mode)
		if wfRecJob then wfRecJob:Disconnect(); wfRecJob = nil end
		wfMode = mode
		wfFeat.active = true
		wfToken = wfToken + 1
		local myTok = wfToken
		wfCachedChar = nil
		local c0 = LP.Character
		local h0 = c0 and c0:FindFirstChild("HumanoidRootPart")
		if h0 then wfSafeCF = h0.CFrame end

		task.spawn(function()
			local nudge = 0.1
			while wfMode == mode and wfToken == myTok and not Hub.Unloaded do
				RunService.Heartbeat:Wait()
				if wfMode ~= mode or wfToken ~= myTok or Hub.Unloaded then break end
				local char = LP.Character
				local hrp = char and char:FindFirstChild("HumanoidRootPart")
				local hum = char and char:FindFirstChildOfClass("Humanoid")
				if hrp and hum and hum.Health > 0 then
					local origV = hrp.AssemblyLinearVelocity or hrp.Velocity
					if origV ~= origV or origV.Magnitude > 150 then origV = Vector3.zero end
					local torso = (mode == "v2") and (char:FindFirstChild("UpperTorso") or char:FindFirstChild("Torso")) or nil
					local flingV = (mode == "v2")
						and Vector3.new(origV.X * 150, 350000, origV.Z * 150)
						or (origV * 10000 + Vector3.new(0, 10000, 0))
					hrp.Velocity = flingV
					pcall(function()
						hrp.AssemblyLinearVelocity = flingV
						if torso and torso:IsA("BasePart") then
							torso.AssemblyLinearVelocity = flingV
							torso.Velocity = flingV
						end
					end)
					RunService.RenderStepped:Wait()
					if wfMode ~= mode or wfToken ~= myTok or Hub.Unloaded then zeroCharVel(char); break end
					if hrp.Parent then
						hrp.Velocity = origV
						pcall(function()
							hrp.AssemblyLinearVelocity = origV
							if torso and torso.Parent then
								torso.AssemblyLinearVelocity = origV
								torso.Velocity = origV
							end
						end)
						local pos = hrp.Position
						if pos == pos and pos.Y > getSafeMinY() and math.abs(pos.Y) < 50000 and origV.Magnitude < 120 then
							wfSafeCF = hrp.CFrame
						end
					end
					RunService.Stepped:Wait()
					if wfMode ~= mode or wfToken ~= myTok or Hub.Unloaded then zeroCharVel(char); break end
					if hrp.Parent and hum.Parent and hum.FloorMaterial ~= Enum.Material.Air and math.abs(hrp.Velocity.Y) < 2 then
						local nv = origV + Vector3.new(0, nudge, 0)
						hrp.Velocity = nv
						pcall(function() hrp.AssemblyLinearVelocity = nv end)
						nudge = -nudge
					end
				end
			end
			if wfMode == nil and wfToken == myTok then recoverWalkFling(myTok) end
		end)
	end

	wfToggle1 = FlingSec:AddToggle({
		Title = "Walk-Fling",
		Default = false,
		Callback = function(on)
			if on then
				if wfMode == "v2" and wfToggle2 then wfToggle2:SetValue(false, true) end
				startWalkFling("v1")
			elseif wfMode == "v1" then
				wfMode = nil
				wfFeat.active = false
				wfToken = wfToken + 1
				recoverWalkFling(wfToken)
			end
		end,
	})
	wfToggle2 = FlingSec:AddToggle({
		Title = "Walk-Fling v2",
		Default = false,
		Callback = function(on)
			if on then
				if wfMode == "v1" and wfToggle1 then wfToggle1:SetValue(false, true) end
				startWalkFling("v2")
			elseif wfMode == "v2" then
				wfMode = nil
				wfFeat.active = false
				wfToken = wfToken + 1
				recoverWalkFling(wfToken)
			end
		end,
	})

	-- Section 4: Орбита
	local OrbitSec = TrollTab:AddSection(L("Орбита", "Orbit"))
	local orbitJob = nil
	local orbitFeat = Hub.registerFeature("orbit", function()
		if orbitJob then orbitJob:Disconnect(); orbitJob = nil end
	end)
	OrbitSec:AddToggle({
		Title = L("Орбита", "Orbit"),
		Default = false,
		Callback = function(on)
			if orbitJob then orbitJob:Disconnect(); orbitJob = nil end
			orbitFeat.active = on == true
			if not on then return end
			local angle = 0
			orbitJob = Scheduler:bind("Heartbeat", "orbit", function(dt)
				local target = Hub._targetPlayer
				local tHrp = target and target.Parent and target.Character and target.Character:FindFirstChild("HumanoidRootPart")
				local myHrp = Hub.getActiveHRP()
				if tHrp and myHrp then
					angle = angle + ((tonumber(Settings.OrbitSpeed) or 5) * 0.6) * (dt or 0.016)
					local r = tonumber(Settings.OrbitRadius) or 5
					local pos = tHrp.Position + Vector3.new(math.cos(angle) * r, 0, math.sin(angle) * r)
					myHrp.CFrame = CFrame.new(pos, tHrp.Position)
				end
			end)
		end,
	})
	local orbRadSlider = OrbitSec:AddSlider({
		Title = L("Радиус орбиты", "Orbit Radius"),
		Min = 1, Max = 50, Step = 1,
		Default = math.clamp(tonumber(Settings.OrbitRadius) or 5, 1, 50),
		Callback = function(v) Settings.OrbitRadius = v; Hub:SaveConfig() end,
	})
	OrbitSec:AddInput({
		Title = L("Ввести радиус", "Enter Radius"),
		Placeholder = L("Число", "Number"),
		Numeric = true, ClearOnSubmit = true,
		Callback = function(raw)
			local n = tonumber(raw)
			if n then Settings.OrbitRadius = n; orbRadSlider:SetValue(math.clamp(n, 1, 50), true); Hub:SaveConfig() end
		end,
	})
	local orbSpdSlider = OrbitSec:AddSlider({
		Title = L("Скорость орбиты", "Orbit Speed"),
		Min = 0, Max = 50, Step = 1,
		Default = math.clamp(tonumber(Settings.OrbitSpeed) or 5, 0, 50),
		Callback = function(v) Settings.OrbitSpeed = v; Hub:SaveConfig() end,
	})
	OrbitSec:AddInput({
		Title = L("Ввести скорость", "Enter Speed"),
		Placeholder = L("Число", "Number"),
		Numeric = true, ClearOnSubmit = true,
		Callback = function(raw)
			local n = tonumber(raw)
			if n then Settings.OrbitSpeed = n; orbSpdSlider:SetValue(math.clamp(n, 0, 50), true); Hub:SaveConfig() end
		end,
	})

	-- Section 5: Взаимодействие (R15) — non-explicit only
	local myChar = LP.Character
	if myChar and myChar:FindFirstChild("UpperTorso") then
		local IntSec = TrollTab:AddSection(L("Взаимодействие (R15)", "Interaction (R15)"))
		local annoyJob = nil
		local annoyTrack = nil
		local function stopAnnoy()
			if annoyJob then annoyJob:Disconnect(); annoyJob = nil end
			if annoyTrack then
				pcall(function() annoyTrack:Stop(); annoyTrack:Destroy() end)
				annoyTrack = nil
			end
		end
		local annoyFeat = Hub.registerFeature("annoy", stopAnnoy)
		IntSec:AddToggle({
			Title = L("Раздражать", "Annoy"),
			Default = false,
			Callback = function(on)
				stopAnnoy()
				annoyFeat.active = on == true
				if not on then return end
				local hum = Hub.getActiveHum()
				local animator = hum and (hum:FindFirstChild("Animator") or hum)
				if animator then
					pcall(function()
						local anim = Instance.new("Animation")
						anim.AnimationId = "rbxassetid://10370346995"
						annoyTrack = animator:LoadAnimation(anim)
						anim:Destroy()
						annoyTrack.Looped = true
						annoyTrack:Play()
						annoyTrack:AdjustSpeed(100)
					end)
				end
				annoyJob = Scheduler:bind("Heartbeat", "annoy", function()
					local target = Hub._targetPlayer
					local tHrp = target and target.Parent and target.Character and target.Character:FindFirstChild("HumanoidRootPart")
					local myHrp = Hub.getActiveHRP()
					if tHrp and myHrp then myHrp.CFrame = tHrp.CFrame end
				end)
			end,
		})

		local stalkJob = nil
		local stalkTrack = nil
		local function stopStalk()
			if stalkJob then stalkJob:Disconnect(); stalkJob = nil end
			if stalkTrack then
				pcall(function() stalkTrack:Stop(); stalkTrack:Destroy() end)
				stalkTrack = nil
			end
		end
		local stalkFeat = Hub.registerFeature("stalk", stopStalk)
		IntSec:AddToggle({
			Title = L("Преследовать", "Follow at Distance"),
			Default = false,
			Callback = function(on)
				stopStalk()
				stalkFeat.active = on == true
				if not on then return end
				local target = Hub._targetPlayer
				if not target or not target.Parent or not target.Character then
					notify(L("Ошибка", "Error"), L("Игрок не выбран", "No player selected"), "err")
				end
				local hum = Hub.getActiveHum()
				local animator = hum and (hum:FindFirstChild("Animator") or hum)
				if animator then
					pcall(function()
						local anim = Instance.new("Animation")
						anim.AnimationId = "rbxassetid://10147815602"
						stalkTrack = animator:LoadAnimation(anim)
						anim:Destroy()
						stalkTrack.Looped = true
						stalkTrack:Play()
						stalkTrack:AdjustSpeed(0)
						task.defer(function()
							if stalkTrack then pcall(function() stalkTrack.TimePosition = 8 end) end
						end)
					end)
				end
				stalkJob = Scheduler:bind("Heartbeat", "stalk", function()
					local t = Hub._targetPlayer
					local tHrp = t and t.Parent and t.Character and t.Character:FindFirstChild("HumanoidRootPart")
					local myHrp = Hub.getActiveHRP()
					local myHum = Hub.getActiveHum()
					if myHum and myHum.Sit then myHum.Sit = false end
					if tHrp and myHrp then
						local delta = myHrp.Position - tHrp.Position
						local dir = delta.Magnitude > 0.01 and delta.Unit or Vector3.new(0, 0, 1)
						myHrp.CFrame = CFrame.new(tHrp.Position + dir * 3, tHrp.Position)
					end
				end)
			end,
		})
	end
end

-- ============================================================================
-- 14. Tab 4: Визуал (Visual)
-- ============================================================================

local VisualTab = win:AddTab({ Title = L("Визуал", "Visual"), Icon = "eye" })

-- Section 1: ESP и хитбоксы
do
	local EspSec = VisualTab:AddSection(L("ESP и хитбоксы", "ESP & Hitboxes"))
	local espEntries = {}
	local espByChar = {}
	local espJob = nil
	local espForce = false

	local function destroyEspEntry(entry)
		if not entry then return end
		if entry.char then espByChar[entry.char] = nil end
		if entry.highlight then pcall(function() entry.highlight:Destroy() end) end
		if entry.billboard then pcall(function() entry.billboard:Destroy() end) end
	end

	local function ensureEspForChar(plr, char)
		if Hub.Unloaded or not Settings.ESP or not plr or plr == LP or not plr.Parent or not char or not char.Parent then return end
		if espByChar[char] then return end
		task.spawn(function()
			local hrp = char:FindFirstChild("HumanoidRootPart") or char:WaitForChild("HumanoidRootPart", 8)
			if Hub.Unloaded or not Settings.ESP or not plr.Parent or not char.Parent or plr.Character ~= char or not hrp or espByChar[char] then return end
			local hl = Instance.new("Highlight")
			hl.Name = "MOPSI12_GlobalESP"
			hl.FillTransparency = 0.5
			hl.OutlineTransparency = 0
			hl.OutlineColor = Color3.new(1, 1, 1)
			hl.Parent = char
			local bb = Instance.new("BillboardGui")
			bb.Name = "MOPSI12_Billboard"
			bb.AlwaysOnTop = true
			bb.Size = UDim2.fromOffset(200, 36)
			bb.ExtentsOffset = Vector3.new(0, 3, 0)
			bb.Parent = char:FindFirstChild("Head") or hrp
			local lbl = Instance.new("TextLabel")
			lbl.BackgroundTransparency = 1
			lbl.Size = UDim2.fromScale(1, 1)
			lbl.TextColor3 = Color3.new(1, 1, 1)
			lbl.TextStrokeColor3 = Color3.new(0, 0, 0)
			lbl.TextStrokeTransparency = 0.45
			lbl.Font = Enum.Font.RobotoMono
			lbl.Parent = bb
			local entry = {
				plr = plr,
				char = char,
				hrp = hrp,
				hum = char:FindFirstChildOfClass("Humanoid"),
				highlight = hl,
				billboard = bb,
				label = lbl,
				lastTextSize = -1,
				lastText = "",
			}
			espByChar[char] = entry
			table.insert(espEntries, entry)
			espForce = true
		end)
	end

	local function stepESP()
		if Hub.Unloaded or not Settings.ESP then return end
		local hlCol = rgbArrToColor3(Settings.ESPColor, Color3.fromRGB(255, 60, 60))
		local showNames = Settings.ESP_Names == true
		local showHealth = Settings.ESP_Health == true
		local showDist = Settings.ESP_Distance ~= false
		local showBill = showNames or showHealth or showDist
		local txtCol = showBill and rgbArrToColor3(Settings.ESPTextColor, Color3.new(1, 1, 1)) or nil
		local cam = Hub.Cache.Camera or workspace.CurrentCamera
		local camPos = cam and cam.CFrame.Position or nil
		local myHrp = showDist and Hub.getActiveHRP() or nil
		local myPos = myHrp and myHrp.Position or nil
		local suffix = showDist and L(" м", " m") or ""

		for i = #espEntries, 1, -1 do
			local e = espEntries[i]
			if not e.plr or not e.plr.Parent or not e.char or not e.char.Parent or not e.hrp or not e.hrp.Parent then
				destroyEspEntry(e)
				table.remove(espEntries, i)
			else
				if not e.highlight.Enabled then e.highlight.Enabled = true end
				if e.lastHlColor ~= hlCol then
					e.lastHlColor = hlCol
					e.highlight.FillColor = hlCol
				end
				if e.billboard.Enabled ~= showBill then e.billboard.Enabled = showBill end
				if showBill then
					if e.lastTextColor ~= txtCol then
						e.lastTextColor = txtCol
						e.label.TextColor3 = txtCol
					end
					local camDist = camPos and (camPos - e.hrp.Position).Magnitude or 100
					local tSize = math.clamp(math.floor(140 / math.sqrt(camDist + 8) + 0.5), 8, 30)
					if e.lastTextSize ~= tSize then
						e.lastTextSize = tSize
						e.label.TextSize = tSize
						e.billboard.Size = UDim2.fromOffset(math.max(160, tSize * 14), math.max(22, tSize * 2))
					end
					local txt = showNames and e.plr.DisplayName or ""
					if showHealth then
						if not e.hum or e.hum.Parent ~= e.char then
							e.hum = e.char:FindFirstChildOfClass("Humanoid")
						end
						if e.hum then
							txt = txt .. (txt ~= "" and " | " or "") .. tostring(math.floor(e.hum.Health)) .. " HP"
						end
					end
					if showDist then
						local d = myPos and (myPos - e.hrp.Position).Magnitude or camDist
						txt = txt .. (txt ~= "" and " | " or "") .. tostring(math.floor(d + 0.5)) .. suffix
					end
					if e.lastText ~= txt then
						e.lastText = txt
						e.label.Text = txt
					end
				end
			end
		end
	end

	local espFeat = nil
	local function syncESP(forceNow)
		if Hub.Unloaded or not Settings.ESP then
			if espFeat then espFeat.active = false end
			if espJob then espJob:Disconnect(); espJob = nil end
			for i = #espEntries, 1, -1 do
				local e = espEntries[i]
				if e.highlight and e.highlight.Parent then e.highlight.Enabled = false end
				if e.billboard and e.billboard.Parent then e.billboard.Enabled = false end
			end
			return
		end
		espFeat.active = true
		for plr, info in pairs(Hub.Cache.Players) do
			if plr ~= LP and plr.Parent and info.char then ensureEspForChar(plr, info.char) end
		end
		if forceNow then espForce = true; stepESP() end
		if not espJob then
			espJob = Scheduler:bind("Heartbeat", "esp", function()
				if Hub.Unloaded or not Settings.ESP then syncESP(false); return end
				espForce = false
				stepESP()
			end, 10)
		end
	end

	local function destroyAllESP()
		if espJob then espJob:Disconnect(); espJob = nil end
		for i = #espEntries, 1, -1 do
			destroyEspEntry(espEntries[i])
			espEntries[i] = nil
		end
		table.clear(espByChar)
	end
	espFeat = Hub.registerFeature("esp", destroyAllESP)

	local function hookEspPlayer(plr)
		if plr == LP then return end
		CoreScope:addConn(plr.CharacterAdded:Connect(function(ch)
			if Settings.ESP and not Hub.Unloaded then ensureEspForChar(plr, ch) end
		end))
		CoreScope:addConn(plr.CharacterRemoving:Connect(function(ch)
			local e = espByChar[ch]
			if e then
				destroyEspEntry(e)
				for i = #espEntries, 1, -1 do
					if espEntries[i] == e then table.remove(espEntries, i); break end
				end
			end
		end))
	end
	for plr in pairs(Hub.Cache.Players) do hookEspPlayer(plr) end
	CoreScope:addConn(Players.PlayerAdded:Connect(hookEspPlayer))
	CoreScope:addConn(Players.PlayerRemoving:Connect(function(plr)
		for i = #espEntries, 1, -1 do
			if espEntries[i].plr == plr then
				destroyEspEntry(espEntries[i])
				table.remove(espEntries, i)
			end
		end
	end))
	if Settings.ESP then task.defer(syncESP, true) end

	-- ESP2 (2Hz Scheduler only when ON, restores HRP cleanly)
	local esp2Saved = {}
	local esp2Job = nil
	local esp2Feat = nil
	local function restoreESP2()
		if esp2Feat then esp2Feat.active = false end
		if esp2Job then esp2Job:Disconnect(); esp2Job = nil end
		for hrp, orig in pairs(esp2Saved) do
			if hrp and hrp.Parent then
				pcall(function()
					hrp.Size = orig.Size
					hrp.Transparency = orig.Transparency
					hrp.Color = orig.Color
					hrp.Material = orig.Material
					hrp.CanCollide = orig.CanCollide
				end)
			end
		end
		table.clear(esp2Saved)
	end
	esp2Feat = Hub.registerFeature("esp2", restoreESP2)

	local function syncESP2()
		if Hub.Unloaded or not Settings.ESP2 then restoreESP2(); return end
		esp2Feat.active = true
		if esp2Job then return end
		local function step2()
			local col = rgbArrToColor3(Settings.ESPColor, Color3.fromRGB(255, 60, 60))
			for hrp in pairs(esp2Saved) do
				if not hrp or not hrp.Parent then esp2Saved[hrp] = nil end
			end
			for plr, info in pairs(Hub.Cache.Players) do
				if plr ~= LP and plr.Parent and info.hrp and info.hrp.Parent then
					local hrp = info.hrp
					if not esp2Saved[hrp] then
						esp2Saved[hrp] = {
							Size = hrp.Size, Transparency = hrp.Transparency,
							Color = hrp.Color, Material = hrp.Material, CanCollide = hrp.CanCollide,
						}
					end
					hrp.Size = Vector3.new(4, 6, 2)
					hrp.Transparency = 0.7
					hrp.Color = col
					hrp.Material = Enum.Material.Neon
					hrp.CanCollide = false
				end
			end
		end
		step2()
		esp2Job = Scheduler:bind("Heartbeat", "esp2", step2, 2)
	end
	if Settings.ESP2 then task.defer(syncESP2) end

	EspSec:AddToggle({
		Title = L("Включить ESP", "Enable ESP"),
		Default = Settings.ESP == true,
		Callback = function(v) Settings.ESP = v == true; syncESP(true); Hub:SaveConfig() end,
	})
	EspSec:AddToggle({
		Title = L("Включить ESP2 (Хитбоксы)", "Enable ESP2 (Hitboxes)"),
		Default = Settings.ESP2 == true,
		Callback = function(v) Settings.ESP2 = v == true; syncESP2(); Hub:SaveConfig() end,
	})
	EspSec:AddToggle({
		Title = L("Отображать имена", "Show Names"),
		Default = Settings.ESP_Names == true,
		Callback = function(v) Settings.ESP_Names = v == true; if Settings.ESP then stepESP() end; Hub:SaveConfig() end,
	})
	EspSec:AddToggle({
		Title = L("Отображать здоровье", "Show Health"),
		Default = Settings.ESP_Health == true,
		Callback = function(v) Settings.ESP_Health = v == true; if Settings.ESP then stepESP() end; Hub:SaveConfig() end,
	})
	EspSec:AddToggle({
		Title = L("Отображать дистанцию", "Show Distance"),
		Default = Settings.ESP_Distance ~= false,
		Callback = function(v) Settings.ESP_Distance = v == true; if Settings.ESP then stepESP() end; Hub:SaveConfig() end,
	})
	EspSec:AddColorPicker({
		Title = L("Цвет ESP", "ESP Color"),
		Default = rgbArrToColor3(Settings.ESPColor, Color3.fromRGB(255, 60, 60)),
		LiveUpdate = true,
		Callback = function(col) Settings.ESPColor = color3ToRgbArr(col); if Settings.ESP then stepESP() end; Hub:SaveConfig() end,
	})
	EspSec:AddColorPicker({
		Title = L("Цвет текста ESP", "ESP Text Color"),
		Default = rgbArrToColor3(Settings.ESPTextColor, Color3.new(1, 1, 1)),
		LiveUpdate = true,
		Callback = function(col) Settings.ESPTextColor = color3ToRgbArr(col); if Settings.ESP then stepESP() end; Hub:SaveConfig() end,
	})
end

-- Section 2: Прицел (lazy ScreenGui)
do
	local CrossSec = VisualTab:AddSection(L("Прицел", "Crosshair"))
	local chGui, chH, chV = nil, nil, nil
	local function ensureCrosshair()
		if chGui and chGui.Parent then return end
		local parent = ui.GUI and ui.GUI.Parent or LP:FindFirstChildOfClass("PlayerGui")
		if not parent then return end
		chGui = Instance.new("ScreenGui")
		chGui.Name = "MOPSI12_Crosshair"
		chGui.IgnoreGuiInset = true
		chGui.ResetOnSpawn = false
		chGui.DisplayOrder = 10
		chGui.Parent = parent
		chH = Instance.new("Frame")
		chH.AnchorPoint = Vector2.new(0.5, 0.5)
		chH.Position = UDim2.fromScale(0.5, 0.5)
		chH.BorderSizePixel = 0
		chH.Parent = chGui
		chV = Instance.new("Frame")
		chV.AnchorPoint = Vector2.new(0.5, 0.5)
		chV.Position = UDim2.fromScale(0.5, 0.5)
		chV.BorderSizePixel = 0
		chV.Parent = chGui
	end
	local function updateCrosshair()
		if not Settings.Crosshair then
			if chGui then chGui.Enabled = false end
			return
		end
		ensureCrosshair()
		if not chGui then return end
		local sz = math.max(1, tonumber(Settings.CrosshairSize) or 10) * 2
		local col = rgbArrToColor3(Settings.CrosshairColor, Color3.fromRGB(0, 255, 140))
		chH.Size = UDim2.fromOffset(sz, 2)
		chH.BackgroundColor3 = col
		chV.Size = UDim2.fromOffset(2, sz)
		chV.BackgroundColor3 = col
		chGui.Enabled = true
	end
	CoreScope:addFn(function()
		if chGui then pcall(function() chGui:Destroy() end); chGui = nil; chH = nil; chV = nil end
	end)
	if Settings.Crosshair then task.defer(updateCrosshair) end

	CrossSec:AddToggle({
		Title = L("Включить Crosshair", "Enable Crosshair"),
		Default = Settings.Crosshair == true,
		Callback = function(v) Settings.Crosshair = v == true; updateCrosshair(); Hub:SaveConfig() end,
	})
	CrossSec:AddColorPicker({
		Title = L("Цвет Crosshair", "Crosshair Color"),
		Default = rgbArrToColor3(Settings.CrosshairColor, Color3.fromRGB(0, 255, 140)),
		LiveUpdate = true,
		Callback = function(col) Settings.CrosshairColor = color3ToRgbArr(col); updateCrosshair(); Hub:SaveConfig() end,
	})
	local chSlider = CrossSec:AddSlider({
		Title = L("Размер Crosshair", "Crosshair Size"),
		Min = 1, Max = 100, Step = 1,
		Default = math.clamp(tonumber(Settings.CrosshairSize) or 10, 1, 100),
		Callback = function(v) Settings.CrosshairSize = v; updateCrosshair(); Hub:SaveConfig() end,
	})
	CrossSec:AddInput({
		Title = L("Ввести размер Crosshair", "Enter Crosshair Size"),
		Placeholder = L("Число", "Number"),
		Numeric = true, ClearOnSubmit = true,
		Callback = function(raw)
			local n = tonumber(raw)
			if n and n > 0 then Settings.CrosshairSize = n; chSlider:SetValue(math.clamp(n, 1, 100), true); updateCrosshair(); Hub:SaveConfig() end
		end,
	})
end

-- Section 3: Камера (FOV, Zoom, FreeCam)
do
	local CamSec = VisualTab:AddSection(L("Камера", "Camera"))
	local curCam = Hub.Cache.Camera or workspace.CurrentCamera
	local initFOV = math.clamp(math.floor((curCam and curCam.FieldOfView or 70) + 0.5), 1, 120)
	local fovSlider = CamSec:AddSlider({
		Title = L("Угол обзора (FOV)", "Field of View (FOV)"),
		Min = 1, Max = 120, Step = 1,
		Default = initFOV,
		Callback = function(v)
			Hub.desiredFOV = v
			local c = Hub.Cache.Camera or workspace.CurrentCamera
			if c then c.FieldOfView = v end
		end,
	})
	CamSec:AddInput({
		Title = L("Ввести FOV", "Enter FOV"),
		Placeholder = L("Число", "Number"),
		Numeric = true, ClearOnSubmit = true,
		Callback = function(raw)
			local n = tonumber(raw)
			if n then
				Hub.desiredFOV = n
				local c = Hub.Cache.Camera or workspace.CurrentCamera
				if c then c.FieldOfView = n end
				fovSlider:SetValue(math.clamp(n, 1, 120), true)
			end
		end,
	})

	-- First-person Zoom
	local zoomJob = nil
	local zoomBaseFOV = nil
	local function isFirstPerson()
		local c = Hub.Cache.Camera or workspace.CurrentCamera
		if not c or c.CameraType == Enum.CameraType.Scriptable then return false end
		if (c.CFrame.Position - c.Focus.Position).Magnitude <= 1.2 then return true end
		if LP.CameraMode == Enum.CameraMode.LockFirstPerson then return true end
		local ch = Hub.getActiveChar()
		local head = ch and ch:FindFirstChild("Head")
		return (head and (c.CFrame.Position - head.Position).Magnitude <= 1.4 and head.LocalTransparencyModifier >= 0.5) == true
	end
	Hub.isFirstPerson = isFirstPerson
	local zoomFeat = nil
	local function stopZoom()
		if zoomFeat then zoomFeat.active = false end
		if zoomJob then zoomJob:Disconnect(); zoomJob = nil end
		local c = Hub.Cache.Camera or workspace.CurrentCamera
		if c and Hub.zoomActiveFP then
			c.FieldOfView = Hub.desiredFOV or zoomBaseFOV or Hub.Cache.Orig.FOV or 70
		end
		Hub.zoomActiveFP = false
		zoomBaseFOV = nil
	end
	zoomFeat = Hub.registerFeature("zoom", stopZoom)
	local function applyZoom(lvl)
		local z = math.max(0, tonumber(lvl) or 0)
		Hub.zoomLevel = z
		if z <= 0 then stopZoom(); return end
		local c0 = Hub.Cache.Camera or workspace.CurrentCamera
		if not zoomBaseFOV and c0 and not Hub.zoomActiveFP then
			zoomBaseFOV = Hub.desiredFOV or c0.FieldOfView or Hub.Cache.Orig.FOV or 70
		end
		zoomFeat.active = true
		if not zoomJob then
			zoomJob = Scheduler:bind("RenderStepped", "zoom", function(dt)
				if Hub.Unloaded or Hub.zoomLevel <= 0 then stopZoom(); return end
				local c = Hub.Cache.Camera or workspace.CurrentCamera
				if not c then return end
				local base = Hub.desiredFOV or zoomBaseFOV or Hub.Cache.Orig.FOV or 70
				if isFirstPerson() then
					local target = math.clamp(base - (base - 6) * (Hub.zoomLevel / 100), 4, 120)
					c.FieldOfView = c.FieldOfView + (target - c.FieldOfView) * math.clamp((dt or 0.016) * 14, 0, 1)
					Hub.zoomActiveFP = true
				elseif Hub.zoomActiveFP then
					c.FieldOfView = base
					Hub.zoomActiveFP = false
				end
			end)
		end
	end
	local zoomSlider = CamSec:AddSlider({
		Title = L("Зум", "Zoom"),
		Min = 0, Max = 100, Step = 1, Default = 0,
		Callback = applyZoom,
	})
	CamSec:AddInput({
		Title = L("Ввести Зум", "Enter Zoom"),
		Placeholder = L("Число", "Number"),
		Numeric = true, ClearOnSubmit = true,
		Callback = function(raw)
			local n = tonumber(raw)
			if n then applyZoom(n); zoomSlider:SetValue(math.clamp(n, 0, 100), true) end
		end,
	})

	-- FreeCam
	local fcOn = false
	local fcCF, fcPitch, fcYaw = nil, 0, 0
	local fcInput = nil
	local fcC1, fcC2, fcC3 = nil, nil, nil
	local fcOldWS, fcOldJP, fcOldAnch, fcOldType = nil, nil, nil, nil
	local fcFeat = nil
	local function stopFreeCam()
		if not fcOn then return end
		fcOn = false
		if fcFeat then fcFeat.active = false end
		pcall(function() RunService:UnbindFromRenderStep("MOPSI12_FreeCam") end)
		if fcC1 then fcC1:Disconnect(); fcC1 = nil end
		if fcC2 then fcC2:Disconnect(); fcC2 = nil end
		if fcC3 then fcC3:Disconnect(); fcC3 = nil end
		fcInput = nil
		local ch = LP.Character
		local hum = ch and ch:FindFirstChildOfClass("Humanoid")
		local hrp = ch and ch:FindFirstChild("HumanoidRootPart")
		if hrp then hrp.Anchored = (fcOldAnch == true) end
		if hum then
			hum.WalkSpeed = Settings.WalkSpeed or fcOldWS or 16
			hum.JumpPower = Settings.JumpPower or fcOldJP or 50
		end
		local c = Hub.Cache.Camera or workspace.CurrentCamera
		if c then
			c.CameraType = fcOldType or Enum.CameraType.Custom
			if hum then c.CameraSubject = hum end
		end
		fcOldWS, fcOldJP, fcOldAnch, fcOldType = nil, nil, nil, nil
	end
	fcFeat = Hub.registerFeature("freecam", stopFreeCam)
	local function startFreeCam()
		local c = Hub.Cache.Camera or workspace.CurrentCamera
		if not c then return end
		stopFreeCam()
		fcOn = true
		fcFeat.active = true
		fcOldType = c.CameraType
		fcCF = c.CFrame
		fcPitch, fcYaw = fcCF:ToEulerAnglesYXZ()
		local ch = LP.Character
		local hum = ch and ch:FindFirstChildOfClass("Humanoid")
		local hrp = ch and ch:FindFirstChild("HumanoidRootPart")
		if hum then
			fcOldWS = hum.WalkSpeed; fcOldJP = hum.JumpPower
			hum.WalkSpeed = 0; hum.JumpPower = 0
		end
		if hrp then
			fcOldAnch = hrp.Anchored
			hrp.Anchored = true
			zeroPartVel(hrp)
		end
		c.CameraType = Enum.CameraType.Scriptable
		local function isTouchOnControls(pos)
			local pg = LP:FindFirstChild("PlayerGui")
			if not pg then return false end
			local okObjs, objs = pcall(function() return pg:GetGuiObjectsAtPosition(pos.X, pos.Y) end)
			if okObjs and type(objs) == "table" then
				for i = 1, #objs do
					local g = objs[i]
					if g:IsA("GuiButton") then return true end
					local nm = g.Name
					if nm == "ThumbstickFrame" or nm == "JumpButton" or nm == "ThumbstickOuter" or nm == "OuterImage" or nm == "StickImage" then
						return true
					end
				end
			end
			if pg:FindFirstChild("TouchGui") and c.ViewportSize then
				local vs = c.ViewportSize
				if pos.X < vs.X * 0.30 and pos.Y > vs.Y * 0.50 then return true end
			end
			return false
		end
		fcC1 = UserInputService.InputBegan:Connect(function(inp, gp)
			if gp or not fcOn then return end
			if inp.UserInputType == Enum.UserInputType.Touch then
				if not fcInput and not isTouchOnControls(inp.Position) then fcInput = inp end
			elseif inp.UserInputType == Enum.UserInputType.MouseButton2 then
				fcInput = inp
			end
		end)
		fcC2 = UserInputService.InputChanged:Connect(function(inp)
			if not fcOn then return end
			local valid = (inp == fcInput) or ((fcInput ~= nil or UserInputService.MouseBehavior == Enum.MouseBehavior.LockCenter) and inp.UserInputType == Enum.UserInputType.MouseMovement)
			if valid then
				local d = inp.Delta
				local sens = (inp.UserInputType == Enum.UserInputType.Touch) and 0.011 or 0.0065
				fcYaw = fcYaw - d.X * sens
				fcPitch = math.clamp(fcPitch - d.Y * sens, -math.rad(85), math.rad(85))
			end
		end)
		fcC3 = UserInputService.InputEnded:Connect(function(inp)
			if inp == fcInput then fcInput = nil end
		end)
		RunService:BindToRenderStep("MOPSI12_FreeCam", Enum.RenderPriority.Camera.Value + 2, function(dt)
			if not fcOn or Hub.Unloaded then return end
			local cam3 = Hub.Cache.Camera or workspace.CurrentCamera
			if not cam3 then return end
			cam3.CameraType = Enum.CameraType.Scriptable
			local rot = CFrame.fromEulerAnglesYXZ(fcPitch, fcYaw, 0)
			local mv = Vector3.zero
			if not UserInputService:GetFocusedTextBox() then
				if UserInputService:IsKeyDown(Enum.KeyCode.W) then mv = mv + rot.LookVector end
				if UserInputService:IsKeyDown(Enum.KeyCode.S) then mv = mv - rot.LookVector end
				if UserInputService:IsKeyDown(Enum.KeyCode.D) then mv = mv + rot.RightVector end
				if UserInputService:IsKeyDown(Enum.KeyCode.A) then mv = mv - rot.RightVector end
				if UserInputService:IsKeyDown(Enum.KeyCode.E) or UserInputService:IsKeyDown(Enum.KeyCode.Space) then mv = mv + Vector3.new(0, 1, 0) end
				if UserInputService:IsKeyDown(Enum.KeyCode.Q) or UserInputService:IsKeyDown(Enum.KeyCode.LeftControl) then mv = mv - Vector3.new(0, 1, 0) end
			end
			local hm = LP.Character and LP.Character:FindFirstChildOfClass("Humanoid")
			if hm and hm.MoveDirection.Magnitude > 0.01 and mv.Magnitude < 0.01 then
				local l = CFrame.Angles(0, fcYaw, 0):VectorToObjectSpace(hm.MoveDirection)
				mv = mv + rot.RightVector * l.X + rot.LookVector * -l.Z
			end
			if mv.Magnitude > 1 then mv = mv.Unit end
			fcCF = CFrame.new(fcCF.Position + mv * (tonumber(Settings.FreeCamSpeed) or 60) * dt) * rot
			cam3.CFrame = fcCF
		end)
	end
	CamSec:AddToggle({
		Title = L("Свободная камера", "FreeCam"),
		Default = false,
		Callback = function(on) if on then startFreeCam() else stopFreeCam() end end,
	})
	local fcSlider = CamSec:AddSlider({
		Title = L("Скорость FreeCam", "FreeCam Speed"),
		Min = 5, Max = 300, Step = 1,
		Default = math.clamp(tonumber(Settings.FreeCamSpeed) or 60, 5, 300),
		Callback = function(v) Settings.FreeCamSpeed = v; Hub:SaveConfig() end,
	})
	CamSec:AddInput({
		Title = L("Ввести скорость FreeCam", "Enter FreeCam Speed"),
		Placeholder = L("Число", "Number"),
		Numeric = true, ClearOnSubmit = true,
		Callback = function(raw)
			local n = tonumber(raw)
			if n and n > 0 then Settings.FreeCamSpeed = n; fcSlider:SetValue(math.clamp(n, 5, 300), true); Hub:SaveConfig() end
		end,
	})
end

-- Section 4: Экран и свет
do
	local LightSec = VisualTab:AddSection(L("Экран и свет", "Screen & Lighting"))
	local ssOn = false
	local savedCore, savedGuis, savedTouch = {}, {}, {}
	local savedExtra = {}
	local ssExitGui, ssToggle = nil, nil
	local ssFeat = nil

	local function exitScreenshotMode()
		if not ssOn then return end
		ssOn = false
		if ssFeat then ssFeat.active = false end
		if ssExitGui then pcall(function() ssExitGui:Destroy() end); ssExitGui = nil end
		for cgType, en in pairs(savedCore) do
			pcall(function() StarterGui:SetCoreGuiEnabled(cgType, en) end)
		end
		table.clear(savedCore)
		for sg, en in pairs(savedGuis) do
			if sg and sg.Parent then pcall(function() sg.Enabled = en end) end
		end
		table.clear(savedGuis)
		for inst, props in pairs(savedTouch) do
			if inst and inst.Parent then
				pcall(function()
					if props.bg ~= nil then inst.BackgroundTransparency = props.bg end
					if props.img ~= nil then inst.ImageTransparency = props.img end
					if props.txt ~= nil then inst.TextTransparency = props.txt end
				end)
			end
		end
		table.clear(savedTouch)
		for sg, en in pairs(savedExtra) do
			if sg and sg.Parent then pcall(function() sg.Enabled = en end) end
		end
		table.clear(savedExtra)
		if ssToggle then ssToggle:SetValue(false, true) end
	end
	ssFeat = Hub.registerFeature("screenshot_mode", exitScreenshotMode)

	local function enterScreenshotMode()
		if ssOn then return end
		ssOn = true
		ssFeat.active = true
		table.clear(savedCore); table.clear(savedGuis); table.clear(savedTouch); table.clear(savedExtra)
		for _, cgType in ipairs({ Enum.CoreGuiType.PlayerList, Enum.CoreGuiType.Health, Enum.CoreGuiType.Backpack, Enum.CoreGuiType.Chat, Enum.CoreGuiType.EmotesMenu, Enum.CoreGuiType.All }) do
			local ok, en = pcall(function() return StarterGui:GetCoreGuiEnabled(cgType) end)
			if ok then savedCore[cgType] = en end
		end
		pcall(function() StarterGui:SetCoreGuiEnabled(Enum.CoreGuiType.All, false) end)
		local pGui = LP:FindFirstChildOfClass("PlayerGui")
		local host = (ui.GUI and ui.GUI.Parent) or pGui
		if pGui then
			for _, obj in ipairs(pGui:GetChildren()) do
				if obj:IsA("ScreenGui") and obj ~= ui.GUI and obj.Name ~= "MOPSI12_ScreenshotExit" and obj.Name ~= "MOPSI12_Hub_FloatingHotkeys" and obj.Name ~= "MOPSI12_Stats" and obj.Name ~= "MOPSI12_MM2_FOV" and obj.Name ~= "MOPSI12_MM2ShootGui" and obj.Name ~= "MOPSI12_MM2_InfoGui" then
					if obj.Name == "TouchGui" then
						for _, d in ipairs(obj:GetDescendants()) do
							if d:IsA("GuiObject") then
								local p = { bg = d.BackgroundTransparency }
								d.BackgroundTransparency = 1
								if d:IsA("ImageLabel") or d:IsA("ImageButton") then p.img = d.ImageTransparency; d.ImageTransparency = 1 end
								if d:IsA("TextLabel") or d:IsA("TextButton") then p.txt = d.TextTransparency; d.TextTransparency = 1 end
								savedTouch[d] = p
							end
						end
					else
						savedGuis[obj] = obj.Enabled
						obj.Enabled = false
					end
				end
			end
		end
		for _, root in ipairs({ pGui, host }) do
			if root then
				for _, name in ipairs({ "MOPSI12_Hub_FloatingHotkeys", "MOPSI12_Stats", "MOPSI12_MM2_FOV", "MOPSI12_MM2ShootGui", "MOPSI12_MM2_InfoGui" }) do
					local g = root:FindFirstChild(name)
					if g and g:IsA("ScreenGui") and savedExtra[g] == nil then
						savedExtra[g] = g.Enabled
						g.Enabled = false
					end
				end
			end
		end
		if host then
			ssExitGui = Instance.new("ScreenGui")
			ssExitGui.Name = "MOPSI12_ScreenshotExit"
			ssExitGui.IgnoreGuiInset = true
			ssExitGui.ResetOnSpawn = false
			ssExitGui.DisplayOrder = 999
			ssExitGui.Parent = host
			local btn = Instance.new("TextButton")
			btn.Size = UDim2.fromOffset(42, 42)
			btn.Position = UDim2.new(1, -14, 0, 16)
			btn.AnchorPoint = Vector2.new(1, 0)
			btn.BackgroundColor3 = Color3.fromRGB(20, 20, 20)
			btn.BackgroundTransparency = 0.6
			btn.Text = "X"
			btn.TextColor3 = Color3.new(1, 1, 1)
			btn.TextTransparency = 0.3
			btn.Font = ui.Font
			btn.TextSize = 18
			btn.Parent = ssExitGui
			local cr = Instance.new("UICorner")
			cr.CornerRadius = UDim.new(1, 0)
			cr.Parent = btn
			btn.MouseButton1Click:Connect(exitScreenshotMode)
		end
		notify("Screenshot Mode", L("Нажмите X в углу для выхода", "Tap X in corner to exit"), "info", 2.5)
	end

	ssToggle = LightSec:AddToggle({
		Title = "Screenshot Mode",
		Default = false,
		Callback = function(on) if on then enterScreenshotMode() else exitScreenshotMode() end end,
	})

	if type(setfpscap) == "function" then
		local fpsSlider = LightSec:AddSlider({
			Title = "FPS",
			Min = 0, Max = 240, Step = 1, Default = 60,
			Callback = function(v) pcall(setfpscap, v) end,
		})
		LightSec:AddInput({
			Title = L("Ввести FPS", "Enter FPS"),
			Placeholder = L("Число", "Number"),
			Numeric = true, ClearOnSubmit = true,
			Callback = function(raw)
				local n = tonumber(raw)
				if n and n >= 0 then pcall(setfpscap, n); fpsSlider:SetValue(math.clamp(n, 0, 240), true) end
			end,
		})
	end

	-- Day/Night lock (event-driven, zero polling)
	local dayConn = nil
	local dayFeat = nil
	local function stopDay(restore)
		if dayFeat then dayFeat.active = false end
		if dayConn then dayConn:Disconnect(); dayConn = nil end
		if restore and Hub.Cache.Orig.ClockTime ~= nil then
			Lighting.ClockTime = Hub.Cache.Orig.ClockTime
		end
	end
	dayFeat = Hub.registerFeature("day_night", function() stopDay(false) end)
	local function startDay()
		stopDay(false)
		dayFeat.active = true
		Lighting.ClockTime = 0
		dayConn = Lighting:GetPropertyChangedSignal("ClockTime"):Connect(function()
			if Settings.Day and not Hub.Unloaded and Lighting.ClockTime ~= 0 then
				Lighting.ClockTime = 0
			end
		end)
	end
	LightSec:AddToggle({
		Title = L("День/Ночь", "Day/Night"),
		Default = Settings.Day == true,
		Callback = function(on)
			Settings.Day = on == true
			if on then startDay() else stopDay(true) end
			Hub:SaveConfig()
		end,
	})
	if Settings.Day then startDay() end

	-- FullBright (1Hz Scheduler safety, restores Orig)
	local fbJob = nil
	local fbFeat = nil
	local function stopFullBright(restore)
		if fbFeat then fbFeat.active = false end
		if fbJob then fbJob:Disconnect(); fbJob = nil end
		if restore then
			local o = Hub.Cache.Orig
			if o.Ambient then Lighting.Ambient = o.Ambient end
			if o.OutdoorAmbient then Lighting.OutdoorAmbient = o.OutdoorAmbient end
			if o.Brightness ~= nil then Lighting.Brightness = o.Brightness end
			if o.FogEnd ~= nil then Lighting.FogEnd = o.FogEnd end
		end
	end
	fbFeat = Hub.registerFeature("fullbright", function() stopFullBright(false) end)
	local function applyFullBrightNow()
		Lighting.Ambient = Color3.new(1, 1, 1)
		Lighting.OutdoorAmbient = Color3.new(1, 1, 1)
		Lighting.Brightness = 2
		Lighting.FogEnd = 9000000000
	end
	local function startFullBright()
		stopFullBright(false)
		fbFeat.active = true
		applyFullBrightNow()
		fbJob = Scheduler:bind("Heartbeat", "fullbright", function()
			if Hub.Unloaded or not Settings.FullBright then stopFullBright(false); return end
			applyFullBrightNow()
		end, 1)
	end
	LightSec:AddToggle({
		Title = L("Яркий свет", "FullBright"),
		Default = Settings.FullBright == true,
		Callback = function(on)
			Settings.FullBright = on == true
			if on then startFullBright() else stopFullBright(true) end
			Hub:SaveConfig()
		end,
	})
	if Settings.FullBright then startFullBright() end

	-- X-ray (chunked async scan to prevent mobile freeze!)
	local xraySaved = {}
	local xrayConn = nil
	local xrayGen = 0
	local xrayFeat = nil
	local function applyXrayPart(inst)
		if inst:IsA("BasePart") and not inst:IsA("Terrain") then
			local par = inst.Parent
			if par and (par:FindFirstChildOfClass("Humanoid") or (par.Parent and par.Parent:FindFirstChildOfClass("Humanoid"))) then
				return
			end
			if xraySaved[inst] == nil then
				xraySaved[inst] = inst.LocalTransparencyModifier
			end
			inst.LocalTransparencyModifier = 0.5
		end
	end
	local function stopXray()
		xrayGen = xrayGen + 1
		if xrayFeat then xrayFeat.active = false end
		if xrayConn then xrayConn:Disconnect(); xrayConn = nil end
		for inst, origT in pairs(xraySaved) do
			if inst and inst.Parent then
				pcall(function() inst.LocalTransparencyModifier = origT end)
			end
		end
		table.clear(xraySaved)
	end
	xrayFeat = Hub.registerFeature("xray", stopXray)
	local function startXray()
		stopXray()
		xrayFeat.active = true
		local myGen = xrayGen
		xrayConn = workspace.DescendantAdded:Connect(function(d)
			if Settings.Xray and not Hub.Unloaded and xrayGen == myGen then applyXrayPart(d) end
		end)
		task.spawn(function()
			local all = workspace:GetDescendants()
			local t0 = os.clock()
			for i = 1, #all do
				if Hub.Unloaded or not Settings.Xray or xrayGen ~= myGen then return end
				applyXrayPart(all[i])
				if (i % 150) == 0 and (os.clock() - t0) > 0.004 then
					task.wait()
					t0 = os.clock()
				end
			end
		end)
	end
	LightSec:AddToggle({
		Title = "X-ray",
		Default = Settings.Xray == true,
		Callback = function(on)
			Settings.Xray = on == true
			if on then startXray() else stopXray() end
			Hub:SaveConfig()
		end,
	})
	if Settings.Xray then startXray() end
end

-- Section 5: Атмосфера и погода
do
	local AtmoSec = VisualTab:AddSection(L("Атмосфера и погода", "Atmosphere & Weather"))
	local rtxOrig = nil
	local applySky

	local function applyRTXColors()
		Lighting.FogEnd = tonumber(Settings.RTXFogEnd) or 1000
		if Settings.RTXCustomColor then
			local c = rgbArrToColor3(Settings.RTXColor, Color3.fromRGB(160, 90, 210))
			local h, s, v = c:ToHSV()
			Lighting.FogColor = Color3.fromHSV(h, s * 0.65, math.clamp(v, 0.18, 0.72))
			Lighting.ColorShift_Top = Color3.fromHSV(h, s * 0.75, math.clamp(v * 0.85, 0.25, 0.75))
			Lighting.OutdoorAmbient = Color3.fromHSV(h, s * 0.60, math.clamp(v * 0.45, 0.12, 0.35))
			Lighting.Ambient = Color3.fromHSV(h, s * 0.55, math.clamp(v * 0.38, 0.12, 0.28))
		else
			Lighting.ColorShift_Top = Color3.fromRGB(240, 127, 14)
			Lighting.OutdoorAmbient = Color3.fromRGB(34, 0, 49)
			Lighting.FogColor = Color3.fromRGB(94, 76, 106)
			Lighting.Ambient = Color3.fromRGB(59, 33, 27)
		end
	end

	local rtxFeat = nil
	local function applyRTX(on)
		for _, obj in ipairs(Lighting:GetChildren()) do
			if obj.Name:find("RTX Shaders", 1, true) then
				pcall(function() obj:Destroy() end)
			end
		end
		if not on then
			if rtxFeat then rtxFeat.active = false end
			if rtxOrig then
				pcall(function()
					for k, v in pairs(rtxOrig) do Lighting[k] = v end
				end)
				rtxOrig = nil
			end
			return
		end
		rtxFeat.active = true
		if not rtxOrig then
			rtxOrig = {
				Brightness = Lighting.Brightness,
				ColorShift_Bottom = Lighting.ColorShift_Bottom,
				ColorShift_Top = Lighting.ColorShift_Top,
				OutdoorAmbient = Lighting.OutdoorAmbient,
				ClockTime = Lighting.ClockTime,
				FogColor = Lighting.FogColor,
				FogEnd = Lighting.FogEnd,
				FogStart = Lighting.FogStart,
				ExposureCompensation = Lighting.ExposureCompensation,
				ShadowSoftness = Lighting.ShadowSoftness,
				Ambient = Lighting.Ambient,
			}
		end
		local bloom = Instance.new("BloomEffect")
		bloom.Name = "Bloom (RTX Shaders)"
		bloom.Intensity = 0.1
		bloom.Threshold = 0
		bloom.Size = 100
		bloom.Parent = Lighting
		local sunset = Instance.new("Sky")
		sunset.Name = "Sunset (RTX Shaders)"
		sunset.SkyboxUp = "rbxassetid://323493360"
		sunset.SkyboxLf = "rbxassetid://323494252"
		sunset.SkyboxBk = "rbxassetid://323494035"
		sunset.SkyboxFt = "rbxassetid://323494130"
		sunset.SkyboxDn = "rbxassetid://323494368"
		sunset.SunAngularSize = 14
		sunset.SkyboxRt = "rbxassetid://323494067"
		sunset.Parent = Lighting
		Lighting.Brightness = 2.14
		Lighting.ColorShift_Bottom = Color3.fromRGB(11, 0, 20)
		Lighting.ClockTime = 6.7
		Lighting.FogStart = 0
		Lighting.ExposureCompensation = 0.24
		Lighting.ShadowSoftness = 0
		applyRTXColors()
		if Settings.CustomSky and applySky then applySky(true) end
	end
	rtxFeat = Hub.registerFeature("rtx_shaders", function() applyRTX(false) end)

	local resettingRTX = false
	AtmoSec:AddToggle({
		Title = "RTX Shaders",
		Default = Settings.RTXShaders == true,
		Callback = function(on) Settings.RTXShaders = on == true; applyRTX(Settings.RTXShaders); Hub:SaveConfig() end,
	})
	local rtxFogSlider = AtmoSec:AddSlider({
		Title = L("Дальность тумана", "Fog Distance"),
		Min = 50, Max = 5000, Step = 25,
		Default = math.clamp(tonumber(Settings.RTXFogEnd) or 1000, 50, 5000),
		Callback = function(v)
			if resettingRTX then return end
			Settings.RTXFogEnd = v
			if Settings.RTXShaders then applyRTXColors() end
			Hub:SaveConfig()
		end,
	})
	local rtxColorPicker = AtmoSec:AddColorPicker({
		Title = L("Цвет RTX", "RTX Color"),
		Default = rgbArrToColor3(Settings.RTXColor, Color3.fromRGB(160, 90, 210)),
		LiveUpdate = true,
		Callback = function(col)
			if resettingRTX then return end
			Settings.RTXColor = color3ToRgbArr(col)
			Settings.RTXCustomColor = true
			if Settings.RTXShaders then applyRTXColors() end
			Hub:SaveConfig()
		end,
	})
	AtmoSec:AddButton({
		Title = L("Сбросить RTX", "Reset RTX"),
		Callback = function()
			resettingRTX = true
			Settings.RTXCustomColor = false
			Settings.RTXColor = { 160, 90, 210 }
			Settings.RTXFogEnd = 1000
			rtxFogSlider:SetValue(1000, true)
			rtxColorPicker:SetValue(Color3.fromRGB(160, 90, 210), true)
			resettingRTX = false
			if Settings.RTXShaders then applyRTXColors() end
			Hub:SaveConfig()
		end,
	})
	if Settings.RTXShaders then applyRTX(true) end

	-- Custom Sky (cached assets, clean restore)
	local SKYBOXES = {
		Sunset = { Bk = "http://www.roblox.com/asset/?id=458016711", Dn = "http://www.roblox.com/asset/?id=458016826", Ft = "http://www.roblox.com/asset/?id=458016532", Lf = "http://www.roblox.com/asset/?id=458016655", Rt = "http://www.roblox.com/asset/?id=458016782", Up = "http://www.roblox.com/asset/?id=458016792" },
		Night = { Bk = "rbxassetid://48020371", Dn = "rbxassetid://48020144", Ft = "rbxassetid://48020234", Lf = "rbxassetid://48020211", Rt = "rbxassetid://48020254", Up = "rbxassetid://48020383" },
		Minecraft = { Bk = "rbxassetid://1876545003", Dn = "rbxassetid://1876544331", Ft = "rbxassetid://1876542941", Lf = "rbxassetid://1876543392", Rt = "rbxassetid://1876543764", Up = "rbxassetid://1876544642" },
		Evening = { Bk = "http://www.roblox.com/asset/?id=7950569153", Dn = "http://www.roblox.com/asset/?id=7950570785", Ft = "http://www.roblox.com/asset/?id=7950572449", Lf = "http://www.roblox.com/asset/?id=7950573918", Rt = "http://www.roblox.com/asset/?id=7950575055", Up = "http://www.roblox.com/asset/?id=7950627627" },
		Purple = { Bk = "rbxassetid://159454299", Dn = "rbxassetid://159454296", Ft = "rbxassetid://159454293", Lf = "rbxassetid://159454286", Rt = "rbxassetid://159454300", Up = "rbxassetid://159454288" },
		Pink = { Bk = "rbxassetid://271042516", Dn = "rbxassetid://271077243", Ft = "rbxassetid://271042556", Lf = "rbxassetid://271042310", Rt = "rbxassetid://271042467", Up = "rbxassetid://271077958" },
		Chill = { Bk = "rbxassetid://5084575798", Dn = "rbxassetid://5084575916", Ft = "rbxassetid://5103949679", Lf = "rbxassetid://5103948542", Rt = "rbxassetid://5103948784", Up = "rbxassetid://5084576400" },
	}
	local SKY_MODEL_IDS = {
		["Realistic"] = "4607457995", ["Realistic V2"] = "12421654436",
		["Realistic Clear"] = "11219565245", ["Realistic Clear 2"] = "9589448285",
		["Realistic Clear 3"] = "4661909657", ["Realistic Clear 4"] = "11853112643",
		["Realistic Cloudy"] = "2716603671", ["Realistic Blue"] = "15684046891",
		["Realistic Blue Plain"] = "81657526308093", ["Realistic Sunny Day"] = "8508181355",
		["Realistic Bright Summer"] = "112383421988700", ["Realistic Cumulus"] = "110626591593151",
		["Realistic Honey Sun"] = "100758158465123", ["Realistic Warm Isles"] = "124699169874068",
		["Realistic Evening Sunrays"] = "221891463", ["Realistic Pink"] = "10340396563",
		["Realistic Aesthetic"] = "7108851308", ["Realistic Rainy"] = "449520618",
		["Realistic Overcast Night"] = "14217651138", ["Realistic Cemetery 4K"] = "16931446688",
		["Realistic Galaxy"] = "8888228687", ["Realistic Galaxy Night"] = "97217807432993",
		["Realistic Space"] = "136402262", ["Realistic HD"] = "11808837483",
		["Realistic Amazing HD"] = "8578642342", ["Realistic Atmosphere"] = "12016591100",
		["Realistic Reflection"] = "9488540982", ["Realistic Car Reflections"] = "16426560913",
		["Realistic Classic"] = "10256505900", ["Realistic Classic 2"] = "8754255888",
		["Realistic Classic 3"] = "13844497664", ["Realistic Classic 4"] = "10696346620",
		["Realistic Classic 5"] = "5349414679", ["Realistic Classic 6"] = "8626413679",
		["Realistic Classic 7"] = "17849491572",
	}
	local SKY_OPTIONS = {
		"Sunset", "Night", "Minecraft", "Evening", "Purple", "Pink", "Chill",
		"Realistic", "Realistic V2", "Realistic Clear", "Realistic Clear 2", "Realistic Clear 3", "Realistic Clear 4",
		"Realistic Cloudy", "Realistic Blue", "Realistic Blue Plain", "Realistic Sunny Day", "Realistic Bright Summer",
		"Realistic Cumulus", "Realistic Honey Sun", "Realistic Warm Isles", "Realistic Evening Sunrays",
		"Realistic Pink", "Realistic Aesthetic", "Realistic Rainy", "Realistic Overcast Night",
		"Realistic Cemetery 4K", "Realistic Galaxy", "Realistic Galaxy Night", "Realistic Space",
		"Realistic HD", "Realistic Amazing HD", "Realistic Atmosphere", "Realistic Reflection", "Realistic Car Reflections",
		"Realistic Classic", "Realistic Classic 2", "Realistic Classic 3", "Realistic Classic 4",
		"Realistic Classic 5", "Realistic Classic 6", "Realistic Classic 7", "Custom ID",
	}
	local skyOrig, skyTarget, skyCreated, skyConn = nil, nil, nil, nil
	local hiddenSkies, skyCache = {}, {}
	local skyGen = 0

	local function fetchSkyById(assetId)
		local id = tostring(assetId or ""):match("%d+")
		if not id or id == "" then return nil end
		if skyCache[id] then return skyCache[id] end
		local objs = nil
		local ok, res = pcall(function() return game:GetObjects("rbxassetid://" .. id) end)
		if ok and type(res) == "table" and #res > 0 then
			objs = res
		else
			local ok2, asset = pcall(function() return InsertService:LoadLocalAsset("rbxassetid://" .. id) end)
			if ok2 and asset then objs = { asset } end
		end
		if not objs then return nil end
		local found = nil
		for i = 1, #objs do
			local o = objs[i]
			if o:IsA("Sky") then found = o; break end
			local inner = o:FindFirstChildWhichIsA("Sky", true)
			if inner then found = inner; break end
		end
		local data = nil
		if found then
			data = {
				Bk = found.SkyboxBk, Dn = found.SkyboxDn, Ft = found.SkyboxFt,
				Lf = found.SkyboxLf, Rt = found.SkyboxRt, Up = found.SkyboxUp,
			}
			skyCache[id] = data
		end
		for i = 1, #objs do pcall(function() objs[i]:Destroy() end) end
		return data
	end

	local function applySkyData(data)
		if not data then return end
		local main = nil
		for _, ch in ipairs(Lighting:GetChildren()) do
			if ch:IsA("Sky") then
				if ch.Name == "Sunset (RTX Shaders)" then
					table.insert(hiddenSkies, ch); pcall(function() ch.Parent = nil end)
				elseif not main then
					main = ch
				elseif ch ~= skyCreated then
					table.insert(hiddenSkies, ch); pcall(function() ch.Parent = nil end)
				end
			end
		end
		if main and main ~= skyCreated then
			if not skyOrig then
				skyTarget = main
				skyOrig = {
					Bk = main.SkyboxBk, Dn = main.SkyboxDn, Ft = main.SkyboxFt,
					Lf = main.SkyboxLf, Rt = main.SkyboxRt, Up = main.SkyboxUp,
				}
			end
		elseif not main then
			main = Instance.new("Sky")
			main.Name = "MOPSI12_CustomSky"
			main.Parent = Lighting
			skyCreated = main
		end
		main.SkyboxBk = data.Bk; main.SkyboxDn = data.Dn; main.SkyboxFt = data.Ft
		main.SkyboxLf = data.Lf; main.SkyboxRt = data.Rt; main.SkyboxUp = data.Up
	end

	local skyFeat = nil
	applySky = function(on)
		skyGen = skyGen + 1
		local myGen = skyGen
		if skyConn then pcall(function() skyConn:Disconnect() end); skyConn = nil end
		if not on then
			if skyFeat then skyFeat.active = false end
			if skyCreated and skyCreated.Parent then pcall(function() skyCreated:Destroy() end) end
			skyCreated = nil
			for i = 1, #hiddenSkies do
				local s = hiddenSkies[i]
				if s and s.Parent == nil then pcall(function() s.Parent = Lighting end) end
			end
			table.clear(hiddenSkies)
			local restore = (skyTarget and skyTarget.Parent == Lighting) and skyTarget or Lighting:FindFirstChildOfClass("Sky")
			if skyOrig and restore then
				restore.SkyboxBk = skyOrig.Bk; restore.SkyboxDn = skyOrig.Dn; restore.SkyboxFt = skyOrig.Ft
				restore.SkyboxLf = skyOrig.Lf; restore.SkyboxRt = skyOrig.Rt; restore.SkyboxUp = skyOrig.Up
			end
			skyOrig = nil; skyTarget = nil
			return
		end
		skyFeat.active = true
		local sType = Settings.SkyType or "Sunset"
		skyConn = Lighting.ChildAdded:Connect(function(ch)
			if Settings.CustomSky and not Hub.Unloaded and ch:IsA("Sky") and ch ~= skyCreated and ch ~= skyTarget then
				task.defer(function()
					if Settings.CustomSky and not Hub.Unloaded then applySky(true) end
				end)
			end
		end)
		if SKY_MODEL_IDS[sType] or sType == "Custom ID" then
			local id = SKY_MODEL_IDS[sType] or (Settings.SkyCustomId or "4607457995")
			task.spawn(function()
				local data = fetchSkyById(id)
				if Hub.Unloaded or not Settings.CustomSky or skyGen ~= myGen then return end
				if data then applySkyData(data) else notify(L("Небо", "Sky"), L("Не удалось загрузить небо по ID", "Failed to load sky by ID"), "err") end
			end)
		elseif SKYBOXES[sType] then
			applySkyData(SKYBOXES[sType])
		end
	end
	skyFeat = Hub.registerFeature("custom_sky", function() applySky(false) end)

	AtmoSec:AddToggle({
		Title = L("Смена неба", "Custom Sky"),
		Default = Settings.CustomSky == true,
		Callback = function(on) Settings.CustomSky = on == true; applySky(Settings.CustomSky); Hub:SaveConfig() end,
	})
	AtmoSec:AddDropdown({
		Title = L("Тема неба", "Sky Theme"),
		Options = SKY_OPTIONS,
		Default = Settings.SkyType or "Sunset",
		Searchable = true,
		FavKey = "Sky",
		Callback = function(pick)
			if pick and (SKYBOXES[pick] or SKY_MODEL_IDS[pick] or pick == "Custom ID") then
				Settings.SkyType = pick
				if Settings.CustomSky then applySky(true) end
				Hub:SaveConfig()
			end
		end,
	})
	AtmoSec:AddInput({
		Title = L("Свой ID неба", "Custom Sky ID"),
		Placeholder = "4607457995",
		Default = Settings.SkyCustomId or "",
		Callback = function(raw)
			local id = tostring(raw or ""):match("%d+")
			if id and id ~= "" then
				Settings.SkyCustomId = id
				Settings.SkyType = "Custom ID"
				if Settings.CustomSky then applySky(true) end
				Hub:SaveConfig()
			end
		end,
	})
	if Settings.CustomSky then applySky(true) end

	-- Weather
	local WEATHER = {
		Rain = { BaseRate = 1500, Texture = "rbxassetid://1822883048", Speed = NumberRange.new(120, 180), Lifetime = NumberRange.new(2.5, 3.5), Size = NumberSequence.new({ NumberSequenceKeypoint.new(0, 0.8), NumberSequenceKeypoint.new(0.5, 0.9), NumberSequenceKeypoint.new(1, 0.7) }), SpreadAngle = Vector2.new(12, 12), Acceleration = Vector3.new(0, -30, 0), Transparency = NumberSequence.new({ NumberSequenceKeypoint.new(0, 0.1), NumberSequenceKeypoint.new(0.7, 0.3), NumberSequenceKeypoint.new(1, 1) }), EmissionDirection = Enum.NormalId.Bottom, LightEmission = 0.3, LightInfluence = 0.4 },
		Snow = { BaseRate = 150, Texture = "rbxassetid://605668174", SpreadAngle = Vector2.new(40, 40), Speed = NumberRange.new(8, 20), Lifetime = NumberRange.new(12, 18), Size = NumberSequence.new({ NumberSequenceKeypoint.new(0, 0.6), NumberSequenceKeypoint.new(0.5, 0.9), NumberSequenceKeypoint.new(1, 0.7) }), Rotation = NumberRange.new(-180, 180), RotSpeed = NumberRange.new(-60, 60), Acceleration = Vector3.new(0, -6, 0), Transparency = NumberSequence.new({ NumberSequenceKeypoint.new(0, 0.15), NumberSequenceKeypoint.new(0.8, 0.4), NumberSequenceKeypoint.new(1, 1) }), EmissionDirection = Enum.NormalId.Bottom, LightEmission = 0.4, LightInfluence = 0.3 },
		LightRain = { BaseRate = 600, Texture = "rbxasset://textures/particles/sparkles_main.dds", Speed = NumberRange.new(70, 110), Lifetime = NumberRange.new(3, 4), Size = NumberSequence.new({ NumberSequenceKeypoint.new(0, 0.35), NumberSequenceKeypoint.new(0.5, 0.4), NumberSequenceKeypoint.new(1, 0.3) }), SpreadAngle = Vector2.new(8, 8), Acceleration = Vector3.new(0, -18, 0), Transparency = NumberSequence.new({ NumberSequenceKeypoint.new(0, 0.2), NumberSequenceKeypoint.new(0.7, 0.5), NumberSequenceKeypoint.new(1, 1) }), EmissionDirection = Enum.NormalId.Bottom, LightEmission = 0.5, LightInfluence = 0.3 },
	}
	local wPart, wEmitter, wJob = nil, nil, nil
	local wFeat = nil
	local function applyWeather(on)
		if wJob then wJob:Disconnect(); wJob = nil end
		if wEmitter then pcall(function() wEmitter:Destroy() end); wEmitter = nil end
		if wPart then pcall(function() wPart:Destroy() end); wPart = nil end
		if not on then if wFeat then wFeat.active = false end; return end
		wFeat.active = true
		local part = Instance.new("Part")
		part.Name = "MOPSI12_WeatherPart"
		part.Size = Vector3.new(200, 1, 200)
		part.CanCollide = false; part.Massless = true; part.CastShadow = false
		part.Transparency = 1; part.Anchored = true
		part.Parent = workspace
		wPart = part
		local cfg = WEATHER[Settings.WeatherType or "LightRain"] or WEATHER.LightRain
		local em = Instance.new("ParticleEmitter")
		em.Color = ColorSequence.new(Color3.fromRGB(200, 200, 255))
		em.Rate = cfg.BaseRate
		em.ZOffset = -1
		for k, v in pairs(cfg) do
			if k ~= "BaseRate" then pcall(function() em[k] = v end) end
		end
		em.Parent = part
		wEmitter = em
		wJob = Scheduler:bind("Heartbeat", "weather", function()
			if Hub.Unloaded or not wPart or not wPart.Parent then return end
			local hrp = Hub.getActiveHRP()
			if hrp then
				wPart.CFrame = CFrame.new(hrp.Position.X, hrp.Position.Y + 50, hrp.Position.Z)
			else
				local c = Hub.Cache.Camera or workspace.CurrentCamera
				if c then wPart.CFrame = c.CFrame * CFrame.new(0, 50, 0) end
			end
		end, 30)
	end
	wFeat = Hub.registerFeature("weather", function() applyWeather(false) end)

	AtmoSec:AddToggle({
		Title = L("Погода", "Weather"),
		Default = Settings.WeatherEffect == true,
		Callback = function(on) Settings.WeatherEffect = on == true; applyWeather(Settings.WeatherEffect); Hub:SaveConfig() end,
	})
	AtmoSec:AddDropdown({
		Title = L("Тип погоды", "Weather Type"),
		Options = { "LightRain", "Rain", "Snow" },
		Default = Settings.WeatherType or "LightRain",
		Callback = function(pick)
			if pick and WEATHER[pick] then
				Settings.WeatherType = pick
				if Settings.WeatherEffect then applyWeather(true) end
				Hub:SaveConfig()
			end
		end,
	})
	if Settings.WeatherEffect then applyWeather(true) end
end

-- ============================================================================
-- 15. Tab 5: Движение (Movement)
-- ============================================================================

local MoveTab = win:AddTab({ Title = L("Движение", "Movement"), Icon = "zap" })

do
	local flyOn, swimOn = false, false

	-- Re-apply desired character movement properties on respawn
	table.insert(Hub._charListeners, function(_, hum)
		if not hum then return end
		if Settings.WalkSpeed and Settings.WalkSpeed ~= 16 then hum.WalkSpeed = Settings.WalkSpeed end
		if Settings.JumpPower and Settings.JumpPower ~= 50 then hum.JumpPower = Settings.JumpPower end
		if Hub.desiredHipHeight ~= nil then hum.HipHeight = Hub.desiredHipHeight end
		if Hub.desiredSit then hum.Sit = true end
	end)

	-- Section 1: Скорость и прыжок
	local SpdSec = MoveTab:AddSection(L("Скорость и прыжок", "Speed & Jump"))
	local wsSlider = SpdSec:AddSlider({
		Title = L("Скорость ходьбы", "WalkSpeed"),
		Min = 0, Max = 200, Step = 1,
		Default = math.clamp(tonumber(Settings.WalkSpeed) or 16, 0, 200),
		Callback = function(v)
			Settings.WalkSpeed = v
			local hum = Hub.getActiveHum()
			if hum then hum.WalkSpeed = v end
			Hub:SaveConfig()
		end,
	})
	SpdSec:AddInput({
		Title = L("Ввести скорость ходьбы", "Enter WalkSpeed"),
		Placeholder = L("Число", "Number"),
		Numeric = true, ClearOnSubmit = true,
		Callback = function(raw)
			local n = tonumber(raw)
			if n then
				Settings.WalkSpeed = n
				local hum = Hub.getActiveHum()
				if hum then hum.WalkSpeed = n end
				wsSlider:SetValue(math.clamp(n, 0, 200), true)
				Hub:SaveConfig()
			end
		end,
	})

	local tpWalkJob = nil
	local tpWalkFeat = Hub.registerFeature("tp_walk", function()
		if tpWalkJob then tpWalkJob:Disconnect(); tpWalkJob = nil end
	end)
	local function syncTPWalk()
		if tpWalkJob then tpWalkJob:Disconnect(); tpWalkJob = nil end
		tpWalkFeat.active = Settings.TPWalk == true
		if not Settings.TPWalk then return end
		tpWalkJob = Scheduler:bind("Heartbeat", "tp_walk", function(dt)
			if Hub.Unloaded or not Settings.TPWalk then return end
			local hum = Hub.getActiveHum()
			local hrp = Hub.getActiveHRP()
			if hum and hrp and hum.Health > 0 and hum.MoveDirection.Magnitude > 0.01 then
				hrp.CFrame = hrp.CFrame + hum.MoveDirection.Unit * (tonumber(Settings.TPWalkSpeed) or 40) * (dt or 0.016)
			end
		end)
	end
	SpdSec:AddToggle({
		Title = "TP Walk",
		Default = Settings.TPWalk == true,
		Callback = function(on) Settings.TPWalk = on == true; syncTPWalk(); Hub:SaveConfig() end,
	})
	local tpwSlider = SpdSec:AddSlider({
		Title = L("Скорость TP Walk", "TP Walk Speed"),
		Min = 5, Max = 250, Step = 1,
		Default = math.clamp(tonumber(Settings.TPWalkSpeed) or 40, 5, 250),
		Callback = function(v) Settings.TPWalkSpeed = v; Hub:SaveConfig() end,
	})
	SpdSec:AddInput({
		Title = L("Ввести скорость TP Walk", "Enter TP Walk Speed"),
		Placeholder = L("Число", "Number"),
		Numeric = true, ClearOnSubmit = true,
		Callback = function(raw)
			local n = tonumber(raw)
			if n and n > 0 then Settings.TPWalkSpeed = n; tpwSlider:SetValue(math.clamp(n, 5, 250), true); Hub:SaveConfig() end
		end,
	})
	if Settings.TPWalk then syncTPWalk() end

	local jpSlider = SpdSec:AddSlider({
		Title = L("Сила прыжка", "JumpPower"),
		Min = 0, Max = 250, Step = 1,
		Default = math.clamp(tonumber(Settings.JumpPower) or 50, 0, 250),
		Callback = function(v)
			Settings.JumpPower = v
			local hum = Hub.getActiveHum()
			if hum then hum.JumpPower = v end
			Hub:SaveConfig()
		end,
	})
	SpdSec:AddInput({
		Title = L("Ввести силу прыжка", "Enter JumpPower"),
		Placeholder = L("Число", "Number"),
		Numeric = true, ClearOnSubmit = true,
		Callback = function(raw)
			local n = tonumber(raw)
			if n then
				Settings.JumpPower = n
				local hum = Hub.getActiveHum()
				if hum then hum.JumpPower = n end
				jpSlider:SetValue(math.clamp(n, 0, 250), true)
				Hub:SaveConfig()
			end
		end,
	})

	local initHum = Hub.getActiveHum()
	if initHum then
		if Settings.WalkSpeed and Settings.WalkSpeed ~= 16 then initHum.WalkSpeed = Settings.WalkSpeed end
		if Settings.JumpPower and Settings.JumpPower ~= 50 then initHum.JumpPower = Settings.JumpPower end
	end

	local gravSlider = SpdSec:AddSlider({
		Title = L("Гравитация", "Gravity"),
		Min = 0, Max = 300, Step = 1, Default = 196,
		Callback = function(v)
			local val = v > 196 and -v or v
			Hub.desiredGravity = val
			workspace.Gravity = val
		end,
	})
	SpdSec:AddInput({
		Title = L("Ввести гравитацию", "Enter Gravity"),
		Placeholder = "0 - 300",
		Numeric = true, ClearOnSubmit = true,
		Callback = function(raw)
			local n = tonumber(raw)
			if n then
				local val = n > 196 and -n or n
				Hub.desiredGravity = val
				workspace.Gravity = val
				gravSlider:SetValue(math.clamp(n, 0, 300), true)
			end
		end,
	})

	local hipSlider = SpdSec:AddSlider({
		Title = L("Высота бедер", "HipHeight"),
		Min = 0, Max = 50, Step = 1,
		Default = math.clamp(math.floor((initHum and initHum.HipHeight or 0) + 0.5), 0, 50),
		Callback = function(v)
			Hub.desiredHipHeight = v
			local hum = Hub.getActiveHum()
			if hum then hum.HipHeight = v end
		end,
	})
	SpdSec:AddInput({
		Title = L("Ввести высоту бедер", "Enter HipHeight"),
		Placeholder = L("Число", "Number"),
		Numeric = true, ClearOnSubmit = true,
		Callback = function(raw)
			local n = tonumber(raw)
			if n then
				Hub.desiredHipHeight = n
				local hum = Hub.getActiveHum()
				if hum then hum.HipHeight = n end
				hipSlider:SetValue(math.clamp(n, 0, 50), true)
			end
		end,
	})

	SpdSec:AddToggle({
		Title = "Sit",
		Default = false,
		Callback = function(on)
			Hub.desiredSit = on == true
			local hum = Hub.getActiveHum()
			if hum then hum.Sit = Hub.desiredSit end
		end,
	})

	-- Section 2: Полёт и коллизия
	do
	local FlySec = MoveTab:AddSection(L("Полёт и коллизия", "Flight & Collision"))
	local flyToggle, cfFlyToggle
	local flyChar, flyHum, flyBV, flyBAV, flyDiedConn, flyJob, flyBaseFOV, flyOldAutoRotate = nil, nil, nil, nil, nil, nil, nil, nil
	local flyRebindPending = false
	local flyFeat = nil
	local startFly

	local function destroyFlyInternals()
		if flyBV then pcall(function() flyBV:Destroy() end); flyBV = nil end
		if flyBAV then pcall(function() flyBAV:Destroy() end); flyBAV = nil end
		if flyJob then flyJob:Disconnect(); flyJob = nil end
		if flyDiedConn then flyDiedConn:Disconnect(); flyDiedConn = nil end
	end

	local function stopFly()
		flyOn = false
		if flyFeat then flyFeat.active = false end
		if flyHum and flyHum.Parent then
			flyHum.PlatformStand = false
			if flyOldAutoRotate ~= nil then flyHum.AutoRotate = flyOldAutoRotate end
		end
		flyOldAutoRotate = nil
		destroyFlyInternals()
		local c = Hub.Cache.Camera or workspace.CurrentCamera
		if c and flyBaseFOV and not (Hub.zoomLevel > 0 and Hub.isFirstPerson and Hub.isFirstPerson()) then
			c.FieldOfView = Hub.desiredFOV or flyBaseFOV
		end
		flyBaseFOV = nil
		local hum = Hub.getActiveHum()
		if hum then hum.PlatformStand = false end
		local realHum = LP.Character and LP.Character:FindFirstChildOfClass("Humanoid")
		if realHum then realHum.PlatformStand = false end
		flyChar = nil
		flyHum = nil
	end
	flyFeat = Hub.registerFeature("fly", stopFly)

	local function disableHeadChildAdded(char)
		local head = char and char:FindFirstChild("Head")
		if head and type(getconnections) == "function" then
			pcall(function()
				for _, conn in ipairs(getconnections(head.ChildAdded)) do
					conn:Disable()
				end
			end)
		end
	end

	local function refreshFly()
		if flyOn and not Hub.Unloaded then
			stopFly()
			disableHeadChildAdded(Hub.getActiveChar())
			startFly()
		end
	end
	Hub.refreshFly = refreshFly
	Hub.stopFly = stopFly
	Hub.isFlyOn = function() return flyOn end

	startFly = function()
		local char = Hub.getActiveChar()
		if not char or flyOn then return end
		local hum = char:FindFirstChildOfClass("Humanoid")
		local hrp = char:FindFirstChild("HumanoidRootPart")
		if not hum or not hrp or hum.Health <= 0 then
			notify(L("Ошибка", "Error"), L("Персонаж не найден", "Character not found"), "err")
			return
		end
		destroyFlyInternals()
		flyChar = char
		flyHum = hum
		flyOldAutoRotate = flyHum.AutoRotate
		flyHum.AutoRotate = false
		flyHum.PlatformStand = true
		local cam0 = Hub.Cache.Camera or workspace.CurrentCamera
		flyBaseFOV = Hub.desiredFOV or Hub.Cache.Orig.FOV or (cam0 and cam0.FieldOfView) or 70
		-- Finite MaxForce/MaxTorque prevents PGS solver ticks/oscillation
		flyBV = Instance.new("BodyVelocity")
		flyBV.Name = "MOPSI12_FlyBV"
		flyBV.Velocity = Vector3.zero
		flyBV.MaxForce = Vector3.new(1e6, 1e6, 1e6)
		flyBV.P = 1250
		flyBV.Parent = hrp
		flyBAV = Instance.new("BodyAngularVelocity")
		flyBAV.Name = "MOPSI12_FlyBAV"
		flyBAV.AngularVelocity = Vector3.zero
		flyBAV.MaxTorque = Vector3.new(4e5, 4e5, 4e5)
		flyBAV.P = 1250
		flyBAV.Parent = hrp
		flyOn = true
		flyFeat.active = true
		local smoothVel = Vector3.zero
		local smoothRot = hrp.CFrame.Rotation
		local prevLookX, prevLookZ = nil, nil
		local smoothTurnRate = 0
		local smoothTurnRoll = 0
		local currentFOV = (cam0 and cam0.FieldOfView) or flyBaseFOV
		local flyElapsed = 0
		local flyHrp = hrp
		flyDiedConn = flyHum.Died:Connect(function()
			stopFly()
		end)
		-- RenderStepped keeps rotation 1:1 locked to the camera (zero 1-frame turn jitter)
		flyJob = Scheduler:bind("RenderStepped", "fly", function(dt)
			local activeChar = Hub.getActiveChar()
			if activeChar and activeChar ~= flyChar and not flyRebindPending then
				flyRebindPending = true
				task.defer(function()
					if flyOn and not Hub.Unloaded then
						refreshFly()
					end
					flyRebindPending = false
				end)
				return
			end
			if not flyOn or Hub.Unloaded or not flyChar or not flyChar.Parent or not flyHum or flyHum.Health <= 0 or not flyBV or not flyBV.Parent then
				if flyOn then stopFly() end
				return
			end
			if not flyHrp or flyHrp.Parent ~= flyChar then
				flyHrp = flyChar:FindFirstChild("HumanoidRootPart")
				if not flyHrp then return end
				flyBV.Parent = flyHrp
				if flyBAV then flyBAV.Parent = flyHrp end
			end
			local step = math.clamp(dt or 0.016, 0.001, 0.05)
			flyElapsed = flyElapsed + step
			local cam = Hub.Cache.Camera or workspace.CurrentCamera or cam0
			if not cam then return end
			local cf = cam.CFrame
			local moveDir = flyHum.MoveDirection
			local flySpeed = tonumber(Settings.FlySpeed) or 50
			local desiredVel = Vector3.zero
			if moveDir.Magnitude > 0.01 then
				local localInput = cf:VectorToObjectSpace(moveDir)
				local moveVec = cf.LookVector * (-localInput.Z) + cf.RightVector * localInput.X
				if moveVec.Magnitude > 0.001 then
					desiredVel = moveVec.Unit * (flySpeed * math.min(moveDir.Magnitude, 1))
				end
			end
			local velAlpha = 1 - math.exp(-(desiredVel.Magnitude > 1 and 10 or 7) * step)
			smoothVel = smoothVel:Lerp(desiredVel, velAlpha)
			local idleFactor = 1 - math.clamp(smoothVel.Magnitude / math.max(flySpeed * 0.35, 1), 0, 1)
			local hoverBob = Vector3.new(0, math.sin(flyElapsed * 2.2) * 1.15 * idleFactor + 0.08, 0)
			flyBV.Velocity = smoothVel + hoverBob
			-- Safe yaw delta (never divides by tiny dt, no gimbal lock flips)
			local lk = cf.LookVector
			local flatMag = math.sqrt(lk.X * lk.X + lk.Z * lk.Z)
			local rawTurnRate = 0
			if flatMag > 0.2 then
				local nx, nz = lk.X / flatMag, lk.Z / flatMag
				if prevLookX then
					local dot = math.clamp(prevLookX * nx + prevLookZ * nz, -1, 1)
					local cross = prevLookZ * nx - prevLookX * nz
					rawTurnRate = math.clamp(math.atan2(cross, dot) / math.max(step, 0.012), -5, 5)
				end
				prevLookX, prevLookZ = nx, nz
			end
			smoothTurnRate = smoothTurnRate + (rawTurnRate - smoothTurnRate) * (1 - math.exp(-9 * step))
			local targetTurnRoll = math.clamp(smoothTurnRate * 0.05, -math.rad(14), math.rad(14))
			smoothTurnRoll = smoothTurnRoll + (targetTurnRoll - smoothTurnRoll) * (1 - math.exp(-8 * step))
			local localVel = cf:VectorToObjectSpace(smoothVel)
			local normSpeed = math.max(flySpeed, 1)
			local fwdFrac = math.clamp(-localVel.Z / normSpeed, -1.2, 1.2)
			local sideFrac = math.clamp(localVel.X / normSpeed, -1.2, 1.2)
			local speedBonus = math.clamp(smoothVel.Magnitude / 90, 0, 1)
			local tiltPitch = -fwdFrac * math.rad(18 + 16 * speedBonus)
			local tiltRoll = -sideFrac * math.rad(20 + 10 * speedBonus) + smoothTurnRoll
			local swayPitch = math.sin(flyElapsed * 1.8) * math.rad(2.5) * (0.35 + 0.65 * idleFactor)
			local swayRoll = math.cos(flyElapsed * 1.35) * math.rad(3.2) * (0.35 + 0.65 * idleFactor)
			local swayYaw = math.sin(flyElapsed * 0.95) * math.rad(1.4) * idleFactor
			local targetRot = cf.Rotation * CFrame.Angles(tiltPitch + swayPitch, swayYaw, tiltRoll + swayRoll)
			smoothRot = smoothRot:Lerp(targetRot, 1 - math.exp(-14 * step))
			flyHrp.CFrame = CFrame.new(flyHrp.Position) * smoothRot
			-- Smooth FOV boost (exponential damping, no redundant property writes)
			local baseFOV = Hub.desiredFOV or flyBaseFOV or 70
			local fovBoost = math.clamp(smoothVel.Magnitude * 0.13, 0, 18)
			local targetFOV = math.clamp(baseFOV + fovBoost, 1, 120)
			currentFOV = currentFOV + (targetFOV - currentFOV) * (1 - math.exp(-6.5 * step))
			if not (Hub.zoomLevel > 0 and Hub.isFirstPerson and Hub.isFirstPerson()) then
				if math.abs(cam.FieldOfView - currentFOV) > 0.05 then
					cam.FieldOfView = currentFOV
				end
			end
		end)
	end

	-- CFrame Fly (tracks cfPos + Gravity=0 + anti-gravity BV so character never sinks)
	local cfFlyJob = nil
	local cfFlyBV = nil
	local cfFlyPos = nil
	local cfFlyChar = nil
	local cfFlyOldGrav = nil
	local cfFlyFeat = nil
	local function stopCFrameFly()
		if cfFlyFeat then cfFlyFeat.active = false end
		if cfFlyJob then cfFlyJob:Disconnect(); cfFlyJob = nil end
		if cfFlyBV then pcall(function() cfFlyBV:Destroy() end); cfFlyBV = nil end
		if not swimOn then
			local g = Hub.desiredGravity
			if g == nil then g = cfFlyOldGrav end
			if g == nil then g = Hub.Cache.Orig.Gravity end
			if g ~= nil then workspace.Gravity = g end
		end
		cfFlyOldGrav = nil
		cfFlyPos = nil
		cfFlyChar = nil
		local hum = Hub.getActiveHum()
		if hum then hum.PlatformStand = false end
		local hrp = Hub.getActiveHRP()
		if hrp then zeroPartVel(hrp) end
	end
	cfFlyFeat = Hub.registerFeature("cframe_fly", stopCFrameFly)
	local function startCFrameFly()
		stopCFrameFly()
		cfFlyFeat.active = true
		cfFlyOldGrav = workspace.Gravity
		workspace.Gravity = 0
		local ch0 = Hub.getActiveChar()
		local hrp0 = Hub.getActiveHRP()
		if ch0 and hrp0 then
			cfFlyChar = ch0
			cfFlyPos = hrp0.Position
		end
		cfFlyJob = Scheduler:bind("RenderStepped", "cframe_fly", function(dt)
			if not Settings.CFrameFly or Hub.Unloaded then stopCFrameFly(); return end
			local ch = Hub.getActiveChar()
			local hrp = Hub.getActiveHRP()
			local hum = Hub.getActiveHum()
			local c = Hub.Cache.Camera or workspace.CurrentCamera
			if not ch or not hrp or not hum or not c then return end
			if workspace.Gravity ~= 0 then workspace.Gravity = 0 end
			hum.PlatformStand = true
			zeroPartVel(hrp)
			if not cfFlyBV or cfFlyBV.Parent ~= hrp then
				if cfFlyBV then pcall(function() cfFlyBV:Destroy() end) end
				cfFlyBV = Instance.new("BodyVelocity")
				cfFlyBV.Name = "MOPSI12_CFrameFlyBV"
				cfFlyBV.Velocity = Vector3.zero
				cfFlyBV.MaxForce = Vector3.new(1e7, 1e7, 1e7)
				cfFlyBV.P = 10000
				cfFlyBV.Parent = hrp
			end
			if cfFlyChar ~= ch or not cfFlyPos or (hrp.Position - cfFlyPos).Magnitude > 30 then
				cfFlyChar = ch
				cfFlyPos = hrp.Position
			end
			local mv = Vector3.zero
			if not UserInputService:GetFocusedTextBox() then
				local cf = c.CFrame
				if UserInputService:IsKeyDown(Enum.KeyCode.W) then mv = mv + cf.LookVector end
				if UserInputService:IsKeyDown(Enum.KeyCode.S) then mv = mv - cf.LookVector end
				if UserInputService:IsKeyDown(Enum.KeyCode.D) then mv = mv + cf.RightVector end
				if UserInputService:IsKeyDown(Enum.KeyCode.A) then mv = mv - cf.RightVector end
				if UserInputService:IsKeyDown(Enum.KeyCode.Space) or UserInputService:IsKeyDown(Enum.KeyCode.E) then mv = mv + Vector3.new(0, 1, 0) end
				if UserInputService:IsKeyDown(Enum.KeyCode.LeftControl) or UserInputService:IsKeyDown(Enum.KeyCode.Q) then mv = mv - Vector3.new(0, 1, 0) end
			end
			if mv.Magnitude == 0 and hum.MoveDirection.Magnitude > 0 then
				local fl = Vector3.new(c.CFrame.LookVector.X, 0, c.CFrame.LookVector.Z)
				if fl.Magnitude > 0.001 then
					local fr = Vector3.new(c.CFrame.RightVector.X, 0, c.CFrame.RightVector.Z).Unit
					mv = c.CFrame.LookVector * hum.MoveDirection:Dot(fl.Unit) + c.CFrame.RightVector * hum.MoveDirection:Dot(fr)
				else
					mv = hum.MoveDirection
				end
			end
			if mv.Magnitude > 0.001 then
				local step = math.clamp(dt or 0.016, 0.001, 0.1)
				cfFlyPos = cfFlyPos + mv.Unit * (tonumber(Settings.CFrameFlySpeed) or 60) * step
			end
			local fl = Vector3.new(c.CFrame.LookVector.X, 0, c.CFrame.LookVector.Z)
			if fl.Magnitude > 0.001 then
				hrp.CFrame = CFrame.lookAt(cfFlyPos, cfFlyPos + fl)
			else
				hrp.CFrame = CFrame.new(cfFlyPos) * (hrp.CFrame - hrp.CFrame.Position)
			end
		end)
	end

	flyToggle = FlySec:AddToggle({
		Title = "Fly",
		Default = false,
		Callback = function(on)
			if on then
				if Settings.CFrameFly then
					Settings.CFrameFly = false
					stopCFrameFly()
					if cfFlyToggle then cfFlyToggle:SetValue(false, true) end
				end
				disableHeadChildAdded(Hub.getActiveChar())
				startFly()
			else
				stopFly()
			end
		end,
	})
	local flySpdSlider = FlySec:AddSlider({
		Title = L("Скорость полета", "Fly Speed"),
		Min = 0, Max = 300, Step = 1,
		Default = math.clamp(tonumber(Settings.FlySpeed) or 50, 0, 300),
		Callback = function(v) Settings.FlySpeed = v; Hub:SaveConfig() end,
	})
	FlySec:AddInput({
		Title = L("Ввести скорость полета", "Enter Fly Speed"),
		Placeholder = L("Число", "Number"),
		Numeric = true, ClearOnSubmit = true,
		Callback = function(raw)
			local n = tonumber(raw)
			if n then Settings.FlySpeed = n; flySpdSlider:SetValue(math.clamp(n, 0, 300), true); Hub:SaveConfig() end
		end,
	})

	cfFlyToggle = FlySec:AddToggle({
		Title = "CFrame Fly",
		Default = Settings.CFrameFly == true,
		Callback = function(on)
			Settings.CFrameFly = on == true
			if on then
				if flyOn then stopFly(); if flyToggle then flyToggle:SetValue(false, true) end end
				startCFrameFly()
			else
				stopCFrameFly()
			end
			Hub:SaveConfig()
		end,
	})
	local cfFlySlider = FlySec:AddSlider({
		Title = L("Скорость CFrame Fly", "CFrame Fly Speed"),
		Min = 5, Max = 300, Step = 1,
		Default = math.clamp(tonumber(Settings.CFrameFlySpeed) or 60, 5, 300),
		Callback = function(v) Settings.CFrameFlySpeed = v; Hub:SaveConfig() end,
	})
	FlySec:AddInput({
		Title = L("Ввести скорость CFrame Fly", "Enter CFrame Fly Speed"),
		Placeholder = L("Число", "Number"),
		Numeric = true, ClearOnSubmit = true,
		Callback = function(raw)
			local n = tonumber(raw)
			if n and n > 0 then Settings.CFrameFlySpeed = n; cfFlySlider:SetValue(math.clamp(n, 5, 300), true); Hub:SaveConfig() end
		end,
	})
	if Settings.CFrameFly then startCFrameFly() end

	-- Noclip (Stepped via Scheduler, zero Lighting marker parts)
	local noclipJob = nil
	local noclipFeat = nil
	local function stopNoclip()
		if noclipFeat then noclipFeat.active = false end
		if noclipJob then noclipJob:Disconnect(); noclipJob = nil end
		local ch = LP.Character
		if ch then
			for _, v in ipairs(ch:GetChildren()) do
				if v:IsA("BasePart") and v.Name ~= "HumanoidRootPart" then v.CanCollide = true end
			end
		end
	end
	noclipFeat = Hub.registerFeature("noclip", stopNoclip)
	local function startNoclip()
		stopNoclip()
		noclipFeat.active = true
		noclipJob = Scheduler:bind("Stepped", "noclip", function()
			if not Settings.Noclip or Hub.Unloaded then stopNoclip(); return end
			local ch = Hub.getActiveChar()
			if ch then
				for _, v in ipairs(ch:GetChildren()) do
					if v:IsA("BasePart") and v.CanCollide then v.CanCollide = false end
				end
			end
		end)
	end
	FlySec:AddToggle({
		Title = "Noclip",
		Default = Settings.Noclip == true,
		Callback = function(on)
			Settings.Noclip = on == true
			if on then startNoclip() else stopNoclip() end
			Hub:SaveConfig()
		end,
	})
	if Settings.Noclip then startNoclip() end

	-- Platform
	local platPart, platJob, platY = nil, nil, nil
	local platFeat = nil
	local function stopPlatform()
		if platFeat then platFeat.active = false end
		if platJob then platJob:Disconnect(); platJob = nil end
		if platPart then pcall(function() platPart:Destroy() end); platPart = nil end
		platY = nil
	end
	platFeat = Hub.registerFeature("platform", stopPlatform)
	local function startPlatform()
		stopPlatform()
		platFeat.active = true
		local hrp = Hub.getActiveHRP()
		platPart = Instance.new("Part")
		platPart.Name = "MOPSI12_Platform"
		platPart.Size = Vector3.new(300, 1, 300)
		platPart.Transparency = 1
		platPart.Anchored = true
		platPart.CanCollide = true
		platPart.Parent = workspace
		if hrp then
			platY = (hrp.Position.Y - hrp.Size.Y * 0.5) - 0.5
			platPart.Position = Vector3.new(hrp.Position.X, platY, hrp.Position.Z)
		end
		platJob = Scheduler:bind("Heartbeat", "platform", function()
			if not Settings.Platform or Hub.Unloaded or not platPart or not platPart.Parent then stopPlatform(); return end
			local h = Hub.getActiveHRP()
			if h then
				if platY == nil then platY = (h.Position.Y - h.Size.Y * 0.5) - 0.5 end
				platPart.Position = Vector3.new(h.Position.X, platY, h.Position.Z)
			end
		end)
	end
	FlySec:AddToggle({
		Title = "Platform",
		Default = Settings.Platform == true,
		Callback = function(on)
			Settings.Platform = on == true
			if on then startPlatform() else stopPlatform() end
			Hub:SaveConfig()
		end,
	})
	if Settings.Platform then startPlatform() end

	-- Air Walk
	local awOn, awJob, awJumpConn, awPart, awY = false, nil, nil, nil, nil
	local awFeat = nil
	local function stopAirWalk()
		awOn = false
		if awFeat then awFeat.active = false end
		if awJob then awJob:Disconnect(); awJob = nil end
		if awJumpConn then awJumpConn:Disconnect(); awJumpConn = nil end
		if awPart then pcall(function() awPart:Destroy() end); awPart = nil end
		awY = nil
	end
	awFeat = Hub.registerFeature("air_walk", stopAirWalk)
	FlySec:AddToggle({
		Title = "Air Walk",
		Default = false,
		Callback = function(on)
			stopAirWalk()
			if not on then return end
			local hum = Hub.getActiveHum()
			local hrp = Hub.getActiveHRP()
			if not hum or not hrp then
				notify(L("Ошибка", "Error"), L("Персонаж не найден", "Character not found"), "err")
				return
			end
			awOn = true
			awFeat.active = true
			local footOff = (hrp.Size.Y * 0.5) + (hum.RigType == Enum.HumanoidRigType.R15 and hum.HipHeight or 2)
			awY = hrp.Position.Y - footOff - 0.5
			awPart = Instance.new("Part")
			awPart.Name = "MOPSI12_AirWalkPart"
			awPart.Size = Vector3.new(8, 1, 8)
			awPart.Transparency = 1
			awPart.Anchored = true
			awPart.CanCollide = true
			awPart.Position = Vector3.new(hrp.Position.X, awY, hrp.Position.Z)
			awPart.Parent = workspace
			awJumpConn = UserInputService.JumpRequest:Connect(function()
				if not awOn or Hub.Unloaded then return end
				task.delay(0.18, function()
					if not awOn then return end
					local hm = Hub.getActiveHum()
					local h = Hub.getActiveHRP()
					if hm and h then
						local fo = (h.Size.Y * 0.5) + (hm.RigType == Enum.HumanoidRigType.R15 and hm.HipHeight or 2)
						local ny = h.Position.Y - fo - 0.5
						if awY and ny > awY then awY = ny end
					end
				end)
			end)
			awJob = Scheduler:bind("Heartbeat", "air_walk", function()
				if not awOn or Hub.Unloaded then stopAirWalk(); return end
				local h = Hub.getActiveHRP()
				if h and awPart and awPart.Parent then
					awPart.Position = Vector3.new(h.Position.X, awY or (h.Position.Y - 3.5), h.Position.Z)
				end
			end)
		end,
	})

	end

	-- Section 3: Прыжки
	local JumpSec = MoveTab:AddSection(L("Прыжки", "Jumps"))

	-- Infinite Jump (event connected ONLY when ON)
	local ijConn = nil
	local ijFeat = nil
	local function stopInfJump()
		if ijFeat then ijFeat.active = false end
		if ijConn then ijConn:Disconnect(); ijConn = nil end
	end
	ijFeat = Hub.registerFeature("inf_jump", stopInfJump)
	local function syncInfJump()
		stopInfJump()
		if not Settings.InfJump then return end
		ijFeat.active = true
		ijConn = UserInputService.JumpRequest:Connect(function()
			if Hub.Unloaded or not Settings.InfJump then return end
			local hum = Hub.getActiveHum()
			if hum then hum:ChangeState(Enum.HumanoidStateType.Jumping) end
		end)
	end
	JumpSec:AddToggle({
		Title = "Infinite Jump",
		Default = Settings.InfJump == true,
		Callback = function(on) Settings.InfJump = on == true; syncInfJump(); Hub:SaveConfig() end,
	})
	if Settings.InfJump then syncInfJump() end

	-- Bunny Hop
	local bhopJob = nil
	local bhopFeat = nil
	local function stopBhop()
		if bhopFeat then bhopFeat.active = false end
		if bhopJob then bhopJob:Disconnect(); bhopJob = nil end
	end
	bhopFeat = Hub.registerFeature("bhop", stopBhop)
	local function syncBhop()
		stopBhop()
		if not Settings.BunnyHop then return end
		bhopFeat.active = true
		bhopJob = Scheduler:bind("Heartbeat", "bhop", function()
			if Hub.Unloaded or not Settings.BunnyHop then stopBhop(); return end
			if flyOn or swimOn then return end
			local hum = Hub.getActiveHum()
			local hrp = Hub.getActiveHRP()
			if not hum or not hrp or hum.Health <= 0 then return end
			local md = hum.MoveDirection
			if md.Magnitude > 0.05 then
				if hum.FloorMaterial ~= Enum.Material.Air then
					hum:ChangeState(Enum.HumanoidStateType.Jumping)
				else
					local boost = math.max(tonumber(Settings.WalkSpeed) or 16, hum.WalkSpeed or 16, 16) * 1.18
					local curV = hrp.AssemblyLinearVelocity
					local flat = Vector3.new(md.X, 0, md.Z)
					if flat.Magnitude > 0.01 then
						local dir = flat.Unit * boost
						local nv = Vector3.new(dir.X, curV.Y, dir.Z)
						hrp.Velocity = nv
						pcall(function() hrp.AssemblyLinearVelocity = nv end)
					end
				end
			end
		end)
	end
	JumpSec:AddToggle({
		Title = "Bunny Hop",
		Default = Settings.BunnyHop == true,
		Callback = function(on) Settings.BunnyHop = on == true; syncBhop(); Hub:SaveConfig() end,
	})
	if Settings.BunnyHop then syncBhop() end

	-- Frog Jump (binds Humanoid.StateChanged only when ON & rebinds on respawn)
	local frogConn = nil
	local frogFeat = nil
	local function stopFrogJump()
		if frogFeat then frogFeat.active = false end
		if frogConn then frogConn:Disconnect(); frogConn = nil end
	end
	frogFeat = Hub.registerFeature("frog_jump", stopFrogJump)
	local function bindFrogToHum(hum)
		if frogConn then frogConn:Disconnect(); frogConn = nil end
		if not Settings.FrogJump or not hum then return end
		frogFeat.active = true
		frogConn = hum.StateChanged:Connect(function(_, newState)
			if not Settings.FrogJump or Hub.Unloaded then return end
			if newState == Enum.HumanoidStateType.Jumping then
				local hrp = Hub.getActiveHRP()
				if not hrp then return end
				local md = hum.MoveDirection
				local dir = md.Magnitude > 0.1 and md.Unit or hrp.CFrame.LookVector
				local bv = Instance.new("BodyVelocity")
				bv.MaxForce = Vector3.new(math.huge, math.huge, math.huge)
				bv.Velocity = dir * (tonumber(Settings.FrogPower) or 60) + Vector3.new(0, hum.JumpPower, 0)
				bv.Parent = hrp
				Debris:AddItem(bv, 0.15)
			end
		end)
	end
	table.insert(Hub._charListeners, function(_, hum)
		if Settings.FrogJump then bindFrogToHum(hum) end
	end)
	JumpSec:AddToggle({
		Title = L("Прыжок лягушки", "Frog Jump"),
		Default = Settings.FrogJump == true,
		Callback = function(on)
			Settings.FrogJump = on == true
			if on then bindFrogToHum(Hub.getActiveHum()) else stopFrogJump() end
			Hub:SaveConfig()
		end,
	})
	local frogSlider = JumpSec:AddSlider({
		Title = L("Сила Лягушки", "Frog Power"),
		Min = 0, Max = 250, Step = 1,
		Default = math.clamp(tonumber(Settings.FrogPower) or 60, 0, 250),
		Callback = function(v) Settings.FrogPower = v; Hub:SaveConfig() end,
	})
	JumpSec:AddInput({
		Title = L("Ввести силу лягушки", "Enter Frog Power"),
		Placeholder = L("Число", "Number"),
		Numeric = true, ClearOnSubmit = true,
		Callback = function(raw)
			local n = tonumber(raw)
			if n then Settings.FrogPower = n; frogSlider:SetValue(math.clamp(n, 0, 250), true); Hub:SaveConfig() end
		end,
	})
	if Settings.FrogJump then bindFrogToHum(Hub.getActiveHum()) end

	-- Wall Climb (reuses RaycastParams — zero per-frame allocations!)
	local wcJob = nil
	local wcParams = nil
	local wcFilterChar = nil
	local wcFeat = nil
	local function stopWallClimb()
		if wcFeat then wcFeat.active = false end
		if wcJob then wcJob:Disconnect(); wcJob = nil end
		wcFilterChar = nil
	end
	wcFeat = Hub.registerFeature("wall_climb", stopWallClimb)
	local function syncWallClimb()
		stopWallClimb()
		if not Settings.WallClimb then return end
		wcFeat.active = true
		if not wcParams then
			wcParams = RaycastParams.new()
			wcParams.FilterType = Enum.RaycastFilterType.Exclude
			wcParams.IgnoreWater = true
		end
		wcJob = Scheduler:bind("Heartbeat", "wall_climb", function()
			if Hub.Unloaded or not Settings.WallClimb then stopWallClimb(); return end
			if flyOn then return end
			local ch = Hub.getActiveChar()
			local hum = Hub.getActiveHum()
			local hrp = Hub.getActiveHRP()
			if not ch or not hum or not hrp or hum.Health <= 0 then return end
			local md = hum.MoveDirection
			if md.Magnitude < 0.05 then return end
			local flat = Vector3.new(md.X, 0, md.Z)
			if flat.Magnitude < 0.01 then return end
			flat = flat.Unit
			if wcFilterChar ~= ch then
				wcFilterChar = ch
				wcParams.FilterDescendantsInstances = { ch }
			end
			local res = workspace:Raycast(hrp.Position, flat * 2.6, wcParams)
				or workspace:Raycast(hrp.Position - Vector3.new(0, 1.4, 0), flat * 2.6, wcParams)
			if res and res.Instance and res.Instance.CanCollide and math.abs(res.Normal.Y) < 0.55 and flat:Dot(-res.Normal) > 0.1 then
				local climbSpd = math.max(20, (tonumber(Settings.WalkSpeed) or 16) * 1.1)
				local cv = hrp.AssemblyLinearVelocity
				local nv = Vector3.new(cv.X, climbSpd, cv.Z)
				hrp.Velocity = nv
				pcall(function() hrp.AssemblyLinearVelocity = nv end)
			end
		end)
	end
	JumpSec:AddToggle({
		Title = "Wall Climb",
		Default = Settings.WallClimb == true,
		Callback = function(on) Settings.WallClimb = on == true; syncWallClimb(); Hub:SaveConfig() end,
	})
	if Settings.WallClimb then syncWallClimb() end

	-- Section 4: Вода
	local WaterSec = MoveTab:AddSection(L("Вода", "Water"))
	local swimBV, swimDiedConn, swimJob = nil, nil, nil
	local swimFeat = nil
	local function stopSwim()
		swimOn = false
		if swimFeat then swimFeat.active = false end
		if swimBV then pcall(function() swimBV:Destroy() end); swimBV = nil end
		if swimDiedConn then swimDiedConn:Disconnect(); swimDiedConn = nil end
		if swimJob then swimJob:Disconnect(); swimJob = nil end
		if Hub.desiredGravity ~= nil then
			workspace.Gravity = Hub.desiredGravity
		elseif Hub.Cache.Orig.Gravity ~= nil then
			workspace.Gravity = Hub.Cache.Orig.Gravity
		end
		local hrp = Hub.getActiveHRP()
		local hum = Hub.getActiveHum()
		if hrp then zeroPartVel(hrp) end
		if hum then
			hum.AutoRotate = true
			for _, st in ipairs(Enum.HumanoidStateType:GetEnumItems()) do
				if st ~= Enum.HumanoidStateType.None then
					pcall(function() hum:SetStateEnabled(st, true) end)
				end
			end
			pcall(function() hum:ChangeState(Enum.HumanoidStateType.Running) end)
		end
	end
	swimFeat = Hub.registerFeature("air_swim", stopSwim)
	WaterSec:AddToggle({
		Title = "Swim",
		Default = false,
		Callback = function(on)
			if not on then stopSwim(); return end
			local hum = Hub.getActiveHum()
			local hrp = Hub.getActiveHRP()
			if not hum or not hrp or hum.Health <= 0 then
				notify(L("Ошибка", "Error"), L("Персонаж не найден", "Character not found"), "err")
				return
			end
			stopSwim()
			swimOn = true
			swimFeat.active = true
			workspace.Gravity = 0
			hum.AutoRotate = true
			swimBV = Instance.new("BodyVelocity")
			swimBV.Name = "MOPSI12_SwimBV"
			swimBV.Velocity = Vector3.zero
			swimBV.MaxForce = Vector3.new(math.huge, math.huge, math.huge)
			swimBV.P = 1250
			swimBV.Parent = hrp
			swimDiedConn = hum.Died:Connect(stopSwim)
			for _, st in ipairs(Enum.HumanoidStateType:GetEnumItems()) do
				if st ~= Enum.HumanoidStateType.None and st ~= Enum.HumanoidStateType.Swimming then
					pcall(function() hum:SetStateEnabled(st, false) end)
				end
			end
			pcall(function() hum:ChangeState(Enum.HumanoidStateType.Swimming) end)
			swimJob = Scheduler:bind("Heartbeat", "air_swim", function()
				if not swimOn or Hub.Unloaded then stopSwim(); return end
				local hm = Hub.getActiveHum()
				local h = Hub.getActiveHRP()
				if not hm or not h or hm.Health <= 0 then return end
				if swimBV and swimBV.Parent ~= h then swimBV.Parent = h end
				if hm:GetState() ~= Enum.HumanoidStateType.Swimming then
					pcall(function() hm:ChangeState(Enum.HumanoidStateType.Swimming) end)
				end
				local spd = math.max(tonumber(Settings.WalkSpeed) or 16, hm.WalkSpeed or 16, 16)
				local md = hm.MoveDirection
				local targetVel = Vector3.zero
				if md.Magnitude > 0.02 then
					local dir3D = md
					local c = Hub.Cache.Camera or workspace.CurrentCamera
					if c then
						local look = c.CFrame.LookVector
						local fl = Vector3.new(look.X, 0, look.Z)
						if fl.Magnitude > 0.01 then
							local comb = Vector3.new(md.X, look.Y * md:Dot(fl.Unit), md.Z)
							if comb.Magnitude > 0.001 then dir3D = comb.Unit * math.min(md.Magnitude, 1) end
						end
					end
					targetVel = dir3D * spd
				end
				if hm.Jump then targetVel = targetVel + Vector3.new(0, spd * 0.75, 0) end
				if swimBV and swimBV.Parent then swimBV.Velocity = targetVel end
				h.Velocity = targetVel
				pcall(function() h.AssemblyLinearVelocity = targetVel end)
			end)
		end,
	})

	-- Walk on Water (10Hz throttled ReadVoxels instead of 60-120Hz!)
	local wwJob, wwFloor = nil, nil
	local wwFeat = nil
	local function stopWalkWater()
		if wwFeat then wwFeat.active = false end
		if wwJob then wwJob:Disconnect(); wwJob = nil end
		if wwFloor then pcall(function() wwFloor:Destroy() end); wwFloor = nil end
		local hm = Hub.getActiveHum()
		if hm then pcall(function() hm:SetStateEnabled(Enum.HumanoidStateType.Swimming, true) end) end
	end
	wwFeat = Hub.registerFeature("walk_on_water", stopWalkWater)
	local function syncWalkWater()
		stopWalkWater()
		if not Settings.WalkOnWater then return end
		wwFeat.active = true
		wwFloor = Instance.new("Part")
		wwFloor.Name = "MOPSI12_WaterFloor"
		wwFloor.Size = Vector3.new(12, 1, 12)
		wwFloor.Transparency = 1
		wwFloor.Anchored = true
		wwFloor.CanCollide = false
		wwFloor.Parent = workspace
		wwJob = Scheduler:bind("Heartbeat", "walk_on_water", function()
			if Hub.Unloaded or not Settings.WalkOnWater then stopWalkWater(); return end
			local hm = Hub.getActiveHum()
			local h = Hub.getActiveHRP()
			if not hm or not h then return end
			pcall(function()
				hm:SetStateEnabled(Enum.HumanoidStateType.Swimming, false)
				if hm:GetState() == Enum.HumanoidStateType.Swimming then hm:ChangeState(Enum.HumanoidStateType.Running) end
			end)
			local terrain = workspace.Terrain
			if not terrain then return end
			local px = math.floor(h.Position.X / 4) * 4
			local py = math.floor(h.Position.Y / 4) * 4
			local pz = math.floor(h.Position.Z / 4) * 4
			local reg = Region3.new(Vector3.new(px - 4, py - 24, pz - 4), Vector3.new(px + 8, py + 24, pz + 8)):ExpandToGrid(4)
			local okV, mats = pcall(function() return terrain:ReadVoxels(reg, 4) end)
			local topY = nil
			if okV and type(mats) == "table" and mats.Size then
				local regMinY = reg.CFrame.Position.Y - reg.Size.Y * 0.5
				local sx, sy, sz = mats.Size.X, mats.Size.Y, mats.Size.Z
				for y = sy, 1, -1 do
					local hit = false
					for x = 1, sx do
						for z = 1, sz do
							if mats[x][y][z] == Enum.Material.Water then hit = true; break end
						end
						if hit then break end
					end
					if hit then topY = regMinY + y * 4; break end
				end
			end
			if wwFloor and wwFloor.Parent then
				if topY then
					wwFloor.CanCollide = true
					wwFloor.Position = Vector3.new(h.Position.X, topY - 0.5, h.Position.Z)
					local fo = (h.Size.Y * 0.5) + (hm.RigType == Enum.HumanoidRigType.R15 and hm.HipHeight or 2)
					if h.Position.Y < topY + fo - 0.4 then
						h.CFrame = CFrame.new(h.Position.X, topY + fo + 0.2, h.Position.Z) * (h.CFrame - h.CFrame.Position)
					end
				else
					wwFloor.CanCollide = false
				end
			end
		end, 10)
	end
	WaterSec:AddToggle({
		Title = "Walk on Water",
		Default = Settings.WalkOnWater == true,
		Callback = function(on) Settings.WalkOnWater = on == true; syncWalkWater(); Hub:SaveConfig() end,
	})
	if Settings.WalkOnWater then syncWalkWater() end

	-- No Water (10Hz ReadVoxels + JumpRequest only while ON)
	local nwJob, nwJumpConn = nil, nil
	local nwFeat = nil
	local function stopNoWater()
		if nwFeat then nwFeat.active = false end
		if nwJob then nwJob:Disconnect(); nwJob = nil end
		if nwJumpConn then nwJumpConn:Disconnect(); nwJumpConn = nil end
		local hm = Hub.getActiveHum()
		if hm then pcall(function() hm:SetStateEnabled(Enum.HumanoidStateType.Swimming, true) end) end
	end
	nwFeat = Hub.registerFeature("no_water", stopNoWater)
	local function syncNoWater()
		stopNoWater()
		if not Settings.NoWater then return end
		nwFeat.active = true
		local lastJump, lastCheck, inWater = 0, 0, false
		nwJumpConn = UserInputService.JumpRequest:Connect(function()
			if Settings.NoWater then lastJump = os.clock() end
		end)
		nwJob = Scheduler:bind("Heartbeat", "no_water", function(dt)
			if Hub.Unloaded or not Settings.NoWater then stopNoWater(); return end
			local hm = Hub.getActiveHum()
			local h = Hub.getActiveHRP()
			if hm then
				pcall(function()
					hm:SetStateEnabled(Enum.HumanoidStateType.Swimming, false)
					if hm:GetState() == Enum.HumanoidStateType.Swimming then
						hm:ChangeState(hm.FloorMaterial ~= Enum.Material.Air and Enum.HumanoidStateType.Running or Enum.HumanoidStateType.Freefall)
					end
				end)
			end
			if not hm or not h or flyOn then return end
			local now = os.clock()
			local terrain = workspace.Terrain
			if terrain and (now - lastCheck) >= 0.1 then
				lastCheck = now
				local p = h.Position
				local gx, gy, gz = math.floor(p.X / 4) * 4, math.floor(p.Y / 4) * 4, math.floor(p.Z / 4) * 4
				local reg = Region3.new(Vector3.new(gx, gy, gz), Vector3.new(gx + 4, gy + 4, gz + 4))
				local okR, mats = pcall(function() return terrain:ReadVoxels(reg, 4) end)
				inWater = okR and type(mats) == "table" and mats[1] and mats[1][1] and mats[1][1][1] == Enum.Material.Water or false
			end
			if inWater then
				local v = h.AssemblyLinearVelocity
				local vx, vy, vz = v.X, v.Y, v.Z
				local changed = false
				if hm.FloorMaterial == Enum.Material.Air and (now - lastJump) > 0.35 then
					vy = math.max(vy - workspace.Gravity * 0.65 * (dt or 0.016), -55)
					changed = true
				end
				local md = hm.MoveDirection
				if md.Magnitude > 0.05 and Vector3.new(vx, 0, vz).Magnitude < hm.WalkSpeed * 0.92 then
					local flat = Vector3.new(md.X, 0, md.Z).Unit * hm.WalkSpeed
					vx, vz = flat.X, flat.Z
					changed = true
				end
				if changed then h.AssemblyLinearVelocity = Vector3.new(vx, vy, vz) end
			end
		end)
	end
	WaterSec:AddToggle({
		Title = "No Water",
		Default = Settings.NoWater == true,
		Callback = function(on) Settings.NoWater = on == true; syncNoWater(); Hub:SaveConfig() end,
	})
	if Settings.NoWater then syncNoWater() end

	-- Section 5: Транспорт
	local VehSec = MoveTab:AddSection(L("Транспорт", "Vehicle"))
	local vehFlyOn, vehFlyJob, vehBV, vehBG = false, nil, nil, nil
	local vehFlyFeat = nil
	local function stopVehFly()
		vehFlyOn = false
		if vehFlyFeat then vehFlyFeat.active = false end
		if vehFlyJob then vehFlyJob:Disconnect(); vehFlyJob = nil end
		if vehBV then pcall(function() vehBV:Destroy() end); vehBV = nil end
		if vehBG then pcall(function() vehBG:Destroy() end); vehBG = nil end
	end
	vehFlyFeat = Hub.registerFeature("veh_fly", stopVehFly)
	VehSec:AddToggle({
		Title = "Vehicle Fly",
		Default = false,
		Callback = function(on)
			if not on then stopVehFly(); return end
			stopVehFly()
			vehFlyOn = true
			vehFlyFeat.active = true
			vehFlyJob = Scheduler:bind("Heartbeat", "veh_fly", function()
				if not vehFlyOn or Hub.Unloaded then stopVehFly(); return end
				local hm = Hub.getActiveHum()
				local seat = hm and hm.SeatPart
				if not seat or not seat:IsA("BasePart") then
					if vehBV then pcall(function() vehBV:Destroy() end); vehBV = nil end
					if vehBG then pcall(function() vehBG:Destroy() end); vehBG = nil end
					return
				end
				local root = seat.AssemblyRootPart or seat
				if not vehBV or vehBV.Parent ~= root then
					if vehBV then pcall(function() vehBV:Destroy() end) end
					vehBV = Instance.new("BodyVelocity")
					vehBV.MaxForce = Vector3.new(math.huge, math.huge, math.huge)
					vehBV.Velocity = Vector3.zero
					vehBV.Parent = root
				end
				if not vehBG or vehBG.Parent ~= root then
					if vehBG then pcall(function() vehBG:Destroy() end) end
					vehBG = Instance.new("BodyGyro")
					vehBG.MaxTorque = Vector3.new(math.huge, math.huge, math.huge)
					vehBG.P = 9000
					vehBG.CFrame = root.CFrame
					vehBG.Parent = root
				end
				local c = Hub.Cache.Camera or workspace.CurrentCamera
				local cf = c and c.CFrame or root.CFrame
				local mv = Vector3.zero
				if not UserInputService:GetFocusedTextBox() then
					if UserInputService:IsKeyDown(Enum.KeyCode.W) then mv = mv + cf.LookVector end
					if UserInputService:IsKeyDown(Enum.KeyCode.S) then mv = mv - cf.LookVector end
					if UserInputService:IsKeyDown(Enum.KeyCode.D) then mv = mv + cf.RightVector end
					if UserInputService:IsKeyDown(Enum.KeyCode.A) then mv = mv - cf.RightVector end
					if UserInputService:IsKeyDown(Enum.KeyCode.Space) or UserInputService:IsKeyDown(Enum.KeyCode.E) then mv = mv + Vector3.new(0, 1, 0) end
					if UserInputService:IsKeyDown(Enum.KeyCode.LeftControl) or UserInputService:IsKeyDown(Enum.KeyCode.Q) then mv = mv - Vector3.new(0, 1, 0) end
				end
				if mv.Magnitude < 0.05 and hm.MoveDirection.Magnitude > 0.05 then
					local fl = Vector3.new(cf.LookVector.X, 0, cf.LookVector.Z)
					local fr = Vector3.new(cf.RightVector.X, 0, cf.RightVector.Z)
					mv = cf.LookVector * (fl.Magnitude > 0.01 and hm.MoveDirection:Dot(fl.Unit) or 0)
						+ cf.RightVector * (fr.Magnitude > 0.01 and hm.MoveDirection:Dot(fr.Unit) or 0)
				end
				vehBV.Velocity = mv.Magnitude > 0.01 and (mv.Unit * (tonumber(Settings.VehicleFlySpeed) or 80)) or Vector3.zero
				vehBG.CFrame = CFrame.new(root.Position, root.Position + Vector3.new(cf.LookVector.X, 0, cf.LookVector.Z))
			end)
		end,
	})
	local vfSlider = VehSec:AddSlider({
		Title = L("Скорость Vehicle Fly", "Vehicle Fly Speed"),
		Min = 10, Max = 300, Step = 1,
		Default = math.clamp(tonumber(Settings.VehicleFlySpeed) or 80, 10, 300),
		Callback = function(v) Settings.VehicleFlySpeed = v; Hub:SaveConfig() end,
	})
	VehSec:AddInput({
		Title = L("Ввести скорость Vehicle Fly", "Enter Vehicle Fly Speed"),
		Placeholder = L("Число", "Number"),
		Numeric = true, ClearOnSubmit = true,
		Callback = function(raw)
			local n = tonumber(raw)
			if n and n > 0 then Settings.VehicleFlySpeed = n; vfSlider:SetValue(math.clamp(n, 10, 300), true); Hub:SaveConfig() end
		end,
	})

	local vehSpdJob = nil
	local vehSpdFeat = Hub.registerFeature("veh_speed", function()
		if vehSpdJob then vehSpdJob:Disconnect(); vehSpdJob = nil end
	end)
	VehSec:AddToggle({
		Title = "Vehicle Speed",
		Default = false,
		Callback = function(on)
			if vehSpdJob then vehSpdJob:Disconnect(); vehSpdJob = nil end
			vehSpdFeat.active = on == true
			if not on then return end
			vehSpdJob = Scheduler:bind("Heartbeat", "veh_speed", function()
				if vehFlyOn or Hub.Unloaded then return end
				local hm = Hub.getActiveHum()
				local seat = hm and hm.SeatPart
				if not seat or not seat:IsA("BasePart") then return end
				local root = seat.AssemblyRootPart or seat
				local thr = 0
				if seat:IsA("VehicleSeat") and math.abs(seat.ThrottleFloat) > 0.05 then
					thr = seat.ThrottleFloat
				elseif not UserInputService:GetFocusedTextBox() then
					if UserInputService:IsKeyDown(Enum.KeyCode.W) then thr = 1
					elseif UserInputService:IsKeyDown(Enum.KeyCode.S) then thr = -1 end
				end
				if math.abs(thr) > 0.05 then
					local fwd = Vector3.new(seat.CFrame.LookVector.X, 0, seat.CFrame.LookVector.Z)
					if fwd.Magnitude > 0.01 then
						local cv = root.AssemblyLinearVelocity
						local t = fwd.Unit * (thr * (tonumber(Settings.VehicleSpeed) or 100))
						root.AssemblyLinearVelocity = Vector3.new(t.X, cv.Y, t.Z)
					end
				end
			end)
		end,
	})
	local vsSlider = VehSec:AddSlider({
		Title = L("Скорость транспорта", "Vehicle Speed"),
		Min = 10, Max = 300, Step = 1,
		Default = math.clamp(tonumber(Settings.VehicleSpeed) or 100, 10, 300),
		Callback = function(v) Settings.VehicleSpeed = v; Hub:SaveConfig() end,
	})
	VehSec:AddInput({
		Title = L("Ввести скорость транспорта", "Enter Vehicle Speed"),
		Placeholder = L("Число", "Number"),
		Numeric = true, ClearOnSubmit = true,
		Callback = function(raw)
			local n = tonumber(raw)
			if n and n > 0 then Settings.VehicleSpeed = n; vsSlider:SetValue(math.clamp(n, 10, 300), true); Hub:SaveConfig() end
		end,
	})

	-- Section 6: Телепорт (ClickTeleport listeners connected ONLY while ON!)
	local TpSec = MoveTab:AddSection(L("Телепорт", "Teleport"))
	local ctC1, ctC2 = nil, nil
	local ctFeat = nil
	local function stopClickTP()
		if ctFeat then ctFeat.active = false end
		if ctC1 then ctC1:Disconnect(); ctC1 = nil end
		if ctC2 then ctC2:Disconnect(); ctC2 = nil end
	end
	ctFeat = Hub.registerFeature("click_tp", stopClickTP)
	local function syncClickTP()
		stopClickTP()
		if not Settings.ClickTeleport then return end
		ctFeat.active = true
		local mouse = LP:GetMouse()
		local touchObj, touchStart, touchTime = nil, nil, 0
		ctC1 = UserInputService.InputBegan:Connect(function(inp, gp)
			if Hub.Unloaded or gp or not Settings.ClickTeleport then return end
			if inp.UserInputType == Enum.UserInputType.MouseButton1 then
				local ctrl = UserInputService:IsKeyDown(Enum.KeyCode.LeftControl) or UserInputService:IsKeyDown(Enum.KeyCode.RightControl)
				if ctrl and mouse.Target then
					local ch = Hub.getActiveChar()
					if ch and ch:FindFirstChild("HumanoidRootPart") then ch:MoveTo(mouse.Hit.Position) end
				end
			elseif inp.UserInputType == Enum.UserInputType.Touch then
				touchObj = inp; touchStart = inp.Position; touchTime = os.clock()
			end
		end)
		ctC2 = UserInputService.InputEnded:Connect(function(inp, gp)
			if Hub.Unloaded or not Settings.ClickTeleport then return end
			if inp.UserInputType == Enum.UserInputType.Touch and inp == touchObj then
				local sp, st = touchStart, touchTime
				touchObj = nil; touchStart = nil
				if gp or not sp then return end
				if (inp.Position - sp).Magnitude > 14 or (os.clock() - st) > 0.35 then return end
				if mouse.Target then
					local ch = Hub.getActiveChar()
					if ch and ch:FindFirstChild("HumanoidRootPart") then ch:MoveTo(mouse.Hit.Position) end
				end
			end
		end)
	end
	TpSec:AddToggle({
		Title = "Click Teleport",
		Default = Settings.ClickTeleport == true,
		Callback = function(on)
			Settings.ClickTeleport = on == true
			syncClickTP()
			Hub:SaveConfig()
			if on then
				notify("Click Teleport", L("CTRL + Клик или тап на телефоне", "CTRL + Click or tap on mobile"), "ok", 4)
			end
		end,
	})
	if Settings.ClickTeleport then syncClickTP() end
	TpSec:AddButton({
		Title = "Skydive",
		Callback = function()
			local hrp = Hub.getActiveHRP()
			if hrp then hrp.CFrame = hrp.CFrame + Vector3.new(0, 500, 0) end
		end,
	})

	-- Section 7: Точки телепорта
	local WpSec = MoveTab:AddSection(L("Точки телепорта", "Waypoints"))
	local placeKey = tostring(game.PlaceId)
	if type(Settings.Waypoints) ~= "table" then Settings.Waypoints = {} end
	if type(Settings.Waypoints[placeKey]) ~= "table" then Settings.Waypoints[placeKey] = {} end
	local wpMap = Settings.Waypoints[placeKey]
	local wpInputName = ""
	local wpSelected = nil
	local function getWpNames()
		local arr = {}
		for k in pairs(wpMap) do table.insert(arr, k) end
		table.sort(arr)
		return arr
	end
	local function tpToWp(name)
		local data = name and wpMap[name]
		if type(data) ~= "table" or #data < 12 then
			notify(L("Ошибка", "Error"), L("Точка не найдена", "Waypoint not found"), "err")
			return
		end
		local hrp = Hub.getActiveHRP()
		if hrp then
			hrp.CFrame = CFrame.new(table.unpack(data, 1, 12))
			notify(L("Телепорт", "Teleport"), L("Точка: ", "Waypoint: ") .. tostring(name), "ok", 2)
		end
	end
	WpSec:AddInput({
		Title = L("Название точки", "Waypoint Name"),
		Placeholder = L("Пусто = авто", "Empty = auto"),
		Default = "",
		Callback = function(raw) wpInputName = tostring(raw or "") end,
	})
	local wpDD = WpSec:AddDropdown({
		Title = L("Сохранённые точки", "Saved Waypoints"),
		Options = getWpNames(),
		Default = "",
		Searchable = true,
		Callback = function(pick)
			if pick and wpMap[pick] then wpSelected = pick; tpToWp(pick) end
		end,
	})
	WpSec:AddButton({
		Title = L("Сохранить текущую позицию", "Save Current Position"),
		Callback = function()
			local hrp = Hub.getActiveHRP()
			if not hrp then notify(L("Ошибка", "Error"), L("Персонаж не найден", "Character not found"), "err"); return end
			local nm = wpInputName:match("^%s*(.-)%s*$")
			if not nm or nm == "" then
				local pfx = L("Точка ", "Point ")
				local i = 1
				while wpMap[pfx .. i] do i = i + 1 end
				nm = pfx .. i
			end
			wpMap[nm] = { hrp.CFrame:GetComponents() }
			wpSelected = nm
			wpDD:SetOptions(getWpNames())
			Hub:SaveConfig()
			notify(L("Точка сохранена", "Waypoint Saved"), nm, "ok", 2)
		end,
	})
	WpSec:AddButton({
		Title = L("Телепортироваться к выбранной", "Teleport to Selected"),
		Callback = function()
			if not wpSelected or not wpMap[wpSelected] then
				notify(L("Ошибка", "Error"), L("Сначала выберите точку", "Select a waypoint first"), "err")
				return
			end
			tpToWp(wpSelected)
		end,
	})
	WpSec:AddButton({
		Title = L("Удалить выбранную точку", "Delete Selected Waypoint"),
		Callback = function()
			if not wpSelected or not wpMap[wpSelected] then
				notify(L("Ошибка", "Error"), L("Сначала выберите точку", "Select a waypoint first"), "err")
				return
			end
			local old = wpSelected
			wpMap[old] = nil
			wpSelected = nil
			wpDD:SetOptions(getWpNames())
			Hub:SaveConfig()
			notify(L("Точка удалена", "Waypoint Deleted"), old, "ok", 2)
		end,
	})
	WpSec:AddButton({
		Title = L("Очистить все точки", "Clear All Waypoints"),
		Callback = function()
			table.clear(wpMap)
			wpSelected = nil
			wpDD:SetOptions({})
			Hub:SaveConfig()
			notify(L("Точки", "Waypoints"), L("Все точки удалены", "All waypoints cleared"), "info", 2)
		end,
	})

	-- Section 8: Запись маршрута
	local RecSec = MoveTab:AddSection(L("Запись маршрута", "Route Recorder"))
	local recFrames = {}
	local recording, playing = false, false
	local recJob, playJob = nil, nil
	local recPara = RecSec:AddParagraph({ Title = L("Статус записи", "Recording Status"), Content = L("Готово к записи", "Ready to record") })
	local function stopRec()
		recording = false
		if recJob then recJob:Disconnect(); recJob = nil end
	end
	local function stopPlay()
		playing = false
		if playJob then playJob:Disconnect(); playJob = nil end
	end
	Hub.registerFeature("route_recorder", function() stopRec(); stopPlay() end)

	RecSec:AddButton({
		Title = L("Начать запись", "Start Recording"),
		Callback = function()
			if playing then return end
			stopRec()
			table.clear(recFrames)
			recording = true
			local t0 = os.clock()
			recJob = Scheduler:bind("Heartbeat", "route_rec", function()
				if not recording or Hub.Unloaded then stopRec(); return end
				local hrp = Hub.getActiveHRP()
				if hrp then table.insert(recFrames, { cf = hrp.CFrame, t = os.clock() - t0 }) end
			end)
			recPara:SetContent(L("Идёт запись...", "Recording..."))
		end,
	})
	RecSec:AddButton({
		Title = L("Остановить запись", "Stop Recording"),
		Callback = function()
			stopRec()
			recPara:SetContent(L("Записано кадров: ", "Frames recorded: ") .. tostring(#recFrames))
		end,
	})
	RecSec:AddButton({
		Title = L("Воспроизвести (Цикл)", "Play (Loop)"),
		Callback = function()
			if #recFrames == 0 then
				recPara:SetContent(L("Нет записи!", "No recording!"))
				return
			end
			stopRec(); stopPlay()
			playing = true
			local t0, idx = os.clock(), 1
			playJob = Scheduler:bind("Heartbeat", "route_play", function()
				if not playing or Hub.Unloaded then stopPlay(); return end
				local hrp = Hub.getActiveHRP()
				local hm = Hub.getActiveHum()
				if not hrp or not hm or hm.Health <= 0 then return end
				local el = os.clock() - t0
				while idx < #recFrames and recFrames[idx + 1].t <= el do idx = idx + 1 end
				zeroPartVel(hrp)
				hrp.CFrame = recFrames[idx].cf
				if idx >= #recFrames and el >= recFrames[#recFrames].t then
					idx = 1; t0 = os.clock()
				end
			end)
			recPara:SetContent(L("Воспроизведение...", "Playing..."))
		end,
	})
	RecSec:AddButton({
		Title = L("Остановить воспроизведение", "Stop Playback"),
		Callback = function()
			stopPlay()
			recPara:SetContent(L("Остановлено", "Stopped"))
		end,
	})
end

-- ============================================================================
-- 15.5. Tabs: Анимации + Свои анимации (R15, Inline Catalog)
-- ============================================================================

do
	local EMOTES = {
		["2 Baddies Dance Move - NCT 127"] = 12259828678,
		["Agree"] = 4841397952,
		["Air Dance"] = 4555782893,
		["Air Guitar"] = 15505454268,
		["Alo Yoga Pose - Lotus Position"] = 12507085924,
		["Alo Yoga Pose - Triangle"] = 12507084541,
		["Alo Yoga Pose - Warrior II"] = 12507083048,
		["ALTÉGO - Couldn’t Care Less"] = 107875941017127,
		["Annyeong (안녕)"] = 9527883498,
		["AOK - Tai Verdes"] = 7942885103,
		["Applaud"] = 5915693819,
		["Arm Twist"] = 10713968716,
		["Around Town"] = 3303391864,
		["Ay-Yo-Dance-Move-NCT-127"] = 12804157977,
		["Baby Dance"] = 4265725525,
		["Baby Queen - Air Guitar & Knee Slide"] = 14352335202,
		["Baby Queen - Bouncy Twirl"] = 14352343065,
		["Baby Queen - Dramatic Bow"] = 14352337694,
		["Baby Queen - Face Frame"] = 14352340648,
		["Baby Queen - Strut"] = 14352362059,
		["Beauty Touchdown"] = 16302968986,
		["Beckon"] = 5230598276,
		["BLACKPINK - Lovesick Girls"] = 16874472321,
		["BLACKPINK As If It's Your Last"] = 18855536648,
		["BLACKPINK Boombayah Emote"] = 16553164850,
		["BLACKPINK DDU-DU DDU-DU"] = 16553170471,
		["BLACKPINK Don't know what to do"] = 18855531354,
		["BLACKPINK Ice Cream"] = 16181797368,
		["BLACKPINK JENNIE You and Me"] = 15439356296,
		["BLACKPINK JISOO Flower"] = 15439354020,
		["BLACKPINK Kill This Love"] = 16181798319,
		["BLACKPINK LISA Money"] = 15679623052,
		["BLACKPINK Pink Venom - Get em Get em Get em"] = 14548619594,
		["BLACKPINK Pink Venom - I Bring the Pain Like…"] = 14548620495,
		["BLACKPINK Pink Venom - Straight to Ya Dome"] = 14548621256,
		["BLACKPINK ROSÉ On The Ground"] = 15679624464,
		["BLACKPINK Shut Down - Part 1"] = 14901306096,
		["BLACKPINK Shut Down - Part 2"] = 14901308987,
		["BLACKPINK-How-You-Like-That"] = 16874470507,
		["Block Partier"] = 6862022283,
		["Bodybuilder"] = 3333387824,
		["Bone Chillin' Bop"] = 15122972413,
		["Boom Boom Clap - George Ezra"] = 10370346995,
		["Bored"] = 5230599789,
		["Borock's Rage"] = 3236842542,
		["Boxing Punch - KSI"] = 7202863182,
		["Break Dance"] = 5915648917,
		["Bunny Hop"] = 4641985101,
		["BURBERRY LOLA  ATTITUDE - GEM"] = 10147815602,
		["BURBERRY LOLA ATTITUDE - BLOOM"] = 10147817997,
		["BURBERRY LOLA ATTITUDE - HYDRO"] = 10147823318,
		["BURBERRY LOLA ATTITUDE - NIMBUS"] = 10147821284,
		["Cartwheel - George Ezra"] = 10370351535,
		["Celebrate"] = 3338097973,
		["Cha-Cha"] = 6862001787,
		["Cha-Cha 2"] = 3695322025,
		["Chappell Roan HOT TO GO!"] = 85267023718407,
		["Charli xcx - Apple Dance"] = 18946844622,
		["Chicken Dance"] = 4841399916,
		["Chill Vibes - George Ezra"] = 10370353969,
		["Cobra Arms - Tai   Verdes"] = 7942890105,
		["Confused"] = 4940561610,
		["Country Line  Dance - Lil Nas X"] = 5915712534,
		["Cower"] = 4940563117,
		["Cuco - Levitate"] = 15698404340,
		["Curtsy"] = 4555816777,
		["d4vd - Backflip"] = 15693621070,
		["Dancing' Shoes - Twenty One"] = 7404878500,
		["Dash"] = 582855105,
		["Dave's Spin Move - Glass Animals"] = 16272432203,
		["DearALICE - Ariana"] = 134318425949290,
		["Disagree"] = 4841401869,
		["Dismissive Wave"] = 3333272779,
		["Dizzy"] = 3361426436,
		["Dolphin Dance"] = 5918726674,
		["Dorky Dance"] = 4212455378,
		["Drum Master - Royal Blood"] = 6531483720,
		["Drum Solo - Royal Blood"] = 6532839007,
		["Drummer Moves - Twenty One"] = 7422527690,
		["Elton John - Cat Man"] = 11444441914,
		["Elton John - Elevate"] = 11394033602,
		["Elton John - Heart Skip"] = 11309255148,
		["Elton John - Piano Jump"] = 11453082181,
		["Elton John - Rock Out"] = 11753474067,
		["Elton John - Still Standing"] = 11444443576,
		["ericdoa - dance"] = 15698402762,
		["Fancy Feet"] = 3333432454,
		["Fashion"] = 3333331310,
		["Fashion Klossette - Runway my way"] = 80995190624232,
		["Fashion Roadkill"] = 136831243854748,
		["Fashion Spin"] = 131669256082047,
		["Fashionable"] = 3333331310,
		["Fast Hands"] = 4265701731,
		["Festive Dance"] = 15679621440,
		["Fishing"] = 3334832150,
		["Flex Walk"] = 15505459811,
		["Floor Rock Freeze - Tommy Hilfiger"] = 10214314957,
		["Floss Dance"] = 5917459365,
		["Flowing Breeze"] = 7465946930,
		["Frosty Flair - Tommy Hilfiger"] = 10214311282,
		["Gashina - SUNMI"] = 9527886709,
		["Get Out"] = 3333272779,
		["GloRilla - \"Tomorrow\" Dance"] = 15689278184,
		["Godlike"] = 3337994105,
		["Greatest"] = 3338042785,
		["Haha"] = 3337966527,
		["Happy"] = 4841405708,
		["Heisman Pose"] = 3695263073,
		["Hello"] = 3344650532,
		["Hero Landing"] = 5104344710,
		["High Hands"] = 9710985298,
		["High Wave"] = 5915690960,
		["HIPMOTION - Amaarae"] = 16572740012,
		["Hips Poppin' - Zara Larsson"] = 6797888062,
		["HOLIDAY Dance - Lil Nas X (LNX)"] = 5937558680,
		["HUGO Let's Drive!"] = 17360699557,
		["Hwaiting (화이팅)"] = 9527885267,
		["Hype Dance"] = 3695333486,
		["Hyperfast  5G Dance Move"] = 9408617181,
		["Idol"] = 4101966434,
		["Imagine Dragons - “Bones” Dance"] = 15689279687,
		["It Ain't My Fault - Zara Larsson"] = 6797891807,
		["Jacks"] = 3338066331,
		["Jawny - Stomp"] = 16392075853,
		["Jumping Cheer"] = 5895324424,
		["Jumping Wave"] = 4940564896,
		["KATSEYE - Touch"] = 135876612109535,
		["Keeping Time"] = 4555808220,
		["Kick It Dance Move - NCT 127"] = 12259826609,
		["Lasso Turn - Tai Verdes"] = 7942896991,
		["Line Dance"] = 4049037604,
		["Louder"] = 3338083565,
		["M3GAN's Dance"] = 99649534578309,
		["Mae Stephens - Piano Hands"] = 16553163212,
		["Mae Stephens – Arm Wave"] = 16584481352,
		["Man City Backflip"] = 13694100677,
		["Man-City-Bicycle-Kick"] = 13421057998,
		["Man-City-Scorpion-Kick"] = 13694096724,
		["Mean Girls Dance Break"] = 15963314052,
		["Mean Mug - Tommy Hilfiger"] = 10214317325,
		["Mini Kong"] = 17000021306,
		["Monkey"] = 3333499508,
		["NBA Monster Dunk"] = 132748833449150,
		["NBA WNBA Fadeaway"] = 18526362841,
		["Nicki Minaj Anaconda"] = 15571450952,
		["Nicki Minaj Boom Boom Boom"] = 15571448688,
		["Nicki Minaj Starships"] = 15571453761,
		["Nicki Minaj That's That Super Bass"] = 15571446961,
		["Old Town Road Dance - Lil Nas X"] = 5937560570,
		["Olivia Rodrigo Fall Back to Float"] = 15549124879,
		["Olivia Rodrigo good 4 u"] = 15517862739,
		["Olivia Rodrigo Head Bop"] = 15517864808,
		["Olympic Dismount"] = 18665825805,
		["On The Outside - Twenty One"] = 7422779536,
		["Panini Dance - Lil Nas X (LNX)"] = 5915713518,
		["Paris Hilton - Checking My Angles"] = 15392752812,
		["Paris Hilton - Iconic IT-Grrrl"] = 15392756794,
		["Paris Hilton - Sliving For The Groove"] = 15392759696,
		["Paris Hilton Sanasa"] = 16126469463,
		["Point2"] = 3344585679,
		["Power Blast"] = 4841403964,
		["Quiet Waves"] = 7465981288,
		["Rasputin – Boney M."] = 114872820353992,
		["Rise-Above-The-Chainsmokers"] = 12992262118,
		["Robot"] = 3338025566,
		["Robot M3GAN"] = 125803725853577,
		["Rock Guitar - Royal Blood"] = 6532134724,
		["Rock n Roll"] = 15505458452,
		["Rock On"] = 5915714366,
		["Rock Out - Bebe Rexha"] = 18225053113,
		["Rock Star - Royal Blood"] = 10714400171,
		["Rodeo Dance - Lil Nas X (LNX)"] = 5918728267,
		["Rolling Stones Guitar Strum"] = 18148804340,
		["Sad"] = 4841407203,
		["Salute"] = 3333474484,
		["Samba"] = 6869766175,
		["Sandwich Dance"] = 4406555273,
		["Saturday Dance - Twenty One"] = 7422807549,
		["Secret Handshake Dance"] = 71243990877913,
		["Show Dem Wrists -KSI"] = 7198989668,
		["Shrek Roar"] = 18524313628,
		["Shrug"] = 3334392772,
		["Shuffle"] = 17748314784,
		["Shy"] = 3337978742,
		["Side to Side"] = 3333136415,
		["Sidekicks - George Ezra"] = 10370362157,
		["Skadoosh Emote - Kung Fu Panda 4"] = 16371217304,
		["Skibidi Toilet - Titan Speakerman Laser Spin"] = 134283166482394,
		["Sleep"] = 4686925579,
		["Sneaky"] = 3334424322,
		["Sol de Janeiro - Samba"] = 16270690701,
		["SpongeBob Dance"] = 18443245017,
		["SpongeBob Imaginaaation 🌈"] = 18443237526,
		["Stadium"] = 3338055167,
		["Sticker Dance Move - NCT 127"] = 12259825026,
		["Stray Kids Walkin On Water"] = 125064469983655,
		["Sturdy Dance - Ice Spice"] = 17746180844,
		["Super Charge"] = 10478338114,
		["Superhero Reveal"] = 3695373233,
		["Swag Walk"] = 10478341260,
		["Swan Dance"] = 7465997989,
		["Swish"] = 3361481910,
		["Swoosh"] = 3361481910,
		["T"] = 3338010159,
		["Take Me Under - Zara Larsson"] = 6797890377,
		["Tantrum"] = 5104341999,
		["Team USA Breaking Emote"] = 18526288497,
		["Thanos Happy Jump - Squid Game"] = 97611664803614,
		["The Conductor - George Ezra"] = 10370359115,
		["The Weeknd Opening Night"] = 133110725387025,
		["The Weeknd Starboy Strut"] = 71105746210464,
		["The Zabb"] = 129470135909814,
		["Tilt"] = 3334538554,
		["TMNT Dance"] = 18665811005,
		["Tommy - Archer"] = 13823324057,
		["Top Rock"] = 3361276673,
		["Tree"] = 4049551434,
		["TWICE ABCD by Nayeon"] = 18933706381,
		["TWICE Feel Special"] = 14899980745,
		["TWICE I GOT YOU part 1"] = 16215030041,
		["TWICE I GOT YOU part 2"] = 16256203246,
		["TWICE Like Ooh-Ahh"] = 14123781004,
		["TWICE LIKEY"] = 14899979575,
		["TWICE Pop by Nayeon"] = 13768941455,
		["TWICE Strategy"] = 97311229290836,
		["TWICE Takedown"] = 140182843839424,
		["TWICE TAKEDOWN DANCE 2"] = 127104635954695,
		["TWICE-Fancy"] = 13520524517,
		["TWICE-Moonlight-Sunrise"] = 12714233242,
		["TWICE-Pop-by-Nayeon"] = 13768941455,
		["TWICE-Set-Me-Free-Dance-1"] = 12714228341,
		["TWICE-Set-Me-Free-Dance-2"] = 12714231087,
		["TWICE-The-Feels"] = 12874447851,
		["TWICE-What-Is-Love"] = 13327655243,
		["Twirl"] = 3334968680,
		["Ud'zal's Summoning"] = 3303161675,
		["Up and Down - Twenty One"] = 7422797678,
		["Uprise - Tommy Hilfiger"] = 10275008655,
		["V Pose - Tommy Hilfiger"] = 10214319518,
		["Vans Ollie"] = 18305395285,
		["Victory - 24kGoldn"] = 9178377686,
		["Victory Dance"] = 15505456446,
		["Vroom Vroom"] = 18526397037,
		["Wake Up Call - KSI"] = 7199000883,
		["Wanna play?"] = 16646423316,
		["Wisp - air guitar"] = 17370775305,
		["Y"] = 4349285876,
		["You can't sit with us - Sunmi"] = 9983520970,
		["Young-hee Head Spin - Squid Game"] = 112011282168475,
		["Yungblud Happier Jump"] = 15609995579,
		["YUNGBLUD – HIGH KICK"] = 14022936101,
		["Zombie"] = 10714089137,
	}

	local ANIM_PACKS = {
		["Adidas Aura"] = { Idle=110211186840347, Idle2=114191137265065, Idle3=99129837931148, Walk=83842218823011, Run=118320322718866, Jump=109996626521204, Climb=97824616490448, Fall=95603166884636, Swim=134530128383903, SwimIdle=94922130551805, Weight=9, Weight2=1 },
		["Adidas Community"] = { Idle=122257458498464, Idle2=102357151005774, Idle3=89262795687364, Walk=122150855457006, Run=82598234841035, Jump=75290611992385, Climb=88763136693023, Fall=98600215928904, Swim=133308483266208, SwimIdle=109346520324160, Weight=9, Weight2=1 },
		["Adidas Sports"] = { Idle=18537376492, Idle2=18537371272, Idle3=18537374150, Walk=18537392113, Run=18537384940, Jump=18537380791, Climb=18537363391, Fall=18537367238, Swim=18537389531, SwimIdle=18537387180, Weight=9, Weight2=1 },
		["Astronaut"] = { Idle=891621366, Idle2=891633237, Idle3=1047759695, Walk=891667138, Run=891636393, Jump=891627522, Climb=891609353, Fall=891617961, Swim=891639666, SwimIdle=891663592, Weight=9, Weight2=1 },
		["Blocky Mech"] = { Idle=4417977954, Idle2=4417978624, Idle3=4441285342, Walk=2510202577, Run=4417979645, Jump=2510197830, Climb=2510192778, Fall=2510195892, Swim=2510199791, SwimIdle=2510201162, Weight=9, Weight2=1 },
		["Bold"] = { Idle=16738333868, Idle2=16738334710, Idle3=16738335517, Walk=16738340646, Run=16738337225, Jump=16738336650, Climb=16738332169, Fall=16738333171, Swim=16738339158, SwimIdle=16738339817, Weight=9, Weight2=1 },
		["Borock"] = { Idle=3293641938, Idle2=3293642554, Idle3=3710131919, Walk=2510202577, Run=3236836670, Jump=2510197830, Climb=2510192778, Fall=2510195892, Swim=2510199791, SwimIdle=2510201162, Weight=9, Weight2=1 },
		["Bubbly"] = { Idle=910004836, Idle2=910009958, Idle3=1018536639, Walk=910034870, Run=910025107, Jump=910016857, Climb=909997997, Fall=910001910, Swim=910028158, SwimIdle=910030921, Weight=9, Weight2=1 },
		["Cartoony"] = { Idle=742637544, Idle2=742638445, Idle3=885477856, Walk=742640026, Run=742638842, Jump=742637942, Climb=742636889, Fall=742637151, Swim=742639220, SwimIdle=742639812, Weight=9, Weight2=1 },
		["Catwalk Glam"] = { Idle=133806214992291, Idle2=94970088341563, Idle3=87105332133518, Walk=109168724482748, Run=81024476153754, Jump=116936326516985, Climb=119377220967554, Fall=92294537340807, Swim=134591743181628, SwimIdle=98854111361360, Weight=9, Weight2=1 },
		["Confident"] = { Idle=1069977950, Idle2=1069987858, Idle3=1116160740, Walk=1070017263, Run=1070001516, Jump=1069984524, Climb=1069946257, Fall=1069973677, Swim=1070009914, SwimIdle=1070012133, Weight=9, Weight2=1 },
		["Cowboy"] = { Idle=1014390418, Idle2=1014398616, Idle3=1159487651, Walk=1014421541, Run=1014401683, Jump=1014394726, Climb=1014380606, Fall=1014384571, Swim=1014406523, SwimIdle=1014411816, Weight=9, Weight2=1 },
		["Elder"] = { Idle=845397899, Idle2=845400520, Idle3=901160519, Walk=845403856, Run=845386501, Jump=845398858, Climb=845392038, Fall=845396048, Swim=845401742, SwimIdle=845403127, Weight=9, Weight2=1 },
		["Ghost"] = { Idle=616006778, Idle2=616008087, Idle3=616008087, Walk=616013216, Run=616013216, Jump=616008936, Climb=0, Fall=616005863, Swim=616011509, SwimIdle=616012453, Weight=9, Weight2=1 },
		["Ghost 2"] = { Idle=1151221899, Idle2=1151221899, Idle3=0, Walk=1151221899, Run=1151221899, Jump=1151221899, Climb=0, Fall=1151221899, Swim=16738339158, SwimIdle=1151221899, Weight=9, Weight2=1 },
		["Knight"] = { Idle=657595757, Idle2=657568135, Idle3=885499184, Walk=657552124, Run=657564596, Jump=658409194, Climb=658360781, Fall=657600338, Swim=657560551, SwimIdle=657557095, Weight=9, Weight2=1 },
		["Levitation"] = { Idle=616006778, Idle2=616008087, Idle3=886862142, Walk=616013216, Run=616010382, Jump=616008936, Climb=616003713, Fall=616005863, Swim=616011509, SwimIdle=616012453, Weight=9, Weight2=1 },
		["Mage"] = { Idle=707742142, Idle2=707855907, Idle3=885508740, Walk=707897309, Run=707861613, Jump=707853694, Climb=707826056, Fall=707829716, Swim=707876443, SwimIdle=707894699, Weight=9, Weight2=1 },
		["Mocap"] = { Idle=913367814, Idle2=913373430, Idle3=0, Walk=913402848, Run=913376220, Jump=913370268, Climb=913362637, Fall=913365531, Swim=913384386, SwimIdle=913389285, Weight=9, Weight2=1 },
		["Mr. Toilet"] = { Idle=4417977954, Idle2=4417978624, Idle3=4441285342, Walk=2510202577, Run=4417979645, Jump=2510197830, Climb=2510192778, Fall=2510195892, Swim=2510199791, SwimIdle=2510201162, Weight=9, Weight2=1 },
		["NFL Animation"] = { Idle=92080889861410, Idle2=74451233229259, Idle3=80884010501210, Walk=110358958299415, Run=117333533048078, Jump=119846112151352, Climb=134630013742019, Fall=129773241321032, Swim=132697394189921, SwimIdle=79090109939093, Weight=9, Weight2=1 },
		["Ninja"] = { Idle=656117400, Idle2=656118341, Idle3=886742569, Walk=656121766, Run=656118852, Jump=656117878, Climb=656114359, Fall=656115606, Swim=656119721, SwimIdle=656121397, Weight=9, Weight2=1 },
		["No Boundaries"] = { Idle=18747067405, Idle2=18747063918, Idle3=18747063918, Walk=18747074203, Run=18747070484, Jump=18747069148, Climb=18747060903, Fall=18747062535, Swim=18747073181, SwimIdle=18747071682, Weight=9, Weight2=1 },
		["Oinan Thickhoof"] = { Idle=657595757, Idle2=657568135, Idle3=885499184, Walk=2510202577, Run=3236836670, Jump=2510197830, Climb=2510192778, Fall=2510195892, Swim=2510199791, SwimIdle=2510201162, Weight=9, Weight2=1 },
		["Oldschool"] = { Idle=5319828216, Idle2=5319831086, Idle3=5392107832, Walk=5319847204, Run=5319844329, Jump=5319841935, Climb=5319816685, Fall=5319839762, Swim=5319850266, SwimIdle=5319852613, Weight=9, Weight2=1 },
		["Patrol"] = { Idle=1149612882, Idle2=1150842221, Idle3=1159573567, Walk=1151231493, Run=1150967949, Jump=1150944216, Climb=1148811837, Fall=1148863382, Swim=1151204998, SwimIdle=1151221899, Weight=9, Weight2=1 },
		["Pirate"] = { Idle=750781874, Idle2=750782770, Idle3=885515365, Walk=750785693, Run=750783738, Jump=750782230, Climb=750779899, Fall=750780242, Swim=750784579, SwimIdle=750785176, Weight=9, Weight2=1 },
		["Popstar"] = { Idle=1212900985, Idle2=1150842221, Idle3=1239733474, Walk=1212980338, Run=1212980348, Jump=1212954642, Climb=1213044953, Fall=1212900995, Swim=1212852603, SwimIdle=1070012133, Weight=9, Weight2=1 },
		["Princess"] = { Idle=941003647, Idle2=941013098, Idle3=1159195712, Walk=941028902, Run=941015281, Jump=941008832, Climb=940996062, Fall=941000007, Swim=941018893, SwimIdle=941025398, Weight=9, Weight2=1 },
		["R15"] = { Idle=4211217646, Idle2=4211218409, Idle3=0, Walk=4211223236, Run=4211220381, Jump=4211219390, Climb=4211214992, Fall=4211216152, Swim=4211221314, SwimIdle=4374694239, Weight=9, Weight2=1 },
		["Realistic"] = { Idle=17172918855, Idle2=17173014241, Idle3=17173014241, Walk=11600249883, Run=11600211410, Jump=11600210487, Climb=11600205519, Fall=11600206437, Swim=11600212676, SwimIdle=11600213505, Weight=9, Weight2=1 },
		["Robot"] = { Idle=616088211, Idle2=616089559, Idle3=885531463, Walk=616095330, Run=616091570, Jump=616090535, Climb=616086039, Fall=616087089, Swim=616092998, SwimIdle=616094091, Weight=9, Weight2=1 },
		["Rthro"] = { Idle=2510196951, Idle2=2510197257, Idle3=3711062489, Walk=2510202577, Run=2510198475, Jump=2510197830, Climb=2510192778, Fall=2510195892, Swim=2510199791, SwimIdle=2510201162, Weight=9, Weight2=1 },
		["Sneaky"] = { Idle=1132473842, Idle2=1132477671, Idle3=0, Walk=1132510133, Run=1132494274, Jump=1132489853, Climb=1132461372, Fall=1132469004, Swim=1132500520, SwimIdle=1132506407, Weight=9, Weight2=1 },
		["Stylish"] = { Idle=616136790, Idle2=616138447, Idle3=886888594, Walk=616146177, Run=616140816, Jump=616139451, Climb=616133594, Fall=616134815, Swim=616143378, SwimIdle=616144772, Weight=9, Weight2=1 },
		["Stylized Female"] = { Idle=4708191566, Idle2=4708192150, Idle3=121221, Walk=4708193840, Run=4708192705, Jump=4708188025, Climb=4708184253, Fall=4708186162, Swim=4708189360, SwimIdle=4708190607, Weight=9, Weight2=1 },
		["Superhero"] = { Idle=616111295, Idle2=616113536, Idle3=885535855, Walk=616122287, Run=616117076, Jump=616115533, Climb=616104706, Fall=616108001, Swim=616119360, SwimIdle=616120861, Weight=9, Weight2=1 },
		["Toy"] = { Idle=782841498, Idle2=782845736, Idle3=980952228, Walk=782843345, Run=782842708, Jump=782847020, Climb=782843869, Fall=782846423, Swim=782844582, SwimIdle=782845186, Weight=9, Weight2=1 },
		["Udzal"] = { Idle=3303162274, Idle2=3303162549, Idle3=3710161342, Walk=3303162967, Run=3236836670, Jump=2510197830, Climb=2510192778, Fall=2510195892, Swim=2510199791, SwimIdle=2510201162, Weight=9, Weight2=1 },
		["Unboxed"] = { Idle=98281136301627, Idle2=138183121662404, Idle3=133117300343405, Walk=90478085024465, Run=134824450619865, Jump=121454505477205, Climb=121145883950231, Fall=94788218468396, Swim=105962919001086, SwimIdle=129126268464847, Weight=9, Weight2=1 },
		["Vampire"] = { Idle=1083445855, Idle2=1083450166, Idle3=1088037547, Walk=1083473930, Run=1083462077, Jump=1083455352, Climb=1083439238, Fall=1083443587, Swim=1083464683, SwimIdle=1083467779, Weight=9, Weight2=1 },
		["Werewolf"] = { Idle=1083195517, Idle2=1083214717, Idle3=1099492820, Walk=1083178339, Run=1083216690, Jump=1083218792, Climb=1083182000, Fall=1083189019, Swim=1083222527, SwimIdle=1083225406, Weight=9, Weight2=1 },
		["Wicked \"Dancing Through Life\""] = { Idle=92849173543269, Idle2=132238900951109, Idle3=87867222929430, Walk=73718308412641, Run=135515454877967, Jump=78508480717326, Climb=129447497744818, Fall=78147885297412, Swim=110657013921774, SwimIdle=129183123083281, Weight=9, Weight2=1 },
		["Wickled Popular"] = { Idle=118832222982049, Idle2=76049494037641, Idle3=138255200176080, Walk=92072849924640, Run=72301599441680, Jump=104325245285198, Climb=131326830509784, Fall=121152442762481, Swim=99384245425157, SwimIdle=113199415118199, Weight=9, Weight2=1 },
		["Zombie"] = { Idle=616158929, Idle2=616160636, Idle3=885545458, Walk=616168032, Run=616163682, Jump=616161997, Climb=616156119, Fall=616157476, Swim=616165109, SwimIdle=616166655, Weight=9, Weight2=1 },
	}

	local EMOTE_NAMES, PACK_NAMES = {}, {}
	for k in pairs(EMOTES) do table.insert(EMOTE_NAMES, k) end
	for k in pairs(ANIM_PACKS) do table.insert(PACK_NAMES, k) end
	table.sort(EMOTE_NAMES, function(a, b) return a:lower() < b:lower() end)
	table.sort(PACK_NAMES, function(a, b) return a:lower() < b:lower() end)

	local function toAssetId(id)
		if type(id) == "number" then
			if id <= 0 then return nil end
			return string.format("rbxassetid://%.0f", id)
		elseif type(id) == "string" then
			local s = id:match("^%s*(.-)%s*$")
			if s == "" or s == "None" or s == "0" then return nil end
			if s:sub(1, 13) == "rbxassetid://" or s:sub(1, 4) == "http" then return s end
			if s:match("^%d+$") then return "rbxassetid://" .. s end
		end
		return nil
	end

	local function toNumericId(id)
		if type(id) == "number" then
			return id > 0 and math.floor(id + 0.5) or 0
		elseif type(id) == "string" then
			local digits = id:match("(%d+)")
			local n = digits and tonumber(digits) or 0
			return n > 0 and math.floor(n + 0.5) or 0
		end
		return 0
	end

	local function getCharAnimRefs()
		local ch = Hub.Cache.Character or LP.Character
		if not ch then return nil, nil, nil, nil end
		local hum = ch:FindFirstChildOfClass("Humanoid")
		local anim = ch:FindFirstChild("Animate")
		local animator = hum and (hum:FindFirstChildOfClass("Animator") or hum) or nil
		return ch, hum, anim, animator
	end

	local function isR15()
		local _, hum = getCharAnimRefs()
		return hum ~= nil and hum.RigType == Enum.HumanoidRigType.R15
	end

	local function stopAllTracks(animator)
		if not animator then return end
		pcall(function()
			local tracks = animator:GetPlayingAnimationTracks()
			for i = 1, #tracks do
				tracks[i]:Stop()
			end
		end)
	end

	local function adjustPlayingSpeed(animator, spd)
		if not animator then return end
		pcall(function()
			local tracks = animator:GetPlayingAnimationTracks()
			for i = 1, #tracks do
				tracks[i]:AdjustSpeed(spd)
			end
		end)
	end

	local activeEmoteTrack = nil
	local activeAnimObj = nil
	local activePoseName = nil
	local poseGen = 0
	local poseJob = nil
	local moveWatchJob = nil
	local randomAnimJob = nil
	local randomIdleJob = nil
	local animSpeedConn = nil
	local animSpeedAnimator = nil
	local refreshGen = 0
	local hipModified = false
	local savedHipHeight = 2.0
	local poseToggles = {}
	local animInfoPara = nil
	local randomAnimToggle = nil
	local randomIdleToggle = nil

	local function disconnectAnimSpeedHook()
		if animSpeedConn then
			pcall(function() animSpeedConn:Disconnect() end)
			animSpeedConn = nil
		end
		animSpeedAnimator = nil
	end

	local function syncAnimSpeedHook()
		local spd = tonumber(Settings.AnimationSpeed)
		if spd == nil then spd = 1 end
		if Hub.Unloaded or spd == 1 then
			disconnectAnimSpeedHook()
			return
		end
		local _, _, _, animator = getCharAnimRefs()
		if not animator then
			disconnectAnimSpeedHook()
			return
		end
		if animSpeedConn and animSpeedAnimator == animator then return end
		disconnectAnimSpeedHook()
		local ok, conn = pcall(function()
			return animator.AnimationPlayed:Connect(function(track)
				if Hub.Unloaded or activePoseName then return end
				local curSpd = tonumber(Settings.AnimationSpeed) or 1
				if curSpd == 1 then return end
				pcall(function() track:AdjustSpeed(curSpd) end)
				task.defer(function()
					if not Hub.Unloaded and not activePoseName and track then
						local s2 = tonumber(Settings.AnimationSpeed) or 1
						if s2 ~= 1 then pcall(function() track:AdjustSpeed(s2) end) end
					end
				end)
			end)
		end)
		if ok and conn then
			animSpeedConn = conn
			animSpeedAnimator = animator
		end
	end
	CoreScope:addFn(disconnectAnimSpeedHook)

	local function stopMoveWatch()
		if moveWatchJob then
			moveWatchJob:Disconnect()
			moveWatchJob = nil
		end
	end

	local function restoreHipHeight()
		if hipModified then
			hipModified = false
			local _, hum = getCharAnimRefs()
			if hum then
				pcall(function() hum.HipHeight = savedHipHeight end)
			end
		end
	end

	local function stopPoseJob()
		poseGen = poseGen + 1
		if poseJob then
			poseJob:Disconnect()
			poseJob = nil
		end
	end

	local function updateInfo()
		if not animInfoPara then return end
		local sel = Settings.SelectedAnimation ~= "" and Settings.SelectedAnimation or L("Нет", "None")
		local extra = ""
		if activePoseName then
			extra = " // " .. L("Поза: ", "Pose: ") .. activePoseName
		elseif Settings.LastEmote ~= "" and activeEmoteTrack then
			extra = " // " .. L("Эмоция: ", "Emote: ") .. Settings.LastEmote
		end
		animInfoPara:SetContent(
			L("Выбрано: ", "Selected: ") .. sel ..
			" // " .. L("Скорость: ", "Speed: ") .. tostring(Settings.AnimationSpeed) ..
			extra
		)
	end

	local function stopEmoteTrack(reEnableAnimate)
		stopMoveWatch()
		if activeEmoteTrack then
			local tr = activeEmoteTrack
			activeEmoteTrack = nil
			pcall(function() tr:Stop(0) end)
			pcall(function() tr:Destroy() end)
		end
		if activeAnimObj then
			local ao = activeAnimObj
			activeAnimObj = nil
			pcall(function() ao:Destroy() end)
		end
		if reEnableAnimate then
			local _, _, animate = getCharAnimRefs()
			if animate and animate.Disabled then
				animate.Disabled = false
			end
		end
	end

	local function stopActivePose(syncUI)
		stopPoseJob()
		restoreHipHeight()
		local prev = activePoseName
		activePoseName = nil
		if syncUI and prev and poseToggles[prev] then
			poseToggles[prev]:SetValue(false, true)
		end
	end

	local function stopRandomAnim(syncUI)
		if randomAnimJob then
			randomAnimJob:Disconnect()
			randomAnimJob = nil
		end
		if syncUI and randomAnimToggle then
			randomAnimToggle:SetValue(false, true)
		end
	end

	local function stopRandomIdle(syncUI)
		if randomIdleJob then
			randomIdleJob:Disconnect()
			randomIdleJob = nil
		end
		if syncUI and randomIdleToggle then
			randomIdleToggle:SetValue(false, true)
		end
	end

	local emoteFeat = Hub.registerFeature("anim_emote_state", function()
		stopActivePose(true)
		stopEmoteTrack(true)
	end)
	local randAnimFeat = Hub.registerFeature("anim_random", function()
		stopRandomAnim(true)
	end)
	local randIdleFeat = Hub.registerFeature("anim_idle_random", function()
		stopRandomIdle(true)
	end)

	local function refreshAnimate(speed)
		local _, hum, animate, animator = getCharAnimRefs()
		if not hum or not animate then return end
		refreshGen = refreshGen + 1
		local myGen = refreshGen
		animate.Disabled = true
		stopAllTracks(animator)
		task.spawn(function()
			-- Wait 1 full frame so Roblox terminates the previous Animate thread & clears stopped tracks
			task.wait()
			if Hub.Unloaded or myGen ~= refreshGen then return end
			local _, curHum, curAnim, curAnimator = getCharAnimRefs()
			if not curHum or not curAnim then return end
			curAnim.Disabled = false
			-- Wait 1 frame for the fresh Animate thread to initialize & read updated AnimationIds
			task.wait()
			if Hub.Unloaded or myGen ~= refreshGen then return end
			local _, h2, _, a2 = getCharAnimRefs()
			if h2 and h2.Parent then
				local savedWS = h2.WalkSpeed
				if savedWS ~= 0 then
					h2.WalkSpeed = 0
					task.wait()
					if not Hub.Unloaded and myGen == refreshGen and h2.Parent and h2.WalkSpeed == 0 then
						h2.WalkSpeed = savedWS
					end
				end
			end
			if a2 then
				adjustPlayingSpeed(a2, speed or Settings.AnimationSpeed or 1)
			end
		end)
	end

	local function setFolderAnimId(animate, folderName, childName, rawId)
		local asset = toAssetId(rawId)
		if not asset then return end
		local folder = animate:FindFirstChild(folderName)
		if not folder then return end
		local obj = childName and folder:FindFirstChild(childName) or folder:FindFirstChildOfClass("Animation")
		if obj and obj:IsA("Animation") then
			obj.AnimationId = asset
		end
	end

	local function setIdleWeights(animate, w1, w2)
		local idle = animate:FindFirstChild("idle")
		if not idle then return end
		local a1 = idle:FindFirstChild("Animation1")
		local a2 = idle:FindFirstChild("Animation2")
		local wt1 = a1 and a1:FindFirstChild("Weight")
		if wt1 and w1 ~= nil then
			wt1.Value = tonumber(w1) or 9
		end
		local wt2 = a2 and a2:FindFirstChild("Weight")
		if wt2 and w2 ~= nil then
			wt2.Value = tonumber(w2) or 1
		end
	end

	local function applyPack(p)
		if type(p) ~= "table" then return end
		local ch, _, animate = getCharAnimRefs()
		if not animate then return end
		captureOrigAnims(ch)
		setFolderAnimId(animate, "idle", "Animation1", p.Idle)
		setFolderAnimId(animate, "idle", "Animation2", p.Idle2)
		setIdleWeights(animate, p.Weight or 9, p.Weight2 or 1)
		setFolderAnimId(animate, "pose", nil, p.Idle3)
		setFolderAnimId(animate, "walk", nil, p.Walk)
		setFolderAnimId(animate, "run", nil, p.Run)
		setFolderAnimId(animate, "jump", nil, p.Jump)
		setFolderAnimId(animate, "climb", nil, p.Climb)
		setFolderAnimId(animate, "fall", nil, p.Fall)
		setFolderAnimId(animate, "swim", nil, p.Swim)
		setFolderAnimId(animate, "swimidle", nil, p.SwimIdle)
	end

	local function applySlot(slot, rawId)
		local asset = toAssetId(rawId)
		if not asset then return end
		local ch, _, animate = getCharAnimRefs()
		if not animate then return end
		captureOrigAnims(ch)
		if slot == "idle1" then
			setFolderAnimId(animate, "idle", "Animation1", asset)
			setFolderAnimId(animate, "pose", nil, asset)
		elseif slot == "idle2" then
			setFolderAnimId(animate, "idle", "Animation2", asset)
			setFolderAnimId(animate, "pose", nil, asset)
		elseif slot == "dance" or slot == "dance2" or slot == "dance3" then
			local folder = animate:FindFirstChild(slot)
			if folder then
				local chs = folder:GetChildren()
				for i = 1, #chs do
					if chs[i]:IsA("Animation") then
						chs[i].AnimationId = asset
					end
				end
			end
		else
			setFolderAnimId(animate, slot, nil, asset)
		end
	end

	local function applyCustomExtras(ca)
		if type(ca) ~= "table" then return end
		if ca.Wave and ca.Wave > 0 then applySlot("wave", ca.Wave) end
		if ca.Laugh and ca.Laugh > 0 then applySlot("laugh", ca.Laugh) end
		if ca.Cheer and ca.Cheer > 0 then applySlot("cheer", ca.Cheer) end
		if ca.Point and ca.Point > 0 then applySlot("point", ca.Point) end
		if ca.Sit and ca.Sit > 0 then applySlot("sit", ca.Sit) end
		if ca.Dance and ca.Dance > 0 then applySlot("dance", ca.Dance) end
		if ca.Dance2 and ca.Dance2 > 0 then applySlot("dance2", ca.Dance2) end
		if ca.Dance3 and ca.Dance3 > 0 then applySlot("dance3", ca.Dance3) end
	end

	local function applySavedSelection()
		if not isR15() then return end
		local sel = Settings.SelectedAnimation
		if not sel or sel == "" then return end
		local _, _, animate, animator = getCharAnimRefs()
		if not animate then return end
		if sel == "Custom" then
			local ca = Settings.CustomAnim
			if type(ca) == "table" then
				local oa = Hub.Cache.OrigAnims or {}
				applyPack({
					Idle = ca.Idle > 0 and ca.Idle or oa.idle1,
					Idle2 = ca.Idle2 > 0 and ca.Idle2 or oa.idle2,
					Idle3 = ca.Idle3 > 0 and ca.Idle3 or oa.pose,
					Walk = ca.Walk > 0 and ca.Walk or oa.walk,
					Run = ca.Run > 0 and ca.Run or oa.run,
					Jump = ca.Jump > 0 and ca.Jump or oa.jump,
					Climb = ca.Climb > 0 and ca.Climb or oa.climb,
					Fall = ca.Fall > 0 and ca.Fall or oa.fall,
					Swim = ca.Swim > 0 and ca.Swim or oa.swim,
					SwimIdle = ca.SwimIdle > 0 and ca.SwimIdle or oa.swimidle,
					Weight = ca.Weight or 9,
					Weight2 = ca.Weight2 or 1,
				})
				applyCustomExtras(ca)
				refreshAnimate(Settings.AnimationSpeed)
			end
		elseif ANIM_PACKS[sel] then
			applyPack(ANIM_PACKS[sel])
			applyCustomExtras(Settings.CustomAnim)
			refreshAnimate(Settings.AnimationSpeed)
		end
		if animator and Settings.AnimationSpeed ~= 1 then
			adjustPlayingSpeed(animator, Settings.AnimationSpeed)
		end
	end

	local function restoreOriginalAnims()
		local _, _, animate = getCharAnimRefs()
		if not animate then return end
		local oa = Hub.Cache.OrigAnims or {}
		local function put(folderName, childName, val)
			if type(val) ~= "string" then return end
			local folder = animate:FindFirstChild(folderName)
			local obj = folder and (childName and folder:FindFirstChild(childName) or folder:FindFirstChildOfClass("Animation"))
			if obj and obj:IsA("Animation") then obj.AnimationId = val end
		end
		local function putList(folderName, map)
			if type(map) ~= "table" then return end
			local folder = animate:FindFirstChild(folderName)
			if not folder then return end
			for name, aid in pairs(map) do
				local obj = folder:FindFirstChild(name)
				if obj and obj:IsA("Animation") then obj.AnimationId = aid end
			end
		end
		put("idle", "Animation1", oa.idle1)
		put("idle", "Animation2", oa.idle2)
		setIdleWeights(animate, oa.idle1Weight or 9, oa.idle2Weight or 1)
		put("pose", nil, oa.pose)
		put("walk", nil, oa.walk)
		put("run", nil, oa.run)
		put("jump", nil, oa.jump)
		put("climb", nil, oa.climb)
		put("fall", nil, oa.fall)
		put("swim", nil, oa.swim)
		put("swimidle", nil, oa.swimidle)
		put("wave", nil, oa.wave)
		put("laugh", nil, oa.laugh)
		put("cheer", nil, oa.cheer)
		put("point", nil, oa.point)
		put("sit", nil, oa.sit)
		putList("dance", oa.dance)
		putList("dance2", oa.dance2)
		putList("dance3", oa.dance3)
		refreshAnimate(1)
	end

	local function startMoveWatchIfNeeded()
		stopMoveWatch()
		if activePoseName or Settings.EmoteMovePlayback or not activeEmoteTrack then
			return
		end
		moveWatchJob = Scheduler:bind("Heartbeat", "anim_emote_move", function()
			if Hub.Unloaded or not activeEmoteTrack or activePoseName or Settings.EmoteMovePlayback then
				stopMoveWatch()
				return
			end
			local _, hum = getCharAnimRefs()
			if hum and hum.MoveDirection.Magnitude > 0.05 then
				stopEmoteTrack(true)
				if emoteFeat then emoteFeat.active = false end
				updateInfo()
			end
		end, 10)
	end

	local emoteGen = 0
	local function setHighestPriority(track)
		local ok = pcall(function()
			track.Priority = Enum.AnimationPriority.Action4
		end)
		if not ok then
			pcall(function() track.Priority = Enum.AnimationPriority.Action end)
		end
	end

	local function preloadAnimAsync(animObj)
		if not animObj then return end
		pcall(function()
			local cp = game:GetService("ContentProvider")
			if cp and type(cp.PreloadAsync) == "function" then
				cp:PreloadAsync({ animObj })
			end
		end)
	end

	local function playEmoteById(rawId, isPose)
		local asset = toAssetId(rawId)
		if not asset then return nil end
		local _, hum, animate, animator = getCharAnimRefs()
		if not hum or not animator then return nil end
		-- Cancel any in-flight pack refreshAnimate coroutine so it cannot re-enable Animate or touch tracks
		refreshGen = refreshGen + 1
		emoteGen = emoteGen + 1
		local myEmoteGen = emoteGen
		if not isPose then
			stopActivePose(true)
		end
		stopEmoteTrack(false)
		-- Disable Animate BEFORE stopping tracks so it can't inject a default idle/walk track in between
		if animate and not animate.Disabled then
			animate.Disabled = true
		end
		stopAllTracks(animator)
		local initSpd = isPose and 1 or (Settings.AnimationSpeed or 1)
		local track = nil
		local animObj = nil
		local ok = pcall(function()
			animObj = Instance.new("Animation")
			animObj.AnimationId = asset
			track = animator:LoadAnimation(animObj)
			setHighestPriority(track)
			track.Looped = true
			track:Play(0, 1, initSpd)
			pcall(function() track:AdjustWeight(1, 0) end)
			track:AdjustSpeed(initSpd)
		end)
		if not ok or not track then
			if animObj then pcall(function() animObj:Destroy() end) end
			if animate and animate.Disabled then animate.Disabled = false end
			return nil
		end
		activeAnimObj = animObj
		activeEmoteTrack = track
		if emoteFeat then emoteFeat.active = true end

		-- If asset isn't cached yet (Length == 0), preload it and re-kick Play() once ready
		-- so Roblox's Animator commits the loaded keyframes instead of staying in neutral T-pose
		if not (track.Length and track.Length > 0) then
			task.spawn(function()
				preloadAnimAsync(animObj)
				local t0 = os.clock()
				while not Hub.Unloaded and emoteGen == myEmoteGen and activeEmoteTrack == track do
					if track.Length and track.Length > 0 then
						if not isPose then
							local s = Settings.AnimationSpeed or 1
							pcall(function()
								setHighestPriority(track)
								if not track.IsPlaying then track:Play(0, 1, s) end
								pcall(function() track:AdjustWeight(1, 0) end)
								track:AdjustSpeed(s)
							end)
						end
						break
					end
					if os.clock() - t0 > 6 then break end
					task.wait(0.05)
				end
			end)
		end

		if not isPose then
			startMoveWatchIfNeeded()
		end
		updateInfo()
		return track
	end

	local function resolveEmoteKey(partial)
		if type(partial) ~= "string" or partial == "" then return nil end
		local up = partial:upper()
		for i = 1, #EMOTE_NAMES do
			local k = EMOTE_NAMES[i]
			if k:upper() == up then return k end
		end
		local lo = partial:lower()
		for i = 1, #EMOTE_NAMES do
			local k = EMOTE_NAMES[i]
			if k:lower():find(lo, 1, true) then return k end
		end
		return nil
	end

	local function getRandomPack()
		if #PACK_NAMES == 0 then return nil, nil end
		local k = PACK_NAMES[math.random(1, #PACK_NAMES)]
		return k, ANIM_PACKS[k]
	end

	local function setTrackPct(track, pct, spd)
		if not track then return false end
		local applied = false
		pcall(function()
			if pct ~= nil then
				if track.Length and track.Length > 0 then
					track.TimePosition = (pct / 100) * track.Length
					applied = true
				else
					return -- wait until asset finishes loading before freezing speed!
				end
			else
				applied = true
			end
			if spd ~= nil then
				track:AdjustSpeed(spd)
			end
		end)
		return applied
	end

	table.insert(Hub._charListeners, function()
		if Hub.Unloaded then return end
		activeEmoteTrack = nil
		disconnectAnimSpeedHook()
		if activeAnimObj then
			local ao = activeAnimObj
			activeAnimObj = nil
			pcall(function() ao:Destroy() end)
		end
		stopMoveWatch()
		if activePoseName then
			stopActivePose(true)
		else
			restoreHipHeight()
		end
		if emoteFeat then emoteFeat.active = false end
		if Settings.SelectedAnimation ~= "" then
			task.delay(0.25, function()
				if not Hub.Unloaded then
					applySavedSelection()
					syncAnimSpeedHook()
				end
			end)
		elseif (tonumber(Settings.AnimationSpeed) or 1) ~= 1 then
			task.delay(0.15, function()
				if not Hub.Unloaded then syncAnimSpeedHook() end
			end)
		end
		updateInfo()
	end)

	-- Auto-apply saved animation pack / speed hook on load (safe, non-blocking)
	if (tonumber(Settings.AnimationSpeed) or 1) ~= 1 then
		task.defer(function()
			if not Hub.Unloaded then syncAnimSpeedHook() end
		end)
	end
	if Settings.SelectedAnimation ~= "" and isR15() then
		task.defer(function()
			if not Hub.Unloaded then applySavedSelection() end
		end)
	end

	-- Only create animation tabs for R15 rigs (matches legacy behavior)
	local initChar = Hub.Cache.Character or LP.Character
	if initChar and initChar:FindFirstChild("UpperTorso") then
		-- ==================== Tab: Анимации ====================
		local AnimTab = win:AddTab({ Title = L("Анимации", "Animations"), Icon = "play" })
		local EmoteSec = AnimTab:AddSection(L("Эмоции и паки (R15)", "Emotes & Packs (R15)"))

		animInfoPara = EmoteSec:AddParagraph({
			Title = L("Информация об анимации", "Animation Info"),
			Content = "",
		})
		updateInfo()

		EmoteSec:AddDropdown({
			Title = L("Эмоции (R15)", "Emotes (R15)"),
			Options = EMOTE_NAMES,
			Searchable = true,
			FavKey = "Emotes",
			SearchPlaceholder = L("Поиск эмоции...", "Search emote..."),
			Default = Settings.LastEmote ~= "" and Settings.LastEmote or nil,
			Callback = function(name)
				if not name or not EMOTES[name] or not isR15() then return end
				Settings.LastEmote = name
				Hub:SaveConfig()
				playEmoteById(EMOTES[name], false)
			end,
		})

		EmoteSec:AddToggle({
			Title = L("Танец во время движения", "Emote While Moving"),
			Default = Settings.EmoteMovePlayback ~= false,
			Callback = function(on)
				Settings.EmoteMovePlayback = on == true
				Hub:SaveConfig()
				if on then
					stopMoveWatch()
				else
					startMoveWatchIfNeeded()
				end
			end,
		})

		EmoteSec:AddDropdown({
			Title = L("Выбрать анимацию", "Select Animation Pack"),
			Options = PACK_NAMES,
			Searchable = true,
			FavKey = "AnimPacks",
			SearchPlaceholder = L("Поиск пака...", "Search pack..."),
			Default = ANIM_PACKS[Settings.SelectedAnimation] and Settings.SelectedAnimation or nil,
			Callback = function(name)
				if not name or not ANIM_PACKS[name] then return end
				stopActivePose(true)
				stopEmoteTrack(true)
				if emoteFeat then emoteFeat.active = false end
				Settings.LastEmote = ""
				Settings.SelectedAnimation = name
				Hub:SaveConfig()
				applyPack(ANIM_PACKS[name])
				refreshAnimate(Settings.AnimationSpeed)
				updateInfo()
			end,
		})

		EmoteSec:AddInput({
			Title = L("Играть анимацию (ID)", "Play Animation (ID)"),
			Placeholder = L("ID анимации", "Animation ID"),
			ClearOnFocus = false,
			Callback = function(val)
				if type(val) ~= "string" or val:match("^%s*$") then return end
				Settings.LastEmote = ""
				Hub:SaveConfig()
				local tr = playEmoteById(val, false)
				if not tr then
					notify(L("Анимации", "Animations"), L("Неверный ID анимации", "Invalid animation ID"), "err")
				end
			end,
		})

		randomAnimToggle = EmoteSec:AddToggle({
			Title = L("Случайная анимация", "Random Animation"),
			Default = false,
			Callback = function(on)
				if on then
					stopRandomAnim(false)
					if randAnimFeat then randAnimFeat.active = true end
					local function pickAndApply()
						local k, pack = getRandomPack()
						if not pack then return end
						stopActivePose(true)
						stopEmoteTrack(true)
						Settings.CustomAnim.Name = k
						Settings.CustomAnim.Idle = toNumericId(pack.Idle)
						Settings.CustomAnim.Idle2 = toNumericId(pack.Idle2)
						Settings.CustomAnim.Idle3 = toNumericId(pack.Idle3)
						Settings.CustomAnim.Walk = toNumericId(pack.Walk)
						Settings.CustomAnim.Run = toNumericId(pack.Run)
						Settings.CustomAnim.Jump = toNumericId(pack.Jump)
						Settings.CustomAnim.Climb = toNumericId(pack.Climb)
						Settings.CustomAnim.Fall = toNumericId(pack.Fall)
						Settings.CustomAnim.Swim = toNumericId(pack.Swim)
						Settings.CustomAnim.SwimIdle = toNumericId(pack.SwimIdle)
						Settings.CustomAnim.Weight = pack.Weight or 9
						Settings.CustomAnim.Weight2 = pack.Weight2 or 1
						Settings.SelectedAnimation = "Custom"
						applyPack(pack)
						refreshAnimate(Settings.AnimationSpeed)
						updateInfo()
					end
					pickAndApply()
					randomAnimJob = Scheduler:bind("Heartbeat", "anim_random", function()
						if Hub.Unloaded then stopRandomAnim(false); return end
						pickAndApply()
					end, 0.16)
				else
					stopRandomAnim(false)
					if randAnimFeat then randAnimFeat.active = false end
				end
			end,
		})

		EmoteSec:AddButton({
			Title = L("Остановить эмоцию", "Stop Emote"),
			Callback = function()
				stopActivePose(true)
				stopEmoteTrack(true)
				if emoteFeat then emoteFeat.active = false end
				updateInfo()
			end,
		})

		EmoteSec:AddButton({
			Title = L("Сбросить анимации", "Reset Animations"),
			Callback = function()
				stopRandomAnim(true)
				stopRandomIdle(true)
				stopActivePose(true)
				stopEmoteTrack(true)
				if emoteFeat then emoteFeat.active = false end
				if randAnimFeat then randAnimFeat.active = false end
				if randIdleFeat then randIdleFeat.active = false end
				Settings.SelectedAnimation = ""
				Settings.LastEmote = ""
				Settings.AnimationSpeed = 1
				disconnectAnimSpeedHook()
				Settings.CustomAnim = deepCopy(DEFAULT_SETTINGS.CustomAnim)
				Hub:SaveConfig()
				restoreOriginalAnims()
				updateInfo()
				notify(L("Анимации", "Animations"), L("Анимации сброшены", "Animations reset"), "ok")
			end,
		})

		local animSpeedSlider = EmoteSec:AddSlider({
			Title = L("Скорость анимации", "Animation Speed"),
			Min = 0,
			Max = 20,
			Step = 1,
			Default = math.clamp(tonumber(Settings.AnimationSpeed) or 1, 0, 20),
			Callback = function(v)
				Settings.AnimationSpeed = v
				syncAnimSpeedHook()
				local _, _, _, animator = getCharAnimRefs()
				if activeEmoteTrack and not activePoseName then
					pcall(function() activeEmoteTrack:AdjustSpeed(v) end)
				else
					adjustPlayingSpeed(animator, v)
				end
				updateInfo()
				Hub:SaveConfig()
			end,
		})

		EmoteSec:AddInput({
			Title = L("Ввести скорость анимации", "Set Animation Speed"),
			Placeholder = L("Число (например 1.5)", "Number (e.g. 1.5)"),
			ClearOnFocus = false,
			Callback = function(val)
				local n = tonumber(val)
				if not n then return end
				Settings.AnimationSpeed = n
				syncAnimSpeedHook()
				if animSpeedSlider then
					animSpeedSlider:SetValue(math.clamp(n, 0, 20), true)
				end
				local _, _, _, animator = getCharAnimRefs()
				if activeEmoteTrack and not activePoseName then
					pcall(function() activeEmoteTrack:AdjustSpeed(n) end)
				else
					adjustPlayingSpeed(animator, n)
				end
				updateInfo()
				Hub:SaveConfig()
			end,
		})

		local PoseSec = AnimTab:AddSection(L("Позы и стойки (R15)", "Poses & Stances (R15)"))

		local POSES = {
			{ name = "Sit", emote = "Lotus", pct = 45, spd = 0 },
			{ name = "Sit 2", emote = "Bicycle", pct = 72, spd = 0 },
			{ name = "Sit 3", emote = "Quiet Waves", pct = 12, spd = 0 },
			{ name = "Sit 4", emote = "Skadoosh", pct = 77, spd = 0 },
			{ name = "Float", emote = "Fall Back to Float", pct = 72, spd = 0, hipHeight = 4 },
			{ name = "Float 2", emote = "Skadoosh", pct = 43, spd = 0 },
			{ name = "Float 3", emote = "Cuco - Levitate", pct = 7, loopPct = 7, loopInterval = 6 },
			{ name = "Upside Down", emote = "Hero Landing", pct = 24.15, spd = 0 },
			{ name = "Upside Down 2", emote = "Skadoosh", pct = 44, spd = 0 },
			{ name = "Lay Down", emote = "Bicycle", pct = 57, spd = 0 },
			{ name = "Strech", emote = "Quiet Waves", pct = 52, spd = 0 },
		}

		for i = 1, #POSES do
			local p = POSES[i]
			poseToggles[p.name] = PoseSec:AddToggle({
				Title = p.name,
				Default = false,
				Callback = function(on)
					if on then
						if activePoseName and activePoseName ~= p.name and poseToggles[activePoseName] then
							poseToggles[activePoseName]:SetValue(false, true)
						end
						stopPoseJob()
						restoreHipHeight()
						local key = resolveEmoteKey(p.emote)
						if not key or not EMOTES[key] then
							notify(L("Позы", "Poses"), L("Эмоция не найдена: ", "Emote not found: ") .. p.emote, "err")
							poseToggles[p.name]:SetValue(false, true)
							return
						end
						activePoseName = p.name
						local myGen = poseGen
						local track = playEmoteById(EMOTES[key], true)
						if not track then
							activePoseName = nil
							poseToggles[p.name]:SetValue(false, true)
							return
						end
						if p.hipHeight then
							local _, hum = getCharAnimRefs()
							if hum then
								savedHipHeight = hum.HipHeight
								hipModified = true
								hum.HipHeight = p.hipHeight
							end
						end
						updateInfo()
						-- 3-phase pose commit prevents Roblox's Animator from locking on neutral T-pose:
						-- Phase 0: wait until track.Length > 0 (do NOT freeze at Speed=0 while unloaded)
						-- Phase 1: seek to target TimePosition and let the Animator evaluate 2 frames at speed 0.01
						-- Phase 2: re-seek TimePosition, freeze at p.spd (0), and guard IsPlaying / Sit / loopPct
						local phase = 0 -- 0 = waiting_load, 1 = settle_frames, 2 = settled
						local settleLeft = 2
						local poseStart = os.clock()
						local lastLoop = poseStart
						local lastGuard = poseStart
						local function seekTrack(tr, pct, spd)
							pcall(function()
								setHighestPriority(tr)
								if tr.IsPlaying == false then
									tr:Play(0, 1, spd or 1)
								end
								pcall(function() tr:AdjustWeight(1, 0) end)
								if pct ~= nil and tr.Length and tr.Length > 0 then
									tr.TimePosition = (pct / 100) * tr.Length
								end
								if spd ~= nil then
									tr:AdjustSpeed(spd)
								end
							end)
						end
						poseJob = Scheduler:bind("Heartbeat", "anim_pose", function()
							if Hub.Unloaded or myGen ~= poseGen or activePoseName ~= p.name then
								stopPoseJob()
								return
							end
							local _, hum = getCharAnimRefs()
							if hum and hum.Sit then
								hum.Sit = false
							end
							local tr = activeEmoteTrack
							if not tr then return end
							if phase == 0 then
								if tr.Length and tr.Length > 0 then
									if p.spd == 0 then
										phase = 1
										settleLeft = 2
										seekTrack(tr, p.pct, 0.01)
									else
										phase = 2
										lastLoop = os.clock()
										seekTrack(tr, p.pct, p.spd)
									end
								elseif os.clock() - poseStart > 6 then
									phase = 2
									pcall(function()
										if p.spd ~= nil then tr:AdjustSpeed(p.spd) end
									end)
								end
							elseif phase == 1 then
								settleLeft = settleLeft - 1
								if settleLeft > 0 then
									seekTrack(tr, p.pct, 0.01)
								else
									phase = 2
									lastLoop = os.clock()
									lastGuard = lastLoop
									seekTrack(tr, p.pct, p.spd)
								end
							else
								local now = os.clock()
								if now - lastGuard >= 0.25 then
									lastGuard = now
									if tr.IsPlaying == false then
										seekTrack(tr, p.pct, p.spd)
									end
									if p.loopPct and now - lastLoop >= (p.loopInterval or 6) then
										lastLoop = now
										setTrackPct(tr, p.loopPct, nil)
									end
								end
							end
						end)
					else
						if activePoseName == p.name then
							stopActivePose(false)
							stopEmoteTrack(true)
							if emoteFeat then emoteFeat.active = false end
							updateInfo()
						end
					end
				end,
			})
		end

		-- ==================== Tab: Свои анимации ====================
		local CustomAnimTab = win:AddTab({ Title = L("Свои анимации", "Custom Anims"), Icon = "sparkles" })
		local QuickSec = CustomAnimTab:AddSection(L("Быстрая настройка", "Quick Setup"))

		local EMOTE_SLOT_MAP = {
			["Idle"] = { slot = "idle1", key = "Idle" },
			["Idle 2"] = { slot = "idle2", key = "Idle2" },
			["Walk"] = { slot = "walk", key = "Walk" },
			["Run"] = { slot = "run", key = "Run" },
			["Jump"] = { slot = "jump", key = "Jump" },
			["Climb"] = { slot = "climb", key = "Climb" },
			["Fall"] = { slot = "fall", key = "Fall" },
			["Swim Idle"] = { slot = "swimidle", key = "SwimIdle" },
			["Swim"] = { slot = "swim", key = "Swim" },
			["Wave"] = { slot = "wave", key = "Wave" },
			["Laugh"] = { slot = "laugh", key = "Laugh" },
			["Cheer"] = { slot = "cheer", key = "Cheer" },
			["Point"] = { slot = "point", key = "Point" },
			["Sit"] = { slot = "sit", key = "Sit" },
			["Dance"] = { slot = "dance", key = "Dance" },
			["Dance 2"] = { slot = "dance2", key = "Dance2" },
			["Dance 3"] = { slot = "dance3", key = "Dance3" },
		}
		local EMOTE_SLOT_OPTIONS = {
			"Idle", "Idle 2", "Walk", "Run", "Jump", "Climb", "Fall",
			"Swim Idle", "Swim", "Wave", "Laugh", "Cheer", "Point",
			"Sit", "Dance", "Dance 2", "Dance 3",
		}

		QuickSec:AddDropdown({
			Title = L("Эмоции (Анимация)", "Emote to Slot"),
			Options = EMOTE_SLOT_OPTIONS,
			Searchable = true,
			SearchPlaceholder = L("Поиск слота...", "Search slot..."),
			Callback = function(choice)
				local map = EMOTE_SLOT_MAP[choice]
				if not map then return end
				local emoteId = Settings.LastEmote ~= "" and EMOTES[Settings.LastEmote] or nil
				if not emoteId then
					notify(L("Ошибка!", "Error!"), L("Сначала выберите эмоцию во вкладке «Анимации»!", "Select an emote in the Animations tab first!"), "err")
					return
				end
				applySlot(map.slot, emoteId)
				refreshAnimate(Settings.AnimationSpeed)
				Settings.CustomAnim[map.key] = toNumericId(emoteId)
				Settings.SelectedAnimation = "Custom"
				Hub:SaveConfig()
				updateInfo()
				notify(L("Свои анимации", "Custom Anims"), choice .. " = " .. Settings.LastEmote, "ok", 2.5)
			end,
		})

		randomIdleToggle = QuickSec:AddToggle({
			Title = L("Случайная анимация покоя", "Random Idle Animation"),
			Default = false,
			Callback = function(on)
				if on then
					stopRandomIdle(false)
					if randIdleFeat then randIdleFeat.active = true end
					local function applyRandIdle()
						local _, pack = getRandomPack()
						if not pack then return end
						local _, _, animate = getCharAnimRefs()
						if not animate then return end
						setFolderAnimId(animate, "idle", "Animation1", pack.Idle)
						setFolderAnimId(animate, "idle", "Animation2", pack.Idle2)
						setIdleWeights(animate, pack.Weight or 9, pack.Weight2 or 1)
						setFolderAnimId(animate, "pose", nil, pack.Idle3)
					end
					applyRandIdle()
					randomIdleJob = Scheduler:bind("Heartbeat", "anim_idle_random", function()
						if Hub.Unloaded then stopRandomIdle(false); return end
						applyRandIdle()
					end, 0.33)
				else
					stopRandomIdle(false)
					if randIdleFeat then randIdleFeat.active = false end
				end
			end,
		})

		QuickSec:AddButton({
			Title = L("Выбрать случайные анимации из эмоций", "Randomize All From Emotes"),
			Callback = function()
				if #EMOTE_NAMES == 0 then return end
				local function rnd()
					return toNumericId(EMOTES[EMOTE_NAMES[math.random(1, #EMOTE_NAMES)]])
				end
				local ca = Settings.CustomAnim
				ca.Idle = rnd()
				ca.Idle2 = rnd()
				ca.Idle3 = rnd()
				ca.Walk = rnd()
				ca.Run = rnd()
				ca.Jump = rnd()
				ca.Climb = rnd()
				ca.Fall = rnd()
				ca.Swim = rnd()
				ca.SwimIdle = rnd()
				ca.Name = "Emotes"
				Settings.SelectedAnimation = "Custom"
				stopActivePose(true)
				stopEmoteTrack(true)
				applyPack(ca)
				refreshAnimate(Settings.AnimationSpeed)
				Hub:SaveConfig()
				updateInfo()
				notify(L("Свои анимации", "Custom Anims"), L("Случайные эмоции применены!", "Random emotes applied!"), "ok")
			end,
		})

		local SlotSec = CustomAnimTab:AddSection(L("Слоты анимаций", "Animation Slots"))
		local PACK_SLOTS = {
			{ title = L("Установить Idle1", "Set Idle1"), slot = "idle1", key = "Idle", field = "Idle" },
			{ title = L("Установить Idle2", "Set Idle2"), slot = "idle2", key = "Idle2", field = "Idle2" },
			{ title = L("Установить Ходьбу", "Set Walk"), slot = "walk", key = "Walk", field = "Walk" },
			{ title = L("Установить Бег", "Set Run"), slot = "run", key = "Run", field = "Run" },
			{ title = L("Установить Прыжок", "Set Jump"), slot = "jump", key = "Jump", field = "Jump" },
			{ title = L("Установить Лазание", "Set Climb"), slot = "climb", key = "Climb", field = "Climb" },
			{ title = L("Установить Падение", "Set Fall"), slot = "fall", key = "Fall", field = "Fall" },
			{ title = L("Установить Плавание (Покой)", "Set Swim Idle"), slot = "swimidle", key = "SwimIdle", field = "SwimIdle" },
			{ title = L("Установить Плавание", "Set Swim"), slot = "swim", key = "Swim", field = "Swim" },
		}

		for i = 1, #PACK_SLOTS do
			local ps = PACK_SLOTS[i]
			SlotSec:AddDropdown({
				Title = ps.title,
				Options = PACK_NAMES,
				Searchable = true,
				FavKey = "AnimPacks",
				SearchPlaceholder = L("Поиск пака...", "Search pack..."),
				Callback = function(packName)
					local pack = packName and ANIM_PACKS[packName]
					if not pack then return end
					local id = pack[ps.field]
					applySlot(ps.slot, id)
					refreshAnimate(Settings.AnimationSpeed)
					Settings.CustomAnim[ps.key] = toNumericId(id)
					Settings.CustomAnim.Name = packName
					Settings.SelectedAnimation = "Custom"
					Hub:SaveConfig()
					updateInfo()
				end,
			})
		end
	end
end

-- ============================================================================
-- 15.6. Tab: BABFT
-- ============================================================================

do
	local BabftTab = win:AddTab({ Title = "BABFT", Icon = "hammer" })
	local AutoSec = BabftTab:AddSection(L("Автоматизация", "Automation"))

	local farmGen = 0
	local activeTween = nil
	local holdJob = nil

	local function getBabftFarmDuration()
		local spd = tonumber(Settings.BabftFarmSpeed) or 5
		if spd <= 0 then spd = 5 end
		return math.max(0.05, 8 / spd)
	end

	local function stopHoldJob()
		if holdJob then
			holdJob:Disconnect()
			holdJob = nil
		end
	end

	local function stopBabftFarm()
		farmGen = farmGen + 1
		if activeTween then
			pcall(function() activeTween:Cancel() end)
			activeTween = nil
		end
		stopHoldJob()
	end

	local function startBabftFarm()
		stopBabftFarm()
		local myGen = farmGen
		task.spawn(function()
			notify(L("Полет", "Auto-Farm"), L("Активирован режим фарминга.", "Farm mode activated."), "ok")
			while Settings.AutoFarm and farmGen == myGen and not Hub.Unloaded do
				task.wait(0.5)
				if not Settings.AutoFarm or farmGen ~= myGen or Hub.Unloaded then break end

				local char = LP.Character
				local hrp = char and char:FindFirstChild("HumanoidRootPart")
				local hum = char and char:FindFirstChildOfClass("Humanoid")
				local stages = workspace:FindFirstChild("BoatStages")
				local normalStages = stages and stages:FindFirstChild("NormalStages")
				if hrp and hum and hum.Health > 0 and normalStages then
					stopHoldJob()
					holdJob = Scheduler:bind("Heartbeat", "babft_farm_hold", function()
						if not Settings.AutoFarm or farmGen ~= myGen or Hub.Unloaded or not LP.Character then
							stopHoldJob()
							return
						end
						local c = LP.Character
						local h = c:FindFirstChild("HumanoidRootPart")
						if h then
							local vel = h.Velocity
							h.Velocity = Vector3.new(vel.X, 0, vel.Z)
						end
						local chs = c:GetChildren()
						for i = 1, #chs do
							if chs[i]:IsA("BasePart") then
								chs[i].CanCollide = false
							end
						end
					end)

					for i = 1, 10 do
						if not Settings.AutoFarm or farmGen ~= myGen or Hub.Unloaded or not hrp.Parent then break end
						local stage = normalStages:FindFirstChild("CaveStage" .. i)
						if stage then
							local part = stage:FindFirstChild("DarknessPart") or stage:FindFirstChildOfClass("BasePart")
							if part then
								zeroPartVel(hrp)
								local goal = part.CFrame + Vector3.new(0, 4, 0)
								local tw = TweenService:Create(hrp, TweenInfo.new(getBabftFarmDuration(), Enum.EasingStyle.Linear), { CFrame = goal })
								activeTween = tw
								tw:Play()
								tw.Completed:Wait()
								if activeTween == tw then activeTween = nil end
								task.wait(0.3)
							end
						end
					end

					if Settings.AutoFarm and farmGen == myGen and not Hub.Unloaded and hrp.Parent then
						local theEnd = normalStages:FindFirstChild("TheEnd")
						local endPart = theEnd and theEnd:FindFirstChildOfClass("BasePart")
						if endPart then
							zeroPartVel(hrp)
							local goal = endPart.CFrame + Vector3.new(0, 0.5, 0)
							local tw = TweenService:Create(hrp, TweenInfo.new(getBabftFarmDuration() * 0.8, Enum.EasingStyle.Linear), { CFrame = goal })
							activeTween = tw
							tw:Play()
							tw.Completed:Wait()
							if activeTween == tw then activeTween = nil end
							local waited = 0
							while Settings.AutoFarm and farmGen == myGen and not Hub.Unloaded and waited < 6 do
								waited = waited + task.wait(0.25)
							end
							if Settings.AutoFarm and farmGen == myGen and not Hub.Unloaded then
								notify(L("Успех!", "Success!"), L("Золото собрано!", "Gold collected!"), "ok")
							end
						end
					end

					stopHoldJob()

					if Settings.AutoFarm and farmGen == myGen and not Hub.Unloaded and LP.Character then
						LP.Character:BreakJoints()
						LP.CharacterAdded:Wait()
						task.wait(1.5)
					end
				end
			end
		end)
	end

	local babftFeat = Hub.registerFeature("babft_autofarm", function()
		Settings.AutoFarm = false
		stopBabftFarm()
	end)

	AutoSec:AddToggle({
		Title = L("Авто-фарм", "Auto-Farm"),
		Default = Settings.AutoFarm == true,
		Callback = function(on)
			Settings.AutoFarm = on == true
			if babftFeat then babftFeat.active = on == true end
			Hub:SaveConfig()
			if on then
				startBabftFarm()
			else
				stopBabftFarm()
			end
		end,
	})

	local babftSpeedSlider = AutoSec:AddSlider({
		Title = L("Скорость фарма", "Farm Speed"),
		Min = 1,
		Max = 30,
		Step = 1,
		Default = math.clamp(tonumber(Settings.BabftFarmSpeed) or 5, 1, 30),
		Callback = function(val)
			Settings.BabftFarmSpeed = val
			Hub:SaveConfig()
		end,
	})

	AutoSec:AddInput({
		Title = L("Ввести скорость фарма", "Set Farm Speed"),
		Placeholder = L("Число", "Number"),
		ClearOnFocus = false,
		Callback = function(txt)
			local val = tonumber(txt)
			if val and val > 0 then
				Settings.BabftFarmSpeed = val
				Hub:SaveConfig()
				if babftSpeedSlider then
					babftSpeedSlider:SetValue(math.clamp(val, 1, 30), true)
				end
			end
		end,
	})

	if Settings.AutoFarm and workspace:FindFirstChild("BoatStages") then
		if babftFeat then babftFeat.active = true end
		startBabftFarm()
	end

	CoreScope:addFn(stopBabftFarm)
end

-- ============================================================================
-- 15.7. Tab: MM2 (Zero-Idle-Overhead Port)
-- ============================================================================

do
	local Mm2Tab = win:AddTab({ Title = "MM2", Icon = "crosshair" })

	local mm2 = {
		roles = {},
		roleCache = {},
		roundActive = true,
		murderer = nil,
		sheriff = nil,
		roleEsps = {},
		gunEsp = { hl = nil, bb = nil, lbl = nil, target = nil },
		notifiedGuns = setmetatable({}, { __mode = "k" }),
		cachedDataRemote = nil,
		serverData = nil,
		fetchingData = false,
		lastDataFetch = 0,
		statusPara = nil,
		lastStatusText = "",
		fovGui = nil,
		fovStroke = nil,
		fovFrame = nil,
		shootGui = nil,
		shootBtn = nil,
		shootStroke = nil,
		shootLabel = nil,
		lastShootKey = "",
		shootConns = {},
		infoGui = nil,
		infoCard = nil,
		infoLbl = nil,
		infoConns = {},
		lastInfoText = "",
		hooksActive = false,
		roleConns = {},
		fadeConn = nil,
		roundStartConn = nil,
		roundEndConn = nil,
		coinConn = nil,
		wsConn = nil,
		mainJob = nil,
		renderJob = nil,
		grabbing = false,
		autoKilling = false,
		killAllBusy = false,
		spectating = false,
		namecallHooked = false,
		oldNamecall = nil,
		lastRoleScan = 0,
		lastAimFire = 0,
		lastTrigger = 0,
		lastAutoKill = 0,
		lastThrow = 0,
		lastKnifeSlash = 0,
		lastAutoGrab = 0,
		lastStatusTick = 0,
		lastRoleEspTick = 0,
		lastGunEspTick = 0,
		farmPara = nil,
		autoKillToggle = nil,
		autoFarmToggle = nil,
		fastFarmToggle = nil,
		silentAimToggle = nil,
		fastFarming = false,
		farmGen = 0,
		bagGen = 0,
		farmLoopRunning = false,
		bagLoopRunning = false,
		lastFarmText = "",
		farm = {
			active = false,
			laid = false,
			tween = nil,
			holdJob = nil,
			noclipJob = nil,
			orig = {},
			collected = 0,
			total = 0,
			allDone = false,
			seen = false,
			bagBusy = false,
			bagActionDone = false,
			bagAutoKill = false,
			startTime = 0,
			container = nil,
			containerCheck = 0,
			coinId = nil,
			done = setmetatable({}, { __mode = "k" }),
		},
	}

	local function getGuiHost()
		return (ui.GUI and ui.GUI.Parent) or LP:FindFirstChildOfClass("PlayerGui")
	end

	local function getInvisClone()
		if type(Hub.getInvisClone) == "function" then
			return Hub.getInvisClone()
		end
		return nil
	end

	local function getVP()
		local cam = workspace.CurrentCamera
		return cam and cam.ViewportSize or Vector2.new(1280, 720)
	end

	local function roundInt(x)
		return math.floor(x + 0.5)
	end

	mm2.getTool = function(plr, words)
		if not plr then return nil end
		local containers = {}
		if plr.Character then table.insert(containers, plr.Character) end
		local bp = plr:FindFirstChildOfClass("Backpack")
		if bp then table.insert(containers, bp) end
		for i = 1, #containers do
			local chs = containers[i]:GetChildren()
			for j = 1, #chs do
				local obj = chs[j]
				if obj:IsA("Tool") then
					local low = obj.Name:lower()
					for k = 1, #words do
						local w = words[k]
						if low == w or low:find(w, 1, true) then
							return obj
						end
					end
				end
			end
		end
		return nil
	end

	mm2.getGunPart = function(gunObj)
		if not gunObj or not gunObj.Parent then return nil end
		if gunObj:IsA("BasePart") then return gunObj end
		return gunObj:FindFirstChild("Handle") or gunObj:FindFirstChildWhichIsA("BasePart", true)
	end

	mm2.findDroppedGun = function()
		local chs = workspace:GetChildren()
		for i = 1, #chs do
			local obj = chs[i]
			local low = obj.Name:lower()
			if obj:IsA("BasePart") and (low:find("gundrop", 1, true) or obj.Name == "DroppedGun") and not Players:GetPlayerFromCharacter(obj.Parent) then
				return obj
			end
			if obj:IsA("Model") or obj:IsA("Folder") then
				local found = obj:FindFirstChild("GunDrop", true) or obj:FindFirstChild("DroppedGun", true)
				if found and not Players:GetPlayerFromCharacter(found.Parent) then
					local anc = found.Parent
					local onPlayer = false
					while anc and anc ~= workspace do
						if Players:GetPlayerFromCharacter(anc) then
							onPlayer = true
							break
						end
						anc = anc.Parent
					end
					if not onPlayer then return found end
				end
			end
		end
		local deep = workspace:FindFirstChild("GunDrop", true)
		if deep then
			local anc = deep.Parent
			while anc and anc ~= workspace do
				if Players:GetPlayerFromCharacter(anc) then return nil end
				anc = anc.Parent
			end
			return deep
		end
		return nil
	end

	mm2.findMap = function()
		local chs = workspace:GetChildren()
		for i = 1, #chs do
			local obj = chs[i]
			if obj:GetAttribute("MapID") ~= nil then
				return obj
			end
		end
		return nil
	end

	mm2.isInMM2 = function()
		local rem = ReplicatedStorage:FindFirstChild("Remotes")
		if rem and rem:FindFirstChild("Gameplay") then return true end
		if workspace:FindFirstChild("RegularLobby") then return true end
		if mm2.findMap() then return true end
		return false
	end

	mm2.isAliveChar = function(plr)
		if not plr or not plr.Parent then return false, nil, nil, nil end
		local rc = mm2.roleCache[plr.Name]
		if rc and rc.Dead == true then return false, plr.Character, nil, nil end
		local ch = plr.Character
		if not ch or not ch.Parent then return false, nil, nil, nil end
		local hum = ch:FindFirstChildOfClass("Humanoid")
		local hrp = ch:FindFirstChild("HumanoidRootPart")
		if not hum or not hrp or hum.Health <= 0 then
			return false, ch, hum, hrp
		end
		return true, ch, hum, hrp
	end

	mm2.charFromPart = function(part)
		local cur = part
		while cur and cur ~= workspace do
			if cur:IsA("Model") then
				local p = Players:GetPlayerFromCharacter(cur)
				if p then return p end
			end
			cur = cur.Parent
		end
		return nil
	end

	mm2.fetchServerRolesAsync = function()
		if mm2.fetchingData then return end
		if not mm2.cachedDataRemote or not mm2.cachedDataRemote.Parent then
			mm2.cachedDataRemote = ReplicatedStorage:FindFirstChild("GetPlayerData", true)
		end
		local remote = mm2.cachedDataRemote
		if not remote or not remote:IsA("RemoteFunction") then return end
		mm2.fetchingData = true
		task.spawn(function()
			local ok, res = pcall(function() return remote:InvokeServer() end)
			if ok and type(res) == "table" then
				mm2.serverData = res
			end
			mm2.fetchingData = false
		end)
	end

	mm2.applyRolePayload = function(data)
		if type(data) ~= "table" then return end
		for name, info in pairs(data) do
			if type(info) == "table" and info.Role then
				mm2.roleCache[name] = { Role = info.Role, Dead = info.Dead == true or info.Killed == true }
			end
		end
	end

	mm2.scanRoles = function()
		table.clear(mm2.roles)
		mm2.murderer = nil
		mm2.sheriff = nil

		local now = os.clock()
		if now - mm2.lastDataFetch >= 0.8 then
			mm2.lastDataFetch = now
			mm2.fetchServerRolesAsync()
		end
		local serverData = mm2.serverData
		local plrs = Players:GetPlayers()
		for i = 1, #plrs do
			local plr = plrs[i]
			if mm2.isAliveChar(plr) then
				local role = nil
				local entry = serverData and serverData[plr.Name]
				if type(entry) == "table" then
					if entry.Killed == true or entry.Dead == true then
						role = nil
					elseif entry.Role == "Murderer" then
						role = "Murderer"
					elseif entry.Role == "Sheriff" or entry.Role == "Hero" then
						role = "Sheriff"
					elseif entry.Role == "Innocent" then
						role = "Innocent"
					end
				end
				local cached = mm2.roleCache[plr.Name]
				if not role and cached and not cached.Dead then
					if cached.Role == "Murderer" then
						role = "Murderer"
					elseif cached.Role == "Sheriff" or cached.Role == "Hero" then
						role = "Sheriff"
					elseif cached.Role == "Innocent" then
						role = "Innocent"
					end
				end
				if mm2.getTool(plr, { "knife" }) then
					role = "Murderer"
				elseif mm2.getTool(plr, { "gun", "revolver" }) then
					role = "Sheriff"
				end
				if role then
					mm2.roles[plr] = role
					if role == "Murderer" then
						mm2.murderer = plr
					elseif role == "Sheriff" then
						mm2.sheriff = plr
					end
				end
			end
		end
	end

	mm2.isLocalMurderer = function()
		return mm2.roles[LP] == "Murderer" or mm2.getTool(LP, { "knife" }) ~= nil
	end

	mm2.isLocalSheriff = function()
		return mm2.roles[LP] == "Sheriff" or mm2.getTool(LP, { "gun", "revolver" }) ~= nil
	end

	mm2.destroyRoleEsp = function(plr)
		local e = mm2.roleEsps[plr]
		if not e then return end
		if e.hl then pcall(function() e.hl:Destroy() end) end
		if e.bb then pcall(function() e.bb:Destroy() end) end
		mm2.roleEsps[plr] = nil
	end

	mm2.clearAllRoleEsp = function()
		for plr in pairs(mm2.roleEsps) do
			mm2.destroyRoleEsp(plr)
		end
	end

	mm2.clearGunEsp = function()
		if mm2.gunEsp.hl then pcall(function() mm2.gunEsp.hl:Destroy() end); mm2.gunEsp.hl = nil end
		if mm2.gunEsp.bb then pcall(function() mm2.gunEsp.bb:Destroy() end); mm2.gunEsp.bb = nil end
		mm2.gunEsp.lbl = nil
		mm2.gunEsp.target = nil
	end

	mm2.updateRoleEsp = function()
		if not Settings.MM2_RoleESP then
			mm2.clearAllRoleEsp()
			return
		end
		local activeHrp = Hub.getActiveHRP()
		local cam = workspace.CurrentCamera
		for plr in pairs(mm2.roleEsps) do
			if not plr.Parent then mm2.destroyRoleEsp(plr) end
		end
		local plrs = Players:GetPlayers()
		for i = 1, #plrs do
			local plr = plrs[i]
			if plr ~= LP then
				local role = mm2.roles[plr]
				local alive, ch, _, hrp = mm2.isAliveChar(plr)
				local wantShow = alive and ch and hrp and (role == "Murderer" or role == "Sheriff" or (Settings.MM2_ShowInnocents == true and role == "Innocent"))
				if not wantShow then
					mm2.destroyRoleEsp(plr)
				else
					local e = mm2.roleEsps[plr]
					if not e or e.char ~= ch or not e.hl or not e.hl.Parent or not e.bb or not e.bb.Parent then
						mm2.destroyRoleEsp(plr)
						local hl = Instance.new("Highlight")
						hl.Name = "MOPSI12_MM2_HL"
						hl.DepthMode = Enum.HighlightDepthMode.AlwaysOnTop
						hl.OutlineTransparency = 0
						hl.Adornee = ch
						hl.Parent = ch

						local headOrHrp = ch:FindFirstChild("Head") or hrp
						local bb = Instance.new("BillboardGui")
						bb.Name = "MOPSI12_MM2_BB"
						bb.AlwaysOnTop = true
						bb.Size = UDim2.fromOffset(180, 42)
						bb.StudsOffsetWorldSpace = Vector3.new(0, 2.8, 0)
						bb.Adornee = headOrHrp
						bb.Parent = headOrHrp

						local roleLbl = Instance.new("TextLabel")
						roleLbl.Name = "RoleTitle"
						roleLbl.Size = UDim2.new(1, 0, 0, 22)
						roleLbl.Position = UDim2.fromOffset(0, 0)
						roleLbl.BackgroundTransparency = 1
						roleLbl.Font = Enum.Font.GothamBold
						roleLbl.TextSize = 16
						roleLbl.TextStrokeColor3 = Color3.new(0, 0, 0)
						roleLbl.TextStrokeTransparency = 0.1
						roleLbl.Parent = bb

						local subLbl = Instance.new("TextLabel")
						subLbl.Name = "RoleSub"
						subLbl.Size = UDim2.new(1, 0, 0, 16)
						subLbl.Position = UDim2.fromOffset(0, 21)
						subLbl.BackgroundTransparency = 1
						subLbl.Font = Enum.Font.RobotoMono
						subLbl.TextSize = 12
						subLbl.TextColor3 = Color3.fromRGB(245, 245, 245)
						subLbl.TextStrokeColor3 = Color3.new(0, 0, 0)
						subLbl.TextStrokeTransparency = 0.25
						subLbl.Parent = bb

						e = { hl = hl, bb = bb, roleLbl = roleLbl, subLbl = subLbl, char = ch }
						mm2.roleEsps[plr] = e
					end

					local dist = activeHrp and (activeHrp.Position - hrp.Position).Magnitude or (cam and (cam.CFrame.Position - hrp.Position).Magnitude or 0)
					if role == "Murderer" then
						e.hl.FillColor = Color3.fromRGB(255, 0, 0)
						e.hl.OutlineColor = Color3.fromRGB(255, 195, 195)
						e.hl.FillTransparency = 0.42
						e.bb.Enabled = true
						e.roleLbl.Text = L("Убийца", "Murderer")
						e.roleLbl.TextColor3 = Color3.fromRGB(255, 75, 75)
						e.subLbl.Text = string.format("%s • %d%s", plr.DisplayName, math.floor(dist + 0.5), L(" м", " m"))
					elseif role == "Sheriff" then
						e.hl.FillColor = Color3.fromRGB(0, 132, 255)
						e.hl.OutlineColor = Color3.fromRGB(175, 225, 255)
						e.hl.FillTransparency = 0.42
						e.bb.Enabled = true
						e.roleLbl.Text = L("Шериф", "Sheriff")
						e.roleLbl.TextColor3 = Color3.fromRGB(85, 175, 255)
						e.subLbl.Text = string.format("%s • %d%s", plr.DisplayName, math.floor(dist + 0.5), L(" м", " m"))
					else
						e.hl.FillColor = Color3.fromRGB(56, 255, 112)
						e.hl.OutlineColor = Color3.fromRGB(185, 255, 200)
						e.hl.FillTransparency = 0.68
						e.bb.Enabled = false
					end
				end
			end
		end
	end

	mm2.updateGunEsp = function()
		if not Settings.MM2_GunESP then
			mm2.clearGunEsp()
			return
		end
		local gunObj = mm2.findDroppedGun()
		local gunPart = mm2.getGunPart(gunObj)
		if not gunObj or not gunPart then
			mm2.clearGunEsp()
			return
		end
		if mm2.gunEsp.target ~= gunObj or not mm2.gunEsp.hl or not mm2.gunEsp.hl.Parent or not mm2.gunEsp.bb or not mm2.gunEsp.bb.Parent then
			mm2.clearGunEsp()
			local hl = Instance.new("Highlight")
			hl.Name = "MOPSI12_MM2_GunHL"
			hl.FillColor = Color3.fromRGB(255, 220, 40)
			hl.OutlineColor = Color3.new(1, 1, 1)
			hl.FillTransparency = 0.25
			hl.DepthMode = Enum.HighlightDepthMode.AlwaysOnTop
			hl.Adornee = gunObj
			hl.Parent = gunObj

			local bb = Instance.new("BillboardGui")
			bb.Name = "MOPSI12_MM2_GunBB"
			bb.AlwaysOnTop = true
			bb.Size = UDim2.fromOffset(170, 26)
			bb.StudsOffsetWorldSpace = Vector3.new(0, 1.5, 0)
			bb.Adornee = gunPart
			bb.Parent = gunPart

			local lbl = Instance.new("TextLabel")
			lbl.Size = UDim2.fromScale(1, 1)
			lbl.BackgroundTransparency = 1
			lbl.Font = Enum.Font.GothamBold
			lbl.TextSize = 14
			lbl.TextColor3 = Color3.fromRGB(255, 230, 75)
			lbl.TextStrokeColor3 = Color3.new(0, 0, 0)
			lbl.TextStrokeTransparency = 0.15
			lbl.Parent = bb

			mm2.gunEsp.hl = hl
			mm2.gunEsp.bb = bb
			mm2.gunEsp.lbl = lbl
			mm2.gunEsp.target = gunObj
		end
		local activeHrp = Hub.getActiveHRP()
		local dist = activeHrp and (activeHrp.Position - gunPart.Position).Magnitude or 0
		if mm2.gunEsp.lbl then
			mm2.gunEsp.lbl.Text = string.format("%s • %d%s", L("Выпавший пистолет", "Dropped Gun"), math.floor(dist + 0.5), L(" м", " m"))
		end
	end

	mm2.targetPart = function(char)
		if not char then return nil end
		if Settings.MM2_AimBone == "Head" then
			return char:FindFirstChild("Head") or char:FindFirstChild("HumanoidRootPart")
		end
		return char:FindFirstChild("UpperTorso") or char:FindFirstChild("Torso") or char:FindFirstChild("HumanoidRootPart")
	end

	mm2.pathHit = function(fromPos, toPos, tChar)
		local dir = toPos - fromPos
		local dist = dir.Magnitude
		if dist < 0.5 then return "clear" end
		local params = RaycastParams.new()
		params.FilterType = Enum.RaycastFilterType.Exclude
		local ignore = { workspace.CurrentCamera }
		if LP.Character then table.insert(ignore, LP.Character) end
		local ghost = getInvisClone()
		if ghost then table.insert(ignore, ghost) end
		if tChar then
			local desc = tChar:GetDescendants()
			for i = 1, #desc do
				if desc[i]:IsA("Accessory") or desc[i]:IsA("Accoutrement") then
					table.insert(ignore, desc[i])
				end
			end
		end
		params.FilterDescendantsInstances = ignore
		params.IgnoreWater = true
		local res = workspace:Raycast(fromPos, dir.Unit * (dist + 1), params)
		if not res then return "clear" end
		if tChar and (res.Instance:IsDescendantOf(tChar) or res.Instance == tChar) then
			return "target"
		end
		local hp = mm2.charFromPart(res.Instance)
		if hp and hp ~= LP and mm2.roles[hp] ~= "Murderer" then
			return "innocent"
		end
		return "wall"
	end

	mm2.canShoot = function(fromPos, toPos, tChar)
		local hit = mm2.pathHit(fromPos, toPos, tChar)
		if hit == "innocent" then return false end
		if Settings.MM2_WallCheck == false then return true end
		return hit ~= "wall"
	end

	mm2.predict = function(part, shooterPart)
		if not part then return nil end
		local ok, ping = pcall(function() return LP:GetNetworkPing() end)
		if not ok or type(ping) ~= "number" or ping ~= ping then ping = 0.05 end
		local relVel = part.AssemblyLinearVelocity or part.Velocity or Vector3.zero
		if shooterPart then
			relVel = relVel - (shooterPart.AssemblyLinearVelocity or shooterPart.Velocity or Vector3.zero)
		end
		return part.Position + relVel * (ping * 1.15)
	end

	mm2.equippedGun = function(autoEquip)
		local alive, c, h = mm2.isAliveChar(LP)
		if not alive or not c then return nil end
		local chs = c:GetChildren()
		for i = 1, #chs do
			local t = chs[i]
			if t:IsA("Tool") then
				local low = t.Name:lower()
				if low:find("gun", 1, true) or low:find("revolver", 1, true) then
					return t
				end
			end
		end
		if not autoEquip then return nil end
		local bp = LP:FindFirstChildOfClass("Backpack")
		if bp and h then
			local bchs = bp:GetChildren()
			for i = 1, #bchs do
				local t = bchs[i]
				if t:IsA("Tool") then
					local low = t.Name:lower()
					if low:find("gun", 1, true) or low:find("revolver", 1, true) then
						pcall(function() h:EquipTool(t) end)
						task.wait(0.1)
						return (t.Parent == c and t) or c:FindFirstChild(t.Name)
					end
				end
			end
		end
		return nil
	end

	mm2.shootRemote = function(gun)
		if not gun then return nil end
		local direct = gun:FindFirstChild("Shoot")
		if direct and (direct:IsA("RemoteEvent") or direct:IsA("RemoteFunction")) then
			return direct
		end
		for _, name in ipairs({ "ShootGun", "Shoot" }) do
			local found = gun:FindFirstChild(name, true)
			if found and (found:IsA("RemoteFunction") or found:IsA("RemoteEvent")) then
				return found
			end
		end
		return nil
	end

	mm2.gunOrigin = function()
		local c = LP.Character
		local h = c and c:FindFirstChild("HumanoidRootPart")
		if not h then return nil end
		local att = h:FindFirstChild("GunRaycastAttachment")
		return att and att.WorldCFrame or h.CFrame
	end

	mm2.fireAt = function(part, plr, throughWalls, silent)
		if not part then return false, "no_target" end
		if plr and plr ~= mm2.murderer and mm2.roles[plr] ~= "Murderer" then
			return false, "not_murderer"
		end
		local gun = mm2.equippedGun(true)
		if not gun then
			if not silent then notify("MM2", L("У вас нет пистолета", "You don't have a gun"), "err") end
			return false, "no_gun"
		end
		local rem = mm2.shootRemote(gun)
		if not rem then return false, "no_remote" end
		local alive, _, _, my = mm2.isAliveChar(LP)
		if not alive or not my then return false, "no_char" end
		local aim = mm2.predict(part, my) or part.Position
		if rem:IsA("RemoteFunction") then
			local ok = pcall(function() rem:InvokeServer(1, aim, "AH") end)
			return ok, "ok"
		end
		local origin
		if throughWalls then
			origin = CFrame.new(part.Position + Vector3.new(0, 3, 0), part.Position)
		else
			origin = mm2.gunOrigin() or my.CFrame
			if not mm2.canShoot(my.Position, part.Position, plr and plr.Character) then
				return false, "blocked"
			end
		end
		local ok = pcall(function() rem:FireServer(origin, CFrame.new(aim)) end)
		return ok, "ok"
	end

	mm2.shootMurderer = function(throughWalls, silent)
		if not mm2.murderer or not mm2.isAliveChar(mm2.murderer) then
			mm2.scanRoles()
		end
		local m = mm2.murderer
		if not m or not mm2.isAliveChar(m) then
			if not silent then notify("MM2", L("Убийца не найден или мёртв", "Murderer not found or dead"), "err") end
			return false
		end
		local tp = mm2.targetPart(m.Character)
		if not tp then return false end
		local ok, reason = mm2.fireAt(tp, m, throughWalls, silent)
		if not ok and not silent and reason == "blocked" then
			notify("MM2", L("Убийца за стеной (отключите Проверка стен)", "Murderer behind wall (disable Wall Check)"), "err")
		end
		return ok
	end

	mm2.setupSilentAim = function()
		if mm2.namecallHooked then return true end
		if type(hookmetamethod) ~= "function" or type(getnamecallmethod) ~= "function" or type(newcclosure) ~= "function" then
			return false
		end
		local okHook = pcall(function()
			local checkCallerFn = type(checkcaller) == "function" and checkcaller or function() return false end
			mm2.oldNamecall = hookmetamethod(game, "__namecall", newcclosure(function(self, ...)
				if not Hub.Unloaded and Settings.MM2_SilentAim and not checkCallerFn() and typeof(self) == "Instance" then
					local method = getnamecallmethod()
					local isShoot = (method == "FireServer" and self.Name == "Shoot")
						or (method == "InvokeServer" and (self.Name == "ShootGun" or self.Name == "Shoot"))
					if isShoot then
						local m = mm2.murderer
						if m and mm2.isAliveChar(m) then
							local tp = mm2.targetPart(m.Character)
							local my = LP.Character and LP.Character:FindFirstChild("HumanoidRootPart")
							if tp and my and mm2.canShoot(my.Position, tp.Position, m.Character) then
								local n = select("#", ...)
								local args = { ... }
								local pred = mm2.predict(tp, my)
								if pred and n >= 2 then
									args[2] = method == "FireServer" and CFrame.new(pred) or pred
									return mm2.oldNamecall(self, unpack(args, 1, n))
								end
							end
						end
					end
				end
				return mm2.oldNamecall(self, ...)
			end))
		end)
		mm2.namecallHooked = okHook
		return okHook
	end

	mm2.syncFOVCircle = function()
		if Hub.Unloaded or not Settings.MM2_FOVCircle then
			if mm2.fovGui then mm2.fovGui.Enabled = false end
			return
		end
		if not mm2.fovGui or not mm2.fovGui.Parent then
			local host = getGuiHost()
			if not host then return end
			local old = host:FindFirstChild("MOPSI12_MM2_FOV")
			if old then pcall(function() old:Destroy() end) end
			local gui = Instance.new("ScreenGui")
			gui.Name = "MOPSI12_MM2_FOV"
			gui.ResetOnSpawn = false
			gui.IgnoreGuiInset = true
			gui.DisplayOrder = 11
			gui.Parent = host

			local f = Instance.new("Frame")
			f.Name = "Circle"
			f.BackgroundTransparency = 1
			f.AnchorPoint = Vector2.new(0.5, 0.5)
			f.Position = UDim2.fromScale(0.5, 0.5)
			f.Active = false
			f.Parent = gui

			local st = Instance.new("UIStroke")
			st.Thickness = 2
			st.Color = Color3.fromRGB(255, 255, 255)
			st.Transparency = 0.3
			st.Parent = f

			local co = Instance.new("UICorner")
			co.CornerRadius = UDim.new(1, 0)
			co.Parent = f

			mm2.fovGui = gui
			mm2.fovFrame = f
			mm2.fovStroke = st
		end
		local r = tonumber(Settings.MM2_FOVRadius) or 120
		if mm2.fovFrame then
			mm2.fovFrame.Size = UDim2.fromOffset(r * 2, r * 2)
		end
		mm2.fovGui.Enabled = true
	end

	mm2.destroyFOVCircle = function()
		if mm2.fovGui then pcall(function() mm2.fovGui:Destroy() end); mm2.fovGui = nil end
		mm2.fovFrame = nil
		mm2.fovStroke = nil
	end

	mm2.getAimScreenCenter = function(cam)
		if UserInputService.TouchEnabled or not UserInputService.MouseEnabled then
			local vs = cam.ViewportSize
			return Vector2.new(vs.X * 0.5, vs.Y * 0.5)
		end
		return UserInputService:GetMouseLocation()
	end

	mm2.localKnife = function()
		local c = LP.Character
		if not c then return nil end
		local chs = c:GetChildren()
		for i = 1, #chs do
			local t = chs[i]
			if t:IsA("Tool") and t.Name:lower():find("knife", 1, true) then
				return t
			end
		end
		return nil
	end

	mm2.equipKnife = function()
		local knife = mm2.localKnife()
		if knife then return knife end
		local alive, c, h = mm2.isAliveChar(LP)
		if not alive or not c or not h then return nil end
		local bp = LP:FindFirstChildOfClass("Backpack")
		if bp then
			local chs = bp:GetChildren()
			for i = 1, #chs do
				local t = chs[i]
				if t:IsA("Tool") and t.Name:lower():find("knife", 1, true) then
					pcall(function() h:EquipTool(t) end)
					task.wait(0.2)
					return mm2.localKnife()
				end
			end
		end
		return nil
	end

	mm2.nearestVictim = function()
		local alive, _, _, my = mm2.isAliveChar(LP)
		if not alive or not my then return nil, math.huge end
		local best, bd = nil, math.huge
		local plrs = Players:GetPlayers()
		for i = 1, #plrs do
			local p = plrs[i]
			if p ~= LP and not Hub._wlSet[p.Name] then
				local pAlive, _, _, h = mm2.isAliveChar(p)
				if pAlive and h then
					local d = (my.Position - h.Position).Magnitude
					if d < bd then
						bd = d
						best = p
					end
				end
			end
		end
		return best, bd
	end

	mm2.throwKnifeAt = function(target)
		local knife = mm2.localKnife()
		if not knife then return false end
		local alive, _, _, my = mm2.isAliveChar(LP)
		local tAlive, tChar, _, tp = mm2.isAliveChar(target)
		if not alive or not my or not tAlive or not tp then return false end
		if not mm2.canShoot(my.Position, tp.Position, tChar) then return false end
		local ev = knife:FindFirstChild("Events")
		local throw = (ev and (ev:FindFirstChild("KnifeThrown") or ev:FindFirstChild("Throw"))) or knife:FindFirstChild("Throw", true)
		local vel = tp.AssemblyLinearVelocity or tp.Velocity or Vector3.zero
		local pred = tp.Position + vel * 0.3
		local from = CFrame.new(my.Position + Vector3.new(0, 2, 0))
		if throw and throw:IsA("RemoteEvent") then
			return pcall(function() throw:FireServer(from, CFrame.new(pred)) end)
		elseif throw and throw:IsA("RemoteFunction") then
			return pcall(function() throw:InvokeServer(from, CFrame.new(pred)) end)
		end
		return false
	end

	mm2.killAllAura = function()
		if mm2.killAllBusy then return true end
		local knife = mm2.equipKnife()
		if not knife then return false end
		local ev = knife:FindFirstChild("Events")
		local stab = ev and ev:FindFirstChild("KnifeStabbed")
		local touch = ev and ev:FindFirstChild("HandleTouched")
		if not stab or not touch then return false end
		mm2.killAllBusy = true
		local saved = {}
		local plrs = Players:GetPlayers()
		for i = 1, #plrs do
			local p = plrs[i]
			if p ~= LP and not Hub._wlSet[p.Name] and p.Character then
				local h = p.Character:FindFirstChild("HumanoidRootPart")
				if h then
					saved[p] = { size = h.Size, trans = h.Transparency, coll = h.CanCollide }
					h.Size = Vector3.new(60, 60, 60)
					h.Transparency = 1
					h.CanCollide = false
				end
			end
		end
		local start = os.clock()
		task.spawn(function()
			while os.clock() - start < 5 and not Hub.Unloaded do
				pcall(function() stab:FireServer() end)
				local curPlrs = Players:GetPlayers()
				for i = 1, #curPlrs do
					local p = curPlrs[i]
					if p ~= LP and not Hub._wlSet[p.Name] then
						local pAlive, ch = mm2.isAliveChar(p)
						if pAlive and ch then
							local parts = ch:GetChildren()
							for j = 1, #parts do
								if parts[j]:IsA("BasePart") then
									pcall(function() touch:FireServer(parts[j]) end)
								end
							end
						end
					end
				end
				task.wait(0.03)
			end
			for p, data in pairs(saved) do
				if p.Character then
					local h = p.Character:FindFirstChild("HumanoidRootPart")
					if h then
						h.Size = data.size
						h.Transparency = data.trans
						h.CanCollide = data.coll
					end
				end
			end
			mm2.killAllBusy = false
		end)
		return true
	end

	mm2.knifeAuraStep = function()
		local knife = mm2.getTool(LP, { "knife" })
		local alive, ch, hum, hrp = mm2.isAliveChar(LP)
		if not knife or not alive or not ch or not hum or not hrp then return end
		local range = tonumber(Settings.MM2_KnifeRange) or 12
		local victims = {}
		local plrs = Players:GetPlayers()
		for i = 1, #plrs do
			local plr = plrs[i]
			if plr ~= LP and not Hub._wlSet[plr.Name] then
				local pAlive, pChar, _, pHrp = mm2.isAliveChar(plr)
				if pAlive and pChar and pHrp and (pHrp.Position - hrp.Position).Magnitude <= range then
					table.insert(victims, pChar)
				end
			end
		end
		if #victims == 0 then return end
		if knife.Parent ~= ch then
			pcall(function() hum:EquipTool(knife) end)
		end
		local ev = knife:FindFirstChild("Events")
		local stab = ev and ev:FindFirstChild("KnifeStabbed")
		local touch = ev and ev:FindFirstChild("HandleTouched")
		if stab and touch then
			pcall(function() stab:FireServer() end)
			for i = 1, #victims do
				local vHrp = victims[i]:FindFirstChild("HumanoidRootPart") or victims[i]:FindFirstChildWhichIsA("BasePart")
				if vHrp then
					pcall(function() touch:FireServer(vHrp) end)
				end
			end
		else
			local stabRemote = knife:FindFirstChild("Stab", true)
			if stabRemote and stabRemote:IsA("RemoteEvent") then
				pcall(function() stabRemote:FireServer("Down") end)
			end
			pcall(function() knife:Activate() end)
		end
	end

	mm2.grabDroppedGun = function(silent)
		if mm2.grabbing then return false end
		if mm2.isLocalMurderer() then
			if not silent then notify("MM2", L("Убийца не может подобрать пистолет", "Murderer cannot pick up the gun"), "err") end
			return false
		end
		local alive, ch, _, hrp = mm2.isAliveChar(LP)
		if not alive or not ch or not hrp then
			if not silent then notify("MM2", L("Персонаж не найден", "Character not found"), "err") end
			return false
		end
		local gunObj = mm2.findDroppedGun()
		local gunPart = mm2.getGunPart(gunObj)
		if not gunPart then
			if not silent then notify("MM2", L("Выпавший пистолет не найден", "Dropped gun not found"), "err") end
			return false
		end

		mm2.grabbing = true
		local fti = type(firetouchinterest) == "function" and firetouchinterest or nil
		if fti then
			for _ = 1, 4 do
				if Hub.Unloaded or not gunPart.Parent or mm2.getTool(LP, { "gun", "revolver" }) then break end
				for _, bName in ipairs({ "HumanoidRootPart", "RightHand", "LeftHand" }) do
					local b = ch:FindFirstChild(bName)
					if b then
						pcall(fti, gunPart, b, 0)
						task.wait(0.02)
						pcall(fti, gunPart, b, 1)
					end
				end
				task.wait(0.05)
			end
		end

		if not getInvisClone() and not mm2.getTool(LP, { "gun", "revolver" }) and gunPart.Parent and hrp.Parent then
			local oldCF = hrp.CFrame
			hrp.CFrame = gunPart.CFrame + Vector3.new(0, 1.2, 0)
			local deadline = os.clock() + 0.28
			while os.clock() < deadline do
				task.wait(0.03)
				if Hub.Unloaded or not hrp.Parent or mm2.getTool(LP, { "gun", "revolver" }) or not gunPart.Parent then break end
				if fti then
					pcall(fti, gunPart, hrp, 0)
					pcall(fti, gunPart, hrp, 1)
				end
			end
			if hrp and hrp.Parent then
				zeroPartVel(hrp)
				hrp.CFrame = oldCF
			end
		end

		mm2.grabbing = false
		return mm2.getTool(LP, { "gun", "revolver" }) ~= nil
	end

	mm2.destroyMobileShootBtn = function()
		for i = 1, #mm2.shootConns do
			pcall(function() mm2.shootConns[i]:Disconnect() end)
		end
		table.clear(mm2.shootConns)
		if mm2.shootGui then pcall(function() mm2.shootGui:Destroy() end); mm2.shootGui = nil end
		mm2.shootBtn = nil
		mm2.shootStroke = nil
		mm2.shootLabel = nil
		mm2.lastShootKey = ""
	end

	mm2.updateMobileShootVisual = function(force)
		if not mm2.shootBtn or not mm2.shootStroke or not mm2.shootLabel then return end
		local hasGun = mm2.getTool(LP, { "gun", "revolver" }) ~= nil
		local hasMurd = mm2.murderer ~= nil and mm2.isAliveChar(mm2.murderer)
		local key = tostring(hasGun) .. "|" .. tostring(hasMurd) .. "|" .. tostring(Settings.Language or "English")
		if not force and key == mm2.lastShootKey then return end
		mm2.lastShootKey = key
		if hasGun and hasMurd then
			mm2.shootStroke.Color = Color3.fromRGB(65, 165, 255)
			mm2.shootBtn.BackgroundColor3 = Color3.fromRGB(22, 42, 68)
			mm2.shootLabel.Text = L("ВЫСТРЕЛ", "SHOOT")
			mm2.shootLabel.TextColor3 = Color3.fromRGB(165, 225, 255)
		elseif hasGun then
			mm2.shootStroke.Color = Color3.fromRGB(255, 210, 75)
			mm2.shootBtn.BackgroundColor3 = Color3.fromRGB(45, 38, 20)
			mm2.shootLabel.Text = L("ВЫСТРЕЛ", "SHOOT")
			mm2.shootLabel.TextColor3 = Color3.fromRGB(255, 225, 120)
		else
			mm2.shootStroke.Color = Color3.fromRGB(95, 95, 105)
			mm2.shootBtn.BackgroundColor3 = Color3.fromRGB(28, 28, 32)
			mm2.shootLabel.Text = L("НЕТ ОРУЖИЯ", "NO GUN")
			mm2.shootLabel.TextColor3 = Color3.fromRGB(175, 175, 185)
		end
	end

	mm2.syncMobileShootBtn = function()
		if Hub.Unloaded or not Settings.MM2_MobileShootBtn then
			mm2.destroyMobileShootBtn()
			return
		end
		if mm2.shootGui and mm2.shootGui.Parent then
			mm2.updateMobileShootVisual(true)
			return
		end
		mm2.destroyMobileShootBtn()
		local host = getGuiHost()
		if not host then return end
		local old = host:FindFirstChild("MOPSI12_MM2ShootGui")
		if old then pcall(function() old:Destroy() end) end

		local gui = Instance.new("ScreenGui")
		gui.Name = "MOPSI12_MM2ShootGui"
		gui.IgnoreGuiInset = true
		gui.ResetOnSpawn = false
		gui.DisplayOrder = 16
		gui.Parent = host

		local vs = getVP()
		local btnSize = 68
		local defX = math.max(12, math.floor(vs.X - btnSize - 24))
		local defY = math.max(12, math.floor(vs.Y * 0.56))
		local px = Settings.MM2_MobileShootPos and Settings.MM2_MobileShootPos.X or defX
		local py = Settings.MM2_MobileShootPos and Settings.MM2_MobileShootPos.Y or defY
		px = math.clamp(roundInt(px), 6, math.max(6, math.floor(vs.X - btnSize - 6)))
		py = math.clamp(roundInt(py), 6, math.max(6, math.floor(vs.Y - btnSize - 6)))

		local btn = Instance.new("TextButton")
		btn.Name = "ShootMurdererMobileBtn"
		btn.Size = UDim2.fromOffset(btnSize, btnSize)
		btn.Position = UDim2.fromOffset(px, py)
		btn.BackgroundColor3 = Color3.fromRGB(28, 28, 32)
		btn.BackgroundTransparency = 0.2
		btn.BorderSizePixel = 0
		btn.Text = ""
		btn.AutoButtonColor = true
		btn.Active = true
		btn.ZIndex = 24
		btn.Parent = gui

		local stroke = Instance.new("UIStroke")
		stroke.ApplyStrokeMode = Enum.ApplyStrokeMode.Border
		stroke.Thickness = 2
		stroke.Color = Color3.fromRGB(95, 95, 105)
		stroke.Parent = btn

		local lbl = Instance.new("TextLabel")
		lbl.Size = UDim2.new(1, -8, 1, -8)
		lbl.Position = UDim2.fromScale(0.5, 0.5)
		lbl.AnchorPoint = Vector2.new(0.5, 0.5)
		lbl.BackgroundTransparency = 1
		lbl.Font = ui.Font
		lbl.TextSize = 11
		lbl.TextWrapped = true
		lbl.TextStrokeColor3 = Color3.new(0, 0, 0)
		lbl.TextStrokeTransparency = 0.35
		lbl.ZIndex = 25
		lbl.Parent = btn

		mm2.shootGui = gui
		mm2.shootBtn = btn
		mm2.shootStroke = stroke
		mm2.shootLabel = lbl
		mm2.updateMobileShootVisual(true)

		table.insert(mm2.shootConns, btn.InputBegan:Connect(function(inp)
			if inp.UserInputState ~= Enum.UserInputState.Begin then return end
			if inp.UserInputType ~= Enum.UserInputType.Touch and inp.UserInputType ~= Enum.UserInputType.MouseButton1 then return end
			local startX, startY = btn.Position.X.Offset, btn.Position.Y.Offset
			ui:_beginDrag(inp, {
				deadzone = 10,
				immediate = false,
				onMove = function(pos, startMouse)
					if not btn.Parent then return end
					local d = pos - startMouse
					local v2 = getVP()
					local nx = math.clamp(roundInt(startX + d.X), 6, math.max(6, math.floor(v2.X - btnSize - 6)))
					local ny = math.clamp(roundInt(startY + d.Y), 6, math.max(6, math.floor(v2.Y - btnSize - 6)))
					btn.Position = UDim2.fromOffset(nx, ny)
				end,
				onEnd = function(_, started)
					if not started then
						task.spawn(mm2.shootMurderer, false, false)
					elseif btn.Parent then
						Settings.MM2_MobileShootPos = { X = btn.Position.X.Offset, Y = btn.Position.Y.Offset }
						Hub:SaveConfig()
					end
				end,
			})
		end))
	end

	mm2.stopSpectate = function()
		if not mm2.spectating then return end
		mm2.spectating = false
		local cam = workspace.CurrentCamera
		local ac = Hub.getActiveChar() or LP.Character
		local h = ac and ac:FindFirstChildOfClass("Humanoid")
		if cam and (h or ac) then
			cam.CameraSubject = h or ac
		end
	end

	mm2.spectateRole = function(roleKey)
		mm2.scanRoles()
		local plr = roleKey == "Murderer" and mm2.murderer or mm2.sheriff
		local alive, ch = mm2.isAliveChar(plr)
		local h = ch and ch:FindFirstChildOfClass("Humanoid")
		if alive and h and workspace.CurrentCamera then
			mm2.spectating = true
			workspace.CurrentCamera.CameraSubject = h
			notify("MM2", L("Наблюдение за ", "Spectating ") .. plr.DisplayName, "ok")
		else
			notify("MM2", roleKey == "Murderer" and L("Убийца не найден или мёртв", "Murderer not found or dead") or L("Шериф не найден или мёртв", "Sheriff not found or dead"), "err")
		end
	end

	mm2.teleportLobby = function()
		local my = Hub.getActiveHRP()
		if not my then return false end
		local lobby = workspace:FindFirstChild("RegularLobby")
		if lobby then
			local spawns = lobby:FindFirstChild("Spawns")
			if spawns then
				local chs = spawns:GetChildren()
				if #chs > 0 then
					my.CFrame = chs[1].CFrame + Vector3.new(0, 3, 0)
					return true
				end
			end
		end
		local wchs = workspace:GetChildren()
		for i = 1, #wchs do
			local obj = wchs[i]
			local spawns = obj:FindFirstChild("Spawns")
			if spawns and obj:GetAttribute("MapID") == nil then
				local chs = spawns:GetChildren()
				if #chs > 0 then
					my.CFrame = chs[1].CFrame + Vector3.new(0, 3, 0)
					return true
				end
			end
		end
		return false
	end

	mm2.teleportMap = function()
		local my = Hub.getActiveHRP()
		local map = mm2.findMap()
		if not my or not map then return false end
		local spawns = map:FindFirstChild("Spawns")
		if not spawns then return false end
		local chs = spawns:GetChildren()
		if #chs == 0 then return false end
		my.CFrame = chs[1].CFrame + Vector3.new(0, 3, 0)
		return true
	end

	mm2.itemKind = function(obj)
		if not obj then return nil end
		local candy = obj:GetAttribute("CandyID")
		local coin = obj:GetAttribute("CoinID")
		local item = obj:GetAttribute("ItemID")
		local val = candy or coin or item
		if val ~= nil then
			if candy ~= nil or tostring(val):lower():find("candy", 1, true) then return "Candy" end
			return "Coin"
		end
		local vis = obj:FindFirstChild("CoinVisual") or obj:FindFirstChild("CandyVisual")
		if vis then
			local c2 = vis:GetAttribute("CandyID")
			local c1 = vis:GetAttribute("CoinID")
			local v2 = c2 or c1
			if v2 ~= nil then
				if c2 ~= nil or tostring(v2):lower():find("candy", 1, true) then return "Candy" end
				return "Coin"
			end
		end
		local low = obj.Name:lower()
		if low:find("candy", 1, true) then return "Candy" end
		if low:find("coin", 1, true) then return "Coin" end
		local par = obj.Parent
		if par and (par:IsA("Model") or par:IsA("Folder")) then
			local plow = par.Name:lower()
			if plow:find("candy", 1, true) then return "Candy" end
			if plow:find("coin", 1, true) then return "Coin" end
		end
		return nil
	end

	mm2.typeMatches = function(typ, farmType)
		if not typ then return true end
		if mm2.farm.coinId and typ == mm2.farm.coinId then return true end
		if typ == farmType then return true end
		local t = tostring(typ):lower()
		if farmType == "Candy" then return t:find("candy", 1, true) ~= nil end
		if farmType == "Coin" then return t:find("candy", 1, true) == nil end
		return true
	end

	mm2.findTargetContainer = function(itemType)
		if mm2.farm.container and mm2.farm.container.Parent then return mm2.farm.container end
		mm2.farm.container = nil
		local now = os.clock()
		if now - mm2.farm.containerCheck < 1 then return nil end
		mm2.farm.containerCheck = now
		local names = { "CoinContainer", "CandyContainer", "ItemContainer", "CandyBagContainer" }
		for i = 1, #names do
			local direct = workspace:FindFirstChild(names[i])
			if direct then mm2.farm.container = direct; return direct end
		end
		local wchs = workspace:GetChildren()
		for i = 1, #wchs do
			local obj = wchs[i]
			if obj:IsA("Model") or obj:IsA("Folder") then
				for j = 1, #names do
					local c = obj:FindFirstChild(names[j])
					if c then mm2.farm.container = c; return c end
				end
			end
		end
		local desc = workspace:GetDescendants()
		for i = 1, #desc do
			local obj = desc[i]
			if obj.Name == "CoinContainer" or obj.Name == "CandyContainer" or obj.Name == "ItemContainer" then
				mm2.farm.container = obj
				return obj
			end
		end
		if itemType == "Coin" then
			for i = 1, #desc do
				local obj = desc[i]
				if obj:IsA("Model") and obj.Name:lower():find("coin", 1, true) then
					local chs = obj:GetChildren()
					for j = 1, #chs do
						if chs[j]:IsA("BasePart") then
							mm2.farm.container = obj
							return obj
						end
					end
				end
			end
		end
		return nil
	end

	mm2.isItemCollectible = function(item, itemType)
		if not item or not item.Parent or not item:IsA("BasePart") then return false end
		if mm2.itemKind(item) ~= itemType then return false end
		if not item.CanTouch then return false end
		if itemType == "Coin" and item.Transparency ~= 1 then return false end
		return item:FindFirstChild("TouchInterest") ~= nil or item:FindFirstChild("TouchTransmitter") ~= nil
	end

	mm2.clearFarmDone = function()
		mm2.farm.done = setmetatable({}, { __mode = "k" })
	end

	mm2.setBagAutoKill = function(state)
		if state then
			if not Settings.MM2_AutoKillMurderer then
				mm2.farm.bagAutoKill = true
				Settings.MM2_AutoKillMurderer = true
				if mm2.autoKillToggle then mm2.autoKillToggle:SetValue(true, true) end
				mm2.syncMainLoop()
			end
		elseif mm2.farm.bagAutoKill then
			mm2.farm.bagAutoKill = false
			Settings.MM2_AutoKillMurderer = false
			if mm2.autoKillToggle then mm2.autoKillToggle:SetValue(false, true) end
			mm2.syncMainLoop()
		end
	end

	mm2.resetFarmRound = function()
		mm2.farm.collected = 0
		mm2.farm.total = 0
		mm2.farm.allDone = false
		mm2.farm.seen = false
		mm2.farm.coinId = nil
		mm2.farm.bagBusy = false
		mm2.farm.bagActionDone = false
		mm2.setBagAutoKill(false)
		mm2.farm.container = nil
		mm2.farm.containerCheck = 0
		mm2.clearFarmDone()
	end

	mm2.findNearestCoin = function(container, itemType)
		if not container or not itemType then return nil, math.huge end
		local ch = LP.Character
		local hrp = ch and ch:FindFirstChild("HumanoidRootPart")
		if not hrp then return nil, math.huge end
		local best, bd = nil, math.huge
		local desc = container:GetDescendants()
		for i = 1, #desc do
			local item = desc[i]
			if mm2.isItemCollectible(item, itemType) and mm2.farm.done[item] == nil then
				local d = (hrp.Position - item.Position).Magnitude
				if d < bd then
					bd = d
					best = item
				end
			end
		end
		return best, bd
	end

	mm2.restoreFarmGravity = function()
		local ch = LP.Character
		local hrp = ch and ch:FindFirstChild("HumanoidRootPart")
		if not hrp then return end
		for _, n in ipairs({ "FarmGravity", "FarmPose", "FarmHoldAttachment" }) do
			local f = hrp:FindFirstChild(n)
			if f then pcall(function() f:Destroy() end) end
		end
	end

	mm2.addFarmGravity = function()
		local ch = LP.Character
		local hrp = ch and ch:FindFirstChild("HumanoidRootPart")
		if not hrp then return end
		mm2.restoreFarmGravity()
		local att = Instance.new("Attachment")
		att.Name = "FarmHoldAttachment"
		att.Parent = hrp
		local hold = Instance.new("LinearVelocity")
		hold.Name = "FarmGravity"
		hold.Attachment0 = att
		hold.RelativeTo = Enum.ActuatorRelativeTo.World
		hold.VelocityConstraintMode = Enum.VelocityConstraintMode.Vector
		hold.ForceLimitsEnabled = false
		hold.VectorVelocity = Vector3.zero
		hold.Parent = hrp
		local pose = Instance.new("AlignOrientation")
		pose.Name = "FarmPose"
		pose.Attachment0 = att
		pose.Mode = Enum.OrientationAlignmentMode.OneAttachment
		pose.CFrame = CFrame.Angles(math.rad(90), 0, 0)
		pose.RigidityEnabled = true
		pose.Parent = hrp
	end

	mm2.farmRestoreParts = function()
		if next(mm2.farm.orig) == nil then return end
		for part, data in pairs(mm2.farm.orig) do
			if part and part.Parent then
				part.CanCollide = data.CanCollide
				part.Massless = data.Massless
			end
		end
		table.clear(mm2.farm.orig)
	end

	mm2.farmStopNoclip = function()
		if mm2.farm.noclipJob then
			mm2.farm.noclipJob:Disconnect()
			mm2.farm.noclipJob = nil
		end
	end

	mm2.farmStartNoclip = function()
		if mm2.farm.noclipJob then return end
		mm2.farm.noclipJob = Scheduler:bind("Stepped", "mm2_farm_noclip", function()
			local ch = LP.Character
			if ch then
				local desc = ch:GetDescendants()
				for i = 1, #desc do
					if desc[i]:IsA("BasePart") then desc[i].CanCollide = false end
				end
			end
		end)
	end

	mm2.farmStopHold = function()
		if mm2.farm.holdJob then
			mm2.farm.holdJob:Disconnect()
			mm2.farm.holdJob = nil
		end
	end

	mm2.stopFarming = function()
		mm2.farmStopHold()
		if mm2.farm.tween then
			pcall(function() mm2.farm.tween:Cancel() end)
			mm2.farm.tween = nil
		end
		mm2.farmStopNoclip()
		if not (mm2.farm.active or mm2.farm.laid) then return end
		mm2.farm.active = false
		mm2.farmRestoreParts()
		local ch = LP.Character
		local hrp = ch and ch:FindFirstChild("HumanoidRootPart")
		if hrp and mm2.farm.laid then
			zeroPartVel(hrp)
			hrp.CFrame = (hrp.CFrame * CFrame.Angles(math.rad(-90), 0, 0)) + Vector3.new(0, 2.5, 0)
		end
		mm2.farm.laid = false
		local hum = ch and ch:FindFirstChildOfClass("Humanoid")
		if hum then
			hum.PlatformStand = false
			pcall(function() hum:SetStateEnabled(Enum.HumanoidStateType.FallingDown, true) end)
			pcall(function() hum:SetStateEnabled(Enum.HumanoidStateType.Ragdoll, true) end)
		end
		mm2.restoreFarmGravity()
	end

	mm2.startFarming = function()
		if mm2.farm.active then return end
		local alive, ch, hum, hrp = mm2.isAliveChar(LP)
		if not alive or not ch or not hum or not hrp then return end
		if LP:GetAttribute("Alive") == false then return end
		mm2.addFarmGravity()
		table.clear(mm2.farm.orig)
		local desc = ch:GetDescendants()
		for i = 1, #desc do
			local part = desc[i]
			if part:IsA("BasePart") then
				mm2.farm.orig[part] = { CanCollide = part.CanCollide, Massless = part.Massless }
			end
		end
		hrp.CFrame = (hrp.CFrame - Vector3.new(0, 2.5, 0)) * CFrame.Angles(math.rad(90), 0, 0)
		hum.PlatformStand = true
		pcall(function() hum:SetStateEnabled(Enum.HumanoidStateType.FallingDown, false) end)
		pcall(function() hum:SetStateEnabled(Enum.HumanoidStateType.Ragdoll, false) end)
		mm2.farm.laid = true
		mm2.farm.active = true
	end

	mm2.farmTween = function(hrp, point, speed)
		if not hrp or not hrp.Parent then return false end
		if mm2.farm.tween then
			pcall(function() mm2.farm.tween:Cancel() end)
			mm2.farm.tween = nil
		end
		local pose = hrp:FindFirstChild("FarmPose")
		if pose then pose.Enabled = false end
		local target = CFrame.new(point) * CFrame.Angles(math.rad(90), 0, 0)
		local dist = (hrp.Position - point).Magnitude
		local duration = math.clamp(dist / math.max(1, tonumber(speed) or 20), 0.01, 3.0)
		local tw = TweenService:Create(hrp, TweenInfo.new(duration, Enum.EasingStyle.Linear), { CFrame = target })
		mm2.farm.tween = tw
		local finished = false
		local conn = tw.Completed:Connect(function() finished = true end)
		tw:Play()
		local startedAt = os.clock()
		while not finished and Settings.MM2_AutoFarm and not Hub.Unloaded and os.clock() - startedAt < duration + 1 do
			RunService.Heartbeat:Wait()
		end
		conn:Disconnect()
		if mm2.farm.tween == tw then mm2.farm.tween = nil end
		if not finished then pcall(function() tw:Cancel() end) end
		if pose and pose.Parent then pose.Enabled = true end
		return finished
	end

	mm2.farmContact = function(hrp, item, itemType)
		if not hrp or not hrp.Parent or not item or not item.Parent then return false end
		if not mm2.isItemCollectible(item, itemType) then return false end
		if (hrp.Position - item.Position).Magnitude > 8 then return false end
		local fti = type(firetouchinterest) == "function" and firetouchinterest or nil
		if fti then
			local ok = pcall(function() fti(hrp, item, 0) end)
			if not ok then return false end
			task.wait(0.1)
			pcall(function() fti(hrp, item, 1) end)
			return true
		end
		local oldCF = hrp.CFrame
		hrp.CFrame = CFrame.new(item.Position) * CFrame.Angles(math.rad(90), 0, 0)
		task.wait(0.12)
		if hrp.Parent then hrp.CFrame = oldCF end
		return true
	end

	mm2.escapeRich = function(str)
		return tostring(str or ""):gsub("&", "&amp;"):gsub("<", "&lt;"):gsub(">", "&gt;")
	end

	mm2.updateFarmPara = function()
		if not mm2.farmPara then return end
		local text
		if Settings.MM2_AutoFarm or Settings.MM2_FastFarm then
			local elapsed = math.max(0, os.time() - (mm2.farm.startTime or os.time()))
			local hh = math.floor(elapsed / 3600)
			local mm = math.floor((elapsed % 3600) / 60)
			local ss = math.floor(elapsed % 60)
			local statusTxt = L("Ожидание раунда", "Waiting for round")
			if mm2.farm.allDone then
				statusTxt = L("Сумка полна", "Bag full")
			elseif mm2.farm.active or mm2.fastFarming then
				statusTxt = L("Фармит", "Farming")
			elseif mm2.roundActive then
				statusTxt = L("Ожидание монет", "Waiting for coins")
			end
			local rate = (elapsed > 0 and mm2.farm.collected > 0) and math.floor((mm2.farm.collected / elapsed) * 3600) or 0
			text = string.format("%s: %s\n%s: %d/%d\n%s: %02d:%02d:%02d\n%s: %d/h",
				L("Статус", "Status"), statusTxt,
				L("Собрано", "Collected"), mm2.farm.collected, mm2.farm.total,
				L("Сессия", "Session"), hh, mm, ss,
				L("Скорость", "Rate"), rate
			)
		else
			text = string.format("%s: %s\n%s: 0/0\n%s: 00:00:00\n%s: 0/h",
				L("Статус", "Status"), L("Простой", "Idle"),
				L("Собрано", "Collected"),
				L("Сессия", "Session"),
				L("Скорость", "Rate")
			)
		end
		if text ~= mm2.lastFarmText then
			mm2.lastFarmText = text
			mm2.farmPara:SetContent(text)
		end
	end

	mm2.destroyFloatingInfo = function()
		for i = 1, #mm2.infoConns do
			pcall(function() mm2.infoConns[i]:Disconnect() end)
		end
		table.clear(mm2.infoConns)
		if mm2.infoGui then pcall(function() mm2.infoGui:Destroy() end); mm2.infoGui = nil end
		mm2.infoCard = nil
		mm2.infoLbl = nil
		mm2.lastInfoText = ""
	end

	mm2.updateFloatingInfo = function(force)
		if not mm2.infoLbl or not mm2.infoLbl.Parent or not mm2.infoCard then return end
		local murdText = mm2.murderer and mm2.escapeRich(mm2.murderer.DisplayName) or L("Нет", "None")
		local sherText = mm2.sheriff and mm2.escapeRich(mm2.sheriff.DisplayName) or L("Нет", "None")
		local gunOnGround = mm2.findDroppedGun() ~= nil
		local gunState = gunOnGround and L("На земле", "Dropped") or (mm2.sheriff and L("В руках", "Held") or L("Нет", "None"))
		local gunColor = gunOnGround and "#FFE15A" or (mm2.sheriff and "#78D2FF" or "#B8BAC4")
		local farming = Settings.MM2_AutoFarm or Settings.MM2_FastFarm
		local text = string.format(
			'<font color="#FF6464"><b>%s:</b></font> %s\n<font color="#5AB4FF"><b>%s:</b></font> %s\n<font color="%s"><b>%s:</b></font> %s',
			mm2.escapeRich(L("Убийца", "Murderer")), murdText,
			mm2.escapeRich(L("Шериф", "Sheriff")), sherText,
			gunColor, mm2.escapeRich(L("Пистолет", "Gun")), mm2.escapeRich(gunState)
		)
		if farming then
			text = text .. string.format('\n<font color="#6CFF96"><b>%s:</b></font> %d/%d', mm2.escapeRich(L("Монеты", "Coins")), mm2.farm.collected, mm2.farm.total)
		end
		if not force and text == mm2.lastInfoText then return end
		mm2.lastInfoText = text
		mm2.infoLbl.Text = text
		if not Settings.MM2_FloatingInfoSize then
			local autoH = farming and 82 or 66
			mm2.infoCard.Size = UDim2.fromOffset(220, autoH)
			mm2.infoLbl.TextSize = 12
		end
	end

	mm2.syncFloatingInfo = function()
		if Hub.Unloaded or not Settings.MM2_FloatingInfo then
			mm2.destroyFloatingInfo()
			return
		end
		if mm2.infoGui and mm2.infoGui.Parent then
			mm2.updateFloatingInfo(true)
			return
		end
		mm2.destroyFloatingInfo()
		local host = getGuiHost()
		if not host then return end
		local old = host:FindFirstChild("MOPSI12_MM2_InfoGui")
		if old then pcall(function() old:Destroy() end) end

		local gui = Instance.new("ScreenGui")
		gui.Name = "MOPSI12_MM2_InfoGui"
		gui.IgnoreGuiInset = true
		gui.ResetOnSpawn = false
		gui.DisplayOrder = 15
		gui.Parent = host

		local minW, maxW = 150, 460
		local minH, maxH = 54, 220
		local farming = Settings.MM2_AutoFarm or Settings.MM2_FastFarm
		local defW, defH = 220, farming and 82 or 66
		local cardW = Settings.MM2_FloatingInfoSize and math.clamp(roundInt(Settings.MM2_FloatingInfoSize.W), minW, maxW) or defW
		local cardH = Settings.MM2_FloatingInfoSize and math.clamp(roundInt(Settings.MM2_FloatingInfoSize.H), minH, maxH) or defH
		local vs = getVP()
		local initX = Settings.MM2_FloatingInfoPos and Settings.MM2_FloatingInfoPos.X or 16
		local initY = Settings.MM2_FloatingInfoPos and Settings.MM2_FloatingInfoPos.Y or math.max(54, math.floor(vs.Y * 0.14))
		initX = math.clamp(roundInt(initX), 6, math.max(6, math.floor(vs.X - cardW - 6)))
		initY = math.clamp(roundInt(initY), 6, math.max(6, math.floor(vs.Y - cardH - 6)))

		local card = Instance.new("TextButton")
		card.Name = "MM2FloatingInfoCard"
		card.Size = UDim2.fromOffset(cardW, cardH)
		card.Position = UDim2.fromOffset(initX, initY)
		card.BackgroundColor3 = ui.Palette.Primary
		card.BackgroundTransparency = 0.22
		card.BorderSizePixel = 0
		card.Text = ""
		card.AutoButtonColor = false
		card.Active = true
		card.ZIndex = 20
		card.Parent = gui

		local stroke = Instance.new("UIStroke")
		stroke.ApplyStrokeMode = Enum.ApplyStrokeMode.Border
		stroke.Color = ui.Palette.Accent
		stroke.Thickness = 1
		stroke.Transparency = 0.35
		stroke.Parent = card

		local lbl = Instance.new("TextLabel")
		lbl.Name = "InfoText"
		lbl.Size = UDim2.new(1, -18, 1, -10)
		lbl.Position = UDim2.fromOffset(8, 5)
		lbl.BackgroundTransparency = 1
		lbl.Font = ui.Font
		lbl.TextSize = math.clamp(math.floor(math.min(cardW * 0.062, cardH * 0.19)), 10, 24)
		lbl.TextColor3 = ui.Palette.HeaderText
		lbl.TextStrokeColor3 = Color3.new(0, 0, 0)
		lbl.TextStrokeTransparency = 0.45
		lbl.TextXAlignment = Enum.TextXAlignment.Left
		lbl.TextYAlignment = Enum.TextYAlignment.Center
		lbl.RichText = true
		lbl.TextTruncate = Enum.TextTruncate.AtEnd
		lbl.ZIndex = 21
		lbl.Parent = card

		local resizeBtn = Instance.new("TextButton")
		resizeBtn.Name = "ResizeHandle"
		resizeBtn.Size = UDim2.fromOffset(20, 20)
		resizeBtn.Position = UDim2.fromScale(1, 1)
		resizeBtn.AnchorPoint = Vector2.new(1, 1)
		resizeBtn.BackgroundTransparency = 1
		resizeBtn.Text = ""
		resizeBtn.AutoButtonColor = false
		resizeBtn.Active = true
		resizeBtn.ZIndex = 28
		resizeBtn.Parent = card
		for _, spec in ipairs({ { 11, -6, -6 }, { 6, -4, -4 } }) do
			local bar = Instance.new("Frame")
			bar.Size = UDim2.fromOffset(spec[1], 1.5)
			bar.Position = UDim2.new(1, spec[2], 1, spec[3])
			bar.AnchorPoint = Vector2.new(0.5, 0.5)
			bar.Rotation = -45
			bar.BackgroundColor3 = Color3.fromRGB(160, 160, 160)
			bar.BorderSizePixel = 0
			bar.Active = false
			bar.ZIndex = 29
			bar.Parent = resizeBtn
		end

		local function applyInfoLayout(w, h)
			lbl.TextSize = math.clamp(math.floor(math.min(w * 0.062, h * 0.19)), 10, 24)
		end

		mm2.infoGui = gui
		mm2.infoCard = card
		mm2.infoLbl = lbl
		mm2.updateFloatingInfo(true)
		applyInfoLayout(cardW, cardH)

		table.insert(mm2.infoConns, resizeBtn.InputBegan:Connect(function(inp)
			if inp.UserInputState ~= Enum.UserInputState.Begin then return end
			if inp.UserInputType ~= Enum.UserInputType.Touch and inp.UserInputType ~= Enum.UserInputType.MouseButton1 then return end
			local sw, sh = card.Size.X.Offset, card.Size.Y.Offset
			ui:_beginDrag(inp, {
				deadzone = 3,
				immediate = false,
				onMove = function(pos, startMouse)
					if not card.Parent then return end
					local d = pos - startMouse
					local v2 = getVP()
					local nw = math.clamp(math.floor(sw + d.X), minW, maxW)
					local nh = math.clamp(math.floor(sh + d.Y), minH, maxH)
					nw = math.min(nw, math.max(minW, math.floor(v2.X - card.Position.X.Offset - 4)))
					nh = math.min(nh, math.max(minH, math.floor(v2.Y - card.Position.Y.Offset - 4)))
					card.Size = UDim2.fromOffset(nw, nh)
					applyInfoLayout(nw, nh)
				end,
				onEnd = function(_, started)
					if started and card.Parent then
						Settings.MM2_FloatingInfoSize = { W = card.Size.X.Offset, H = card.Size.Y.Offset }
						Hub:SaveConfig()
					end
				end,
			})
		end))

		table.insert(mm2.infoConns, card.InputBegan:Connect(function(inp)
			if inp.UserInputState ~= Enum.UserInputState.Begin then return end
			if inp.UserInputType ~= Enum.UserInputType.Touch and inp.UserInputType ~= Enum.UserInputType.MouseButton1 then return end
			local sx, sy = card.Position.X.Offset, card.Position.Y.Offset
			ui:_beginDrag(inp, {
				deadzone = 4,
				immediate = false,
				onMove = function(pos, startMouse)
					if not card.Parent then return end
					local d = pos - startMouse
					local v2 = getVP()
					local cw = card.AbsoluteSize.X > 10 and card.AbsoluteSize.X or card.Size.X.Offset
					local ch = card.AbsoluteSize.Y > 10 and card.AbsoluteSize.Y or card.Size.Y.Offset
					local nx = math.clamp(roundInt(sx + d.X), 6, math.max(6, math.floor(v2.X - cw - 6)))
					local ny = math.clamp(roundInt(sy + d.Y), 6, math.max(6, math.floor(v2.Y - ch - 6)))
					card.Position = UDim2.fromOffset(nx, ny)
				end,
				onEnd = function(_, started)
					if started and card.Parent then
						Settings.MM2_FloatingInfoPos = { X = card.Position.X.Offset, Y = card.Position.Y.Offset }
						Hub:SaveConfig()
					end
				end,
			})
		end))
	end

	mm2.updateStatusPara = function()
		if not mm2.statusPara then return end
		local murdText = mm2.murderer and (mm2.murderer.DisplayName .. " (@" .. mm2.murderer.Name .. ")") or L("Нет", "None")
		local sherText = mm2.sheriff and (mm2.sheriff.DisplayName .. " (@" .. mm2.sheriff.Name .. ")") or L("Нет", "None")
		local gunState = mm2.findDroppedGun() and L("На земле", "Dropped") or (mm2.sheriff and L("В руках", "Held") or L("Нет", "None"))
		local line = string.format("%s: %s\n%s: %s\n%s: %s", L("Убийца", "Murderer"), murdText, L("Шериф", "Sheriff"), sherText, L("Пистолет", "Gun"), gunState)
		if line ~= mm2.lastStatusText then
			mm2.lastStatusText = line
			mm2.statusPara:SetContent(line)
		end
		if Settings.MM2_FloatingInfo then
			mm2.updateFloatingInfo(false)
		end
	end

	mm2.needMainLoop = function()
		if Hub.Unloaded then return false end
		return Settings.MM2_RoleESP
			or Settings.MM2_GunESP
			or Settings.MM2_AutoGrabGun
			or Settings.MM2_AutoKillMurderer
			or Settings.MM2_AutoFire
			or Settings.MM2_TriggerBot
			or Settings.MM2_AimLock
			or Settings.MM2_SilentAim
			or Settings.MM2_MobileShootBtn
			or Settings.MM2_AutoKnifeThrow
			or Settings.MM2_KnifeAura
			or Settings.MM2_FloatingInfo
			or Settings.MM2_AutoFarm
			or Settings.MM2_FastFarm
	end

	mm2.needWsConn = function()
		if Hub.Unloaded then return false end
		return Settings.MM2_GunESP or Settings.MM2_AutoGrabGun or (Settings.MM2_GunNotify and mm2.hooksActive)
	end

	mm2.syncWsConn = function()
		if not mm2.needWsConn() then
			if mm2.wsConn then
				pcall(function() mm2.wsConn:Disconnect() end)
				mm2.wsConn = nil
			end
			return
		end
		if mm2.wsConn then return end
		mm2.wsConn = workspace.DescendantAdded:Connect(function(obj)
			if Hub.Unloaded then return end
			local n = obj.Name
			local low = n:lower()
			if (n == "GunDrop" or n == "DroppedGun" or low:find("gundrop", 1, true)) and not Players:GetPlayerFromCharacter(obj.Parent) then
				if Settings.MM2_GunESP then
					mm2.lastGunEspTick = 0
					task.defer(mm2.updateGunEsp)
				end
				if Settings.MM2_GunNotify and not mm2.notifiedGuns[obj] then
					mm2.notifiedGuns[obj] = true
					notify("MM2", L("Пистолет выпал на карту!", "Gun dropped on the map!"), "ok")
				end
				if Settings.MM2_AutoGrabGun and not mm2.isLocalMurderer() and not mm2.getTool(LP, { "gun", "revolver" }) then
					task.delay(0.1, function()
						if not Hub.Unloaded and Settings.MM2_AutoGrabGun then
							mm2.grabDroppedGun(true)
						end
					end)
				end
			end
		end)
	end

	mm2.hookRoundAndPlayers = function()
		if mm2.hooksActive then return end
		mm2.hooksActive = true
		local rem = ReplicatedStorage:FindFirstChild("Remotes")
		local gp = rem and rem:FindFirstChild("Gameplay")
		if gp then
			local fadeEv = gp:FindFirstChild("Fade")
			if fadeEv and fadeEv:IsA("RemoteEvent") then
				mm2.fadeConn = fadeEv.OnClientEvent:Connect(function(...)
					if Hub.Unloaded then return end
					table.clear(mm2.roleCache)
					mm2.murderer = nil
					mm2.sheriff = nil
					mm2.roundActive = true
					mm2.resetFarmRound()
					mm2.stopFarming()
					local n = select("#", ...)
					for i = 1, n do
						local arg = select(i, ...)
						if type(arg) == "table" then mm2.applyRolePayload(arg) end
					end
					mm2.scanRoles()
					if Settings.MM2_RoleESP then mm2.updateRoleEsp() end
				end)
			end
			local roundStart = gp:FindFirstChild("RoundStart")
			if roundStart and roundStart:IsA("RemoteEvent") then
				mm2.roundStartConn = roundStart.OnClientEvent:Connect(function()
					if Hub.Unloaded then return end
					mm2.roundActive = true
					mm2.resetFarmRound()
					task.delay(0.5, function()
						if Hub.Unloaded then return end
						mm2.scanRoles()
						if Settings.MM2_RoleESP then mm2.updateRoleEsp() end
					end)
				end)
			end
			local roundEnd = gp:FindFirstChild("RoundEndFade")
			if roundEnd and roundEnd:IsA("RemoteEvent") then
				mm2.roundEndConn = roundEnd.OnClientEvent:Connect(function()
					if Hub.Unloaded then return end
					mm2.roundActive = false
					table.clear(mm2.roleCache)
					table.clear(mm2.roles)
					mm2.murderer = nil
					mm2.sheriff = nil
					mm2.resetFarmRound()
					mm2.stopFarming()
					mm2.clearAllRoleEsp()
				end)
			end
			local coinEvent = gp:FindFirstChild("CoinCollected")
			if coinEvent and coinEvent:IsA("RemoteEvent") then
				mm2.coinConn = coinEvent.OnClientEvent:Connect(function(typ, collected, total)
					if Hub.Unloaded then return end
					if (Settings.MM2_AutoFarm or Settings.MM2_FastFarm) and mm2.typeMatches(typ, "Coin") then
						mm2.farm.collected = tonumber(collected) or mm2.farm.collected
						mm2.farm.total = tonumber(total) or mm2.farm.total
						if mm2.farm.total > 0 and mm2.farm.collected >= mm2.farm.total and not mm2.farm.allDone then
							mm2.farm.allDone = true
							mm2.fastFarming = false
							mm2.stopFarming()
							mm2.farmStopNoclip()
						end
					end
				end)
			end
		end

		local function bindPlr(p)
			local function onTool()
				task.delay(0.05, function()
					if Hub.Unloaded then return end
					mm2.scanRoles()
					if Settings.MM2_RoleESP then mm2.updateRoleEsp() end
				end)
			end
			local function bindC(ch)
				local hum = ch:FindFirstChildOfClass("Humanoid")
				if hum then
					table.insert(mm2.roleConns, hum.Died:Connect(function()
						mm2.roleCache[p.Name] = { Role = mm2.roleCache[p.Name] and mm2.roleCache[p.Name].Role or nil, Dead = true }
						if mm2.murderer == p then mm2.murderer = nil end
						if mm2.sheriff == p then mm2.sheriff = nil end
						mm2.destroyRoleEsp(p)
					end))
				end
				table.insert(mm2.roleConns, ch.ChildAdded:Connect(function(c)
					if c:IsA("Tool") then onTool() end
				end))
			end
			table.insert(mm2.roleConns, p.CharacterAdded:Connect(bindC))
			table.insert(mm2.roleConns, p.CharacterRemoving:Connect(function()
				mm2.destroyRoleEsp(p)
			end))
			if p.Character then bindC(p.Character) end
			local bp = p:FindFirstChildOfClass("Backpack")
			if bp then
				table.insert(mm2.roleConns, bp.ChildAdded:Connect(function(c)
					if c:IsA("Tool") then onTool() end
				end))
			end
			table.insert(mm2.roleConns, p.ChildAdded:Connect(function(c)
				if c:IsA("Backpack") then
					table.insert(mm2.roleConns, c.ChildAdded:Connect(function(tool)
						if tool:IsA("Tool") then onTool() end
					end))
				end
			end))
		end

		local plrs = Players:GetPlayers()
		for i = 1, #plrs do bindPlr(plrs[i]) end
		table.insert(mm2.roleConns, Players.PlayerAdded:Connect(bindPlr))
		table.insert(mm2.roleConns, Players.PlayerRemoving:Connect(function(p)
			mm2.destroyRoleEsp(p)
			mm2.roleCache[p.Name] = nil
			if mm2.murderer == p then mm2.murderer = nil end
			if mm2.sheriff == p then mm2.sheriff = nil end
		end))
		table.insert(mm2.roleConns, LP.CharacterAdded:Connect(function()
			if Hub.Unloaded then return end
			mm2.farmStopNoclip()
			mm2.farmStopHold()
			if mm2.farm.tween then
				pcall(function() mm2.farm.tween:Cancel() end)
				mm2.farm.tween = nil
			end
			mm2.farm.active = false
			mm2.farm.laid = false
			mm2.fastFarming = false
			table.clear(mm2.farm.orig)
			if Settings.MM2_AutoFarm or Settings.MM2_FastFarm then
				mm2.resetFarmRound()
			end
		end))
		mm2.syncWsConn()
	end

	mm2.unhookAll = function()
		mm2.hooksActive = false
		for _, field in ipairs({ "wsConn", "fadeConn", "roundStartConn", "roundEndConn", "coinConn" }) do
			if mm2[field] then
				pcall(function() mm2[field]:Disconnect() end)
				mm2[field] = nil
			end
		end
		for i = 1, #mm2.roleConns do
			pcall(function() mm2.roleConns[i]:Disconnect() end)
		end
		table.clear(mm2.roleConns)
	end

	mm2.syncRenderLoop = function()
		local needRender = not Hub.Unloaded and (Settings.MM2_AimLock or Settings.MM2_TriggerBot or Settings.MM2_AutoFire)
		if not needRender then
			if mm2.renderJob then
				mm2.renderJob:Disconnect()
				mm2.renderJob = nil
			end
			return
		end
		if mm2.renderJob then return end
		mm2.renderJob = Scheduler:bind("RenderStepped", "mm2_aim", function()
			if Hub.Unloaded or (not Settings.MM2_AimLock and not Settings.MM2_TriggerBot and not Settings.MM2_AutoFire) then
				mm2.syncRenderLoop()
				return
			end
			local m = mm2.murderer
			if not m or not mm2.isAliveChar(m) then return end
			local tp = mm2.targetPart(m.Character)
			local alive, _, _, my = mm2.isAliveChar(LP)
			local cam = workspace.CurrentCamera
			if not tp or not alive or not my or not cam then return end
			local dist = (my.Position - tp.Position).Magnitude

			if Settings.MM2_AimLock and dist <= (Settings.MM2_AimRange or 500) then
				local fovPass = true
				if Settings.MM2_FOVCircle then
					local sp, on = cam:WorldToViewportPoint(tp.Position)
					local center = mm2.getAimScreenCenter(cam)
					fovPass = on and sp.Z > 0 and (Vector2.new(sp.X, sp.Y) - center).Magnitude <= (Settings.MM2_FOVRadius or 120)
				end
				if fovPass and mm2.canShoot(my.Position, tp.Position, m.Character) then
					local smooth = math.clamp(tonumber(Settings.MM2_AimSmooth) or 8, 1, 30)
					local cf = CFrame.new(cam.CFrame.Position, tp.Position)
					cam.CFrame = cam.CFrame:Lerp(cf, math.clamp(1 / smooth, 0.02, 1))
				end
			end

			local now = os.clock()
			if Settings.MM2_TriggerBot and dist <= (Settings.MM2_TriggerRange or 300) and mm2.isLocalSheriff() then
				local sp, on = cam:WorldToViewportPoint(tp.Position)
				if on and sp.Z > 0 then
					local center = mm2.getAimScreenCenter(cam)
					if (Vector2.new(sp.X, sp.Y) - center).Magnitude <= 34 and mm2.canShoot(my.Position, tp.Position, m.Character) then
						if now - mm2.lastTrigger >= 0.16 then
							mm2.lastTrigger = now
							task.spawn(mm2.fireAt, tp, m, false, true)
						end
					end
				end
			end

			if Settings.MM2_AutoFire and mm2.isLocalSheriff() then
				if now - mm2.lastAimFire >= 0.16 and mm2.canShoot(my.Position, tp.Position, m.Character) then
					mm2.lastAimFire = now
					task.spawn(mm2.fireAt, tp, m, false, true)
				end
			end
		end)
	end

	mm2.syncMainLoop = function()
		if not mm2.needMainLoop() then
			if mm2.mainJob then
				mm2.mainJob:Disconnect()
				mm2.mainJob = nil
			end
			if not mm2.isInMM2() then
				mm2.unhookAll()
			else
				mm2.syncWsConn()
			end
			return
		end
		mm2.hookRoundAndPlayers()
		mm2.syncWsConn()
		if mm2.mainJob then return end
		mm2.mainJob = Scheduler:bind("Heartbeat", "mm2_main", function()
			if Hub.Unloaded or not mm2.needMainLoop() then
				mm2.syncMainLoop()
				return
			end
			local now = os.clock()
			local winVisible = win and not win.Minimized and win.Root and win.Root.Visible
			local statusVisible = Settings.MM2_FloatingInfo or winVisible
			local needRoles = Settings.MM2_RoleESP or Settings.MM2_AutoKillMurderer or Settings.MM2_AutoFire or Settings.MM2_TriggerBot or Settings.MM2_AimLock or Settings.MM2_SilentAim or Settings.MM2_AutoGrabGun or Settings.MM2_MobileShootBtn or Settings.MM2_AutoKnifeThrow or (statusVisible and now - mm2.lastStatusTick >= 1.0)
			if needRoles and now - mm2.lastRoleScan >= 0.35 then
				mm2.lastRoleScan = now
				mm2.scanRoles()
			end
			if Settings.MM2_RoleESP then
				if now - mm2.lastRoleEspTick >= 0.15 then
					mm2.lastRoleEspTick = now
					mm2.updateRoleEsp()
				end
			elseif next(mm2.roleEsps) ~= nil then
				mm2.clearAllRoleEsp()
			end
			if Settings.MM2_GunESP then
				if now - mm2.lastGunEspTick >= 0.25 then
					mm2.lastGunEspTick = now
					mm2.updateGunEsp()
				end
			elseif mm2.gunEsp.hl then
				mm2.clearGunEsp()
			end
			if Settings.MM2_AutoGrabGun and not mm2.grabbing and now - mm2.lastAutoGrab >= 0.5 then
				if not mm2.isLocalMurderer() and not mm2.getTool(LP, { "gun", "revolver" }) and mm2.findDroppedGun() then
					mm2.lastAutoGrab = now
					task.spawn(mm2.grabDroppedGun, true)
				end
			end
			if Settings.MM2_AutoKillMurderer and not mm2.autoKilling and now - mm2.lastAutoKill >= 0.16 and mm2.isLocalSheriff() then
				local m = mm2.murderer
				if m and mm2.isAliveChar(m) then
					local tp = mm2.targetPart(m.Character)
					if tp then
						mm2.lastAutoKill = now
						mm2.autoKilling = true
						task.spawn(function()
							pcall(mm2.fireAt, tp, m, true, true)
							mm2.autoKilling = false
						end)
					end
				end
			end
			if Settings.MM2_AutoKnifeThrow and now - mm2.lastThrow >= 1.5 and mm2.isLocalMurderer() then
				local t, d = mm2.nearestVictim()
				if t and d < 200 and mm2.throwKnifeAt(t) then
					mm2.lastThrow = now
				end
			end
			if Settings.MM2_KnifeAura and now - mm2.lastKnifeSlash >= 0.22 then
				mm2.lastKnifeSlash = now
				mm2.knifeAuraStep()
			end
			if Settings.MM2_MobileShootBtn then
				mm2.updateMobileShootVisual(false)
			end
			if statusVisible and now - mm2.lastStatusTick >= 0.75 then
				mm2.lastStatusTick = now
				if winVisible then
					mm2.updateStatusPara()
					mm2.updateFarmPara()
				elseif Settings.MM2_FloatingInfo then
					mm2.updateFloatingInfo(false)
				end
			end
		end, 20)
	end

	mm2.ensureFarmWorkers = function()
		if not Settings.MM2_AutoFarm and not Settings.MM2_FastFarm then
			mm2.farmGen = mm2.farmGen + 1
			mm2.bagGen = mm2.bagGen + 1
			mm2.farmLoopRunning = false
			mm2.bagLoopRunning = false
			return
		end
		if not mm2.farmLoopRunning then
			mm2.farmLoopRunning = true
			mm2.farmGen = mm2.farmGen + 1
			local myGen = mm2.farmGen
			task.spawn(function()
				while not Hub.Unloaded and mm2.farmGen == myGen and (Settings.MM2_AutoFarm or Settings.MM2_FastFarm) do
					if getInvisClone() then
						mm2.fastFarming = false
						mm2.stopFarming()
						mm2.farmStopNoclip()
						task.wait(0.25)
					elseif Settings.MM2_FastFarm then
						RunService.Heartbeat:Wait()
						if not Settings.MM2_FastFarm or Hub.Unloaded or mm2.farmGen ~= myGen then break end
						pcall(function()
							local alive, ch, hum, hrp = mm2.isAliveChar(LP)
							if alive and LP:GetAttribute("Alive") == false then alive = false end
							if Settings.MM2_FastFarm and not mm2.farm.allDone and alive and mm2.roundActive and ch and hum and hrp then
								local container = mm2.findTargetContainer("Coin")
								local item = mm2.findNearestCoin(container, "Coin")
								if item and Settings.MM2_FastFarm then
									mm2.fastFarming = true
									mm2.farm.seen = true
									local vis = item:FindFirstChild("CoinVisual")
									mm2.farm.coinId = item:GetAttribute("CoinID") or item:GetAttribute("CandyID")
										or (vis and (vis:GetAttribute("CoinID") or vis:GetAttribute("CandyID")))
										or mm2.farm.coinId
									local coinPos = item.Position
									local fpdh = workspace.FallenPartsDestroyHeight or -100
									if coinPos.Y < fpdh + 20 then
										mm2.farm.done[item] = true
									else
										mm2.farmStartNoclip()
										zeroPartVel(hrp)
										hrp.CFrame = CFrame.new(coinPos)
										local fti = type(firetouchinterest) == "function" and firetouchinterest or nil
										if fti then
											pcall(fti, hrp, item, 0)
											pcall(fti, hrp, item, 1)
										end
										local waitStart = os.clock()
										while os.clock() - waitStart < 0.11 do
											if not Settings.MM2_FastFarm or Hub.Unloaded or mm2.farmGen ~= myGen or mm2.farm.allDone or not item.Parent or not mm2.isItemCollectible(item, "Coin") or not hrp.Parent then
												break
											end
											zeroPartVel(hrp)
											hrp.CFrame = CFrame.new(item.Position)
											if fti then
												pcall(fti, hrp, item, 0)
												pcall(fti, hrp, item, 1)
											end
											RunService.Heartbeat:Wait()
										end
										mm2.farm.done[item] = true
										local delaySec = math.max(0, tonumber(Settings.MM2_FastFarmDelay) or 110) / 1000
										if delaySec > 0 then
											local dStart = os.clock()
											while os.clock() - dStart < delaySec do
												if not Settings.MM2_FastFarm or Hub.Unloaded or mm2.farmGen ~= myGen or mm2.farm.allDone then break end
												task.wait(math.min(0.05, delaySec - (os.clock() - dStart)))
											end
										end
									end
								else
									mm2.fastFarming = false
									mm2.farmStopNoclip()
									task.wait(0.2)
								end
							else
								mm2.fastFarming = false
								mm2.farmStopNoclip()
								task.wait(0.25)
							end
						end)
					else
						RunService.Heartbeat:Wait()
						if not Settings.MM2_AutoFarm or Hub.Unloaded or mm2.farmGen ~= myGen then break end
						pcall(function()
							local alive, ch, hum, hrp = mm2.isAliveChar(LP)
							if alive and LP:GetAttribute("Alive") == false then alive = false end
							if Settings.MM2_AutoFarm and not mm2.farm.allDone and alive and mm2.roundActive and ch and hum and hrp then
								local container = mm2.findTargetContainer("Coin")
								local item = mm2.findNearestCoin(container, "Coin")
								if item and Settings.MM2_AutoFarm then
									mm2.farm.seen = true
									local vis = item:FindFirstChild("CoinVisual")
									mm2.farm.coinId = item:GetAttribute("CoinID") or item:GetAttribute("CandyID")
										or (vis and (vis:GetAttribute("CoinID") or vis:GetAttribute("CandyID")))
										or mm2.farm.coinId
									if not mm2.farm.active then mm2.startFarming() end
									if mm2.farm.active and hrp.Parent then
										zeroPartVel(hrp)
										mm2.farmStartNoclip()
										mm2.farmStopHold()
										mm2.farm.holdJob = Scheduler:bind("Heartbeat", "mm2_farm_hold", function()
											if not Settings.MM2_AutoFarm or Hub.Unloaded or not hrp.Parent then
												mm2.farmStopHold()
												return
											end
											zeroPartVel(hrp)
											local g = hrp:FindFirstChild("FarmGravity")
											if g and g:IsA("LinearVelocity") then g.VectorVelocity = Vector3.zero end
											if hum.Parent then hum.PlatformStand = true end
										end)
										local coinPos = item.Position
										local fpdh = workspace.FallenPartsDestroyHeight or -100
										if coinPos.Y < fpdh + 20 then
											mm2.farm.done[item] = true
										else
											local farmSpeed = tonumber(Settings.MM2_FarmSpeed) or 20
											local travelY = coinPos.Y - 4
											mm2.farmTween(hrp, Vector3.new(coinPos.X, travelY, coinPos.Z), farmSpeed)
											mm2.farmContact(hrp, item, "Coin")
											task.wait(0.35)
											if Settings.MM2_AutoFarm and item and item.Parent and mm2.isItemCollectible(item, "Coin") then
												if mm2.farmContact(hrp, item, "Coin") then task.wait(0.3) end
											end
											if Settings.MM2_AutoFarm and item and item.Parent and mm2.isItemCollectible(item, "Coin") then
												local lx = hrp.CFrame.LookVector
												local alt = Vector3.new(coinPos.X + lx.X * 0.4, travelY - 0.5, coinPos.Z + lx.Z * 0.4)
												mm2.farmTween(hrp, alt, farmSpeed)
												mm2.farmContact(hrp, item, "Coin")
												task.wait(0.2)
											end
											mm2.farm.done[item] = true
										end
										task.wait(0.08)
										mm2.farmStopHold()
										if mm2.farm.tween then
											pcall(function() mm2.farm.tween:Cancel() end)
											mm2.farm.tween = nil
										end
										if hrp.Parent then zeroPartVel(hrp) end
									end
								else
									mm2.stopFarming()
									task.wait(0.25)
								end
							else
								mm2.stopFarming()
								task.wait(0.25)
							end
						end)
					end
				end
				if mm2.farmGen == myGen then
					mm2.farmLoopRunning = false
					mm2.fastFarming = false
					mm2.stopFarming()
					mm2.farmStopNoclip()
				end
			end)
		end

		if not mm2.bagLoopRunning then
			mm2.bagLoopRunning = true
			mm2.bagGen = mm2.bagGen + 1
			local myBagGen = mm2.bagGen
			task.spawn(function()
				while not Hub.Unloaded and mm2.bagGen == myBagGen and (Settings.MM2_AutoFarm or Settings.MM2_FastFarm) do
					task.wait(0.5)
					if not mm2.farm.bagBusy and not mm2.farm.bagActionDone and mm2.farm.allDone and mm2.roundActive and LP:GetAttribute("Alive") ~= false then
						mm2.farm.bagBusy = true
						mm2.fastFarming = false
						mm2.stopFarming()
						mm2.farmStopNoclip()
						mm2.scanRoles()
						local murderer = mm2.isLocalMurderer()
						local sheriff = mm2.isLocalSheriff()
						if murderer and Settings.MM2_BagKillAll then
							mm2.farm.bagActionDone = true
							notify("MM2", L("Сумка заполнена! Убиваем всех...", "Bag full! Killing all..."), "ok")
							mm2.killAllAura()
						elseif sheriff and Settings.MM2_BagShoot then
							mm2.farm.bagActionDone = true
							notify("MM2", L("Сумка заполнена! Авто-убийство Убийцы...", "Bag full! Auto-killing Murderer..."), "ok")
							mm2.setBagAutoKill(true)
						elseif not murderer and not sheriff and Settings.MM2_BagFlingKill then
							mm2.farm.bagActionDone = true
							notify("MM2", L("Сумка заполнена! Флинг Шерифа и перехват пистолета...", "Bag full! Flinging Sheriff and grabbing gun..."), "ok")
							for _ = 1, 2 do
								if Hub.Unloaded or mm2.bagGen ~= myBagGen or (not Settings.MM2_AutoFarm and not Settings.MM2_FastFarm) or not mm2.roundActive or LP:GetAttribute("Alive") == false then break end
								if mm2.findDroppedGun() or mm2.getTool(LP, { "gun", "revolver" }) then break end
								mm2.scanRoles()
								local s = mm2.sheriff
								if s and s ~= LP and mm2.isAliveChar(s) and Hub.flingPlayer then
									pcall(Hub.flingPlayer, s, false)
								end
								local waitStart = os.clock()
								while os.clock() - waitStart < 7 and not Hub.Unloaded and mm2.bagGen == myBagGen and (Settings.MM2_AutoFarm or Settings.MM2_FastFarm) and mm2.roundActive and LP:GetAttribute("Alive") ~= false do
									if mm2.findDroppedGun() or mm2.getTool(LP, { "gun", "revolver" }) then break end
									task.wait(0.1)
								end
							end
							for _ = 1, 6 do
								if Hub.Unloaded or mm2.bagGen ~= myBagGen or (not Settings.MM2_AutoFarm and not Settings.MM2_FastFarm) or not mm2.roundActive or LP:GetAttribute("Alive") == false then break end
								if mm2.getTool(LP, { "gun", "revolver" }) then break end
								if mm2.findDroppedGun() then mm2.grabDroppedGun(true) end
								task.wait(0.15)
							end
							if mm2.getTool(LP, { "gun", "revolver" }) then
								mm2.scanRoles()
								mm2.setBagAutoKill(true)
							end
						elseif Settings.MM2_BagReset and not murderer then
							notify("MM2", L("Сумка заполнена! Сброс персонажа...", "Bag full! Resetting character..."), "ok")
							task.wait(0.4)
							local oldChar = LP.Character
							local h = oldChar and oldChar:FindFirstChildOfClass("Humanoid")
							if h then h.Health = 0 end
							local started = os.clock()
							while os.clock() - started < 10 and not Hub.Unloaded and mm2.bagGen == myBagGen do
								task.wait(0.2)
								local c = LP.Character
								local h2 = c and c:FindFirstChildOfClass("Humanoid")
								if c and c ~= oldChar and h2 and h2.Health > 0 then break end
							end
							task.wait(0.8)
							mm2.resetFarmRound()
						end
						mm2.farm.bagBusy = false
					end
				end
				if mm2.bagGen == myBagGen then mm2.bagLoopRunning = false end
			end)
		end
	end

	mm2.setAutoFarm = function(state)
		if state then
			if Settings.MM2_FastFarm then
				Settings.MM2_FastFarm = false
				mm2.fastFarming = false
				if mm2.fastFarmToggle then mm2.fastFarmToggle:SetValue(false, true) end
			end
			mm2.stopFarming()
			Settings.MM2_AutoFarm = true
			mm2.resetFarmRound()
			mm2.farm.startTime = os.time()
		else
			Settings.MM2_AutoFarm = false
			mm2.stopFarming()
			if not Settings.MM2_FastFarm then mm2.setBagAutoKill(false) end
		end
		mm2.syncMainLoop()
		mm2.ensureFarmWorkers()
		mm2.lastFarmText = ""
		mm2.updateFarmPara()
	end

	mm2.setFastFarm = function(state)
		if state then
			if Settings.MM2_AutoFarm then
				Settings.MM2_AutoFarm = false
				mm2.stopFarming()
				if mm2.autoFarmToggle then mm2.autoFarmToggle:SetValue(false, true) end
			end
			mm2.fastFarming = false
			Settings.MM2_FastFarm = true
			mm2.resetFarmRound()
			mm2.farm.startTime = os.time()
		else
			Settings.MM2_FastFarm = false
			mm2.fastFarming = false
			mm2.farmStopNoclip()
			if not Settings.MM2_AutoFarm then mm2.setBagAutoKill(false) end
		end
		mm2.syncMainLoop()
		mm2.ensureFarmWorkers()
		mm2.lastFarmText = ""
		mm2.updateFarmPara()
	end

	mm2.cleanup = function()
		mm2.farmGen = mm2.farmGen + 1
		mm2.bagGen = mm2.bagGen + 1
		mm2.farmLoopRunning = false
		mm2.bagLoopRunning = false
		if mm2.mainJob then mm2.mainJob:Disconnect(); mm2.mainJob = nil end
		if mm2.renderJob then mm2.renderJob:Disconnect(); mm2.renderJob = nil end
		mm2.unhookAll()
		mm2.stopFarming()
		mm2.clearAllRoleEsp()
		mm2.clearGunEsp()
		mm2.destroyFOVCircle()
		mm2.destroyMobileShootBtn()
		mm2.destroyFloatingInfo()
		mm2.stopSpectate()
	end
	CoreScope:addFn(mm2.cleanup)

	-- ==================== MM2 UI Sections ====================
	local StatusSec = Mm2Tab:AddSection(L("Статус раунда", "Round Status"))
	mm2.statusPara = StatusSec:AddParagraph({ Title = L("Роли и пистолет", "Roles & Gun"), Content = "..." })
	mm2.updateStatusPara()
	StatusSec:AddToggle({
		Title = L("Плавающее инфо (Роли / Пистолет)", "Floating Info (Roles / Gun)"),
		Default = Settings.MM2_FloatingInfo == true,
		Callback = function(on)
			Settings.MM2_FloatingInfo = on == true
			mm2.syncFloatingInfo()
			mm2.syncMainLoop()
			Hub:SaveConfig()
		end,
	})

	local EspSec = Mm2Tab:AddSection(L("ESP и подсветка", "ESP & Highlights"))
	EspSec:AddToggle({
		Title = L("ESP ролей (Убийца / Шериф)", "Role ESP (Murderer / Sheriff)"),
		Default = Settings.MM2_RoleESP == true,
		Callback = function(on)
			Settings.MM2_RoleESP = on == true
			if on then
				mm2.scanRoles()
				mm2.updateRoleEsp()
			else
				mm2.clearAllRoleEsp()
			end
			mm2.syncMainLoop()
			Hub:SaveConfig()
		end,
	})
	EspSec:AddToggle({
		Title = L("Подсвечивать мирных", "Show Innocents"),
		Default = Settings.MM2_ShowInnocents == true,
		Callback = function(on)
			Settings.MM2_ShowInnocents = on == true
			if Settings.MM2_RoleESP then mm2.updateRoleEsp() end
			Hub:SaveConfig()
		end,
	})
	EspSec:AddToggle({
		Title = L("ESP на выпавший пистолет", "Dropped Gun ESP"),
		Default = Settings.MM2_GunESP == true,
		Callback = function(on)
			Settings.MM2_GunESP = on == true
			if on then mm2.updateGunEsp() else mm2.clearGunEsp() end
			mm2.syncMainLoop()
			Hub:SaveConfig()
		end,
	})

	local GunSec = Mm2Tab:AddSection(L("Пистолет", "Gun"))
	GunSec:AddButton({
		Title = L("Подобрать пистолет", "Grab Dropped Gun"),
		Callback = function() task.spawn(mm2.grabDroppedGun, false) end,
	})
	GunSec:AddToggle({
		Title = L("Автоподбор пистолета", "Auto-Grab Gun"),
		Default = Settings.MM2_AutoGrabGun == true,
		Callback = function(on)
			Settings.MM2_AutoGrabGun = on == true
			mm2.syncMainLoop()
			Hub:SaveConfig()
		end,
	})
	GunSec:AddToggle({
		Title = L("Уведомление о пистолете", "Gun Drop Notification"),
		Default = Settings.MM2_GunNotify ~= false,
		Callback = function(on)
			Settings.MM2_GunNotify = on == true
			mm2.syncWsConn()
			Hub:SaveConfig()
		end,
	})

	local SheriffSec = Mm2Tab:AddSection(L("Шериф и стрельба", "Sheriff & Shooting"))
	SheriffSec:AddButton({
		Title = L("Выстрелить в убийцу", "Shoot Murderer"),
		Callback = function() task.spawn(mm2.shootMurderer, false, false) end,
	})
	SheriffSec:AddToggle({
		Title = L("Кнопка выстрела на экране", "On-Screen Shoot Button"),
		Default = Settings.MM2_MobileShootBtn == true,
		Callback = function(on)
			Settings.MM2_MobileShootBtn = on == true
			mm2.syncMobileShootBtn()
			mm2.syncMainLoop()
			Hub:SaveConfig()
		end,
	})
	mm2.autoKillToggle = SheriffSec:AddToggle({
		Title = L("Авто-убийство убийцы (сквозь стены)", "Auto-Kill Murderer (Wallbang)"),
		Default = false,
		Callback = function(on)
			Settings.MM2_AutoKillMurderer = on == true
			if not on then mm2.farm.bagAutoKill = false end
			mm2.syncMainLoop()
		end,
	})
	SheriffSec:AddToggle({
		Title = L("Авто-огонь", "Auto-Fire"),
		Default = false,
		Callback = function(on)
			Settings.MM2_AutoFire = on == true
			mm2.syncRenderLoop()
			mm2.syncMainLoop()
		end,
	})
	mm2.silentAimToggle = SheriffSec:AddToggle({
		Title = "Silent Aim",
		Default = Settings.MM2_SilentAim == true,
		Callback = function(on)
			if on and not mm2.setupSilentAim() then
				notify("MM2", L("Silent Aim не поддерживается этим экзекутором", "Silent Aim is not supported by this executor"), "err")
				Settings.MM2_SilentAim = false
				if mm2.silentAimToggle then mm2.silentAimToggle:SetValue(false, true) end
				Hub:SaveConfig()
				return
			end
			Settings.MM2_SilentAim = on == true
			mm2.syncMainLoop()
			Hub:SaveConfig()
		end,
	})
	SheriffSec:AddToggle({
		Title = L("Проверка стен", "Wall Check"),
		Default = Settings.MM2_WallCheck ~= false,
		Callback = function(on)
			Settings.MM2_WallCheck = on == true
			Hub:SaveConfig()
		end,
	})

	local AimSec = Mm2Tab:AddSection(L("Наведение", "Aiming"))
	AimSec:AddToggle({
		Title = "Aim Lock",
		Default = Settings.MM2_AimLock == true,
		Callback = function(on)
			Settings.MM2_AimLock = on == true
			mm2.syncRenderLoop()
			mm2.syncMainLoop()
			Hub:SaveConfig()
		end,
	})
	AimSec:AddDropdown({
		Title = L("Часть тела для наводки", "Aim Bone"),
		Options = { L("Голова", "Head"), L("Торс", "Torso") },
		Default = Settings.MM2_AimBone == "Torso" and L("Торс", "Torso") or L("Голова", "Head"),
		Callback = function(pick)
			Settings.MM2_AimBone = (pick == "Торс" or pick == "Torso") and "Torso" or "Head"
			Hub:SaveConfig()
		end,
	})
	AimSec:AddSlider({
		Title = L("Плавность Aim Lock", "Aim Lock Smoothness"),
		Min = 1, Max = 30, Step = 1,
		Default = Settings.MM2_AimSmooth or 8,
		Callback = function(v)
			Settings.MM2_AimSmooth = v
			Hub:SaveConfig()
		end,
	})
	AimSec:AddSlider({
		Title = L("Дистанция Aim Lock", "Aim Lock Range"),
		Min = 50, Max = 1000, Step = 25,
		Default = Settings.MM2_AimRange or 500,
		Callback = function(v)
			Settings.MM2_AimRange = v
			Hub:SaveConfig()
		end,
	})
	AimSec:AddToggle({
		Title = L("FOV круг", "FOV Circle"),
		Default = Settings.MM2_FOVCircle == true,
		Callback = function(on)
			Settings.MM2_FOVCircle = on == true
			mm2.syncFOVCircle()
			Hub:SaveConfig()
		end,
	})
	AimSec:AddSlider({
		Title = L("Радиус FOV", "FOV Radius"),
		Min = 40, Max = 500, Step = 10,
		Default = Settings.MM2_FOVRadius or 120,
		Callback = function(v)
			Settings.MM2_FOVRadius = v
			if Settings.MM2_FOVCircle then mm2.syncFOVCircle() end
			Hub:SaveConfig()
		end,
	})
	AimSec:AddToggle({
		Title = "Trigger Bot",
		Default = Settings.MM2_TriggerBot == true,
		Callback = function(on)
			Settings.MM2_TriggerBot = on == true
			mm2.syncRenderLoop()
			mm2.syncMainLoop()
			Hub:SaveConfig()
		end,
	})
	AimSec:AddSlider({
		Title = L("Дистанция Trigger Bot", "Trigger Bot Range"),
		Min = 20, Max = 500, Step = 10,
		Default = Settings.MM2_TriggerRange or 300,
		Callback = function(v)
			Settings.MM2_TriggerRange = v
			Hub:SaveConfig()
		end,
	})

	local MurdSec = Mm2Tab:AddSection(L("Убийца: нож", "Murderer: Knife"))
	MurdSec:AddButton({
		Title = L("Бросить нож в ближайшего", "Throw Knife at Nearest"),
		Callback = function()
			if not mm2.isLocalMurderer() then
				notify("MM2", L("У вас нет ножа", "You don't have a knife"), "err")
				return
			end
			local t = mm2.nearestVictim()
			if not t then
				notify("MM2", L("Игрок рядом не найден", "No player nearby"), "err")
				return
			end
			if not mm2.throwKnifeAt(t) then
				notify("MM2", L("Игрок за стеной или нет ножа в руках", "Target behind wall or knife not equipped"), "err")
			end
		end,
	})
	MurdSec:AddToggle({
		Title = L("Авто-бросок ножа", "Auto Throw Knife"),
		Default = false,
		Callback = function(on)
			Settings.MM2_AutoKnifeThrow = on == true
			mm2.syncMainLoop()
		end,
	})
	MurdSec:AddButton({
		Title = L("Убить всех (5 сек)", "Kill All (5s)"),
		Callback = function()
			if not mm2.isLocalMurderer() then
				notify("MM2", L("У вас нет ножа", "You don't have a knife"), "err")
				return
			end
			if not mm2.killAllAura() then
				notify("MM2", L("У вас нет ножа", "You don't have a knife"), "err")
			end
		end,
	})
	MurdSec:AddToggle({
		Title = L("Аура ножа (Убийца)", "Knife Aura (Murderer)"),
		Default = false,
		Callback = function(on)
			Settings.MM2_KnifeAura = on == true
			mm2.syncMainLoop()
		end,
	})
	MurdSec:AddSlider({
		Title = L("Дистанция ауры ножа", "Knife Aura Range"),
		Min = 5, Max = 30, Step = 1,
		Default = Settings.MM2_KnifeRange or 12,
		Callback = function(v)
			Settings.MM2_KnifeRange = v
			Hub:SaveConfig()
		end,
	})

	local FarmSec = Mm2Tab:AddSection(L("Автофарм монет", "Coin Auto-Farm"))
	mm2.autoFarmToggle = FarmSec:AddToggle({
		Title = L("Автофарм (Монеты)", "Auto-Farm (Coins)"),
		Default = false,
		Callback = function(on) mm2.setAutoFarm(on == true) end,
	})
	mm2.fastFarmToggle = FarmSec:AddToggle({
		Title = L("Автофарм (Быстрый ТП)", "Auto-Farm (Fast TP)"),
		Default = false,
		Callback = function(on) mm2.setFastFarm(on == true) end,
	})
	FarmSec:AddInput({
		Title = L("Задержка ТП (мс)", "TP Delay (ms)"),
		Placeholder = L("Число", "Number"),
		ClearOnFocus = false,
		Callback = function(txt)
			local val = tonumber(txt)
			if val and val >= 0 then
				Settings.MM2_FastFarmDelay = val
				Hub:SaveConfig()
			end
		end,
	})
	local farmSpeedSlider = FarmSec:AddSlider({
		Title = L("Скорость автофарма", "Auto-Farm Speed"),
		Min = 10, Max = 60, Step = 1,
		Default = math.clamp(tonumber(Settings.MM2_FarmSpeed) or 20, 10, 60),
		Callback = function(v)
			Settings.MM2_FarmSpeed = v
			Hub:SaveConfig()
		end,
	})
	FarmSec:AddInput({
		Title = L("Ввести скорость автофарма", "Set Auto-Farm Speed"),
		Placeholder = L("Число", "Number"),
		ClearOnFocus = false,
		Callback = function(txt)
			local val = tonumber(txt)
			if val and val > 0 then
				Settings.MM2_FarmSpeed = val
				Hub:SaveConfig()
				if farmSpeedSlider then
					farmSpeedSlider:SetValue(math.clamp(val, 10, 60), true)
				end
			end
		end,
	})
	FarmSec:AddToggle({
		Title = L("Сброс при полной сумке", "Reset on Full Bag"),
		Default = Settings.MM2_BagReset == true,
		Callback = function(on) Settings.MM2_BagReset = on == true; Hub:SaveConfig() end,
	})
	FarmSec:AddToggle({
		Title = L("Выстрел при полной сумке (Шериф)", "Shoot on Full Bag (Sheriff)"),
		Default = Settings.MM2_BagShoot == true,
		Callback = function(on) Settings.MM2_BagShoot = on == true; Hub:SaveConfig() end,
	})
	FarmSec:AddToggle({
		Title = L("Флинг Шерифа + убить Убийцу (Мирный)", "Fling Sheriff + Kill Murderer (Innocent)"),
		Default = Settings.MM2_BagFlingKill == true,
		Callback = function(on) Settings.MM2_BagFlingKill = on == true; Hub:SaveConfig() end,
	})
	FarmSec:AddToggle({
		Title = L("Убить всех при полной сумке (Убийца)", "Kill All on Full Bag (Murderer)"),
		Default = Settings.MM2_BagKillAll == true,
		Callback = function(on) Settings.MM2_BagKillAll = on == true; Hub:SaveConfig() end,
	})
	mm2.farmPara = FarmSec:AddParagraph({ Title = L("Статистика фарма", "Farm Stats"), Content = "..." })
	mm2.updateFarmPara()

	local TpSec = Mm2Tab:AddSection(L("Телепорты", "Teleports"))
	TpSec:AddButton({
		Title = L("Телепорт к пистолету", "Teleport to Gun"),
		Callback = function()
			local gp = mm2.getGunPart(mm2.findDroppedGun())
			local hrp = Hub.getActiveHRP()
			if gp and hrp then
				hrp.CFrame = gp.CFrame + Vector3.new(0, 2, 0)
			else
				notify("MM2", L("Выпавший пистолет не найден", "Dropped gun not found"), "err")
			end
		end,
	})
	TpSec:AddButton({
		Title = L("Телепорт к Убийце", "Teleport to Murderer"),
		Callback = function()
			if not mm2.murderer or not mm2.isAliveChar(mm2.murderer) then mm2.scanRoles() end
			local okM, _, _, mHrp = mm2.isAliveChar(mm2.murderer)
			local hrp = Hub.getActiveHRP()
			if okM and mHrp and hrp then
				hrp.CFrame = mHrp.CFrame * CFrame.new(0, 0, 3)
			else
				notify("MM2", L("Убийца не найден или мёртв", "Murderer not found or dead"), "err")
			end
		end,
	})
	TpSec:AddButton({
		Title = L("Телепорт к Шерифу", "Teleport to Sheriff"),
		Callback = function()
			if not mm2.sheriff or not mm2.isAliveChar(mm2.sheriff) then mm2.scanRoles() end
			local okS, _, _, sHrp = mm2.isAliveChar(mm2.sheriff)
			local hrp = Hub.getActiveHRP()
			if okS and sHrp and hrp then
				hrp.CFrame = sHrp.CFrame * CFrame.new(0, 0, 3)
			else
				notify("MM2", L("Шериф не найден или мёртв", "Sheriff not found or dead"), "err")
			end
		end,
	})
	TpSec:AddButton({
		Title = L("Телепорт на карту", "Teleport to Map"),
		Callback = function()
			if not mm2.teleportMap() then
				notify("MM2", L("Спавн карты не найден", "Map spawn not found"), "err")
			end
		end,
	})
	TpSec:AddButton({
		Title = L("Телепорт в лобби", "Teleport to Lobby"),
		Callback = function()
			if not mm2.teleportLobby() then
				notify("MM2", L("Спавн лобби не найден", "Lobby spawn not found"), "err")
			end
		end,
	})

	local FlingSpecSec = Mm2Tab:AddSection(L("Флинг и слежка", "Fling & Spectate"))
	FlingSpecSec:AddButton({
		Title = L("Fling Убийцу", "Fling Murderer"),
		Callback = function()
			if not mm2.murderer or not mm2.isAliveChar(mm2.murderer) then mm2.scanRoles() end
			if mm2.murderer and mm2.isAliveChar(mm2.murderer) and Hub.flingPlayer then
				task.spawn(Hub.flingPlayer, mm2.murderer, false)
			else
				notify("MM2", L("Убийца не найден или мёртв", "Murderer not found or dead"), "err")
			end
		end,
	})
	FlingSpecSec:AddButton({
		Title = L("Fling Шерифа", "Fling Sheriff"),
		Callback = function()
			if not mm2.sheriff or not mm2.isAliveChar(mm2.sheriff) then mm2.scanRoles() end
			if mm2.sheriff and mm2.isAliveChar(mm2.sheriff) and Hub.flingPlayer then
				task.spawn(Hub.flingPlayer, mm2.sheriff, false)
			else
				notify("MM2", L("Шериф не найден или мёртв", "Sheriff not found or dead"), "err")
			end
		end,
	})
	FlingSpecSec:AddButton({
		Title = L("Наблюдать за Убийцей", "Spectate Murderer"),
		Callback = function() mm2.spectateRole("Murderer") end,
	})
	FlingSpecSec:AddButton({
		Title = L("Наблюдать за Шерифом", "Spectate Sheriff"),
		Callback = function() mm2.spectateRole("Sheriff") end,
	})
	FlingSpecSec:AddButton({
		Title = L("Остановить наблюдение", "Stop Spectate"),
		Callback = function() mm2.stopSpectate() end,
	})

	-- Lazy activation on load: only hook/run if features are enabled or we're in MM2
	if Settings.MM2_SilentAim and not mm2.setupSilentAim() then
		Settings.MM2_SilentAim = false
	end
	if mm2.needMainLoop() then
		task.defer(function()
			if Hub.Unloaded then return end
			mm2.syncMobileShootBtn()
			mm2.syncFOVCircle()
			mm2.syncFloatingInfo()
			mm2.syncRenderLoop()
			mm2.syncMainLoop()
			if Settings.MM2_RoleESP then
				mm2.scanRoles()
				mm2.updateRoleEsp()
			end
		end)
	elseif mm2.isInMM2() then
		task.defer(function()
			if Hub.Unloaded then return end
			mm2.hookRoundAndPlayers()
		end)
	end
end

-- ============================================================================
-- 15.8. Tab: Другое (Misc — Optimized AntiKill Parts)
-- ============================================================================

do
	local MiscTab = win:AddTab({ Title = L("Другое", "Misc"), Icon = "box" })

	-- ==================== Section 1: Защита ====================
	local ProtSec = MiscTab:AddSection(L("Защита", "Protection"))

	-- 1.1. AntiVoid (Анти-Бездна)
	do
		local safeCF = nil
		local lastSaveBack = 0
		local avJob = nil
		local avFeat = nil

		local function stopAntiVoid()
			if avFeat then avFeat.active = false end
			if avJob then avJob:Disconnect(); avJob = nil end
		end
		avFeat = Hub.registerFeature("anti_void", function()
			Settings.AntiVoid = false
			stopAntiVoid()
		end)

		local function startAntiVoid()
			stopAntiVoid()
			local hrp0 = Hub.getActiveHRP()
			local hum0 = Hub.getActiveHum()
			if hrp0 and hum0 and hum0.FloorMaterial ~= Enum.Material.Air then
				safeCF = hrp0.CFrame
			end
			avFeat.active = true
			avJob = Scheduler:bind("Heartbeat", "anti_void", function()
				if Hub.Unloaded or not Settings.AntiVoid then stopAntiVoid(); return end
				if Hub.getInvisClone() then return end
				local hum = Hub.getActiveHum()
				local hrp = Hub.getActiveHRP()
				if not hum or not hrp or hum.Health <= 0 then return end
				local lv = hrp.AssemblyLinearVelocity or hrp.Velocity
				local av = hrp.AssemblyAngularVelocity or hrp.RotVelocity
				local lMag = lv and lv.Magnitude or 0
				local aMag = av and av.Magnitude or 0
				local fpdh = workspace.FallenPartsDestroyHeight
				local minY = ((type(fpdh) == "number" and fpdh == fpdh) and fpdh or -500) + 15
				if hum.FloorMaterial ~= Enum.Material.Air and hrp.Position.Y > minY + 10 and lMag < 90 and aMag < 25 then
					safeCF = hrp.CFrame
				end
				local speedLim = math.max(165, (tonumber(Settings.WalkSpeed) or 16) * 2 + 50)
				local fell = hrp.Position.Y <= minY
				local flung = not Settings.AutoFarm and not (Hub.isFlyOn and Hub.isFlyOn())
					and not Settings.CFrameFly and not ENV.LoopFlingAll
					and (lMag > speedLim or (not Settings.Spin and aMag > 45))
				if (fell or flung) and safeCF and (os.clock() - lastSaveBack) > 0.35 then
					lastSaveBack = os.clock()
					zeroPartVel(hrp)
					hrp.CFrame = safeCF + Vector3.new(0, 2, 0)
				end
			end)
		end

		ProtSec:AddToggle({
			Title = L("Анти-Бездна", "Anti-Void"),
			Default = Settings.AntiVoid == true,
			Callback = function(on)
				Settings.AntiVoid = on == true
				Hub:SaveConfig()
				if on then startAntiVoid() else stopAntiVoid() end
			end,
		})
		if Settings.AntiVoid then startAntiVoid() end
		CoreScope:addFn(stopAntiVoid)
	end

	-- 1.2. AntiFling (Анти-Флинг) — cached player parts + 20Hz Scheduler
	do
		local afJob = nil
		local afConns = {}
		local afParts = {} -- [char] = { BasePart... }
		local afSaved = setmetatable({}, { __mode = "k" })
		local afSuspended = false
		local afFeat = nil

		local function restoreAllAf()
			for part, oldCol in pairs(afSaved) do
				if part and part.Parent then
					pcall(function() part.CanCollide = oldCol end)
				end
			end
			table.clear(afSaved)
		end

		local function restoreCharAf(ch)
			local list = ch and afParts[ch]
			if not list then return end
			for i = 1, #list do
				local part = list[i]
				local oldCol = afSaved[part]
				if oldCol ~= nil then
					if part and part.Parent then
						pcall(function() part.CanCollide = oldCol end)
					end
					afSaved[part] = nil
				end
			end
		end

		local function getCharParts(ch)
			if not ch then return nil end
			local list = afParts[ch]
			if list then return list end
			list = {}
			afParts[ch] = list
			local desc = ch:GetDescendants()
			for i = 1, #desc do
				if desc[i]:IsA("BasePart") then table.insert(list, desc[i]) end
			end
			table.insert(afConns, ch.DescendantAdded:Connect(function(d)
				if d:IsA("BasePart") and afParts[ch] == list then
					table.insert(list, d)
				end
			end))
			table.insert(afConns, ch.DescendantRemoving:Connect(function(d)
				if afParts[ch] == list then
					for i = #list, 1, -1 do
						if list[i] == d then table.remove(list, i); break end
					end
				end
				afSaved[d] = nil
			end))
			return list
		end

		local function clearAfConns()
			for i = 1, #afConns do pcall(function() afConns[i]:Disconnect() end) end
			table.clear(afConns)
			table.clear(afParts)
		end

		local function stopAntiFling()
			if afFeat then afFeat.active = false end
			if afJob then afJob:Disconnect(); afJob = nil end
			afSuspended = false
			clearAfConns()
			restoreAllAf()
		end
		afFeat = Hub.registerFeature("anti_fling", function()
			Settings.AntiFling = false
			stopAntiFling()
		end)

		local function startAntiFling()
			stopAntiFling()
			afFeat.active = true
			local lastSafeCF, trackedRoot = nil, nil
			table.insert(afConns, Players.PlayerRemoving:Connect(function(p)
				if p.Character then
					restoreCharAf(p.Character)
					afParts[p.Character] = nil
				end
			end))
			afJob = Scheduler:bind("Stepped", "anti_fling", function()
				if Hub.Unloaded or not Settings.AntiFling then stopAntiFling(); return end
				if ENV.LoopFlingAll then
					if not afSuspended then
						afSuspended = true
						restoreAllAf()
					end
					return
				end
				afSuspended = false
				local plrs = Players:GetPlayers()
				for i = 1, #plrs do
					local p = plrs[i]
					if p ~= LP and p.Character then
						if Hub.activeFlingTarget == p then
							restoreCharAf(p.Character)
						else
							local list = getCharParts(p.Character)
							if list then
								for j = #list, 1, -1 do
									local part = list[j]
									if not part or not part.Parent then
										afSaved[part] = nil
										table.remove(list, j)
									else
										if afSaved[part] == nil then
											afSaved[part] = part.CanCollide
										end
										if part.CanCollide then
											part.CanCollide = false
										end
									end
								end
							end
						end
					end
				end
				local localRoot = Hub.getActiveHRP()
				if localRoot ~= trackedRoot then
					trackedRoot = localRoot
					lastSafeCF = nil
				end
				if localRoot and not Settings.AutoFarm and not (Hub.isFlyOn and Hub.isFlyOn()) and not Settings.CFrameFly then
					local lv = localRoot.AssemblyLinearVelocity or localRoot.Velocity
					local av = localRoot.AssemblyAngularVelocity or localRoot.RotVelocity
					if lv and av then
						local horiz = math.sqrt(lv.X * lv.X + lv.Z * lv.Z)
						local spdLim = math.max(100, (tonumber(Settings.WalkSpeed) or 16) * 1.5)
						local upLim = math.max(120, (tonumber(Settings.JumpPower) or 50) * 1.5 + 50)
						local angMag = Settings.Spin and 0 or av.Magnitude
						if horiz > spdLim or lv.Y > upLim or angMag > 60 then
							zeroPartVel(localRoot)
							if lastSafeCF then localRoot.CFrame = lastSafeCF end
						else
							lastSafeCF = localRoot.CFrame
						end
					end
				end
			end, 20)
		end

		ProtSec:AddToggle({
			Title = L("Анти-Флинг", "Anti-Fling"),
			Default = Settings.AntiFling == true,
			Callback = function(on)
				Settings.AntiFling = on == true
				Hub:SaveConfig()
				if on then startAntiFling() else stopAntiFling() end
			end,
		})
		if Settings.AntiFling then startAntiFling() end
		CoreScope:addFn(stopAntiFling)
	end

	-- 1.3. AntiFloodVoidV2 (Анти-Потоп и Бездна v2)
	do
		local fvJob, fvPlatform = nil, nil
		local fvFeat = nil

		local function stopFloodVoidV2()
			if fvFeat then fvFeat.active = false end
			if fvJob then fvJob:Disconnect(); fvJob = nil end
			if fvPlatform then
				pcall(function() fvPlatform:Destroy() end)
				fvPlatform = nil
			end
		end
		fvFeat = Hub.registerFeature("anti_flood_void_v2", function()
			Settings.AntiFloodVoidV2 = false
			stopFloodVoidV2()
		end)

		local function startFloodVoidV2()
			stopFloodVoidV2()
			local plat = Instance.new("Part")
			plat.Name = "MOPSI12_AntiFloodVoidV2"
			plat.Size = Vector3.new(2048, 4, 2048)
			plat.Transparency = 1
			plat.Anchored = true
			plat.CanCollide = true
			plat.CanTouch = false
			plat.CanQuery = false
			plat.Parent = workspace
			fvPlatform = plat
			fvFeat.active = true
			fvJob = Scheduler:bind("RenderStepped", "anti_flood_void_v2", function()
				if Hub.Unloaded or not Settings.AntiFloodVoidV2 or not plat.Parent then
					stopFloodVoidV2()
					return
				end
				local root = Hub.getActiveHRP()
				if not root then return end
				local structure = workspace:FindFirstChild("Structure")
				local flood = structure and structure:FindFirstChild("FloodLevel")
				local water = workspace:FindFirstChild("WaterLevel")
				local surfaceY = (water and water:IsA("BasePart")) and (water.Position.Y - 2.5) or 0
				if flood and flood:IsA("BasePart") then
					surfaceY = math.max(surfaceY, flood.Position.Y - 2.5)
				end
				plat.Position = Vector3.new(root.Position.X, surfaceY, root.Position.Z)
			end)
		end

		ProtSec:AddToggle({
			Title = L("Анти-Потоп и Бездна v2", "Anti-Flood & Void v2"),
			Default = Settings.AntiFloodVoidV2 == true,
			Callback = function(on)
				Settings.AntiFloodVoidV2 = on == true
				Hub:SaveConfig()
				if on then startFloodVoidV2() else stopFloodVoidV2() end
			end,
		})
		if Settings.AntiFloodVoidV2 then startFloodVoidV2() end
		CoreScope:addFn(stopFloodVoidV2)
	end

	-- 1.4. AntiKill Parts — ULTRA-OPTIMIZED (O(15) local character parts, 0 Workspace scan!)
	-- In Roblox physics, a TouchTransmitter fires only when BOTH parts have CanTouch = true.
	-- Disabling CanTouch on the ~15 parts of the local character (and invis clone) blocks 100%
	-- of client-side kill-part touch events instantaneously with zero lag, zero Workspace:GetDescendants(),
	-- zero DescendantAdded on Workspace, and zero Stepped loops.
	do
		local akSaved = setmetatable({}, { __mode = "k" })
		local akGuarded = setmetatable({}, { __mode = "k" })
		local akConns = {}
		local akFeat = nil

		local function disablePartTouch(part)
			if not part or not part:IsA("BasePart") then return end
			if akSaved[part] == nil then
				akSaved[part] = part.CanTouch
			end
			if part.CanTouch then
				pcall(function() part.CanTouch = false end)
			end
			if not akGuarded[part] then
				akGuarded[part] = true
				table.insert(akConns, part:GetPropertyChangedSignal("CanTouch"):Connect(function()
					if Settings.AntiKill and not Hub.Unloaded and part.Parent and part.CanTouch then
						pcall(function() part.CanTouch = false end)
					end
				end))
			end
		end

		local function applyToChar(char)
			if not char or not Settings.AntiKill or Hub.Unloaded then return end
			local desc = char:GetDescendants()
			for i = 1, #desc do
				if desc[i]:IsA("BasePart") then
					disablePartTouch(desc[i])
				end
			end
			table.insert(akConns, char.DescendantAdded:Connect(function(d)
				if Settings.AntiKill and not Hub.Unloaded and d:IsA("BasePart") then
					disablePartTouch(d)
				end
			end))
		end

		local function clearAkConns()
			for i = 1, #akConns do pcall(function() akConns[i]:Disconnect() end) end
			table.clear(akConns)
			table.clear(akGuarded)
		end

		local function restoreAllAk()
			for part, oldTouch in pairs(akSaved) do
				if part and part.Parent then
					pcall(function() part.CanTouch = oldTouch end)
				end
			end
			table.clear(akSaved)
		end

		local function stopAntiKill()
			if akFeat then akFeat.active = false end
			clearAkConns()
			restoreAllAk()
		end
		akFeat = Hub.registerFeature("anti_kill", function()
			Settings.AntiKill = false
			stopAntiKill()
		end)

		local function startAntiKill()
			stopAntiKill()
			akFeat.active = true
			if LP.Character then applyToChar(LP.Character) end
			local ghost = Hub.getInvisClone()
			if ghost then applyToChar(ghost) end
			table.insert(akConns, LP.CharacterAdded:Connect(function(newChar)
				if Settings.AntiKill and not Hub.Unloaded then
					applyToChar(newChar)
				end
			end))
		end
		Hub.applyAntiKillToChar = applyToChar

		ProtSec:AddToggle({
			Title = "AntiKill Parts",
			Default = Settings.AntiKill == true,
			Callback = function(on)
				Settings.AntiKill = on == true
				Hub:SaveConfig()
				if on then startAntiKill() else stopAntiKill() end
			end,
		})
		if Settings.AntiKill then startAntiKill() end
		CoreScope:addFn(stopAntiKill)
	end

	-- 1.5. No Fall Damage (Scheduler Heartbeat + RenderStepped pair, 0 hanging tasks)
	do
		local nfHB, nfRS = nil, nil
		local nfSavedVel = nil
		local nfRoot = nil
		local nfFeat = nil

		local function stopNoFall()
			if nfFeat then nfFeat.active = false end
			if nfHB then nfHB:Disconnect(); nfHB = nil end
			if nfRS then nfRS:Disconnect(); nfRS = nil end
			if nfSavedVel and nfRoot and nfRoot.Parent then
				pcall(function() nfRoot.AssemblyLinearVelocity = nfSavedVel end)
			end
			nfSavedVel = nil
			nfRoot = nil
		end
		nfFeat = Hub.registerFeature("no_fall_damage", function()
			Settings.NoFallDamage = false
			stopNoFall()
		end)

		local function startNoFall()
			stopNoFall()
			nfFeat.active = true
			nfHB = Scheduler:bind("Heartbeat", "no_fall_hb", function()
				if Hub.Unloaded or not Settings.NoFallDamage then stopNoFall(); return end
				local root = Hub.getActiveHRP()
				if not root then return end
				nfRoot = root
				nfSavedVel = root.AssemblyLinearVelocity or root.Velocity
				pcall(function() root.AssemblyLinearVelocity = Vector3.zero end)
			end)
			nfRS = Scheduler:bind("RenderStepped", "no_fall_rs", function()
				if Hub.Unloaded or not Settings.NoFallDamage then stopNoFall(); return end
				if nfSavedVel and nfRoot and nfRoot.Parent then
					pcall(function() nfRoot.AssemblyLinearVelocity = nfSavedVel end)
				end
				nfSavedVel = nil
			end)
		end

		ProtSec:AddToggle({
			Title = "No Fall Damage",
			Default = Settings.NoFallDamage == true,
			Callback = function(on)
				Settings.NoFallDamage = on == true
				Hub:SaveConfig()
				if on then startNoFall() else stopNoFall() end
			end,
		})
		if Settings.NoFallDamage then startNoFall() end
		CoreScope:addFn(stopNoFall)
	end

	-- ==================== Section 2: Персонаж ====================
	local CharSec = MiscTab:AddSection(L("Персонаж", "Character"))

	CharSec:AddButton({
		Title = "Reset",
		Callback = function()
			local char = LP.Character
			if not char then return end
			local hum = char:FindFirstChildOfClass("Humanoid")
			local head = char:FindFirstChild("Head")
			if hum then
				hum.Health = 0
			elseif head then
				head.Parent = nil
			end
		end,
	})

	-- Refresh (respawn at death position)
	do
		local deathPos = nil
		local diedConn = nil
		local function bindDeath(char)
			if diedConn then diedConn:Disconnect(); diedConn = nil end
			if not char then return end
			local hum = char:FindFirstChildOfClass("Humanoid")
			if hum then
				diedConn = hum.Died:Connect(function()
					local hrp = char:FindFirstChild("HumanoidRootPart")
					if hrp then deathPos = hrp.CFrame end
				end)
			end
		end
		if LP.Character then bindDeath(LP.Character) end
		table.insert(Hub._charListeners, function(char, _, hrp)
			if Hub.Unloaded then return end
			bindDeath(char)
			if Settings.Refresh and deathPos and hrp then
				task.defer(function()
					if not Hub.Unloaded and hrp and hrp.Parent and Settings.Refresh and deathPos then
						hrp.CFrame = deathPos
					end
				end)
			end
		end)
		CoreScope:addFn(function()
			if diedConn then diedConn:Disconnect(); diedConn = nil end
		end)

		CharSec:AddToggle({
			Title = "Refresh",
			Default = Settings.Refresh == true,
			Callback = function(on)
				Settings.Refresh = on == true
				if on then
					local hrp = Hub.getActiveHRP()
					if hrp then deathPos = hrp.CFrame end
					notify("Refresh", L("После смерти вы возродитесь на месте гибели.", "After resetting you will respawn where you died."), "ok")
				end
				Hub:SaveConfig()
			end,
		})
	end

	-- Spin (Вращение)
	do
		local spinJob = nil
		local spinFeat = nil
		local function stopSpin()
			if spinFeat then spinFeat.active = false end
			if spinJob then spinJob:Disconnect(); spinJob = nil end
		end
		spinFeat = Hub.registerFeature("spin", function()
			Settings.Spin = false
			stopSpin()
		end)

		local function startSpin()
			stopSpin()
			spinFeat.active = true
			spinJob = Scheduler:bind("Heartbeat", "spin", function()
				if Hub.Unloaded or not Settings.Spin then stopSpin(); return end
				local hrp = Hub.getActiveHRP()
				if hrp then
					hrp.CFrame = hrp.CFrame * CFrame.Angles(0, math.rad(tonumber(Settings.SpinSpeed) or 10), 0)
				end
			end)
		end

		CharSec:AddToggle({
			Title = L("Вращение", "Spin"),
			Default = Settings.Spin == true,
			Callback = function(on)
				Settings.Spin = on == true
				Hub:SaveConfig()
				if on then startSpin() else stopSpin() end
			end,
		})
		if Settings.Spin then startSpin() end
		CoreScope:addFn(stopSpin)

		local spinSlider = CharSec:AddSlider({
			Title = L("Скорость вращения", "Spin Speed"),
			Min = 0, Max = 100, Step = 1,
			Default = math.clamp(tonumber(Settings.SpinSpeed) or 10, 0, 100),
			Callback = function(v)
				Settings.SpinSpeed = v
				Hub:SaveConfig()
			end,
		})
		CharSec:AddInput({
			Title = L("Ввести скорость вращения", "Enter Spin Speed"),
			Placeholder = L("Число", "Number"),
			Numeric = true, ClearOnSubmit = true,
			Callback = function(raw)
				local n = tonumber(raw)
				if n then
					Settings.SpinSpeed = n
					spinSlider:SetValue(math.clamp(n, 0, 100), true)
					Hub:SaveConfig()
				end
			end,
		})
	end

	-- Invisible (Невидимка)
	do
		local invisOn = false
		local invisGen = 0
		local invisModel = nil
		local invisConns = {}
		local invisRenderJob, invisHbJob = nil, nil
		local invisSavedCF, invisHighCF, invisSavedAnchored = nil, nil, false
		local bodyHl, bodyBb, bodyLbl = nil, nil, nil
		local invisFeat = nil

		local function clearBodyVisual()
			if bodyHl then pcall(function() bodyHl:Destroy() end); bodyHl = nil end
			if bodyBb then pcall(function() bodyBb:Destroy() end); bodyBb = nil end
			bodyLbl = nil
		end

		local function syncBodyVisual(realChar, ghostChar)
			if not invisOn or not Settings.InvisShowBody or not realChar or not realChar.Parent then
				clearBodyVisual()
				return
			end
			local realHrp = realChar:FindFirstChild("HumanoidRootPart")
			local realHead = realChar:FindFirstChild("Head") or realHrp
			if not realHrp or not realHead then clearBodyVisual(); return end
			if not bodyHl or bodyHl.Parent ~= realChar then
				clearBodyVisual()
				bodyHl = Instance.new("Highlight")
				bodyHl.Name = "MOPSI12_InvisBodyHL"
				bodyHl.Adornee = realChar
				bodyHl.FillColor = Color3.fromRGB(0, 220, 255)
				bodyHl.OutlineColor = Color3.fromRGB(255, 255, 255)
				bodyHl.FillTransparency = 0.35
				bodyHl.OutlineTransparency = 0
				bodyHl.DepthMode = Enum.HighlightDepthMode.AlwaysOnTop
				bodyHl.Parent = realChar

				bodyBb = Instance.new("BillboardGui")
				bodyBb.Name = "MOPSI12_InvisBodyBB"
				bodyBb.AlwaysOnTop = true
				bodyBb.Size = UDim2.fromOffset(170, 26)
				bodyBb.StudsOffsetWorldSpace = Vector3.new(0, 3, 0)
				bodyBb.Adornee = realHead
				bodyBb.Parent = realHead

				bodyLbl = Instance.new("TextLabel")
				bodyLbl.Size = UDim2.fromScale(1, 1)
				bodyLbl.BackgroundTransparency = 1
				bodyLbl.Font = ui.Font
				bodyLbl.TextSize = 12
				bodyLbl.TextColor3 = Color3.fromRGB(115, 240, 255)
				bodyLbl.TextStrokeColor3 = Color3.new(0, 0, 0)
				bodyLbl.TextStrokeTransparency = 0.15
				bodyLbl.Parent = bodyBb
			end
			if bodyLbl and bodyLbl.Parent then
				local ghostHrp = ghostChar and ghostChar:FindFirstChild("HumanoidRootPart")
				local dist = ghostHrp and math.floor((ghostHrp.Position - realHrp.Position).Magnitude + 0.5) or 0
				bodyLbl.Text = string.format("%s • %d%s", L("Физ. тело", "Real Body"), dist, L(" м", " m"))
			end
		end

		local function unbindInvisCam()
			pcall(function() RunService:UnbindFromRenderStep("MOPSI12_InvisCam") end)
		end

		local function freezeCam()
			local cam = workspace.CurrentCamera
			if not cam then return nil, nil end
			local cf = cam.CFrame
			local ct = cam.CameraType
			cam.CameraType = Enum.CameraType.Scriptable
			cam.CFrame = cf
			unbindInvisCam()
			RunService:BindToRenderStep("MOPSI12_InvisCam", Enum.RenderPriority.Camera.Value + 5, function()
				local c = workspace.CurrentCamera
				if c then
					c.CameraType = Enum.CameraType.Scriptable
					c.CFrame = cf
				end
			end)
			return cf, ct
		end

		local function bindGhostAnims(origChar, ghostHum)
			local animate = origChar and origChar:FindFirstChild("Animate")
			local animator = ghostHum:FindFirstChildOfClass("Animator") or Instance.new("Animator", ghostHum)
			local function loadTrack(folderName, looped)
				local folder = animate and animate:FindFirstChild(folderName)
				local animObj = folder and folder:FindFirstChildOfClass("Animation")
				if not animObj then return nil end
				local ok, tr = pcall(function()
					local a = Instance.new("Animation")
					a.AnimationId = animObj.AnimationId
					local t = animator:LoadAnimation(a)
					a:Destroy()
					t.Looped = looped
					return t
				end)
				return ok and tr or nil
			end
			local idleT = loadTrack("idle", true)
			local runT = loadTrack("run", true) or loadTrack("walk", true)
			local jumpT = loadTrack("jump", false)
			local fallT = loadTrack("fall", true)
			if idleT then pcall(function() idleT:Play(0.1) end) end
			table.insert(invisConns, ghostHum.Running:Connect(function(spd)
				if spd > 0.5 then
					if idleT and idleT.IsPlaying then pcall(function() idleT:Stop(0.1) end) end
					if runT then
						if not runT.IsPlaying then pcall(function() runT:Play(0.1) end) end
						pcall(function() runT:AdjustSpeed(math.clamp(spd / 16, 0.4, 3)) end)
					end
				else
					if runT and runT.IsPlaying then pcall(function() runT:Stop(0.1) end) end
					if idleT and not idleT.IsPlaying then pcall(function() idleT:Play(0.1) end) end
				end
			end))
			table.insert(invisConns, ghostHum.StateChanged:Connect(function(_, newState)
				if newState == Enum.HumanoidStateType.Jumping then
					if jumpT then pcall(function() jumpT:Play(0.05) end) end
				elseif newState == Enum.HumanoidStateType.Freefall then
					if fallT and not fallT.IsPlaying then pcall(function() fallT:Play(0.1) end) end
				elseif fallT and fallT.IsPlaying then
					pcall(function() fallT:Stop(0.1) end)
				end
			end))
		end

		local function stopInvis(keepState)
			local wasOn = invisOn
			invisOn = false
			if invisFeat then invisFeat.active = false end
			clearBodyVisual()
			Hub._invisModel = nil
			invisGen = invisGen + 1
			unbindInvisCam()
			if invisRenderJob then invisRenderJob:Disconnect(); invisRenderJob = nil end
			if invisHbJob then invisHbJob:Disconnect(); invisHbJob = nil end
			for i = 1, #invisConns do pcall(function() invisConns[i]:Disconnect() end) end
			table.clear(invisConns)

			local retCF = invisSavedCF
			local gHrp = invisModel and invisModel:FindFirstChild("HumanoidRootPart")
			if gHrp and gHrp.Parent then retCF = gHrp.CFrame end
			local cam = workspace.CurrentCamera
			local camCF = cam and cam.CFrame
			if invisModel then pcall(function() invisModel:Destroy() end); invisModel = nil end
			local stray = workspace:FindFirstChild("MOPSI12_InvisGhost")
			if stray then pcall(function() stray:Destroy() end) end

			local char = LP.Character
			local hrp = char and char:FindFirstChild("HumanoidRootPart")
			local hum = char and char:FindFirstChildOfClass("Humanoid")
			if hrp and hrp.Parent then
				hrp.Anchored = invisSavedAnchored
				zeroPartVel(hrp)
				if wasOn and retCF then hrp.CFrame = retCF end
			end
			if cam then
				cam.CameraType = Enum.CameraType.Custom
				if hum and hum.Parent then cam.CameraSubject = hum end
				if camCF then cam.CFrame = camCF end
			end
			invisSavedCF, invisHighCF, invisSavedAnchored = nil, nil, false
			if wasOn and not keepState and not Hub.Unloaded and Hub.isFlyOn and Hub.isFlyOn() and Hub.refreshFly then
				Hub.refreshFly()
			end
		end
		invisFeat = Hub.registerFeature("invisible", function() stopInvis(false) end)

		local function startInvis()
			local char = LP.Character
			local hrp = char and char:FindFirstChild("HumanoidRootPart")
			local hum = char and char:FindFirstChildOfClass("Humanoid")
			if not char or not hrp or not hum or hum.Health <= 0 then return false end
			if Hub.isFlyOn and Hub.isFlyOn() and Hub.stopFly then pcall(Hub.stopFly) end
			stopInvis(true)
			invisOn = true
			invisFeat.active = true
			invisGen = invisGen + 1
			local myGen = invisGen
			invisSavedCF = hrp.CFrame
			invisSavedAnchored = hrp.Anchored
			invisHighCF = invisSavedCF + Vector3.new(0, 5000, 0)

			local oldArch = char.Archivable
			char.Archivable = true
			local okClone, clone = pcall(function() return char:Clone() end)
			char.Archivable = oldArch
			if not okClone or not clone then
				stopInvis(true)
				notify(L("Ошибка", "Error"), L("Не удалось создать клон персонажа", "Failed to clone character"), "err")
				return false
			end
			local desc = clone:GetDescendants()
			for i = 1, #desc do
				local v = desc[i]
				if v:IsA("Script") or v:IsA("LocalScript") or v:IsA("ForceField") or v:IsA("Highlight")
					or v:IsA("BillboardGui") or v:IsA("BodyMover") or v:IsA("LinearVelocity")
					or v:IsA("AngularVelocity") or v:IsA("AlignPosition") or v:IsA("AlignOrientation")
					or v:IsA("VectorForce") then
					v:Destroy()
				elseif v:IsA("BasePart") then
					v.Anchored = false
					v.Transparency = v.Name == "HumanoidRootPart" and 1 or math.max(v.Transparency, 0.5)
				elseif v:IsA("Decal") or v:IsA("Texture") then
					v.Transparency = math.max(v.Transparency, 0.5)
				end
			end
			local gHum = clone:FindFirstChildOfClass("Humanoid")
			local gHrp = clone:FindFirstChild("HumanoidRootPart")
			if not gHum or not gHrp then
				clone:Destroy()
				stopInvis(true)
				notify(L("Ошибка", "Error"), L("Ошибка клона персонажа", "Character clone invalid"), "err")
				return false
			end
			pcall(function()
				gHum.PlatformStand = false
				gHum.Sit = false
				gHum.AutoRotate = true
				gHum.DisplayDistanceType = Enum.HumanoidDisplayDistanceType.None
			end)
			clone.Name = "MOPSI12_InvisGhost"
			clone.Parent = workspace
			gHrp.CFrame = invisSavedCF
			invisModel = clone
			Hub._invisModel = clone
			if Settings.AntiKill and Hub.applyAntiKillToChar then
				Hub.applyAntiKillToChar(clone)
			end
			bindGhostAnims(char, gHum)
			local savedCamCF, savedCamType = freezeCam()
			local cam = workspace.CurrentCamera
			if cam then cam.CameraSubject = gHum end
			hrp.CFrame = invisHighCF
			zeroPartVel(hrp)

			task.delay(0.08, function()
				if not invisOn or invisGen ~= myGen or Hub.Unloaded or not char.Parent or not hrp.Parent then
					unbindInvisCam()
					if invisGen == myGen then stopInvis(true) end
					return
				end
				hrp.CFrame = invisHighCF
				hrp.Anchored = true
				hum.PlatformStand = false
				hum.Sit = false
				zeroPartVel(hrp)
				unbindInvisCam()
				local c3 = workspace.CurrentCamera
				if c3 then
					c3.CameraType = savedCamType or Enum.CameraType.Custom
					c3.CameraSubject = gHum
					if savedCamCF then c3.CFrame = savedCamCF end
				end
				invisRenderJob = Scheduler:bind("RenderStepped", "invis_render", function()
					if not invisOn or invisGen ~= myGen or Hub.Unloaded then return end
					if not invisModel or not invisModel.Parent or not gHum or gHum.Health <= 0 then
						stopInvis(true)
						return
					end
					if hum.PlatformStand then hum.PlatformStand = false end
					gHum.WalkSpeed = tonumber(Settings.WalkSpeed) or hum.WalkSpeed or 16
					gHum.JumpPower = tonumber(Settings.JumpPower) or hum.JumpPower or 50
					gHum:Move(hum.MoveDirection, false)
					if hum.Jump and not (Hub.isFlyOn and Hub.isFlyOn()) and not Settings.CFrameFly then
						gHum.Jump = true
					end
					local c4 = workspace.CurrentCamera
					if c4 and c4.CameraType ~= Enum.CameraType.Scriptable and c4.CameraSubject ~= gHum then
						c4.CameraSubject = gHum
					end
					if Settings.InvisShowBody then
						syncBodyVisual(char, invisModel)
					elseif bodyHl then
						clearBodyVisual()
					end
				end)
				table.insert(invisConns, UserInputService.JumpRequest:Connect(function()
					if not invisOn or invisGen ~= myGen or Hub.Unloaded or (Hub.isFlyOn and Hub.isFlyOn()) or Settings.CFrameFly then return end
					if gHum and gHum.Parent and (Settings.InfJump or gHum.FloorMaterial ~= Enum.Material.Air) then
						gHum:ChangeState(Enum.HumanoidStateType.Jumping)
					end
				end))
				invisHbJob = Scheduler:bind("Heartbeat", "invis_hb", function()
					if not invisOn or invisGen ~= myGen or Hub.Unloaded then return end
					if hrp and hrp.Parent and invisHighCF then
						hrp.Anchored = true
						hrp.CFrame = invisHighCF
						zeroPartVel(hrp)
					end
					if Settings.Noclip and invisModel then
						local chs = invisModel:GetChildren()
						for i = 1, #chs do
							if chs[i]:IsA("BasePart") and chs[i].CanCollide then
								chs[i].CanCollide = false
							end
						end
					end
				end)
				table.insert(invisConns, hum.Died:Connect(function()
					if invisGen == myGen then stopInvis(true) end
				end))
				table.insert(invisConns, LP.CharacterAdded:Connect(function()
					if invisGen == myGen then stopInvis(true) end
				end))
			end)
			return true
		end

		CharSec:AddToggle({
			Title = L("Невидимка", "Invisible"),
			Default = false,
			Callback = function(on)
				if on then
					if not startInvis() then
						notify(L("Ошибка", "Error"), L("Персонаж не найден", "Character not found"), "err")
					end
				else
					stopInvis(false)
				end
			end,
		})
		CharSec:AddToggle({
			Title = L("Показать физ. тело (Невидимка)", "Show Real Body (Invisible)"),
			Default = Settings.InvisShowBody == true,
			Callback = function(on)
				Settings.InvisShowBody = on == true
				if on then syncBodyVisual(LP.Character, invisModel) else clearBodyVisual() end
				Hub:SaveConfig()
			end,
		})
		CoreScope:addFn(function() stopInvis(false) end)
	end

	-- ==================== Section 3: Предметы ====================
	do
		local ItemSec = MiscTab:AddSection(L("Предметы", "Items"))
		local itemsMap = {}
		local itemQuery = ""

		local function giveItem(obj)
			if not obj then return end
			local bp = LP:FindFirstChild("Backpack") or LP:FindFirstChildOfClass("Backpack")
			if bp then
				pcall(function() obj:Clone().Parent = bp end)
			end
		end

		local function scanItems(filter)
			table.clear(itemsMap)
			local names = {}
			local fl = type(filter) == "string" and filter:lower() or ""
			local sources = { ReplicatedStorage, workspace }
			pcall(function() table.insert(sources, game:GetService("ServerStorage")) end)
			pcall(function() table.insert(sources, game:GetService("StarterPack")) end)
			local sg = LP:FindFirstChild("StarterGear")
			if sg then table.insert(sources, sg) end
			for i = 1, #sources do
				local src = sources[i]
				if src then
					pcall(function()
						local desc = src:GetDescendants()
						for j = 1, #desc do
							local v = desc[j]
							if (v:IsA("Tool") or v:IsA("HopperBin")) and not itemsMap[v.Name] then
								if fl == "" or v.Name:lower():find(fl, 1, true) then
									itemsMap[v.Name] = v
									table.insert(names, v.Name)
								end
							end
						end
					end)
				end
			end
			table.sort(names)
			return names
		end

		local itemDD = ItemSec:AddDropdown({
			Title = L("Список предметов", "Items List"),
			Options = {},
			Searchable = true,
			Callback = function(name)
				if name and itemsMap[name] then
					giveItem(itemsMap[name])
				end
			end,
		})
		ItemSec:AddInput({
			Title = L("Поиск предмета", "Search Item"),
			Placeholder = L("Название предмета", "Item name"),
			ClearOnFocus = false,
			Callback = function(q)
				itemQuery = tostring(q or "")
				itemDD:SetOptions(scanItems(itemQuery))
			end,
		})
		ItemSec:AddButton({
			Title = L("Обновить список предметов", "Refresh Items List"),
			Callback = function()
				local list = scanItems(itemQuery)
				itemDD:SetOptions(list)
				notify(L("Предметы", "Items"), L("Найдено: ", "Found: ") .. tostring(#list), "ok")
			end,
		})
		ItemSec:AddButton({
			Title = L("Выдать всё (ReplicatedStorage)", "Give All (ReplicatedStorage)"),
			Callback = function()
				local desc = ReplicatedStorage:GetDescendants()
				for i = 1, #desc do
					local v = desc[i]
					if v:IsA("Tool") or v:IsA("HopperBin") then
						giveItem(v)
					end
				end
			end,
		})
	end

	-- ==================== Section 4: Чат ====================
	do
		local ChatSec = MiscTab:AddSection(L("Чат", "Chat"))
		local spamGen = 0

		local function sendChat(msg)
			local tcs = nil
			pcall(function() tcs = game:GetService("TextChatService") end)
			if tcs and Enum.ChatVersion and tcs.ChatVersion == Enum.ChatVersion.TextChatService then
				local ch = tcs:FindFirstChild("RBXGeneral", true)
				if ch and ch:IsA("TextChannel") then
					pcall(function() ch:SendAsync(msg) end)
					return
				end
			end
			local dcs = ReplicatedStorage:FindFirstChild("DefaultChatSystemChatEvents")
			local smr = dcs and dcs:FindFirstChild("SayMessageRequest")
			if smr then pcall(function() smr:FireServer(msg, "All") end) end
		end

		local function startSpam()
			spamGen = spamGen + 1
			local myGen = spamGen
			task.spawn(function()
				while Settings.ChatSpam and spamGen == myGen and not Hub.Unloaded do
					pcall(sendChat, Settings.SpamMessage or "MOPSI-Hub")
					local delaySec = math.max(0, (tonumber(Settings.SpamDelay) or 1000) / 1000)
					if delaySec <= 0.25 then
						task.wait(delaySec)
					else
						local waited = 0
						while Settings.ChatSpam and spamGen == myGen and not Hub.Unloaded and waited < delaySec do
							waited = waited + task.wait(0.2)
						end
					end
				end
			end)
		end

		local spamFeat = Hub.registerFeature("chat_spam", function()
			Settings.ChatSpam = false
			spamGen = spamGen + 1
		end)

		ChatSec:AddToggle({
			Title = L("Включить спам", "Enable Spam"),
			Default = Settings.ChatSpam == true,
			Callback = function(on)
				Settings.ChatSpam = on == true
				spamFeat.active = on == true
				spamGen = spamGen + 1
				if on then startSpam() end
				Hub:SaveConfig()
			end,
		})
		if Settings.ChatSpam then spamFeat.active = true; startSpam() end
		CoreScope:addFn(function() spamGen = spamGen + 1 end)

		ChatSec:AddInput({
			Title = L("Сообщение для спама", "Spam Message"),
			Placeholder = L("Текст для спама", "Message text"),
			Default = Settings.SpamMessage or "MOPSI-Hub",
			ClearOnFocus = false,
			Callback = function(txt)
				Settings.SpamMessage = tostring(txt or "")
				Hub:SaveConfig()
			end,
		})

		local spamSlider = ChatSec:AddSlider({
			Title = L("Задержка (Мс)", "Delay (ms)"),
			Min = 0, Max = 10000, Step = 100,
			Default = math.clamp(tonumber(Settings.SpamDelay) or 1000, 0, 10000),
			Callback = function(v)
				Settings.SpamDelay = v
				Hub:SaveConfig()
			end,
		})
		ChatSec:AddInput({
			Title = L("Ввести задержку (Мс)", "Enter Delay (ms)"),
			Placeholder = L("Число", "Number"),
			Numeric = true, ClearOnSubmit = true,
			Callback = function(raw)
				local n = tonumber(raw)
				if n and n >= 0 then
					Settings.SpamDelay = n
					spamSlider:SetValue(math.clamp(n, 0, 10000), true)
					Hub:SaveConfig()
					notify(L("Задержка спама", "Spam Delay"), L("Установлено: ", "Set to: ") .. tostring(n) .. L(" мс", " ms"), "ok")
				end
			end,
		})
	end

	-- ==================== Section 5: Локальные скрипты ====================
	do
		local ScriptSec = MiscTab:AddSection(L("Локальные скрипты", "Local Scripts"))
		local scriptsMap = {}
		local selectedScript = ""
		local scriptQuery = ""

		local function scanScripts(filter)
			table.clear(scriptsMap)
			local names = {}
			local fl = type(filter) == "string" and filter:lower() or ""
			local okAll, all = pcall(function() return game:GetDescendants() end)
			if not okAll or type(all) ~= "table" then return names end
			for i = 1, #all do
				local v = all[i]
				pcall(function()
					if v:IsA("LocalScript") and v.Name ~= "Animate" then
						local fn = v:GetFullName()
						if fl == "" or fn:lower():find(fl, 1, true) then
							scriptsMap[fn] = v
							table.insert(names, fn)
						end
					end
				end)
			end
			table.sort(names)
			return names
		end

		local scriptsDD = ScriptSec:AddDropdown({
			Title = L("Выберите локальный скрипт", "Select Local Script"),
			Options = {},
			Searchable = true,
			Callback = function(name)
				selectedScript = tostring(name or "")
				local s = scriptsMap[selectedScript]
				if s then
					notify(L("Скрипт выбран", "Script Selected"), L("Состояние: ", "State: ") .. (s.Disabled and L("Выключен", "Disabled") or L("Включен", "Enabled")), "info", 2)
				end
			end,
		})
		ScriptSec:AddInput({
			Title = L("Поиск скрипта (название/путь)", "Search Script (name/path)"),
			Placeholder = L("Название или путь", "Name or path"),
			ClearOnFocus = false,
			Callback = function(q)
				scriptQuery = tostring(q or "")
				scriptsDD:SetOptions(scanScripts(scriptQuery))
			end,
		})
		ScriptSec:AddButton({
			Title = L("Включить/Выключить выбранный скрипт", "Toggle Selected Script"),
			Callback = function()
				local s = scriptsMap[selectedScript]
				if s then
					s.Disabled = not s.Disabled
					notify(L("Скрипт изменен", "Script Toggled"), s.Name .. (s.Disabled and L(" теперь ВЫКЛЮЧЕН", " is now DISABLED") or L(" теперь ВКЛЮЧЕН", " is now ENABLED")), "ok")
				else
					notify(L("Ошибка", "Error"), L("Сначала выберите скрипт из списка!", "Select a script from the list first!"), "err")
				end
			end,
		})
		ScriptSec:AddButton({
			Title = L("Обновить список скриптов", "Refresh Scripts List"),
			Callback = function()
				local list = scanScripts(scriptQuery)
				scriptsDD:SetOptions(list)
				notify(L("Список обновлен", "List Updated"), L("Найдено локальных скриптов: ", "Local scripts found: ") .. tostring(#list), "ok")
			end,
		})
	end
end

-- ============================================================================
-- 16. Tab 6: Настройки (Settings — Full Parity with Old mopsi.lua)
-- ============================================================================

local SetTab = win:AddTab({ Title = L("Настройки", "Settings"), Icon = "settings" })

-- Section A: Menu Look & Controls
local MenuSec = SetTab:AddSection(L("Меню", "Menu"))

MenuSec:AddDropdown({
	Title = L("Язык / Language", "Language / Язык"),
	Options = { "English", "Русский" },
	Default = Settings.Language,
	Callback = function(lang)
		if lang == "English" or lang == "Русский" then
			Settings.Language = lang
			Hub:SaveConfig()
			notify(
				lang == "English" and "Language" or "Язык",
				lang == "English" and "Language set to English. Restart menu to apply all labels." or "Установлен русский язык. Перезапустите меню для всех подписей.",
				"ok", 4
			)
		end
	end,
})

local primaryPicker, secondaryPicker, accentPicker, textPicker
local function syncColorPickers()
	local c = ui:GetColors()
	Settings.Colors.Primary = color3ToRgbArr(c.Primary)
	Settings.Colors.Secondary = color3ToRgbArr(c.Secondary)
	Settings.Colors.Accent = color3ToRgbArr(c.Accent)
	Settings.Colors.Text = c.HasCustomText and color3ToRgbArr(c.Text) or nil
	Settings.Theme = ui.ThemeName
	if primaryPicker then primaryPicker:SetValue(c.Primary, true) end
	if secondaryPicker then secondaryPicker:SetValue(c.Secondary, true) end
	if accentPicker then accentPicker:SetValue(c.Accent, true) end
	if textPicker then textPicker:SetValue(c.Text, true) end
	themeStatus:SetStatus(ui.ThemeName, "info")
	Hub:SaveConfig()
end

MenuSec:AddDropdown({
	Title = L("Цветовая тема", "Color Theme"),
	Options = MusagetUI.ThemeNames,
	Default = ui.ThemeName,
	Callback = function(themeName)
		if ui:SetTheme(themeName) then
			syncColorPickers()
		end
	end,
})

primaryPicker = MenuSec:AddColorPicker({
	Title = L("Основной цвет (Primary)", "Primary Color"),
	Default = ui.Palette.Primary,
	LiveUpdate = true,
	Callback = function(col)
		ui:SetColor("Primary", col)
		Settings.Colors.Primary = color3ToRgbArr(col)
		Settings.Theme = ui.ThemeName
		themeStatus:SetStatus(ui.ThemeName, "info")
		Hub:SaveConfig()
	end,
})

secondaryPicker = MenuSec:AddColorPicker({
	Title = L("Доп. цвет (Secondary)", "Secondary Color"),
	Default = ui.Palette.Secondary,
	LiveUpdate = true,
	Callback = function(col)
		ui:SetColor("Secondary", col)
		Settings.Colors.Secondary = color3ToRgbArr(col)
		Settings.Theme = ui.ThemeName
		themeStatus:SetStatus(ui.ThemeName, "info")
		Hub:SaveConfig()
	end,
})

accentPicker = MenuSec:AddColorPicker({
	Title = L("Акцент (Accent)", "Accent Color"),
	Default = ui.Palette.Accent,
	LiveUpdate = true,
	Callback = function(col)
		ui:SetColor("Accent", col)
		Settings.Colors.Accent = color3ToRgbArr(col)
		Settings.Theme = ui.ThemeName
		themeStatus:SetStatus(ui.ThemeName, "info")
		Hub:SaveConfig()
	end,
})

textPicker = MenuSec:AddColorPicker({
	Title = L("Цвет текста (Text)", "Text Color"),
	Default = ui.Palette.Text,
	LiveUpdate = true,
	Callback = function(col)
		ui:SetColor("Text", col)
		Settings.Colors.Text = color3ToRgbArr(col)
		Settings.Theme = ui.ThemeName
		themeStatus:SetStatus(ui.ThemeName, "info")
		Hub:SaveConfig()
	end,
})

MenuSec:AddDropdown({
	Title = L("Шрифт меню", "Menu Font"),
	Options = MusagetUI.FontNames,
	Default = ui.FontName,
	Searchable = true,
	Callback = function(fname)
		if ui:SetFont(fname) then
			Settings.MenuFont = fname
			Hub:SaveConfig()
		end
	end,
})

MenuSec:AddSlider({
	Title = L("Прозрачность меню", "Menu Transparency"),
	Min = 0, Max = 80, Step = 5,
	Default = Settings.Transparency,
	Suffix = "%",
	Callback = function(pct)
		Settings.Transparency = pct
		ui:SetTransparency(pct / 100)
		Hub:SaveConfig()
	end,
})

MenuSec:AddSlider({
	Title = L("Размер уведомлений", "Notification Scale"),
	Min = 50, Max = 180, Step = 5,
	Default = Settings.NotifyScale,
	Suffix = "%",
	Callback = function(pct)
		Settings.NotifyScale = pct
		ui:SetNotifyScale(pct / 100)
		Hub:SaveConfig()
	end,
})

MenuSec:AddToggle({
	Title = L("Плавающий FPS и Пинг", "Floating FPS & Ping"),
	Default = Settings.FloatingStats == true,
	Callback = function(v)
		Settings.FloatingStats = v == true
		Hub:SyncFloatingStats()
		Hub:SaveConfig()
	end,
})

showHotkeysSetToggle = MenuSec:AddToggle({
	Title = L("Показывать плавающие хоткеи", "Show Floating Hotkeys"),
	Default = Settings.HideHotkeys ~= true,
	Callback = function(v)
		Settings.HideHotkeys = not (v == true)
		ui:SetHideHotkeys(Settings.HideHotkeys)
		if showHotkeysFavToggle then showHotkeysFavToggle:SetValue(v == true, true) end
		Hub:SaveConfig()
	end,
})

if UserInputService.KeyboardEnabled then
	local bindBtn = nil
	bindBtn = MenuSec:AddButton({
		Title = L("Клавиша меню: ", "Menu Keybind: ") .. formatKeyShort(Settings.MenuKeybind),
		Callback = function()
			bindBtn:SetTitle(L("Клавиша меню: ...", "Menu Keybind: ..."))
			local prev = ui._listeningBind
			ui._listeningBind = {
				id = "__MENU_KEY__",
				onDone = function(keyName)
					if keyName and Enum.KeyCode[keyName] then
						Settings.MenuKeybind = keyName
						win.MinimizeKey = Enum.KeyCode[keyName]
						Hub:SaveConfig()
					end
					bindBtn:SetTitle(L("Клавиша меню: ", "Menu Keybind: ") .. formatKeyShort(Settings.MenuKeybind))
				end,
			}
			if prev and prev.onDone then pcall(prev.onDone, nil) end
			notify(L("Клавиша меню", "Menu Keybind"), L("Нажмите любую клавишу (Esc — отмена)", "Press any key (Esc to cancel)"), "info", 3)
		end,
	})
end

MenuSec:AddButton({
	Title = L("Сбросить тему на Darker", "Reset Theme to Darker"),
	Callback = function()
		ui:SetTheme("Darker")
		Settings.Transparency = 0
		ui:SetTransparency(0)
		syncColorPickers()
		notify(L("Тема", "Theme"), L("Сброшено на Darker", "Reset to Darker"), "ok")
	end,
})

-- Section B: WhiteList
local WlSec = SetTab:AddSection(L("Белый список", "WhiteList"))
local wlListText = #Settings.WhiteList > 0 and table.concat(Settings.WhiteList, ", ") or L("Пусто", "Empty")
local wlPara = WlSec:AddParagraph({ Title = L("Участники", "Members"), Content = wlListText })

local selectedWlAdd = ""
local wlAddDD = WlSec:AddDropdown({
	Title = L("Выбрать игрока", "Select Player"),
	Options = Hub.Cache.PlayerLabels,
	Default = "",
	Searchable = true,
	Callback = function(label)
		selectedWlAdd = type(label) == "string" and (label:match("^@([%w_]+)") or "") or ""
	end,
})

local wlRemoveDD = nil
local function refreshWlUI()
	Hub.rebuildWlSet()
	wlPara:SetContent(#Settings.WhiteList > 0 and table.concat(Settings.WhiteList, ", ") or L("Пусто", "Empty"))
	if wlRemoveDD then wlRemoveDD:SetOptions(Settings.WhiteList) end
end

WlSec:AddButton({
	Title = L("Добавить в WhiteList", "Add to WhiteList"),
	Callback = function()
		if selectedWlAdd == "" then
			notify("WhiteList", L("Сначала выберите игрока", "Select a player first"), "warn")
			return
		end
		if table.find(Settings.WhiteList, selectedWlAdd) then
			notify("WhiteList", selectedWlAdd .. L(" уже в списке", " is already in the list"), "info")
			return
		end
		table.insert(Settings.WhiteList, selectedWlAdd)
		refreshWlUI()
		Hub:SaveConfig()
		notify("WhiteList", selectedWlAdd .. L(" добавлен", " added"), "ok")
	end,
})

wlRemoveDD = WlSec:AddDropdown({
	Title = L("Удалить из WhiteList", "Remove from WhiteList"),
	Options = Settings.WhiteList,
	Default = "",
	Searchable = true,
	Callback = function(name)
		local idx = table.find(Settings.WhiteList, name)
		if idx then
			table.remove(Settings.WhiteList, idx)
			refreshWlUI()
			Hub:SaveConfig()
			notify("WhiteList", tostring(name) .. L(" удалён", " removed"), "ok")
		end
	end,
})

WlSec:AddButton({
	Title = L("Очистить WhiteList", "Clear WhiteList"),
	Callback = function()
		table.clear(Settings.WhiteList)
		refreshWlUI()
		Hub:SaveConfig()
		notify("WhiteList", L("Белый список очищен", "WhiteList cleared"), "ok")
	end,
})

table.insert(Hub._playerListeners, function(labels)
	if wlAddDD then wlAddDD:SetOptions(labels) end
end)

-- Section C: Server, Config & Unload
local SysSec = SetTab:AddSection(L("Сервер и сброс", "Server & Reset"))

local function serverHop(mode)
	task.spawn(function()
		local order = (mode == "Lowest") and "Asc" or "Desc"
		local url = "https://games.roblox.com/v1/games/" .. tostring(game.PlaceId)
			.. "/servers/Public?sortOrder=" .. order .. "&excludeFullGames=true&limit=100"
		local raw = fetchUrl(url, false)
		local okJson, data = pcall(HttpService.JSONDecode, HttpService, raw or "")
		if not okJson or type(data) ~= "table" or type(data.data) ~= "table" then
			notify("MOPSI-Hub", L("Не удалось загрузить список серверов", "Failed to load server list"), "err")
			return
		end
		local valid = {}
		local pick = nil
		for _, srv in ipairs(data.data) do
			local playing = tonumber(srv.playing) or 0
			local maxPlr = tonumber(srv.maxPlayers) or 0
			if srv.id ~= game.JobId and playing < maxPlr then
				table.insert(valid, srv)
				if mode == "Lowest" then
					if not pick or playing < (tonumber(pick.playing) or 0) then pick = srv end
				elseif mode == "Highest" then
					if not pick or playing > (tonumber(pick.playing) or 0) then pick = srv end
				end
			end
		end
		if mode == "Random" and #valid > 0 then
			pick = valid[math.random(1, #valid)]
		end
		if not pick then
			notify("MOPSI-Hub", L("Подходящий сервер не найден", "No suitable server found"), "err")
			return
		end
		notify("MOPSI-Hub", L("Переход на сервер (", "Joining server (") .. tostring(pick.playing) .. ")", "ok")
		task.wait(0.25)
		pcall(function() TeleportService:TeleportToPlaceInstance(game.PlaceId, pick.id, LP) end)
	end)
end

SysSec:AddButton({
	Title = L("Перезайти", "Rejoin"),
	Callback = function()
		pcall(function() TeleportService:Teleport(game.PlaceId, LP) end)
	end,
})
SysSec:AddButton({
	Title = L("Сменить сервер (Наименьший)", "Server Hop (Lowest)"),
	Callback = function() serverHop("Lowest") end,
})
SysSec:AddButton({
	Title = L("Сменить сервер (Наибольший)", "Server Hop (Highest)"),
	Callback = function() serverHop("Highest") end,
})
SysSec:AddButton({
	Title = L("Сменить сервер (Случайный)", "Server Hop (Random)"),
	Callback = function() serverHop("Random") end,
})

SysSec:AddButton({
	Title = L("Экспорт конфига (Base64)", "Export Config (Base64)"),
	Callback = function()
		local okEnc, json = pcall(HttpService.JSONEncode, HttpService, sanitizeExport(Settings, 0))
		if not okEnc or type(json) ~= "string" then
			notify(L("Конфиг", "Config"), L("Ошибка кодирования", "Encode error"), "err")
			return
		end
		if setClip("MOPSI1:" .. b64Encode(json)) then
			notify(L("Конфиг", "Config"), L("Конфиг скопирован в буфер!", "Config copied to clipboard!"), "ok")
		else
			notify(L("Конфиг", "Config"), L("Буфер обмена недоступен", "Clipboard unavailable"), "err")
		end
	end,
})

SysSec:AddInput({
	Title = L("Импорт конфига (Base64)", "Import Config (Base64)"),
	Placeholder = L("Вставьте MOPSI1:...", "Paste MOPSI1:..."),
	Default = "",
	ClearOnSubmit = true,
	Callback = function(raw)
		local clean = tostring(raw or ""):gsub("^%s+", ""):gsub("%s+$", "")
		if clean == "" then return end
		local payload = clean:match("^MOPSI1:(.+)$")
		if not payload then
			notify(L("Конфиг", "Config"), L("Неверный код конфига", "Invalid config code"), "err")
			return
		end
		local okDec, json = pcall(b64Decode, payload)
		if not okDec or type(json) ~= "string" or json == "" then
			notify(L("Конфиг", "Config"), L("Неверный код конфига", "Invalid config code"), "err")
			return
		end
		local okJ, tbl = pcall(HttpService.JSONDecode, HttpService, json)
		if not okJ or type(tbl) ~= "table" then
			notify(L("Конфиг", "Config"), L("Неверный JSON", "Invalid JSON"), "err")
			return
		end
		Settings = deepMerge(DEFAULT_SETTINGS, tbl)
		Hub.Settings = Settings
		ENV.Settings = Settings
		writeConfigNow()
		notify(L("Конфиг", "Config"), L("Конфиг загружен! Перезапустите меню.", "Config loaded! Restart menu to apply all settings."), "ok", 4)
	end,
})

SysSec:AddButton({
	Title = L("Сохранить текущие анимации", "Save Current Animations"),
	Callback = function()
		local anim = Hub.Cache.Animate or (Hub.Cache.Character and Hub.Cache.Character:FindFirstChild("Animate"))
		if not anim then
			notify(L("Ошибка", "Error"), L("Персонаж или Animate не найдены", "Character or Animate not found"), "err")
			return
		end
		local out = { "local Animate = game:GetService('Players').LocalPlayer.Character.Animate" }
		local function grab(expr, folderName, childName)
			local folder = anim:FindFirstChild(folderName)
			local obj = folder and (childName and folder:FindFirstChild(childName) or folder:FindFirstChildOfClass("Animation"))
			if obj and obj:IsA("Animation") then
				table.insert(out, expr .. " = '" .. obj.AnimationId .. "'")
			end
		end
		grab("Animate.idle.Animation1.AnimationId", "idle", "Animation1")
		grab("Animate.idle.Animation2.AnimationId", "idle", "Animation2")
		grab("Animate.run:FindFirstChildOfClass('Animation').AnimationId", "run")
		grab("Animate.walk:FindFirstChildOfClass('Animation').AnimationId", "walk")
		grab("Animate.jump:FindFirstChildOfClass('Animation').AnimationId", "jump")
		grab("Animate.climb:FindFirstChildOfClass('Animation').AnimationId", "climb")
		grab("Animate.fall:FindFirstChildOfClass('Animation').AnimationId", "fall")
		grab("Animate.swim:FindFirstChildOfClass('Animation').AnimationId", "swim")
		grab("Animate.swimidle:FindFirstChildOfClass('Animation').AnimationId", "swimidle")
		local code = table.concat(out, "\n")
		if CAP.hasFS then
			local fname = LP.Name .. "_Animations_" .. tostring(math.random(100000, 999999)) .. ".lua"
			if pcall(writefile, fname, code) then
				notify(L("Анимации", "Animations"), L("Сохранено: ", "Saved: ") .. fname, "ok")
				return
			end
		end
		if setClip(code) then
			notify(L("Анимации", "Animations"), L("Скопировано в буфер обмена!", "Copied to clipboard!"), "ok")
		else
			notify(L("Ошибка", "Error"), L("Недоступны writefile и буфер обмена", "writefile and clipboard unavailable"), "err")
		end
	end,
})

SysSec:AddButton({
	Title = L("Сбросить настройки", "Reset Settings"),
	Callback = function()
		local removed = false
		if CAP.hasFS and CAP.hasDel and isfile(CONFIG_FILE) then
			removed = pcall(delfile, CONFIG_FILE)
		end
		if removed then
			notify(L("Успех", "Success"), L("Файл настроек удалён. Перезапустите меню.", "Config file deleted. Restart the menu."), "ok", 4)
		else
			notify(L("Ошибка", "Error"), L("Файл не найден или delfile недоступен", "File not found or delfile unavailable"), "err")
		end
	end,
})

SysSec:AddButton({
	Title = L("Выгрузить меню", "Unload Menu"),
	Callback = function()
		ui:OpenConfirm({
			Title = L("Выгрузка", "Unload"),
			Content = L("Вы действительно хотите выгрузить скрипт?", "Are you sure you want to unload the script?"),
			ConfirmText = L("Выгрузить", "Unload"),
			CancelText = L("Отмена", "Cancel"),
			Danger = true,
			OnConfirm = function() Hub:Unload() end,
		})
	end,
})

-- ============================================================================
-- 17. Finish Bootstrap
-- ============================================================================

ENV.MOPSI_LOADING = nil
ENV.AlreadyLoaded = true

loadBannerAsync()
Hub:SyncFloatingStats()

task.defer(function()
	if Hub.Unloaded then return end
	local ld, tot = ui:GetFeatureCount()
	featStatus:SetStatus(tostring(ld) .. "/" .. tostring(tot), "ok")
	schedStatus:SetStatus(tostring(Scheduler:activeCount()) .. " (" .. tostring(Scheduler:activeConns()) .. " conn)", "ok")
	notify("MOPSI-Hub " .. VERSION, L("Ядро загружено (", "Core loaded (") .. tostring(ld) .. "/" .. tostring(tot) .. ")", "ok", 2.5)
end)
