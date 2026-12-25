--!nocheck
-- Musaget Ui v1.1 | ultra-lightweight, zero-animation Luau UI library
-- Designed for large hubs & weak/mobile devices:
--   * 1 global InputChanged + 1 global InputEnded + 1 conditional RenderStepped
--   * Deduplicated Slider / HueSlider / ColorPicker callbacks
--   * Pooled & reused rows in Dropdown modal and List (zero Destroy/new churn)
--   * Explicit Y-offset layout (no AutomaticSize / UIListLayout cascade in sections)
--   * Frozen inner layout during resize drag -> commit once on release (0-jank resize)
--   * Flat minimalist rows (UIStroke only on window/modals/sections/toasts)
--   * Exact cleanup of _toasts (no retained references)

local Players = game:GetService("Players")
local RunService = game:GetService("RunService")
local UserInputService = game:GetService("UserInputService")
local TextService = game:GetService("TextService")

local MusagetUI = {
	Version = "1.6",
	Name = "Musaget Ui",
}

local function getRegistryEnv()
	if type(getgenv) == "function" then
		local ok, env = pcall(getgenv)
		if ok and type(env) == "table" then return env end
	end
	return _G
end

local REGISTRY_KEY = "__MUSAGET_UI_INSTANCES__"

local function getInstanceRegistry()
	local env = getRegistryEnv()
	local reg = env[REGISTRY_KEY]
	if type(reg) ~= "table" then
		reg = {}
		env[REGISTRY_KEY] = reg
	end
	return reg
end

-- ============================================================================
-- Utilities & Color Math
-- ============================================================================

local function clamp(n, lo, hi)
	if n < lo then return lo end
	if n > hi then return hi end
	return n
end

local function round(n)
	return math.floor(n + 0.5)
end

local function luminance(c)
	return c.R * 0.299 + c.G * 0.587 + c.B * 0.114
end

local function lerpColor(a, b, t)
	return Color3.new(a.R + (b.R - a.R) * t, a.G + (b.G - a.G) * t, a.B + (b.B - a.B) * t)
end

local function colorToHex(c)
	return string.format("#%02X%02X%02X",
		clamp(round(c.R * 255), 0, 255),
		clamp(round(c.G * 255), 0, 255),
		clamp(round(c.B * 255), 0, 255))
end

local function hexToColor(str)
	if type(str) ~= "string" then return nil end
	local clean = str:gsub("^%s*#?", ""):gsub("%s+$", "")
	if #clean ~= 6 then return nil end
	local r = tonumber(clean:sub(1, 2), 16)
	local g = tonumber(clean:sub(3, 4), 16)
	local b = tonumber(clean:sub(5, 6), 16)
	if not (r and g and b) then return nil end
	return Color3.fromRGB(r, g, b)
end

local function derivePalette(primary, secondary, accent, transparency, customText)
	local p = typeof(primary) == "Color3" and primary or Color3.fromRGB(16, 16, 18)
	local s = typeof(secondary) == "Color3" and secondary or Color3.fromRGB(26, 26, 30)
	local a = typeof(accent) == "Color3" and accent or Color3.fromRGB(96, 205, 255)
	local tr = clamp(tonumber(transparency) or 0, 0, 0.85)
	local darkP = luminance(p) <= 0.58
	local darkS = luminance(s) <= 0.58
	local hasCT = typeof(customText) == "Color3"
	local textCol = hasCT and customText or (darkS and Color3.fromRGB(238, 238, 242) or Color3.fromRGB(22, 22, 26))
	local headerCol = hasCT and customText or (darkP and Color3.fromRGB(242, 242, 246) or Color3.fromRGB(20, 20, 24))
	local subCol = hasCT and lerpColor(customText, s, 0.35) or (darkS and Color3.fromRGB(162, 166, 176) or Color3.fromRGB(88, 92, 102))
	return {
		Primary = p,
		Secondary = s,
		Accent = a,
		Transparency = tr,
		Element = darkS and lerpColor(s, Color3.new(1, 1, 1), 0.08) or lerpColor(s, Color3.new(0, 0, 0), 0.08),
		Input = darkS and lerpColor(s, Color3.new(0, 0, 0), 0.25) or Color3.new(1, 1, 1),
		Border = darkS and lerpColor(s, Color3.new(1, 1, 1), 0.16) or lerpColor(s, Color3.new(0, 0, 0), 0.18),
		Text = textCol,
		HeaderText = headerCol,
		SubText = subCol,
		AccentText = luminance(a) > 0.58 and Color3.fromRGB(16, 18, 22) or Color3.fromRGB(246, 246, 250),
		Ok = Color3.fromRGB(84, 205, 130),
		Warn = Color3.fromRGB(240, 190, 75),
		Err = Color3.fromRGB(235, 85, 85),
		Info = a,
	}
end

local function make(cls, props, parent)
	local obj = Instance.new(cls)
	if props then
		for k, v in pairs(props) do
			obj[k] = v
		end
	end
	if parent then obj.Parent = parent end
	return obj
end

local function corner(parent, px)
	return make("UICorner", { CornerRadius = UDim.new(0, px or 4) }, parent)
end

local function padTextBox(tb, px)
	make("UIPadding", {
		PaddingLeft = UDim.new(0, px or 6),
		PaddingRight = UDim.new(0, px or 6),
	}, tb)
	tb.ClipsDescendants = true
	return tb
end

local function getDeviceProfile(vp)
	local isTouch = UserInputService.TouchEnabled == true
	local w = math.max(240, vp.X)
	local h = math.max(240, vp.Y)
	-- Continuous scale from geometric mean of viewport + slight touch ergonomics factor
	local geo = math.sqrt(w * h)
	local touchFactor = isTouch and 1.08 or 0.96
	local scale = clamp(((geo / 560) ^ 0.26) * touchFactor, 0.95, 1.38)
	return isTouch and "touch" or "pointer", scale, isTouch
end

local function resolveDefaultWindowSize(vp, S, minW, minH, maxW, maxH)
	-- Fill fraction smoothly decreases as screen grows (no hard phone/tablet/PC cliffs)
	local wFrac = clamp(0.96 - (vp.X - 480) * 0.00023, 0.50, 0.94)
	local hFrac = clamp(0.88 - (vp.Y - 320) * 0.00020, 0.58, 0.86)
	local defW = clamp(round(vp.X * wFrac), minW, math.min(maxW, round(1180 * S)))
	local defH = clamp(round(vp.Y * hFrac), minH, math.min(maxH, round(720 * S)))
	return defW, defH
end

local function stroke(parent, color, thickness, transparency)
	return make("UIStroke", {
		ApplyStrokeMode = Enum.ApplyStrokeMode.Border,
		Color = color,
		Thickness = thickness or 1,
		Transparency = transparency or 0,
	}, parent)
end

-- Two-generation cache (avoids full cold-start spike on eviction)
local _textHCur, _textHPrev, _textHCount = {}, {}, 0
local _textWCur, _textWPrev, _textWCount = {}, {}, 0
local TEXT_CACHE_HALF = 1024

local function measureTextH(text, size, font, width)
	if not text or text == "" then return 14 end
	local w = math.max(40, math.floor(width))
	local key = tostring(font) .. "|" .. tostring(size) .. "|" .. tostring(w) .. "|" .. text
	local cached = _textHCur[key]
	if cached then return cached end
	cached = _textHPrev[key]
	if cached then
		_textHCur[key] = cached
		_textHCount = _textHCount + 1
		return cached
	end
	local h
	local ok, bounds = pcall(function()
		return TextService:GetTextSize(text, size, font, Vector2.new(w, 2000))
	end)
	if ok and bounds then
		h = math.max(14, math.ceil(bounds.Y))
	else
		local approxLines = math.max(1, math.ceil(#text * (size * 0.55) / w))
		h = approxLines * (size + 3)
	end
	if _textHCount >= TEXT_CACHE_HALF then
		_textHPrev = _textHCur
		_textHCur = {}
		_textHCount = 0
	end
	_textHCur[key] = h
	_textHCount = _textHCount + 1
	return h
end

local function measureTextW(text, size, font)
	if not text or text == "" then return 0 end
	local key = tostring(font) .. "|" .. tostring(size) .. "|" .. text
	local cached = _textWCur[key]
	if cached then return cached end
	cached = _textWPrev[key]
	if cached then
		_textWCur[key] = cached
		_textWCount = _textWCount + 1
		return cached
	end
	local w
	local ok, bounds = pcall(function()
		return TextService:GetTextSize(text, size, font, Vector2.new(1000, 100))
	end)
	if ok and bounds then
		w = math.ceil(bounds.X)
	else
		w = math.ceil(#text * size * 0.58)
	end
	if _textWCount >= TEXT_CACHE_HALF then
		_textWPrev = _textWCur
		_textWCur = {}
		_textWCount = 0
	end
	_textWCur[key] = w
	_textWCount = _textWCount + 1
	return w
end

local function getViewport()
	local cam = workspace.CurrentCamera
	return cam and cam.ViewportSize or Vector2.new(1280, 720)
end

local function resolveGuiParent()
	if type(gethui) == "function" then
		local ok, hui = pcall(gethui)
		if ok and hui then return hui end
	end
	local okCg, cg = pcall(function() return game:GetService("CoreGui") end)
	if okCg and cg and pcall(function() return cg:GetFullName() end) then
		return cg
	end
	local lp = Players.LocalPlayer
	return lp and (lp:FindFirstChildOfClass("PlayerGui") or lp:WaitForChild("PlayerGui", 10))
end

local function formatNumber(val, step)
	if step and step < 1 then
		local s = tostring(step)
		local dot = s:find("%.")
		local dec = dot and (#s - dot) or 0
		return string.format("%." .. tostring(dec) .. "f", val)
	end
	return tostring(round(val))
end

local function snapStep(val, minV, maxV, step)
	local s = (step and step > 0) and step or 1
	return clamp(minV + round((val - minV) / s) * s, minV, maxV)
end

local function isPointerDown(inp)
	if not inp or inp.UserInputState ~= Enum.UserInputState.Begin then
		return false
	end
	return inp.UserInputType == Enum.UserInputType.MouseButton1 or inp.UserInputType == Enum.UserInputType.Touch
end

local function isPointerMove(inp)
	return inp.UserInputType == Enum.UserInputType.MouseMovement or inp.UserInputType == Enum.UserInputType.Touch
end

-- ============================================================================
-- Presets
-- ============================================================================

MusagetUI.Presets = {
	Darker   = { Primary = Color3.fromRGB(16, 16, 18), Secondary = Color3.fromRGB(26, 26, 30), Accent = Color3.fromRGB(96, 205, 255) },
	Dark     = { Primary = Color3.fromRGB(26, 26, 30), Secondary = Color3.fromRGB(38, 38, 44), Accent = Color3.fromRGB(96, 205, 255) },
	Light    = { Primary = Color3.fromRGB(238, 240, 244), Secondary = Color3.fromRGB(252, 252, 254), Accent = Color3.fromRGB(0, 108, 196) },
	Slate    = { Primary = Color3.fromRGB(20, 24, 30), Secondary = Color3.fromRGB(30, 36, 44), Accent = Color3.fromRGB(120, 180, 255) },
	Amethyst = { Primary = Color3.fromRGB(20, 16, 28), Secondary = Color3.fromRGB(32, 26, 44), Accent = Color3.fromRGB(170, 115, 255) },
	Aqua     = { Primary = Color3.fromRGB(14, 24, 28), Secondary = Color3.fromRGB(24, 38, 44), Accent = Color3.fromRGB(64, 220, 220) },
	Rose     = { Primary = Color3.fromRGB(26, 18, 22), Secondary = Color3.fromRGB(38, 26, 32), Accent = Color3.fromRGB(255, 110, 155) },
	Mono     = { Primary = Color3.fromRGB(14, 14, 14), Secondary = Color3.fromRGB(24, 24, 24), Accent = Color3.fromRGB(220, 220, 220) },
}
MusagetUI.ThemeNames = { "Darker", "Dark", "Light", "Slate", "Amethyst", "Aqua", "Rose", "Mono" }

MusagetUI.Fonts = {
	RobotoMono = Enum.Font.RobotoMono, Roboto = Enum.Font.Roboto, Gotham = Enum.Font.Gotham,
	GothamBold = Enum.Font.GothamBold, SourceSans = Enum.Font.SourceSans, SourceSansBold = Enum.Font.SourceSansBold,
	Montserrat = Enum.Font.Montserrat, Nunito = Enum.Font.Nunito, Ubuntu = Enum.Font.Ubuntu,
	Code = Enum.Font.Code, Oswald = Enum.Font.Oswald, Jura = Enum.Font.Jura,
	Sarpanch = Enum.Font.Sarpanch, Michroma = Enum.Font.Michroma, SpecialElite = Enum.Font.SpecialElite,
	Fantasy = Enum.Font.Fantasy, SciFi = Enum.Font.SciFi, Arcade = Enum.Font.Arcade, Arial = Enum.Font.Arial,
}
MusagetUI.FontNames = {
	"RobotoMono", "Roboto", "Gotham", "GothamBold", "SourceSans", "SourceSansBold",
	"Montserrat", "Nunito", "Ubuntu", "Code", "Oswald", "Jura", "Sarpanch",
	"Michroma", "SpecialElite", "Fantasy", "SciFi", "Arcade", "Arial",
}

local RECT_64 = Vector2.new(64, 64)
local SHEET_A = "rbxassetid://124334518624683"
local SHEET_B = "rbxassetid://113826256227095"
local SHEET_C = "rbxassetid://129900432084566"
local SHEET_J = "rbxassetid://139123669104105"
local SHEET_K = "rbxassetid://83798598825627"
local SHEET_L = "rbxassetid://93555120675964"

MusagetUI.Icons = {
	home          = { Image = SHEET_C, ImageRectOffset = Vector2.new(448, 960), ImageRectSize = RECT_64 },
	house         = { Image = SHEET_C, ImageRectOffset = Vector2.new(448, 960), ImageRectSize = RECT_64 },
	star          = { Image = SHEET_K, ImageRectOffset = Vector2.new(640, 640), ImageRectSize = RECT_64 },
	star_off      = { Image = SHEET_K, ImageRectOffset = Vector2.new(640, 640), ImageRectSize = RECT_64 },
	skull         = { Image = SHEET_K, ImageRectOffset = Vector2.new(896, 256), ImageRectSize = RECT_64 },
	eye           = { Image = SHEET_C, ImageRectOffset = Vector2.new(384, 64),  ImageRectSize = RECT_64 },
	zap           = { Image = SHEET_L, ImageRectOffset = Vector2.new(320, 448), ImageRectSize = RECT_64 },
	box           = { Image = SHEET_A, ImageRectOffset = Vector2.new(256, 832), ImageRectSize = RECT_64 },
	play          = { Image = SHEET_J, ImageRectOffset = Vector2.new(384, 640), ImageRectSize = RECT_64 },
	sparkles      = { Image = SHEET_K, ImageRectOffset = Vector2.new(0, 384),   ImageRectSize = RECT_64 },
	hammer        = { Image = SHEET_C, ImageRectOffset = Vector2.new(896, 768), ImageRectSize = RECT_64 },
	crosshair     = { Image = SHEET_B, ImageRectOffset = Vector2.new(0, 832),   ImageRectSize = RECT_64 },
	shield        = { Image = SHEET_K, ImageRectOffset = Vector2.new(384, 192), ImageRectSize = RECT_64 },
	settings      = { Image = SHEET_K, ImageRectOffset = Vector2.new(384, 128), ImageRectSize = RECT_64 },
	search        = { Image = SHEET_K, ImageRectOffset = Vector2.new(640, 64),  ImageRectSize = RECT_64 },
	close         = { Image = "rbxassetid://9886659671" },
	minus         = { Image = "rbxassetid://9886659276" },
	max           = { Image = "rbxassetid://9886659406" },
	restore       = { Image = "rbxassetid://9886659001" },
	plus          = { Image = "rbxassetid://9886659001" },
	x             = { Image = SHEET_L, ImageRectOffset = Vector2.new(128, 448), ImageRectSize = RECT_64 },
	chevron_right = { Image = SHEET_B, ImageRectOffset = Vector2.new(448, 192), ImageRectSize = RECT_64 },
	chevron_down  = { Image = SHEET_B, ImageRectOffset = Vector2.new(192, 192), ImageRectSize = RECT_64 },
	chevron_up    = { Image = SHEET_B, ImageRectOffset = Vector2.new(512, 192), ImageRectSize = RECT_64 },
	circle        = { Image = SHEET_B, ImageRectOffset = Vector2.new(960, 384), ImageRectSize = RECT_64 },
	check         = { Image = SHEET_B, ImageRectOffset = Vector2.new(0, 192),   ImageRectSize = RECT_64 },
}

local HUE_SEQUENCE = ColorSequence.new({
	ColorSequenceKeypoint.new(0, Color3.fromRGB(255, 0, 0)),
	ColorSequenceKeypoint.new(1 / 6, Color3.fromRGB(255, 255, 0)),
	ColorSequenceKeypoint.new(2 / 6, Color3.fromRGB(0, 255, 0)),
	ColorSequenceKeypoint.new(3 / 6, Color3.fromRGB(0, 255, 255)),
	ColorSequenceKeypoint.new(4 / 6, Color3.fromRGB(0, 0, 255)),
	ColorSequenceKeypoint.new(5 / 6, Color3.fromRGB(255, 0, 255)),
	ColorSequenceKeypoint.new(1, Color3.fromRGB(255, 0, 0)),
})

-- ============================================================================
-- Constructor
-- ============================================================================

function MusagetUI.new(opts)
	opts = opts or {}
	local preset = MusagetUI.Presets[opts.Theme] or MusagetUI.Presets.Darker
	local initColors = opts.Colors or {}
	local initText = typeof(initColors.Text) == "Color3" and initColors.Text or nil
	local palette = derivePalette(
		initColors.Primary or preset.Primary,
		initColors.Secondary or preset.Secondary,
		initColors.Accent or preset.Accent,
		opts.Transparency or 0,
		initText
	)
	local initFont = MusagetUI.Fonts[opts.Font] or (typeof(opts.Font) == "EnumItem" and opts.Font) or Enum.Font.RobotoMono

	local lib = {
		Version = MusagetUI.Version,
		ThemeName = opts.Theme or "Darker",
		Palette = palette,
		_customText = initText,
		Font = initFont,
		FontName = (type(opts.Font) == "string" and MusagetUI.Fonts[opts.Font] and opts.Font) or "RobotoMono",
		Destroyed = false,
		NotifyScale = clamp(tonumber(opts.NotifyScale) or 1, 0.6, 1.6),
		Favorites = {},
		FavoriteSet = {},
		Hotkeys = {},
		FloatingHotkeys = {},
		FloatingEnabled = {},
		DropdownLayout = nil,
		DropdownFavorites = {},
		HideHotkeys = opts.HideHotkeys == true,
		FeatureRegistry = {},
		FeatureOrder = {},
		TotalFeatures = 0,
		LoadedFeatures = 0,
		OnFavoriteChange = opts.OnFavoriteChange,
		OnHotkeyChange = opts.OnHotkeyChange,
		OnFloatingHotkeyChange = opts.OnFloatingHotkeyChange,
		OnFloatingEnabledChange = opts.OnFloatingEnabledChange,
		OnDropdownLayoutChange = opts.OnDropdownLayoutChange,
		OnDropdownFavoriteChange = opts.OnDropdownFavoriteChange,
		OnThemeChange = opts.OnThemeChange,
		OnFontChange = opts.OnFontChange,
		_conns = {},
		_themeRegs = {},    -- global (non-tab) theme entries
		_themeCbs = {},     -- global (non-tab) theme callbacks
		_fontRegs = {},     -- global (non-tab) font entries
		_regOwner = nil,    -- active scope table while building a control
		_regTab = nil,      -- active tab scope while building tab controls
		_hotkeyByKey = {},  -- reverse map [keyName] = { [id] = true } (O(1) lookup)
		_hotkeyIds = {},    -- compact array of bound feature IDs for overlay
		_autoIds = {},      -- collision counter for auto-generated element IDs
		_toasts = {},       -- map [frame] = UIScale (instant cleanup on close)
		_activeDrag = nil,  -- SINGLE global active pointer drag state
		_gestureConn = nil, -- SINGLE RenderStepped active ONLY while _activeDrag ~= nil
		_movedInputs = setmetatable({}, { __mode = "k" }), -- tracks Touch objects already moving before entering a control
		_lastModalDragEnd = 0,
		_modal = nil,
		_window = nil,
		_favTab = nil,
		_favSection = nil,
		_favControls = {},
		_floatingCards = {},
		_listeningBind = nil,
	}

	if type(opts.Favorites) == "table" then
		for _, id in ipairs(opts.Favorites) do
			if type(id) == "string" and not lib.FavoriteSet[id] then
				lib.FavoriteSet[id] = true
				table.insert(lib.Favorites, id)
			end
		end
	end
	if type(opts.Hotkeys) == "table" then
		for id, key in pairs(opts.Hotkeys) do
			if type(id) == "string" and type(key) == "string" and key ~= "" then
				lib.Hotkeys[id] = key
				table.insert(lib._hotkeyIds, id)
				local bucket = lib._hotkeyByKey[key]
				if not bucket then
					bucket = {}
					lib._hotkeyByKey[key] = bucket
				end
				bucket[id] = true
			end
		end
	end

	if type(opts.FloatingHotkeys) == "table" then
		for id, layout in pairs(opts.FloatingHotkeys) do
			if type(id) == "string" and type(layout) == "table" then
				lib.FloatingHotkeys[id] = {
					x = tonumber(layout.x),
					y = tonumber(layout.y),
					w = tonumber(layout.w),
					h = tonumber(layout.h),
				}
			end
		end
	end

	if type(opts.FloatingEnabled) == "table" then
		for id, en in pairs(opts.FloatingEnabled) do
			if type(id) == "string" and en == true then
				lib.FloatingEnabled[id] = true
			end
		end
	end

	if type(opts.DropdownLayout) == "table" then
		lib.DropdownLayout = {
			x = tonumber(opts.DropdownLayout.x),
			y = tonumber(opts.DropdownLayout.y),
			w = tonumber(opts.DropdownLayout.w),
			h = tonumber(opts.DropdownLayout.h),
		}
	end

	if type(opts.DropdownFavorites) == "table" then
		for fk, tbl in pairs(opts.DropdownFavorites) do
			if type(fk) == "string" and type(tbl) == "table" then
				local bucket = {}
				for k, v in pairs(tbl) do
					if type(k) == "string" and v == true then
						bucket[k] = true
					elseif type(k) == "number" and type(v) == "string" then
						bucket[v] = true
					end
				end
				lib.DropdownFavorites[fk] = bucket
			end
		end
	end

	local parent = resolveGuiParent()
	local guiName = opts.GuiName or "MusagetUI_Root"
	local instRegistry = getInstanceRegistry()
	local previousLib = instRegistry[guiName]
	if previousLib and previousLib ~= lib and type(previousLib.Destroy) == "function" then
		pcall(previousLib.Destroy, previousLib)
	end
	instRegistry[guiName] = lib
	lib._guiName = guiName

	if parent then
		local old = parent:FindFirstChild(guiName)
		if old then pcall(function() old:Destroy() end) end
		local oldHk = parent:FindFirstChild(guiName .. "_Hotkeys")
		if oldHk then pcall(function() oldHk:Destroy() end) end
		local oldFhk = parent:FindFirstChild(guiName .. "_FloatingHotkeys")
		if oldFhk then pcall(function() oldFhk:Destroy() end) end
	end

	local screenGui = make("ScreenGui", {
		Name = guiName,
		ResetOnSpawn = false,
		IgnoreGuiInset = true,
		ZIndexBehavior = Enum.ZIndexBehavior.Sibling,
		DisplayOrder = opts.DisplayOrder or 100,
	}, parent)
	pcall(function() screenGui.ScreenInsets = Enum.ScreenInsets.None end)
	lib.GUI = screenGui

	function lib:_track(conn)
		if conn then table.insert(self._conns, conn) end
		return conn
	end

	-- ------------------------------------------------------------------------
	-- Single Global Drag Engine (deadzone, axis intent, zero stuck drags)
	-- ------------------------------------------------------------------------

	function lib:_stopDrag(cancelled)
		local drag = self._activeDrag
		if not drag then return end
		self._activeDrag = nil
		if self._gestureConn then
			self._gestureConn:Disconnect()
			self._gestureConn = nil
		end
		if drag.scrollRef then
			pcall(function() drag.scrollRef.ScrollingEnabled = true end)
		end
		if drag.isModalBar and drag.started then
			self._lastModalDragEnd = os.clock()
		end
		if cancelled then
			if drag.onCancel then pcall(drag.onCancel, drag.lastPos) end
		elseif drag.onEnd then
			pcall(drag.onEnd, drag.lastPos, drag.started)
		end
	end

	function lib:_beginDrag(startInp, optsDrag)
		-- Reject synthetic mid-swipe entries (Change state or already-moving Touch pointer)
		if not startInp or startInp.UserInputState ~= Enum.UserInputState.Begin then
			return false
		end
		if startInp.UserInputType == Enum.UserInputType.Touch and self._movedInputs[startInp] then
			return false
		end
		if self._activeDrag then self:_stopDrag(true) end
		local dz = tonumber(optsDrag.deadzone) or 0
		local drag = {
			input = startInp,
			isTouch = startInp.UserInputType == Enum.UserInputType.Touch,
			startPos = startInp.Position,
			lastPos = startInp.Position,
			deadzone = dz,
			axis = optsDrag.axis, -- nil | "x"
			started = (dz <= 0 and optsDrag.axis ~= "x"),
			dirty = false,
			scrollRef = optsDrag.scrollRef,
			isModalBar = optsDrag.isModalBar == true,
			onStart = optsDrag.onStart,
			onMove = optsDrag.onMove,
			onEnd = optsDrag.onEnd,
			onCancel = optsDrag.onCancel,
		}
		self._activeDrag = drag
		if drag.started then
			if drag.scrollRef then pcall(function() drag.scrollRef.ScrollingEnabled = false end) end
			if drag.onStart then pcall(drag.onStart, drag.startPos) end
			if optsDrag.immediate ~= false and drag.onMove then
				pcall(drag.onMove, drag.lastPos, drag.startPos)
			end
		end
		if not self._gestureConn then
			self._gestureConn = RunService.RenderStepped:Connect(function()
				local d = self._activeDrag
				if not d then
					if self._gestureConn then
						self._gestureConn:Disconnect()
						self._gestureConn = nil
					end
					return
				end
				-- Watchdog: prevents stuck drags on mobile/focus loss/modal close
				local st = d.input and d.input.UserInputState
				if st == Enum.UserInputState.End or st == Enum.UserInputState.Cancel then
					self:_stopDrag(st == Enum.UserInputState.Cancel)
					return
				end
				if not d.dirty then return end
				d.dirty = false
				local dx = d.lastPos.X - d.startPos.X
				local dy = d.lastPos.Y - d.startPos.Y
				if not d.started then
					local adx, ady = math.abs(dx), math.abs(dy)
					if d.axis == "x" then
						local thr = math.max(4, d.deadzone)
						if ady >= thr and ady > adx * 1.15 then
							-- Vertical scroll intent: abort slider/bar drag cleanly
							self:_stopDrag(true)
							return
						end
						if adx >= thr and adx >= ady * 1.15 then
							d.started = true
							if d.scrollRef then pcall(function() d.scrollRef.ScrollingEnabled = false end) end
							if d.onStart then pcall(d.onStart, d.lastPos) end
						else
							return
						end
					else
						if math.sqrt(dx * dx + dy * dy) >= d.deadzone then
							d.started = true
							if d.scrollRef then pcall(function() d.scrollRef.ScrollingEnabled = false end) end
							if d.onStart then pcall(d.onStart, d.lastPos) end
						else
							return
						end
					end
				end
				if d.onMove then
					pcall(d.onMove, d.lastPos, d.startPos)
				end
			end)
		end
		return true
	end

	lib:_track(UserInputService.InputChanged:Connect(function(inp)
		-- Record any Touch that actually moved significantly before entering a control
		if inp.UserInputType == Enum.UserInputType.Touch then
			local d = lib._activeDrag
			if (not d or inp ~= d.input) and inp.Delta and inp.Delta.Magnitude >= 4 then
				lib._movedInputs[inp] = true
			end
		end
		local d = lib._activeDrag
		if not d or not isPointerMove(inp) then return end
		if d.isTouch and inp ~= d.input then return end
		d.lastPos = inp.Position
		d.dirty = true
	end))

	lib:_track(UserInputService.InputEnded:Connect(function(inp)
		if inp.UserInputType == Enum.UserInputType.Touch then
			lib._movedInputs[inp] = nil
		end
		local d = lib._activeDrag
		if not d then return end
		if d.isTouch then
			if inp == d.input then lib:_stopDrag(false) end
		elseif inp.UserInputType == Enum.UserInputType.MouseButton1 then
			lib:_stopDrag(false)
		end
	end))

	lib:_track(UserInputService.WindowFocusReleased:Connect(function()
		table.clear(lib._movedInputs)
		if lib._activeDrag then lib:_stopDrag(true) end
	end))

	-- ------------------------------------------------------------------------
	-- Flat Theme & Font Registries (zero GetDescendants / DescendantAdded)
	-- ------------------------------------------------------------------------

	function lib:_applyThemeEntry(e)
		local obj = e.obj
		if not obj or not obj.Parent then return end
		local p = self.Palette
		if e.prop == "BackgroundTransparency" then
			local base = e.alpha or 0
			obj.BackgroundTransparency = clamp(base + p.Transparency * (1 - base), 0, 0.96)
			return
		end
		local col = p[e.token]
		if col then obj[e.prop] = col end
	end

	function lib:_withOwner(owner, tabScope, fn)
		local prevOwner = self._regOwner
		local prevTab = self._regTab
		self._regOwner = owner
		self._regTab = tabScope
		local ok, res = pcall(fn)
		self._regOwner = prevOwner
		self._regTab = prevTab
		if not ok then
			self:_releaseOwner(owner)
			error(res, 2)
		end
		return res
	end

	function lib:_regTheme(obj, prop, token, alpha)
		local e = { obj = obj, prop = prop, token = token, alpha = alpha }
		local bucket = (self._regTab and self._regTab._themeRegs) or self._themeRegs
		bucket[e] = true
		if self._regOwner then
			table.insert(self._regOwner.t, e)
		end
		self:_applyThemeEntry(e)
		return obj
	end

	function lib:_regThemeCb(guardObj, fn)
		local e = { guard = guardObj, fn = fn }
		local bucket = (self._regTab and self._regTab._themeCbs) or self._themeCbs
		bucket[e] = true
		if self._regOwner then
			table.insert(self._regOwner.c, e)
		end
	end

	function lib:_regFont(obj)
		local bucket = (self._regTab and self._regTab._fontRegs) or self._fontRegs
		bucket[obj] = true
		if self._regOwner then
			table.insert(self._regOwner.f, obj)
		end
		obj.Font = self.Font
		return obj
	end

	function lib:_newOwner(tabScope)
		return {
			t = {}, c = {}, f = {},
			tb = (tabScope and tabScope._themeRegs) or self._themeRegs,
			cb = (tabScope and tabScope._themeCbs) or self._themeCbs,
			fb = (tabScope and tabScope._fontRegs) or self._fontRegs,
		}
	end

	function lib:_releaseOwner(owner)
		if not owner then return end
		local t, c, f = owner.t, owner.c, owner.f
		local tb, cb, fb = owner.tb or self._themeRegs, owner.cb or self._themeCbs, owner.fb or self._fontRegs
		for i = 1, #t do tb[t[i]] = nil end
		for i = 1, #c do cb[c[i]] = nil end
		for i = 1, #f do fb[f[i]] = nil end
	end

	function lib:_getIcon(name)
		local v = MusagetUI.Icons[name]
		if type(v) == "table" and type(v.Image) == "string" then
			return v
		elseif type(v) == "string" and v ~= "" then
			return { Image = v, ImageRectOffset = Vector2.zero, ImageRectSize = Vector2.zero }
		end
		return nil
	end

	function lib:_setIcon(imgObj, name)
		if not imgObj then return end
		local ic = self:_getIcon(name)
		if ic then
			imgObj.Image = ic.Image
			imgObj.ImageRectOffset = ic.ImageRectOffset or Vector2.zero
			imgObj.ImageRectSize = ic.ImageRectSize or Vector2.zero
		else
			imgObj.Image = ""
			imgObj.ImageRectOffset = Vector2.zero
			imgObj.ImageRectSize = Vector2.zero
		end
	end

	function lib:_makeIcon(name, props, parentObj)
		local img = make("ImageLabel", {
			BackgroundTransparency = 1,
			BorderSizePixel = 0,
			ScaleType = Enum.ScaleType.Fit,
		}, parentObj)
		if props then
			for k, v in pairs(props) do
				img[k] = v
			end
		end
		self:_setIcon(img, name)
		return img
	end

	function lib:RegisterIcon(name, value)
		if type(name) ~= "string" then return end
		if type(value) == "table" and type(value.Image) == "string" then
			MusagetUI.Icons[name] = {
				Image = value.Image,
				ImageRectOffset = value.ImageRectOffset or Vector2.zero,
				ImageRectSize = value.ImageRectSize or Vector2.zero,
			}
		elseif type(value) == "string" and value ~= "" then
			MusagetUI.Icons[name] = { Image = value }
		end
	end

	function lib:_flushThemeBucket(regs, cbs)
		for e in pairs(regs) do
			if e.obj and e.obj.Parent then
				self:_applyThemeEntry(e)
			else
				regs[e] = nil
			end
		end
		for entry in pairs(cbs) do
			if entry.guard and entry.guard.Parent then
				pcall(entry.fn)
			else
				cbs[entry] = nil
			end
		end
	end

	function lib:_flushFontBucket(regs)
		local f = self.Font
		for obj in pairs(regs) do
			if obj and obj.Parent then
				obj.Font = f
			else
				regs[obj] = nil
			end
		end
	end

	function lib:_flushTheme()
		self:_flushThemeBucket(self._themeRegs, self._themeCbs)
		local win = self._window
		if win then
			for _, t in ipairs(win.Tabs) do
				if t == win.ActiveTab then
					t._themeDirty = false
					self:_flushThemeBucket(t._themeRegs, t._themeCbs)
				elseif t._materialized or t._matRunning then
					t._themeDirty = true
				end
			end
			if win._refreshTabColors then
				win:_refreshTabColors()
			end
		end
	end

	function lib:_flushFont()
		self:_flushFontBucket(self._fontRegs)
		local win = self._window
		if win then
			for _, t in ipairs(win.Tabs) do
				if t == win.ActiveTab then
					t._fontDirty = false
					self:_flushFontBucket(t._fontRegs)
				elseif t._materialized or t._matRunning then
					t._fontDirty = true
					t._lastColW = 0
				end
			end
			win:_refreshHeaderWidths()
			if win.ActiveTab then
				win.ActiveTab:_layoutAll(true)
			end
		end
	end

	function lib:GetColors()
		return {
			Primary = self.Palette.Primary,
			Secondary = self.Palette.Secondary,
			Accent = self.Palette.Accent,
			Text = self.Palette.Text,
			HasCustomText = self._customText ~= nil,
			Transparency = self.Palette.Transparency,
		}
	end

	function lib:_updatePalette(p, s, a, tr, themeName, customText)
		if customText == false then
			self._customText = nil
		elseif typeof(customText) == "Color3" then
			self._customText = customText
		end
		self.Palette = derivePalette(p, s, a, tr, self._customText)
		if themeName then self.ThemeName = themeName end
		self:_flushTheme()
		if type(self.OnThemeChange) == "function" then
			pcall(self.OnThemeChange, self:GetColors(), self.ThemeName)
		end
	end

	function lib:SetTheme(name)
		local pr = MusagetUI.Presets[name]
		if not pr then return false end
		if self.ThemeName == name and self._customText == nil then
			return true
		end
		self:_updatePalette(pr.Primary, pr.Secondary, pr.Accent, self.Palette.Transparency, name, false)
		return true
	end

	function lib:SetColors(tbl)
		if type(tbl) ~= "table" then return end
		local p = tbl.Primary or self.Palette.Primary
		local s = tbl.Secondary or self.Palette.Secondary
		local a = tbl.Accent or self.Palette.Accent
		local tr = tbl.Transparency ~= nil and clamp(tonumber(tbl.Transparency) or 0, 0, 0.85) or self.Palette.Transparency
		local tn = tbl.ThemeName or self.ThemeName
		local ct = tbl.Text == false and false or (typeof(tbl.Text) == "Color3" and tbl.Text or nil)
		local nextCT = ct == false and nil or (ct or self._customText)
		if p == self.Palette.Primary and s == self.Palette.Secondary and a == self.Palette.Accent
			and tr == self.Palette.Transparency and tn == self.ThemeName and nextCT == self._customText then
			return
		end
		self:_updatePalette(p, s, a, tr, tn, ct)
	end

	function lib:SetColor(slot, col)
		if slot == "Text" and col == nil then
			if self._customText == nil then return end
			self:_updatePalette(self.Palette.Primary, self.Palette.Secondary, self.Palette.Accent, self.Palette.Transparency, self.ThemeName, false)
			return
		end
		if typeof(col) ~= "Color3" then return end
		local p, s, a = self.Palette.Primary, self.Palette.Secondary, self.Palette.Accent
		local ct = nil
		if slot == "Primary" then
			if col == p then return end
			p = col
		elseif slot == "Secondary" then
			if col == s then return end
			s = col
		elseif slot == "Accent" then
			if col == a then return end
			a = col
		elseif slot == "Text" then
			if self._customText == col then return end
			ct = col
		else return end
		self:_updatePalette(p, s, a, self.Palette.Transparency, "Custom", ct)
	end

	function lib:SetTransparency(alpha)
		local tr = clamp(tonumber(alpha) or 0, 0, 0.85)
		if math.abs(tr - self.Palette.Transparency) < 0.001 then return end
		self:_updatePalette(self.Palette.Primary, self.Palette.Secondary, self.Palette.Accent, tr, self.ThemeName)
	end

	function lib:SetFont(fontOrName)
		local resolved, fname = nil, self.FontName
		if type(fontOrName) == "string" and MusagetUI.Fonts[fontOrName] then
			resolved = MusagetUI.Fonts[fontOrName]
			fname = fontOrName
		elseif typeof(fontOrName) == "EnumItem" and fontOrName.EnumType == Enum.Font then
			resolved = fontOrName
			fname = fontOrName.Name
		end
		if not resolved then return false end
		if self.Font == resolved and self.FontName == fname then
			return true
		end
		self.Font = resolved
		self.FontName = fname
		self:_flushFont()
		if type(self.OnFontChange) == "function" then
			pcall(self.OnFontChange, fname, resolved)
		end
		return true
	end

	-- ------------------------------------------------------------------------
	-- Feature Counter
	-- ------------------------------------------------------------------------

	function lib:GetFeatureCount()
		return self.LoadedFeatures, self.TotalFeatures
	end

	function lib:_bumpCounter(isLoaded)
		self.TotalFeatures = self.TotalFeatures + 1
		if isLoaded then self.LoadedFeatures = self.LoadedFeatures + 1 end
		if self._window then self._window:_updateCounter() end
	end

	function lib:_markFeatureLoaded()
		self.LoadedFeatures = self.LoadedFeatures + 1
		if self._window then self._window:_updateCounter() end
	end

	-- ------------------------------------------------------------------------
	-- Notifications (zero leak: removed from _toasts map on close)
	-- ------------------------------------------------------------------------

	local toastHolder = make("Frame", {
		Name = "MusagetToasts",
		AnchorPoint = Vector2.new(1, 1),
		Position = UDim2.new(1, -12, 1, -12),
		Size = UDim2.new(0, 260, 1, -24),
		BackgroundTransparency = 1,
		ZIndex = 400,
	}, screenGui)
	make("UIListLayout", {
		SortOrder = Enum.SortOrder.LayoutOrder,
		HorizontalAlignment = Enum.HorizontalAlignment.Right,
		VerticalAlignment = Enum.VerticalAlignment.Bottom,
		Padding = UDim.new(0, 5),
	}, toastHolder)
	local toastOrder = 0

	function lib:SetNotifyScale(scale)
		self.NotifyScale = clamp(tonumber(scale) or 1, 0.6, 1.6)
		for frame, sc in pairs(self._toasts) do
			if frame.Parent and sc.Parent then
				sc.Scale = self.NotifyScale
			else
				self._toasts[frame] = nil
			end
		end
	end

	function lib:Notify(cfg)
		if self.Destroyed then return nil end
		cfg = cfg or {}
		local nType = cfg.Type or "info"
		local barToken = nType == "ok" and "Ok" or (nType == "err" and "Err" or (nType == "warn" and "Warn" or "Accent"))
		local dur = tonumber(cfg.Duration) or 3.5

		toastOrder = toastOrder + 1
		local bodyText = cfg.Content and tostring(cfg.Content) or ""
		local bodyH = bodyText ~= "" and measureTextH(bodyText, 11, self.Font, 232) or 0
		local totalH = 26 + (bodyH > 0 and (bodyH + 2) or 0)

		local owner = self:_newOwner(nil)
		local frame, closed
		local function close()
			if closed then return end
			closed = true
			if frame then self._toasts[frame] = nil end
			self:_releaseOwner(owner)
			if frame and frame.Parent then frame:Destroy() end
		end

		self:_withOwner(owner, nil, function()
			frame = make("Frame", {
				Size = UDim2.new(1, 0, 0, totalH),
				BorderSizePixel = 0,
				LayoutOrder = toastOrder,
				ZIndex = 401,
			}, toastHolder)
			self:_regTheme(frame, "BackgroundColor3", "Primary")
			self:_regTheme(frame, "BackgroundTransparency", nil, 0.04)
			self:_regTheme(stroke(frame, self.Palette[barToken], 1, 0.2), "Color", barToken)

			local sc = make("UIScale", { Scale = self.NotifyScale }, frame)
			self._toasts[frame] = sc

			local bar = make("Frame", {
				Size = UDim2.new(0, 3, 1, 0),
				BorderSizePixel = 0,
				ZIndex = 402,
			}, frame)
			self:_regTheme(bar, "BackgroundColor3", barToken)

			local tLbl = make("TextLabel", {
				Size = UDim2.new(1, -14, 0, 14),
				Position = UDim2.fromOffset(9, 5),
				BackgroundTransparency = 1,
				Text = tostring(cfg.Title or MusagetUI.Name),
				TextSize = 12,
				TextXAlignment = Enum.TextXAlignment.Left,
				TextTruncate = Enum.TextTruncate.AtEnd,
				ZIndex = 403,
			}, frame)
			self:_regTheme(tLbl, "TextColor3", "HeaderText")
			self:_regFont(tLbl)

			if bodyText ~= "" then
				local bLbl = make("TextLabel", {
					Size = UDim2.new(1, -14, 0, bodyH),
					Position = UDim2.fromOffset(9, 21),
					BackgroundTransparency = 1,
					Text = bodyText,
					TextSize = 11,
					TextWrapped = true,
					TextXAlignment = Enum.TextXAlignment.Left,
					TextYAlignment = Enum.TextYAlignment.Top,
					ZIndex = 403,
				}, frame)
				self:_regTheme(bLbl, "TextColor3", "SubText")
				self:_regFont(bLbl)
			end
		end)

		if dur > 0 then task.delay(dur, close) end
		return { Close = close, Frame = frame }
	end

	-- ------------------------------------------------------------------------
	-- Modal Helper & Color Picker Dialog (uses global drag engine + dedupe)
	-- ------------------------------------------------------------------------

	function lib:CloseModal()
		if self._activeDrag and self._activeDrag.isModalBar then
			self:_stopDrag(true)
		end
		if self._modalOwner then
			self:_releaseOwner(self._modalOwner)
			self._modalOwner = nil
		end
		if self._modal then
			pcall(function() self._modal:Destroy() end)
			self._modal = nil
		end
	end

	function lib:OpenConfirm(cfg)
		cfg = cfg or {}
		self:CloseModal()
		local owner = self:_newOwner(nil)
		self._modalOwner = owner
		local okCf, errCf = pcall(self._withOwner, self, owner, nil, function()
			local vp = getViewport()
			local _, S = getDeviceProfile(vp)
			local function sc(n) return round(n * S) end
			local function scT(n) return round(n * math.min(S, 1.28)) end

			local backdrop = make("TextButton", {
				Name = "MusagetConfirmModal",
				Size = UDim2.fromScale(1, 1),
				BackgroundColor3 = Color3.new(0, 0, 0),
				BackgroundTransparency = 0.5,
				BorderSizePixel = 0,
				Text = "",
				AutoButtonColor = false,
				ZIndex = 520,
			}, screenGui)
			self._modal = backdrop

			local msg = tostring(cfg.Content or "Are you sure?")
			local w = clamp(sc(290), 240, vp.X - 24)
			local msgH = measureTextH(msg, scT(12), self.Font, w - 24)
			local hdrH = sc(28)
			local btnH = sc(28)
			local h = hdrH + msgH + btnH + sc(30)

			local box = make("Frame", {
				Size = UDim2.fromOffset(w, h),
				Position = UDim2.fromScale(0.5, 0.5),
				AnchorPoint = Vector2.new(0.5, 0.5),
				BorderSizePixel = 0,
				Active = true,
				ZIndex = 521,
			}, backdrop)
			self:_regTheme(box, "BackgroundColor3", "Primary")
			self:_regTheme(stroke(box, self.Palette.Accent, 1, 0), "Color", "Accent")

			local hdr = make("Frame", { Size = UDim2.new(1, 0, 0, hdrH), BorderSizePixel = 0, ZIndex = 522 }, box)
			self:_regTheme(hdr, "BackgroundColor3", "Secondary")

			local tLbl = make("TextLabel", {
				Size = UDim2.new(1, -20, 1, 0),
				Position = UDim2.fromOffset(10, 0),
				BackgroundTransparency = 1,
				Text = tostring(cfg.Title or "Confirm"),
				TextSize = scT(12),
				TextXAlignment = Enum.TextXAlignment.Left,
				TextTruncate = Enum.TextTruncate.AtEnd,
				ZIndex = 523,
			}, hdr)
			self:_regTheme(tLbl, "TextColor3", "HeaderText")
			self:_regFont(tLbl)

			local cLbl = make("TextLabel", {
				Size = UDim2.new(1, -24, 0, msgH),
				Position = UDim2.fromOffset(12, hdrH + sc(10)),
				BackgroundTransparency = 1,
				Text = msg,
				TextSize = scT(12),
				TextWrapped = true,
				TextXAlignment = Enum.TextXAlignment.Left,
				TextYAlignment = Enum.TextYAlignment.Top,
				ZIndex = 523,
			}, box)
			self:_regTheme(cLbl, "TextColor3", "Text")
			self:_regFont(cLbl)

			local yesBtn = make("TextButton", {
				Size = UDim2.new(0.5, -14, 0, btnH),
				Position = UDim2.new(0, 10, 1, -(btnH + 10)),
				BorderSizePixel = 0,
				Text = tostring(cfg.ConfirmText or "Yes"),
				TextSize = scT(12),
				AutoButtonColor = false,
				ZIndex = 523,
			}, box)
			self:_regTheme(yesBtn, "BackgroundColor3", cfg.Danger and "Err" or "Accent")
			yesBtn.TextColor3 = cfg.Danger and Color3.fromRGB(246, 246, 250) or self.Palette.AccentText
			self:_regFont(yesBtn)

			local noBtn = make("TextButton", {
				Size = UDim2.new(0.5, -14, 0, btnH),
				Position = UDim2.new(0.5, 4, 1, -(btnH + 10)),
				BorderSizePixel = 0,
				Text = tostring(cfg.CancelText or "Cancel"),
				TextSize = scT(12),
				AutoButtonColor = false,
				ZIndex = 523,
			}, box)
			self:_regTheme(noBtn, "BackgroundColor3", "Secondary")
			self:_regTheme(noBtn, "TextColor3", "Text")
			self:_regFont(noBtn)

			local function cancel()
				self:CloseModal()
				if type(cfg.OnCancel) == "function" then pcall(cfg.OnCancel) end
			end
			backdrop.MouseButton1Click:Connect(cancel)
			noBtn.MouseButton1Click:Connect(cancel)
			yesBtn.MouseButton1Click:Connect(function()
				self:CloseModal()
				if type(cfg.OnConfirm) == "function" then pcall(cfg.OnConfirm) end
			end)
		end)
		if not okCf then
			self:CloseModal()
			warn("[MusagetUI] Confirm modal error: " .. tostring(errCf))
		end
	end

	function lib:OpenColorPicker(cfg)
		cfg = cfg or {}
		self:CloseModal()

		local curColor = typeof(cfg.Color) == "Color3" and cfg.Color or self.Palette.Accent
		local hue, sat, val = curColor:ToHSV()
		local originalColor = curColor

		local owner = self:_newOwner(nil)
		self._modalOwner = owner
		local okCp, errCp = pcall(self._withOwner, self, owner, nil, function()

		local backdrop = make("TextButton", {
			Name = "MusagetColorModal",
			Size = UDim2.fromScale(1, 1),
			BackgroundColor3 = Color3.new(0, 0, 0),
			BackgroundTransparency = 0.5,
			BorderSizePixel = 0,
			Text = "",
			AutoButtonColor = false,
			ZIndex = 500,
		}, screenGui)
		self._modal = backdrop

		local vp = getViewport()
		local _, S = getDeviceProfile(vp)
		local function sc(n) return round(n * S) end
		local function scT(n) return round(n * math.min(S, 1.28)) end

		local hdrH = sc(28)
		local barH = sc(20)
		local w = clamp(sc(310), 250, vp.X - 24)
		local bodyTop = hdrH + sc(6)
		local boxH = bodyTop + sc(224) + sc(10)
		local box = make("Frame", {
			Size = UDim2.fromOffset(w, boxH),
			Position = UDim2.fromScale(0.5, 0.5),
			AnchorPoint = Vector2.new(0.5, 0.5),
			BorderSizePixel = 0,
			Active = true,
			ZIndex = 501,
		}, backdrop)
		self:_regTheme(box, "BackgroundColor3", "Primary")
		self:_regTheme(stroke(box, self.Palette.Accent, 1, 0), "Color", "Accent")

		backdrop.MouseButton1Click:Connect(function()
			if (os.clock() - (self._lastModalDragEnd or 0)) < 0.18 then return end
			if cfg.OnCancel then pcall(cfg.OnCancel, originalColor) end
			self:CloseModal()
		end)

		local hdr = make("Frame", { Size = UDim2.new(1, 0, 0, hdrH), BorderSizePixel = 0, ZIndex = 502 }, box)
		self:_regTheme(hdr, "BackgroundColor3", "Secondary")

		local titleLbl = make("TextLabel", {
			Size = UDim2.new(1, -(hdrH + 12), 1, 0),
			Position = UDim2.fromOffset(10, 0),
			BackgroundTransparency = 1,
			Text = tostring(cfg.Title or "Color Picker"),
			TextSize = scT(12),
			TextXAlignment = Enum.TextXAlignment.Left,
			TextTruncate = Enum.TextTruncate.AtEnd,
			ZIndex = 503,
		}, hdr)
		self:_regTheme(titleLbl, "TextColor3", "HeaderText")
		self:_regFont(titleLbl)

		local closeBtn = make("TextButton", {
			Size = UDim2.fromOffset(hdrH - 2, hdrH - 2),
			Position = UDim2.new(1, -(hdrH - 1), 0.5, 0),
			AnchorPoint = Vector2.new(0, 0.5),
			BackgroundTransparency = 1,
			Text = "",
			AutoButtonColor = false,
			ZIndex = 503,
		}, hdr)
		local closeIcon = self:_makeIcon("close", {
			Size = UDim2.fromOffset(sc(14), sc(14)),
			Position = UDim2.fromScale(0.5, 0.5),
			AnchorPoint = Vector2.new(0.5, 0.5),
			ZIndex = 504,
		}, closeBtn)
		self:_regTheme(closeIcon, "ImageColor3", "SubText")
		closeBtn.MouseButton1Click:Connect(function()
			if cfg.OnCancel then pcall(cfg.OnCancel, originalColor) end
			self:CloseModal()
		end)

		local body = make("Frame", {
			Size = UDim2.new(1, -20, 1, -(bodyTop + 6)),
			Position = UDim2.fromOffset(10, bodyTop),
			BackgroundTransparency = 1,
			ZIndex = 502,
		}, box)

		local prevH = sc(26)
		local preview = make("Frame", {
			Size = UDim2.fromOffset(sc(48), prevH),
			BorderSizePixel = 0,
			BackgroundColor3 = curColor,
			ZIndex = 503,
		}, body)

		local hexBox = make("TextBox", {
			Size = UDim2.new(1, -(sc(48) + 8), 0, prevH),
			Position = UDim2.fromOffset(sc(48) + 8, 0),
			BorderSizePixel = 0,
			Text = colorToHex(curColor),
			PlaceholderText = "#RRGGBB",
			ClearTextOnFocus = false,
			TextSize = scT(12),
			TextXAlignment = Enum.TextXAlignment.Center,
			ZIndex = 503,
		}, body)
		padTextBox(hexBox, 6)
		self:_regTheme(hexBox, "BackgroundColor3", "Input")
		self:_regTheme(hexBox, "TextColor3", "Text")
		self:_regTheme(hexBox, "PlaceholderColor3", "SubText")
		self:_regFont(hexBox)

		local function makeModalLabel(txt, y, right)
			local l = make("TextLabel", {
				Size = UDim2.new(0.5, 0, 0, sc(14)),
				Position = UDim2.new(right and 0.5 or 0, 0, 0, y),
				BackgroundTransparency = 1,
				Text = txt,
				TextSize = scT(11),
				TextXAlignment = right and Enum.TextXAlignment.Right or Enum.TextXAlignment.Left,
				ZIndex = 503,
			}, body)
			self:_regTheme(l, "TextColor3", right and "Text" or "SubText")
			self:_regFont(l)
			return l
		end

		local knobW = sc(12)
		local function makeBarKnob(parentBar, posFrac)
			-- Sharp square thumb matching toggle/window style + larger invisible touch target
			local k = make("Frame", {
				Size = UDim2.new(0, knobW, 1, 6),
				Position = UDim2.new(posFrac, 0, 0.5, 0),
				AnchorPoint = Vector2.new(0.5, 0.5),
				BackgroundColor3 = Color3.new(1, 1, 1),
				BorderSizePixel = 1,
				BorderColor3 = Color3.new(0, 0, 0),
				ZIndex = 505,
			}, parentBar)
			local hit = make("TextButton", {
				Size = UDim2.fromOffset(sc(30), barH + sc(16)),
				Position = UDim2.fromScale(0.5, 0.5),
				AnchorPoint = Vector2.new(0.5, 0.5),
				BackgroundTransparency = 1,
				Text = "",
				AutoButtonColor = false,
				ZIndex = 506,
			}, k)
			return k, hit
		end

		-- HUE (0..360°)
		makeModalLabel("HUE", sc(36), false)
		local hueValLbl = makeModalLabel(tostring(round(hue * 360)) .. "°", sc(36), true)
		local hueBar = make("TextButton", {
			Size = UDim2.new(1, 0, 0, barH),
			Position = UDim2.fromOffset(0, sc(52)),
			BackgroundColor3 = Color3.new(1, 1, 1),
			BorderSizePixel = 0, Text = "", AutoButtonColor = false, ZIndex = 503,
		}, body)
		make("UIGradient", { Color = HUE_SEQUENCE }, hueBar)
		local hueKnob, hueHit = makeBarKnob(hueBar, hue)

		-- SATURATION (0% gray .. 100% pure color)
		makeModalLabel("SATURATION", sc(82), false)
		local satValLbl = makeModalLabel(tostring(round(sat * 100)) .. "%", sc(82), true)
		local satBar = make("TextButton", {
			Size = UDim2.new(1, 0, 0, barH),
			Position = UDim2.fromOffset(0, sc(98)),
			BackgroundColor3 = Color3.new(1, 1, 1),
			BorderSizePixel = 0, Text = "", AutoButtonColor = false, ZIndex = 503,
		}, body)
		local satGrad = make("UIGradient", {
			Color = ColorSequence.new(Color3.fromHSV(hue, 0, val), Color3.fromHSV(hue, 1, val)),
		}, satBar)
		local satKnob, satHit = makeBarKnob(satBar, sat)

		-- BRIGHTNESS / VALUE (0% black .. 100% bright)
		makeModalLabel("BRIGHTNESS", sc(128), false)
		local valValLbl = makeModalLabel(tostring(round(val * 100)) .. "%", sc(128), true)
		local valBar = make("TextButton", {
			Size = UDim2.new(1, 0, 0, barH),
			Position = UDim2.fromOffset(0, sc(144)),
			BackgroundColor3 = Color3.new(1, 1, 1),
			BorderSizePixel = 0, Text = "", AutoButtonColor = false, ZIndex = 503,
		}, body)
		local valGrad = make("UIGradient", {
			Color = ColorSequence.new(Color3.new(0, 0, 0), Color3.fromHSV(hue, sat, 1)),
		}, valBar)
		local valKnob, valHit = makeBarKnob(valBar, val)

		local lastHex = colorToHex(curColor)
		local lastLiveHex = lastHex
		local lastLiveAt = 0
		local lastSatGradH, lastSatGradV = hue, val
		local lastValGradH, lastValGradS = hue, sat

		local function emitLive(forceNow)
			if type(cfg.OnLive) ~= "function" then return end
			if lastHex == lastLiveHex then return end
			local now = os.clock()
			if not forceNow and (now - lastLiveAt) < 0.065 then return end
			lastLiveAt = now
			lastLiveHex = lastHex
			pcall(cfg.OnLive, curColor, hue, val, sat)
		end

		local function syncGradients(forceGrad, changedCh)
			if forceGrad or changedCh == "h" or changedCh == "v" or changedCh == nil then
				if forceGrad or math.abs(hue - lastSatGradH) >= 0.008 or math.abs(val - lastSatGradV) >= 0.008 then
					lastSatGradH, lastSatGradV = hue, val
					satGrad.Color = ColorSequence.new(Color3.fromHSV(hue, 0, val), Color3.fromHSV(hue, 1, val))
				end
			end
			if forceGrad or changedCh == "h" or changedCh == "s" or changedCh == nil then
				if forceGrad or math.abs(hue - lastValGradH) >= 0.008 or math.abs(sat - lastValGradS) >= 0.008 then
					lastValGradH, lastValGradS = hue, sat
					valGrad.Color = ColorSequence.new(Color3.new(0, 0, 0), Color3.fromHSV(hue, sat, 1))
				end
			end
		end

		local function syncColorUI(fireLive, force, changedCh)
			local newCol = Color3.fromHSV(hue, sat, val)
			local newHex = colorToHex(newCol)
			curColor = newCol
			preview.BackgroundColor3 = curColor
			if changedCh == "h" or changedCh == nil or force then
				hueKnob.Position = UDim2.new(hue, 0, 0.5, 0)
				hueValLbl.Text = tostring(round(hue * 360)) .. "°"
			end
			if changedCh == "s" or changedCh == nil or force then
				satKnob.Position = UDim2.new(sat, 0, 0.5, 0)
				satValLbl.Text = tostring(round(sat * 100)) .. "%"
			end
			if changedCh == "v" or changedCh == nil or force then
				valKnob.Position = UDim2.new(val, 0, 0.5, 0)
				valValLbl.Text = tostring(round(val * 100)) .. "%"
			end
			syncGradients(force, changedCh)
			if newHex ~= lastHex or force then
				lastHex = newHex
				hexBox.Text = newHex
			end
			if fireLive then emitLive(force) end
		end

		local function bindBar(bar, hitBtn, channel)
			local function applyAt(pos)
				if not bar.Parent then return end
				local t = clamp((pos.X - bar.AbsolutePosition.X) / math.max(1, bar.AbsoluteSize.X), 0, 1)
				if channel == "h" then
					if math.abs(t - hue) < 0.002 then return end
					hue = t
				elseif channel == "s" then
					if math.abs(t - sat) < 0.002 then return end
					sat = t
				else
					if math.abs(t - val) < 0.002 then return end
					val = t
				end
				syncColorUI(true, false, channel)
			end
			local function startBarDrag(inp)
				if not isPointerDown(inp) then return end
				-- Direct immediate drag on ColorPicker modal (no axis abort, no scroll conflict!)
				self:_beginDrag(inp, {
					deadzone = 0,
					isModalBar = true,
					immediate = true,
					onMove = applyAt,
					onEnd = function()
						emitLive(true)
					end,
				})
			end
			hitBtn.InputBegan:Connect(startBarDrag)
			bar.InputBegan:Connect(startBarDrag)
		end
		bindBar(hueBar, hueHit, "h")
		bindBar(satBar, satHit, "s")
		bindBar(valBar, valHit, "v")

		hexBox.FocusLost:Connect(function()
			local parsed = hexToColor(hexBox.Text)
			if parsed then
				hue, sat, val = parsed:ToHSV()
				syncColorUI(true, true, nil)
			else
				hexBox.Text = lastHex
			end
		end)

		local btnH = sc(28)
		local applyBtn = make("TextButton", {
			Size = UDim2.new(0.5, -4, 0, btnH),
			Position = UDim2.new(0, 0, 1, -btnH),
			BorderSizePixel = 0,
			Text = tostring(cfg.ApplyText or "Apply"),
			TextSize = scT(12),
			AutoButtonColor = false,
			ZIndex = 503,
		}, body)
		self:_regTheme(applyBtn, "BackgroundColor3", "Accent")
		self:_regTheme(applyBtn, "TextColor3", "AccentText")
		self:_regFont(applyBtn)

		local cancelBtn = make("TextButton", {
			Size = UDim2.new(0.5, -4, 0, btnH),
			Position = UDim2.new(0.5, 4, 1, -btnH),
			BorderSizePixel = 0,
			Text = tostring(cfg.CancelText or "Cancel"),
			TextSize = scT(12),
			AutoButtonColor = false,
			ZIndex = 503,
		}, body)
		self:_regTheme(cancelBtn, "BackgroundColor3", "Secondary")
		self:_regTheme(cancelBtn, "TextColor3", "Text")
		self:_regFont(cancelBtn)

		applyBtn.MouseButton1Click:Connect(function()
			local chosen = curColor
			self:CloseModal()
			if type(cfg.OnApply) == "function" then pcall(cfg.OnApply, chosen, hue, val, sat) end
		end)
		cancelBtn.MouseButton1Click:Connect(function()
			self:CloseModal()
			if type(cfg.OnCancel) == "function" then pcall(cfg.OnCancel, originalColor) end
		end)
		end)
		if not okCp then
			self:CloseModal()
			warn("[MusagetUI] ColorPicker error: " .. tostring(errCp))
		end
	end

	-- ------------------------------------------------------------------------
	-- Virtualized Modal Dropdown Picker (fixed viewport pool, O(visible) rows!)
	-- ------------------------------------------------------------------------

	function lib:_openDropdownPicker(cfg)
		self:CloseModal()

		local options = cfg.Options or {}
		local multi = cfg.Multi == true
		local selected = cfg.Selected
		local searchable = cfg.Searchable ~= false and #options > 6
		local favKey = (type(cfg.FavKey) == "string" and cfg.FavKey ~= "") and cfg.FavKey or nil
		local favBucket = nil
		if favKey then
			favBucket = self.DropdownFavorites[favKey]
			if type(favBucket) ~= "table" then
				favBucket = {}
				self.DropdownFavorites[favKey] = favBucket
			end
		end

		local owner = self:_newOwner(nil)
		self._modalOwner = owner
		local okDd, errDd = pcall(self._withOwner, self, owner, nil, function()

		-- Precompute strings & lowercase cache once
		local labels = {}
		local lowers = {}
		for i = 1, #options do
			local s = tostring(options[i])
			labels[i] = s
			lowers[i] = s:lower()
		end

		local backdrop = make("TextButton", {
			Name = "MusagetDropdownModal",
			Size = UDim2.fromScale(1, 1),
			BackgroundColor3 = Color3.new(0, 0, 0),
			BackgroundTransparency = 0.5,
			BorderSizePixel = 0,
			Text = "",
			AutoButtonColor = false,
			ZIndex = 500,
		}, screenGui)
		self._modal = backdrop
		backdrop.MouseButton1Click:Connect(function()
			if (os.clock() - (self._lastModalDragEnd or 0)) < 0.18 then return end
			self:CloseModal()
		end)

		local vp = getViewport()
		local _, S = getDeviceProfile(vp)
		local function sc(n) return round(n * S) end
		local function scT(n) return round(n * math.min(S, 1.28)) end

		local hdrH = sc(28)
		local ROW_H = sc(25)
		local ROW_GAP = 2
		local ROW_STEP = ROW_H + ROW_GAP
		local minW = math.min(sc(220), math.max(180, vp.X - 24))
		local minH = math.min(sc(160), math.max(120, vp.Y - 36))
		local maxW = math.max(minW, vp.X - 16)
		local maxH = math.max(minH, vp.Y - 24)
		local defW = clamp(sc(310), minW, maxW)
		local defH = clamp(searchable and sc(340) or (hdrH + sc(18) + math.min(#options, 10) * ROW_STEP), minH, maxH)

		local saved = self.DropdownLayout
		local w = (saved and saved.w) and clamp(round(saved.w), minW, maxW) or defW
		local h = (saved and saved.h) and clamp(round(saved.h), minH, maxH) or defH
		local px = (saved and saved.x) and clamp(round(saved.x), 6, math.max(6, vp.X - w - 6)) or math.floor((vp.X - w) * 0.5)
		local py = (saved and saved.y) and clamp(round(saved.y), 6, math.max(6, vp.Y - h - 6)) or math.floor((vp.Y - h) * 0.5)

		local box = make("Frame", {
			Size = UDim2.fromOffset(w, h),
			Position = UDim2.fromOffset(px, py),
			AnchorPoint = Vector2.zero,
			BorderSizePixel = 0,
			Active = true,
			ZIndex = 501,
		}, backdrop)
		self:_regTheme(box, "BackgroundColor3", "Primary")
		self:_regTheme(stroke(box, self.Palette.Accent, 1, 0), "Color", "Accent")

		local function persistLayout()
			self.DropdownLayout = {
				x = box.Position.X.Offset,
				y = box.Position.Y.Offset,
				w = box.Size.X.Offset,
				h = box.Size.Y.Offset,
			}
			if type(self.OnDropdownLayoutChange) == "function" then
				pcall(self.OnDropdownLayoutChange, {
					x = self.DropdownLayout.x,
					y = self.DropdownLayout.y,
					w = self.DropdownLayout.w,
					h = self.DropdownLayout.h,
				})
			end
		end

		local hdr = make("Frame", { Size = UDim2.new(1, 0, 0, hdrH), BorderSizePixel = 0, Active = true, ZIndex = 502 }, box)
		self:_regTheme(hdr, "BackgroundColor3", "Secondary")

		local titleLbl = make("TextLabel", {
			Size = UDim2.new(1, -(hdrH + 12), 1, 0),
			Position = UDim2.fromOffset(10, 0),
			BackgroundTransparency = 1,
			Text = tostring(cfg.Title or "Select"),
			TextSize = scT(12),
			TextXAlignment = Enum.TextXAlignment.Left,
			TextTruncate = Enum.TextTruncate.AtEnd,
			ZIndex = 503,
		}, hdr)
		self:_regTheme(titleLbl, "TextColor3", "HeaderText")
		self:_regFont(titleLbl)

		local closeBtn = make("TextButton", {
			Size = UDim2.fromOffset(hdrH - 2, hdrH - 2),
			Position = UDim2.new(1, -(hdrH - 1), 0.5, 0),
			AnchorPoint = Vector2.new(0, 0.5),
			BackgroundTransparency = 1,
			Text = "",
			AutoButtonColor = false,
			ZIndex = 504,
		}, hdr)
		local closeIcon = self:_makeIcon("close", {
			Size = UDim2.fromOffset(sc(14), sc(14)),
			Position = UDim2.fromScale(0.5, 0.5),
			AnchorPoint = Vector2.new(0.5, 0.5),
			ZIndex = 505,
		}, closeBtn)
		self:_regTheme(closeIcon, "ImageColor3", "SubText")
		closeBtn.MouseButton1Click:Connect(function() self:CloseModal() end)

		hdr.InputBegan:Connect(function(inp)
			if inp.UserInputState ~= Enum.UserInputState.Begin then return end
			if inp.UserInputType ~= Enum.UserInputType.MouseButton1 and inp.UserInputType ~= Enum.UserInputType.Touch then return end
			local sx, sy = box.Position.X.Offset, box.Position.Y.Offset
			self:_beginDrag(inp, {
				deadzone = 4,
				isModalBar = true,
				immediate = false,
				onMove = function(pos, startMouse)
					if not box.Parent then return end
					local d = pos - startMouse
					local v2 = getViewport()
					local cw, ch = box.Size.X.Offset, box.Size.Y.Offset
					local nx = clamp(round(sx + d.X), 6, math.max(6, v2.X - cw - 6))
					local ny = clamp(round(sy + d.Y), 6, math.max(6, v2.Y - ch - 6))
					box.Position = UDim2.fromOffset(nx, ny)
				end,
				onEnd = function(_, started)
					if started and box.Parent then
						persistLayout()
					end
				end,
			})
		end)

		local topY = hdrH + sc(6)
		local searchBox = nil
		if searchable then
			local sbH = sc(25)
			searchBox = make("TextBox", {
				Size = UDim2.new(1, -16, 0, sbH),
				Position = UDim2.fromOffset(8, topY),
				BorderSizePixel = 0,
				Text = "",
				PlaceholderText = tostring(cfg.SearchPlaceholder or "Search..."),
				TextSize = scT(12),
				TextXAlignment = Enum.TextXAlignment.Left,
				ClearTextOnFocus = false,
				ZIndex = 503,
			}, box)
			padTextBox(searchBox, 6)
			self:_regTheme(searchBox, "BackgroundColor3", "Input")
			self:_regTheme(searchBox, "TextColor3", "Text")
			self:_regTheme(searchBox, "PlaceholderColor3", "SubText")
			self:_regFont(searchBox)
			topY = topY + sbH + 6
		end

		local listBottomPad = sc(14)
		local listFrame = make("ScrollingFrame", {
			Size = UDim2.new(1, -16, 1, -(topY + listBottomPad)),
			Position = UDim2.fromOffset(8, topY),
			BackgroundTransparency = 1,
			BorderSizePixel = 0,
			ScrollBarThickness = 3,
			CanvasSize = UDim2.new(0, 0, 0, 0),
			ScrollingDirection = Enum.ScrollingDirection.Y,
			ZIndex = 502,
		}, box)
		self:_regTheme(listFrame, "ScrollBarImageColor3", "Accent")

		local filteredIdx = {}
		local pool = {}
		local starW = favKey and sc(24) or 0
		local filterRows -- forward decl

		local function isSelected(val)
			if multi and type(selected) == "table" then return selected[val] == true end
			return selected == val
		end

		local function stylePoolRow(entry, active, isFav)
			entry.row.BackgroundColor3 = active and self.Palette.Accent or self.Palette.Secondary
			entry.btn.TextColor3 = active and self.Palette.AccentText or self.Palette.Text
			if entry.starImg then
				if isFav then
					entry.starImg.ImageColor3 = active and self.Palette.AccentText or self.Palette.Accent
					entry.starImg.ImageTransparency = 0
				else
					entry.starImg.ImageColor3 = active and self.Palette.AccentText or self.Palette.SubText
					entry.starImg.ImageTransparency = 0.45
				end
			end
		end

		local function ensurePoolSize(targetCount)
			for slot = #pool + 1, targetCount do
				local row = make("Frame", {
					Size = UDim2.new(1, -4, 0, ROW_H),
					BorderSizePixel = 0,
					Visible = false,
					ZIndex = 503,
				}, listFrame)
				local btn = make("TextButton", {
					Size = UDim2.new(1, -starW, 1, 0),
					BackgroundTransparency = 1,
					BorderSizePixel = 0,
					Text = "",
					TextSize = scT(12),
					TextXAlignment = Enum.TextXAlignment.Left,
					TextTruncate = Enum.TextTruncate.AtEnd,
					AutoButtonColor = false,
					ZIndex = 504,
				}, row)
				btn.Font = self.Font
				local starBtn, starImg = nil, nil
				local entry = { row = row, btn = btn, starImg = nil, optIdx = 0 }
				if favKey then
					starBtn = make("TextButton", {
						Size = UDim2.fromOffset(starW, ROW_H),
						Position = UDim2.new(1, -starW, 0, 0),
						BackgroundTransparency = 1,
						BorderSizePixel = 0,
						Text = "",
						AutoButtonColor = false,
						ZIndex = 505,
					}, row)
					starImg = self:_makeIcon("star", {
						Size = UDim2.fromOffset(sc(13), sc(13)),
						Position = UDim2.fromScale(0.5, 0.5),
						AnchorPoint = Vector2.new(0.5, 0.5),
						ZIndex = 506,
					}, starBtn)
					entry.starImg = starImg
					starBtn.MouseButton1Click:Connect(function()
						local lbl = labels[entry.optIdx]
						if not lbl or entry.optIdx == 0 then return end
						if favBucket[lbl] then
							favBucket[lbl] = nil
						else
							favBucket[lbl] = true
						end
						if type(self.OnDropdownFavoriteChange) == "function" then
							pcall(self.OnDropdownFavoriteChange, favKey, favBucket, self.DropdownFavorites)
						end
						filterRows(searchBox and searchBox.Text or "", true)
					end)
				end
				pool[slot] = entry
				btn.MouseButton1Click:Connect(function()
					local item = options[entry.optIdx]
					if item == nil then return end
					if multi then
						if type(selected) ~= "table" then selected = {} end
						selected[item] = not selected[item] or nil
						stylePoolRow(entry, selected[item] == true, favBucket and favBucket[labels[entry.optIdx]] == true)
						if cfg.OnSelect then pcall(cfg.OnSelect, selected) end
					else
						selected = item
						if cfg.OnSelect then pcall(cfg.OnSelect, item) end
						self:CloseModal()
					end
				end)
			end
		end

		local lastFirst = -1
		local function renderVisible(force)
			local listH = math.max(ROW_STEP, box.Size.Y.Offset - (topY + listBottomPad))
			local needSlots = math.max(1, math.ceil(listH / ROW_STEP) + 2)
			if needSlots > #pool then ensurePoolSize(needSlots) end
			local cp = listFrame.CanvasPosition
			local cy = cp and cp.Y or 0
			local first = math.max(1, math.floor(cy / ROW_STEP))
			if not force and first == lastFirst then return end
			lastFirst = first
			local total = #filteredIdx
			for slot = 1, #pool do
				local fi = first + slot - 1
				local entry = pool[slot]
				if slot <= needSlots and fi <= total then
					local optIdx = filteredIdx[fi]
					local lbl = labels[optIdx]
					entry.optIdx = optIdx
					entry.btn.Text = "  " .. lbl
					entry.row.Position = UDim2.fromOffset(0, (fi - 1) * ROW_STEP)
					entry.row.Visible = true
					stylePoolRow(entry, isSelected(options[optIdx]), favBucket and favBucket[lbl] == true)
				else
					entry.optIdx = 0
					entry.row.Visible = false
				end
			end
		end

		filterRows = function(query, keepScroll)
			local q = type(query) == "string" and query:lower() or ""
			local favList, restList = {}, {}
			for i = 1, #options do
				if q == "" or lowers[i]:find(q, 1, true) then
					if favBucket and favBucket[labels[i]] then
						table.insert(favList, i)
					else
						table.insert(restList, i)
					end
				end
			end
			if #favList > 0 then
				for i = 1, #restList do
					table.insert(favList, restList[i])
				end
				filteredIdx = favList
			else
				filteredIdx = restList
			end
			listFrame.CanvasSize = UDim2.fromOffset(0, #filteredIdx * ROW_STEP)
			if not keepScroll then
				listFrame.CanvasPosition = Vector2.new(0, 0)
			end
			renderVisible(true)
		end

		-- Corner resize handle (bottom-right)
		local resizeBtn = make("TextButton", {
			Name = "ResizeHandle",
			Size = UDim2.fromOffset(sc(18), sc(18)),
			Position = UDim2.fromScale(1, 1),
			AnchorPoint = Vector2.new(1, 1),
			BackgroundTransparency = 1,
			Text = "",
			AutoButtonColor = false,
			ZIndex = 508,
		}, box)
		for _, spec in ipairs({ { 10, -5, -5 }, { 5, -3, -3 } }) do
			local grip = make("Frame", {
				Size = UDim2.fromOffset(sc(spec[1]), 1.5),
				Position = UDim2.new(1, -sc(-spec[2]), 1, -sc(-spec[3])),
				AnchorPoint = Vector2.new(0.5, 0.5),
				Rotation = -45,
				BorderSizePixel = 0,
				Active = false,
				ZIndex = 509,
			}, resizeBtn)
			self:_regTheme(grip, "BackgroundColor3", "SubText")
		end
		resizeBtn.InputBegan:Connect(function(inp)
			if inp.UserInputState ~= Enum.UserInputState.Begin then return end
			if inp.UserInputType ~= Enum.UserInputType.MouseButton1 and inp.UserInputType ~= Enum.UserInputType.Touch then return end
			local sw, sh = box.Size.X.Offset, box.Size.Y.Offset
			self:_beginDrag(inp, {
				deadzone = 3,
				isModalBar = true,
				immediate = false,
				onMove = function(pos, startMouse)
					if not box.Parent then return end
					local d = pos - startMouse
					local v2 = getViewport()
					local nw = clamp(round(sw + d.X), minW, math.max(minW, v2.X - box.Position.X.Offset - 6))
					local nh = clamp(round(sh + d.Y), minH, math.max(minH, v2.Y - box.Position.Y.Offset - 6))
					box.Size = UDim2.fromOffset(nw, nh)
					renderVisible(true)
				end,
				onEnd = function(_, started)
					if started and box.Parent then
						persistLayout()
					end
				end,
			})
		end)

		listFrame:GetPropertyChangedSignal("CanvasPosition"):Connect(function()
			renderVisible(false)
		end)
		filterRows("", false)
		if searchBox then
			local searchToken = 0
			searchBox:GetPropertyChangedSignal("Text"):Connect(function()
				searchToken = searchToken + 1
				local myTok = searchToken
				task.delay(0.05, function()
					if myTok == searchToken and searchBox.Parent then
						filterRows(searchBox.Text, false)
					end
				end)
			end)
		end
		end)
		if not okDd then
			self:CloseModal()
			warn("[MusagetUI] Dropdown error: " .. tostring(errDd))
		end
	end

	-- ------------------------------------------------------------------------
	-- Hotkey Overlay & Favorites
	-- ------------------------------------------------------------------------

	local hkGui = make("ScreenGui", {
		Name = guiName .. "_Hotkeys",
		ResetOnSpawn = false,
		IgnoreGuiInset = true,
		DisplayOrder = (opts.DisplayOrder or 100) - 1,
		Enabled = false,
	}, parent)
	local hkBox = make("Frame", {
		Size = UDim2.fromOffset(186, 24),
		Position = UDim2.new(0, 10, 0.5, -40),
		BorderSizePixel = 0,
	}, hkGui)
	corner(hkBox, 3)
	lib:_regTheme(hkBox, "BackgroundColor3", "Primary")
	lib:_regTheme(hkBox, "BackgroundTransparency", nil, 0.08)
	lib:_regTheme(stroke(hkBox, lib.Palette.Accent, 1, 0.15), "Color", "Accent")

	local hkTitle = make("TextLabel", {
		Size = UDim2.new(1, -12, 0, 14),
		Position = UDim2.fromOffset(6, 5),
		BackgroundTransparency = 1,
		Text = "HOTKEYS",
		TextSize = 10,
		TextXAlignment = Enum.TextXAlignment.Left,
	}, hkBox)
	lib:_regTheme(hkTitle, "TextColor3", "Accent")
	lib:_regFont(hkTitle)

	local hkPool = {}

	-- Floating Favorite Hotkey Cards (exact mopsi.lua behavior: accent glow, drag, resize)
	local fhkGui = make("ScreenGui", {
		Name = guiName .. "_FloatingHotkeys",
		ResetOnSpawn = false,
		IgnoreGuiInset = true,
		DisplayOrder = math.max(10, (opts.DisplayOrder or 100) - 2),
		Enabled = not lib.HideHotkeys,
	}, parent)

	function lib:_syncFloatingCard(id)
		local card = self._floatingCards[id]
		if card and card.refresh then
			card.refresh()
		end
	end

	function lib:_removeFloatingCard(id)
		local card = self._floatingCards[id]
		if not card then return end
		self._floatingCards[id] = nil
		if card.owner then
			self:_releaseOwner(card.owner)
		end
		if card.btn and card.btn.Parent then
			pcall(function() card.btn:Destroy() end)
		end
	end

	function lib:_addFloatingCard(meta)
		if not meta or not meta.id or self._floatingCards[meta.id] then return end
		local kind = meta.kind
		if kind ~= "Toggle" and kind ~= "Button" and kind ~= "Slider" and kind ~= "HueSlider"
			and kind ~= "ColorPicker" and kind ~= "Input" and kind ~= "Dropdown" and kind ~= "List" then
			return
		end
		if not fhkGui or not fhkGui.Parent then return end

		local isWide = (kind == "Slider" or kind == "HueSlider" or kind == "Input" or kind == "Dropdown" or kind == "List" or kind == "ColorPicker")
		local defW = isWide and 156 or 74
		local defH = (kind == "ColorPicker") and 54 or (isWide and 64 or 74)
		local minW = isWide and 110 or 48
		local minH = isWide and 48 or 48
		local maxW = isWide and 280 or 200
		local maxH = isWide and 150 or 180

		local saved = self.FloatingHotkeys[meta.id]
		local count = 0
		for _ in pairs(self._floatingCards) do count = count + 1 end
		local vp = getViewport()

		local curW = clamp(type(saved) == "table" and tonumber(saved.w) or defW, minW, maxW)
		local curH = clamp(type(saved) == "table" and tonumber(saved.h) or defH, minH, maxH)
		local defX = clamp(18 + (count % 4) * 86, 8, math.max(8, vp.X - curW - 8))
		local defY = clamp(84 + math.floor(count / 4) * 82, 8, math.max(8, vp.Y - curH - 8))
		local curX = clamp(type(saved) == "table" and tonumber(saved.x) or defX, 4, math.max(4, vp.X - curW - 4))
		local curY = clamp(type(saved) == "table" and tonumber(saved.y) or defY, 4, math.max(4, vp.Y - curH - 4))

		local owner = self:_newOwner(nil)
		local card = { owner = owner }
		self._floatingCards[meta.id] = card

		local okCard, errCard = pcall(self._withOwner, self, owner, nil, function()
			local btn = make("TextButton", {
				Name = "FloatingHotkey_" .. meta.id,
				Size = UDim2.fromOffset(curW, curH),
				Position = UDim2.fromOffset(curX, curY),
				BackgroundColor3 = self.Palette.Primary,
				BackgroundTransparency = 0.14,
				BorderSizePixel = 0,
				Text = "",
				AutoButtonColor = false,
				ZIndex = 20,
			}, fhkGui)
			local st = stroke(btn, self.Palette.Border, 1.5, 0)
			card.btn = btn
			card.stroke = st

			local label = make("TextLabel", {
				BackgroundTransparency = 1,
				TextWrapped = not isWide,
				TextTruncate = Enum.TextTruncate.AtEnd,
				TextColor3 = self.Palette.HeaderText,
				ZIndex = 21,
			}, btn)
			self:_regFont(label)

			local dot = nil
			if kind == "Toggle" then
				dot = make("Frame", {
					Name = "StatusDot",
					Size = UDim2.fromOffset(7, 7),
					Position = UDim2.new(1, -6, 0, 6),
					AnchorPoint = Vector2.new(1, 0),
					BackgroundColor3 = Color3.fromRGB(95, 95, 102),
					BorderSizePixel = 0,
					ZIndex = 24,
				}, btn)
			end

			local function updateTextSize(w, h)
				if isWide then
					label.TextSize = clamp(math.floor(h * 0.175), 10, 14)
				else
					label.TextSize = clamp(math.floor(math.min(w, h) * 0.155), 10, 17)
				end
			end

			local function saveLayout()
				self.FloatingHotkeys[meta.id] = {
					x = btn.Position.X.Offset,
					y = btn.Position.Y.Offset,
					w = btn.Size.X.Offset,
					h = btn.Size.Y.Offset,
				}
				if type(self.OnFloatingHotkeyChange) == "function" then
					local copy = {}
					for k, v in pairs(self.FloatingHotkeys) do
						copy[k] = { x = v.x, y = v.y, w = v.w, h = v.h }
					end
					pcall(self.OnFloatingHotkeyChange, copy)
				end
			end

			local syncSlider = nil
			local syncHueSlider = nil
			local syncColorPicker = nil
			local syncDropdown = nil
			local inputBox = nil
			local inputFrame = nil
			local inputStroke = nil

			local function applyVisual()
				local acc = self.Palette.Accent
				local baseBg = self.Palette.Primary
				local idleStroke = lerpColor(self.Palette.Border, Color3.fromRGB(90, 90, 98), 0.35)
				label.TextColor3 = self.Palette.HeaderText
				if kind == "Toggle" then
					local on = meta.getValue and meta.getValue() == true or false
					if on then
						st.Color = acc
						st.Thickness = 2.5
						btn.BackgroundColor3 = lerpColor(baseBg, acc, 0.24)
						btn.BackgroundTransparency = 0.08
						if dot then dot.BackgroundColor3 = acc end
					else
						st.Color = idleStroke
						st.Thickness = 1.5
						btn.BackgroundColor3 = baseBg
						btn.BackgroundTransparency = 0.14
						if dot then dot.BackgroundColor3 = Color3.fromRGB(95, 95, 102) end
					end
				elseif kind == "Dropdown" or kind == "List" then
					if syncDropdown then syncDropdown() end
					local v = meta.getValue and meta.getValue()
					local hasVal = (v ~= nil and v ~= "")
					if type(v) == "table" then
						hasVal = next(v) ~= nil
					end
					if hasVal then
						st.Color = acc
						st.Thickness = 2
						btn.BackgroundColor3 = lerpColor(baseBg, acc, 0.2)
						btn.BackgroundTransparency = 0.08
					else
						st.Color = idleStroke
						st.Thickness = 1.5
						btn.BackgroundColor3 = baseBg
						btn.BackgroundTransparency = 0.14
					end
				elseif kind == "Slider" then
					if syncSlider then syncSlider() end
					st.Color = idleStroke
					st.Thickness = 1.5
					btn.BackgroundColor3 = baseBg
					btn.BackgroundTransparency = 0.14
				elseif kind == "HueSlider" then
					if syncHueSlider then syncHueSlider() end
					st.Color = idleStroke
					st.Thickness = 1.5
					btn.BackgroundColor3 = baseBg
					btn.BackgroundTransparency = 0.14
				elseif kind == "ColorPicker" then
					if syncColorPicker then syncColorPicker() end
					st.Color = idleStroke
					st.Thickness = 1.5
					btn.BackgroundColor3 = baseBg
					btn.BackgroundTransparency = 0.14
				else
					st.Color = idleStroke
					st.Thickness = 1.5
					btn.BackgroundColor3 = baseBg
					btn.BackgroundTransparency = 0.14
				end
				if inputFrame then
					inputFrame.BackgroundColor3 = self.Palette.Input
				end
				if inputStroke then
					inputStroke.Color = idleStroke
				end
				if inputBox then
					inputBox.TextColor3 = self.Palette.Text
					inputBox.PlaceholderColor3 = self.Palette.SubText
				end
			end

			if not isWide then
				label.Size = UDim2.new(1, -10, 1, -10)
				label.Position = UDim2.fromScale(0.5, 0.5)
				label.AnchorPoint = Vector2.new(0.5, 0.5)
				label.Text = tostring(meta.title)
				updateTextSize(curW, curH)
			elseif kind == "Slider" then
				label.Size = UDim2.new(1, -14, 0, 18)
				label.Position = UDim2.fromOffset(7, 5)
				label.TextXAlignment = Enum.TextXAlignment.Left
				updateTextSize(curW, curH)

				local minV = tonumber(meta.cfg.Min) or 0
				local maxV = tonumber(meta.cfg.Max) or 100
				local step = tonumber(meta.cfg.Step) or 1
				local suffix = meta.cfg.Suffix and tostring(meta.cfg.Suffix) or ""

				-- Square track, fill, and thumb matching main menu (thumb-only grab!)
				local track = make("Frame", {
					Size = UDim2.new(1, -24, 0, 6),
					Position = UDim2.new(0, 10, 1, -20),
					BackgroundColor3 = self.Palette.Input,
					BorderSizePixel = 0,
					ZIndex = 22,
				}, btn)

				local fill = make("Frame", {
					Size = UDim2.fromScale(0, 1),
					BackgroundColor3 = self.Palette.Accent,
					BorderSizePixel = 0,
					ZIndex = 23,
				}, track)

				local knob = make("Frame", {
					Size = UDim2.fromOffset(14, 14),
					AnchorPoint = Vector2.new(0.5, 0.5),
					Position = UDim2.fromScale(0, 0.5),
					BackgroundColor3 = Color3.fromRGB(246, 246, 250),
					BorderSizePixel = 1,
					BorderColor3 = Color3.fromRGB(18, 18, 22),
					ZIndex = 24,
				}, track)

				local knobHit = make("TextButton", {
					Size = UDim2.fromOffset(28, 26),
					Position = UDim2.fromScale(0.5, 0.5),
					AnchorPoint = Vector2.new(0.5, 0.5),
					BackgroundTransparency = 1,
					Text = "",
					AutoButtonColor = false,
					ZIndex = 25,
				}, knob)

				syncSlider = function()
					local val = snapStep(tonumber(meta.getValue and meta.getValue()) or minV, minV, maxV, step)
					local frac = maxV > minV and clamp((val - minV) / (maxV - minV), 0, 1) or 0
					track.BackgroundColor3 = self.Palette.Input
					fill.BackgroundColor3 = self.Palette.Accent
					fill.Size = UDim2.fromScale(frac, 1)
					knob.Position = UDim2.fromScale(frac, 0.5)
					label.Text = tostring(meta.title) .. ": " .. formatNumber(val, step) .. suffix
				end

				knobHit.InputBegan:Connect(function(inp)
					if not isPointerDown(inp) then return end
					local lastVal = nil
					self:_beginDrag(inp, {
						deadzone = 0,
						immediate = false,
						onMove = function(pos)
							if not track.Parent then return end
							local tw = math.max(1, track.AbsoluteSize.X)
							local frac = clamp((pos.X - track.AbsolutePosition.X) / tw, 0, 1)
							local nv = snapStep(minV + (maxV - minV) * frac, minV, maxV, step)
							if nv == lastVal then return end
							lastVal = nv
							if meta.setValue then meta.setValue(nv) end
							syncSlider()
						end,
					})
				end)
			elseif kind == "HueSlider" then
				label.Size = UDim2.new(1, -14, 0, 18)
				label.Position = UDim2.fromOffset(7, 5)
				label.TextXAlignment = Enum.TextXAlignment.Left
				updateTextSize(curW, curH)

				local bar = make("Frame", {
					Size = UDim2.new(1, -24, 0, 10),
					Position = UDim2.new(0, 10, 1, -22),
					BackgroundColor3 = Color3.new(1, 1, 1),
					BorderSizePixel = 0,
					ZIndex = 22,
				}, btn)
				make("UIGradient", { Color = HUE_SEQUENCE }, bar)

				local knob = make("Frame", {
					Size = UDim2.fromOffset(12, 16),
					AnchorPoint = Vector2.new(0.5, 0.5),
					Position = UDim2.fromScale(0, 0.5),
					BackgroundColor3 = Color3.new(1, 1, 1),
					BorderSizePixel = 1,
					BorderColor3 = Color3.new(0, 0, 0),
					ZIndex = 24,
				}, bar)

				local knobHit = make("TextButton", {
					Size = UDim2.fromOffset(28, 26),
					Position = UDim2.fromScale(0.5, 0.5),
					AnchorPoint = Vector2.new(0.5, 0.5),
					BackgroundTransparency = 1,
					Text = "",
					AutoButtonColor = false,
					ZIndex = 25,
				}, knob)

				syncHueSlider = function()
					local val = clamp(tonumber(meta.getValue and meta.getValue()) or 0, 0, 1)
					knob.Position = UDim2.fromScale(val, 0.5)
					label.Text = tostring(meta.title) .. ": " .. tostring(round(val * 360)) .. "°"
				end

				knobHit.InputBegan:Connect(function(inp)
					if not isPointerDown(inp) then return end
					local lastDeg = nil
					self:_beginDrag(inp, {
						deadzone = 0,
						immediate = false,
						onMove = function(pos)
							if not bar.Parent then return end
							local tw = math.max(1, bar.AbsoluteSize.X)
							local frac = clamp((pos.X - bar.AbsolutePosition.X) / tw, 0, 1)
							local deg = round(frac * 360)
							if deg == lastDeg then return end
							lastDeg = deg
							if meta.setValue then meta.setValue(frac) end
							syncHueSlider()
						end,
					})
				end)
			elseif kind == "ColorPicker" then
				label.Size = UDim2.new(1, -14, 0, 18)
				label.Position = UDim2.fromOffset(7, 4)
				label.TextXAlignment = Enum.TextXAlignment.Left
				label.Text = tostring(meta.title)
				updateTextSize(curW, curH)

				inputFrame = make("Frame", {
					Size = UDim2.new(1, -24, 0, 22),
					Position = UDim2.new(0, 8, 1, -8),
					AnchorPoint = Vector2.new(0, 1),
					BackgroundColor3 = self.Palette.Input,
					BorderSizePixel = 0,
					ZIndex = 23,
				}, btn)
				inputStroke = stroke(inputFrame, self.Palette.Border, 1, 0.25)

				local swatch = make("Frame", {
					Size = UDim2.fromOffset(18, 14),
					Position = UDim2.new(0, 5, 0.5, 0),
					AnchorPoint = Vector2.new(0, 0.5),
					BorderSizePixel = 0,
					ZIndex = 24,
				}, inputFrame)

				local hexLbl = make("TextLabel", {
					Size = UDim2.new(1, -30, 1, 0),
					Position = UDim2.fromOffset(27, 0),
					BackgroundTransparency = 1,
					TextSize = 11,
					TextXAlignment = Enum.TextXAlignment.Left,
					ZIndex = 24,
				}, inputFrame)
				self:_regFont(hexLbl)

				syncColorPicker = function()
					local c = meta.getValue and meta.getValue()
					if typeof(c) ~= "Color3" then c = self.Palette.Accent end
					swatch.BackgroundColor3 = c
					hexLbl.Text = colorToHex(c)
					hexLbl.TextColor3 = self.Palette.Text
				end
			elseif kind == "Input" then
				label.Size = UDim2.new(1, -14, 0, 18)
				label.Position = UDim2.fromOffset(7, 4)
				label.TextXAlignment = Enum.TextXAlignment.Left
				label.Text = tostring(meta.title)
				updateTextSize(curW, curH)

				inputFrame = make("Frame", {
					Size = UDim2.new(1, -24, 0, 24),
					Position = UDim2.new(0, 8, 1, -8),
					AnchorPoint = Vector2.new(0, 1),
					BackgroundColor3 = self.Palette.Input,
					BorderSizePixel = 0,
					ZIndex = 23,
				}, btn)
				inputStroke = stroke(inputFrame, self.Palette.Border, 1, 0.25)

				inputBox = make("TextBox", {
					Size = UDim2.new(1, -10, 1, 0),
					Position = UDim2.fromOffset(5, 0),
					BackgroundTransparency = 1,
					TextSize = 11,
					TextColor3 = self.Palette.Text,
					PlaceholderColor3 = self.Palette.SubText,
					PlaceholderText = tostring(meta.cfg and meta.cfg.Placeholder or "..."),
					Text = tostring(meta.getValue and meta.getValue() or ""),
					ClearTextOnFocus = false,
					TextXAlignment = Enum.TextXAlignment.Left,
					ZIndex = 24,
				}, inputFrame)
				padTextBox(inputBox, 4)
				self:_regFont(inputBox)

				inputBox.FocusLost:Connect(function(enter)
					local txt = inputBox.Text
					if meta.submitInput then
						meta.submitInput(txt, enter)
					elseif meta.setValue then
						meta.setValue(txt)
					end
					if meta.cfg and meta.cfg.ClearOnSubmit then
						inputBox.Text = ""
					end
				end)
			elseif kind == "Dropdown" or kind == "List" then
				label.Size = UDim2.new(1, -14, 0, 18)
				label.Position = UDim2.fromOffset(7, 4)
				label.TextXAlignment = Enum.TextXAlignment.Left
				label.Text = tostring(meta.title)
				updateTextSize(curW, curH)

				inputFrame = make("Frame", {
					Size = UDim2.new(1, -24, 0, 24),
					Position = UDim2.new(0, 8, 1, -8),
					AnchorPoint = Vector2.new(0, 1),
					BackgroundColor3 = self.Palette.Input,
					BorderSizePixel = 0,
					ZIndex = 23,
				}, btn)
				inputStroke = stroke(inputFrame, self.Palette.Border, 1, 0.25)

				local valLbl = make("TextLabel", {
					Size = UDim2.new(1, -20, 1, 0),
					Position = UDim2.fromOffset(6, 0),
					BackgroundTransparency = 1,
					TextSize = 11,
					TextTruncate = Enum.TextTruncate.AtEnd,
					TextXAlignment = Enum.TextXAlignment.Left,
					ZIndex = 24,
				}, inputFrame)
				self:_regFont(valLbl)

				local arrowImg = self:_makeIcon("chevron_down", {
					Size = UDim2.fromOffset(12, 12),
					Position = UDim2.new(1, -5, 0.5, 0),
					AnchorPoint = Vector2.new(1, 0.5),
					ImageColor3 = self.Palette.SubText,
					ZIndex = 24,
				}, inputFrame)

				syncDropdown = function()
					local v = meta.getValue and meta.getValue()
					local txt = nil
					local optsList = (kind == "List") and (meta.cfg and meta.cfg.Items) or (meta.cfg and meta.cfg.Options)
					if meta.cfg and meta.cfg.Multi and type(v) == "table" then
						local list = {}
						for _, opt in ipairs(optsList or {}) do
							if v[opt] then table.insert(list, tostring(opt)) end
						end
						txt = #list > 0 and table.concat(list, ", ") or nil
					elseif v ~= nil and tostring(v) ~= "" then
						txt = tostring(v)
					end
					if txt then
						valLbl.Text = txt
						valLbl.TextColor3 = self.Palette.Text
					else
						valLbl.Text = "Выбрать..."
						valLbl.TextColor3 = self.Palette.SubText
					end
					arrowImg.ImageColor3 = self.Palette.SubText
				end
			end

			-- Bottom-right resize grip (2 diagonal bars, single global drag engine)
			local resizeGrip = make("TextButton", {
				Name = "ResizeHandle",
				Size = UDim2.fromOffset(20, 20),
				Position = UDim2.fromScale(1, 1),
				AnchorPoint = Vector2.new(1, 1),
				BackgroundTransparency = 1,
				Text = "",
				AutoButtonColor = false,
				ZIndex = 28,
			}, btn)
			for i = 1, 2 do
				local bar = make("Frame", {
					Size = UDim2.fromOffset(i == 1 and 10 or 5, 1.5),
					Position = UDim2.new(1, i == 1 and -6 or -4, 1, i == 1 and -6 or -4),
					AnchorPoint = Vector2.new(0.5, 0.5),
					Rotation = -45,
					BackgroundColor3 = self.Palette.Accent,
					BorderSizePixel = 0,
					ZIndex = 29,
				}, resizeGrip)
				self:_regTheme(bar, "BackgroundColor3", "Accent")
			end

			resizeGrip.InputBegan:Connect(function(inp)
				if not isPointerDown(inp) then return end
				local startW = btn.Size.X.Offset
				local startH = btn.Size.Y.Offset
				local vps = getViewport()
				self:_beginDrag(inp, {
					deadzone = 3,
					immediate = false,
					onMove = function(pos, startMouse)
						if not btn.Parent then return end
						local d = pos - startMouse
						local limW = math.max(minW, vps.X - btn.Position.X.Offset - 4)
						local limH = math.max(minH, vps.Y - btn.Position.Y.Offset - 4)
						local nw = clamp(math.floor(startW + d.X), minW, math.min(maxW, limW))
						local nh = clamp(math.floor(startH + d.Y), minH, math.min(maxH, limH))
						btn.Size = UDim2.fromOffset(nw, nh)
						updateTextSize(nw, nh)
					end,
					onEnd = function(_, started)
						if started then saveLayout() end
					end,
				})
			end)

			-- Drag card (>10px) or short tap to trigger
			btn.InputBegan:Connect(function(inp)
				if not isPointerDown(inp) then return end
				local startPos = Vector2.new(btn.Position.X.Offset, btn.Position.Y.Offset)
				local vps = getViewport()
				self:_beginDrag(inp, {
					deadzone = 10,
					immediate = false,
					onMove = function(pos, startMouse)
						if not btn.Parent then return end
						local d = pos - startMouse
						local nx = clamp(round(startPos.X + d.X), 4, math.max(4, vps.X - btn.Size.X.Offset - 4))
						local ny = clamp(round(startPos.Y + d.Y), 4, math.max(4, vps.Y - btn.Size.Y.Offset - 4))
						btn.Position = UDim2.fromOffset(nx, ny)
					end,
					onEnd = function(_, started)
						if started then
							saveLayout()
							return
						end
						if kind == "Toggle" and meta.toggle then
							meta.toggle()
							applyVisual()
						elseif kind == "Button" and meta.trigger then
							local acc = self.Palette.Accent
							st.Color = acc
							st.Thickness = 2.5
							btn.BackgroundColor3 = lerpColor(self.Palette.Primary, acc, 0.28)
							btn.BackgroundTransparency = 0.04
							task.delay(0.12, function()
								if btn and btn.Parent then applyVisual() end
							end)
							meta.trigger()
						elseif kind == "Dropdown" or kind == "List" then
							local optsList = (kind == "List") and (meta.cfg and meta.cfg.Items) or (meta.cfg and meta.cfg.Options)
							self:_openDropdownPicker({
								Title = meta.title,
								Options = optsList or {},
								Multi = meta.cfg and meta.cfg.Multi == true,
								Selected = meta.getValue and meta.getValue() or nil,
								Searchable = meta.cfg and meta.cfg.Searchable,
								SearchPlaceholder = meta.cfg and meta.cfg.SearchPlaceholder,
								FavKey = meta.cfg and meta.cfg.FavKey,
								OnSelect = function(picked)
									if meta.setValue then meta.setValue(picked) end
									applyVisual()
								end,
							})
						elseif kind == "ColorPicker" then
							local curCol = meta.getValue and meta.getValue() or self.Palette.Accent
							self:OpenColorPicker({
								Title = meta.title,
								Color = curCol,
								OnLive = (meta.cfg and meta.cfg.LiveUpdate) and function(c)
									if meta.setValue then meta.setValue(c) end
									applyVisual()
								end or nil,
								OnApply = function(c)
									if meta.setValue then meta.setValue(c) end
									applyVisual()
								end,
								OnCancel = (meta.cfg and meta.cfg.LiveUpdate) and function(orig)
									if meta.setValue then meta.setValue(orig) end
									applyVisual()
								end or nil,
							})
						end
					end,
				})
			end)

			card.refresh = function()
				if btn and btn.Parent then
					if inputBox and not inputBox:IsFocused() and meta.getValue then
						inputBox.Text = tostring(meta.getValue() or "")
					end
					applyVisual()
				end
			end

			applyVisual()
			self:_regThemeCb(btn, applyVisual)
		end)

		if not okCard then
			self:_removeFloatingCard(meta.id)
			warn("[MusagetUI] FloatingHotkey error: " .. tostring(errCard))
		end
	end

	function lib:_refreshHotkeysOverlay()
		if self.HideHotkeys then
			hkGui.Enabled = false
			return
		end
		local slot = 0
		local ids = self._hotkeyIds
		for i = 1, #ids do
			local id = ids[i]
			local key = self.Hotkeys[id]
			local meta = self.FeatureRegistry[id]
			if key and meta then
				slot = slot + 1
				local lbl = hkPool[slot]
				if not lbl then
					lbl = make("TextLabel", {
						Size = UDim2.new(1, -12, 0, 14),
						BackgroundTransparency = 1,
						TextSize = 11,
						TextXAlignment = Enum.TextXAlignment.Left,
						TextTruncate = Enum.TextTruncate.AtEnd,
					}, hkBox)
					self:_regFont(lbl)
					hkPool[slot] = lbl
				end
				local active = meta.kind == "Toggle" and meta.getValue and meta.getValue() == true
				lbl.Position = UDim2.fromOffset(6, 21 + (slot - 1) * 16)
				lbl.Text = "[" .. key .. "] " .. tostring(meta.title)
				lbl.TextColor3 = active and self.Palette.Accent or self.Palette.SubText
				lbl.Visible = true
			end
		end
		for i = slot + 1, #hkPool do hkPool[i].Visible = false end
		hkBox.Size = UDim2.fromOffset(186, 24 + slot * 16)
		hkGui.Enabled = slot > 0
	end

	function lib:IsFloatingCardEnabled(id)
		return self.FloatingEnabled[id] == true
	end

	function lib:_emitFloatingEnabled()
		if type(self.OnFloatingEnabledChange) == "function" then
			local copy = {}
			for k, v in pairs(self.FloatingEnabled) do
				if v then copy[k] = true end
			end
			pcall(self.OnFloatingEnabledChange, copy)
		end
	end

	function lib:ToggleFloatingCard(id)
		local meta = self.FeatureRegistry[id]
		if not meta or not self.FavoriteSet[id] then return false end
		if self.FloatingEnabled[id] then
			self.FloatingEnabled[id] = nil
			self:_removeFloatingCard(id)
		else
			self.FloatingEnabled[id] = true
			if self.HideHotkeys then
				self.HideHotkeys = false
				if fhkGui then fhkGui.Enabled = true end
			end
			self:_addFloatingCard(meta)
		end
		local fc = self._favControls[id]
		if fc and fc._refreshHkBtn then pcall(fc._refreshHkBtn) end
		self:_emitFloatingEnabled()
		return self.FloatingEnabled[id] == true
	end

	function lib:_ensureFloatingCards()
		if self.HideHotkeys then return end
		for i = 1, #self.Favorites do
			local fid = self.Favorites[i]
			if self.FloatingEnabled[fid] then
				local meta = self.FeatureRegistry[fid]
				if meta and not self._floatingCards[fid] then
					self:_addFloatingCard(meta)
				end
			end
		end
	end

	function lib:SetHideHotkeys(flag)
		self.HideHotkeys = flag == true
		if fhkGui then fhkGui.Enabled = not self.HideHotkeys end
		if not self.HideHotkeys then
			self:_ensureFloatingCards()
		end
		self:_refreshHotkeysOverlay()
	end

	function lib:GetFavorites()
		local c = {}
		for i = 1, #self.Favorites do c[i] = self.Favorites[i] end
		return c
	end

	function lib:GetHotkeys()
		local c = {}
		for k, v in pairs(self.Hotkeys) do c[k] = v end
		return c
	end

	function lib:IsFavorite(id)
		return self.FavoriteSet[id] == true
	end

	function lib:SetHotkey(id, keyName)
		if type(id) ~= "string" then return end
		local prev = self.Hotkeys[id]
		if prev and self._hotkeyByKey[prev] then
			self._hotkeyByKey[prev][id] = nil
			if next(self._hotkeyByKey[prev]) == nil then
				self._hotkeyByKey[prev] = nil
			end
		end
		local nextKey = (type(keyName) == "string" and keyName ~= "") and keyName or nil
		self.Hotkeys[id] = nextKey
		if nextKey then
			if not prev then
				table.insert(self._hotkeyIds, id)
			end
			local bucket = self._hotkeyByKey[nextKey]
			if not bucket then
				bucket = {}
				self._hotkeyByKey[nextKey] = bucket
			end
			bucket[id] = true
		elseif prev then
			for i = #self._hotkeyIds, 1, -1 do
				if self._hotkeyIds[i] == id then
					table.remove(self._hotkeyIds, i)
					break
				end
			end
		end
		self:_refreshHotkeysOverlay()
		if type(self.OnHotkeyChange) == "function" then
			pcall(self.OnHotkeyChange, self:GetHotkeys())
		end
	end

	function lib:BeginHotkeyBind(id, onDone)
		self._listeningBind = { id = id, onDone = onDone }
		self:Notify({ Title = "Hotkey", Content = "Press key (Backspace=clear, Esc=cancel)", Type = "info", Duration = 3 })
	end

	function lib:ToggleFavorite(id)
		local meta = self.FeatureRegistry[id]
		if not meta then return false end
		if self.FavoriteSet[id] then
			self.FavoriteSet[id] = nil
			self.FloatingEnabled[id] = nil
			for i = #self.Favorites, 1, -1 do
				if self.Favorites[i] == id then table.remove(self.Favorites, i); break end
			end
			if self.FloatingEnabled[id] then
				self.FloatingEnabled[id] = nil
				self:_emitFloatingEnabled()
			end
			self:_removeFavoriteMirror(id)
			self:_removeFloatingCard(id)
		else
			self.FavoriteSet[id] = true
			table.insert(self.Favorites, id)
			self:_addFavoriteMirror(meta)
			-- Floating hotkey card is NOT spawned on favorite by default; user enables it per-feature via HK button in Favorites tab!
			if self.FloatingEnabled[id] and not self.HideHotkeys then
				self:_addFloatingCard(meta)
			end
		end
		if meta.refreshStar then pcall(meta.refreshStar) end
		if self._favSection then self._favSection._dirty = true end
		if self._favTab then self._favTab:markLayoutDirty() end
		if type(self.OnFavoriteChange) == "function" then
			pcall(self.OnFavoriteChange, self:GetFavorites())
		end
		return self.FavoriteSet[id] == true
	end

	function lib:_addFavoriteMirror(meta)
		if not self._favSection or self._favControls[meta.id] then return end
		local kind = meta.kind
		local mid = meta.id
		if kind == "Toggle" then
			self._favControls[mid] = self._favSection:_addMirrorControl("Toggle", {
				Title = meta.title, Default = meta.getValue and meta.getValue() or false,
				_favRemoveId = mid,
				Callback = function(v) if meta.setValue then meta.setValue(v) end end,
			})
		elseif kind == "Button" then
			self._favControls[mid] = self._favSection:_addMirrorControl("Button", {
				Title = meta.title,
				_favRemoveId = mid,
				Callback = function() if meta.trigger then meta.trigger() end end,
			})
		elseif kind == "Slider" then
			self._favControls[mid] = self._favSection:_addMirrorControl("Slider", {
				Title = meta.title, Min = meta.cfg.Min, Max = meta.cfg.Max, Step = meta.cfg.Step,
				Suffix = meta.cfg.Suffix, Default = meta.getValue and meta.getValue() or meta.cfg.Default,
				_favRemoveId = mid,
				Callback = function(v) if meta.setValue then meta.setValue(v) end end,
			})
		elseif kind == "Dropdown" then
			self._favControls[mid] = self._favSection:_addMirrorControl("Dropdown", {
				Title = meta.title, Options = meta.cfg.Options, Multi = meta.cfg.Multi,
				Searchable = meta.cfg.Searchable, SearchPlaceholder = meta.cfg.SearchPlaceholder,
				FavKey = meta.cfg.FavKey,
				Default = meta.getValue and meta.getValue() or meta.cfg.Default,
				_favRemoveId = mid,
				Callback = function(v) if meta.setValue then meta.setValue(v) end end,
			})
		elseif kind == "Input" then
			self._favControls[mid] = self._favSection:_addMirrorControl("Input", {
				Title = meta.title, Placeholder = meta.cfg.Placeholder, Numeric = meta.cfg.Numeric,
				ClearOnSubmit = meta.cfg.ClearOnSubmit, Default = meta.getValue and meta.getValue() or meta.cfg.Default,
				_favRemoveId = mid,
				Callback = function(txt, enter)
					if meta.submitInput then meta.submitInput(txt, enter)
					elseif meta.setValue then meta.setValue(txt) end
				end,
			})
		elseif kind == "HueSlider" then
			self._favControls[mid] = self._favSection:_addMirrorControl("HueSlider", {
				Title = meta.title, Default = meta.getValue and meta.getValue() or meta.cfg.Default,
				_favRemoveId = mid,
				Callback = function(v) if meta.setValue then meta.setValue(v) end end,
			})
		elseif kind == "ColorPicker" then
			self._favControls[mid] = self._favSection:_addMirrorControl("ColorPicker", {
				Title = meta.title, LiveUpdate = meta.cfg.LiveUpdate,
				Default = meta.getValue and meta.getValue() or meta.cfg.Default,
				_favRemoveId = mid,
				Callback = function(c) if meta.setValue then meta.setValue(c) end end,
			})
		elseif kind == "List" then
			self._favControls[mid] = self._favSection:_addMirrorControl("List", {
				Title = meta.title, Items = meta.cfg.Items, MaxHeight = meta.cfg.MaxHeight,
				Default = meta.getValue and meta.getValue() or meta.cfg.Default,
				_favRemoveId = mid,
				Callback = function(v) if meta.setValue then meta.setValue(v) end end,
			})
		end
	end

	function lib:_unregisterFeature(id, wasLoaded)
		if not id then return end
		if self.FeatureRegistry[id] then
			self.FeatureRegistry[id] = nil
			for i = #self.FeatureOrder, 1, -1 do
				if self.FeatureOrder[i] == id then
					table.remove(self.FeatureOrder, i)
					break
				end
			end
			if self.TotalFeatures > 0 then
				self.TotalFeatures = self.TotalFeatures - 1
			end
			if wasLoaded and self.LoadedFeatures > 0 then
				self.LoadedFeatures = self.LoadedFeatures - 1
			end
			if self._window then self._window:_updateCounter() end
		end
		if self.FavoriteSet[id] then
			self.FavoriteSet[id] = nil
			self.FloatingEnabled[id] = nil
			for i = #self.Favorites, 1, -1 do
				if self.Favorites[i] == id then
					table.remove(self.Favorites, i)
					break
				end
			end
			self:_removeFavoriteMirror(id)
			self:_removeFloatingCard(id)
			if self._favSection then self._favSection._dirty = true end
			if self._favTab then self._favTab:markLayoutDirty() end
		end
		if self.Hotkeys[id] then
			self:SetHotkey(id, nil)
		end
	end

	function lib:_removeFavoriteMirror(id)
		local rec = self._favControls[id]
		if not rec then return end
		self._favControls[id] = nil
		if self._favSection then self._favSection:_removeMirrorControl(rec) end
	end

	lib:_track(UserInputService.InputBegan:Connect(function(inp, gp)
		if lib.Destroyed or inp.UserInputType ~= Enum.UserInputType.Keyboard then return end
		if lib._listeningBind then
			local bind = lib._listeningBind
			lib._listeningBind = nil
			if inp.KeyCode == Enum.KeyCode.Escape then
				if bind.onDone then pcall(bind.onDone, lib.Hotkeys[bind.id]) end
				return
			end
			if inp.KeyCode == Enum.KeyCode.Backspace or inp.KeyCode == Enum.KeyCode.Delete then
				lib:SetHotkey(bind.id, nil)
				if bind.onDone then pcall(bind.onDone, nil) end
				return
			end
			local kn = inp.KeyCode ~= Enum.KeyCode.Unknown and inp.KeyCode.Name or nil
			if kn then
				lib:SetHotkey(bind.id, kn)
				if bind.onDone then pcall(bind.onDone, kn) end
			end
			return
		end
		if gp or UserInputService:GetFocusedTextBox() then return end
		local kn = inp.KeyCode ~= Enum.KeyCode.Unknown and inp.KeyCode.Name or nil
		if not kn then return end
		local win = lib._window
		if win and win.MinimizeKey then
			local mk = typeof(win.MinimizeKey) == "EnumItem" and win.MinimizeKey.Name or tostring(win.MinimizeKey)
			if kn == mk then win:ToggleVisible(); return end
		end
		local bucket = lib._hotkeyByKey[kn]
		if bucket then
			for id in pairs(bucket) do
				local meta = lib.FeatureRegistry[id]
				if meta then
					if meta.kind == "Toggle" and meta.toggle then meta.toggle()
					elseif meta.kind == "Button" and meta.trigger then meta.trigger()
					elseif (meta.kind == "Dropdown" or meta.kind == "List") then
						local optsList = (meta.kind == "List") and (meta.cfg and meta.cfg.Items) or (meta.cfg and meta.cfg.Options)
						lib:_openDropdownPicker({
							Title = meta.title,
							Options = optsList or {},
							Multi = meta.cfg and meta.cfg.Multi == true,
							Selected = meta.getValue and meta.getValue() or nil,
							Searchable = meta.cfg and meta.cfg.Searchable,
							SearchPlaceholder = meta.cfg and meta.cfg.SearchPlaceholder,
							FavKey = meta.cfg and meta.cfg.FavKey,
							OnSelect = function(picked) if meta.setValue then meta.setValue(picked) end end,
						})
					elseif meta.kind == "ColorPicker" then
						lib:OpenColorPicker({
							Title = meta.title,
							Color = meta.getValue and meta.getValue() or lib.Palette.Accent,
							OnLive = (meta.cfg and meta.cfg.LiveUpdate) and function(c) if meta.setValue then meta.setValue(c) end end or nil,
							OnApply = function(c) if meta.setValue then meta.setValue(c) end end,
							OnCancel = (meta.cfg and meta.cfg.LiveUpdate) and function(orig) if meta.setValue then meta.setValue(orig) end end or nil,
						})
					end
				end
			end
		end
	end))

	-- ========================================================================
	-- Window (responsive phone/tablet/PC, sharp corners, confirm close, zero-jank resize)
	-- ========================================================================

	function lib:CreateWindow(wcfg)
		wcfg = wcfg or {}
		local vp = getViewport()
		local deviceKind, S, isTouch = getDeviceProfile(vp)
		local function sc(n) return round(n * S) end
		local function scT(n) return round(n * math.min(S, 1.3)) end

		local minW = (wcfg.MinSize and wcfg.MinSize.X) or sc(280)
		local minH = (wcfg.MinSize and wcfg.MinSize.Y) or sc(200)
		local maxW = (wcfg.MaxSize and wcfg.MaxSize.X) or math.max(minW, vp.X - 12)
		local maxH = (wcfg.MaxSize and wcfg.MaxSize.Y) or math.max(minH, vp.Y - 12)

		local defW, defH = resolveDefaultWindowSize(vp, S, minW, minH, maxW, maxH)

		local curW = clamp((wcfg.Size and wcfg.Size.X.Offset) or defW, minW, maxW)
		local curH = clamp((wcfg.Size and wcfg.Size.Y.Offset) or defH, minH, maxH)
		local initX = clamp((wcfg.Position and wcfg.Position.X.Offset) or round((vp.X - curW) * 0.5), 4, math.max(4, vp.X - curW - 4))
		local initY = clamp((wcfg.Position and wcfg.Position.Y.Offset) or round((vp.Y - curH) * 0.5), 4, math.max(4, vp.Y - curH - 4))

		local HEADER_H = sc(34)
		local TABBAR_H = sc(28)
		local BODY_TOP = HEADER_H + TABBAR_H + 1
		local colThreshold = tonumber(wcfg.ColumnThreshold) or sc(620)
		local twoColThreshold = tonumber(wcfg.TwoColumnThreshold) or math.min(sc(420), math.floor(colThreshold * 0.68))

		local function resolveColCount(w, secCount)
			local maxCols = 1
			if w >= colThreshold then
				maxCols = 3
			elseif w >= twoColThreshold then
				maxCols = 2
			end
			if secCount and secCount < maxCols then
				return math.max(1, secCount)
			end
			return maxCols
		end

		-- Sharp 0px corners prevent child-overlap corner gaps & cut mobile GPU masking cost
		local root = make("Frame", {
			Name = "MusagetWindow",
			Size = UDim2.fromOffset(curW, curH),
			Position = UDim2.fromOffset(initX, initY),
			BorderSizePixel = 0,
			ClipsDescendants = true,
			Active = true,
		}, screenGui)
		self:_regTheme(root, "BackgroundColor3", "Primary")
		self:_regTheme(root, "BackgroundTransparency", nil, 0.02)
		self:_regTheme(stroke(root, self.Palette.Accent, 1, 0), "Color", "Accent")

		local header = make("Frame", { Size = UDim2.new(1, 0, 0, HEADER_H), BorderSizePixel = 0 }, root)
		self:_regTheme(header, "BackgroundColor3", "Primary")
		self:_regTheme(header, "BackgroundTransparency", nil, 0.02)

		local headerLine = make("Frame", { Size = UDim2.new(1, 0, 0, 1), Position = UDim2.fromOffset(0, HEADER_H - 1), BorderSizePixel = 0 }, header)
		self:_regTheme(headerLine, "BackgroundColor3", "Border")

		local titleText = tostring(wcfg.Title or MusagetUI.Name)
		local metaParts = {}
		if wcfg.Version and tostring(wcfg.Version) ~= "" then table.insert(metaParts, tostring(wcfg.Version)) end
		if wcfg.Author and tostring(wcfg.Author) ~= "" then table.insert(metaParts, tostring(wcfg.Author)) end

		local titleLbl = make("TextLabel", {
			Size = UDim2.fromOffset(sc(100), HEADER_H),
			Position = UDim2.fromOffset(sc(10), 0),
			BackgroundTransparency = 1,
			Text = titleText,
			TextSize = scT(13),
			TextXAlignment = Enum.TextXAlignment.Left,
		}, header)
		self:_regTheme(titleLbl, "TextColor3", "HeaderText")
		self:_regFont(titleLbl)

		local metaLbl = make("TextLabel", {
			Size = UDim2.new(1, -sc(260), 0, HEADER_H),
			Position = UDim2.fromOffset(sc(120), 0),
			BackgroundTransparency = 1,
			Text = table.concat(metaParts, " · "),
			TextSize = scT(11),
			TextXAlignment = Enum.TextXAlignment.Left,
			TextTruncate = Enum.TextTruncate.AtEnd,
		}, header)
		self:_regTheme(metaLbl, "TextColor3", "SubText")
		self:_regFont(metaLbl)

		local hdrBtnSz = sc(24)
		local showCounter = wcfg.ShowCounter ~= false
		local counterW = sc(54)
		local counterRight = hdrBtnSz * 2 + sc(14)
		local counterLbl = make("TextLabel", {
			Size = UDim2.fromOffset(counterW, HEADER_H),
			Position = UDim2.new(1, -counterRight, 0, 0),
			AnchorPoint = Vector2.new(1, 0),
			BackgroundTransparency = 1,
			Text = "0/0",
			TextSize = scT(11),
			TextXAlignment = Enum.TextXAlignment.Right,
			Visible = showCounter,
		}, header)
		self:_regTheme(counterLbl, "TextColor3", "Accent")
		self:_regFont(counterLbl)

		local brandText = tostring(wcfg.BrandText or ("Musaget UI v" .. tostring(MusagetUI.Version)))
		local brandW = measureTextW(brandText, scT(10), lib.Font) + 6
		local brandRight = showCounter and (counterRight + counterW + sc(8)) or (counterRight + sc(2))
		local brandLbl = make("TextLabel", {
			Size = UDim2.fromOffset(brandW, HEADER_H),
			Position = UDim2.new(1, -brandRight, 0, 0),
			AnchorPoint = Vector2.new(1, 0),
			BackgroundTransparency = 1,
			Text = brandText,
			TextSize = scT(10),
			TextXAlignment = Enum.TextXAlignment.Right,
		}, header)
		self:_regTheme(brandLbl, "TextColor3", "SubText")
		self:_regFont(brandLbl)

		local minBtn = make("TextButton", {
			Size = UDim2.fromOffset(hdrBtnSz, hdrBtnSz),
			Position = UDim2.new(1, -(hdrBtnSz + sc(8)), 0.5, 0),
			AnchorPoint = Vector2.new(1, 0.5),
			BorderSizePixel = 0,
			Text = "",
			AutoButtonColor = false,
			ZIndex = 12,
		}, header)
		self:_regTheme(minBtn, "BackgroundColor3", "Secondary")
		local minIcon = self:_makeIcon("minus", {
			Size = UDim2.fromOffset(sc(13), sc(13)),
			Position = UDim2.fromScale(0.5, 0.5),
			AnchorPoint = Vector2.new(0.5, 0.5),
			ZIndex = 13,
		}, minBtn)
		self:_regTheme(minIcon, "ImageColor3", "HeaderText")

		local closeBtn = make("TextButton", {
			Size = UDim2.fromOffset(hdrBtnSz, hdrBtnSz),
			Position = UDim2.new(1, -sc(5), 0.5, 0),
			AnchorPoint = Vector2.new(1, 0.5),
			BorderSizePixel = 0,
			Text = "",
			AutoButtonColor = false,
			ZIndex = 12,
		}, header)
		self:_regTheme(closeBtn, "BackgroundColor3", "Secondary")
		local closeIcon = self:_makeIcon("close", {
			Size = UDim2.fromOffset(sc(13), sc(13)),
			Position = UDim2.fromScale(0.5, 0.5),
			AnchorPoint = Vector2.new(0.5, 0.5),
			ZIndex = 13,
		}, closeBtn)
		self:_regTheme(closeIcon, "ImageColor3", "Err")

		local dragHandle = make("TextButton", {
			Size = UDim2.new(1, -(hdrBtnSz * 2 + sc(16)), 1, 0),
			BackgroundTransparency = 1,
			Text = "",
			AutoButtonColor = false,
			Active = true,
			ZIndex = 10,
		}, header)

		local tabBar = make("ScrollingFrame", {
			Name = "TabBar",
			Size = UDim2.new(1, 0, 0, TABBAR_H),
			Position = UDim2.fromOffset(0, HEADER_H),
			BorderSizePixel = 0,
			ScrollBarThickness = 2,
			ScrollingDirection = Enum.ScrollingDirection.X,
			CanvasSize = UDim2.new(0, 0, 0, 0),
			ClipsDescendants = true,
		}, root)
		self:_regTheme(tabBar, "BackgroundColor3", "Secondary")
		self:_regTheme(tabBar, "BackgroundTransparency", nil, 0.05)
		self:_regTheme(tabBar, "ScrollBarImageColor3", "Accent")

		local tabLine = make("Frame", {
			Size = UDim2.new(1, 0, 0, 1),
			Position = UDim2.fromOffset(0, HEADER_H + TABBAR_H),
			BorderSizePixel = 0,
		}, root)
		self:_regTheme(tabLine, "BackgroundColor3", "Border")

		-- Fixed-size during resize drag! Zero child recalculation while dragging!
		local bodyArea = make("Frame", {
			Name = "Body",
			Size = UDim2.fromOffset(curW, math.max(0, curH - BODY_TOP)),
			Position = UDim2.fromOffset(0, BODY_TOP),
			BackgroundTransparency = 1,
			ClipsDescendants = true,
		}, root)

		local resizeSz = sc(20)
		local resizeHandle = make("TextButton", {
			Name = "ResizeHandle",
			Size = UDim2.fromOffset(resizeSz, resizeSz),
			Position = UDim2.fromScale(1, 1),
			AnchorPoint = Vector2.new(1, 1),
			BackgroundTransparency = 1,
			Text = "",
			AutoButtonColor = false,
			Active = true,
			ZIndex = 20,
		}, root)
		for i = 1, 2 do
			local b = make("Frame", {
				Size = UDim2.fromOffset(sc(i == 1 and 10 or 5), 1.5),
				Position = UDim2.new(1, -sc(i == 1 and 5 or 3), 1, -sc(i == 1 and 5 or 3)),
				AnchorPoint = Vector2.new(0.5, 0.5),
				Rotation = -45,
				BorderSizePixel = 0,
				Active = false,
				ZIndex = 21,
			}, resizeHandle)
			self:_regTheme(b, "BackgroundColor3", "Accent")
		end

		-- Pure Offset initial position prevents inset/scale jump on first grab!
		local hideBtn = nil
		local hideBtnSz = sc(44)
		if isTouch or wcfg.AlwaysShowToggleButton then
			local hx = clamp(vp.X - hideBtnSz - 12, 4, math.max(4, vp.X - hideBtnSz - 4))
			local hy = clamp(round(vp.Y * 0.16), 4, math.max(4, vp.Y - hideBtnSz - 4))
			hideBtn = make("ImageButton", {
				Name = "MusagetHideBtn",
				Size = UDim2.fromOffset(hideBtnSz, hideBtnSz),
				Position = UDim2.fromOffset(hx, hy),
				BorderSizePixel = 0,
				ScaleType = Enum.ScaleType.Crop,
				Image = "",
				ZIndex = 300,
			}, screenGui)
			corner(hideBtn, 6)
			self:_regTheme(hideBtn, "BackgroundColor3", "Primary")
			self:_regTheme(stroke(hideBtn, self.Palette.Accent, 1.5, 0), "Color", "Accent")
			local hl = make("TextLabel", { Size = UDim2.fromScale(1, 1), BackgroundTransparency = 1, Text = "M", TextSize = scT(15), ZIndex = 301 }, hideBtn)
			self:_regTheme(hl, "TextColor3", "Accent")
			self:_regFont(hl)
			if type(wcfg.MobileImage) == "string" and wcfg.MobileImage ~= "" then
				hideBtn.Image = wcfg.MobileImage
				hl.Visible = false
			end
		end

		local win = {
			Root = root, Header = header, TabBar = tabBar, Body = bodyArea, HideButton = hideBtn,
			MinimizeKey = wcfg.MinimizeKey or Enum.KeyCode.RightAlt,
			Collapsed = false, Hidden = false, Tabs = {}, ActiveTab = nil,
			ColumnThreshold = colThreshold,
			TwoColumnThreshold = twoColThreshold,
			DeviceKind = deviceKind,
			Scale = S,
			_curW = curW, _curH = curH,
			_currentCols = resolveColCount(curW),
			OnStateChange = wcfg.OnStateChange, OnClose = wcfg.OnClose,
		}
		self._window = win

		function win:_refreshHeaderWidths()
			local tw = measureTextW(titleText, scT(13), lib.Font)
			brandW = measureTextW(brandText, scT(10), lib.Font) + 6
			local showBrand = self._curW >= sc(380)
			brandLbl.Visible = showBrand
			brandLbl.Size = UDim2.fromOffset(brandW, HEADER_H)
			local rightReserve = (showBrand and (brandRight + brandW + sc(8)) or brandRight)
			titleLbl.Size = UDim2.fromOffset(tw + 2, HEADER_H)
			metaLbl.Position = UDim2.fromOffset(sc(18) + tw, 0)
			metaLbl.Size = UDim2.new(1, -(rightReserve + tw + sc(18)), 0, HEADER_H)
			-- Also relayout horizontal tabs cleanly
			local x = sc(6)
			for _, t in ipairs(self.Tabs) do
				local textW = measureTextW(t._label, scT(12), lib.Font)
				local btw = t._icon and (sc(24) + textW + sc(14)) or (textW + sc(20))
				t._btn.Position = UDim2.fromOffset(x, 3)
				t._btn.Size = UDim2.fromOffset(btw, TABBAR_H - 6)
				x = x + btw + 4
			end
			tabBar.CanvasSize = UDim2.fromOffset(x + 2, 0)
		end
		win:_refreshHeaderWidths()

		function win:SetMobileImage(assetId)
			if not self.HideButton then return end
			self.HideButton.Image = assetId or ""
			local l = self.HideButton:FindFirstChildOfClass("TextLabel")
			if l then l.Visible = (not assetId or assetId == "") end
		end

		function win:_updateCounter()
			if showCounter then
				counterLbl.Text = tostring(lib.LoadedFeatures) .. "/" .. tostring(lib.TotalFeatures)
			end
		end

		-- Active = HeaderText + Accent indicator; Loaded inactive = normal Text; Unloaded = gray SubText
		function win:_refreshTabColors()
			for _, t in ipairs(self.Tabs) do
				local active = (t == self.ActiveTab)
				local loaded = t._materialized == true
				t._btn.BackgroundColor3 = active and lib.Palette.Primary or lib.Palette.Secondary
				if t._textLbl then
					if active then
						t._textLbl.TextColor3 = lib.Palette.HeaderText
					elseif loaded then
						t._textLbl.TextColor3 = lib.Palette.Text
					else
						t._textLbl.TextColor3 = lib.Palette.SubText
					end
				end
				if t._icon then
					if active then
						t._icon.ImageColor3 = lib.Palette.Accent
					elseif loaded then
						t._icon.ImageColor3 = lib.Palette.Text
					else
						t._icon.ImageColor3 = lib.Palette.SubText
					end
				end
				t._indicator.Visible = active
				t._indicator.BackgroundColor3 = lib.Palette.Accent
			end
		end

		function win:SetCollapsed(flag)
			self.Collapsed = flag == true
			tabBar.Visible = not self.Collapsed
			tabLine.Visible = not self.Collapsed
			bodyArea.Visible = not self.Collapsed
			resizeHandle.Visible = not self.Collapsed
			lib:_setIcon(minIcon, self.Collapsed and "restore" or "minus")
			root.Size = UDim2.fromOffset(self._curW, self.Collapsed and HEADER_H or self._curH)
		end

		function win:ToggleVisible()
			self.Hidden = not self.Hidden
			root.Visible = not self.Hidden
		end

		function win:SetVisible(flag)
			self.Hidden = not flag
			root.Visible = flag == true
		end

		function win:_commitBodySize()
			bodyArea.Size = UDim2.fromOffset(self._curW, math.max(0, self._curH - BODY_TOP))
			self._currentCols = resolveColCount(self._curW)
			self:_refreshHeaderWidths()
			if self.ActiveTab then
				self.ActiveTab:_layoutColumns(self._curW)
			end
		end

		function win:SetColumnThreshold(px, twoColPx)
			colThreshold = math.max(360, tonumber(px) or sc(620))
			twoColThreshold = math.max(280, tonumber(twoColPx) or math.min(sc(420), math.floor(colThreshold * 0.68)))
			self.ColumnThreshold = colThreshold
			self.TwoColumnThreshold = twoColThreshold
			self:_commitBodySize()
		end

		minBtn.MouseButton1Click:Connect(function() win:SetCollapsed(not win.Collapsed) end)
		closeBtn.MouseButton1Click:Connect(function()
			local function doClose()
				if type(win.OnClose) == "function" then pcall(win.OnClose) else lib:Destroy() end
			end
			if wcfg.ConfirmClose == false then
				doClose()
				return
			end
			lib:OpenConfirm({
				Title = tostring(wcfg.ConfirmCloseTitle or "Close"),
				Content = tostring(wcfg.ConfirmCloseText or "Unload script and close menu?"),
				ConfirmText = tostring(wcfg.ConfirmYesText or "Unload"),
				CancelText = tostring(wcfg.ConfirmNoText or "Cancel"),
				Danger = true,
				OnConfirm = doClose,
			})
		end)

		local function emitState()
			if type(win.OnStateChange) == "function" then
				pcall(win.OnStateChange, { Position = { root.Position.X.Offset, root.Position.Y.Offset }, Size = { win._curW, win._curH } })
			end
		end

		dragHandle.InputBegan:Connect(function(inp)
			if not isPointerDown(inp) then return end
			local startPos = Vector2.new(root.Position.X.Offset, root.Position.Y.Offset)
			local vps = getViewport()
			local ah = win.Collapsed and HEADER_H or win._curH
			lib:_beginDrag(inp, {
				deadzone = 6,
				immediate = false,
				onMove = function(pos, startMouse)
					local d = pos - startMouse
					local nx = clamp(round(startPos.X + d.X), 4, math.max(4, vps.X - win._curW - 4))
					local ny = clamp(round(startPos.Y + d.Y), 4, math.max(4, vps.Y - ah - 4))
					root.Position = UDim2.fromOffset(nx, ny)
				end,
				onEnd = function(_, started)
					if started then emitState() end
				end,
			})
		end)

		-- ZERO-JANK RESIZE:
		-- While dragging corner, ONLY root.Size changes (bodyArea stays frozen!).
		-- On mouse/touch release, bodyArea & active tab commit the new geometry ONCE.
		resizeHandle.InputBegan:Connect(function(inp)
			if win.Collapsed or not isPointerDown(inp) then return end
			local startSize = Vector2.new(win._curW, win._curH)
			local vps = getViewport()
			local lw = math.max(minW, vps.X - root.Position.X.Offset - 4)
			local lh = math.max(minH, vps.Y - root.Position.Y.Offset - 4)
			local curMaxW = math.min(maxW, lw)
			local curMaxH = math.min(maxH, lh)
			lib:_beginDrag(inp, {
				deadzone = 4,
				immediate = false,
				onMove = function(pos, startMouse)
					local d = pos - startMouse
					win._curW = clamp(round(startSize.X + d.X), minW, curMaxW)
					win._curH = clamp(round(startSize.Y + d.Y), minH, curMaxH)
					root.Size = UDim2.fromOffset(win._curW, win._curH)
				end,
				onEnd = function(_, started)
					if started then
						win:_commitBodySize()
						emitState()
					end
				end,
			})
		end)

		if hideBtn then
			hideBtn.InputBegan:Connect(function(inp)
				if not isPointerDown(inp) then return end
				-- Read pure Offset coordinates (matches ScreenGui origin 1:1 — zero jump!)
				local startPos = Vector2.new(hideBtn.Position.X.Offset, hideBtn.Position.Y.Offset)
				local vps = getViewport()
				lib:_beginDrag(inp, {
					deadzone = 8,
					immediate = false,
					onMove = function(pos, startMouse)
						local d = pos - startMouse
						hideBtn.Position = UDim2.fromOffset(
							clamp(round(startPos.X + d.X), 4, math.max(4, vps.X - hideBtnSz - 4)),
							clamp(round(startPos.Y + d.Y), 4, math.max(4, vps.Y - hideBtnSz - 4))
						)
					end,
					onEnd = function(_, started)
						if not started then win:ToggleVisible() end
					end,
				})
			end)
		end

		-- --------------------------------------------------------------------
		-- Tabs & Explicit-Geometry Sections (NO AutomaticSize / NO UIListLayout)
		-- --------------------------------------------------------------------

		function win:SelectTab(tab)
			if not tab then return end
			for _, t in ipairs(self.Tabs) do
				t._scroll.Visible = (t == tab)
			end
			self.ActiveTab = tab
			self:_refreshTabColors()
			if tab._themeDirty then
				tab._themeDirty = false
				lib:_flushThemeBucket(tab._themeRegs, tab._themeCbs)
			end
			if tab._fontDirty then
				tab._fontDirty = false
				lib:_flushFontBucket(tab._fontRegs)
			end
			tab:_materialize()
			tab:_layoutColumns(self._curW)
		end

		function win:AddTab(tcfg)
			tcfg = type(tcfg) == "string" and { Title = tcfg } or (tcfg or {})
			local tTitle = tostring(tcfg.Title or "Tab")

			local tIdx = #self.Tabs + 1
			local hasIcon = tcfg.Icon and lib:_getIcon(tcfg.Icon) ~= nil
			local tabBtn = make("TextButton", {
				Name = "Tab_" .. tTitle,
				BorderSizePixel = 0,
				Text = "",
				AutoButtonColor = false,
			}, tabBar)

			local tabIcon = nil
			if hasIcon then
				tabIcon = lib:_makeIcon(tcfg.Icon, {
					Size = UDim2.fromOffset(sc(14), sc(14)),
					Position = UDim2.new(0, sc(8), 0.5, 0),
					AnchorPoint = Vector2.new(0, 0.5),
				}, tabBtn)
			end

			local tabTextLbl = make("TextLabel", {
				Size = UDim2.new(1, hasIcon and -sc(32) or -sc(16), 1, 0),
				Position = UDim2.fromOffset(hasIcon and sc(26) or sc(8), 0),
				BackgroundTransparency = 1,
				Text = tTitle,
				TextSize = scT(12),
				TextXAlignment = Enum.TextXAlignment.Left,
			}, tabBtn)
			lib:_regFont(tabTextLbl)

			local indicator = make("Frame", {
				Size = UDim2.new(1, -6, 0, 2),
				Position = UDim2.new(0, 3, 1, -2),
				BorderSizePixel = 0,
				Visible = false,
			}, tabBtn)
			lib:_regTheme(indicator, "BackgroundColor3", "Accent")

			local scroll = make("ScrollingFrame", {
				Name = "Page_" .. tTitle,
				Size = UDim2.fromScale(1, 1),
				BackgroundTransparency = 1,
				BorderSizePixel = 0,
				ScrollBarThickness = 3,
				CanvasSize = UDim2.new(0, 0, 0, 0),
				ScrollingDirection = Enum.ScrollingDirection.Y,
				Visible = false,
			}, bodyArea)
			lib:_regTheme(scroll, "ScrollBarImageColor3", "Accent")

			local tab = {
				Title = tTitle,
				Sections = {},
				_btn = tabBtn,
				_icon = tabIcon,
				_textLbl = tabTextLbl,
				_label = tTitle,
				_indicator = indicator,
				_scroll = scroll,
				_materialized = (tcfg.Lazy == false) or (tIdx == 1),
				_queue = {},
				_isFavorites = tcfg.IsFavorites == true,
				_lastColW = 0,
				_layoutQueued = false,
				_lastCullY = -9999,
				_colLists = { {}, {}, {} }, -- sorted sections per column for O(log n + k) culling
				_visSecs = {},              -- previously visible sections
				_matRunning = false,
				_matIdx = 1,
				_themeRegs = {},
				_themeCbs = {},
				_fontRegs = {},
				_themeDirty = false,
				_fontDirty = false,
			}

			table.insert(self.Tabs, tab)
			if tab._isFavorites then lib._favTab = tab end
			win:_refreshHeaderWidths()
			win:_refreshTabColors()

			local function cullSectionItems(sec, bodyOrigin, vTop, vBot)
				local items = sec._items
				local count = #items
				if count == 0 then return end
				-- Binary search first item whose bottom >= vTop
				local lo, hi, startIdx = 1, count, count + 1
				while lo <= hi do
					local mid = math.floor((lo + hi) * 0.5)
					local it = items[mid]
					local iBot = bodyOrigin + (it.y or 0) + (it.h or 24)
					if iBot >= vTop then
						startIdx = mid
						hi = mid - 1
					else
						lo = mid + 1
					end
				end
				-- Hide items strictly before startIdx that were visible
				local prevFirst = sec._visFirst or 1
				local prevLast = sec._visLast or count
				if prevLast > count then prevLast = count end
				for j = prevFirst, math.min(startIdx - 1, prevLast) do
					local it = items[j]
					if it and it.frame and it.frame.Visible then
						it.frame.Visible = false
					end
				end
				local endIdx = startIdx - 1
				for j = startIdx, count do
					local it = items[j]
					local iTop = bodyOrigin + (it.y or 0)
					if iTop > vBot then break end
					if it.frame and not it.frame.Visible then
						it.frame.Visible = true
					end
					endIdx = j
				end
				-- Hide items strictly after endIdx that were visible
				for j = math.max(endIdx + 1, prevFirst), prevLast do
					local it = items[j]
					if it and it.frame and it.frame.Visible then
						it.frame.Visible = false
					end
				end
				sec._visFirst = startIdx
				sec._visLast = endIdx
			end

			-- Viewport culling: O(log n + k) per column via binary search
			function tab:_updateVisibility(force)
				local n = #self.Sections
				if n == 0 then return end
				local cp = self._scroll.CanvasPosition
				local cy = cp and cp.Y or 0
				if not force and math.abs(cy - self._lastCullY) < 24 then return end
				self._lastCullY = cy
				local viewH = self._scroll.AbsoluteSize and self._scroll.AbsoluteSize.Y or win._curH
				if viewH < 40 then viewH = win._curH end
				local buf = 160
				local vTop = cy - buf
				local vBot = cy + viewH + buf

				local newVis = {}
				for c = 1, 3 do
					local list = self._colLists[c]
					local m = #list
					if m > 0 then
						-- Binary search first section whose bottom >= vTop
						local lo, hi, startIdx = 1, m, m + 1
						while lo <= hi do
							local mid = math.floor((lo + hi) * 0.5)
							local sec = list[mid]
							local sBot = (sec._topY or 0) + (sec._totalH or 0)
							if sBot >= vTop then
								startIdx = mid
								hi = mid - 1
							else
								lo = mid + 1
							end
						end
						for i = startIdx, m do
							local sec = list[i]
							local sTop = sec._topY or 0
							if sTop > vBot then break end
							newVis[sec] = true
							if not sec.Frame.Visible then
								sec.Frame.Visible = true
							end
							if sec._open then
								cullSectionItems(sec, sTop + 24, vTop, vBot)
							end
						end
					end
				end

				-- Hide sections that left the viewport
				for sec in pairs(self._visSecs) do
					if not newVis[sec] and sec.Frame and sec.Frame.Parent then
						sec.Frame.Visible = false
					end
				end
				self._visSecs = newVis
			end

			scroll:GetPropertyChangedSignal("CanvasPosition"):Connect(function()
				if tab._materialized and scroll.Visible then
					tab:_updateVisibility(false)
				end
			end)

			function tab:_layoutColumns(bodyW)
				local n = #self.Sections
				if n == 0 then
					for c = 1, 3 do table.clear(self._colLists[c]) end
					self._scroll.CanvasSize = UDim2.fromOffset(0, 0)
					return
				end
				bodyW = bodyW or win._curW
				local pad = 8
				local gap = 8
				local usable = math.max(180, bodyW - pad * 2 - 4)
				local activeCols = resolveColCount(bodyW, n)

				local colW = math.floor((usable - gap * (activeCols - 1)) / activeCols)
				local widthChanged = (colW ~= self._lastColW)
				self._lastColW = colW

				for c = 1, 3 do table.clear(self._colLists[c]) end
				local colY = { pad, pad, pad }
				for i = 1, n do
					local sec = self.Sections[i]
					local c = ((i - 1) % activeCols) + 1
					local x = pad + (c - 1) * (colW + gap)
					sec._topY = colY[c]
					sec.Frame.Position = UDim2.fromOffset(x, colY[c])
					if widthChanged or sec._lastW ~= colW or sec._dirty then
						sec._lastW = colW
						sec._dirty = false
						sec:_layout(colW)
					end
					table.insert(self._colLists[c], sec)
					colY[c] = colY[c] + sec._totalH + gap
				end

				local maxH = colY[1]
				for c = 2, activeCols do
					if colY[c] > maxH then maxH = colY[c] end
				end
				self._scroll.CanvasSize = UDim2.fromOffset(0, maxH)
				self:_updateVisibility(true)
			end

			function tab:_layoutAll(forceText)
				if forceText then
					self._lastColW = 0
				end
				self:_layoutColumns(win._curW)
			end

			function tab:markLayoutDirty()
				if self._layoutQueued or not self._materialized then return end
				self._layoutQueued = true
				task.defer(function()
					self._layoutQueued = false
					if not lib.Destroyed and self._materialized then
						self:_layoutColumns(win._curW)
					end
				end)
			end
			tab._scheduleLayout = tab.markLayoutDirty

			-- Chunked lazy materialization: spreads big tabs across frames (~3ms budget)
			local MAT_BATCH_MAX = 24
			local MAT_TIME_BUDGET = 0.003

			function tab:_materialize()
				if self._materialized then return end
				if self._matRunning then return end
				local total = #self._queue
				if total == 0 then
					self._materialized = true
					self:_layoutColumns(win._curW)
					return
				end
				self._matRunning = true
				local firstBatchDone = false
				local function step()
					if lib.Destroyed then
						self._matRunning = false
						return
					end
					local t0 = os.clock()
					local done = 0
					local q = self._queue
					while self._matIdx <= #q and done < MAT_BATCH_MAX do
						local fn = q[self._matIdx]
						self._matIdx = self._matIdx + 1
						done = done + 1
						local ok, err = pcall(fn)
						if not ok then warn("[MusagetUI] build error (" .. self.Title .. "): " .. tostring(err)) end
						if (os.clock() - t0) >= MAT_TIME_BUDGET then
							break
						end
					end
					if self._matIdx > #q then
						table.clear(q)
						self._matIdx = 1
						self._matRunning = false
						self._materialized = true
						win:_refreshTabColors()
						self:_layoutColumns(win._curW)
					else
						if not firstBatchDone then
							firstBatchDone = true
							self:_layoutColumns(win._curW)
						end
						task.defer(step)
					end
				end
				step()
			end

			tabBtn.MouseButton1Click:Connect(function() win:SelectTab(tab) end)

			local function enqueueOrRun(fn)
				if tab._materialized then fn() else table.insert(tab._queue, fn) end
			end

			function tab:AddSection(secTitle, scfg)
				scfg = type(scfg) == "table" and scfg or {}
				local SEC_HDR_H = sc(25)
				local secFrame = make("Frame", {
					Name = "Sec_" .. tostring(secTitle or "Section"),
					Size = UDim2.fromOffset(sc(240), SEC_HDR_H),
					BorderSizePixel = 0,
					Visible = false,
				}, scroll)
				lib:_regTheme(secFrame, "BackgroundColor3", "Secondary")
				lib:_regTheme(secFrame, "BackgroundTransparency", nil, 0.03)
				lib:_regTheme(stroke(secFrame, lib.Palette.Border, 1, 0.35), "Color", "Border")

				local headerBtn = make("TextButton", {
					Size = UDim2.new(1, 0, 0, SEC_HDR_H),
					BackgroundTransparency = 1,
					Text = "",
					AutoButtonColor = false,
				}, secFrame)

				local secLbl = make("TextLabel", {
					Size = UDim2.new(1, -sc(28), 1, 0),
					Position = UDim2.fromOffset(sc(8), 0),
					BackgroundTransparency = 1,
					Text = tostring(secTitle or ""),
					TextSize = scT(12),
					TextXAlignment = Enum.TextXAlignment.Left,
					TextTruncate = Enum.TextTruncate.AtEnd,
				}, headerBtn)
				lib:_regTheme(secLbl, "TextColor3", "Accent")
				lib:_regFont(secLbl)

				local secArrow = lib:_makeIcon("chevron_down", {
					Size = UDim2.fromOffset(sc(14), sc(14)),
					Position = UDim2.new(1, -sc(7), 0.5, 0),
					AnchorPoint = Vector2.new(1, 0.5),
				}, headerBtn)
				lib:_regTheme(secArrow, "ImageColor3", "SubText")

				local secDiv = make("Frame", {
					Size = UDim2.new(1, -14, 0, 1),
					Position = UDim2.fromOffset(7, SEC_HDR_H - 1),
					BorderSizePixel = 0,
				}, secFrame)
				lib:_regTheme(secDiv, "BackgroundColor3", "Border")

				local content = make("Frame", {
					Size = UDim2.new(1, 0, 0, 0),
					Position = UDim2.fromOffset(0, SEC_HDR_H),
					BackgroundTransparency = 1,
				}, secFrame)

				local open = scfg.DefaultOpen ~= false
				local sec = {
					Title = tostring(secTitle or ""),
					Frame = secFrame,
					Content = content,
					_items = {},  -- array of { frame = GuiObject, measure = function(innerW)->h }
					_totalH = SEC_HDR_H,
					_lastW = 0,
					_dirty = true,
					_open = open,
				}
				table.insert(self.Sections, sec)

				function sec:_layout(colW)
					colW = colW or (self._lastW > 0 and self._lastW or 240)
					local innerW = math.max(80, colW - 14)
					if not self._open then
						content.Visible = false
						secDiv.Visible = false
						lib:_setIcon(secArrow, "chevron_right")
						self._totalH = SEC_HDR_H
						secFrame.Size = UDim2.fromOffset(colW, self._totalH)
						return
					end
					content.Visible = true
					secDiv.Visible = true
					lib:_setIcon(secArrow, "chevron_down")
					local y = 6
					local items = self._items
					for i = 1, #items do
						local it = items[i]
						if it.frame and it.frame.Parent then
							local h = it.measure and it.measure(innerW) or it.h or 26
							it.y = y
							it.h = h
							it.frame.Position = UDim2.fromOffset(7, y)
							it.frame.Size = UDim2.fromOffset(innerW, h)
							y = y + h + 4
						end
					end
					local contentH = y + 3
					content.Size = UDim2.fromOffset(colW, contentH)
					self._totalH = SEC_HDR_H + contentH
					secFrame.Size = UDim2.fromOffset(colW, self._totalH)
				end

				headerBtn.MouseButton1Click:Connect(function()
					sec._open = not sec._open
					sec._dirty = true
					tab:markLayoutDirty()
				end)

				if tab._isFavorites and not lib._favSection then
					lib._favSection = sec
					for _, fid in ipairs(lib.Favorites) do
						local fmeta = lib.FeatureRegistry[fid]
						if fmeta then lib:_addFavoriteMirror(fmeta) end
					end
				end

				local function pushItem(frame, hOrMeasure)
					local rec = { frame = frame }
					if type(hOrMeasure) == "function" then rec.measure = hOrMeasure else rec.h = hOrMeasure end
					table.insert(sec._items, rec)
					return rec
				end

				local function makeFlatRow(className, extraProps)
					local props = { BorderSizePixel = 0, Visible = false }
					if extraProps then
						for k, v in pairs(extraProps) do props[k] = v end
					end
					local r = make(className, props, content)
					lib:_regTheme(r, "BackgroundColor3", "Element")
					return r
				end

				local function attachFavControls(parentRow, id, allowFav, rightOff, topY, isFavMirror)
					if allowFav == false then return nil, nil end
					local starSz = sc(18)
					local icSz = sc(13)
					local rOff = rightOff or 4
					local s = make("TextButton", {
						Size = UDim2.fromOffset(starSz, starSz),
						Position = topY and UDim2.new(1, -rOff, 0, topY) or UDim2.new(1, -rOff, 0.5, 0),
						AnchorPoint = topY and Vector2.new(1, 0) or Vector2.new(1, 0.5),
						BackgroundTransparency = 1,
						Text = "",
						AutoButtonColor = false,
						ZIndex = 6,
					}, parentRow)
					local ic = lib:_makeIcon("star", {
						Size = UDim2.fromOffset(icSz, icSz),
						Position = UDim2.fromScale(0.5, 0.5),
						AnchorPoint = Vector2.new(0.5, 0.5),
						ZIndex = 7,
					}, s)
					local function refreshStar()
						local fav = lib:IsFavorite(id)
						ic.ImageColor3 = fav and lib.Palette.Accent or lib.Palette.SubText
						ic.ImageTransparency = fav and 0 or 0.45
					end
					refreshStar()
					lib:_regThemeCb(s, refreshStar)
					s.MouseButton1Click:Connect(function() lib:ToggleFavorite(id) end)

					local refreshHk = nil
					if isFavMirror then
						local hkW, hkH = sc(22), sc(16)
						local hkBtn = make("TextButton", {
							Name = "HkToggle",
							Size = UDim2.fromOffset(hkW, hkH),
							Position = topY and UDim2.new(1, -(rOff + starSz + 3), 0, topY + 1) or UDim2.new(1, -(rOff + starSz + 3), 0.5, 0),
							AnchorPoint = topY and Vector2.new(1, 0) or Vector2.new(1, 0.5),
							BorderSizePixel = 0,
							Text = "HK",
							TextSize = scT(9),
							AutoButtonColor = false,
							ZIndex = 6,
						}, parentRow)
						lib:_regFont(hkBtn)
						refreshHk = function()
							local on = lib:IsFloatingCardEnabled(id)
							hkBtn.BackgroundColor3 = on and lib.Palette.Accent or lib.Palette.Input
							hkBtn.TextColor3 = on and lib.Palette.AccentText or lib.Palette.SubText
						end
						refreshHk()
						lib:_regThemeCb(hkBtn, refreshHk)
						hkBtn.MouseButton1Click:Connect(function()
							lib:ToggleFloatingCard(id)
						end)
					end
					return refreshStar, refreshHk
				end
				local attachStar = attachFavControls

				local function registerMeta(id, meta)
					if not id or meta._noCounter then return end
					if not lib.FeatureRegistry[id] then
						lib.FeatureRegistry[id] = meta
						table.insert(lib.FeatureOrder, id)
					else
						for k, v in pairs(meta) do lib.FeatureRegistry[id][k] = v end
					end
					if lib.FavoriteSet[id] then
						if lib._favSection then
							lib:_addFavoriteMirror(lib.FeatureRegistry[id])
						end
						if lib.FloatingEnabled[id] and not lib.HideHotkeys then
							lib:_addFloatingCard(lib.FeatureRegistry[id])
						end
					end
				end

				local function makeId(kind, ecfg)
					if type(ecfg.Id) == "string" and ecfg.Id ~= "" then return ecfg.Id end
					local base = tab.Title .. "/" .. sec.Title .. "/" .. kind .. "/" .. tostring(ecfg.Title or "item")
					local n = (lib._autoIds[base] or 0) + 1
					lib._autoIds[base] = n
					if n == 1 then return base end
					return base .. "#" .. tostring(n)
				end

				function sec:_createElementDirect(kind, ecfg, proxy, id)
					ecfg = ecfg or {}
					local eTitle = tostring(ecfg.Title or ecfg.Name or kind)
					local eDesc = ecfg.Description and tostring(ecfg.Description) or ""
					local favId = ecfg._favRemoveId or id
					local isFavMirror = (ecfg._favRemoveId ~= nil)
					local allowFav = isFavMirror or ((ecfg.Favorite ~= false) and (not ecfg._noCounter))
					local hkExtra = isFavMirror and sc(25) or 0

					if kind == "Button" then
						local h = eDesc ~= "" and sc(36) or sc(26)
						local row = makeFlatRow("TextButton", { Text = "", AutoButtonColor = false })
						local tLbl = make("TextLabel", {
							Size = UDim2.new(1, (allowFav and -sc(48) or -sc(26)) - hkExtra, 0, sc(15)),
							Position = UDim2.fromOffset(7, eDesc ~= "" and sc(3) or math.floor((h - sc(15)) * 0.5)),
							BackgroundTransparency = 1, Text = eTitle, TextSize = scT(12),
							TextXAlignment = Enum.TextXAlignment.Left, TextTruncate = Enum.TextTruncate.AtEnd,
						}, row)
						lib:_regTheme(tLbl, "TextColor3", "Text")
						lib:_regFont(tLbl)
						local dLbl = nil
						if eDesc ~= "" then
							dLbl = make("TextLabel", {
								Size = UDim2.new(1, (allowFav and -sc(48) or -sc(26)) - hkExtra, 0, sc(12)),
								Position = UDim2.fromOffset(7, sc(19)),
								BackgroundTransparency = 1, Text = eDesc, TextSize = scT(10),
								TextXAlignment = Enum.TextXAlignment.Left, TextTruncate = Enum.TextTruncate.AtEnd,
							}, row)
							lib:_regTheme(dLbl, "TextColor3", "SubText")
							lib:_regFont(dLbl)
						end
						local arr = lib:_makeIcon("chevron_right", {
							Size = UDim2.fromOffset(sc(13), sc(13)),
							Position = UDim2.new(1, -6, 0.5, 0),
							AnchorPoint = Vector2.new(1, 0.5),
						}, row)
						lib:_regTheme(arr, "ImageColor3", "SubText")

						local rStar, rHk = attachStar(row, favId, allowFav, sc(22), nil, isFavMirror)
						if not isFavMirror and id and lib.FeatureRegistry[id] then lib.FeatureRegistry[id].refreshStar = rStar end

						row.MouseButton1Click:Connect(function()
							if type(ecfg.Callback) == "function" then pcall(ecfg.Callback) end
						end)
						row.MouseButton2Click:Connect(function()
							if allowFav and favId then lib:BeginHotkeyBind(favId) end
						end)

						local rec = pushItem(row, h)
						return {
							Frame = row, _rec = rec, _refreshHkBtn = rHk,
							SetTitle = function(_, s) tLbl.Text = tostring(s) end,
							SetDesc = function(_, s) if dLbl then dLbl.Text = tostring(s) end end,
							Destroy = function() row:Destroy() end,
						}

					elseif kind == "Toggle" then
						local state = (proxy and proxy.Value ~= nil) and proxy.Value or (ecfg.Default == true)
						local h = eDesc ~= "" and sc(36) or sc(26)
						local swW, swH = sc(30), sc(16)
						local knSz = swH - 4
						local row = makeFlatRow("TextButton", { Text = "", AutoButtonColor = false })
						local tLbl = make("TextLabel", {
							Size = UDim2.new(1, (allowFav and -(swW + sc(34)) or -(swW + sc(14))) - hkExtra, 0, sc(15)),
							Position = UDim2.fromOffset(7, eDesc ~= "" and sc(3) or math.floor((h - sc(15)) * 0.5)),
							BackgroundTransparency = 1, Text = eTitle, TextSize = scT(12),
							TextXAlignment = Enum.TextXAlignment.Left, TextTruncate = Enum.TextTruncate.AtEnd,
						}, row)
						lib:_regTheme(tLbl, "TextColor3", "Text")
						lib:_regFont(tLbl)
						local dLbl = nil
						if eDesc ~= "" then
							dLbl = make("TextLabel", {
								Size = UDim2.new(1, (allowFav and -(swW + sc(34)) or -(swW + sc(14))) - hkExtra, 0, sc(12)),
								Position = UDim2.fromOffset(7, sc(19)),
								BackgroundTransparency = 1, Text = eDesc, TextSize = scT(10),
								TextXAlignment = Enum.TextXAlignment.Left, TextTruncate = Enum.TextTruncate.AtEnd,
							}, row)
							lib:_regTheme(dLbl, "TextColor3", "SubText")
							lib:_regFont(dLbl)
						end

						local sw = make("Frame", {
							Size = UDim2.fromOffset(swW, swH), Position = UDim2.new(1, -7, 0.5, 0),
							AnchorPoint = Vector2.new(1, 0.5), BorderSizePixel = 0,
						}, row)
						local knob = make("Frame", {
							Size = UDim2.fromOffset(knSz, knSz), Position = UDim2.fromOffset(2, 2), BorderSizePixel = 0,
						}, sw)

						local function render()
							sw.BackgroundColor3 = state and lib.Palette.Accent or lib.Palette.Input
							knob.BackgroundColor3 = state and lib.Palette.AccentText or lib.Palette.SubText
							knob.Position = state and UDim2.fromOffset(swW - knSz - 2, 2) or UDim2.fromOffset(2, 2)
						end
						render()
						lib:_regThemeCb(sw, render)

						local function setVal(v, silent)
							local b = v == true
							if b == state then return end
							state = b
							if proxy then proxy.Value = state end
							render()
							if id and lib._favControls[id] and lib._favControls[id]._syncVisual then
								lib._favControls[id]._syncVisual(state)
							end
							if id then lib:_syncFloatingCard(id) end
							if id and lib.Hotkeys[id] then
								lib:_refreshHotkeysOverlay()
							end
							if not silent and type(ecfg.Callback) == "function" then
								pcall(ecfg.Callback, state)
							end
						end

						local rStar, rHk = attachStar(row, favId, allowFav, swW + sc(12), nil, isFavMirror)
						if not isFavMirror and id and lib.FeatureRegistry[id] then lib.FeatureRegistry[id].refreshStar = rStar end

						row.MouseButton1Click:Connect(function() setVal(not state, false) end)
						row.MouseButton2Click:Connect(function() if allowFav and favId then lib:BeginHotkeyBind(favId) end end)

						local rec = pushItem(row, h)
						return {
							Frame = row, _rec = rec, _refreshHkBtn = rHk,
							SetValue = function(_, v, silent) setVal(v, silent) end,
							_syncVisual = function(v) state = v == true; render() end,
							SetTitle = function(_, s) tLbl.Text = tostring(s) end,
							SetDesc = function(_, s) if dLbl then dLbl.Text = tostring(s) end end,
							Destroy = function() row:Destroy() end,
						}

					elseif kind == "Slider" then
						local minV = tonumber(ecfg.Min) or 0
						local maxV = tonumber(ecfg.Max) or 100
						local step = tonumber(ecfg.Step) or 1
						local suffix = ecfg.Suffix and tostring(ecfg.Suffix) or ""
						local val = snapStep((proxy and proxy.Value ~= nil) and proxy.Value or (tonumber(ecfg.Default) or minV), minV, maxV, step)
						local initFrac = maxV > minV and clamp((val - minV) / (maxV - minV), 0, 1) or 0
						local trH = sc(6)
						local knSz = sc(14)
						local rowH = sc(40)

						local row = makeFlatRow("Frame")
						local tLbl = make("TextLabel", {
							Size = UDim2.new(1, (allowFav and -sc(82) or -sc(58)) - hkExtra, 0, sc(16)),
							Position = UDim2.fromOffset(7, sc(2)),
							BackgroundTransparency = 1, Text = eTitle, TextSize = scT(11),
							TextXAlignment = Enum.TextXAlignment.Left, TextTruncate = Enum.TextTruncate.AtEnd,
						}, row)
						lib:_regTheme(tLbl, "TextColor3", "Text")
						lib:_regFont(tLbl)

						local vLbl = make("TextLabel", {
							Size = UDim2.fromOffset(sc(50), sc(16)),
							Position = UDim2.new(1, (allowFav and -sc(24) or -7) - hkExtra, 0, sc(2)),
							AnchorPoint = Vector2.new(1, 0),
							BackgroundTransparency = 1, Text = formatNumber(val, step) .. suffix, TextSize = scT(11),
							TextXAlignment = Enum.TextXAlignment.Right,
						}, row)
						lib:_regTheme(vLbl, "TextColor3", "Accent")
						lib:_regFont(vLbl)

						-- Sharp square track + fill + square thumb matching toggles & window style
						local track = make("Frame", {
							Size = UDim2.new(1, -20, 0, trH),
							Position = UDim2.fromOffset(10, sc(26)),
							BorderSizePixel = 0,
						}, row)
						lib:_regTheme(track, "BackgroundColor3", "Input")

						local fill = make("Frame", {
							Size = UDim2.fromScale(initFrac, 1),
							BorderSizePixel = 0,
						}, track)
						lib:_regTheme(fill, "BackgroundColor3", "Accent")

						local thumb = make("Frame", {
							Size = UDim2.fromOffset(knSz, knSz),
							Position = UDim2.new(initFrac, 0, 0.5, 0),
							AnchorPoint = Vector2.new(0.5, 0.5),
							BackgroundColor3 = Color3.fromRGB(246, 246, 250),
							BorderSizePixel = 1,
							BorderColor3 = Color3.fromRGB(18, 18, 22),
							ZIndex = 4,
						}, track)

						-- Larger invisible hit box centered ONLY on the square thumb (track line never triggers!)
						local thumbHit = make("TextButton", {
							Size = UDim2.fromOffset(sc(28), sc(26)),
							Position = UDim2.fromScale(0.5, 0.5),
							AnchorPoint = Vector2.new(0.5, 0.5),
							BackgroundTransparency = 1,
							Text = "",
							AutoButtonColor = false,
							ZIndex = 5,
						}, thumb)

						local function setVal(nv, silent)
							local snapped = snapStep(tonumber(nv) or minV, minV, maxV, step)
							if snapped == val then return end -- DEDUPLICATED: no UI write, no callback
							val = snapped
							if proxy then proxy.Value = val end
							local frac = maxV > minV and clamp((val - minV) / (maxV - minV), 0, 1) or 0
							fill.Size = UDim2.fromScale(frac, 1)
							thumb.Position = UDim2.new(frac, 0, 0.5, 0)
							vLbl.Text = formatNumber(val, step) .. suffix
							if id and lib._favControls[id] and lib._favControls[id]._syncVisual then
								lib._favControls[id]._syncVisual(val)
							end
							if id then lib:_syncFloatingCard(id) end
							if not silent and type(ecfg.Callback) == "function" then
								pcall(ecfg.Callback, val)
							end
						end

						-- ONLY explicit grab on the square thumb drags the slider (zero accidental scroll grabs!)
						thumbHit.InputBegan:Connect(function(inp)
							if not isPointerDown(inp) then return end
							lib:_beginDrag(inp, {
								deadzone = 0,
								immediate = false,
								scrollRef = tab._scroll,
								onMove = function(pos)
									if not track.Parent then return end
									local frac = clamp((pos.X - track.AbsolutePosition.X) / math.max(1, track.AbsoluteSize.X), 0, 1)
									setVal(minV + (maxV - minV) * frac, false)
								end,
							})
						end)

						local rStar, rHk = attachStar(row, favId, allowFav, 4, sc(1), isFavMirror)
						if not isFavMirror and id and lib.FeatureRegistry[id] then lib.FeatureRegistry[id].refreshStar = rStar end

						local rec = pushItem(row, rowH)
						return {
							Frame = row, _rec = rec, _refreshHkBtn = rHk,
							SetValue = function(_, nv, silent) setVal(nv, silent) end,
							_syncVisual = function(nv)
								local snapped = snapStep(tonumber(nv) or minV, minV, maxV, step)
								val = snapped
								local frac = maxV > minV and clamp((val - minV) / (maxV - minV), 0, 1) or 0
								fill.Size = UDim2.fromScale(frac, 1)
								thumb.Position = UDim2.new(frac, 0, 0.5, 0)
								vLbl.Text = formatNumber(val, step) .. suffix
							end,
							Destroy = function() row:Destroy() end,
						}

					elseif kind == "HueSlider" then
						local val = clamp((proxy and proxy.Value ~= nil) and proxy.Value or (tonumber(ecfg.Default) or 0), 0, 1)
						local lastDeg = round(val * 360)
						local barH = sc(10)
						local knW, knH = sc(12), sc(16)
						local rowH = sc(40)

						local row = makeFlatRow("Frame")
						local tLbl = make("TextLabel", {
							Size = UDim2.new(1, (allowFav and -sc(82) or -sc(58)) - hkExtra, 0, sc(16)),
							Position = UDim2.fromOffset(7, sc(2)),
							BackgroundTransparency = 1, Text = eTitle, TextSize = scT(11),
							TextXAlignment = Enum.TextXAlignment.Left, TextTruncate = Enum.TextTruncate.AtEnd,
						}, row)
						lib:_regTheme(tLbl, "TextColor3", "Text")
						lib:_regFont(tLbl)

						local vLbl = make("TextLabel", {
							Size = UDim2.fromOffset(sc(46), sc(16)),
							Position = UDim2.new(1, (allowFav and -sc(24) or -7) - hkExtra, 0, sc(2)),
							AnchorPoint = Vector2.new(1, 0),
							BackgroundTransparency = 1, Text = tostring(lastDeg) .. "°", TextSize = scT(11),
							TextXAlignment = Enum.TextXAlignment.Right,
						}, row)
						lib:_regTheme(vLbl, "TextColor3", "SubText")
						lib:_regFont(vLbl)

						local bar = make("Frame", {
							Size = UDim2.new(1, -20, 0, barH),
							Position = UDim2.fromOffset(10, sc(24)),
							BackgroundColor3 = Color3.new(1, 1, 1),
							BorderSizePixel = 0,
						}, row)
						make("UIGradient", { Color = HUE_SEQUENCE }, bar)

						-- Sharp square thumb + larger invisible hit box (bar line never triggers!)
						local knob = make("Frame", {
							Size = UDim2.fromOffset(knW, knH),
							Position = UDim2.new(val, 0, 0.5, 0),
							AnchorPoint = Vector2.new(0.5, 0.5),
							BackgroundColor3 = Color3.new(1, 1, 1),
							BorderSizePixel = 1, BorderColor3 = Color3.new(0, 0, 0),
							ZIndex = 4,
						}, bar)
						local knobHit = make("TextButton", {
							Size = UDim2.fromOffset(sc(28), sc(26)),
							Position = UDim2.fromScale(0.5, 0.5),
							AnchorPoint = Vector2.new(0.5, 0.5),
							BackgroundTransparency = 1,
							Text = "", AutoButtonColor = false, ZIndex = 5,
						}, knob)

						local function setVal(nv, silent)
							local clamped = clamp(tonumber(nv) or 0, 0, 1)
							local deg = round(clamped * 360)
							if deg == lastDeg then return end -- DEDUPLICATED by degree
							val = clamped
							lastDeg = deg
							if proxy then proxy.Value = val end
							knob.Position = UDim2.new(val, 0, 0.5, 0)
							vLbl.Text = tostring(deg) .. "°"
							if id and lib._favControls[id] and lib._favControls[id]._syncVisual then
								lib._favControls[id]._syncVisual(val)
							end
							if id then lib:_syncFloatingCard(id) end
							if not silent and type(ecfg.Callback) == "function" then
								pcall(ecfg.Callback, val, Color3.fromHSV(val, 1, 1))
							end
						end

						knobHit.InputBegan:Connect(function(inp)
							if not isPointerDown(inp) then return end
							lib:_beginDrag(inp, {
								deadzone = 0,
								immediate = false,
								scrollRef = tab._scroll,
								onMove = function(pos)
									if not bar.Parent then return end
									setVal((pos.X - bar.AbsolutePosition.X) / math.max(1, bar.AbsoluteSize.X), false)
								end,
							})
						end)

						local rStar, rHk = attachStar(row, favId, allowFav, 4, sc(1), isFavMirror)
						if not isFavMirror and id and lib.FeatureRegistry[id] then lib.FeatureRegistry[id].refreshStar = rStar end

						local rec = pushItem(row, rowH)
						return {
							Frame = row, _rec = rec, _refreshHkBtn = rHk,
							SetValue = function(_, nv, silent) setVal(nv, silent) end,
							_syncVisual = function(nv)
								local clamped = clamp(tonumber(nv) or 0, 0, 1)
								val = clamped
								lastDeg = round(clamped * 360)
								knob.Position = UDim2.new(val, 0, 0.5, 0)
								vLbl.Text = tostring(lastDeg) .. "°"
							end,
							Destroy = function() row:Destroy() end,
						}

					elseif kind == "ColorPicker" then
						local col = (proxy and typeof(proxy.Value) == "Color3") and proxy.Value or (typeof(ecfg.Default) == "Color3" and ecfg.Default or lib.Palette.Accent)
						local h = sc(26)
						local row = makeFlatRow("TextButton", { Text = "", AutoButtonColor = false })

						local tLbl = make("TextLabel", {
							Size = UDim2.new(1, (allowFav and -sc(114) or -sc(88)) - hkExtra, 1, 0),
							Position = UDim2.fromOffset(7, 0),
							BackgroundTransparency = 1, Text = eTitle, TextSize = scT(11),
							TextXAlignment = Enum.TextXAlignment.Left, TextTruncate = Enum.TextTruncate.AtEnd,
						}, row)
						lib:_regTheme(tLbl, "TextColor3", "Text")
						lib:_regFont(tLbl)

						local hexLbl = make("TextLabel", {
							Size = UDim2.fromOffset(sc(56), sc(14)),
							Position = UDim2.new(1, (allowFav and -sc(52) or -sc(32)) - hkExtra, 0.5, 0),
							AnchorPoint = Vector2.new(1, 0.5),
							BackgroundTransparency = 1, Text = colorToHex(col), TextSize = scT(10),
							TextXAlignment = Enum.TextXAlignment.Right,
						}, row)
						lib:_regTheme(hexLbl, "TextColor3", "SubText")
						lib:_regFont(hexLbl)

						local swatch = make("Frame", {
							Size = UDim2.fromOffset(sc(20), sc(14)),
							Position = UDim2.new(1, (allowFav and -sc(26) or -7) - hkExtra, 0.5, 0),
							AnchorPoint = Vector2.new(1, 0.5),
							BackgroundColor3 = col,
							BorderSizePixel = 0,
						}, row)

						local function setVal(nc, silent)
							if typeof(nc) ~= "Color3" then return end
							col = nc
							if proxy then proxy.Value = col end
							swatch.BackgroundColor3 = col
							hexLbl.Text = colorToHex(col)
							if id and lib._favControls[id] and lib._favControls[id]._syncVisual then
								lib._favControls[id]._syncVisual(col)
							end
							if id then lib:_syncFloatingCard(id) end
							if not silent and type(ecfg.Callback) == "function" then
								pcall(ecfg.Callback, col)
							end
						end

						row.MouseButton1Click:Connect(function()
							lib:OpenColorPicker({
								Title = eTitle,
								Color = col,
								OnLive = ecfg.LiveUpdate and function(c) setVal(c, false) end or nil,
								OnApply = function(c) setVal(c, false) end,
								OnCancel = ecfg.LiveUpdate and function(orig) setVal(orig, false) end or nil,
							})
						end)
						row.MouseButton2Click:Connect(function()
							if allowFav and favId then lib:BeginHotkeyBind(favId) end
						end)

						local rStar, rHk = attachStar(row, favId, allowFav, 4, nil, isFavMirror)
						if not isFavMirror and id and lib.FeatureRegistry[id] then lib.FeatureRegistry[id].refreshStar = rStar end

						local rec = pushItem(row, h)
						return {
							Frame = row, _rec = rec, _refreshHkBtn = rHk,
							SetValue = function(_, nc, silent) setVal(nc, silent) end,
							_syncVisual = function(nc)
								if typeof(nc) ~= "Color3" then return end
								col = nc
								swatch.BackgroundColor3 = col
								hexLbl.Text = colorToHex(col)
							end,
							Destroy = function() row:Destroy() end,
						}

					elseif kind == "Dropdown" then
						local options = ecfg.Options or {}
						local multi = ecfg.Multi == true
						local val = (proxy and proxy.Value ~= nil) and proxy.Value or ecfg.Default
						if multi and type(val) ~= "table" then val = {} end
						local h = sc(26)

						local row = makeFlatRow("TextButton", { Text = "", AutoButtonColor = false })
						local tLbl = make("TextLabel", {
							Size = UDim2.new(0.46, -7, 1, 0),
							Position = UDim2.fromOffset(7, 0),
							BackgroundTransparency = 1, Text = eTitle, TextSize = scT(11),
							TextXAlignment = Enum.TextXAlignment.Left, TextTruncate = Enum.TextTruncate.AtEnd,
						}, row)
						lib:_regTheme(tLbl, "TextColor3", "Text")
						lib:_regFont(tLbl)

						local vLbl = make("TextLabel", {
							Size = UDim2.new(0.54, (allowFav and -sc(28) or -8) - hkExtra, 1, 0),
							Position = UDim2.new(1, (allowFav and -sc(24) or -7) - hkExtra, 0, 0),
							AnchorPoint = Vector2.new(1, 0),
							BackgroundTransparency = 1, Text = "--", TextSize = scT(11),
							TextXAlignment = Enum.TextXAlignment.Right, TextTruncate = Enum.TextTruncate.AtEnd,
						}, row)
						lib:_regTheme(vLbl, "TextColor3", "Accent")
						lib:_regFont(vLbl)

						local function fmt()
							if multi and type(val) == "table" then
								local list = {}
								for _, opt in ipairs(options) do
									if val[opt] then table.insert(list, tostring(opt)) end
								end
								return #list > 0 and table.concat(list, ", ") or "--"
							end
							return (val ~= nil and tostring(val) ~= "") and tostring(val) or "--"
						end
						vLbl.Text = fmt()

						local function setVal(nv, silent)
							val = nv
							if proxy then proxy.Value = val end
							vLbl.Text = fmt()
							if id and lib._favControls[id] and lib._favControls[id]._syncVisual then
								lib._favControls[id]._syncVisual(val)
							end
							if id then lib:_syncFloatingCard(id) end
							if not silent and type(ecfg.Callback) == "function" then
								pcall(ecfg.Callback, val)
							end
						end

						row.MouseButton1Click:Connect(function()
							lib:_openDropdownPicker({
								Title = eTitle, Options = options, Multi = multi, Selected = val,
								Searchable = ecfg.Searchable, SearchPlaceholder = ecfg.SearchPlaceholder,
								FavKey = ecfg.FavKey,
								OnSelect = function(picked) setVal(picked, false) end,
							})
						end)
						row.MouseButton2Click:Connect(function()
							if allowFav and favId then lib:BeginHotkeyBind(favId) end
						end)

						local rStar, rHk = attachStar(row, favId, allowFav, 4, nil, isFavMirror)
						if not isFavMirror and id and lib.FeatureRegistry[id] then lib.FeatureRegistry[id].refreshStar = rStar end

						local rec = pushItem(row, h)
						return {
							Frame = row, _rec = rec, _refreshHkBtn = rHk,
							SetValue = function(_, nv, silent) setVal(nv, silent) end,
							_syncVisual = function(nv)
								val = nv
								vLbl.Text = fmt()
							end,
							SetOptions = function(_, no) options = type(no) == "table" and no or {}; vLbl.Text = fmt() end,
							Destroy = function() row:Destroy() end,
						}

					elseif kind == "Input" then
						local rowH = sc(44)
						local tbH = sc(22)
						local row = makeFlatRow("Frame")
						local tLbl = make("TextLabel", {
							Size = UDim2.new(1, (allowFav and -sc(34) or -14) - hkExtra, 0, sc(16)), Position = UDim2.fromOffset(7, sc(2)),
							BackgroundTransparency = 1, Text = eTitle, TextSize = scT(11),
							TextXAlignment = Enum.TextXAlignment.Left, TextTruncate = Enum.TextTruncate.AtEnd,
						}, row)
						lib:_regTheme(tLbl, "TextColor3", "SubText")
						lib:_regFont(tLbl)

						local tb = make("TextBox", {
							Size = UDim2.new(1, -14, 0, tbH), Position = UDim2.fromOffset(7, sc(19)),
							BorderSizePixel = 0,
							Text = (proxy and proxy.Value ~= nil) and tostring(proxy.Value) or tostring(ecfg.Default or ""),
							PlaceholderText = tostring(ecfg.Placeholder or ""),
							ClearTextOnFocus = ecfg.ClearOnFocus == true,
							TextSize = scT(11), TextXAlignment = Enum.TextXAlignment.Left,
						}, row)
						padTextBox(tb, 6)
						lib:_regTheme(tb, "BackgroundColor3", "Input")
						lib:_regTheme(tb, "TextColor3", "Text")
						lib:_regTheme(tb, "PlaceholderColor3", "SubText")
						lib:_regFont(tb)

						local rStar, rHk = attachStar(row, favId, allowFav, 4, sc(1), isFavMirror)
						if not isFavMirror and id and lib.FeatureRegistry[id] then lib.FeatureRegistry[id].refreshStar = rStar end

						if type(ecfg.OnChanged) == "function" then
							tb:GetPropertyChangedSignal("Text"):Connect(function() pcall(ecfg.OnChanged, tb.Text) end)
						end
						tb.FocusLost:Connect(function(enter)
							local txt = tb.Text
							if ecfg.Numeric then
								local n = tonumber(txt)
								txt = n and tostring(n) or ""
								tb.Text = txt
							end
							if proxy then proxy.Value = txt end
							if id then lib:_syncFloatingCard(id) end
							if type(ecfg.Callback) == "function" then pcall(ecfg.Callback, txt, enter) end
							if ecfg.ClearOnSubmit then tb.Text = "" end
						end)

						local rec = pushItem(row, rowH)
						return {
							Frame = row, _rec = rec, _refreshHkBtn = rHk,
							SetValue = function(_, v)
								tb.Text = tostring(v or "")
								if proxy then proxy.Value = tb.Text end
								if id then lib:_syncFloatingCard(id) end
							end,
							Destroy = function() row:Destroy() end,
						}

					elseif kind == "Collapsible" then
						local isOpen = ecfg.DefaultOpen == true
						local hdrH = sc(25)
						local box = makeFlatRow("Frame", { ClipsDescendants = true })
						local hdrBtn = make("TextButton", {
							Size = UDim2.new(1, 0, 0, hdrH), BackgroundTransparency = 1, Text = "", AutoButtonColor = false,
						}, box)
						local hLbl = make("TextLabel", {
							Size = UDim2.new(1, -sc(26), 1, 0), Position = UDim2.fromOffset(7, 0),
							BackgroundTransparency = 1, Text = eTitle, TextSize = scT(11),
							TextXAlignment = Enum.TextXAlignment.Left, TextTruncate = Enum.TextTruncate.AtEnd,
						}, hdrBtn)
						lib:_regTheme(hLbl, "TextColor3", "Text")
						lib:_regFont(hLbl)
						local iconImg = lib:_makeIcon(isOpen and "chevron_down" or "chevron_right", {
							Size = UDim2.fromOffset(sc(13), sc(13)),
							Position = UDim2.new(1, -6, 0.5, 0),
							AnchorPoint = Vector2.new(1, 0.5),
						}, hdrBtn)
						lib:_regTheme(iconImg, "ImageColor3", "SubText")

						local bodyText = (proxy and proxy.Content) or tostring(ecfg.Content or "")
						if type(ecfg.Items) == "table" and bodyText == "" then
							bodyText = table.concat(ecfg.Items, "\n")
						end
						local cLbl = make("TextLabel", {
							Size = UDim2.new(1, -14, 0, 0), Position = UDim2.fromOffset(7, hdrH),
							BackgroundTransparency = 1, Text = bodyText, TextSize = scT(11),
							TextWrapped = true, TextXAlignment = Enum.TextXAlignment.Left, TextYAlignment = Enum.TextYAlignment.Top,
							Visible = isOpen,
						}, box)
						lib:_regTheme(cLbl, "TextColor3", "SubText")
						lib:_regFont(cLbl)

						local function measureFn(innerW)
							if not isOpen then return hdrH end
							local th = measureTextH(cLbl.Text, scT(11), lib.Font, innerW - 14)
							cLbl.Size = UDim2.fromOffset(innerW - 14, th)
							return hdrH + th + 6
						end

						hdrBtn.MouseButton1Click:Connect(function()
							isOpen = not isOpen
							cLbl.Visible = isOpen
							lib:_setIcon(iconImg, isOpen and "chevron_down" or "chevron_right")
							sec._dirty = true
							tab:markLayoutDirty()
						end)

						local rec = pushItem(box, measureFn)
						return {
							Frame = box, _rec = rec,
							SetContent = function(_, s)
								cLbl.Text = type(s) == "table" and table.concat(s, "\n") or tostring(s or "")
								if isOpen then sec._dirty = true; tab:markLayoutDirty() end
							end,
							SetOpen = function(_, flag)
								isOpen = flag == true
								cLbl.Visible = isOpen
								lib:_setIcon(iconImg, isOpen and "chevron_down" or "chevron_right")
								sec._dirty = true
								tab:markLayoutDirty()
							end,
							Destroy = function() box:Destroy() end,
						}

					elseif kind == "List" then
						-- VIRTUALIZED List: fixed viewport pool (only visible rows exist as Instances!)
						local items = ecfg.Items or {}
						local selIdx = 0
						if ecfg.Default ~= nil then
							for i = 1, #items do
								if items[i] == ecfg.Default then selIdx = i; break end
							end
						end
						local maxH = sc(tonumber(ecfg.MaxHeight) or 110)
						local ROW_H, ROW_GAP = sc(22), 2
						local ROW_STEP = ROW_H + ROW_GAP
						local scH = math.min(maxH, math.max(sc(24), #items * ROW_STEP))
						local maxVisRows = math.max(1, math.ceil(maxH / ROW_STEP) + 2)

						local box = makeFlatRow("Frame")
						local tLbl = make("TextLabel", {
							Size = UDim2.new(1, (allowFav and -sc(34) or -14) - hkExtra, 0, sc(16)), Position = UDim2.fromOffset(7, 2),
							BackgroundTransparency = 1, Text = eTitle, TextSize = scT(11),
							TextXAlignment = Enum.TextXAlignment.Left, TextTruncate = Enum.TextTruncate.AtEnd,
						}, box)
						lib:_regTheme(tLbl, "TextColor3", "SubText")
						lib:_regFont(tLbl)

						local rStar, rHk = attachStar(box, favId, allowFav, 4, sc(1), isFavMirror)
						if not isFavMirror and id and lib.FeatureRegistry[id] then lib.FeatureRegistry[id].refreshStar = rStar end

						local scFrame = make("ScrollingFrame", {
							Size = UDim2.new(1, -10, 0, scH), Position = UDim2.fromOffset(5, sc(19)),
							BackgroundTransparency = 1, BorderSizePixel = 0, ScrollBarThickness = 2,
							CanvasSize = UDim2.fromOffset(0, #items * ROW_STEP),
							ScrollingDirection = Enum.ScrollingDirection.Y,
						}, box)
						lib:_regTheme(scFrame, "ScrollBarImageColor3", "Accent")

						local pool = {} -- array of { btn = TextButton, itemIdx = number }
						local function styleRow(btn, active)
							btn.BackgroundColor3 = active and lib.Palette.Accent or lib.Palette.Input
							btn.TextColor3 = active and lib.Palette.AccentText or lib.Palette.Text
						end

						local lastFirst = -1
						local function renderVisible(force)
							local cp = scFrame.CanvasPosition
							local cy = cp and cp.Y or 0
							local first = math.max(1, math.floor(cy / ROW_STEP))
							if not force and first == lastFirst then return end
							lastFirst = first
							local total = #items
							for slot = 1, maxVisRows do
								local idx = first + slot - 1
								local entry = pool[slot]
								if idx <= total then
									entry.itemIdx = idx
									entry.btn.Position = UDim2.fromOffset(0, (idx - 1) * ROW_STEP)
									entry.btn.Text = "  " .. tostring(items[idx])
									entry.btn.Visible = true
									styleRow(entry.btn, idx == selIdx)
								else
									entry.itemIdx = 0
									entry.btn.Visible = false
								end
							end
						end

						for slot = 1, maxVisRows do
							local b = make("TextButton", {
								Size = UDim2.new(1, -4, 0, ROW_H),
								BorderSizePixel = 0, TextSize = scT(11),
								TextXAlignment = Enum.TextXAlignment.Left,
								TextTruncate = Enum.TextTruncate.AtEnd,
								AutoButtonColor = false,
								Visible = false,
							}, scFrame)
							lib:_regFont(b)
							local entry = { btn = b, itemIdx = 0 }
							pool[slot] = entry
							b.MouseButton1Click:Connect(function()
								local idx = entry.itemIdx
								if idx < 1 or idx > #items then return end
								local prev = selIdx
								selIdx = idx
								for s = 1, maxVisRows do
									local e = pool[s]
									if e.itemIdx == prev then styleRow(e.btn, false)
									elseif e.itemIdx == idx then styleRow(e.btn, true) end
								end
								local val = items[idx]
								if proxy then proxy.Value = val end
								if id and lib._favControls[id] and lib._favControls[id]._syncVisual then
									lib._favControls[id]._syncVisual(val)
								end
								if id then lib:_syncFloatingCard(id) end
								if type(ecfg.Callback) == "function" then pcall(ecfg.Callback, val, idx) end
							end)
						end

						local function syncPool(newItems)
							if newItems then
								local prevVal = (selIdx >= 1 and items[selIdx]) or (proxy and proxy.Value)
								items = newItems
								selIdx = 0
								if prevVal ~= nil then
									for i = 1, #items do
										if items[i] == prevVal then selIdx = i; break end
									end
								end
							end
							scFrame.CanvasSize = UDim2.fromOffset(0, #items * ROW_STEP)
							scH = math.min(maxH, math.max(sc(24), #items * ROW_STEP))
							scFrame.Size = UDim2.new(1, -10, 0, scH)
							renderVisible(true)
						end

						scFrame:GetPropertyChangedSignal("CanvasPosition"):Connect(function()
							renderVisible(false)
						end)
						syncPool()
						lib:_regThemeCb(scFrame, function() renderVisible(true) end)

						local rec = pushItem(box, function() return sc(24) + scH end)
						return {
							Frame = box, _rec = rec, _refreshHkBtn = rHk,
							SetValue = function(_, nv, silent)
								selIdx = 0
								for i = 1, #items do
									if items[i] == nv then selIdx = i; break end
								end
								if proxy then proxy.Value = nv end
								renderVisible(true)
								if id and lib._favControls[id] and lib._favControls[id]._syncVisual then
									lib._favControls[id]._syncVisual(nv)
								end
								if id then lib:_syncFloatingCard(id) end
								if not silent and type(ecfg.Callback) == "function" then pcall(ecfg.Callback, nv, selIdx) end
							end,
							_syncVisual = function(nv)
								selIdx = 0
								for i = 1, #items do
									if items[i] == nv then selIdx = i; break end
								end
								renderVisible(true)
							end,
							SetItems = function(_, ni)
								syncPool(ni)
								sec._dirty = true
								tab:markLayoutDirty()
							end,
							Destroy = function() box:Destroy() end,
						}

					elseif kind == "Image" then
						local imgH = tonumber(ecfg.Height) or 64
						local topOff = ecfg.Title and 18 or 0
						local box = makeFlatRow("Frame")
						if ecfg.Title then
							local tLbl = make("TextLabel", {
								Size = UDim2.new(1, -14, 0, 16), Position = UDim2.fromOffset(7, 2),
								BackgroundTransparency = 1, Text = tostring(ecfg.Title), TextSize = 11,
								TextXAlignment = Enum.TextXAlignment.Left,
							}, box)
							lib:_regTheme(tLbl, "TextColor3", "SubText")
							lib:_regFont(tLbl)
						end
						local img = make("ImageLabel", {
							Size = UDim2.new(1, -10, 0, imgH - 6), Position = UDim2.fromOffset(5, topOff + 3),
							BackgroundTransparency = 1, ScaleType = ecfg.ScaleType or Enum.ScaleType.Fit,
							Image = tostring(ecfg.Image or ""),
						}, box)
						local rec = pushItem(box, topOff + imgH)
						return {
							Frame = box, _rec = rec,
							SetImage = function(_, asset) img.Image = tostring(asset or "") end,
							Destroy = function() box:Destroy() end,
						}

					elseif kind == "Status" then
						local stateName = tostring(ecfg.State or "info")
						local dotTok = stateName == "ok" and "Ok" or (stateName == "err" and "Err" or (stateName == "warn" and "Warn" or "Info"))
						local rowH = sc(24)
						local dotSz = sc(6)
						local row = makeFlatRow("Frame")
						local dot = make("Frame", {
							Size = UDim2.fromOffset(dotSz, dotSz), Position = UDim2.new(0, 7, 0.5, 0),
							AnchorPoint = Vector2.new(0, 0.5), BorderSizePixel = 0,
						}, row)
						lib:_regTheme(dot, "BackgroundColor3", dotTok)
						local tLbl = make("TextLabel", {
							Size = UDim2.new(0.45, -sc(16), 1, 0), Position = UDim2.fromOffset(sc(18), 0),
							BackgroundTransparency = 1, Text = eTitle, TextSize = scT(11),
							TextXAlignment = Enum.TextXAlignment.Left, TextTruncate = Enum.TextTruncate.AtEnd,
						}, row)
						lib:_regTheme(tLbl, "TextColor3", "SubText")
						lib:_regFont(tLbl)
						local sLbl = make("TextLabel", {
							Size = UDim2.new(0.55, -7, 1, 0), Position = UDim2.new(1, -7, 0, 0),
							AnchorPoint = Vector2.new(1, 0), BackgroundTransparency = 1,
							Text = tostring(ecfg.Text or ""), TextSize = scT(11),
							TextXAlignment = Enum.TextXAlignment.Right, TextTruncate = Enum.TextTruncate.AtEnd,
						}, row)
						lib:_regTheme(sLbl, "TextColor3", "Text")
						lib:_regFont(sLbl)

						local rec = pushItem(row, rowH)
						return {
							Frame = row, _rec = rec,
							SetStatus = function(_, text, st)
								if text ~= nil then sLbl.Text = tostring(text) end
								if st then
									local tok = st == "ok" and "Ok" or (st == "err" and "Err" or (st == "warn" and "Warn" or "Info"))
									dot.BackgroundColor3 = lib.Palette[tok] or lib.Palette.Accent
								end
							end,
							Destroy = function() row:Destroy() end,
						}

					elseif kind == "Paragraph" then
						local row = makeFlatRow("Frame")
						local tLbl = make("TextLabel", {
							Size = UDim2.new(1, -14, 0, sc(15)), Position = UDim2.fromOffset(7, 4),
							BackgroundTransparency = 1, Text = eTitle, TextSize = scT(11),
							TextXAlignment = Enum.TextXAlignment.Left, TextTruncate = Enum.TextTruncate.AtEnd,
						}, row)
						lib:_regTheme(tLbl, "TextColor3", "Text")
						lib:_regFont(tLbl)
						local cLbl = make("TextLabel", {
							Size = UDim2.new(1, -14, 0, sc(15)), Position = UDim2.fromOffset(7, sc(20)),
							BackgroundTransparency = 1, Text = tostring(ecfg.Content or ""), TextSize = scT(11),
							TextWrapped = true, TextXAlignment = Enum.TextXAlignment.Left, TextYAlignment = Enum.TextYAlignment.Top,
						}, row)
						lib:_regTheme(cLbl, "TextColor3", "SubText")
						lib:_regFont(cLbl)

						local function measureFn(innerW)
							local ch = measureTextH(cLbl.Text, scT(11), lib.Font, innerW - 14)
							cLbl.Size = UDim2.fromOffset(innerW - 14, ch)
							return sc(25) + ch
						end

						local rec = pushItem(row, measureFn)
						return {
							Frame = row, _rec = rec,
							SetTitle = function(_, s) tLbl.Text = tostring(s or "") end,
							SetContent = function(_, s)
								cLbl.Text = tostring(s or "")
								sec._dirty = true
								tab:markLayoutDirty()
							end,
							Destroy = function() row:Destroy() end,
						}
					end
					return nil
				end

				function sec:_addMirrorControl(kind, ecfg)
					ecfg._noCounter = true
					ecfg.Favorite = (ecfg._favRemoveId ~= nil)
					self._dirty = true
					local owner = lib:_newOwner(tab)
					local ctrl = lib:_withOwner(owner, tab, function()
						return self:_createElementDirect(kind, ecfg, nil, nil)
					end)
					if ctrl then
						local origDestroy = ctrl.Destroy
						ctrl._owner = owner
						ctrl.Destroy = function()
							lib:_releaseOwner(owner)
							if origDestroy then origDestroy() end
						end
					end
					return ctrl
				end

				function sec:_removeMirrorControl(ctrl)
					if not ctrl then return end
					for i = #self._items, 1, -1 do
						if self._items[i] == ctrl._rec or self._items[i].frame == ctrl.Frame then
							table.remove(self._items, i)
							break
						end
					end
					self._dirty = true
					if ctrl._owner then lib:_releaseOwner(ctrl._owner); ctrl._owner = nil end
					if ctrl.Destroy then pcall(ctrl.Destroy) end
				end

				local function addControl(kind, ecfg, isFeature)
					ecfg = ecfg or {}
					local id = (isFeature and not ecfg._noCounter) and makeId(kind, ecfg) or nil
					local proxy = { Value = ecfg.Default, Content = ecfg.Content, _raw = nil }
					local alreadyMat = tab._materialized
					if isFeature and not ecfg._noCounter then
						lib:_bumpCounter(alreadyMat)
					end

					if kind == "Toggle" then
						proxy.Value = ecfg.Default == true
						function proxy:SetValue(v, silent)
							self.Value = v == true
							if self._raw and self._raw.SetValue then self._raw:SetValue(self.Value, silent)
							elseif not silent and type(ecfg.Callback) == "function" then pcall(ecfg.Callback, self.Value) end
						end
						function proxy:GetValue() return self.Value == true end
					elseif kind == "Slider" or kind == "HueSlider" then
						proxy.Value = tonumber(ecfg.Default) or (ecfg.Min or 0)
						function proxy:SetValue(v, silent)
							self.Value = tonumber(v) or self.Value
							if self._raw and self._raw.SetValue then self._raw:SetValue(self.Value, silent)
							elseif not silent and type(ecfg.Callback) == "function" then pcall(ecfg.Callback, self.Value) end
						end
						function proxy:GetValue() return self.Value end
					elseif kind == "ColorPicker" then
						proxy.Value = typeof(ecfg.Default) == "Color3" and ecfg.Default or lib.Palette.Accent
						function proxy:SetValue(c, silent)
							if typeof(c) ~= "Color3" then return end
							self.Value = c
							if self._raw and self._raw.SetValue then self._raw:SetValue(c, silent)
							elseif not silent and type(ecfg.Callback) == "function" then pcall(ecfg.Callback, c) end
						end
						function proxy:GetValue() return self.Value end
					elseif kind == "Dropdown" then
						function proxy:SetValue(v, silent)
							self.Value = v
							if self._raw and self._raw.SetValue then self._raw:SetValue(v, silent)
							elseif not silent and type(ecfg.Callback) == "function" then pcall(ecfg.Callback, v) end
						end
						function proxy:SetOptions(o) ecfg.Options = o; if self._raw and self._raw.SetOptions then self._raw:SetOptions(o) end end
						function proxy:GetValue() return self.Value end
					elseif kind == "Input" then
						proxy.Value = tostring(ecfg.Default or "")
						function proxy:SetValue(v) self.Value = tostring(v or ""); if self._raw and self._raw.SetValue then self._raw:SetValue(self.Value) end end
						function proxy:GetValue() return self.Value end
					elseif kind == "Collapsible" then
						function proxy:SetContent(s) self.Content = s; if self._raw and self._raw.SetContent then self._raw:SetContent(s) end end
						function proxy:SetOpen(f) if self._raw and self._raw.SetOpen then self._raw:SetOpen(f) end end
					elseif kind == "List" then
						function proxy:SetValue(v, silent)
							self.Value = v
							if self._raw and self._raw.SetValue then self._raw:SetValue(v, silent)
							elseif not silent and type(ecfg.Callback) == "function" then pcall(ecfg.Callback, v) end
						end
						function proxy:SetItems(it) ecfg.Items = it; if self._raw and self._raw.SetItems then self._raw:SetItems(it) end end
						function proxy:GetValue() return self.Value end
					elseif kind == "Image" then
						function proxy:SetImage(a) ecfg.Image = a; if self._raw and self._raw.SetImage then self._raw:SetImage(a) end end
					elseif kind == "Status" then
						function proxy:SetStatus(t, s) ecfg.Text = t; ecfg.State = s; if self._raw and self._raw.SetStatus then self._raw:SetStatus(t, s) end end
					elseif kind == "Paragraph" then
						function proxy:SetTitle(s) ecfg.Title = s; if self._raw and self._raw.SetTitle then self._raw:SetTitle(s) end end
						function proxy:SetContent(s) ecfg.Content = s; if self._raw and self._raw.SetContent then self._raw:SetContent(s) end end
					end

					function proxy:SetTitle(s) ecfg.Title = s; if self._raw and self._raw.SetTitle then self._raw:SetTitle(s) end end
					function proxy:SetDesc(s) ecfg.Description = s; if self._raw and self._raw.SetDesc then self._raw:SetDesc(s) end end

					local destroyed = false
					local loadedFlag = alreadyMat
					function proxy:Destroy()
						if destroyed then return end
						destroyed = true
						local raw = self._raw
						self._raw = nil
						if raw then
							for i = #sec._items, 1, -1 do
								if sec._items[i] == raw._rec or sec._items[i].frame == raw.Frame then
									table.remove(sec._items, i)
									break
								end
							end
							if raw.Destroy then pcall(raw.Destroy) end
						end
						if id then
							lib:_unregisterFeature(id, loadedFlag)
						end
						sec._dirty = true
						tab:markLayoutDirty()
					end

					if id then
						registerMeta(id, {
							id = id, kind = kind, title = tostring(ecfg.Title or ecfg.Name or kind), cfg = ecfg,
							getValue = function() return proxy.Value end,
							setValue = function(v) proxy:SetValue(v, false) end,
							submitInput = kind == "Input" and function(txt, enter)
								if ecfg.Numeric then
									local n = tonumber(txt)
									txt = n and tostring(n) or ""
								end
								proxy:SetValue(txt)
								if type(ecfg.Callback) == "function" then pcall(ecfg.Callback, txt, enter) end
							end or nil,
							toggle = kind == "Toggle" and function() proxy:SetValue(not proxy.Value, false) end or nil,
							trigger = kind == "Button" and function() if type(ecfg.Callback) == "function" then pcall(ecfg.Callback) end end or nil,
						})
					end

					enqueueOrRun(function()
						if destroyed then return end
						local owner = lib:_newOwner(tab)
						local raw = lib:_withOwner(owner, tab, function()
							return sec:_createElementDirect(kind, ecfg, proxy, id)
						end)
						if raw then
							local origDestroy = raw.Destroy
							raw._owner = owner
							raw.Destroy = function()
								lib:_releaseOwner(owner)
								if origDestroy then origDestroy() end
							end
						end
						proxy._raw = raw
						sec._dirty = true
						if isFeature and not ecfg._noCounter and not loadedFlag then
							loadedFlag = true
							lib:_markFeatureLoaded()
						end
						if loadedFlag then
							tab:markLayoutDirty()
						end
					end)

					return proxy
				end

				function sec:AddButton(c) return addControl("Button", c, true) end
				function sec:AddToggle(c) return addControl("Toggle", c, true) end
				function sec:AddSlider(c) return addControl("Slider", c, true) end
				function sec:AddHueSlider(c) return addControl("HueSlider", c, true) end
				function sec:AddColorPicker(c) return addControl("ColorPicker", c, true) end
				function sec:AddDropdown(c) return addControl("Dropdown", c, true) end
				function sec:AddInput(c) return addControl("Input", c, true) end
				function sec:AddList(c) return addControl("List", c, true) end
				function sec:AddCollapsible(c) return addControl("Collapsible", c, false) end
				function sec:AddImage(c) return addControl("Image", c, false) end
				function sec:AddStatus(c) return addControl("Status", c, false) end
				function sec:AddParagraph(c) return addControl("Paragraph", c, false) end

				if tab._materialized and win.ActiveTab == tab then
					tab:_layoutColumns(win._curW)
				end
				return sec
			end

			if tIdx == 1 then win:SelectTab(tab) end
			return tab
		end

		return win
	end

	function lib:Destroy()
		if self.Destroyed then return end
		self.Destroyed = true
		self:_stopDrag()
		self:CloseModal()
		for _, c in ipairs(self._conns) do pcall(function() c:Disconnect() end) end
		table.clear(self._conns)
		table.clear(self._themeRegs)
		table.clear(self._themeCbs)
		table.clear(self._fontRegs)
		table.clear(self._hotkeyByKey)
		table.clear(self._hotkeyIds)
		table.clear(self._autoIds)
		table.clear(self._toasts)
		table.clear(self.FeatureRegistry)
		table.clear(self.FeatureOrder)
		table.clear(self._favControls)
		table.clear(self._floatingCards)
		table.clear(self._movedInputs)
		table.clear(self.Favorites)
		table.clear(self.FavoriteSet)
		table.clear(self.Hotkeys)
		table.clear(self.FloatingHotkeys)
		table.clear(self.FloatingEnabled)
		if self._window and self._window.Tabs then
			for _, t in ipairs(self._window.Tabs) do
				table.clear(t._themeRegs)
				table.clear(t._themeCbs)
				table.clear(t._fontRegs)
				table.clear(t._queue)
			end
		end
		local instRegistry = getInstanceRegistry()
		if self._guiName and instRegistry[self._guiName] == self then
			instRegistry[self._guiName] = nil
		end
		if fhkGui then pcall(function() fhkGui:Destroy() end) end
		if hkGui then pcall(function() hkGui:Destroy() end) end
		if screenGui then pcall(function() screenGui:Destroy() end) end
	end

	return lib
end

return MusagetUI
