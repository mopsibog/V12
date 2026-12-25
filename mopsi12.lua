--!nocheck
-- Тестовое меню MOPSI-Hub v12 на базе Musaget Ui (4 раздела с пустышками)

local UI_URL = "https://raw.githubusercontent.com/mopsibog/V12/refs/heads/main/MusagetUI.luau"

local function fetchUrl(url)
	local sep = url:find("?", 1, true) and "&" or "?"
	local fullUrl = url .. sep .. "t=" .. tostring(os.time())

	local ok, body = pcall(function()
		return game:HttpGet(fullUrl)
	end)
	if ok and type(body) == "string" and #body > 100 then
		return body
	end

	local req = request or http_request or (syn and syn.request)
	if req then
		local rOk, res = pcall(req, { Url = fullUrl, Method = "GET" })
		if rOk and type(res) == "table" and type(res.Body) == "string" and #res.Body > 100 then
			return res.Body
		end
	end

	return nil
end

local uiSource = fetchUrl(UI_URL)
if not uiSource then
	warn("[mopsi12] Не удалось загрузить MusagetUI.luau по ссылке: " .. UI_URL)
	return
end

local chunk, compileErr = loadstring(uiSource)
if not chunk then
	warn("[mopsi12] Ошибка компиляции MusagetUI.luau: " .. tostring(compileErr))
	return
end

local okInit, MusagetUI = pcall(chunk)
if not okInit or type(MusagetUI) ~= "table" or type(MusagetUI.new) ~= "function" then
	warn("[mopsi12] Ошибка инициализации MusagetUI: " .. tostring(MusagetUI))
	return
end

-- ============================================================================
-- Инициализация библиотеки и окна
-- ============================================================================

local ui = MusagetUI.new({
	GuiName = "MOPSI12_MusagetTest",
	Theme = "Darker",
	Font = "RobotoMono",
	Transparency = 0,
	NotifyScale = 1,
})

local win = ui:CreateWindow({
	Title = "MOPSI-Hub",
	Version = "v12 test",
	Author = "by @FAUSTssg",
	MinimizeKey = Enum.KeyCode.RightAlt,
	ShowCounter = true,
	ColumnThreshold = 620,
	AlwaysShowToggleButton = true,
	OnClose = function()
		ui:Destroy()
	end,
})

local function notifyStub(title, text, kind)
	ui:Notify({
		Title = title,
		Content = text,
		Type = kind or "info",
		Duration = 2.5,
	})
end

-- ============================================================================
-- Раздел 1: Главная (Избранное + Статус + Changelog/действия)
-- ============================================================================

local HomeTab = win:AddTab({ Title = "Главная", Icon = "home", IsFavorites = true })

local FavSec = HomeTab:AddSection("Избранное")
FavSec:AddParagraph({
	Title = "Подсказка",
	Content = "Нажмите на иконку звезды у любой функции, чтобы добавить её сюда и создать плавающую кнопку на экране (перетаскивание, растягивание за угол, подсветка акцентом). ПКМ — клавиша-хоткей.",
})

local InfoSec = HomeTab:AddSection("Статус")
InfoSec:AddImage({
	Title = "Баннер (тест слота)",
	Image = "",
	Height = 64,
})
local loadedStatus = InfoSec:AddStatus({ Title = "Функции", Text = "0/0", State = "ok" })
local themeStatus = InfoSec:AddStatus({ Title = "Тема", Text = ui.ThemeName, State = "info" })
InfoSec:AddStatus({ Title = "Режим", Text = "Тестовый стенд", State = "warn" })
InfoSec:AddButton({
	Title = "Обновить счётчик",
	Favorite = false,
	Callback = function()
		local loaded, total = ui:GetFeatureCount()
		loadedStatus:SetStatus(tostring(loaded) .. "/" .. tostring(total), "ok")
		notifyStub("Счётчик", "Загружено: " .. tostring(loaded) .. " из " .. tostring(total), "ok")
	end,
})

local LogSec = HomeTab:AddSection("Changelog и действия")
LogSec:AddCollapsible({
	Title = "Changelog v12",
	DefaultOpen = true,
	Items = {
		"- Новый интерфейс Musaget Ui без анимаций",
		"- 3 цвета (Primary / Secondary / Accent) + прозрачность",
		"- Горизонтальные разделы и сетка 1 / 2 / 3 колонки",
		"- Ленивая загрузка вкладок и счётчик функций",
		"- Диалоговое окно колор-пикера (HSV)",
	},
})
LogSec:AddCollapsible({
	Title = "Управление (свёрнуто)",
	DefaultOpen = false,
	Content = "Перетаскивание — за шапку. Размер — за правый нижний угол. Скрыть/показать окно — RightAlt или кнопка M.",
})
LogSec:AddButton({
	Title = "Тест уведомления (OK)",
	Callback = function() notifyStub("Успех", "Тестовое уведомление OK", "ok") end,
})
LogSec:AddButton({
	Title = "Тест уведомления (WARN)",
	Callback = function() notifyStub("Внимание", "Тестовое предупреждение", "warn") end,
})
LogSec:AddButton({
	Title = "Тест уведомления (ERR)",
	Callback = function() notifyStub("Ошибка", "Тестовое сообщение об ошибке", "err") end,
})
LogSec:AddToggle({
	Title = "Тестовый тогл (Главная)",
	Default = false,
	Callback = function(v)
		notifyStub("Тогл", v and "Включено" or "Выключено", "info")
	end,
})

-- ============================================================================
-- Раздел 2: Движение (3 отдела-пустышки)
-- ============================================================================

local MoveTab = win:AddTab({ Title = "Движение", Icon = "zap" })

local SpeedSec = MoveTab:AddSection("Скорость и прыжки")
SpeedSec:AddToggle({ Title = "SpeedHack (тест)", Description = "Заглушка скорости", Default = false })
SpeedSec:AddSlider({ Title = "WalkSpeed", Min = 16, Max = 120, Step = 1, Default = 16, Suffix = "" })
SpeedSec:AddSlider({ Title = "JumpPower", Min = 50, Max = 200, Step = 5, Default = 50, Suffix = "" })
SpeedSec:AddToggle({ Title = "InfJump (тест)", Default = false })
SpeedSec:AddToggle({ Title = "BunnyHop (тест)", Default = false })

local FlySec = MoveTab:AddSection("Полёт и коллизия")
FlySec:AddToggle({ Title = "Fly (тест)", Description = "Заглушка полёта", Default = false })
FlySec:AddSlider({ Title = "FlySpeed", Min = 10, Max = 200, Step = 5, Default = 50 })
FlySec:AddToggle({ Title = "Noclip (тест)", Default = false })
FlySec:AddToggle({ Title = "AntiVoid (тест)", Default = false })
FlySec:AddToggle({ Title = "WalkOnWater (тест)", Default = false })

local TpSec = MoveTab:AddSection("Телепорт и списки")
TpSec:AddDropdown({
	Title = "Точка ТП (поиск)",
	Options = {
		"Spawn", "Base", "Shop", "Arena", "Tower", "Bridge",
		"Dock", "Cave", "Hill", "Secret Room", "Rooftop", "Lobby",
	},
	Default = "Spawn",
	Searchable = true,
	Callback = function(v)
		notifyStub("Точка ТП", "Выбрано: " .. tostring(v), "info")
	end,
})
TpSec:AddList({
	Title = "Игроки (пустышка)",
	Items = { "Player_Alpha", "Player_Beta", "Player_Gamma", "Player_Delta", "Player_Omega" },
	Default = "Player_Alpha",
	MaxHeight = 100,
	Callback = function(v)
		notifyStub("Игрок", "Выбран: " .. tostring(v), "info")
	end,
})
TpSec:AddInput({ Title = "Координаты", Placeholder = "0, 50, 0", Default = "" })
TpSec:AddButton({
	Title = "Телепортироваться (тест)",
	Callback = function() notifyStub("Телепорт", "Пустышка выполнена", "ok") end,
})
TpSec:AddButton({
	Title = "Сбросить движение",
	Callback = function() notifyStub("Сброс", "Параметры сброшены (тест)", "warn") end,
})

-- ============================================================================
-- Раздел 3: Визуал (3 отдела-пустышки)
-- ============================================================================

local VisTab = win:AddTab({ Title = "Визуал", Icon = "eye" })

local EspSec = VisTab:AddSection("ESP и подсветка")
EspSec:AddToggle({ Title = "ESP (тест)", Description = "Заглушка обводки игроков", Default = false })
EspSec:AddColorPicker({
	Title = "Цвет ESP",
	Default = Color3.fromRGB(255, 85, 85),
	Callback = function() notifyStub("ESP", "Цвет обновлён (тест)", "info") end,
})
EspSec:AddHueSlider({ Title = "Оттенок ESP (HUE)", Default = 0 })
EspSec:AddToggle({ Title = "Имена", Default = true })
EspSec:AddToggle({ Title = "Здоровье", Default = true })
EspSec:AddToggle({ Title = "Дистанция", Default = true })

local WorldSec = VisTab:AddSection("Камера и мир")
WorldSec:AddToggle({ Title = "FullBright (тест)", Default = false })
WorldSec:AddSlider({ Title = "FOV", Min = 50, Max = 120, Step = 1, Default = 70, Suffix = "°" })
WorldSec:AddSlider({ Title = "Макс. зум", Min = 10, Max = 200, Step = 5, Default = 50 })
WorldSec:AddToggle({ Title = "X-Ray (тест)", Default = false })
WorldSec:AddToggle({ Title = "FreeCam (тест)", Default = false })

local CrossSec = VisTab:AddSection("Прицел и экран")
CrossSec:AddToggle({ Title = "Crosshair (тест)", Default = false })
CrossSec:AddColorPicker({
	Title = "Цвет прицела",
	Default = Color3.fromRGB(96, 205, 255),
})
CrossSec:AddSlider({ Title = "Размер прицела", Min = 4, Max = 32, Step = 1, Default = 10, Suffix = "px" })
CrossSec:AddDropdown({
	Title = "Стиль прицела",
	Options = { "Крест", "Точка", "Круг" },
	Default = "Крест",
})
CrossSec:AddButton({
	Title = "Сбросить визуал (тест)",
	Callback = function() notifyStub("Визуал", "Настройки сброшены (тест)", "ok") end,
})

-- ============================================================================
-- Раздел 4: Настройки (рабочие цвета, темы, шрифт, прозрачность)
-- ============================================================================

local SetTab = win:AddTab({ Title = "Настройки", Icon = "settings" })

local ColorSec = SetTab:AddSection("Цвета и темы")
local primaryPicker, secondaryPicker, accentPicker

local function syncPickersFromUI()
	local cols = ui:GetColors()
	if primaryPicker then primaryPicker:SetValue(cols.Primary, true) end
	if secondaryPicker then secondaryPicker:SetValue(cols.Secondary, true) end
	if accentPicker then accentPicker:SetValue(cols.Accent, true) end
	themeStatus:SetStatus(ui.ThemeName, "info")
end

ColorSec:AddDropdown({
	Title = "Готовая тема",
	Options = MusagetUI.ThemeNames,
	Default = ui.ThemeName,
	Favorite = false,
	Callback = function(themeName)
		if ui:SetTheme(themeName) then
			syncPickersFromUI()
		end
	end,
})

primaryPicker = ColorSec:AddColorPicker({
	Title = "Основной цвет (Primary)",
	Default = ui.Palette.Primary,
	LiveUpdate = true,
	Favorite = false,
	Callback = function(col)
		ui:SetColor("Primary", col)
		themeStatus:SetStatus(ui.ThemeName, "info")
	end,
})

secondaryPicker = ColorSec:AddColorPicker({
	Title = "Доп. цвет (Secondary)",
	Default = ui.Palette.Secondary,
	LiveUpdate = true,
	Favorite = false,
	Callback = function(col)
		ui:SetColor("Secondary", col)
		themeStatus:SetStatus(ui.ThemeName, "info")
	end,
})

accentPicker = ColorSec:AddColorPicker({
	Title = "Акцент (Accent)",
	Default = ui.Palette.Accent,
	LiveUpdate = true,
	Favorite = false,
	Callback = function(col)
		ui:SetColor("Accent", col)
		themeStatus:SetStatus(ui.ThemeName, "info")
	end,
})

local LookSec = SetTab:AddSection("Внешний вид")
LookSec:AddDropdown({
	Title = "Шрифт меню",
	Options = MusagetUI.FontNames,
	Default = ui.FontName,
	Searchable = true,
	Favorite = false,
	Callback = function(fname)
		ui:SetFont(fname)
	end,
})

LookSec:AddSlider({
	Title = "Прозрачность меню",
	Min = 0,
	Max = 80,
	Step = 5,
	Default = 0,
	Suffix = "%",
	Favorite = false,
	Callback = function(pct)
		ui:SetTransparency(pct / 100)
	end,
})

LookSec:AddSlider({
	Title = "Масштаб уведомлений",
	Min = 60,
	Max = 160,
	Step = 10,
	Default = 100,
	Suffix = "%",
	Favorite = false,
	Callback = function(pct)
		ui:SetNotifyScale(pct / 100)
	end,
})

LookSec:AddToggle({
	Title = "Скрыть плавающие хоткеи",
	Default = false,
	Favorite = false,
	Callback = function(v)
		ui:SetHideHotkeys(v)
	end,
})

LookSec:AddButton({
	Title = "Сбросить тему на Darker",
	Favorite = false,
	Callback = function()
		ui:SetTheme("Darker")
		ui:SetTransparency(0)
		syncPickersFromUI()
		notifyStub("Тема", "Сброшено на Darker", "ok")
	end,
})

local SysSec = SetTab:AddSection("Система и тест")
SysSec:AddStatus({ Title = "Musaget Ui", Text = "v" .. tostring(MusagetUI.Version), State = "ok" })
SysSec:AddInput({ Title = "Тестовое поле ввода", Placeholder = "Введите текст...", Default = "" })
SysSec:AddButton({
	Title = "Открыть ColorPicker (диалог)",
	Favorite = false,
	Callback = function()
		ui:OpenColorPicker({
			Title = "Тест диалога цвета",
			Color = ui.Palette.Accent,
			OnApply = function(c)
				notifyStub("ColorPicker", string.format("RGB(%d, %d, %d)",
					math.floor(c.R * 255 + 0.5),
					math.floor(c.G * 255 + 0.5),
					math.floor(c.B * 255 + 0.5)
				), "ok")
			end,
		})
	end,
})
SysSec:AddButton({
	Title = "Выгрузить меню",
	Favorite = false,
	Callback = function()
		ui:Destroy()
	end,
})

-- Обновить начальный статус счётчика функций
task.defer(function()
	local loaded, total = ui:GetFeatureCount()
	loadedStatus:SetStatus(tostring(loaded) .. "/" .. tostring(total), "ok")
	notifyStub("MOPSI-Hub v12", "Тестовое меню загружено (" .. tostring(loaded) .. "/" .. tostring(total) .. ")", "ok")
end)
