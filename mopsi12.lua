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

local Scheduler = {
	_phases = {
		RenderStepped = { jobs = {}, list = {}, conn = nil },
		Heartbeat = { jobs = {}, list = {}, conn = nil },
		Stepped = { jobs = {}, list = {}, conn = nil },
	},
	_nextId = 0,
	_stopped = false,
}

local function syncPhaseConn(name, phase)
	if #phase.list == 0 then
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
			if #list == 0 and phase.conn then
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
	syncPhaseConn(phaseName, phase)
	return {
		Disconnect = function()
			if not job.active then return end
			job.active = false
			-- Immediate compact when removing the last job to drop RunService conn ASAP
			if #phase.list == 1 and phase.list[1] == job then
				table.clear(phase.list)
				phase.jobs[id] = nil
				syncPhaseConn(phaseName, phase)
			end
		end,
	}
end

function Scheduler:activeCount()
	local total = 0
	for _, p in pairs(self._phases) do
		for i = 1, #p.list do
			if p.list[i].active then total = total + 1 end
		end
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
	UI = nil,
	Window = nil,
}
ENV.MOPSI_INSTANCE = Hub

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
		end)
	else
		if next(Hub.Cache.Orig) == nil then captureOriginals() end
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
	WhiteList = {},
	Waypoints = {},
	AnimFavorites = { Emotes = {}, AnimPacks = {} },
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
	MinimizeKey = Enum.KeyCode[Settings.MenuKeybind] or Enum.KeyCode.RightAlt,
	Position = winPos,
	Size = winSize,
	ColumnThreshold = 620,
	TwoColumnThreshold = 420,
	ShowCounter = true,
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
	local W_PILL, H_PILL = 166, 26

	local function getVP()
		local c = Hub.Cache.Camera or workspace.CurrentCamera
		return c and c.ViewportSize or Vector2.new(1280, 720)
	end

	local function clampPill(x, y)
		local vp = getVP()
		return math.clamp(math.floor(x + 0.5), 6, math.max(6, vp.X - W_PILL - 6)),
			math.clamp(math.floor(y + 0.5), 6, math.max(6, vp.Y - H_PILL - 6))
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

		local vp = getVP()
		local ix = Settings.FloatingStatsPos and Settings.FloatingStatsPos.X or math.floor((vp.X - W_PILL) * 0.5)
		local iy = Settings.FloatingStatsPos and Settings.FloatingStatsPos.Y or 8
		ix, iy = clampPill(ix, iy)

		statsPill = Instance.new("TextButton")
		statsPill.Size = UDim2.fromOffset(W_PILL, H_PILL)
		statsPill.Position = UDim2.fromOffset(ix, iy)
		statsPill.BackgroundColor3 = ui.Palette.Primary
		statsPill.BackgroundTransparency = 0.2
		statsPill.BorderSizePixel = 0
		statsPill.Text = ""
		statsPill.AutoButtonColor = false
		statsPill.Parent = statsGui

		local cr = Instance.new("UICorner")
		cr.CornerRadius = UDim.new(1, 0)
		cr.Parent = statsPill

		local st = Instance.new("UIStroke")
		st.Color = ui.Palette.Accent
		st.Thickness = 1
		st.Transparency = 0.25
		st.Parent = statsPill

		statsLbl = Instance.new("TextLabel")
		statsLbl.Size = UDim2.fromScale(1, 1)
		statsLbl.BackgroundTransparency = 1
		statsLbl.Font = ui.Font
		statsLbl.TextSize = 12
		statsLbl.TextColor3 = ui.Palette.HeaderText
		statsLbl.Text = string.format("-- FPS | %d ms", readPingMs())
		statsLbl.Parent = statsPill

		table.insert(statsConns, statsPill.InputBegan:Connect(function(inp)
			if inp.UserInputType ~= Enum.UserInputType.MouseButton1 and inp.UserInputType ~= Enum.UserInputType.Touch then return end
			local sx, sy = statsPill.Position.X.Offset, statsPill.Position.Y.Offset
			ui:_beginDrag(inp, {
				onMove = function(pos, startMouse)
					if not statsPill or not statsPill.Parent then return end
					local d = pos - startMouse
					local nx, ny = clampPill(sx + d.X, sy + d.Y)
					statsPill.Position = UDim2.fromOffset(nx, ny)
				end,
				onEnd = function()
					if statsPill and statsPill.Parent then
						Settings.FloatingStatsPos = { X = statsPill.Position.X.Offset, Y = statsPill.Position.Y.Offset }
						Hub:SaveConfig()
					end
				end,
			})
		end))

		-- Count frames via lightweight counter, update text at ~3Hz (no GC churn)
		local frames = 0
		local lastT = os.clock()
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
				statsLbl.Text = string.format("%d FPS | %d ms", fps, readPingMs())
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
	Favorite = false,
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
	Favorite = false,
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
	Favorite = false,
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
		"Нажмите на иконку звезды у любой функции, чтобы закрепить её здесь и создать плавающую кнопку на экране. ПКМ по кнопке или переключателю — назначить клавишу.",
		"Click the star icon on any feature to pin it here and spawn a floating button on screen. Right-click a button or toggle to bind a key."
	),
})

local FavCtrlSec = FavTab:AddSection(L("Управление", "Controls"))
local hideFavToggle = FavCtrlSec:AddToggle({
	Title = L("Скрыть плавающие хоткеи", "Hide Floating Hotkeys"),
	Default = Settings.HideHotkeys == true,
	Favorite = false,
	Callback = function(v)
		Settings.HideHotkeys = v == true
		ui:SetHideHotkeys(Settings.HideHotkeys)
		Hub:SaveConfig()
	end,
})
FavCtrlSec:AddButton({
	Title = L("Очистить всё избранное", "Clear All Favorites"),
	Favorite = false,
	Callback = function()
		local copy = ui:GetFavorites()
		for i = 1, #copy do ui:ToggleFavorite(copy[i]) end
		notify(L("Избранное", "Favorites"), L("Список избранного очищен", "Favorites cleared"), "info")
	end,
})

-- ============================================================================
-- 13. Tab 3: Настройки (Settings — Full Parity with Old mopsi.lua)
-- ============================================================================

local SetTab = win:AddTab({ Title = L("Настройки", "Settings"), Icon = "settings" })

-- Section A: Menu Look & Controls
local MenuSec = SetTab:AddSection(L("Меню", "Menu"))

MenuSec:AddDropdown({
	Title = L("Язык / Language", "Language / Язык"),
	Options = { "English", "Русский" },
	Default = Settings.Language,
	Favorite = false,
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
	Favorite = false,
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
	Favorite = false,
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
	Favorite = false,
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
	Favorite = false,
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
	Favorite = false,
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
	Favorite = false,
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
	Favorite = false,
	Callback = function(pct)
		Settings.NotifyScale = pct
		ui:SetNotifyScale(pct / 100)
		Hub:SaveConfig()
	end,
})

MenuSec:AddToggle({
	Title = L("Плавающий FPS и Пинг", "Floating FPS & Ping"),
	Default = Settings.FloatingStats == true,
	Favorite = false,
	Callback = function(v)
		Settings.FloatingStats = v == true
		Hub:SyncFloatingStats()
		Hub:SaveConfig()
	end,
})

MenuSec:AddToggle({
	Title = L("Скрыть плавающие хоткеи", "Hide Floating Hotkeys"),
	Default = Settings.HideHotkeys == true,
	Favorite = false,
	Callback = function(v)
		Settings.HideHotkeys = v == true
		ui:SetHideHotkeys(Settings.HideHotkeys)
		if hideFavToggle then hideFavToggle:SetValue(Settings.HideHotkeys, true) end
		Hub:SaveConfig()
	end,
})

if UserInputService.KeyboardEnabled then
	local bindBtn = nil
	bindBtn = MenuSec:AddButton({
		Title = L("Клавиша меню: ", "Menu Keybind: ") .. formatKeyShort(Settings.MenuKeybind),
		Favorite = false,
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
	Favorite = false,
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
	Favorite = false,
	Callback = function(label)
		selectedWlAdd = type(label) == "string" and (label:match("^@([%w_]+)") or "") or ""
	end,
})

local wlRemoveDD = nil
local function refreshWlUI()
	wlPara:SetContent(#Settings.WhiteList > 0 and table.concat(Settings.WhiteList, ", ") or L("Пусто", "Empty"))
	if wlRemoveDD then wlRemoveDD:SetOptions(Settings.WhiteList) end
end

WlSec:AddButton({
	Title = L("Добавить в WhiteList", "Add to WhiteList"),
	Favorite = false,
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
	Favorite = false,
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
	Favorite = false,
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
	Favorite = false,
	Callback = function()
		pcall(function() TeleportService:Teleport(game.PlaceId, LP) end)
	end,
})
SysSec:AddButton({
	Title = L("Сменить сервер (Наименьший)", "Server Hop (Lowest)"),
	Favorite = false,
	Callback = function() serverHop("Lowest") end,
})
SysSec:AddButton({
	Title = L("Сменить сервер (Наибольший)", "Server Hop (Highest)"),
	Favorite = false,
	Callback = function() serverHop("Highest") end,
})
SysSec:AddButton({
	Title = L("Сменить сервер (Случайный)", "Server Hop (Random)"),
	Favorite = false,
	Callback = function() serverHop("Random") end,
})

SysSec:AddButton({
	Title = L("Экспорт конфига (Base64)", "Export Config (Base64)"),
	Favorite = false,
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
	Favorite = false,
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
	Favorite = false,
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
	Favorite = false,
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
	Favorite = false,
	Callback = function()
		Hub:Unload()
	end,
})

-- ============================================================================
-- 14. Finish Bootstrap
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
