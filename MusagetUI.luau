--!nocheck
-- Musaget Ui v1.0 | ultra-lightweight, zero-animation Luau UI library
-- 3-color theme (Primary / Secondary / Accent) + Transparency + Font switching
-- Single shared RenderStepped gesture loop, lazy tab materialization, adaptive 1/3 columns

local Players = game:GetService("Players")
local RunService = game:GetService("RunService")
local UserInputService = game:GetService("UserInputService")

local MusagetUI = {
	Version = "1.0",
	Name = "Musaget Ui",
}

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
	return Color3.new(
		a.R + (b.R - a.R) * t,
		a.G + (b.G - a.G) * t,
		a.B + (b.B - a.B) * t
	)
end

local function resolveHueLumColor(hue, lum)
	local h = clamp(tonumber(hue) or 0, 0, 1)
	local l = clamp(tonumber(lum) or 0.5, 0, 1)
	local base = Color3.fromHSV(h, 1, 1)
	if l <= 0.5 then
		return lerpColor(Color3.new(0, 0, 0), base, l * 2)
	end
	return lerpColor(base, Color3.new(1, 1, 1), (l - 0.5) * 2)
end

local function colorToHueLum(c)
	local h, s, v = c:ToHSV()
	if s < 0.001 then
		return 0, v
	end
	-- Approximate inverse of black -> HSV(h,1,1) -> white ramp
	if v < 0.999 then
		return h, clamp(v * 0.5, 0, 0.5)
	end
	return h, clamp(0.5 + (1 - s) * 0.5, 0.5, 1)
end

local function colorToHex(c)
	return string.format("#%02X%02X%02X",
		clamp(round(c.R * 255), 0, 255),
		clamp(round(c.G * 255), 0, 255),
		clamp(round(c.B * 255), 0, 255)
	)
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

local function isLightColor(c)
	return luminance(c) > 0.58
end

local function derivePalette(primary, secondary, accent, transparency)
	local p = typeof(primary) == "Color3" and primary or Color3.fromRGB(20, 20, 22)
	local s = typeof(secondary) == "Color3" and secondary or Color3.fromRGB(32, 32, 36)
	local a = typeof(accent) == "Color3" and accent or Color3.fromRGB(96, 205, 255)
	local tr = clamp(tonumber(transparency) or 0, 0, 0.85)

	local darkP = not isLightColor(p)
	local darkS = not isLightColor(s)
	local textCol = darkS and Color3.fromRGB(238, 238, 242) or Color3.fromRGB(22, 22, 26)
	local headerText = darkP and Color3.fromRGB(242, 242, 246) or Color3.fromRGB(20, 20, 24)
	local subText = darkS and Color3.fromRGB(162, 166, 176) or Color3.fromRGB(88, 92, 102)
	local element = darkS and lerpColor(s, Color3.new(1, 1, 1), 0.08) or lerpColor(s, Color3.new(0, 0, 0), 0.08)
	local elementHover = darkS and lerpColor(s, Color3.new(1, 1, 1), 0.14) or lerpColor(s, Color3.new(0, 0, 0), 0.14)
	local border = darkS and lerpColor(s, Color3.new(1, 1, 1), 0.16) or lerpColor(s, Color3.new(0, 0, 0), 0.18)
	local inputBg = darkS and lerpColor(s, Color3.new(0, 0, 0), 0.25) or Color3.new(1, 1, 1)
	local accentText = isLightColor(a) and Color3.fromRGB(16, 18, 22) or Color3.fromRGB(246, 246, 250)

	return {
		Primary = p,
		Secondary = s,
		Accent = a,
		Transparency = tr,
		Element = element,
		ElementHover = elementHover,
		Input = inputBg,
		Border = border,
		Text = textCol,
		HeaderText = headerText,
		SubText = subText,
		AccentText = accentText,
		Ok = Color3.fromRGB(84, 205, 130),
		Warn = Color3.fromRGB(240, 190, 75),
		Err = Color3.fromRGB(235, 85, 85),
		Info = a,
	}
end

local function make(className, props, parent)
	local obj = Instance.new(className)
	if props then
		for k, v in pairs(props) do
			obj[k] = v
		end
	end
	if parent then
		obj.Parent = parent
	end
	return obj
end

local function corner(parent, px)
	return make("UICorner", { CornerRadius = UDim.new(0, px or 4) }, parent)
end

local function stroke(parent, color, thickness, transparency)
	return make("UIStroke", {
		ApplyStrokeMode = Enum.ApplyStrokeMode.Border,
		Color = color,
		Thickness = thickness or 1,
		Transparency = transparency or 0,
	}, parent)
end

local function padding(parent, l, r, t, b)
	return make("UIPadding", {
		PaddingLeft = UDim.new(0, l or 0),
		PaddingRight = UDim.new(0, r or l or 0),
		PaddingTop = UDim.new(0, t or l or 0),
		PaddingBottom = UDim.new(0, b or t or l or 0),
	}, parent)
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
	if okCg and cg then
		local okCheck = pcall(function() return cg:GetFullName() end)
		if okCheck then return cg end
	end
	local lp = Players.LocalPlayer
	return lp and (lp:FindFirstChildOfClass("PlayerGui") or lp:WaitForChild("PlayerGui", 10))
end

local function getKeyName(inp)
	if inp.KeyCode and inp.KeyCode ~= Enum.KeyCode.Unknown then
		return inp.KeyCode.Name
	end
	return nil
end

local function formatNumber(val, step)
	if step and step < 1 then
		local decimals = 0
		local s = tostring(step)
		local dot = s:find("%.")
		if dot then
			decimals = #s - dot
		end
		return string.format("%." .. tostring(decimals) .. "f", val)
	end
	return tostring(round(val))
end

local function snapStep(val, minV, maxV, step)
	local s = (step and step > 0) and step or 1
	local snapped = minV + round((val - minV) / s) * s
	return clamp(snapped, minV, maxV)
end

-- ============================================================================
-- Presets: Themes, Fonts, Minimal Icons
-- ============================================================================

MusagetUI.Presets = {
	Darker = {
		Primary = Color3.fromRGB(16, 16, 18),
		Secondary = Color3.fromRGB(26, 26, 30),
		Accent = Color3.fromRGB(96, 205, 255),
	},
	Dark = {
		Primary = Color3.fromRGB(26, 26, 30),
		Secondary = Color3.fromRGB(38, 38, 44),
		Accent = Color3.fromRGB(96, 205, 255),
	},
	Light = {
		Primary = Color3.fromRGB(238, 240, 244),
		Secondary = Color3.fromRGB(252, 252, 254),
		Accent = Color3.fromRGB(0, 108, 196),
	},
	Slate = {
		Primary = Color3.fromRGB(20, 24, 30),
		Secondary = Color3.fromRGB(30, 36, 44),
		Accent = Color3.fromRGB(120, 180, 255),
	},
	Amethyst = {
		Primary = Color3.fromRGB(20, 16, 28),
		Secondary = Color3.fromRGB(32, 26, 44),
		Accent = Color3.fromRGB(170, 115, 255),
	},
	Aqua = {
		Primary = Color3.fromRGB(14, 24, 28),
		Secondary = Color3.fromRGB(24, 38, 44),
		Accent = Color3.fromRGB(64, 220, 220),
	},
	Rose = {
		Primary = Color3.fromRGB(26, 18, 22),
		Secondary = Color3.fromRGB(38, 26, 32),
		Accent = Color3.fromRGB(255, 110, 155),
	},
	Mono = {
		Primary = Color3.fromRGB(14, 14, 14),
		Secondary = Color3.fromRGB(24, 24, 24),
		Accent = Color3.fromRGB(220, 220, 220),
	},
}

MusagetUI.ThemeNames = {
	"Darker", "Dark", "Light", "Slate", "Amethyst", "Aqua", "Rose", "Mono",
}

MusagetUI.Fonts = {
	RobotoMono = Enum.Font.RobotoMono,
	Roboto = Enum.Font.Roboto,
	Gotham = Enum.Font.Gotham,
	GothamBold = Enum.Font.GothamBold,
	SourceSans = Enum.Font.SourceSans,
	SourceSansBold = Enum.Font.SourceSansBold,
	Montserrat = Enum.Font.Montserrat,
	Nunito = Enum.Font.Nunito,
	Ubuntu = Enum.Font.Ubuntu,
	Code = Enum.Font.Code,
	Oswald = Enum.Font.Oswald,
	Jura = Enum.Font.Jura,
	Sarpanch = Enum.Font.Sarpanch,
	Michroma = Enum.Font.Michroma,
	SpecialElite = Enum.Font.SpecialElite,
	Fantasy = Enum.Font.Fantasy,
	SciFi = Enum.Font.SciFi,
	Arcade = Enum.Font.Arcade,
	Arial = Enum.Font.Arial,
}

MusagetUI.FontNames = {
	"RobotoMono", "Roboto", "Gotham", "GothamBold", "SourceSans", "SourceSansBold",
	"Montserrat", "Nunito", "Ubuntu", "Code", "Oswald", "Jura", "Sarpanch",
	"Michroma", "SpecialElite", "Fantasy", "SciFi", "Arcade", "Arial",
}

-- Minimal text/glyph icons (zero image loading delay); can be overridden with rbxassetid://
MusagetUI.Icons = {
	home = "⌂",
	star = "★",
	star_off = "☆",
	skull = "×",
	eye = "◉",
	zap = "⚡",
	box = "□",
	play = "▶",
	sparkles = "✦",
	hammer = "⚒",
	crosshair = "⊕",
	shield = "◈",
	settings = "⚙",
	search = "⌕",
	close = "×",
	minus = "−",
	plus = "+",
	chevron_right = "›",
	chevron_down = "⌄",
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
	local palette = derivePalette(
		initColors.Primary or preset.Primary,
		initColors.Secondary or preset.Secondary,
		initColors.Accent or preset.Accent,
		opts.Transparency or 0
	)
	local initFont = MusagetUI.Fonts[opts.Font] or (typeof(opts.Font) == "EnumItem" and opts.Font) or Enum.Font.RobotoMono

	local lib = {
		Version = MusagetUI.Version,
		ThemeName = opts.Theme or "Darker",
		Palette = palette,
		Font = initFont,
		FontName = (type(opts.Font) == "string" and MusagetUI.Fonts[opts.Font] and opts.Font) or "RobotoMono",
		Destroyed = false,
		NotifyScale = clamp(tonumber(opts.NotifyScale) or 1, 0.6, 1.6),
		Favorites = {},
		FavoriteSet = {},
		Hotkeys = {},
		HideHotkeys = opts.HideHotkeys == true,
		FeatureRegistry = {},
		FeatureOrder = {},
		TotalFeatures = 0,
		LoadedFeatures = 0,
		OnFavoriteChange = opts.OnFavoriteChange,
		OnHotkeyChange = opts.OnHotkeyChange,
		OnThemeChange = opts.OnThemeChange,
		OnFontChange = opts.OnFontChange,
		_conns = {},
		_themeRegs = {},
		_themeCbs = {},
		_fontRegs = {},
		_toasts = {},
		_activeGestures = {},
		_gestureConn = nil,
		_modal = nil,
		_hotkeyRows = {},
		_window = nil,
		_favTab = nil,
		_favSection = nil,
		_favControls = {},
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
			end
		end
	end

	local parent = resolveGuiParent()
	local guiName = opts.GuiName or "MusagetUI_Root"
	if parent then
		local old = parent:FindFirstChild(guiName)
		if old then pcall(function() old:Destroy() end) end
	end

	local screenGui = make("ScreenGui", {
		Name = guiName,
		ResetOnSpawn = false,
		IgnoreGuiInset = true,
		ZIndexBehavior = Enum.ZIndexBehavior.Sibling,
		DisplayOrder = opts.DisplayOrder or 100,
	}, parent)
	pcall(function()
		screenGui.ScreenInsets = Enum.ScreenInsets.None
	end)
	lib.GUI = screenGui

	-- Connection helper
	function lib:_track(conn)
		if conn then
			table.insert(self._conns, conn)
		end
		return conn
	end

	-- Theme & Font registration (flat lists, zero GetDescendants scanning)
	function lib:_regTheme(obj, prop, token, alphaOverride)
		local entry = { obj = obj, prop = prop, token = token, alpha = alphaOverride }
		table.insert(self._themeRegs, entry)
		self:_applyThemeEntry(entry)
		return obj
	end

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
		if col then
			obj[e.prop] = col
		end
	end

	function lib:_regFont(obj)
		table.insert(self._fontRegs, obj)
		obj.Font = self.Font
		return obj
	end

	function lib:RegisterIcon(name, value)
		if type(name) == "string" and type(value) == "string" then
			MusagetUI.Icons[name] = value
		end
	end

	function lib:_iconText(name)
		local v = MusagetUI.Icons[name]
		if type(v) == "string" and not v:find("^rbxasset") then
			return v
		end
		return ""
	end

	function lib:_isAssetIcon(name)
		local v = MusagetUI.Icons[name]
		return type(v) == "string" and v:find("^rbxasset") ~= nil, v
	end

	-- Prune dead entries lazily on full theme/font update
	function lib:_flushTheme()
		local regs = self._themeRegs
		local writeIdx = 0
		for i = 1, #regs do
			local e = regs[i]
			if e.obj and e.obj.Parent then
				writeIdx = writeIdx + 1
				regs[writeIdx] = e
				self:_applyThemeEntry(e)
			end
		end
		for i = #regs, writeIdx + 1, -1 do
			regs[i] = nil
		end
		local cbs = self._themeCbs
		local cw = 0
		for i = 1, #cbs do
			local entry = cbs[i]
			if entry.guard and entry.guard.Parent then
				cw = cw + 1
				cbs[cw] = entry
				pcall(entry.fn)
			end
		end
		for i = #cbs, cw + 1, -1 do
			cbs[i] = nil
		end
		if self._window and self._window._refreshTabColors then
			self._window:_refreshTabColors()
		end
	end

	function lib:_regThemeCb(guardObj, fn)
		table.insert(self._themeCbs, { guard = guardObj, fn = fn })
	end

	function lib:_flushFont()
		local regs = self._fontRegs
		local f = self.Font
		local writeIdx = 0
		for i = 1, #regs do
			local obj = regs[i]
			if obj and obj.Parent then
				writeIdx = writeIdx + 1
				regs[writeIdx] = obj
				obj.Font = f
			end
		end
		for i = #regs, writeIdx + 1, -1 do
			regs[i] = nil
		end
	end

	function lib:GetColors()
		return {
			Primary = self.Palette.Primary,
			Secondary = self.Palette.Secondary,
			Accent = self.Palette.Accent,
			Transparency = self.Palette.Transparency,
		}
	end

	function lib:_updatePalette(p, s, a, tr, themeName)
		self.Palette = derivePalette(p, s, a, tr)
		if themeName then
			self.ThemeName = themeName
		end
		self:_flushTheme()
		if type(self.OnThemeChange) == "function" then
			pcall(self.OnThemeChange, self:GetColors(), self.ThemeName)
		end
	end

	function lib:SetTheme(name)
		local presetCol = MusagetUI.Presets[name]
		if not presetCol then return false end
		self:_updatePalette(presetCol.Primary, presetCol.Secondary, presetCol.Accent, self.Palette.Transparency, name)
		return true
	end

	function lib:SetColors(tbl)
		if type(tbl) ~= "table" then return end
		self:_updatePalette(
			tbl.Primary or self.Palette.Primary,
			tbl.Secondary or self.Palette.Secondary,
			tbl.Accent or self.Palette.Accent,
			tbl.Transparency ~= nil and tbl.Transparency or self.Palette.Transparency,
			tbl.ThemeName or self.ThemeName
		)
	end

	function lib:SetColor(slot, col)
		if typeof(col) ~= "Color3" then return end
		local p, s, a = self.Palette.Primary, self.Palette.Secondary, self.Palette.Accent
		if slot == "Primary" then
			p = col
		elseif slot == "Secondary" then
			s = col
		elseif slot == "Accent" then
			a = col
		else
			return
		end
		self:_updatePalette(p, s, a, self.Palette.Transparency, "Custom")
	end

	function lib:SetTransparency(alpha)
		self:_updatePalette(
			self.Palette.Primary,
			self.Palette.Secondary,
			self.Palette.Accent,
			clamp(tonumber(alpha) or 0, 0, 0.85),
			self.ThemeName
		)
	end

	function lib:SetFont(fontOrName)
		local resolved = nil
		local fname = self.FontName
		if type(fontOrName) == "string" and MusagetUI.Fonts[fontOrName] then
			resolved = MusagetUI.Fonts[fontOrName]
			fname = fontOrName
		elseif typeof(fontOrName) == "EnumItem" and fontOrName.EnumType == Enum.Font then
			resolved = fontOrName
			fname = fontOrName.Name
		end
		if not resolved then return false end
		self.Font = resolved
		self.FontName = fname
		self:_flushFont()
		if type(self.OnFontChange) == "function" then
			pcall(self.OnFontChange, fname, resolved)
		end
		return true
	end

	-- ========================================================================
	-- Single Shared RenderStepped Gesture Loop
	-- ========================================================================

	function lib:_startGesture(id, fn)
		self._activeGestures[id] = fn
		if not self._gestureConn then
			self._gestureConn = RunService.RenderStepped:Connect(function()
				local any = false
				for _, gfn in pairs(self._activeGestures) do
					any = true
					pcall(gfn)
				end
				if not any and self._gestureConn then
					self._gestureConn:Disconnect()
					self._gestureConn = nil
				end
			end)
		end
	end

	function lib:_stopGesture(id)
		self._activeGestures[id] = nil
		if self._gestureConn and next(self._activeGestures) == nil then
			self._gestureConn:Disconnect()
			self._gestureConn = nil
		end
	end

	-- ========================================================================
	-- Feature Counter
	-- ========================================================================

	function lib:GetFeatureCount()
		return self.LoadedFeatures, self.TotalFeatures
	end

	function lib:_bumpCounter(isLoaded)
		self.TotalFeatures = self.TotalFeatures + 1
		if isLoaded then
			self.LoadedFeatures = self.LoadedFeatures + 1
		end
		if self._window and self._window._updateCounter then
			self._window:_updateCounter()
		end
	end

	function lib:_markFeatureLoaded()
		self.LoadedFeatures = self.LoadedFeatures + 1
		if self._window and self._window._updateCounter then
			self._window:_updateCounter()
		end
	end

	-- ========================================================================
	-- Notifications (zero animation, lightweight stack)
	-- ========================================================================

	local toastHolder = make("Frame", {
		Name = "MusagetToasts",
		AnchorPoint = Vector2.new(1, 1),
		Position = UDim2.new(1, -12, 1, -12),
		Size = UDim2.new(0, 270, 1, -24),
		BackgroundTransparency = 1,
		ZIndex = 400,
	}, screenGui)
	make("UIListLayout", {
		SortOrder = Enum.SortOrder.LayoutOrder,
		HorizontalAlignment = Enum.HorizontalAlignment.Right,
		VerticalAlignment = Enum.VerticalAlignment.Bottom,
		Padding = UDim.new(0, 6),
	}, toastHolder)
	local toastOrder = 0

	function lib:SetNotifyScale(scale)
		self.NotifyScale = clamp(tonumber(scale) or 1, 0.6, 1.6)
		for i = #self._toasts, 1, -1 do
			local sc = self._toasts[i]
			if sc and sc.Parent then
				sc.Scale = self.NotifyScale
			else
				table.remove(self._toasts, i)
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
		local frame = make("Frame", {
			Name = "Toast",
			Size = UDim2.new(1, 0, 0, 0),
			AutomaticSize = Enum.AutomaticSize.Y,
			BorderSizePixel = 0,
			LayoutOrder = toastOrder,
			ZIndex = 401,
		}, toastHolder)
		corner(frame, 4)
		self:_regTheme(frame, "BackgroundColor3", "Primary")
		self:_regTheme(frame, "BackgroundTransparency", nil, 0.04)
		self:_regTheme(stroke(frame, self.Palette.Border, 1, 0.25), "Color", barToken)

		local sc = make("UIScale", { Scale = self.NotifyScale }, frame)
		table.insert(self._toasts, sc)

		local bar = make("Frame", {
			Size = UDim2.new(0, 3, 1, 0),
			BorderSizePixel = 0,
			ZIndex = 402,
		}, frame)
		self:_regTheme(bar, "BackgroundColor3", barToken)

		local inner = make("Frame", {
			Size = UDim2.new(1, -12, 0, 0),
			Position = UDim2.fromOffset(10, 0),
			AutomaticSize = Enum.AutomaticSize.Y,
			BackgroundTransparency = 1,
			ZIndex = 402,
		}, frame)
		padding(inner, 0, 2, 6, 6)
		make("UIListLayout", { SortOrder = Enum.SortOrder.LayoutOrder, Padding = UDim.new(0, 2) }, inner)

		local titleLbl = make("TextLabel", {
			Size = UDim2.new(1, 0, 0, 14),
			BackgroundTransparency = 1,
			Text = tostring(cfg.Title or MusagetUI.Name),
			TextSize = 12,
			TextXAlignment = Enum.TextXAlignment.Left,
			TextTruncate = Enum.TextTruncate.AtEnd,
			LayoutOrder = 1,
			ZIndex = 403,
		}, inner)
		self:_regTheme(titleLbl, "TextColor3", "HeaderText")
		self:_regFont(titleLbl)

		if cfg.Content and tostring(cfg.Content) ~= "" then
			local bodyLbl = make("TextLabel", {
				Size = UDim2.new(1, 0, 0, 0),
				AutomaticSize = Enum.AutomaticSize.Y,
				BackgroundTransparency = 1,
				Text = tostring(cfg.Content),
				TextSize = 11,
				TextWrapped = true,
				TextXAlignment = Enum.TextXAlignment.Left,
				LayoutOrder = 2,
				ZIndex = 403,
			}, inner)
			self:_regTheme(bodyLbl, "TextColor3", "SubText")
			self:_regFont(bodyLbl)
		end

		local closed = false
		local function close()
			if closed then return end
			closed = true
			if frame and frame.Parent then
				frame:Destroy()
			end
		end

		if dur > 0 then
			task.delay(dur, close)
		end

		return { Close = close, Frame = frame }
	end

	-- ========================================================================
	-- Modal Helper (single modal at a time)
	-- ========================================================================

	function lib:CloseModal()
		self:_stopGesture("modal_hue")
		self:_stopGesture("modal_lum")
		if self._modal then
			pcall(function() self._modal:Destroy() end)
			self._modal = nil
		end
	end

	-- ========================================================================
	-- Color Picker Dialog (HUE + Brightness sliders -> any color)
	-- ========================================================================

	function lib:OpenColorPicker(cfg)
		cfg = cfg or {}
		self:CloseModal()

		local curColor = typeof(cfg.Color) == "Color3" and cfg.Color or self.Palette.Accent
		local hue, lum = colorToHueLum(curColor)
		local originalColor = curColor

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
		local w = clamp(300, 260, vp.X - 24)
		local h = 216

		local box = make("Frame", {
			Size = UDim2.fromOffset(w, h),
			Position = UDim2.fromScale(0.5, 0.5),
			AnchorPoint = Vector2.new(0.5, 0.5),
			BorderSizePixel = 0,
			Active = true,
			ZIndex = 501,
		}, backdrop)
		corner(box, 5)
		self:_regTheme(box, "BackgroundColor3", "Primary")
		self:_regTheme(stroke(box, self.Palette.Accent, 1, 0), "Color", "Accent")

		backdrop.MouseButton1Click:Connect(function()
			if cfg.OnCancel then pcall(cfg.OnCancel, originalColor) end
			self:CloseModal()
		end)

		-- Header
		local hdr = make("Frame", {
			Size = UDim2.new(1, 0, 0, 30),
			BorderSizePixel = 0,
			ZIndex = 502,
		}, box)
		self:_regTheme(hdr, "BackgroundColor3", "Secondary")

		local titleLbl = make("TextLabel", {
			Size = UDim2.new(1, -40, 1, 0),
			Position = UDim2.fromOffset(10, 0),
			BackgroundTransparency = 1,
			Text = tostring(cfg.Title or "Color Picker"),
			TextSize = 12,
			TextXAlignment = Enum.TextXAlignment.Left,
			TextTruncate = Enum.TextTruncate.AtEnd,
			ZIndex = 503,
		}, hdr)
		self:_regTheme(titleLbl, "TextColor3", "HeaderText")
		self:_regFont(titleLbl)

		local closeBtn = make("TextButton", {
			Size = UDim2.fromOffset(26, 26),
			Position = UDim2.new(1, -28, 0.5, 0),
			AnchorPoint = Vector2.new(0, 0.5),
			BackgroundTransparency = 1,
			Text = self:_iconText("close"),
			TextSize = 16,
			ZIndex = 503,
		}, hdr)
		self:_regTheme(closeBtn, "TextColor3", "SubText")
		self:_regFont(closeBtn)
		closeBtn.MouseButton1Click:Connect(function()
			if cfg.OnCancel then pcall(cfg.OnCancel, originalColor) end
			self:CloseModal()
		end)

		local body = make("Frame", {
			Size = UDim2.new(1, -20, 1, -42),
			Position = UDim2.fromOffset(10, 36),
			BackgroundTransparency = 1,
			ZIndex = 502,
		}, box)

		-- Preview row + Hex box
		local preview = make("Frame", {
			Size = UDim2.fromOffset(48, 28),
			Position = UDim2.fromOffset(0, 0),
			BorderSizePixel = 0,
			BackgroundColor3 = curColor,
			ZIndex = 503,
		}, body)
		corner(preview, 4)
		self:_regTheme(stroke(preview, self.Palette.Border, 1, 0), "Color", "Border")

		local hexBox = make("TextBox", {
			Size = UDim2.new(1, -56, 0, 28),
			Position = UDim2.fromOffset(56, 0),
			BorderSizePixel = 0,
			Text = colorToHex(curColor),
			PlaceholderText = "#RRGGBB",
			ClearTextOnFocus = false,
			TextSize = 12,
			TextXAlignment = Enum.TextXAlignment.Left,
			ZIndex = 503,
		}, body)
		padding(hexBox, 8, 8, 0, 0)
		corner(hexBox, 4)
		self:_regTheme(hexBox, "BackgroundColor3", "Input")
		self:_regTheme(hexBox, "TextColor3", "Text")
		self:_regTheme(hexBox, "PlaceholderColor3", "SubText")
		self:_regTheme(stroke(hexBox, self.Palette.Border, 1, 0.2), "Color", "Border")
		self:_regFont(hexBox)

		-- HUE bar
		local hueLbl = make("TextLabel", {
			Size = UDim2.new(0.6, 0, 0, 16),
			Position = UDim2.fromOffset(0, 38),
			BackgroundTransparency = 1,
			Text = "HUE",
			TextSize = 11,
			TextXAlignment = Enum.TextXAlignment.Left,
			ZIndex = 503,
		}, body)
		self:_regTheme(hueLbl, "TextColor3", "SubText")
		self:_regFont(hueLbl)

		local hueValLbl = make("TextLabel", {
			Size = UDim2.new(0.4, 0, 0, 16),
			Position = UDim2.new(0.6, 0, 0, 38),
			BackgroundTransparency = 1,
			Text = tostring(round(hue * 360)) .. "°",
			TextSize = 11,
			TextXAlignment = Enum.TextXAlignment.Right,
			ZIndex = 503,
		}, body)
		self:_regTheme(hueValLbl, "TextColor3", "Text")
		self:_regFont(hueValLbl)

		local hueBar = make("TextButton", {
			Size = UDim2.new(1, 0, 0, 20),
			Position = UDim2.fromOffset(0, 56),
			BackgroundColor3 = Color3.new(1, 1, 1),
			BorderSizePixel = 0,
			Text = "",
			AutoButtonColor = false,
			ZIndex = 503,
		}, body)
		corner(hueBar, 4)
		make("UIGradient", { Color = HUE_SEQUENCE }, hueBar)
		self:_regTheme(stroke(hueBar, self.Palette.Border, 1, 0.25), "Color", "Border")

		local hueKnob = make("Frame", {
			Size = UDim2.new(0, 4, 1, 4),
			Position = UDim2.new(hue, 0, 0.5, 0),
			AnchorPoint = Vector2.new(0.5, 0.5),
			BackgroundColor3 = Color3.new(1, 1, 1),
			BorderSizePixel = 0,
			ZIndex = 504,
		}, hueBar)
		stroke(hueKnob, Color3.new(0, 0, 0), 1, 0.2)

		-- Brightness bar (black -> hue -> white)
		local lumLbl = make("TextLabel", {
			Size = UDim2.new(0.6, 0, 0, 16),
			Position = UDim2.fromOffset(0, 86),
			BackgroundTransparency = 1,
			Text = "BRIGHTNESS",
			TextSize = 11,
			TextXAlignment = Enum.TextXAlignment.Left,
			ZIndex = 503,
		}, body)
		self:_regTheme(lumLbl, "TextColor3", "SubText")
		self:_regFont(lumLbl)

		local lumValLbl = make("TextLabel", {
			Size = UDim2.new(0.4, 0, 0, 16),
			Position = UDim2.new(0.6, 0, 0, 86),
			BackgroundTransparency = 1,
			Text = tostring(round(lum * 100)) .. "%",
			TextSize = 11,
			TextXAlignment = Enum.TextXAlignment.Right,
			ZIndex = 503,
		}, body)
		self:_regTheme(lumValLbl, "TextColor3", "Text")
		self:_regFont(lumValLbl)

		local lumBar = make("TextButton", {
			Size = UDim2.new(1, 0, 0, 20),
			Position = UDim2.fromOffset(0, 104),
			BackgroundColor3 = Color3.new(1, 1, 1),
			BorderSizePixel = 0,
			Text = "",
			AutoButtonColor = false,
			ZIndex = 503,
		}, body)
		corner(lumBar, 4)
		local lumGrad = make("UIGradient", {
			Color = ColorSequence.new({
				ColorSequenceKeypoint.new(0, Color3.new(0, 0, 0)),
				ColorSequenceKeypoint.new(0.5, Color3.fromHSV(hue, 1, 1)),
				ColorSequenceKeypoint.new(1, Color3.new(1, 1, 1)),
			}),
		}, lumBar)
		self:_regTheme(stroke(lumBar, self.Palette.Border, 1, 0.25), "Color", "Border")

		local lumKnob = make("Frame", {
			Size = UDim2.new(0, 4, 1, 4),
			Position = UDim2.new(lum, 0, 0.5, 0),
			AnchorPoint = Vector2.new(0.5, 0.5),
			BackgroundColor3 = Color3.new(1, 1, 1),
			BorderSizePixel = 0,
			ZIndex = 504,
		}, lumBar)
		stroke(lumKnob, Color3.new(0, 0, 0), 1, 0.2)

		local function syncColorUI(fireLive)
			curColor = resolveHueLumColor(hue, lum)
			preview.BackgroundColor3 = curColor
			hexBox.Text = colorToHex(curColor)
			hueKnob.Position = UDim2.new(hue, 0, 0.5, 0)
			lumKnob.Position = UDim2.new(lum, 0, 0.5, 0)
			hueValLbl.Text = tostring(round(hue * 360)) .. "°"
			lumValLbl.Text = tostring(round(lum * 100)) .. "%"
			lumGrad.Color = ColorSequence.new({
				ColorSequenceKeypoint.new(0, Color3.new(0, 0, 0)),
				ColorSequenceKeypoint.new(0.5, Color3.fromHSV(hue, 1, 1)),
				ColorSequenceKeypoint.new(1, Color3.new(1, 1, 1)),
			})
			if fireLive and type(cfg.OnLive) == "function" then
				pcall(cfg.OnLive, curColor, hue, lum)
			end
		end

		local draggingHue, draggingLum = false, false
		local lastX = 0

		local function bindBar(bar, isHue)
			bar.InputBegan:Connect(function(inp)
				if inp.UserInputType ~= Enum.UserInputType.MouseButton1 and inp.UserInputType ~= Enum.UserInputType.Touch then
					return
				end
				lastX = inp.Position.X
				local function apply()
					local bw = math.max(1, bar.AbsoluteSize.X)
					local t = clamp((lastX - bar.AbsolutePosition.X) / bw, 0, 1)
					if isHue then
						hue = t
					else
						lum = t
					end
					syncColorUI(true)
				end
				if isHue then
					draggingHue = true
					self:_startGesture("modal_hue", function()
						if not draggingHue or not bar.Parent then
							self:_stopGesture("modal_hue")
							return
						end
						apply()
					end)
				else
					draggingLum = true
					self:_startGesture("modal_lum", function()
						if not draggingLum or not bar.Parent then
							self:_stopGesture("modal_lum")
							return
						end
						apply()
					end)
				end
				apply()
			end)
		end

		bindBar(hueBar, true)
		bindBar(lumBar, false)

		local c1 = UserInputService.InputChanged:Connect(function(inp)
			if (draggingHue or draggingLum) and (inp.UserInputType == Enum.UserInputType.MouseMovement or inp.UserInputType == Enum.UserInputType.Touch) then
				lastX = inp.Position.X
			end
		end)
		local c2 = UserInputService.InputEnded:Connect(function(inp)
			if inp.UserInputType == Enum.UserInputType.MouseButton1 or inp.UserInputType == Enum.UserInputType.Touch then
				draggingHue = false
				draggingLum = false
				self:_stopGesture("modal_hue")
				self:_stopGesture("modal_lum")
			end
		end)
		backdrop.Destroying:Connect(function()
			pcall(function() c1:Disconnect() end)
			pcall(function() c2:Disconnect() end)
		end)

		hexBox.FocusLost:Connect(function()
			local parsed = hexToColor(hexBox.Text)
			if parsed then
				hue, lum = colorToHueLum(parsed)
				curColor = parsed
				preview.BackgroundColor3 = parsed
				hexBox.Text = colorToHex(parsed)
				hueKnob.Position = UDim2.new(hue, 0, 0.5, 0)
				lumKnob.Position = UDim2.new(lum, 0, 0.5, 0)
				hueValLbl.Text = tostring(round(hue * 360)) .. "°"
				lumValLbl.Text = tostring(round(lum * 100)) .. "%"
				lumGrad.Color = ColorSequence.new({
					ColorSequenceKeypoint.new(0, Color3.new(0, 0, 0)),
					ColorSequenceKeypoint.new(0.5, Color3.fromHSV(hue, 1, 1)),
					ColorSequenceKeypoint.new(1, Color3.new(1, 1, 1)),
				})
				if type(cfg.OnLive) == "function" then
					pcall(cfg.OnLive, curColor, hue, lum)
				end
			else
				hexBox.Text = colorToHex(curColor)
			end
		end)

		-- Buttons
		local applyBtn = make("TextButton", {
			Size = UDim2.new(0.5, -4, 0, 28),
			Position = UDim2.new(0, 0, 1, -28),
			BorderSizePixel = 0,
			Text = tostring(cfg.ApplyText or "Apply"),
			TextSize = 12,
			AutoButtonColor = false,
			ZIndex = 503,
		}, body)
		corner(applyBtn, 4)
		self:_regTheme(applyBtn, "BackgroundColor3", "Accent")
		self:_regTheme(applyBtn, "TextColor3", "AccentText")
		self:_regFont(applyBtn)

		local cancelBtn = make("TextButton", {
			Size = UDim2.new(0.5, -4, 0, 28),
			Position = UDim2.new(0.5, 4, 1, -28),
			BorderSizePixel = 0,
			Text = tostring(cfg.CancelText or "Cancel"),
			TextSize = 12,
			AutoButtonColor = false,
			ZIndex = 503,
		}, body)
		corner(cancelBtn, 4)
		self:_regTheme(cancelBtn, "BackgroundColor3", "Secondary")
		self:_regTheme(cancelBtn, "TextColor3", "Text")
		self:_regTheme(stroke(cancelBtn, self.Palette.Border, 1, 0), "Color", "Border")
		self:_regFont(cancelBtn)

		applyBtn.MouseButton1Click:Connect(function()
			local chosen = curColor
			self:CloseModal()
			if type(cfg.OnApply) == "function" then
				pcall(cfg.OnApply, chosen, hue, lum)
			end
		end)

		cancelBtn.MouseButton1Click:Connect(function()
			self:CloseModal()
			if type(cfg.OnCancel) == "function" then
				pcall(cfg.OnCancel, originalColor)
			end
		end)
	end

	-- ========================================================================
	-- Searchable Modal Picker (used by Dropdown on PC & Mobile)
	-- ========================================================================

	function lib:_openDropdownPicker(cfg)
		self:CloseModal()

		local options = cfg.Options or {}
		local multi = cfg.Multi == true
		local selected = cfg.Selected
		local searchable = cfg.Searchable ~= false and #options > 6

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
		backdrop.MouseButton1Click:Connect(function() self:CloseModal() end)

		local vp = getViewport()
		local w = clamp(300, 240, vp.X - 24)
		local h = clamp(searchable and 340 or (48 + math.min(#options, 9) * 28), 150, vp.Y - 36)

		local box = make("Frame", {
			Size = UDim2.fromOffset(w, h),
			Position = UDim2.fromScale(0.5, 0.5),
			AnchorPoint = Vector2.new(0.5, 0.5),
			BorderSizePixel = 0,
			Active = true,
			ZIndex = 501,
		}, backdrop)
		corner(box, 5)
		self:_regTheme(box, "BackgroundColor3", "Primary")
		self:_regTheme(stroke(box, self.Palette.Accent, 1, 0), "Color", "Accent")

		local hdr = make("Frame", {
			Size = UDim2.new(1, 0, 0, 30),
			BorderSizePixel = 0,
			ZIndex = 502,
		}, box)
		self:_regTheme(hdr, "BackgroundColor3", "Secondary")

		local titleLbl = make("TextLabel", {
			Size = UDim2.new(1, -40, 1, 0),
			Position = UDim2.fromOffset(10, 0),
			BackgroundTransparency = 1,
			Text = tostring(cfg.Title or "Select"),
			TextSize = 12,
			TextXAlignment = Enum.TextXAlignment.Left,
			TextTruncate = Enum.TextTruncate.AtEnd,
			ZIndex = 503,
		}, hdr)
		self:_regTheme(titleLbl, "TextColor3", "HeaderText")
		self:_regFont(titleLbl)

		local closeBtn = make("TextButton", {
			Size = UDim2.fromOffset(26, 26),
			Position = UDim2.new(1, -28, 0.5, 0),
			AnchorPoint = Vector2.new(0, 0.5),
			BackgroundTransparency = 1,
			Text = self:_iconText("close"),
			TextSize = 16,
			ZIndex = 503,
		}, hdr)
		self:_regTheme(closeBtn, "TextColor3", "SubText")
		self:_regFont(closeBtn)
		closeBtn.MouseButton1Click:Connect(function() self:CloseModal() end)

		local topY = 36
		local searchBox = nil
		if searchable then
			searchBox = make("TextBox", {
				Size = UDim2.new(1, -16, 0, 26),
				Position = UDim2.fromOffset(8, topY),
				BorderSizePixel = 0,
				Text = "",
				PlaceholderText = tostring(cfg.SearchPlaceholder or "Search..."),
				TextSize = 12,
				TextXAlignment = Enum.TextXAlignment.Left,
				ClearTextOnFocus = false,
				ZIndex = 503,
			}, box)
			padding(searchBox, 8, 8, 0, 0)
			corner(searchBox, 4)
			self:_regTheme(searchBox, "BackgroundColor3", "Input")
			self:_regTheme(searchBox, "TextColor3", "Text")
			self:_regTheme(searchBox, "PlaceholderColor3", "SubText")
			self:_regTheme(stroke(searchBox, self.Palette.Border, 1, 0.2), "Color", "Border")
			self:_regFont(searchBox)
			topY = topY + 32
		end

		local listFrame = make("ScrollingFrame", {
			Size = UDim2.new(1, -16, 1, -(topY + 8)),
			Position = UDim2.fromOffset(8, topY),
			BackgroundTransparency = 1,
			BorderSizePixel = 0,
			ScrollBarThickness = 3,
			AutomaticCanvasSize = Enum.AutomaticSize.Y,
			CanvasSize = UDim2.new(0, 0, 0, 0),
			ScrollingDirection = Enum.ScrollingDirection.Y,
			ZIndex = 502,
		}, box)
		self:_regTheme(listFrame, "ScrollBarImageColor3", "Accent")
		make("UIListLayout", {
			SortOrder = Enum.SortOrder.LayoutOrder,
			Padding = UDim.new(0, 3),
		}, listFrame)

		local function isSelected(val)
			if multi and type(selected) == "table" then
				return selected[val] == true
			end
			return selected == val
		end

		local function rebuild(query)
			for _, ch in ipairs(listFrame:GetChildren()) do
				if ch:IsA("GuiObject") then ch:Destroy() end
			end
			local q = type(query) == "string" and query:lower() or ""
			local order = 0
			for _, item in ipairs(options) do
				local label = tostring(item)
				if q == "" or label:lower():find(q, 1, true) then
					order = order + 1
					local active = isSelected(item)
					local row = make("TextButton", {
						Size = UDim2.new(1, -4, 0, 26),
						BorderSizePixel = 0,
						Text = "  " .. label,
						TextSize = 12,
						TextXAlignment = Enum.TextXAlignment.Left,
						TextTruncate = Enum.TextTruncate.AtEnd,
						AutoButtonColor = false,
						LayoutOrder = order,
						ZIndex = 503,
					}, listFrame)
					corner(row, 4)
					self:_regTheme(row, "BackgroundColor3", active and "Accent" or "Secondary")
					self:_regTheme(row, "TextColor3", active and "AccentText" or "Text")
					self:_regFont(row)

					row.MouseButton1Click:Connect(function()
						if multi then
							if type(selected) ~= "table" then selected = {} end
							selected[item] = not selected[item] or nil
							if cfg.OnSelect then pcall(cfg.OnSelect, selected) end
							rebuild(searchBox and searchBox.Text or "")
						else
							selected = item
							if cfg.OnSelect then pcall(cfg.OnSelect, item) end
							self:CloseModal()
						end
					end)
				end
			end
		end

		rebuild("")
		if searchBox then
			searchBox:GetPropertyChangedSignal("Text"):Connect(function()
				rebuild(searchBox.Text)
			end)
		end
	end

	-- ========================================================================
	-- Hotkey Overlay & Dispatch
	-- ========================================================================

	local hkGui = make("ScreenGui", {
		Name = guiName .. "_Hotkeys",
		ResetOnSpawn = false,
		IgnoreGuiInset = true,
		DisplayOrder = (opts.DisplayOrder or 100) - 1,
		Enabled = false,
	}, parent)
	local hkBox = make("Frame", {
		Size = UDim2.fromOffset(190, 0),
		Position = UDim2.new(0, 10, 0.5, -40),
		AutomaticSize = Enum.AutomaticSize.Y,
		BorderSizePixel = 0,
	}, hkGui)
	corner(hkBox, 4)
	self:_regTheme(hkBox, "BackgroundColor3", "Primary")
	self:_regTheme(hkBox, "BackgroundTransparency", nil, 0.08)
	self:_regTheme(stroke(hkBox, self.Palette.Accent, 1, 0.15), "Color", "Accent")
	padding(hkBox, 8, 8, 6, 6)
	make("UIListLayout", { SortOrder = Enum.SortOrder.LayoutOrder, Padding = UDim.new(0, 3) }, hkBox)

	local hkTitle = make("TextLabel", {
		Size = UDim2.new(1, 0, 0, 14),
		BackgroundTransparency = 1,
		Text = "HOTKEYS",
		TextSize = 10,
		TextXAlignment = Enum.TextXAlignment.Left,
		LayoutOrder = 0,
	}, hkBox)
	self:_regTheme(hkTitle, "TextColor3", "Accent")
	self:_regFont(hkTitle)

	function lib:_refreshHotkeysOverlay()
		for _, ch in ipairs(hkBox:GetChildren()) do
			if ch:IsA("TextLabel") and ch ~= hkTitle then
				ch:Destroy()
			end
		end
		if self.HideHotkeys then
			hkGui.Enabled = false
			return
		end
		local count = 0
		for _, id in ipairs(self.FeatureOrder) do
			local key = self.Hotkeys[id]
			local meta = self.FeatureRegistry[id]
			if key and meta then
				count = count + 1
				local active = meta.kind == "Toggle" and meta.getValue and meta.getValue() == true
				local lbl = make("TextLabel", {
					Size = UDim2.new(1, 0, 0, 14),
					BackgroundTransparency = 1,
					Text = "[" .. key .. "] " .. tostring(meta.title),
					TextSize = 11,
					TextXAlignment = Enum.TextXAlignment.Left,
					TextTruncate = Enum.TextTruncate.AtEnd,
					LayoutOrder = count,
				}, hkBox)
				self:_regTheme(lbl, "TextColor3", active and "Accent" or "SubText")
				self:_regFont(lbl)
			end
		end
		hkGui.Enabled = count > 0
	end

	function lib:SetHideHotkeys(flag)
		self.HideHotkeys = flag == true
		self:_refreshHotkeysOverlay()
	end

	function lib:GetFavorites()
		local copy = {}
		for i = 1, #self.Favorites do copy[i] = self.Favorites[i] end
		return copy
	end

	function lib:GetHotkeys()
		local copy = {}
		for k, v in pairs(self.Hotkeys) do copy[k] = v end
		return copy
	end

	function lib:IsFavorite(id)
		return self.FavoriteSet[id] == true
	end

	function lib:SetHotkey(id, keyName)
		if type(id) ~= "string" then return end
		if type(keyName) == "string" and keyName ~= "" then
			self.Hotkeys[id] = keyName
		else
			self.Hotkeys[id] = nil
		end
		local meta = self.FeatureRegistry[id]
		if meta and meta.onHotkeyUpdated then
			pcall(meta.onHotkeyUpdated, self.Hotkeys[id])
		end
		self:_refreshHotkeysOverlay()
		if type(self.OnHotkeyChange) == "function" then
			pcall(self.OnHotkeyChange, self:GetHotkeys())
		end
	end

	function lib:BeginHotkeyBind(id, onDone)
		self._listeningBind = { id = id, onDone = onDone }
		self:Notify({ Title = "Hotkey", Content = "Press any key (Backspace to clear, Esc to cancel)", Type = "info", Duration = 3 })
	end

	function lib:ToggleFavorite(id)
		local meta = self.FeatureRegistry[id]
		if not meta then return false end
		if self.FavoriteSet[id] then
			self.FavoriteSet[id] = nil
			for i = #self.Favorites, 1, -1 do
				if self.Favorites[i] == id then
					table.remove(self.Favorites, i)
					break
				end
			end
			self:_removeFavoriteMirror(id)
		else
			self.FavoriteSet[id] = true
			table.insert(self.Favorites, id)
			self:_addFavoriteMirror(meta)
		end
		if meta.refreshStar then pcall(meta.refreshStar) end
		if type(self.OnFavoriteChange) == "function" then
			pcall(self.OnFavoriteChange, self:GetFavorites())
		end
		return self.FavoriteSet[id] == true
	end

	function lib:_addFavoriteMirror(meta)
		if not self._favSection or self._favControls[meta.id] then return end
		if meta.kind == "Toggle" then
			local m = self._favSection:_createElementDirect("Toggle", {
				Title = meta.title,
				Default = meta.getValue and meta.getValue() or false,
				Favorite = false,
				_noCounter = true,
				Callback = function(v)
					if meta.setValue then meta.setValue(v) end
				end,
			})
			self._favControls[meta.id] = m
		elseif meta.kind == "Button" then
			local m = self._favSection:_createElementDirect("Button", {
				Title = meta.title,
				Favorite = false,
				_noCounter = true,
				Callback = function()
					if meta.trigger then meta.trigger() end
				end,
			})
			self._favControls[meta.id] = m
		elseif meta.kind == "Slider" then
			local m = self._favSection:_createElementDirect("Slider", {
				Title = meta.title,
				Min = meta.cfg.Min,
				Max = meta.cfg.Max,
				Step = meta.cfg.Step,
				Suffix = meta.cfg.Suffix,
				Default = meta.getValue and meta.getValue() or meta.cfg.Default,
				Favorite = false,
				_noCounter = true,
				Callback = function(v)
					if meta.setValue then meta.setValue(v) end
				end,
			})
			self._favControls[meta.id] = m
		elseif meta.kind == "Dropdown" then
			local m = self._favSection:_createElementDirect("Dropdown", {
				Title = meta.title,
				Options = meta.cfg.Options,
				Multi = meta.cfg.Multi,
				Searchable = meta.cfg.Searchable,
				Default = meta.getValue and meta.getValue() or meta.cfg.Default,
				Favorite = false,
				_noCounter = true,
				Callback = function(v)
					if meta.setValue then meta.setValue(v) end
				end,
			})
			self._favControls[meta.id] = m
		end
	end

	function lib:_removeFavoriteMirror(id)
		local ctrl = self._favControls[id]
		if ctrl then
			self._favControls[id] = nil
			if ctrl.Destroy then pcall(ctrl.Destroy, ctrl) end
		end
	end

	-- Global keyboard listener (hotkeys + minimize key)
	self:_track(UserInputService.InputBegan:Connect(function(inp, gp)
		if self.Destroyed then return end
		if inp.UserInputType ~= Enum.UserInputType.Keyboard then return end

		if self._listeningBind then
			local bind = self._listeningBind
			self._listeningBind = nil
			if inp.KeyCode == Enum.KeyCode.Escape then
				if bind.onDone then pcall(bind.onDone, self.Hotkeys[bind.id]) end
				return
			end
			if inp.KeyCode == Enum.KeyCode.Backspace or inp.KeyCode == Enum.KeyCode.Delete then
				self:SetHotkey(bind.id, nil)
				if bind.onDone then pcall(bind.onDone, nil) end
				return
			end
			local kn = getKeyName(inp)
			if kn then
				self:SetHotkey(bind.id, kn)
				if bind.onDone then pcall(bind.onDone, kn) end
			end
			return
		end

		if gp or UserInputService:GetFocusedTextBox() then return end

		local kn = getKeyName(inp)
		if not kn then return end

		local win = self._window
		if win and win.MinimizeKey then
			local mk = typeof(win.MinimizeKey) == "EnumItem" and win.MinimizeKey.Name or tostring(win.MinimizeKey)
			if kn == mk then
				win:ToggleVisible()
				return
			end
		end

		for id, hk in pairs(self.Hotkeys) do
			if hk == kn then
				local meta = self.FeatureRegistry[id]
				if meta then
					if meta.kind == "Toggle" and meta.toggle then
						meta.toggle()
					elseif meta.kind == "Button" and meta.trigger then
						meta.trigger()
					end
				end
			end
		end
	end))

	-- ========================================================================
	-- Window
	-- ========================================================================

	function lib:CreateWindow(wcfg)
		wcfg = wcfg or {}
		local vp = getViewport()
		local isTouch = UserInputService.TouchEnabled or vp.X < 760
		local minW = (wcfg.MinSize and wcfg.MinSize.X) or 280
		local minH = (wcfg.MinSize and wcfg.MinSize.Y) or 200
		local maxW = (wcfg.MaxSize and wcfg.MaxSize.X) or math.max(minW, vp.X - 16)
		local maxH = (wcfg.MaxSize and wcfg.MaxSize.Y) or math.max(minH, vp.Y - 16)

		local defW = isTouch and clamp(vp.X - 24, minW, 560) or clamp(820, minW, maxW)
		local defH = isTouch and clamp(vp.Y - 56, minH, 420) or clamp(520, minH, maxH)
		local curW = clamp((wcfg.Size and wcfg.Size.X.Offset) or defW, minW, maxW)
		local curH = clamp((wcfg.Size and wcfg.Size.Y.Offset) or defH, minH, maxH)

		local initX = (wcfg.Position and wcfg.Position.X.Offset) or round((vp.X - curW) * 0.5)
		local initY = (wcfg.Position and wcfg.Position.Y.Offset) or round((vp.Y - curH) * 0.5)
		initX = clamp(initX, 4, math.max(4, vp.X - curW - 4))
		initY = clamp(initY, 4, math.max(4, vp.Y - curH - 4))

		local HEADER_H = 34
		local TABBAR_H = 30
		local colThreshold = tonumber(wcfg.ColumnThreshold) or 620

		local root = make("Frame", {
			Name = "MusagetWindow",
			Size = UDim2.fromOffset(curW, curH),
			Position = UDim2.fromOffset(initX, initY),
			BorderSizePixel = 0,
			ClipsDescendants = true,
			Active = true,
		}, screenGui)
		corner(root, 5)
		self:_regTheme(root, "BackgroundColor3", "Primary")
		self:_regTheme(root, "BackgroundTransparency", nil, 0.02)
		self:_regTheme(stroke(root, self.Palette.Accent, 1, 0), "Color", "Accent")

		-- Header
		local header = make("Frame", {
			Name = "Header",
			Size = UDim2.new(1, 0, 0, HEADER_H),
			BorderSizePixel = 0,
		}, root)
		self:_regTheme(header, "BackgroundColor3", "Primary")
		self:_regTheme(header, "BackgroundTransparency", nil, 0.02)

		local headerLine = make("Frame", {
			Size = UDim2.new(1, 0, 0, 1),
			Position = UDim2.new(0, 0, 1, -1),
			BorderSizePixel = 0,
		}, header)
		self:_regTheme(headerLine, "BackgroundColor3", "Border")

		local titleText = tostring(wcfg.Title or MusagetUI.Name)
		local versionText = wcfg.Version and tostring(wcfg.Version) or ""
		local authorText = wcfg.Author and tostring(wcfg.Author) or ""
		local headerMeta = {}
		if versionText ~= "" then table.insert(headerMeta, versionText) end
		if authorText ~= "" then table.insert(headerMeta, authorText) end

		local titleLbl = make("TextLabel", {
			Size = UDim2.new(0, 0, 1, 0),
			AutomaticSize = Enum.AutomaticSize.X,
			Position = UDim2.fromOffset(10, 0),
			BackgroundTransparency = 1,
			Text = titleText,
			TextSize = 13,
			TextXAlignment = Enum.TextXAlignment.Left,
		}, header)
		self:_regTheme(titleLbl, "TextColor3", "HeaderText")
		self:_regFont(titleLbl)

		local metaLbl = make("TextLabel", {
			Size = UDim2.new(1, -190, 1, 0),
			Position = UDim2.fromOffset(10, 0),
			BackgroundTransparency = 1,
			Text = table.concat(headerMeta, "  ·  "),
			TextSize = 11,
			TextXAlignment = Enum.TextXAlignment.Left,
			TextTruncate = Enum.TextTruncate.AtEnd,
		}, header)
		self:_regTheme(metaLbl, "TextColor3", "SubText")
		self:_regFont(metaLbl)

		local function syncMetaPos()
			metaLbl.Position = UDim2.fromOffset(18 + titleLbl.AbsoluteSize.X, 0)
		end
		titleLbl:GetPropertyChangedSignal("AbsoluteSize"):Connect(syncMetaPos)
		task.defer(syncMetaPos)

		local showCounter = wcfg.ShowCounter ~= false
		local counterLbl = make("TextLabel", {
			Size = UDim2.fromOffset(58, 20),
			Position = UDim2.new(1, -64, 0.5, 0),
			AnchorPoint = Vector2.new(1, 0.5),
			BackgroundTransparency = 1,
			Text = "0/0",
			TextSize = 11,
			TextXAlignment = Enum.TextXAlignment.Right,
			Visible = showCounter,
		}, header)
		self:_regTheme(counterLbl, "TextColor3", "Accent")
		self:_regFont(counterLbl)

		local minBtn = make("TextButton", {
			Size = UDim2.fromOffset(26, 26),
			Position = UDim2.new(1, -32, 0.5, 0),
			AnchorPoint = Vector2.new(1, 0.5),
			BorderSizePixel = 0,
			Text = self:_iconText("minus"),
			TextSize = 14,
			AutoButtonColor = false,
			ZIndex = 12,
		}, header)
		corner(minBtn, 4)
		self:_regTheme(minBtn, "BackgroundColor3", "Secondary")
		self:_regTheme(minBtn, "TextColor3", "HeaderText")
		self:_regFont(minBtn)

		local closeBtn = make("TextButton", {
			Size = UDim2.fromOffset(26, 26),
			Position = UDim2.new(1, -4, 0.5, 0),
			AnchorPoint = Vector2.new(1, 0.5),
			BorderSizePixel = 0,
			Text = self:_iconText("close"),
			TextSize = 15,
			AutoButtonColor = false,
			ZIndex = 12,
		}, header)
		corner(closeBtn, 4)
		self:_regTheme(closeBtn, "BackgroundColor3", "Secondary")
		self:_regTheme(closeBtn, "TextColor3", "Err")
		self:_regFont(closeBtn)

		-- Drag handle covering header title area
		local dragHandle = make("TextButton", {
			Size = UDim2.new(1, -70, 1, 0),
			BackgroundTransparency = 1,
			Text = "",
			AutoButtonColor = false,
			Active = true,
			ZIndex = 10,
		}, header)

		-- Horizontal Tab Bar
		local tabBar = make("ScrollingFrame", {
			Name = "TabBar",
			Size = UDim2.new(1, 0, 0, TABBAR_H),
			Position = UDim2.fromOffset(0, HEADER_H),
			BorderSizePixel = 0,
			ScrollBarThickness = 2,
			ScrollingDirection = Enum.ScrollingDirection.X,
			AutomaticCanvasSize = Enum.AutomaticSize.X,
			CanvasSize = UDim2.new(0, 0, 0, 0),
			ClipsDescendants = true,
		}, root)
		self:_regTheme(tabBar, "BackgroundColor3", "Secondary")
		self:_regTheme(tabBar, "BackgroundTransparency", nil, 0.05)
		self:_regTheme(tabBar, "ScrollBarImageColor3", "Accent")
		padding(tabBar, 6, 6, 0, 0)
		make("UIListLayout", {
			FillDirection = Enum.FillDirection.Horizontal,
			VerticalAlignment = Enum.VerticalAlignment.Center,
			SortOrder = Enum.SortOrder.LayoutOrder,
			Padding = UDim.new(0, 4),
		}, tabBar)

		local tabLine = make("Frame", {
			Size = UDim2.new(1, 0, 0, 1),
			Position = UDim2.fromOffset(0, HEADER_H + TABBAR_H),
			BorderSizePixel = 0,
		}, root)
		self:_regTheme(tabLine, "BackgroundColor3", "Border")

		-- Body area (holds active tab ScrollingFrame)
		local bodyArea = make("Frame", {
			Name = "Body",
			Size = UDim2.new(1, 0, 1, -(HEADER_H + TABBAR_H + 1)),
			Position = UDim2.fromOffset(0, HEADER_H + TABBAR_H + 1),
			BackgroundTransparency = 1,
			ClipsDescendants = true,
		}, root)

		-- Bottom-right resize grip
		local resizeHandle = make("TextButton", {
			Name = "ResizeHandle",
			Size = UDim2.fromOffset(18, 18),
			Position = UDim2.fromScale(1, 1),
			AnchorPoint = Vector2.new(1, 1),
			BackgroundTransparency = 1,
			Text = "",
			AutoButtonColor = false,
			Active = true,
			ZIndex = 20,
		}, root)
		for i = 1, 2 do
			local len = i == 1 and 10 or 5
			local off = i == 1 and -5 or -3
			local bar = make("Frame", {
				Size = UDim2.fromOffset(len, 1),
				Position = UDim2.new(1, off, 1, off),
				AnchorPoint = Vector2.new(0.5, 0.5),
				Rotation = -45,
				BorderSizePixel = 0,
				Active = false,
				ZIndex = 21,
			}, resizeHandle)
			self:_regTheme(bar, "BackgroundColor3", "Accent")
		end

		-- Mobile floating toggle button (also shown if AlwaysShowToggleButton)
		local hideBtn = nil
		if isTouch or wcfg.AlwaysShowToggleButton then
			hideBtn = make("ImageButton", {
				Name = "MusagetHideBtn",
				Size = UDim2.fromOffset(44, 44),
				Position = UDim2.new(1, -56, 0.16, 0),
				BorderSizePixel = 0,
				ScaleType = Enum.ScaleType.Crop,
				Image = "",
				ZIndex = 300,
			}, screenGui)
			corner(hideBtn, 8)
			self:_regTheme(hideBtn, "BackgroundColor3", "Primary")
			self:_regTheme(stroke(hideBtn, self.Palette.Accent, 1.5, 0), "Color", "Accent")

			local hideLbl = make("TextLabel", {
				Size = UDim2.fromScale(1, 1),
				BackgroundTransparency = 1,
				Text = "M",
				TextSize = 16,
				ZIndex = 301,
			}, hideBtn)
			self:_regTheme(hideLbl, "TextColor3", "Accent")
			self:_regFont(hideLbl)

			if type(wcfg.MobileImage) == "string" and wcfg.MobileImage ~= "" then
				hideBtn.Image = wcfg.MobileImage
				hideLbl.Visible = false
			end
		end

		local win = {
			Root = root,
			Header = header,
			TabBar = tabBar,
			Body = bodyArea,
			HideButton = hideBtn,
			MinimizeKey = wcfg.MinimizeKey or Enum.KeyCode.RightAlt,
			Collapsed = false,
			Hidden = false,
			Tabs = {},
			ActiveTab = nil,
			ColumnThreshold = colThreshold,
			_curW = curW,
			_curH = curH,
			_currentCols = (curW >= colThreshold) and 3 or 1,
			OnStateChange = wcfg.OnStateChange,
			OnClose = wcfg.OnClose,
		}
		self._window = win

		function win:SetMobileImage(assetId)
			if not self.HideButton then return end
			self.HideButton.Image = assetId or ""
			local lbl = self.HideButton:FindFirstChildOfClass("TextLabel")
			if lbl then
				lbl.Visible = (not assetId or assetId == "")
			end
		end

		function win:_updateCounter()
			if not showCounter then return end
			counterLbl.Text = tostring(lib.LoadedFeatures) .. "/" .. tostring(lib.TotalFeatures)
		end

		function win:_refreshTabColors()
			for _, tab in ipairs(self.Tabs) do
				local active = (tab == self.ActiveTab)
				tab._btn.BackgroundColor3 = active and lib.Palette.Primary or lib.Palette.Secondary
				tab._btn.TextColor3 = active and lib.Palette.HeaderText or lib.Palette.SubText
				tab._indicator.Visible = active
				tab._indicator.BackgroundColor3 = lib.Palette.Accent
			end
		end

		function win:SetCollapsed(flag)
			self.Collapsed = flag == true
			tabBar.Visible = not self.Collapsed
			tabLine.Visible = not self.Collapsed
			bodyArea.Visible = not self.Collapsed
			resizeHandle.Visible = not self.Collapsed
			minBtn.Text = lib:_iconText(self.Collapsed and "plus" or "minus")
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

		function win:SetColumnThreshold(px)
			self.ColumnThreshold = math.max(320, tonumber(px) or 620)
			self:_applyColumnsIfNeeded()
		end

		function win:_applyColumnsIfNeeded()
			local wantCols = (self._curW >= self.ColumnThreshold) and 3 or 1
			local changed = (wantCols ~= self._currentCols)
			self._currentCols = wantCols
			if changed and self.ActiveTab then
				self.ActiveTab:_relayoutSections(wantCols)
			end
		end

		minBtn.MouseButton1Click:Connect(function()
			win:SetCollapsed(not win.Collapsed)
		end)

		closeBtn.MouseButton1Click:Connect(function()
			if type(win.OnClose) == "function" then
				pcall(win.OnClose)
			else
				lib:Destroy()
			end
		end)

		-- Dragging & Resizing via single shared RenderStepped loop
		do
			local dragging, resizing, hbtnDrag = false, false, false
			local dragStartMouse, dragStartPos = Vector3.zero, Vector2.zero
			local resizeStartMouse, resizeStartSize = Vector3.zero, Vector2.zero
			local hbtnStartMouse, hbtnStartPos, hbtnMoved = Vector3.zero, Vector2.zero, false
			local latestMouse = Vector3.zero
			local dirty = false

			local function notifyState()
				if type(win.OnStateChange) == "function" then
					pcall(win.OnStateChange, {
						Position = { root.Position.X.Offset, root.Position.Y.Offset },
						Size = { win._curW, win._curH },
					})
				end
			end

			dragHandle.InputBegan:Connect(function(inp)
				if dragging or resizing then return end
				if inp.UserInputType ~= Enum.UserInputType.MouseButton1 and inp.UserInputType ~= Enum.UserInputType.Touch then return end
				dragging = true
				dragStartMouse = inp.Position
				latestMouse = inp.Position
				dragStartPos = Vector2.new(root.Position.X.Offset, root.Position.Y.Offset)
				dirty = false
				lib:_startGesture("win_drag", function()
					if not dragging or not dirty then return end
					dirty = false
					local vps = getViewport()
					local d = latestMouse - dragStartMouse
					local ah = win.Collapsed and HEADER_H or win._curH
					local nx = clamp(round(dragStartPos.X + d.X), 4, math.max(4, vps.X - win._curW - 4))
					local ny = clamp(round(dragStartPos.Y + d.Y), 4, math.max(4, vps.Y - ah - 4))
					root.Position = UDim2.fromOffset(nx, ny)
				end)
			end)

			resizeHandle.InputBegan:Connect(function(inp)
				if win.Collapsed or dragging or resizing then return end
				if inp.UserInputType ~= Enum.UserInputType.MouseButton1 and inp.UserInputType ~= Enum.UserInputType.Touch then return end
				resizing = true
				resizeStartMouse = inp.Position
				latestMouse = inp.Position
				resizeStartSize = Vector2.new(win._curW, win._curH)
				dirty = false
				lib:_startGesture("win_resize", function()
					if not resizing or not dirty then return end
					dirty = false
					local vps = getViewport()
					local d = latestMouse - resizeStartMouse
					local lw = math.max(minW, vps.X - root.Position.X.Offset - 4)
					local lh = math.max(minH, vps.Y - root.Position.Y.Offset - 4)
					win._curW = clamp(round(resizeStartSize.X + d.X), minW, math.min(maxW, lw))
					win._curH = clamp(round(resizeStartSize.Y + d.Y), minH, math.min(maxH, lh))
					root.Size = UDim2.fromOffset(win._curW, win._curH)
					win:_applyColumnsIfNeeded()
				end)
			end)

			if hideBtn then
				hideBtn.InputBegan:Connect(function(inp)
					if inp.UserInputType ~= Enum.UserInputType.MouseButton1 and inp.UserInputType ~= Enum.UserInputType.Touch then return end
					hbtnDrag = true
					hbtnMoved = false
					hbtnStartMouse = inp.Position
					latestMouse = inp.Position
					hbtnStartPos = Vector2.new(hideBtn.AbsolutePosition.X, hideBtn.AbsolutePosition.Y)
					dirty = false
					lib:_startGesture("hbtn_drag", function()
						if not hbtnDrag or not dirty then return end
						dirty = false
						local d = latestMouse - hbtnStartMouse
						if d.Magnitude > 5 then hbtnMoved = true end
						if hbtnMoved then
							local vps = getViewport()
							local nx = clamp(round(hbtnStartPos.X + d.X), 4, math.max(4, vps.X - 48))
							local ny = clamp(round(hbtnStartPos.Y + d.Y), 4, math.max(4, vps.Y - 48))
							hideBtn.Position = UDim2.fromOffset(nx, ny)
						end
					end)
				end)
			end

			lib:_track(UserInputService.InputChanged:Connect(function(inp)
				if (dragging or resizing or hbtnDrag) and (inp.UserInputType == Enum.UserInputType.MouseMovement or inp.UserInputType == Enum.UserInputType.Touch) then
					latestMouse = inp.Position
					dirty = true
				end
			end))

			lib:_track(UserInputService.InputEnded:Connect(function(inp)
				if inp.UserInputType ~= Enum.UserInputType.MouseButton1 and inp.UserInputType ~= Enum.UserInputType.Touch then return end
				local wasWin = dragging or resizing
				if dragging then
					dragging = false
					lib:_stopGesture("win_drag")
				end
				if resizing then
					resizing = false
					lib:_stopGesture("win_resize")
				end
				if hbtnDrag then
					hbtnDrag = false
					lib:_stopGesture("hbtn_drag")
					if not hbtnMoved then
						win:ToggleVisible()
					end
				end
				if wasWin then
					notifyState()
				end
			end))
		end

		-- ====================================================================
		-- Tabs & Adaptive 1 / 3 Column Sections
		-- ====================================================================

		function win:SelectTab(tab)
			if not tab then return end
			for _, t in ipairs(self.Tabs) do
				t._scroll.Visible = (t == tab)
			end
			self.ActiveTab = tab
			self:_refreshTabColors()
			tab:_materialize()
			tab:_relayoutSections(self._currentCols)
		end

		function win:AddTab(tcfg)
			tcfg = type(tcfg) == "string" and { Title = tcfg } or (tcfg or {})
			local tTitle = tostring(tcfg.Title or "Tab")
			local iconStr = tcfg.Icon and lib:_iconText(tcfg.Icon) or ""
			local btnLabel = iconStr ~= "" and (iconStr .. " " .. tTitle) or tTitle

			local tIdx = #self.Tabs + 1
			local tabBtn = make("TextButton", {
				Name = "Tab_" .. tTitle,
				Size = UDim2.new(0, 0, 1, -6),
				AutomaticSize = Enum.AutomaticSize.X,
				BorderSizePixel = 0,
				Text = btnLabel,
				TextSize = 12,
				AutoButtonColor = false,
				LayoutOrder = tIdx,
			}, tabBar)
			corner(tabBtn, 4)
			padding(tabBtn, 10, 10, 0, 0)
			lib:_regFont(tabBtn)

			local indicator = make("Frame", {
				Size = UDim2.new(1, -8, 0, 2),
				Position = UDim2.new(0.5, 0, 1, 1),
				AnchorPoint = Vector2.new(0.5, 1),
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
				AutomaticCanvasSize = Enum.AutomaticSize.Y,
				CanvasSize = UDim2.new(0, 0, 0, 0),
				ScrollingDirection = Enum.ScrollingDirection.Y,
				Visible = false,
			}, bodyArea)
			padding(scroll, 8, 8, 8, 8)
			lib:_regTheme(scroll, "ScrollBarImageColor3", "Accent")

			-- 3 vertical column containers (instant pack with zero UIGridLayout gaps)
			local colsContainer = make("Frame", {
				Size = UDim2.new(1, -4, 0, 0),
				AutomaticSize = Enum.AutomaticSize.Y,
				BackgroundTransparency = 1,
			}, scroll)

			local colFrames = {}
			for ci = 1, 3 do
				local cf = make("Frame", {
					Name = "Col" .. tostring(ci),
					Size = UDim2.new(1, 0, 0, 0),
					AutomaticSize = Enum.AutomaticSize.Y,
					BackgroundTransparency = 1,
					Visible = (ci == 1),
				}, colsContainer)
				make("UIListLayout", {
					SortOrder = Enum.SortOrder.LayoutOrder,
					Padding = UDim.new(0, 8),
				}, cf)
				colFrames[ci] = cf
			end

			local tab = {
				Title = tTitle,
				Sections = {},
				_btn = tabBtn,
				_indicator = indicator,
				_scroll = scroll,
				_cols = colFrames,
				_materialized = (tcfg.Lazy == false) or (tIdx == 1),
				_queue = {},
				_lastCols = 0,
				_isFavorites = tcfg.IsFavorites == true,
			}

			table.insert(self.Tabs, tab)

			if tab._isFavorites then
				lib._favTab = tab
			end

			function tab:_relayoutSections(wantCols)
				local n = #self.Sections
				if n == 0 then return end
				local activeCols = 1
				if wantCols >= 3 and n >= 3 then
					activeCols = 3
				elseif wantCols >= 3 and n == 2 then
					activeCols = 2
				end

				local gap = 8
				for ci = 1, 3 do
					local cf = self._cols[ci]
					if ci <= activeCols then
						cf.Visible = true
						local frac = 1 / activeCols
						local gapAdj = -gap * (activeCols - 1) / activeCols
						cf.Size = UDim2.new(frac, round(gapAdj), 0, 0)
						cf.Position = UDim2.new(frac * (ci - 1), round(gap * (ci - 1) / activeCols), 0, 0)
					else
						cf.Visible = false
					end
				end

				for si, sec in ipairs(self.Sections) do
					local targetCol = ((si - 1) % activeCols) + 1
					if sec.Frame.Parent ~= self._cols[targetCol] then
						sec.Frame.Parent = self._cols[targetCol]
					end
					sec.Frame.LayoutOrder = si
				end
				self._lastCols = activeCols
			end

			function tab:_materialize()
				if self._materialized then return end
				self._materialized = true
				for i = 1, #self._queue do
					local fn = self._queue[i]
					local ok, err = pcall(fn)
					if not ok then
						warn("[MusagetUI] build error (" .. self.Title .. "): " .. tostring(err))
					end
				end
				table.clear(self._queue)
				self:_relayoutSections(win._currentCols)
			end

			tabBtn.MouseButton1Click:Connect(function()
				win:SelectTab(tab)
			end)

			local function enqueueOrRun(fn)
				if tab._materialized then
					fn()
				else
					table.insert(tab._queue, fn)
				end
			end

			function tab:AddSection(secTitle, scfg)
				scfg = type(scfg) == "table" and scfg or {}
				local secFrame = make("Frame", {
					Name = "Sec_" .. tostring(secTitle or "Section"),
					Size = UDim2.new(1, 0, 0, 0),
					AutomaticSize = Enum.AutomaticSize.Y,
					BorderSizePixel = 0,
				}, colFrames[1])
				corner(secFrame, 5)
				lib:_regTheme(secFrame, "BackgroundColor3", "Secondary")
				lib:_regTheme(secFrame, "BackgroundTransparency", nil, 0.03)
				lib:_regTheme(stroke(secFrame, lib.Palette.Border, 1, 0.25), "Color", "Border")

				local headerBtn = make("TextButton", {
					Size = UDim2.new(1, 0, 0, 26),
					BackgroundTransparency = 1,
					Text = "",
					AutoButtonColor = false,
				}, secFrame)

				local secLbl = make("TextLabel", {
					Size = UDim2.new(1, -30, 1, 0),
					Position = UDim2.fromOffset(10, 0),
					BackgroundTransparency = 1,
					Text = tostring(secTitle or ""),
					TextSize = 12,
					TextXAlignment = Enum.TextXAlignment.Left,
					TextTruncate = Enum.TextTruncate.AtEnd,
				}, headerBtn)
				lib:_regTheme(secLbl, "TextColor3", "Accent")
				lib:_regFont(secLbl)

				local secArrow = make("TextLabel", {
					Size = UDim2.fromOffset(20, 26),
					Position = UDim2.new(1, -24, 0, 0),
					BackgroundTransparency = 1,
					Text = lib:_iconText("chevron_down"),
					TextSize = 12,
				}, headerBtn)
				lib:_regTheme(secArrow, "TextColor3", "SubText")
				lib:_regFont(secArrow)

				local secDiv = make("Frame", {
					Size = UDim2.new(1, -16, 0, 1),
					Position = UDim2.fromOffset(8, 25),
					BorderSizePixel = 0,
				}, secFrame)
				lib:_regTheme(secDiv, "BackgroundColor3", "Border")

				local content = make("Frame", {
					Size = UDim2.new(1, 0, 0, 0),
					Position = UDim2.fromOffset(0, 26),
					AutomaticSize = Enum.AutomaticSize.Y,
					BackgroundTransparency = 1,
				}, secFrame)
				padding(content, 8, 8, 6, 8)
				make("UIListLayout", {
					SortOrder = Enum.SortOrder.LayoutOrder,
					Padding = UDim.new(0, 5),
				}, content)

				local open = scfg.DefaultOpen ~= false
				content.Visible = open
				secDiv.Visible = open
				secArrow.Text = open and lib:_iconText("chevron_down") or lib:_iconText("chevron_right")

				headerBtn.MouseButton1Click:Connect(function()
					open = not open
					content.Visible = open
					secDiv.Visible = open
					secArrow.Text = open and lib:_iconText("chevron_down") or lib:_iconText("chevron_right")
				end)

				local sec = {
					Title = tostring(secTitle or ""),
					Frame = secFrame,
					Content = content,
					_nextOrder = 0,
				}
				table.insert(self.Sections, sec)

				if tab._isFavorites and not lib._favSection then
					lib._favSection = sec
					-- Mirror any favorites preloaded from config
					for _, fid in ipairs(lib.Favorites) do
						local fmeta = lib.FeatureRegistry[fid]
						if fmeta then lib:_addFavoriteMirror(fmeta) end
					end
				end

				local function nextOrder()
					sec._nextOrder = sec._nextOrder + 1
					return sec._nextOrder
				end

				local function makeRowBase(hPx, order)
					local row = make("Frame", {
						Size = UDim2.new(1, 0, 0, hPx or 28),
						BorderSizePixel = 0,
						LayoutOrder = order,
					}, content)
					corner(row, 4)
					lib:_regTheme(row, "BackgroundColor3", "Element")
					lib:_regTheme(stroke(row, lib.Palette.Border, 1, 0.45), "Color", "Border")
					return row
				end

				local function attachStar(parentRow, id, allowFav, rightOffset)
					if allowFav == false then return nil end
					local starBtn = make("TextButton", {
						Size = UDim2.fromOffset(20, 20),
						Position = UDim2.new(1, -(rightOffset or 4), 0.5, 0),
						AnchorPoint = Vector2.new(1, 0.5),
						BackgroundTransparency = 1,
						Text = lib:IsFavorite(id) and lib:_iconText("star") or lib:_iconText("star_off"),
						TextSize = 13,
						AutoButtonColor = false,
						ZIndex = 4,
					}, parentRow)
					lib:_regFont(starBtn)
					local function refresh()
						local fav = lib:IsFavorite(id)
						starBtn.Text = fav and lib:_iconText("star") or lib:_iconText("star_off")
						starBtn.TextColor3 = fav and lib.Palette.Accent or lib.Palette.SubText
					end
					refresh()
					lib:_regThemeCb(starBtn, refresh)
					starBtn.MouseButton1Click:Connect(function()
						lib:ToggleFavorite(id)
					end)
					return refresh
				end

				local function registerMeta(id, meta)
					if not id or meta._noCounter then return end
					if not lib.FeatureRegistry[id] then
						lib.FeatureRegistry[id] = meta
						table.insert(lib.FeatureOrder, id)
					else
						for k, v in pairs(meta) do
							lib.FeatureRegistry[id][k] = v
						end
					end
					if lib.FavoriteSet[id] and lib._favSection then
						lib:_addFavoriteMirror(lib.FeatureRegistry[id])
					end
				end

				local function makeId(kind, ecfg)
					if type(ecfg.Id) == "string" and ecfg.Id ~= "" then
						return ecfg.Id
					end
					return tab.Title .. "/" .. sec.Title .. "/" .. kind .. "/" .. tostring(ecfg.Title or "item")
				end

				-- Direct element builders (used immediately or when tab materializes)
				function sec:_createElementDirect(kind, ecfg, proxy, order, id)
					ecfg = ecfg or {}
					local eTitle = tostring(ecfg.Title or ecfg.Name or kind)
					local eDesc = ecfg.Description and tostring(ecfg.Description) or ""
					local allowFav = (ecfg.Favorite ~= false) and (not ecfg._noCounter)

					if kind == "Button" then
						local row = make("TextButton", {
							Size = UDim2.new(1, 0, 0, eDesc ~= "" and 38 or 28),
							BorderSizePixel = 0,
							Text = "",
							AutoButtonColor = false,
							LayoutOrder = order,
						}, content)
						corner(row, 4)
						lib:_regTheme(row, "BackgroundColor3", "Element")
						lib:_regTheme(stroke(row, lib.Palette.Border, 1, 0.35), "Color", "Border")

						local tLbl = make("TextLabel", {
							Size = UDim2.new(1, allowFav and -50 or -28, 0, 16),
							Position = UDim2.fromOffset(8, eDesc ~= "" and 4 or 6),
							BackgroundTransparency = 1,
							Text = eTitle,
							TextSize = 12,
							TextXAlignment = Enum.TextXAlignment.Left,
							TextTruncate = Enum.TextTruncate.AtEnd,
						}, row)
						lib:_regTheme(tLbl, "TextColor3", "Text")
						lib:_regFont(tLbl)

						local dLbl = nil
						if eDesc ~= "" then
							dLbl = make("TextLabel", {
								Size = UDim2.new(1, allowFav and -50 or -28, 0, 13),
								Position = UDim2.fromOffset(8, 20),
								BackgroundTransparency = 1,
								Text = eDesc,
								TextSize = 10,
								TextXAlignment = Enum.TextXAlignment.Left,
								TextTruncate = Enum.TextTruncate.AtEnd,
							}, row)
							lib:_regTheme(dLbl, "TextColor3", "SubText")
							lib:_regFont(dLbl)
						end

						local arrow = make("TextLabel", {
							Size = UDim2.fromOffset(16, 20),
							Position = UDim2.new(1, -6, 0.5, 0),
							AnchorPoint = Vector2.new(1, 0.5),
							BackgroundTransparency = 1,
							Text = lib:_iconText("chevron_right"),
							TextSize = 14,
						}, row)
						lib:_regTheme(arrow, "TextColor3", "SubText")
						lib:_regFont(arrow)

						local refreshStar = attachStar(row, id, allowFav, 22)
						if id and lib.FeatureRegistry[id] then
							lib.FeatureRegistry[id].refreshStar = refreshStar
						end

						row.MouseButton1Click:Connect(function()
							if type(ecfg.Callback) == "function" then
								pcall(ecfg.Callback)
							end
						end)
						row.MouseButton2Click:Connect(function()
							if allowFav and id then
								lib:BeginHotkeyBind(id)
							end
						end)

						return {
							Frame = row,
							SetTitle = function(_, s) tLbl.Text = tostring(s) end,
							SetDesc = function(_, s) if dLbl then dLbl.Text = tostring(s) end end,
							Destroy = function() row:Destroy() end,
						}

					elseif kind == "Toggle" then
						local state = (proxy and proxy.Value ~= nil) and proxy.Value or (ecfg.Default == true)
						local row = make("TextButton", {
							Size = UDim2.new(1, 0, 0, eDesc ~= "" and 38 or 28),
							BorderSizePixel = 0,
							Text = "",
							AutoButtonColor = false,
							LayoutOrder = order,
						}, content)
						corner(row, 4)
						lib:_regTheme(row, "BackgroundColor3", "Element")
						lib:_regTheme(stroke(row, lib.Palette.Border, 1, 0.35), "Color", "Border")

						local tLbl = make("TextLabel", {
							Size = UDim2.new(1, allowFav and -68 or -44, 0, 16),
							Position = UDim2.fromOffset(8, eDesc ~= "" and 4 or 6),
							BackgroundTransparency = 1,
							Text = eTitle,
							TextSize = 12,
							TextXAlignment = Enum.TextXAlignment.Left,
							TextTruncate = Enum.TextTruncate.AtEnd,
						}, row)
						lib:_regTheme(tLbl, "TextColor3", "Text")
						lib:_regFont(tLbl)

						local dLbl = nil
						if eDesc ~= "" then
							dLbl = make("TextLabel", {
								Size = UDim2.new(1, allowFav and -68 or -44, 0, 13),
								Position = UDim2.fromOffset(8, 20),
								BackgroundTransparency = 1,
								Text = eDesc,
								TextSize = 10,
								TextXAlignment = Enum.TextXAlignment.Left,
								TextTruncate = Enum.TextTruncate.AtEnd,
							}, row)
							lib:_regTheme(dLbl, "TextColor3", "SubText")
							lib:_regFont(dLbl)
						end

						local switchBg = make("Frame", {
							Size = UDim2.fromOffset(32, 16),
							Position = UDim2.new(1, -8, 0.5, 0),
							AnchorPoint = Vector2.new(1, 0.5),
							BorderSizePixel = 0,
						}, row)
						corner(switchBg, 8)
						local swStroke = stroke(switchBg, lib.Palette.Border, 1, 0.2)

						local knob = make("Frame", {
							Size = UDim2.fromOffset(12, 12),
							Position = UDim2.new(0, 2, 0.5, 0),
							AnchorPoint = Vector2.new(0, 0.5),
							BorderSizePixel = 0,
						}, switchBg)
						corner(knob, 6)

						local function render()
							switchBg.BackgroundColor3 = state and lib.Palette.Accent or lib.Palette.Input
							swStroke.Color = state and lib.Palette.Accent or lib.Palette.Border
							knob.BackgroundColor3 = state and lib.Palette.AccentText or lib.Palette.SubText
							knob.Position = state and UDim2.new(1, -14, 0.5, 0) or UDim2.new(0, 2, 0.5, 0)
						end
						render()
						lib:_regThemeCb(switchBg, render)

						local function setVal(v, silent)
							state = v == true
							if proxy then proxy.Value = state end
							render()
							if lib._favControls[id] and lib._favControls[id]._syncVisual then
								lib._favControls[id]._syncVisual(state)
							end
							lib:_refreshHotkeysOverlay()
							if not silent and type(ecfg.Callback) == "function" then
								pcall(ecfg.Callback, state)
							end
						end

						local refreshStar = attachStar(row, id, allowFav, 44)
						if id and lib.FeatureRegistry[id] then
							lib.FeatureRegistry[id].refreshStar = refreshStar
						end

						row.MouseButton1Click:Connect(function()
							setVal(not state, false)
						end)
						row.MouseButton2Click:Connect(function()
							if allowFav and id then
								lib:BeginHotkeyBind(id)
							end
						end)

						return {
							Frame = row,
							SetValue = function(_, v, silent) setVal(v, silent) end,
							_syncVisual = function(v)
								state = v == true
								render()
							end,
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

						local row = makeRowBase(42, order)
						local tLbl = make("TextLabel", {
							Size = UDim2.new(1, allowFav and -84 or -62, 0, 16),
							Position = UDim2.fromOffset(8, 3),
							BackgroundTransparency = 1,
							Text = eTitle,
							TextSize = 12,
							TextXAlignment = Enum.TextXAlignment.Left,
							TextTruncate = Enum.TextTruncate.AtEnd,
						}, row)
						lib:_regTheme(tLbl, "TextColor3", "Text")
						lib:_regFont(tLbl)

						local vLbl = make("TextLabel", {
							Size = UDim2.fromOffset(52, 16),
							Position = UDim2.new(1, allowFav and -28 or -8, 0, 3),
							AnchorPoint = Vector2.new(1, 0),
							BackgroundTransparency = 1,
							Text = formatNumber(val, step) .. suffix,
							TextSize = 11,
							TextXAlignment = Enum.TextXAlignment.Right,
						}, row)
						lib:_regTheme(vLbl, "TextColor3", "Accent")
						lib:_regFont(vLbl)

						local track = make("TextButton", {
							Size = UDim2.new(1, -16, 0, 10),
							Position = UDim2.fromOffset(8, 24),
							BorderSizePixel = 0,
							Text = "",
							AutoButtonColor = false,
						}, row)
						corner(track, 5)
						lib:_regTheme(track, "BackgroundColor3", "Input")
						lib:_regTheme(stroke(track, lib.Palette.Border, 1, 0.3), "Color", "Border")

						local fill = make("Frame", {
							Size = UDim2.fromScale(maxV > minV and clamp((val - minV) / (maxV - minV), 0, 1) or 0, 1),
							BorderSizePixel = 0,
						}, track)
						corner(fill, 5)
						lib:_regTheme(fill, "BackgroundColor3", "Accent")

						local function render()
							local frac = maxV > minV and clamp((val - minV) / (maxV - minV), 0, 1) or 0
							fill.Size = UDim2.fromScale(frac, 1)
							vLbl.Text = formatNumber(val, step) .. suffix
						end

						local function setVal(nv, silent)
							val = snapStep(tonumber(nv) or minV, minV, maxV, step)
							if proxy then proxy.Value = val end
							render()
							if not silent and type(ecfg.Callback) == "function" then
								pcall(ecfg.Callback, val)
							end
						end

						local dragging = false
						local lastX = 0
						local gId = "sld_" .. tostring(row)

						track.InputBegan:Connect(function(inp)
							if inp.UserInputType ~= Enum.UserInputType.MouseButton1 and inp.UserInputType ~= Enum.UserInputType.Touch then return end
							dragging = true
							lastX = inp.Position.X
							tab._scroll.ScrollingEnabled = false
							local function apply()
								local tw = math.max(1, track.AbsoluteSize.X)
								local frac = clamp((lastX - track.AbsolutePosition.X) / tw, 0, 1)
								setVal(minV + (maxV - minV) * frac, false)
							end
							lib:_startGesture(gId, function()
								if not dragging or not track.Parent then
									lib:_stopGesture(gId)
									return
								end
								apply()
							end)
							apply()
						end)

						local c1 = UserInputService.InputChanged:Connect(function(inp)
							if dragging and (inp.UserInputType == Enum.UserInputType.MouseMovement or inp.UserInputType == Enum.UserInputType.Touch) then
								lastX = inp.Position.X
							end
						end)
						local c2 = UserInputService.InputEnded:Connect(function(inp)
							if dragging and (inp.UserInputType == Enum.UserInputType.MouseButton1 or inp.UserInputType == Enum.UserInputType.Touch) then
								dragging = false
								tab._scroll.ScrollingEnabled = true
								lib:_stopGesture(gId)
							end
						end)
						row.Destroying:Connect(function()
							pcall(function() c1:Disconnect() end)
							pcall(function() c2:Disconnect() end)
							lib:_stopGesture(gId)
						end)

						local refreshStar = attachStar(row, id, allowFav, 4)
						if id and lib.FeatureRegistry[id] then
							lib.FeatureRegistry[id].refreshStar = refreshStar
						end

						return {
							Frame = row,
							SetValue = function(_, nv, silent) setVal(nv, silent) end,
							Destroy = function() row:Destroy() end,
						}

					elseif kind == "HueSlider" then
						local val = clamp((proxy and proxy.Value ~= nil) and proxy.Value or (tonumber(ecfg.Default) or 0), 0, 1)
						local row = makeRowBase(42, order)

						local tLbl = make("TextLabel", {
							Size = UDim2.new(1, allowFav and -84 or -62, 0, 16),
							Position = UDim2.fromOffset(8, 3),
							BackgroundTransparency = 1,
							Text = eTitle,
							TextSize = 12,
							TextXAlignment = Enum.TextXAlignment.Left,
							TextTruncate = Enum.TextTruncate.AtEnd,
						}, row)
						lib:_regTheme(tLbl, "TextColor3", "Text")
						lib:_regFont(tLbl)

						local vLbl = make("TextLabel", {
							Size = UDim2.fromOffset(48, 16),
							Position = UDim2.new(1, allowFav and -28 or -8, 0, 3),
							AnchorPoint = Vector2.new(1, 0),
							BackgroundTransparency = 1,
							Text = tostring(round(val * 360)) .. "°",
							TextSize = 11,
							TextXAlignment = Enum.TextXAlignment.Right,
						}, row)
						lib:_regTheme(vLbl, "TextColor3", "SubText")
						lib:_regFont(vLbl)

						local bar = make("TextButton", {
							Size = UDim2.new(1, -16, 0, 12),
							Position = UDim2.fromOffset(8, 23),
							BackgroundColor3 = Color3.new(1, 1, 1),
							BorderSizePixel = 0,
							Text = "",
							AutoButtonColor = false,
						}, row)
						corner(bar, 4)
						make("UIGradient", { Color = HUE_SEQUENCE }, bar)
						lib:_regTheme(stroke(bar, lib.Palette.Border, 1, 0.25), "Color", "Border")

						local knob = make("Frame", {
							Size = UDim2.new(0, 4, 1, 4),
							Position = UDim2.new(val, 0, 0.5, 0),
							AnchorPoint = Vector2.new(0.5, 0.5),
							BackgroundColor3 = Color3.new(1, 1, 1),
							BorderSizePixel = 0,
						}, bar)
						stroke(knob, Color3.new(0, 0, 0), 1, 0.2)

						local function setVal(nv, silent)
							val = clamp(tonumber(nv) or 0, 0, 1)
							if proxy then proxy.Value = val end
							knob.Position = UDim2.new(val, 0, 0.5, 0)
							vLbl.Text = tostring(round(val * 360)) .. "°"
							if not silent and type(ecfg.Callback) == "function" then
								pcall(ecfg.Callback, val, Color3.fromHSV(val, 1, 1))
							end
						end

						local dragging = false
						local lastX = 0
						local gId = "hue_" .. tostring(row)

						bar.InputBegan:Connect(function(inp)
							if inp.UserInputType ~= Enum.UserInputType.MouseButton1 and inp.UserInputType ~= Enum.UserInputType.Touch then return end
							dragging = true
							lastX = inp.Position.X
							tab._scroll.ScrollingEnabled = false
							local function apply()
								local bw = math.max(1, bar.AbsoluteSize.X)
								setVal((lastX - bar.AbsolutePosition.X) / bw, false)
							end
							lib:_startGesture(gId, function()
								if not dragging or not bar.Parent then
									lib:_stopGesture(gId)
									return
								end
								apply()
							end)
							apply()
						end)

						local c1 = UserInputService.InputChanged:Connect(function(inp)
							if dragging and (inp.UserInputType == Enum.UserInputType.MouseMovement or inp.UserInputType == Enum.UserInputType.Touch) then
								lastX = inp.Position.X
							end
						end)
						local c2 = UserInputService.InputEnded:Connect(function(inp)
							if dragging and (inp.UserInputType == Enum.UserInputType.MouseButton1 or inp.UserInputType == Enum.UserInputType.Touch) then
								dragging = false
								tab._scroll.ScrollingEnabled = true
								lib:_stopGesture(gId)
							end
						end)
						row.Destroying:Connect(function()
							pcall(function() c1:Disconnect() end)
							pcall(function() c2:Disconnect() end)
							lib:_stopGesture(gId)
						end)

						local refreshStar = attachStar(row, id, allowFav, 4)
						if id and lib.FeatureRegistry[id] then
							lib.FeatureRegistry[id].refreshStar = refreshStar
						end

						return {
							Frame = row,
							SetValue = function(_, nv, silent) setVal(nv, silent) end,
							Destroy = function() row:Destroy() end,
						}

					elseif kind == "ColorPicker" then
						local col = (proxy and typeof(proxy.Value) == "Color3") and proxy.Value or (typeof(ecfg.Default) == "Color3" and ecfg.Default or lib.Palette.Accent)
						local row = make("TextButton", {
							Size = UDim2.new(1, 0, 0, 28),
							BorderSizePixel = 0,
							Text = "",
							AutoButtonColor = false,
							LayoutOrder = order,
						}, content)
						corner(row, 4)
						lib:_regTheme(row, "BackgroundColor3", "Element")
						lib:_regTheme(stroke(row, lib.Palette.Border, 1, 0.35), "Color", "Border")

						local tLbl = make("TextLabel", {
							Size = UDim2.new(1, allowFav and -118 or -94, 1, 0),
							Position = UDim2.fromOffset(8, 0),
							BackgroundTransparency = 1,
							Text = eTitle,
							TextSize = 12,
							TextXAlignment = Enum.TextXAlignment.Left,
							TextTruncate = Enum.TextTruncate.AtEnd,
						}, row)
						lib:_regTheme(tLbl, "TextColor3", "Text")
						lib:_regFont(tLbl)

						local hexLbl = make("TextLabel", {
							Size = UDim2.fromOffset(58, 16),
							Position = UDim2.new(1, allowFav and -56 or -36, 0.5, 0),
							AnchorPoint = Vector2.new(1, 0.5),
							BackgroundTransparency = 1,
							Text = colorToHex(col),
							TextSize = 11,
							TextXAlignment = Enum.TextXAlignment.Right,
						}, row)
						lib:_regTheme(hexLbl, "TextColor3", "SubText")
						lib:_regFont(hexLbl)

						local swatch = make("Frame", {
							Size = UDim2.fromOffset(22, 16),
							Position = UDim2.new(1, allowFav and -28 or -8, 0.5, 0),
							AnchorPoint = Vector2.new(1, 0.5),
							BackgroundColor3 = col,
							BorderSizePixel = 0,
						}, row)
						corner(swatch, 3)
						lib:_regTheme(stroke(swatch, lib.Palette.Border, 1, 0.15), "Color", "Border")

						local function setVal(nc, silent)
							if typeof(nc) ~= "Color3" then return end
							col = nc
							if proxy then proxy.Value = col end
							swatch.BackgroundColor3 = col
							hexLbl.Text = colorToHex(col)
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

						local refreshStar = attachStar(row, id, allowFav, 4)
						if id and lib.FeatureRegistry[id] then
							lib.FeatureRegistry[id].refreshStar = refreshStar
						end

						return {
							Frame = row,
							SetValue = function(_, nc, silent) setVal(nc, silent) end,
							Destroy = function() row:Destroy() end,
						}

					elseif kind == "Dropdown" then
						local options = ecfg.Options or {}
						local multi = ecfg.Multi == true
						local val = (proxy and proxy.Value ~= nil) and proxy.Value or ecfg.Default
						if multi and type(val) ~= "table" then val = {} end

						local row = make("TextButton", {
							Size = UDim2.new(1, 0, 0, 28),
							BorderSizePixel = 0,
							Text = "",
							AutoButtonColor = false,
							LayoutOrder = order,
						}, content)
						corner(row, 4)
						lib:_regTheme(row, "BackgroundColor3", "Element")
						lib:_regTheme(stroke(row, lib.Palette.Border, 1, 0.35), "Color", "Border")

						local tLbl = make("TextLabel", {
							Size = UDim2.new(0.46, -8, 1, 0),
							Position = UDim2.fromOffset(8, 0),
							BackgroundTransparency = 1,
							Text = eTitle,
							TextSize = 12,
							TextXAlignment = Enum.TextXAlignment.Left,
							TextTruncate = Enum.TextTruncate.AtEnd,
						}, row)
						lib:_regTheme(tLbl, "TextColor3", "Text")
						lib:_regFont(tLbl)

						local vLbl = make("TextLabel", {
							Size = UDim2.new(0.54, allowFav and -30 or -10, 1, 0),
							Position = UDim2.new(1, allowFav and -26 or -8, 0, 0),
							AnchorPoint = Vector2.new(1, 0),
							BackgroundTransparency = 1,
							Text = "--",
							TextSize = 11,
							TextXAlignment = Enum.TextXAlignment.Right,
							TextTruncate = Enum.TextTruncate.AtEnd,
						}, row)
						lib:_regTheme(vLbl, "TextColor3", "Accent")
						lib:_regFont(vLbl)

						local function formatDisplay()
							if multi and type(val) == "table" then
								local list = {}
								for _, opt in ipairs(options) do
									if val[opt] then table.insert(list, tostring(opt)) end
								end
								return #list > 0 and table.concat(list, ", ") or "--"
							end
							return (val ~= nil and tostring(val) ~= "") and tostring(val) or "--"
						end
						vLbl.Text = formatDisplay()

						local function setVal(nv, silent)
							val = nv
							if proxy then proxy.Value = val end
							vLbl.Text = formatDisplay()
							if not silent and type(ecfg.Callback) == "function" then
								pcall(ecfg.Callback, val)
							end
						end

						row.MouseButton1Click:Connect(function()
							lib:_openDropdownPicker({
								Title = eTitle,
								Options = options,
								Multi = multi,
								Selected = val,
								Searchable = ecfg.Searchable,
								SearchPlaceholder = ecfg.SearchPlaceholder,
								OnSelect = function(picked)
									setVal(picked, false)
								end,
							})
						end)

						local refreshStar = attachStar(row, id, allowFav, 4)
						if id and lib.FeatureRegistry[id] then
							lib.FeatureRegistry[id].refreshStar = refreshStar
						end

						return {
							Frame = row,
							SetValue = function(_, nv, silent) setVal(nv, silent) end,
							SetOptions = function(_, newOpts)
								options = type(newOpts) == "table" and newOpts or {}
								vLbl.Text = formatDisplay()
							end,
							Destroy = function() row:Destroy() end,
						}

					elseif kind == "Input" then
						local row = makeRowBase(44, order)
						local tLbl = make("TextLabel", {
							Size = UDim2.new(1, -16, 0, 15),
							Position = UDim2.fromOffset(8, 2),
							BackgroundTransparency = 1,
							Text = eTitle,
							TextSize = 11,
							TextXAlignment = Enum.TextXAlignment.Left,
							TextTruncate = Enum.TextTruncate.AtEnd,
						}, row)
						lib:_regTheme(tLbl, "TextColor3", "SubText")
						lib:_regFont(tLbl)

						local tb = make("TextBox", {
							Size = UDim2.new(1, -16, 0, 22),
							Position = UDim2.fromOffset(8, 18),
							BorderSizePixel = 0,
							Text = (proxy and proxy.Value ~= nil) and tostring(proxy.Value) or tostring(ecfg.Default or ""),
							PlaceholderText = tostring(ecfg.Placeholder or ""),
							ClearTextOnFocus = ecfg.ClearOnFocus == true,
							TextSize = 12,
							TextXAlignment = Enum.TextXAlignment.Left,
						}, row)
						padding(tb, 6, 6, 0, 0)
						corner(tb, 3)
						lib:_regTheme(tb, "BackgroundColor3", "Input")
						lib:_regTheme(tb, "TextColor3", "Text")
						lib:_regTheme(tb, "PlaceholderColor3", "SubText")
						lib:_regTheme(stroke(tb, lib.Palette.Border, 1, 0.25), "Color", "Border")
						lib:_regFont(tb)

						if type(ecfg.OnChanged) == "function" then
							tb:GetPropertyChangedSignal("Text"):Connect(function()
								pcall(ecfg.OnChanged, tb.Text)
							end)
						end
						tb.FocusLost:Connect(function(enterPressed)
							local txt = tb.Text
							if ecfg.Numeric then
								local num = tonumber(txt)
								if num then txt = tostring(num) else txt = "" end
								tb.Text = txt
							end
							if proxy then proxy.Value = txt end
							if type(ecfg.Callback) == "function" then
								pcall(ecfg.Callback, txt, enterPressed)
							end
							if ecfg.ClearOnSubmit then
								tb.Text = ""
							end
						end)

						return {
							Frame = row,
							SetValue = function(_, v)
								tb.Text = tostring(v or "")
								if proxy then proxy.Value = tb.Text end
							end,
							Destroy = function() row:Destroy() end,
						}

					elseif kind == "Collapsible" then
						local isOpen = ecfg.DefaultOpen == true
						local box = make("Frame", {
							Size = UDim2.new(1, 0, 0, 0),
							AutomaticSize = Enum.AutomaticSize.Y,
							BorderSizePixel = 0,
							LayoutOrder = order,
						}, content)
						corner(box, 4)
						lib:_regTheme(box, "BackgroundColor3", "Element")
						lib:_regTheme(stroke(box, lib.Palette.Border, 1, 0.35), "Color", "Border")

						local hdrBtn = make("TextButton", {
							Size = UDim2.new(1, 0, 0, 26),
							BackgroundTransparency = 1,
							Text = "",
							AutoButtonColor = false,
						}, box)

						local hLbl = make("TextLabel", {
							Size = UDim2.new(1, -28, 1, 0),
							Position = UDim2.fromOffset(8, 0),
							BackgroundTransparency = 1,
							Text = eTitle,
							TextSize = 12,
							TextXAlignment = Enum.TextXAlignment.Left,
							TextTruncate = Enum.TextTruncate.AtEnd,
						}, hdrBtn)
						lib:_regTheme(hLbl, "TextColor3", "Text")
						lib:_regFont(hLbl)

						local iconLbl = make("TextLabel", {
							Size = UDim2.fromOffset(18, 26),
							Position = UDim2.new(1, -22, 0, 0),
							BackgroundTransparency = 1,
							Text = lib:_iconText(isOpen and "minus" or "plus"),
							TextSize = 13,
						}, hdrBtn)
						lib:_regTheme(iconLbl, "TextColor3", "SubText")
						lib:_regFont(iconLbl)

						local bodyFrame = make("Frame", {
							Size = UDim2.new(1, 0, 0, 0),
							Position = UDim2.fromOffset(0, 26),
							AutomaticSize = Enum.AutomaticSize.Y,
							BackgroundTransparency = 1,
							Visible = isOpen,
						}, box)
						padding(bodyFrame, 8, 8, 0, 6)

						local bodyText = (proxy and proxy.Content) or tostring(ecfg.Content or "")
						if type(ecfg.Items) == "table" and bodyText == "" then
							bodyText = table.concat(ecfg.Items, "\n")
						end
						local cLbl = make("TextLabel", {
							Size = UDim2.new(1, 0, 0, 0),
							AutomaticSize = Enum.AutomaticSize.Y,
							BackgroundTransparency = 1,
							Text = bodyText,
							TextSize = 11,
							TextWrapped = true,
							TextXAlignment = Enum.TextXAlignment.Left,
							TextYAlignment = Enum.TextYAlignment.Top,
						}, bodyFrame)
						lib:_regTheme(cLbl, "TextColor3", "SubText")
						lib:_regFont(cLbl)

						hdrBtn.MouseButton1Click:Connect(function()
							isOpen = not isOpen
							bodyFrame.Visible = isOpen
							iconLbl.Text = lib:_iconText(isOpen and "minus" or "plus")
						end)

						return {
							Frame = box,
							SetContent = function(_, s)
								cLbl.Text = type(s) == "table" and table.concat(s, "\n") or tostring(s or "")
							end,
							SetOpen = function(_, flag)
								isOpen = flag == true
								bodyFrame.Visible = isOpen
								iconLbl.Text = lib:_iconText(isOpen and "minus" or "plus")
							end,
							Destroy = function() box:Destroy() end,
						}

					elseif kind == "List" then
						local items = ecfg.Items or {}
						local sel = ecfg.Default
						local maxH = tonumber(ecfg.MaxHeight) or 120
						local box = make("Frame", {
							Size = UDim2.new(1, 0, 0, 0),
							AutomaticSize = Enum.AutomaticSize.Y,
							BorderSizePixel = 0,
							LayoutOrder = order,
						}, content)
						corner(box, 4)
						lib:_regTheme(box, "BackgroundColor3", "Element")
						lib:_regTheme(stroke(box, lib.Palette.Border, 1, 0.35), "Color", "Border")

						local tLbl = make("TextLabel", {
							Size = UDim2.new(1, -16, 0, 18),
							Position = UDim2.fromOffset(8, 3),
							BackgroundTransparency = 1,
							Text = eTitle,
							TextSize = 11,
							TextXAlignment = Enum.TextXAlignment.Left,
						}, box)
						lib:_regTheme(tLbl, "TextColor3", "SubText")
						lib:_regFont(tLbl)

						local sc = make("ScrollingFrame", {
							Size = UDim2.new(1, -12, 0, math.min(maxH, math.max(28, #items * 24))),
							Position = UDim2.fromOffset(6, 22),
							BackgroundTransparency = 1,
							BorderSizePixel = 0,
							ScrollBarThickness = 2,
							AutomaticCanvasSize = Enum.AutomaticSize.Y,
							CanvasSize = UDim2.new(0, 0, 0, 0),
							ScrollingDirection = Enum.ScrollingDirection.Y,
						}, box)
						lib:_regTheme(sc, "ScrollBarImageColor3", "Accent")
						make("UIListLayout", { SortOrder = Enum.SortOrder.LayoutOrder, Padding = UDim.new(0, 2) }, sc)
						padding(box, 0, 0, 0, 6)

						local function rebuild(newItems)
							if newItems then items = newItems end
							for _, ch in ipairs(sc:GetChildren()) do
								if ch:IsA("GuiObject") then ch:Destroy() end
							end
							sc.Size = UDim2.new(1, -12, 0, math.min(maxH, math.max(24, #items * 24)))
							for i, it in ipairs(items) do
								local isSel = (it == sel)
								local b = make("TextButton", {
									Size = UDim2.new(1, -4, 0, 22),
									BorderSizePixel = 0,
									Text = "  " .. tostring(it),
									TextSize = 11,
									TextXAlignment = Enum.TextXAlignment.Left,
									TextTruncate = Enum.TextTruncate.AtEnd,
									AutoButtonColor = false,
									LayoutOrder = i,
								}, sc)
								corner(b, 3)
								lib:_regTheme(b, "BackgroundColor3", isSel and "Accent" or "Input")
								lib:_regTheme(b, "TextColor3", isSel and "AccentText" or "Text")
								lib:_regFont(b)
								b.MouseButton1Click:Connect(function()
									sel = it
									if proxy then proxy.Value = sel end
									rebuild()
									if type(ecfg.Callback) == "function" then
										pcall(ecfg.Callback, it, i)
									end
								end)
							end
						end
						rebuild()

						return {
							Frame = box,
							SetItems = function(_, newItems) rebuild(newItems) end,
							Destroy = function() box:Destroy() end,
						}

					elseif kind == "Image" then
						local imgH = tonumber(ecfg.Height) or 96
						local box = make("Frame", {
							Size = UDim2.new(1, 0, 0, ecfg.Title and (imgH + 22) or imgH),
							BorderSizePixel = 0,
							LayoutOrder = order,
						}, content)
						corner(box, 4)
						lib:_regTheme(box, "BackgroundColor3", "Element")
						lib:_regTheme(stroke(box, lib.Palette.Border, 1, 0.35), "Color", "Border")

						local topOff = 0
						if ecfg.Title then
							local tLbl = make("TextLabel", {
								Size = UDim2.new(1, -16, 0, 18),
								Position = UDim2.fromOffset(8, 2),
								BackgroundTransparency = 1,
								Text = tostring(ecfg.Title),
								TextSize = 11,
								TextXAlignment = Enum.TextXAlignment.Left,
							}, box)
							lib:_regTheme(tLbl, "TextColor3", "SubText")
							lib:_regFont(tLbl)
							topOff = 20
						end

						local img = make("ImageLabel", {
							Size = UDim2.new(1, -12, 0, imgH - 8),
							Position = UDim2.fromOffset(6, topOff + 4),
							BackgroundTransparency = 1,
							ScaleType = ecfg.ScaleType or Enum.ScaleType.Fit,
							Image = tostring(ecfg.Image or ""),
						}, box)
						corner(img, 3)

						return {
							Frame = box,
							SetImage = function(_, asset) img.Image = tostring(asset or "") end,
							Destroy = function() box:Destroy() end,
						}

					elseif kind == "Status" then
						local stateName = tostring(ecfg.State or "info")
						local dotToken = stateName == "ok" and "Ok" or (stateName == "err" and "Err" or (stateName == "warn" and "Warn" or "Info"))
						local row = makeRowBase(26, order)

						local dot = make("Frame", {
							Size = UDim2.fromOffset(8, 8),
							Position = UDim2.new(0, 8, 0.5, 0),
							AnchorPoint = Vector2.new(0, 0.5),
							BorderSizePixel = 0,
						}, row)
						corner(dot, 4)
						lib:_regTheme(dot, "BackgroundColor3", dotToken)

						local tLbl = make("TextLabel", {
							Size = UDim2.new(0.45, -20, 1, 0),
							Position = UDim2.fromOffset(22, 0),
							BackgroundTransparency = 1,
							Text = eTitle,
							TextSize = 11,
							TextXAlignment = Enum.TextXAlignment.Left,
							TextTruncate = Enum.TextTruncate.AtEnd,
						}, row)
						lib:_regTheme(tLbl, "TextColor3", "SubText")
						lib:_regFont(tLbl)

						local sLbl = make("TextLabel", {
							Size = UDim2.new(0.55, -8, 1, 0),
							Position = UDim2.new(1, -8, 0, 0),
							AnchorPoint = Vector2.new(1, 0),
							BackgroundTransparency = 1,
							Text = tostring(ecfg.Text or ""),
							TextSize = 11,
							TextXAlignment = Enum.TextXAlignment.Right,
							TextTruncate = Enum.TextTruncate.AtEnd,
						}, row)
						lib:_regTheme(sLbl, "TextColor3", "Text")
						lib:_regFont(sLbl)

						return {
							Frame = row,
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
						local row = make("Frame", {
							Size = UDim2.new(1, 0, 0, 0),
							AutomaticSize = Enum.AutomaticSize.Y,
							BorderSizePixel = 0,
							LayoutOrder = order,
						}, content)
						corner(row, 4)
						lib:_regTheme(row, "BackgroundColor3", "Element")
						lib:_regTheme(stroke(row, lib.Palette.Border, 1, 0.45), "Color", "Border")
						padding(row, 8, 8, 6, 6)
						make("UIListLayout", { SortOrder = Enum.SortOrder.LayoutOrder, Padding = UDim.new(0, 2) }, row)

						local tLbl = make("TextLabel", {
							Size = UDim2.new(1, 0, 0, 14),
							BackgroundTransparency = 1,
							Text = eTitle,
							TextSize = 12,
							TextXAlignment = Enum.TextXAlignment.Left,
							TextTruncate = Enum.TextTruncate.AtEnd,
							LayoutOrder = 1,
						}, row)
						lib:_regTheme(tLbl, "TextColor3", "Text")
						lib:_regFont(tLbl)

						local cLbl = make("TextLabel", {
							Size = UDim2.new(1, 0, 0, 0),
							AutomaticSize = Enum.AutomaticSize.Y,
							BackgroundTransparency = 1,
							Text = tostring(ecfg.Content or ""),
							TextSize = 11,
							TextWrapped = true,
							TextXAlignment = Enum.TextXAlignment.Left,
							LayoutOrder = 2,
						}, row)
						lib:_regTheme(cLbl, "TextColor3", "SubText")
						lib:_regFont(cLbl)

						return {
							Frame = row,
							SetTitle = function(_, s) tLbl.Text = tostring(s or "") end,
							SetContent = function(_, s) cLbl.Text = tostring(s or "") end,
							Destroy = function() row:Destroy() end,
						}
					end
					return nil
				end

				-- Public lazy-aware section API
				local function addControl(kind, ecfg, isFeature)
					ecfg = ecfg or {}
					local order = nextOrder()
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
							if self._raw and self._raw.SetValue then
								self._raw:SetValue(self.Value, silent)
							elseif not silent and type(ecfg.Callback) == "function" then
								pcall(ecfg.Callback, self.Value)
							end
						end
						function proxy:GetValue() return self.Value == true end
					elseif kind == "Slider" or kind == "HueSlider" then
						proxy.Value = tonumber(ecfg.Default) or (ecfg.Min or 0)
						function proxy:SetValue(v, silent)
							self.Value = tonumber(v) or self.Value
							if self._raw and self._raw.SetValue then
								self._raw:SetValue(self.Value, silent)
							elseif not silent and type(ecfg.Callback) == "function" then
								pcall(ecfg.Callback, self.Value)
							end
						end
						function proxy:GetValue() return self.Value end
					elseif kind == "ColorPicker" then
						proxy.Value = typeof(ecfg.Default) == "Color3" and ecfg.Default or lib.Palette.Accent
						function proxy:SetValue(c, silent)
							if typeof(c) ~= "Color3" then return end
							self.Value = c
							if self._raw and self._raw.SetValue then
								self._raw:SetValue(c, silent)
							elseif not silent and type(ecfg.Callback) == "function" then
								pcall(ecfg.Callback, c)
							end
						end
						function proxy:GetValue() return self.Value end
					elseif kind == "Dropdown" then
						function proxy:SetValue(v, silent)
							self.Value = v
							if self._raw and self._raw.SetValue then
								self._raw:SetValue(v, silent)
							elseif not silent and type(ecfg.Callback) == "function" then
								pcall(ecfg.Callback, v)
							end
						end
						function proxy:SetOptions(o)
							ecfg.Options = o
							if self._raw and self._raw.SetOptions then self._raw:SetOptions(o) end
						end
						function proxy:GetValue() return self.Value end
					elseif kind == "Input" then
						proxy.Value = tostring(ecfg.Default or "")
						function proxy:SetValue(v)
							self.Value = tostring(v or "")
							if self._raw and self._raw.SetValue then self._raw:SetValue(self.Value) end
						end
						function proxy:GetValue() return self.Value end
					elseif kind == "Collapsible" then
						function proxy:SetContent(s)
							self.Content = s
							if self._raw and self._raw.SetContent then self._raw:SetContent(s) end
						end
						function proxy:SetOpen(f)
							if self._raw and self._raw.SetOpen then self._raw:SetOpen(f) end
						end
					elseif kind == "List" then
						function proxy:SetItems(items)
							ecfg.Items = items
							if self._raw and self._raw.SetItems then self._raw:SetItems(items) end
						end
						function proxy:GetValue() return self.Value end
					elseif kind == "Image" then
						function proxy:SetImage(asset)
							ecfg.Image = asset
							if self._raw and self._raw.SetImage then self._raw:SetImage(asset) end
						end
					elseif kind == "Status" then
						function proxy:SetStatus(text, st)
							ecfg.Text = text
							ecfg.State = st
							if self._raw and self._raw.SetStatus then self._raw:SetStatus(text, st) end
						end
					elseif kind == "Paragraph" then
						function proxy:SetTitle(s)
							ecfg.Title = s
							if self._raw and self._raw.SetTitle then self._raw:SetTitle(s) end
						end
						function proxy:SetContent(s)
							ecfg.Content = s
							if self._raw and self._raw.SetContent then self._raw:SetContent(s) end
						end
					end

					function proxy:SetTitle(s)
						ecfg.Title = s
						if self._raw and self._raw.SetTitle then self._raw:SetTitle(s) end
					end
					function proxy:SetDesc(s)
						ecfg.Description = s
						if self._raw and self._raw.SetDesc then self._raw:SetDesc(s) end
					end

					if id then
						registerMeta(id, {
							id = id,
							kind = kind,
							title = tostring(ecfg.Title or ecfg.Name or kind),
							cfg = ecfg,
							getValue = function() return proxy.Value end,
							setValue = function(v) proxy:SetValue(v, false) end,
							toggle = kind == "Toggle" and function() proxy:SetValue(not proxy.Value, false) end or nil,
							trigger = kind == "Button" and function()
								if type(ecfg.Callback) == "function" then pcall(ecfg.Callback) end
							end or nil,
						})
					end

					enqueueOrRun(function()
						proxy._raw = sec:_createElementDirect(kind, ecfg, proxy, order, id)
						if isFeature and not ecfg._noCounter and not alreadyMat then
							lib:_markFeatureLoaded()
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
					tab:_relayoutSections(win._currentCols)
				end

				return sec
			end

			if tIdx == 1 then
				win:SelectTab(tab)
			end

			return tab
		end

		return win
	end

	function lib:Destroy()
		if self.Destroyed then return end
		self.Destroyed = true
		self:CloseModal()
		if self._gestureConn then
			self._gestureConn:Disconnect()
			self._gestureConn = nil
		end
		table.clear(self._activeGestures)
		for _, c in ipairs(self._conns) do
			pcall(function() c:Disconnect() end)
		end
		table.clear(self._conns)
		table.clear(self._themeRegs)
		table.clear(self._themeCbs)
		table.clear(self._fontRegs)
		if hkGui then pcall(function() hkGui:Destroy() end) end
		if screenGui then pcall(function() screenGui:Destroy() end) end
	end

	return lib
end

return MusagetUI
