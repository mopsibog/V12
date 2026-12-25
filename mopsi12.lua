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

function Hub.getActiveChar()
	return Hub.Cache.Character or LP.Character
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
	local anim = Hub.Cache.Animate
	if anim and next(Hub.Cache.OrigAnims) == nil then
		local function grab(path, childName)
			local folder = anim:FindFirstChild(path)
			local obj = folder and (childName and folder:FindFirstChild(childName) or folder:FindFirstChildOfClass("Animation"))
			if obj and obj:IsA("Animation") then
				return obj.AnimationId
			end
			return nil
		end
		Hub.Cache.OrigAnims = {
			idle1 = grab("idle", "Animation1"),
			idle2 = grab("idle", "Animation2"),
			pose = grab("pose"),
			walk = grab("walk"),
			run = grab("run"),
			jump = grab("jump"),
			climb = grab("climb"),
			fall = grab("fall"),
			swim = grab("swim"),
			swimidle = grab("swimidle"),
		}
	end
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
			for i = 1, #Hub._charListeners do
				pcall(Hub._charListeners[i], char, Hub.Cache.Humanoid, Hub.Cache.HRP)
			end
		end)
	else
		if next(Hub.Cache.Orig) == nil then captureOriginals() end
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
	WhiteList = {},
	Waypoints = {},
	AnimFavorites = { Emotes = {}, AnimPacks = {} },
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
				local sz = math.clamp(tonumber(Settings.HitboxSize) or 10, 2, 30)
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
		Placeholder = "2 - 30",
		Numeric = true,
		ClearOnSubmit = true,
		Callback = function(raw)
			local n = tonumber(raw)
			if n and n >= 2 then
				n = math.clamp(n, 2, 30)
				Settings.HitboxSize = n
				hbSizeSlider:SetValue(n, true)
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
		Placeholder = "1 - 50",
		Numeric = true, ClearOnSubmit = true,
		Callback = function(raw)
			local n = tonumber(raw)
			if n then n = math.clamp(n, 1, 50); Settings.OrbitRadius = n; orbRadSlider:SetValue(n, true); Hub:SaveConfig() end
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
		Placeholder = "0 - 50",
		Numeric = true, ClearOnSubmit = true,
		Callback = function(raw)
			local n = tonumber(raw)
			if n then n = math.clamp(n, 0, 50); Settings.OrbitSpeed = n; orbSpdSlider:SetValue(n, true); Hub:SaveConfig() end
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
		local sz = math.clamp(tonumber(Settings.CrosshairSize) or 10, 1, 100) * 2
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
		Placeholder = "1 - 100",
		Numeric = true, ClearOnSubmit = true,
		Callback = function(raw)
			local n = tonumber(raw)
			if n then n = math.clamp(n, 1, 100); Settings.CrosshairSize = n; chSlider:SetValue(n, true); updateCrosshair(); Hub:SaveConfig() end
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
		Placeholder = "1 - 120",
		Numeric = true, ClearOnSubmit = true,
		Callback = function(raw)
			local n = tonumber(raw)
			if n then
				n = math.clamp(n, 1, 120)
				Hub.desiredFOV = n
				local c = Hub.Cache.Camera or workspace.CurrentCamera
				if c then c.FieldOfView = n end
				fovSlider:SetValue(n, true)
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
		local z = math.clamp(tonumber(lvl) or 0, 0, 100)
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
		Placeholder = "0 - 100",
		Numeric = true, ClearOnSubmit = true,
		Callback = function(raw)
			local n = tonumber(raw)
			if n then n = math.clamp(n, 0, 100); applyZoom(n); zoomSlider:SetValue(n, true) end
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
		Placeholder = "5 - 300",
		Numeric = true, ClearOnSubmit = true,
		Callback = function(raw)
			local n = tonumber(raw)
			if n and n > 0 then n = math.clamp(n, 5, 300); Settings.FreeCamSpeed = n; fcSlider:SetValue(n, true); Hub:SaveConfig() end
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
				if obj:IsA("ScreenGui") and obj ~= ui.GUI and obj.Name ~= "MOPSI12_ScreenshotExit" and obj.Name ~= "MOPSI12_Hub_FloatingHotkeys" and obj.Name ~= "MOPSI12_Stats" then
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
				for _, name in ipairs({ "MOPSI12_Hub_FloatingHotkeys", "MOPSI12_Stats" }) do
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
			Placeholder = "0 - 240",
			Numeric = true, ClearOnSubmit = true,
			Callback = function(raw)
				local n = tonumber(raw)
				if n then n = math.clamp(n, 0, 240); pcall(setfpscap, n); fpsSlider:SetValue(n, true) end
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
		Placeholder = "0 - 200",
		Numeric = true, ClearOnSubmit = true,
		Callback = function(raw)
			local n = tonumber(raw)
			if n then
				n = math.clamp(n, 0, 200)
				Settings.WalkSpeed = n
				local hum = Hub.getActiveHum()
				if hum then hum.WalkSpeed = n end
				wsSlider:SetValue(n, true)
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
		Placeholder = "5 - 250",
		Numeric = true, ClearOnSubmit = true,
		Callback = function(raw)
			local n = tonumber(raw)
			if n and n > 0 then n = math.clamp(n, 5, 250); Settings.TPWalkSpeed = n; tpwSlider:SetValue(n, true); Hub:SaveConfig() end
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
		Placeholder = "0 - 250",
		Numeric = true, ClearOnSubmit = true,
		Callback = function(raw)
			local n = tonumber(raw)
			if n then
				n = math.clamp(n, 0, 250)
				Settings.JumpPower = n
				local hum = Hub.getActiveHum()
				if hum then hum.JumpPower = n end
				jpSlider:SetValue(n, true)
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
		Placeholder = "0 - 50",
		Numeric = true, ClearOnSubmit = true,
		Callback = function(raw)
			local n = tonumber(raw)
			if n then
				n = math.clamp(n, 0, 50)
				Hub.desiredHipHeight = n
				local hum = Hub.getActiveHum()
				if hum then hum.HipHeight = n end
				hipSlider:SetValue(n, true)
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
		Placeholder = "0 - 300",
		Numeric = true, ClearOnSubmit = true,
		Callback = function(raw)
			local n = tonumber(raw)
			if n then n = math.clamp(n, 0, 300); Settings.FlySpeed = n; flySpdSlider:SetValue(n, true); Hub:SaveConfig() end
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
		Placeholder = "5 - 300",
		Numeric = true, ClearOnSubmit = true,
		Callback = function(raw)
			local n = tonumber(raw)
			if n and n > 0 then n = math.clamp(n, 5, 300); Settings.CFrameFlySpeed = n; cfFlySlider:SetValue(n, true); Hub:SaveConfig() end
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
		Placeholder = "0 - 250",
		Numeric = true, ClearOnSubmit = true,
		Callback = function(raw)
			local n = tonumber(raw)
			if n then n = math.clamp(n, 0, 250); Settings.FrogPower = n; frogSlider:SetValue(n, true); Hub:SaveConfig() end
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
		Placeholder = "10 - 300",
		Numeric = true, ClearOnSubmit = true,
		Callback = function(raw)
			local n = tonumber(raw)
			if n and n > 0 then n = math.clamp(n, 10, 300); Settings.VehicleFlySpeed = n; vfSlider:SetValue(n, true); Hub:SaveConfig() end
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
		Placeholder = "10 - 300",
		Numeric = true, ClearOnSubmit = true,
		Callback = function(raw)
			local n = tonumber(raw)
			if n and n > 0 then n = math.clamp(n, 10, 300); Settings.VehicleSpeed = n; vsSlider:SetValue(n, true); Hub:SaveConfig() end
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

local primaryPicker, secondaryPicker, accentPicker
local function syncColorPickers()
	local c = ui:GetColors()
	Settings.Colors.Primary = color3ToRgbArr(c.Primary)
	Settings.Colors.Secondary = color3ToRgbArr(c.Secondary)
	Settings.Colors.Accent = color3ToRgbArr(c.Accent)
	Settings.Theme = ui.ThemeName
	if primaryPicker then primaryPicker:SetValue(c.Primary, true) end
	if secondaryPicker then secondaryPicker:SetValue(c.Secondary, true) end
	if accentPicker then accentPicker:SetValue(c.Accent, true) end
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
