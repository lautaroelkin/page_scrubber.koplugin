--[[
    page_scrubber.koplugin/scrubber_toc.lua
    Módulo interactivo de Tabla de Contenidos (ToC) con persiana expandible
]]--

local Blitbuffer      = require("ffi/blitbuffer")
local Device          = require("device")
local DocCache        = require("document/doccache")
local Event           = require("ui/event")
local Font            = require("ps_font")   -- como el de KOReader, pero respeta Text size > Automatic
local Geom            = require("ui/geometry")
local GestureRange    = require("ui/gesturerange")
local InputContainer  = require("ui/widget/container/inputcontainer")
local ProgressSlider  = require("progress_slider")
local Breadcrumbs     = require("breadcrumbs")
local TextWidget      = require("ui/widget/textwidget")
local UIManager       = require("ui/uimanager")
local logger          = require("logger")
local WidgetContainer = require("ui/widget/container/widgetcontainer")
local Widget          = require("ui/widget/widget")
local ok_hatch, Hatching = pcall(require, "hatching")
local ok_icon_mgr, IconManager = pcall(require, "icon_manager")   -- reemplazos de íconos del usuario
if not ok_icon_mgr then IconManager = nil end

local _ = require("ps_i18n").gettext   -- cargador único de traducciones (ver ps_i18n.lua)
local Screen = Device.screen

-- Fondo de la fila del capítulo de origen (donde se abrió el índice) cuando no es la seleccionada: una superficie
-- gris clarito, sin borde y con la misma esquina que la cápsula negra de la seleccionada. Si se quiere más marcado,
-- cambiar a COLOR_GRAY_D (o COLOR_LIGHT_GRAY, todavía más).
local ORIGIN_ROW_BG = Blitbuffer.COLOR_GRAY_E or Blitbuffer.COLOR_LIGHT_GRAY

local function flatten_keys(...)
    local keys = {}
    for i = 1, select("#", ...) do
        local item = select(i, ...)
        if type(item) == "table" then
            for _, k in ipairs(item) do table.insert(keys, { k }) end
        elseif type(item) == "string" then table.insert(keys, { item }) end
    end
    return keys
end

local function paintCornerRect(bb, x, y, w, h, r, color, round_tl, round_tr, round_bl, round_br)
    if w <= 0 or h <= 0 then return end
    r = math.min(r, math.floor(w / 2), math.floor(h / 2))
    if r <= 0 then bb:paintRect(x, y, w, h, color); return end
    bb:paintRect(x + r, y, w - 2*r, h, color)
    bb:paintRect(x, y + r, r, math.max(1, h - 2*r), color)
    bb:paintRect(x + w - r, y + r, r, math.max(1, h - 2*r), color)
    if not round_tl then bb:paintRect(x, y, r, r, color) end
    if not round_tr then bb:paintRect(x + w - r, y, r, r, color) end
    if not round_bl then bb:paintRect(x, y + h - r, r, r, color) end
    if not round_br then bb:paintRect(x + w - r, y + h - r, r, r, color) end
    for j = 0, r - 1 do
        local arc = math.ceil(math.sqrt(r*r - (r-j-0.5)*(r-j-0.5)))
        if arc > 0 then
            if round_tl then bb:paintRect(x + r - arc, y + j, arc, 1, color) end
            if round_tr then bb:paintRect(x + w - r,   y + j, arc, 1, color) end
            if round_bl then bb:paintRect(x + r - arc, y + h - 1 - j, arc, 1, color) end
            if round_br then bb:paintRect(x + w - r,   y + h - 1 - j, arc, 1, color) end
        end
    end
end

local function paintRoundRect(bb, x, y, w, h, r, color)
    paintCornerRect(bb, x, y, w, h, r, color, true, true, true, true)
end

local function paintBottomRoundedTab(bb, x, y, w, h, r, color)
    if w <= 0 or h <= 0 then return end
    r = math.min(r, h, math.floor(w / 2)) 
    if r <= 0 then bb:paintRect(x, y, w, h, color); return end
    
    bb:paintRect(x + r, y, w - 2*r, h, color)
    local flat_h = h - r
    if flat_h > 0 then
        bb:paintRect(x, y, r, flat_h, color)
        bb:paintRect(x + w - r, y, r, flat_h, color)
    end
    for j = 0, r - 1 do
        local arc = math.ceil(math.sqrt(r*r - (r-j-0.5)*(r-j-0.5)))
        if arc > 0 then
            bb:paintRect(x + r - arc, y + h - 1 - j, arc, 1, color)
            bb:paintRect(x + w - r,   y + h - 1 - j, arc, 1, color)
        end
    end
end

local function processTile(tile, req_w, req_h)
    if not tile or not tile.bb then return nil end
    local w, h = tile.bb:getWidth(), tile.bb:getHeight()
    if w <= 0 or h <= 0 then return nil end
    if w > req_w + 4 or h > req_h + 4 then
        local ok, scaled = pcall(function() return tile.bb:scale(req_w, req_h) end)
        if ok and scaled then return { bb = scaled, is_scaled = true } end
    end
    return { bb = tile.bb, is_scaled = false }
end

local function normalize_title(s)
    if not s or s == "" then return "" end
    s = s:gsub("\xE2\x80[\x8B\x8C\x8D]", "")
    s = s:gsub("\xEF\xBB\xBF", "")
    s = s:gsub("\xC2\xA0", " ")
    s = s:gsub("\xE2\x80\xAF", " ")
    s = s:gsub("%s+", " ")
    s = s:match("^%s*(.-)%s*$") or s
    return s
end

local function is_placeholder_title(title)
    local stripped = title:gsub("%s+", ""):gsub("%-", "")
        :gsub("\xE2\x80\x93", ""):gsub("\xE2\x80\x94", "")
    return stripped == ""
end

local function get_entry_title(ui, entry, page)
    local title = normalize_title(entry.title or entry.text or "")
    local toc = ui and ui.toc
    if is_placeholder_title(title) and toc
            and type(toc.getTocTitleByPage) == "function" then
        local resolved = normalize_title(toc:getTocTitleByPage(page) or "")
        if not is_placeholder_title(resolved) then title = resolved end
    end
    if title == "" then title = _("Chapter") end
    return title
end

-- Parte el título del libro en hasta `max_lines` líneas que entren en `max_w`.
-- · Se mide con la MISMA negrita con la que se dibuja (antes se medía en normal y se dibujaba en negrita, que es
--   más ancha: la línea parecía entrar, después se pintaba cortada con "…" y la palabra se perdía).
-- · Una palabra que sola no entra en una línea se parte por letras y sigue en la línea siguiente.
-- · Los "…" solo aparecen al final de la última línea, y solo si el título no entra en `max_lines` líneas.
local function splitTitle(text, face_obj, max_w, max_lines, bold)
    max_lines = max_lines or 2
    local function width(s)
        local tw = TextWidget:new{ text = s, face = face_obj, bold = bold }
        local w = tw:getSize().w
        tw:free()
        return w
    end

    text = tostring(text or "")
    text = text:gsub("%s+", " ")
    text = text:match("^%s*(.-)%s*$")
    if text == "" or width(text) <= max_w then return { text } end

    local words = {}
    for word in text:gmatch("%S+") do words[#words + 1] = word end

    local lines = {}
    local cur = ""
    local i = 1
    while i <= #words and #lines < max_lines - 1 do
        local word = words[i]
        local cand = (cur == "") and word or (cur .. " " .. word)
        if width(cand) <= max_w then
            cur = cand
            i = i + 1
        elseif cur ~= "" then
            lines[#lines + 1] = cur          -- la palabra se reintenta al principio de la línea nueva
            cur = ""
        else
            -- una sola palabra más ancha que la línea: se parte por letras y el resto sigue en la próxima
            local cs = {}
            for ch in word:gmatch("[%z\1-\127\194-\244][\128-\191]*") do cs[#cs + 1] = ch end
            local piece, k = "", 1
            while k <= #cs and width(piece .. cs[k]) <= max_w do
                piece = piece .. cs[k]
                k = k + 1
            end
            if piece == "" then piece = cs[1] or word; k = 2 end   -- al menos una letra, para no trabarse
            lines[#lines + 1] = piece
            words[i] = table.concat(cs, "", k)
            if words[i] == "" then i = i + 1 end
        end
    end

    -- Última línea: todo lo que quede (si no entra, TextWidget lo corta con "…" recién al final)
    local rest = cur
    for j = i, #words do rest = (rest == "") and words[j] or (rest .. " " .. words[j]) end
    if rest ~= "" then lines[#lines + 1] = rest end
    return lines
end

local GlimpseDots = Widget:extend{
    nb = 1, cur = 1, dot_r = 3, pitch = 11, height = 10,
}
function GlimpseDots:getSize()
    local r_max = math.floor(self.dot_r * 1.5)
    return Geom:new{ w = math.floor((self.nb - 1) * self.pitch + 2 * r_max), h = math.floor(self.height) }
end
function GlimpseDots:paintTo(bb, x, y)
    local cy = y + math.floor(self.height / 2)
    local r_max = math.floor(self.dot_r * 1.5)
    local x0 = x + r_max
    for i = 1, self.nb do
        local cx = x0 + (i - 1) * self.pitch
        local is_active = (i == self.cur)
        local color = is_active and Blitbuffer.COLOR_BLACK or Blitbuffer.COLOR_DARK_GRAY
        local r = is_active and r_max or self.dot_r
        paintRoundRect(bb, cx - r, cy - r, r * 2, r * 2, r, color)
    end
end

local GlimpsePill = WidgetContainer:extend{
    inner = nil, padding_h = 9, height = 21, radius = 8, stroke = 2,
}
function GlimpsePill:getSize()
    local inner = self.inner:getSize()
    return Geom:new{ w = math.floor(inner.w + 2 * self.padding_h), h = math.floor(math.max(self.height, inner.h)) }
end
function GlimpsePill:paintTo(bb, x, y)
    local size = self:getSize()
    local w, h = size.w, size.h
    self.dimen = Geom:new{ x = x, y = y, w = w, h = h }
    paintRoundRect(bb, x, y, w, h, self.radius, Blitbuffer.COLOR_WHITE)
    local inner_size = self.inner:getSize()
    self.inner:paintTo(bb, x + math.floor((w - inner_size.w) / 2), y + math.floor((h - inner_size.h) / 2))
end
function GlimpsePill:free(...)
    if self.inner and self.inner.free then
        self.inner:free()
    end
    WidgetContainer.free(self, ...)
end

-- true: la tarjeta de preview (miniatura + contorno) se oculta mientras se arrastra el knob.
-- false: se queda visible como en la versión original (para probar si es la causa).
local HIDE_CARD_WHILE_DRAGGING = false

local ScrubberToc = InputContainer:extend{
    name = "scrubber_toc",
    transparent = true,
}

function ScrubberToc:init()
    local ui  = self.ui
    local doc = ui.document

    local scale_factor = self.ui_scale or (G_reader_settings and G_reader_settings:readSetting("page_scrubber_ui_scale")) or 1.0
    self.S = function(val)
        local base_px = Screen:scaleBySize(val)
        local res = math.floor((base_px * scale_factor) + 0.5)
        if val > 0 and res <= 0 then res = 1 end
        return res
    end
    local S = self.S

    require("scrubber_state").pushNoSwipe(Device, Screen)   -- contador compartido con scrubber_ui
    self._swipe_pushed = true

    self._origin_page = self.initial_origin or (ui.view and ui.view.state and ui.view.state.page) or 1
    self._cur_page    = self.initial_page or self._origin_page
    self._total_pages = (doc and doc.getPageCount and doc:getPageCount()) or 1
    self._pressed_btn = nil
    self._closing     = false
    self._repeat_running = false
    self._is_expanded = (self.initial_expanded == true)

    -- Si se abre de forma independiente (Dispatcher/Gesto), inicializar helper de paginación del scrubber
    if not self.parent_scrubber then
        local ok_scrubber, ScrubberUI = pcall(require, "scrubber_ui")
        if ok_scrubber and ScrubberUI then
            local ok_inst, inst = pcall(function()
                return ScrubberUI:new{
                    ui = ui,
                    document = doc,
                    ui_scale = scale_factor,
                }
            end)
            if ok_inst and inst then
                self._scrubber_helper = inst
                -- El helper nunca se muestra, así que nadie llama a su onCloseWidget y su cuenta de "sin animaciones
                -- de swipe" no se devolvería nunca (las animaciones de página del Kindle quedaban apagadas hasta
                -- reiniciar). Se suelta acá; el índice mantiene la suya y la devuelve al cerrarse.
                if inst._swipe_pushed then
                    inst._swipe_pushed = false
                    require("scrubber_state").popNoSwipe(Device, Screen)
                end
            end
        end
    end

    self.is_rtl = self.is_rtl
    if self.is_rtl == nil then
        if self.parent_scrubber and self.parent_scrubber.is_rtl ~= nil then
            self.is_rtl = self.parent_scrubber.is_rtl
        else
            local is_manga = false
            if ui and ui.doc_settings and type(ui.doc_settings.readSetting) == "function" then
                if ui.doc_settings:readSetting("inverse_reading_order") == true then is_manga = true end
            end
            local file_path = (doc and doc.file) or ""
            local lp = file_path:lower()
            if lp:find("[/%s%-_]mangas?[/%s%-_]") or lp:find("%[manga%]") or lp:find("%(manga%)") then
                is_manga = true
            end
            self.is_rtl = is_manga
        end
    end

    local sw = Screen:getWidth()
    local sh = Screen:getHeight()
    self._sw = sw
    self._sh = sh

    local PLUGIN_DIR = debug.getinfo(1, "S").source:gsub("^@(.*)/[^/]*", "%1")
    local function createSafeIcon(icon_char, svg_filename, sz, custom_color)
        local fg = custom_color or Blitbuffer.COLOR_BLACK
        local base_path = PLUGIN_DIR .. "/icons/" .. svg_filename
        if IconManager then
            local custom_path = IconManager.resolvePath(svg_filename)
            if custom_path then base_path = custom_path end
        end
        local ok, widget = pcall(function()
            local ImageWidget = require("ui/widget/imagewidget")
            return ImageWidget:new{ 
                file = base_path, width = sz, height = sz, 
                alpha = true, fgcolor = fg,
                original_in_nightmode = false,
                file_do_cache = false,   -- si no, un reemplazo con el mismo path podría seguir mostrando el ícono viejo
            }
        end)
        if ok and widget then return widget end
        return TextWidget:new{ text = icon_char, face = Font:getFace("cfont", sz), fgcolor = fg }
    end

    self.icon_wifi_0    = createSafeIcon("0", "zero.svg", S(42))
    self.icon_wifi_1    = createSafeIcon("1", "low.svg", S(42))
    self.icon_wifi_2    = createSafeIcon("2", "high.svg", S(42))
    
    self.icon_ch_prev   = createSafeIcon("|<", "skip-back.svg", S(40)) 
    self.icon_ch_prev_inv = createSafeIcon("|<", "skip-back.svg", S(40), Blitbuffer.COLOR_WHITE) 

    self.icon_ch_next   = createSafeIcon(">|", "skip-forward.svg", S(40))
    self.icon_ch_next_inv = createSafeIcon(">|", "skip-forward.svg", S(40), Blitbuffer.COLOR_WHITE)
    
    self.icon_toc_first = createSafeIcon("<<", "step-back.svg", S(24))
    self.icon_toc_first_inv = createSafeIcon("<<", "step-back.svg", S(24), Blitbuffer.COLOR_WHITE)

    self.icon_toc_prev  = createSafeIcon("<", "chevron-left.svg", S(24))
    self.icon_toc_prev_inv = createSafeIcon("<", "chevron-left.svg", S(24), Blitbuffer.COLOR_WHITE)

    self.icon_toc_next  = createSafeIcon(">", "chevron-right.svg", S(24))
    self.icon_toc_next_inv = createSafeIcon(">", "chevron-right.svg", S(24), Blitbuffer.COLOR_WHITE)

    self.icon_toc_last  = createSafeIcon(">>", "step-forward.svg", S(24))
    self.icon_toc_last_inv = createSafeIcon(">>", "step-forward.svg", S(24), Blitbuffer.COLOR_WHITE)

    self.icon_chevron_down     = createSafeIcon("v", "chevron-down.svg", S(28))
    self.icon_chevron_down_inv = createSafeIcon("v", "chevron-down.svg", S(28), Blitbuffer.COLOR_WHITE)
    self.icon_chevron_up       = createSafeIcon("^", "chevron-up.svg", S(28))
    self.icon_chevron_up_inv   = createSafeIcon("^", "chevron-up.svg", S(28), Blitbuffer.COLOR_WHITE)

    local font_stat = Font:getFace("cfont", self.S_BOTTOM_GRAY or S(13))
    local stat_icon_sz = S(22)
    self.icon_stat_bm    = createSafeIcon("\u{F02E}", "gravity-ui--bookmark.svg", stat_icon_sz)
    self.icon_stat_hl    = createSafeIcon("\u{F08D}", "notebook-pen.svg", stat_icon_sz)
    self.icon_stat_pages = createSafeIcon("\u{F02D}", "book-open-text.svg", stat_icon_sz)

    self._tw_stat_bm_cnt    = TextWidget:new{ text = "", face = font_stat, bold = true, fgcolor = Blitbuffer.COLOR_BLACK }
    self._tw_stat_hl_cnt    = TextWidget:new{ text = "", face = font_stat, bold = true, fgcolor = Blitbuffer.COLOR_BLACK }
    self._tw_stat_pages_cnt = TextWidget:new{ text = "", face = font_stat, bold = true, fgcolor = Blitbuffer.COLOR_BLACK }

    local function getBookProps()
        local title, author
        if ui.doc_props then
            title = ui.doc_props.title
            author = ui.doc_props.authors or ui.doc_props.author
        end
        if (not title or title == "") and doc and doc.getProps then
            local ok, props = pcall(function() return doc:getProps() end)
            if ok and props then
                title = props.title
                author = props.authors or props.author
            end
        end
        if not title or title == "" then
            local file = doc and doc.file
            local base = file and file:match("([^/\\]+)$") or file
            title = base and base:gsub("%.%w+$", "") or _("Untitled")
        end
        return title or "Sin Título", author or ""
    end

    self.book_title, self.book_author = getBookProps()

    self._flat_toc = {}
    local raw_toc = (ui.toc and ui.toc.toc) or {}
    
    local min_depth = 999
    local max_depth = 0

    for _i, e in ipairs(raw_toc) do
        local p = e.page or e.pageno
        if not p and e.pos0 and doc and doc.getPageFromXPointer then
            pcall(function() p = doc:getPageFromXPointer(e.pos0) end)
        end
        if p and tonumber(p) then
            local page_num = math.floor(tonumber(p))
            if page_num >= 1 and page_num <= self._total_pages then
                local depth = e.depth or 1
                if depth <= 3 then
                    local title = get_entry_title(self.ui, e, page_num)
                    table.insert(self._flat_toc, {
                        title = title,
                        page = page_num,
                        depth = depth,
                    })
                end
            end
        end
    end

    for _, ch in ipairs(self._flat_toc) do
        if ch.depth < min_depth then min_depth = ch.depth end
        if ch.depth > max_depth then max_depth = ch.depth end
    end
    
    if min_depth < 999 and min_depth > 0 then
        for _, ch in ipairs(self._flat_toc) do
            ch.depth = ch.depth - min_depth
        end
        max_depth = max_depth - min_depth
    end

    self._has_multiple_levels = (max_depth > 0)
    self._max_toc_depth = max_depth

    if self.initial_filter_level ~= nil then
        self._filter_level = self.initial_filter_level
    else
        self._filter_level = math.min(2, max_depth)
    end
    self._filtered_toc = {}
    
    self.refreshFilter = function()
        self._filtered_toc = {}
        for _, ch in ipairs(self._flat_toc) do
            if self._filter_level == 2 or ch.depth <= self._filter_level then
                table.insert(self._filtered_toc, ch)
            end
        end
        self:_syncTocPageWithCurrentPage()
    end

    local t_off = 0   -- (ya no hay un ajuste de tamaño de texto: es automático)
    self.S_BOTTOM_GRAY = S(14 + t_off)

    self.font_title  = Font:getFace("cfont", S(20 + t_off))
    self.font_author = Font:getFace("cfont", S(15 + t_off))
    self.font_item   = Font:getFace("cfont", S(15 + t_off))
    self.font_badge  = Font:getFace("cfont", S(16 + t_off))

    self.tw_x = createSafeIcon("✕", "x.svg", S(28))
    self.tw_x_inv = createSafeIcon("✕", "x.svg", S(28), Blitbuffer.COLOR_WHITE)
    
    local max_title_w = sw - S(48)
    self.title_lines = splitTitle(self.book_title, self.font_title, max_title_w, 2, true)
    self.tw_titles = {}
    for _, txt in ipairs(self.title_lines) do
        table.insert(self.tw_titles, TextWidget:new{ 
            text = txt, face = self.font_title, bold = true, 
            fgcolor = Blitbuffer.COLOR_BLACK, max_width = max_title_w, 
            truncate_with_ellipsis = true 
        })
    end
    
    self.tw_author = TextWidget:new{ text = self.book_author, face = self.font_author, fgcolor = Blitbuffer.COLOR_DARK_GRAY, max_width = sw - S(48), truncate_with_ellipsis = true }

    local font_ch_measure = Font:getFace("cfont", S(15 + t_off))
    local font_info_measure = Font:getFace("cfont", S(13 + t_off))
    local tw_ch_dummy = TextWidget:new{ text = "—", face = font_ch_measure }
    local tw_info_dummy = TextWidget:new{ text = "100%", face = font_info_measure }
    local ch_h = tw_ch_dummy:getSize().h
    local info_h = tw_info_dummy:getSize().h
    tw_ch_dummy:free()
    tw_info_dummy:free()

    local p_top = S(8)
    local spacing1 = S(3)
    local spacing2 = S(4)
    local spacing3 = S(10)
    local mark_sz = S(36)
    local p_bot = S(12) 
    
    local slider_pad_x = S(32)
    local slider_w = sw - (slider_pad_x * 2)
    self._slider_x = slider_pad_x
    self._slider = ProgressSlider:new{ width = slider_w, value = self._cur_page, value_min = 1, value_max = self._total_pages, ticks = nil, S = S, is_rtl = self.is_rtl }
    self:_updateChapterMarks()
    self:_refreshSliderMarks()
    local slider_h = self._slider:getSize().h

    local bar_h = p_top + ch_h + spacing1 + info_h + spacing2 + slider_h + spacing3 + mark_sz + p_bot
    local bar_y = sh - bar_h
    self._bar_dimen = Geom:new{ x = 0, y = bar_y, w = sw, h = bar_h }

    local inner_h = bar_h - p_top - p_bot
    local row_step = math.floor(inner_h / 3)

    local ch_btn_sz = S(40)
    local toc_btn_sz = S(34)
    
    local lvl1_y = bar_y + p_top + math.floor((row_step - ch_btn_sz) / 2)
    local lvl2_y = bar_y + p_top + row_step + math.floor((row_step - toc_btn_sz) / 2)
    self.slider_y_pos = bar_y + p_top + (row_step * 2) + math.floor((row_step - slider_h) / 2)

    self._lvl1_y = lvl1_y
    self._lvl1_h = ch_btn_sz
    self._prev_ch_dimen = nil
    self._next_ch_dimen = nil

    local c1 = math.floor(sw * 0.20)
    local c2 = math.floor(sw * 0.80)
    local gap_between_pairs = S(45)

    local t1 = c1 - math.floor(gap_between_pairs / 2)
    local t2 = c1 + math.floor(gap_between_pairs / 2)
    local t3 = c2 - math.floor(gap_between_pairs / 2)
    local t4 = c2 + math.floor(gap_between_pairs / 2)

    self._first_toc_dimen = Geom:new{ x = t1 - math.floor(toc_btn_sz/2), y = lvl2_y, w = toc_btn_sz, h = toc_btn_sz }
    self._prev_toc_dimen  = Geom:new{ x = t2 - math.floor(toc_btn_sz/2), y = lvl2_y, w = toc_btn_sz, h = toc_btn_sz }
    self._next_toc_dimen  = Geom:new{ x = t3 - math.floor(toc_btn_sz/2), y = lvl2_y, w = toc_btn_sz, h = toc_btn_sz }
    self._last_toc_dimen  = Geom:new{ x = t4 - math.floor(toc_btn_sz/2), y = lvl2_y, w = toc_btn_sz, h = toc_btn_sz }

    local preview_h = math.floor(sh * 0.20)
    if preview_h < S(120) then preview_h = S(120) end
    
    local preview_w = math.floor(preview_h * sw / sh)
    local preview_x = math.floor((sw - preview_w) / 2)
    local preview_y = self.slider_y_pos - preview_h - S(4)
    
    local pr_b_thick = S(4)
    self._preview_dimen = Geom:new{ x = preview_x, y = preview_y, w = preview_w, h = preview_h }
    self._thumb_req_w = preview_w - (pr_b_thick * 2)
    self._thumb_req_h = preview_h - (pr_b_thick * 2)

    -- Tamaño real que va a tener la miniatura, calculado de antemano para que el
    -- contorno no se achique cuando aparece la página
    self._cached_thumb_w, self._cached_thumb_h = self:_predictThumbSize(self._thumb_req_w, self._thumb_req_h)
    do
        local pr_w = self._cached_thumb_w + (pr_b_thick * 2)
        local pr_h = self._cached_thumb_h + (pr_b_thick * 2)
        self._preview_dimen = Geom:new{
            x = math.floor((sw - pr_w) / 2),
            y = self.slider_y_pos - pr_h - S(4),
            w = pr_w, h = pr_h,
        }
    end

    self._normal_panel_h = preview_y - S(10)

    local py = #self.tw_titles > 1 and S(8) or S(16)
    self._title_y = py 
    for _, tw in ipairs(self.tw_titles) do
        py = py + tw:getSize().h + S(2)
    end

    self._author_y = py + S(2)
    local asz = self.tw_author:getSize()
    py = self._author_y + asz.h + S(12)

    self._divider_y = py
    py = py + S(1) + S(8)
    self._list_y = py

    self:_updateLayout()
    self.refreshFilter()

    self._slider.on_change = function(v)
        self:_previewPage(v, self._slider._dragging)
    end

    self._toc_page = 1
    self._toc_rows = {}
    self._preview_tile = nil
    self._grid_batch_seq = 0
    self._grid_instance_id = tostring(os.time()) .. "_" .. tostring(math.random(100000, 999999))

    self.dimen = Geom:new{ x = 0, y = 0, w = sw, h = sh }

    self:_syncTocPageWithCurrentPage()

    if Device:hasKeys() then
        self.key_events = {
            Close          = flatten_keys(Device.input.group.Back),
            PrevPage       = flatten_keys(Device.input.group.PgBack, Device.input.group.Left),
            NextPage       = flatten_keys(Device.input.group.PgFwd, Device.input.group.Right),
            PrevChapterKey = flatten_keys(Device.input.group.PrevLine, Device.input.group.Up),
            NextChapterKey = flatten_keys(Device.input.group.NextLine, Device.input.group.Down),
            Select         = flatten_keys(Device.input.group.Select, Device.input.group.Press),
        }
    end

    self.ges_events = {
        Tap         = { GestureRange:new{ ges = "tap",          range = self.dimen } },
        Hold        = { GestureRange:new{ ges = "hold",         range = self.dimen } },
        HoldRelease = { GestureRange:new{ ges = "hold_release", range = self.dimen } },
        Pan         = { GestureRange:new{ ges = "pan",          range = self.dimen } },
        PanRelease  = { GestureRange:new{ ges = "pan_release",  range = self.dimen } },
        Swipe       = { GestureRange:new{ ges = "swipe",        range = self.dimen } },
        Release     = { GestureRange:new{ ges = "release",      range = self.dimen } },
    }

    UIManager:scheduleIn(0.05, function()
        if not self._closing then 
            UIManager:setDirty(self, "ui")
            if not self._is_expanded or sw > sh then
                self:_updatePreviewTile() 
            end
        end
    end)
end

function ScrubberToc:_updateLayout()
    local sw, sh = self._sw, self._sh
    local S = self.S

    if sw > sh then
        local ok, TocLandscapeView = pcall(require, "toc_landscape_view")
        if ok and TocLandscapeView and TocLandscapeView.updateLayout then
            TocLandscapeView.updateLayout(self)
            return
        end
    end

    -- Pantalla completa exacta cuando la persiana está baja
    local panel_h = self._is_expanded and sh or self._normal_panel_h
    self._top_panel_dimen = Geom:new{ x = 0, y = 0, w = sw, h = panel_h }

    self._bot_internal_h = S(50)
    local bot_margin = self._is_expanded and S(14) or S(8)
    self._bot_internal_y = panel_h - self._bot_internal_h - bot_margin

    local filter_sz = S(48)
    if self._has_multiple_levels then
        self._filter_dimen = Geom:new{
            x = S(16),
            y = self._bot_internal_y + math.floor((self._bot_internal_h - filter_sz) / 2),
            w = filter_sz,
            h = filter_sz
        }
    else
        self._filter_dimen = nil
    end

    local btn_sz_top = S(42)
    local btn_gap = S(6)
    self._close_dimen = Geom:new{
        x = sw - S(14) - btn_sz_top,
        y = self._bot_internal_y + math.floor((self._bot_internal_h - btn_sz_top) / 2),
        w = btn_sz_top,
        h = btn_sz_top
    }

    self._toggle_expand_dimen = Geom:new{
        x = self._close_dimen.x - btn_sz_top - btn_gap,
        y = self._close_dimen.y,
        w = btn_sz_top,
        h = btn_sz_top
    }

    self._list_avail_h = self._bot_internal_y - self._list_y - S(8)
    local target_row_h = S(48)
    self._items_per_page = math.max(2, math.floor(self._list_avail_h / target_row_h))
    self._row_h = math.floor(self._list_avail_h / self._items_per_page)
end

-- Breadcrumbs en la barra del TOC: origen (gris) + historial. Con la opcion apagada
-- la barra queda como siempre (sin puntos).
function ScrubberToc:_refreshSliderMarks()
    if not self._slider then return end
    Breadcrumbs.applyToSlider(self._slider, self.ui, self._total_pages, self._origin_page, nil)
end

function ScrubberToc:_updateChapterMarks()
    local show_marks = true
    if G_reader_settings then
        local val = G_reader_settings:readSetting("page_scrubber_show_chapter_marks")
        if val ~= nil then show_marks = val end
    end
    
    if not show_marks then
        if self._slider then self._slider.chapters = nil end
        return
    end

    local scrubber_source = self.parent_scrubber or self._scrubber_helper
    if scrubber_source and scrubber_source._slider and scrubber_source._slider.chapters then
        if self._slider then self._slider.chapters = scrubber_source._slider.chapters end
        return
    end

    if not self.ui or not self.ui.toc then
        if self._slider then self._slider.chapters = nil end
        return
    end

    local marks = {}
    local curr = 0
    local last_title = (self.ui.toc.getTocTitleByPage and self.ui.toc:getTocTitleByPage(1)) or ""
    local safety = 0
    
    while curr and safety < 1000 do
        safety = safety + 1
        local next_p = self.ui.toc:getNextChapter(curr)
        if not next_p or next_p <= curr or next_p > self._total_pages then
            break
        end
        
        local current_title = (self.ui.toc.getTocTitleByPage and self.ui.toc:getTocTitleByPage(next_p)) or ""
        if current_title and current_title ~= "" and current_title ~= "—" and current_title ~= _("—") and current_title ~= last_title then
            table.insert(marks, next_p)
            last_title = current_title
        end
        curr = next_p
    end

    table.sort(marks)
    if self._slider then self._slider.chapters = marks end
end

function ScrubberToc:_getChapterIndexForPage(page)
    if #self._filtered_toc == 0 then return 1 end
    local best_idx = 1
    for idx, ch in ipairs(self._filtered_toc) do
        if ch.page <= page then best_idx = idx else break end
    end
    return best_idx
end

-- Tiempo que falta para terminar el capítulo de origen, contado desde la página donde se abrió el índice
-- (mismo criterio que el footer de KOReader: sin contar la página actual). Devuelve nil si no hay datos
-- de estadísticas o si ya no queda nada por leer en el capítulo.
function ScrubberToc:_getOriginTimeLeft(ch)
    if not ch then return nil end
    local key = tostring(self._origin_page) .. ":" .. tostring(ch.page) .. ":" .. tostring(ch.depth or 0)
    local cache = self._origin_left_cache
    if cache and cache.key == key then return cache.val or nil end

    local val = false
    local ok = pcall(function()
        local stats = self.ui and self.ui.statistics
        if not (stats and type(stats.getTimeForPages) == "function" and self._flat_toc) then return end

        local flat_idx = 1
        for i, fch in ipairs(self._flat_toc) do
            if fch.page == ch.page and fch.title == ch.title then flat_idx = i; break end
        end
        local cur_depth = ch.depth or 0
        local next_page, has_next = self._total_pages, false
        for j = flat_idx + 1, #self._flat_toc do
            if (self._flat_toc[j].depth or 0) <= cur_depth then
                next_page, has_next = self._flat_toc[j].page, true
                break
            end
        end
        -- Con capítulo siguiente: páginas entre la actual y el próximo capítulo. Último capítulo: hasta el final.
        local pages_left = has_next and (next_page - self._origin_page - 1) or (next_page - self._origin_page)
        if pages_left <= 0 then return end

        local t = stats:getTimeForPages(pages_left)
        -- Sin datos, statistics devuelve "N/A" (traducido): un tiempo real siempre tiene algún dígito
        if type(t) == "string" and t ~= "" and t:find("%d") then val = t end
    end)
    if not ok then val = false end
    self._origin_left_cache = { key = key, val = val }
    return val or nil
end

-- Número de página que se muestra para un capítulo (respeta la paginación "real" del scrubber)
function ScrubberToc:_chapterDispPage(ch)
    local disp_p = nil
    local scrubber = self.parent_scrubber or self._scrubber_helper
    if scrubber and type(scrubber._getDisplayPageInfo) == "function" then
        local ok, dp = pcall(scrubber._getDisplayPageInfo, scrubber, ch.page)
        if ok and dp and tostring(dp) ~= "" then disp_p = tostring(dp) end
    end
    return disp_p or tostring(ch.page)
end

local function measureTextW(face, bold, text)
    local tw = TextWidget:new{ text = text, face = face, bold = bold or false }
    local w = tw:getSize().w
    tw:free()
    return w
end

-- Decide cómo mostrar el time left en la fila del capítulo de origen:
--   inline : en la misma línea, a la derecha del punto (versión larga "12m left", o la corta "12m")
--   stack  : si no entra, la fila se expande al doble de alto y se aprovechan las dos líneas:
--              · el título entero cabe en la 1ª línea  → el cartel va solo en la 2ª
--              · el título no cabe → se parte en dos líneas (más título visible) y el punto + el cartel
--                van al final de la 2ª línea, si hay lugar; si no hay, el cartel se corta con "…" o se omite
--   nil    : sin datos de estadísticas / nada por leer
-- `g` describe la geometría de la fila (todo relativo al borde izquierdo de la fila):
--   title, bold, pnum_str, x0 (inicio del título), row_w, pnum_pad, dot_gap, tail_gap, label_gap
--   (separación mínima con el "Page N"), stack_right (margen derecho cuando el cartel va solo en su línea)
function ScrubberToc:_planOriginLabel(ch, g)
    local t = self:_getOriginTimeLeft(ch)
    if not t then return nil end

    local key = table.concat({ tostring(self._origin_page), tostring(ch.page), tostring(g.bold), g.title, g.pnum_str,
        tostring(g.row_w), tostring(g.x0), tostring(g.label_gap), tostring(g.dot_gap), t }, "|")
    local cache = self._origin_plan_cache
    if cache and cache.key == key then return cache.plan or nil end

    local plan = false
    pcall(function()
        local face, bold = self.font_item, g.bold
        local cands = { t .. " " .. _("left"), t }
        local function label_w(txt) return measureTextW(face, false, txt) end

        local title_w = measureTextW(face, bold, g.title)
        local dot_w   = measureTextW(face, false, "•")
        local pnum_w  = measureTextW(self.font_badge, bold, g.pnum_str)
        local pnum_x  = g.row_w - g.pnum_pad - pnum_w
        -- Ancho de cada línea de título: la columna del "Page N" queda reservada (con su separación)
        local line_w  = (pnum_x - g.label_gap) - g.x0

        -- 1) Todo en una línea: título + punto + cartel
        local inline_avail = line_w - (title_w + g.dot_gap + dot_w + g.tail_gap)
        for _i, txt in ipairs(cands) do
            if label_w(txt) <= inline_avail then
                plan = { mode = "inline", text = txt }
                return
            end
        end

        -- Elige el cartel que entra en `avail`; si ninguno entra pero hay un mínimo de lugar, lo corta con "…"
        local function pick_label(avail)
            for _i, txt in ipairs(cands) do
                if label_w(txt) <= avail then return txt, nil end
            end
            if avail >= self.S(24) then return cands[2], avail end
            return nil, nil
        end
        local own_line_avail = g.row_w - g.x0 - g.stack_right

        local p = { mode = "stack" }
        local words = {}
        for w in g.title:gmatch("%S+") do words[#words + 1] = w end

        -- 2a) El título entero (con el punto) entra en la 1ª línea: el cartel va solo en la 2ª
        if title_w + g.dot_gap + dot_w <= line_w then
            p.l1 = g.title
            p.label, p.label_max = pick_label(own_line_avail)
            p.label_after = false
            plan = p
            return
        end

        -- 2b) Se parte el título en dos líneas (greedy por palabras)
        local n1, line1 = 0, ""
        for i, w in ipairs(words) do
            local cand = (line1 == "") and w or (line1 .. " " .. w)
            if measureTextW(face, bold, cand) <= line_w then line1 = cand; n1 = i else break end
        end
        -- Si todo el título entró en la 1ª línea pero sin lugar para el punto, la última palabra baja a la 2ª
        if n1 == #words and #words >= 2 then
            n1 = #words - 1
            line1 = table.concat(words, " ", 1, n1)
        end

        if n1 == 0 or n1 == #words then
            -- Una sola palabra enorme: se corta en la 1ª línea y el cartel va solo en la 2ª
            p.l1 = g.title
            p.l1_max = line_w - g.dot_gap - dot_w
            p.label, p.label_max = pick_label(own_line_avail)
            p.label_after = false
            plan = p
            return
        end

        local rest = table.concat(words, " ", n1 + 1, #words)
        local rest_w = measureTextW(face, bold, rest)
        p.l1, p.l2 = line1, rest
        if rest_w + g.dot_gap + dot_w <= line_w then
            p.label, p.label_max = pick_label(line_w - (rest_w + g.dot_gap + dot_w + g.tail_gap))
            p.label_after = true
        else
            -- Ni dos líneas alcanzan para el título: se corta el final y no hay cartel
            p.l2_max = line_w - g.dot_gap - dot_w
        end
        plan = p
    end)
    self._origin_plan_cache = { key = key, plan = plan }
    return plan or nil
end

-- Pinta la fila de origen expandida (dos líneas) según el plan "stack".
-- `o`: row_rect, ch_x, tw_title (widget del título), dot_widget, dot_gap, tail_gap, color, paint_dot(x, y)
function ScrubberToc:_paintOriginStack(bb, plan, o)
    local S = self.S
    local tw = o.tw_title
    local function setTitle(txt, maxw)
        tw.max_width = maxw
        tw.text = nil
        tw:setText(txt)
        return tw:getSize()
    end

    local sz1 = setTitle(plan.l1, plan.l1_max)
    local line_gap = S(4)
    local block_h = sz1.h + line_gap + sz1.h
    local y1 = o.row_rect.y + math.floor((o.row_rect.h - block_h) / 2)
    local y2 = y1 + sz1.h + line_gap

    tw:paintTo(bb, o.ch_x, y1)
    local last_w, last_y = sz1.w, y1
    if plan.l2 then
        local sz2 = setTitle(plan.l2, plan.l2_max)
        tw:paintTo(bb, o.ch_x, y2)
        last_w, last_y = sz2.w, y2
    end

    -- Punto de origen al final de la última línea del título
    local dsz = o.dot_widget:getSize()
    o.paint_dot(o.ch_x + last_w + o.dot_gap, last_y + math.floor((sz1.h - dsz.h) / 2))

    if plan.label then
        local lw = self:_getOriginLabelWidget({ text = plan.label, max_w = plan.label_max }, o.color)
        if lw then
            local lx = plan.label_after and (o.ch_x + last_w + o.dot_gap + dsz.w + o.tail_gap) or o.ch_x
            lw:paintTo(bb, lx, y2)
        end
    end
end

-- Widget (reutilizable) con el texto del plan, listo para pintar
function ScrubberToc:_getOriginLabelWidget(plan, color)
    if not plan then return nil end
    if not self._tw_origin_time then
        self._tw_origin_time = TextWidget:new{ text = "", face = self.font_item, fgcolor = color }
    end
    local tw = self._tw_origin_time
    tw.fgcolor = color
    tw.max_width = plan.max_w
    tw.truncate_with_ellipsis = plan.max_w ~= nil
    tw.text = nil
    tw:setText(plan.text)
    return tw
end

function ScrubberToc:_getActiveChapterIndex()
    if (self._slider and self._slider._dragging) or self._repeat_running then 
        return nil 
    end
    if self._active_toc_idx and self._filtered_toc and self._filtered_toc[self._active_toc_idx] then
        if self._filtered_toc[self._active_toc_idx].page == self._cur_page then
            return self._active_toc_idx
        end
    end
    return self:_getChapterIndexForPage(self._cur_page)
end

function ScrubberToc:_syncTocPageWithCurrentPage()
    local idx = self:_getActiveChapterIndex() or self:_getChapterIndexForPage(self._cur_page)
    if idx and self._items_per_page and self._items_per_page > 0 then
        self._toc_page = math.ceil(idx / self._items_per_page)
    end
end

function ScrubberToc:_getPrevChapterPage()
    local cur = self._cur_page
    local best = 1
    if not self._flat_toc or #self._flat_toc == 0 then return math.max(1, cur - 10) end
    for i = #self._flat_toc, 1, -1 do
        if self._flat_toc[i].page < cur then
            best = self._flat_toc[i].page
            break
        end
    end
    return best
end

function ScrubberToc:_getNextChapterPage()
    local cur = self._cur_page
    local best = self._total_pages
    if not self._flat_toc or #self._flat_toc == 0 then return math.min(self._total_pages, cur + 10) end
    for i = 1, #self._flat_toc do
        if self._flat_toc[i].page > cur then
            best = self._flat_toc[i].page
            break
        end
    end
    return best
end

-- Proporción (ancho/alto) real de las miniaturas, recordada entre aperturas del índice.
-- Se usa para saber el tamaño que va a tener la miniatura ANTES de que llegue, así el
-- contorno de la preview no cambia de alto cuando aparece la página.
function ScrubberToc:_thumbAspectKey()
    return (self._sw and self._sh and self._sw > self._sh)
        and "page_scrubber_thumb_aspect_l" or "page_scrubber_thumb_aspect_p"
end

function ScrubberToc:_predictThumbSize(req_w, req_h)
    local key = self:_thumbAspectKey()
    ScrubberToc._thumb_aspect = ScrubberToc._thumb_aspect or {}
    local aspect = ScrubberToc._thumb_aspect[key]
    if not aspect and G_reader_settings then
        aspect = tonumber(G_reader_settings:readSetting(key))
    end
    if not aspect then
        -- Primera vez: estimamos con las dimensiones del documento
        pcall(function()
            local dim
            if self.ui.rolling and self.ui.view and self.ui.view.visible_area then
                dim = self.ui.view.visible_area
            elseif self.ui.document and self.ui.document.getPageDimensions then
                dim = self.ui.document:getPageDimensions(self._cur_page or 1, 1, 0)
            end
            if dim and dim.w and dim.h and dim.w > 0 and dim.h > 0 then
                aspect = dim.w / dim.h
            end
        end)
    end
    if not aspect or aspect <= 0 then return req_w, req_h end
    -- La página entra dentro de req_w x req_h conservando su proporción
    local w, h = req_w, math.floor(req_w / aspect)
    if h > req_h then
        h = req_h
        w = math.floor(req_h * aspect)
    end
    return math.max(1, w), math.max(1, h)
end

function ScrubberToc:_rememberThumbAspect(bb)
    if not bb then return end
    local w, h = bb:getWidth(), bb:getHeight()
    if w <= 0 or h <= 0 then return end
    local aspect = w / h
    local key = self:_thumbAspectKey()
    ScrubberToc._thumb_aspect = ScrubberToc._thumb_aspect or {}
    ScrubberToc._thumb_aspect[key] = aspect
    if G_reader_settings then
        local saved = tonumber(G_reader_settings:readSetting(key))
        if not saved or math.abs(saved - aspect) > 0.002 then
            G_reader_settings:saveSetting(key, aspect)
        end
    end
end

function ScrubberToc:_updatePreviewTile()
    if self._closing or (self._is_expanded and self._sw <= self._sh) then return end
    local thumbnail = self.ui.thumbnail
    if not thumbnail or not thumbnail.getPageThumbnail then return end

    local page = self._cur_page
    self._grid_batch_seq = self._grid_batch_seq + 1
    local batch_id = "scrubber_toc_" .. self._grid_instance_id .. "_" .. tostring(self._grid_batch_seq)
    self._current_batch_id = batch_id

    local req_w = self._thumb_req_w
    local req_h = self._thumb_req_h

    thumbnail:getPageThumbnail(page, req_w, req_h, batch_id, function(tile, resp_batch_id)
        if self._closing or resp_batch_id ~= self._current_batch_id then return end
        if self._slider and self._slider._dragging then return end
        local processed = processTile(tile, req_w, req_h)
        if processed and processed.bb then
            self:_rememberThumbAspect(processed.bb)
            if self._preview_tile and self._preview_tile.is_scaled and self._preview_tile.bb then
                pcall(function() self._preview_tile.bb:free() end)
            end
            self._preview_tile = processed
            if self._sw > self._sh then
                UIManager:setDirty(self, "ui", self.dimen)
            elseif self._preview_dimen then
                local pad = self.S(4)
                local safe_pr = Geom:new{
                    x = math.max(0, self._preview_dimen.x - pad),
                    y = math.max(0, self._preview_dimen.y - pad),
                    w = self._preview_dimen.w + (pad * 2),
                    h = self._preview_dimen.h + (pad * 2) + self.S(4),
                }
                UIManager:setDirty(self, "ui", safe_pr)
            end
        end
    end)
end

function ScrubberToc:_previewPage(page, is_dragging, explicit_toc_idx)
    if self._closing then return end
    
    self._cur_page = math.max(1, math.min(self._total_pages, page))
    if self._slider then self._slider.value = self._cur_page end

    if explicit_toc_idx then
        self._active_toc_idx = explicit_toc_idx
    elseif not self._active_toc_idx or (self._filtered_toc[self._active_toc_idx] and self._filtered_toc[self._active_toc_idx].page ~= self._cur_page) then
        self._active_toc_idx = self:_getChapterIndexForPage(self._cur_page)
    end
    
    if is_dragging then
        -- Liberar miniatura previa para que no parpadee la anterior
        if self._preview_tile then
            if self._preview_tile.is_scaled and self._preview_tile.bb then
                pcall(function() self._preview_tile.bb:free() end)
            end
            self._preview_tile = nil
        end

        -- Primer frame del arrastre: refrescamos tarjeta + barra juntas (un solo
        -- rectángulo continuo) para que la miniatura y su contorno se borren
        -- de la pantalla sin dejar la barra a medias. Los frames siguientes
        -- solo refrescan la barra.
        local region = self._bar_dimen or self.dimen
        if HIDE_CARD_WHILE_DRAGGING and not self._card_hidden and self._preview_dimen and self._bar_dimen then
            local top = math.max(0, math.min(self._preview_dimen.y, self._bar_dimen.y) - self.S(8))
            region = Geom:new{ x = 0, y = top, w = self._sw, h = self._sh - top }
            self._card_hidden = true
        end
        UIManager:setDirty(self, "fast", region)
        return
    else
        -- Al soltar: sincronizamos la lista de capítulos, seleccionamos el actual y pedimos la miniatura
        self._card_hidden = false
        self:_syncTocPageWithCurrentPage()

        self._drag_token = (self._drag_token or 0) + 1
        if not self._is_expanded or self._sw > self._sh then
            if self._preview_tile then
                if self._preview_tile.is_scaled and self._preview_tile.bb then
                    pcall(function() self._preview_tile.bb:free() end)
                end
                self._preview_tile = nil
            end
            self:_updatePreviewTile()
        end
        UIManager:setDirty(self, "ui", self.dimen)
    end
end

function ScrubberToc:_startRepeatAction(action_func)
    if self._closing then return end
    self._repeat_running = true

    local function repeat_step()
        if self._closing or not self._repeat_running then 
            self._repeat_timer = nil
            return 
        end
        action_func()
        self._repeat_timer = UIManager:scheduleIn(0.15, repeat_step)
    end

    self._repeat_timer = UIManager:scheduleIn(0.05, function()
        if self._closing or not self._repeat_running then
            self._repeat_timer = nil
            return
        end
        action_func()
        self._repeat_timer = UIManager:scheduleIn(0.4, repeat_step)
    end)
end

function ScrubberToc:_stopRepeatAction()
    self._repeat_running = false
    if self._repeat_timer then
        UIManager:unschedule(self._repeat_timer)
        self._repeat_timer = nil
    end
end

function ScrubberToc:_gotoPageDirectly(page)
    if self._closing then return end
    self._closing = true
    
    self:_stopRepeatAction()

    self._cur_page = math.max(1, math.min(self._total_pages, page))
    local target_page = self._cur_page
    local origin_page = self._origin_page

    if target_page ~= origin_page then
        -- Breadcrumb: la pagina desde la que salto queda guardada ya mismo
        if Breadcrumbs.isEnabled() then
            pcall(Breadcrumbs.push, self.ui, origin_page, self._total_pages)
        end
        Breadcrumbs.suppress = true
        pcall(function()
            if self.ui.link and self.ui.link.addCurrentLocationToStack then
                self.ui.link:addCurrentLocationToStack()
            end
        end)
        Breadcrumbs.suppress = false
    end

    local ui_ref = self.ui
    local parent_ref = self.parent_scrubber

    local UIManager = require("ui/uimanager")
    UIManager:close(self)
    
    if parent_ref then
        pcall(function()
            parent_ref._closing = true
            UIManager:close(parent_ref)
        end)
    end
    
    UIManager:setDirty(nil, "full")
    ui_ref:handleEvent(Event:new("GotoPage", target_page))
end

function ScrubberToc:_returnToGrid(page)
    if self._closing then return end
    
    if not self.parent_scrubber then
        self:_gotoPageDirectly(page)
        return
    end

    self._closing = true
    self:_stopRepeatAction()

    local parent_ref = self.parent_scrubber
    local UIManager = require("ui/uimanager")
    UIManager:close(self)
    
    pcall(function()
        parent_ref:_previewPage(page, false)
        UIManager:setDirty(nil, "full")
    end)
end

function ScrubberToc:_closeReturn()
    if self._closing then return end
    self._closing = true
    self:_stopRepeatAction()

    local parent = self.parent_scrubber
    local target_page = self.initial_page or self._origin_page
    local UIManager = require("ui/uimanager")
    UIManager:close(self)

    UIManager:nextTick(function()
        if parent and not parent._closing then
            parent:_previewPage(target_page, false)
            UIManager:setDirty(parent, "full", parent.dimen)
        else
            UIManager:setDirty(nil, "full")
        end
    end)
end

function ScrubberToc:_closeStay()
    if self._closing then return end
    self._closing = true
    self:_stopRepeatAction()

    local UIManager = require("ui/uimanager")
    UIManager:close(self)
    if self.parent_scrubber then
        self.parent_scrubber:_closeStay()
    else
        UIManager:setDirty(nil, "full")
    end
end

function ScrubberToc:_toggleShutter()
    if self._closing then return end
    local ui = self.ui
    local cur_page = self._cur_page
    local origin_page = self._origin_page
    local parent = self.parent_scrubber
    local next_expanded = not self._is_expanded
    local filt = self._filter_level
    local scale_val = self.ui_scale
    
    self._closing = true
    self:_stopRepeatAction()
    UIManager:close(self)
    
    UIManager:nextTick(function()
        local ScrubberTocMod = require("scrubber_toc")
        local new_toc = ScrubberTocMod:new{
            ui = ui,
            parent_scrubber = parent,
            initial_page = cur_page,
            initial_origin = origin_page,
            initial_expanded = next_expanded,
            initial_filter_level = filt,
            ui_scale = scale_val,
            is_rtl = self.is_rtl,
        }
        UIManager:show(new_toc)
        UIManager:setDirty(nil, "full")
    end)
end

function ScrubberToc:onClose()
    self:_closeReturn()
    return true
end

function ScrubberToc:paintTo(bb, x, y)
    if self._closing then return end
    local ok, err = pcall(function() self:_paintToImpl(bb, x, y) end)
    if not ok then
        logger.warn("scrubber_toc paintTo error:", err)
        -- Si el pintado falla a mitad de camino, la barra inferior nunca llega a
        -- pintarse y se ve lo que hay detrás (libro / grid). Dejamos al menos el
        -- fondo blanco y el borde para que no "desaparezca".
        local bd = self._bar_dimen
        if bd and not self._is_expanded and not (self._sw and self._sh and self._sw > self._sh) then
            bb:paintRect(bd.x, bd.y - self.S(3), bd.w, self.S(3), Blitbuffer.COLOR_WHITE)
            bb:paintRect(bd.x, bd.y, bd.w, bd.h, Blitbuffer.COLOR_WHITE)
            bb:paintRect(bd.x, bd.y, bd.w, self.S(3), Blitbuffer.COLOR_BLACK)
        end
    end
end

function ScrubberToc:_paintToImpl(bb, x, y)
    local sw, sh = self._sw, self._sh
    local S = self.S

    if sw > sh then
        local ok, TocLandscapeView = pcall(require, "toc_landscape_view")
        if ok and TocLandscapeView and TocLandscapeView.paint then
            TocLandscapeView.paint(self, bb)
            return
        end
    end

    local pd = self._top_panel_dimen
    local bd = self._bar_dimen
    local is_scrubbing = (self._slider and self._slider._dragging) or self._repeat_running
    
    local tab_radius = S(24)
    local b_thick = S(3)
    local shadow_offset = S(2)

    if not self._is_expanded then
        -- Solo se mezcla la transparencia en reposo; se omite durante el arrastre
        if not is_scrubbing then
            -- Arranca más arriba para cubrir las esquinas redondeadas (y la sombra) de la
            -- solapa; la solapa se pinta después, así que el tinte no tapa el ToC.
            local gap_y = math.max(0, pd.h - tab_radius - shadow_offset)
            local gap_h = bd.y - gap_y
            if gap_h > 0 and ok_hatch and Hatching and bb.hatchRect then
                Hatching.paint(bb, 0, gap_y, sw, gap_h)
            elseif gap_h > 0 and bb.blendRectRGB32 then
                local tint = Blitbuffer.ColorRGB32(255, 255, 255, 215)
                bb:blendRectRGB32(0, gap_y, sw, gap_h, tint)
            elseif gap_h > 0 then
                bb:paintRect(0, gap_y, sw, gap_h, Blitbuffer.COLOR_WHITE)
            end
        end

        -- Contorno blanco por debajo del borde negro, para separarlo del fondo punteado
        paintBottomRoundedTab(bb, 0, 0, sw, pd.h + S(4), tab_radius, Blitbuffer.COLOR_WHITE)
        -- Solapa redondeada normal
        paintBottomRoundedTab(bb, 0, 0, sw, pd.h, tab_radius, Blitbuffer.COLOR_BLACK)
        paintBottomRoundedTab(bb, b_thick, 0, sw - (b_thick * 2), pd.h - b_thick, math.max(1, tab_radius - b_thick), Blitbuffer.COLOR_WHITE)
    else
        -- Persiana expandida: la solapa llega hasta abajo de todo sin sombra exterior
        paintBottomRoundedTab(bb, 0, 0, sw, pd.h, tab_radius, Blitbuffer.COLOR_BLACK)
        paintBottomRoundedTab(bb, b_thick, 0, sw - (b_thick * 2), pd.h - b_thick, math.max(1, tab_radius - b_thick), Blitbuffer.COLOR_WHITE)
    end

    local head_pad_x = S(24)
    local current_py = self._title_y
    for _, tw in ipairs(self.tw_titles) do
        tw:paintTo(bb, head_pad_x, current_py)
        current_py = current_py + tw:getSize().h + S(2)
    end
    
    self.tw_author:paintTo(bb, head_pad_x, self._author_y)
    self.tw_author:paintTo(bb, head_pad_x + 1, self._author_y)
    self.tw_author:paintTo(bb, head_pad_x, self._author_y + 1)
    
    local is_moving_fast = (self._slider and self._slider._dragging) or self._repeat_running
    if not is_moving_fast then
        local ch_idx = self:_getActiveChapterIndex()
        if ch_idx and self._filtered_toc and self._filtered_toc[ch_idx] then
            local ch = self._filtered_toc[ch_idx]
            local flat_idx = 1
            for i, fch in ipairs(self._flat_toc) do
                if fch.page == ch.page and fch.title == ch.title then
                    flat_idx = i
                    break
                end
            end
            local cur_depth = ch.depth or 0
            local next_page = self._total_pages
            for j = flat_idx + 1, #self._flat_toc do
                local next_ch = self._flat_toc[j]
                if (next_ch.depth or 0) <= cur_depth then
                    next_page = next_ch.page
                    break
                end
            end
            local pages_len = math.max(0, next_page - ch.page)
            
            local stats = self.ui and self.ui.statistics
            if pages_len > 0 and stats and type(stats.getTimeForPages) == "function" then
                local time_str = stats:getTimeForPages(pages_len)
                if time_str and time_str ~= "" then
                    if not self._tw_time then
                        self._tw_time = TextWidget:new{ text = "", face = self.font_author, fgcolor = Blitbuffer.COLOR_DARK_GRAY }
                    end
                    self._tw_time.text = nil
                    self._tw_time:setText(time_str)
                    
                    local tsz = self._tw_time:getSize()
                    local tx = sw - head_pad_x - tsz.w
                    
                    local author_w = self.tw_author:getSize().w
                    if head_pad_x + author_w + S(16) > tx then
                        bb:paintRect(tx - S(8), self._author_y, tsz.w + S(8), tsz.h, Blitbuffer.COLOR_WHITE)
                    end
                    
                    self._tw_time:paintTo(bb, tx, self._author_y)
                    self._tw_time:paintTo(bb, tx + 1, self._author_y)
                    self._tw_time:paintTo(bb, tx, self._author_y + 1)
                end
            end
        end
    end

    bb:paintRect(S(16), self._divider_y, sw - S(32), S(1), Blitbuffer.COLOR_LIGHT_GRAY)

    local is_scrubbing = (self._slider and self._slider._dragging) or self._repeat_running

    local total_items = #self._filtered_toc
    local total_pages = math.max(1, math.ceil(total_items / self._items_per_page))
    if self._toc_page > total_pages then self._toc_page = total_pages end
    if self._toc_page < 1 then self._toc_page = 1 end

    local start_idx = (self._toc_page - 1) * self._items_per_page + 1
    local end_idx   = math.min(self._toc_page * self._items_per_page, total_items)
    
    local active_ch_idx = is_scrubbing and -1 or self:_getActiveChapterIndex()

    self._toc_rows = {}

    if total_items == 0 then
        if not self._tw_toc_empty then
            self._tw_toc_empty = TextWidget:new{ text = _("No chapters found"), face = self.font_item, fgcolor = Blitbuffer.COLOR_DARK_GRAY }
        end
        local esz = self._tw_toc_empty:getSize()
        self._tw_toc_empty:paintTo(bb, math.floor((sw - esz.w)/2), self._list_y + math.floor((self._list_avail_h - esz.h)/2))
    else
        local curr_y = self._list_y

        -- Plan del time left en la fila del capítulo de origen (si está en esta página del índice)
        local origin_idx = self:_getChapterIndexForPage(self._origin_page)
        local plan = nil
        if origin_idx >= start_idx and origin_idx <= end_idx then
            local och = self._filtered_toc[origin_idx]
            local depth = och.depth
            plan = self:_planOriginLabel(och, {
                title = (depth ~= 0 and depth ~= 1) and ("• " .. och.title) or och.title,
                bold = (origin_idx == active_ch_idx),
                pnum_str = _("Page") .. " " .. self:_chapterDispPage(och),
                x0 = (depth == 0) and S(12) or S(40),
                row_w = sw - S(24),
                pnum_pad = S(14), dot_gap = S(8), tail_gap = S(6), label_gap = S(14), stack_right = S(14),
            })
        end
        -- Si el cartel no entra en la línea, la fila de origen ocupa dos "slots". La cantidad de filas por
        -- página no cambia: en esa página los slots se achican un poco para que todo siga entrando.
        local slot_h = self._row_h
        if plan and plan.mode == "stack" then
            slot_h = math.min(self._row_h, math.floor(self._list_avail_h / ((end_idx - start_idx + 1) + 1)))
        end
        local line_h = slot_h - S(4)

        for i = start_idx, end_idx do
            local ch = self._filtered_toc[i]
            local is_active = (i == active_ch_idx)
            local is_stack_row = (plan ~= nil and plan.mode == "stack" and i == origin_idx)
            local this_slots_h = is_stack_row and (slot_h * 2) or slot_h
            local row_rect = Geom:new{ x = S(12), y = curr_y, w = sw - S(24), h = this_slots_h - S(4) }

            local is_origin_ch = (i == origin_idx)
            if is_active then
                paintRoundRect(bb, row_rect.x, row_rect.y, row_rect.w, row_rect.h, S(8), Blitbuffer.COLOR_BLACK)
            elseif is_origin_ch then
                -- Fila de origen: superficie gris en lugar de la línea divisoria (si además es la seleccionada manda el negro)
                paintRoundRect(bb, row_rect.x, row_rect.y, row_rect.w, row_rect.h, S(8), ORIGIN_ROW_BG)
            else
                bb:paintRect(row_rect.x + S(8), row_rect.y + row_rect.h + S(1), row_rect.w - S(16), 1, Blitbuffer.COLOR_LIGHT_GRAY)
            end

            local disp_p = nil
            local scrubber = self.parent_scrubber or self._scrubber_helper
            if scrubber and type(scrubber._getDisplayPageInfo) == "function" then
                local ok, dp = pcall(scrubber._getDisplayPageInfo, scrubber, ch.page)
                if ok and dp and tostring(dp) ~= "" then
                    disp_p = tostring(dp)
                end
            end
            disp_p = disp_p or tostring(ch.page)

            local pg_str = _("Page") .. " " .. disp_p
            
            if not self._tw_pnum_normal then
                self._tw_pnum_normal = TextWidget:new{ text = "", face = self.font_badge, fgcolor = Blitbuffer.COLOR_DARK_GRAY }
                self._tw_pnum_bold   = TextWidget:new{ text = "", face = self.font_badge, bold = true, fgcolor = Blitbuffer.COLOR_WHITE }
            end
            local tw_pnum = is_active and self._tw_pnum_bold or self._tw_pnum_normal
            tw_pnum.text = nil
            tw_pnum:setText(pg_str)
            
            local pnum_sz = tw_pnum:getSize()
            local pnum_x = row_rect.x + row_rect.w - pnum_sz.w - S(14)
            local pnum_y = row_rect.y + math.floor((row_rect.h - pnum_sz.h) / 2)   -- centrado en toda la fila (también si ocupa dos)
            tw_pnum:paintTo(bb, pnum_x, pnum_y)

            local ch_title_text = ch.title
            local ch_x = row_rect.x
            
            if ch.depth == 0 then
                ch_x = ch_x + S(12)
            elseif ch.depth == 1 then
                ch_x = ch_x + S(40)
            else
                ch_x = ch_x + S(40)
                ch_title_text = "• " .. ch_title_text
            end

            local dot_gap = S(8)
            local pnum_gap = S(14)   -- separación mínima entre el título (o el punto) y el "Page N"

            if is_origin_ch and not self._tw_origin_dot then
                self._tw_origin_dot = TextWidget:new{ text = "•", face = self.font_item, fgcolor = Blitbuffer.COLOR_DARK_GRAY }
            end

            local max_ch_w
            if is_origin_ch then
                -- El punto gris va después del título y no se pega al "Page N"
                max_ch_w = (pnum_x - pnum_gap) - ch_x - dot_gap - self._tw_origin_dot:getSize().w
            else
                max_ch_w = row_rect.w - pnum_sz.w - (ch_x - row_rect.x) - S(24)
            end
            
            if not self._tw_ch_normal then
                self._tw_ch_normal = TextWidget:new{ text = "", face = self.font_item, fgcolor = Blitbuffer.COLOR_BLACK, truncate_with_ellipsis = true }
                self._tw_ch_bold   = TextWidget:new{ text = "", face = self.font_item, bold = true, fgcolor = Blitbuffer.COLOR_WHITE, truncate_with_ellipsis = true }
            end
            local tw_ch = is_active and self._tw_ch_bold or self._tw_ch_normal

            local dot_color = is_active and Blitbuffer.COLOR_LIGHT_GRAY or Blitbuffer.COLOR_DARK_GRAY
            if is_origin_ch then self._tw_origin_dot.fgcolor = dot_color end

            if is_stack_row then
                -- Fila expandida: título en una o dos líneas, punto y time left (ver _planOriginLabel)
                self:_paintOriginStack(bb, plan, {
                    row_rect = row_rect, ch_x = ch_x, tw_title = tw_ch,
                    dot_widget = self._tw_origin_dot, dot_gap = dot_gap, tail_gap = S(6), color = dot_color,
                    paint_dot = function(x, y) self._tw_origin_dot:paintTo(bb, x, y) end,
                })
            else
                tw_ch.max_width = max_ch_w
                tw_ch.text = nil
                tw_ch:setText(ch_title_text)

                local ch_sz = tw_ch:getSize()
                local ch_y = row_rect.y + math.floor((line_h - ch_sz.h) / 2)
                tw_ch:paintTo(bb, ch_x, ch_y)

                if is_origin_ch then
                    local dot_y = row_rect.y + math.floor((line_h - self._tw_origin_dot:getSize().h) / 2)
                    self._tw_origin_dot:paintTo(bb, ch_x + ch_sz.w + dot_gap, dot_y)

                    -- Time left a la derecha del punto (solo si el plan es "inline")
                    local tw_left = plan and self:_getOriginLabelWidget(plan, dot_color)
                    if tw_left then
                        local lsz = tw_left:getSize()
                        local tx = ch_x + ch_sz.w + dot_gap + self._tw_origin_dot:getSize().w + S(6)
                        tw_left:paintTo(bb, tx, row_rect.y + math.floor((line_h - lsz.h) / 2))
                    end
                end
            end

            table.insert(self._toc_rows, { dimen = row_rect, index = i, page = ch.page })
            curr_y = curr_y + this_slots_h
        end
    end

    if total_pages > 1 then
        local dot_r = math.floor(S(2.5))
        if dot_r < 2 then dot_r = 2 end
        local natural_pitch = S(11)
        local min_pitch = 2 * dot_r + S(3)
        
        local right_reserved = sw - self._toggle_expand_dimen.x + S(8)
        local left_reserved = (self._has_multiple_levels and self._filter_dimen)
            and (self._filter_dimen.x + self._filter_dimen.w + S(8)) or S(24)
        local side_max = math.max(right_reserved, left_reserved)
        local budget = sw - (side_max * 2)
        local pitch = natural_pitch

        if total_pages > 1 then
            pitch = math.min(natural_pitch, (budget - 2 * dot_r) / (total_pages - 1))
        end

        local is_dots = (pitch >= min_pitch)
        local pill_widget
        if is_dots then
            pill_widget = GlimpsePill:new{
                padding_h = S(9), height = S(21), radius = S(8), stroke = S(2),
                bg_color = 0xFF,
                border_color = 0xFF,
                inner = GlimpseDots:new{ nb = total_pages, cur = self._toc_page, pitch = math.floor(pitch), dot_r = dot_r, height = S(10) }
            }
        else
            pill_widget = GlimpsePill:new{
                padding_h = S(9), height = S(21), radius = S(8), stroke = S(2),
                bg_color = 0xFF,
                border_color = 0xFF,
                inner = TextWidget:new{
                    text = self._toc_page .. " / " .. total_pages,
                    face = Font:getFace("cfont", S(11)),
                    bold = true,
                    fgcolor = Blitbuffer.COLOR_BLACK,
                }
            }
        end
        local pill_sz = pill_widget:getSize()
        local text_center = math.floor(sw / 2)
        local pill_x = text_center - math.floor(pill_sz.w/2)
        local pill_y = self._bot_internal_y + math.floor((self._bot_internal_h - pill_sz.h)/2)
        
        local r_max = math.floor(dot_r * 1.5)
        self._pill_dimen = Geom:new{ x = pill_x, y = pill_y, w = pill_sz.w, h = pill_sz.h }
        self._pill_info = { is_dots = is_dots, nb = total_pages, pitch = pitch, r_max = r_max, pad_h = S(9) }
        
        pill_widget:paintTo(bb, pill_x, pill_y)
        pill_widget:free()
    else
        self._pill_dimen = nil
    end
    
    if self._has_multiple_levels and self._filter_dimen then
        local fd = self._filter_dimen
        local is_pressed = (self._pressed_btn == "filter")
        
        local current_wifi
        if self._filter_level == 0 then current_wifi = self.icon_wifi_0
        elseif self._filter_level == 1 then current_wifi = self.icon_wifi_1
        else current_wifi = self.icon_wifi_2 end

        local ic_sz = current_wifi:getSize()
        local ix = fd.x + math.floor((fd.w - ic_sz.w) / 2)
        local iy = fd.y + math.floor((fd.h - ic_sz.h) / 2) - S(6) 

        if is_pressed then
            current_wifi.fgcolor = Blitbuffer.COLOR_GRAY
            current_wifi:paintTo(bb, ix, iy)
            current_wifi.fgcolor = Blitbuffer.COLOR_BLACK
        else
            current_wifi:paintTo(bb, ix, iy)
        end
    end

    -- Botón de la Persiana (Expandir / Contraer)
    if self._toggle_expand_dimen then
        local ed = self._toggle_expand_dimen
        local icon_exp = self._is_expanded and self.icon_chevron_up or self.icon_chevron_down
        local icon_exp_inv = self._is_expanded and self.icon_chevron_up_inv or self.icon_chevron_down_inv
        local esz = icon_exp:getSize()
        local ex = ed.x + math.floor((ed.w - esz.w) / 2)
        local ey = ed.y + math.floor((ed.h - esz.h) / 2)

        if self._pressed_btn == "toggle_expand" then
            paintRoundRect(bb, ed.x, ed.y, ed.w, ed.h, S(12), Blitbuffer.COLOR_BLACK)
            icon_exp_inv:paintTo(bb, ex, ey)
        else
            icon_exp:paintTo(bb, ex, ey)
        end
    end

    -- Botón Cerrar (✕)
    local x_sz = self.tw_x:getSize()
    local cx = self._close_dimen.x + math.floor((self._close_dimen.w - x_sz.w) / 2)
    local cy = self._close_dimen.y + math.floor((self._close_dimen.h - x_sz.h) / 2)
    
    if self._pressed_btn == "x" then
        paintRoundRect(bb, self._close_dimen.x, self._close_dimen.y, self._close_dimen.w, self._close_dimen.h, S(12), Blitbuffer.COLOR_BLACK)
        -- El SVG tiene el trazo en negro fijo (la version "_inv" tambien salia negra y desaparecia sobre el fondo negro):
        -- se pinta blanco el recuadro del icono, se dibuja la X negra y se invierte => fondo negro + X blanca
        bb:paintRect(cx, cy, x_sz.w, x_sz.h, Blitbuffer.COLOR_WHITE)
        self.tw_x:paintTo(bb, cx, cy)
        bb:invertRect(cx, cy, x_sz.w, x_sz.h)
    else
        self.tw_x:paintTo(bb, cx, cy)
    end

    -- =========================================================================
    -- 2. BARRA INFERIOR Y PREVIEW (Solo visibles cuando la persiana está arriba)
    -- =========================================================================
    if not self._is_expanded then
        -- Linea blanca (mismo grosor que la negra) justo encima del borde: separa la barra del fondo
        bb:paintRect(bd.x, bd.y - S(3), bd.w, S(3), Blitbuffer.COLOR_WHITE)
        bb:paintRect(bd.x, bd.y, bd.w, bd.h, Blitbuffer.COLOR_WHITE)
        bb:paintRect(bd.x, bd.y, bd.w, S(3), Blitbuffer.COLOR_BLACK)

        -- Conteo de marcadores, destacados y páginas del capítulo activo
        local ch_idx = self:_getActiveChapterIndex()
        local bm_cnt, hl_cnt = 0, 0
        local start_page, end_page
        if ch_idx and self._filtered_toc and self._filtered_toc[ch_idx] then
            local ch = self._filtered_toc[ch_idx]
            local flat_idx = 1
            for i, fch in ipairs(self._flat_toc) do
                if fch.page == ch.page and fch.title == ch.title then flat_idx = i; break end
            end
            local cur_depth = ch.depth or 0
            end_page = self._total_pages
            for j = flat_idx + 1, #self._flat_toc do
                local next_ch = self._flat_toc[j]
                if (next_ch.depth or 0) <= cur_depth then
                    end_page = next_ch.page - 1
                    break
                end
            end
            start_page = ch.page
            if end_page < start_page then end_page = start_page end

            local raw_anns = (self.ui and self.ui.annotation and self.ui.annotation.annotations) or {}
            local doc = self.ui and self.ui.document
            local function getPage(item)
                if not item or type(item) ~= "table" then return nil end
                if item.pageno and tonumber(item.pageno) then return tonumber(item.pageno) end
                if item.page and tonumber(item.page) then return tonumber(item.page) end
                if item.pos0 and doc and doc.getPageFromXPointer then
                    local ok, p = pcall(function() return doc:getPageFromXPointer(item.pos0) end)
                    if ok and p then return tonumber(p) end
                end
                return nil
            end

            -- 1. Resaltados / Notas de texto (Highlights)
            local scrubber_source = self.parent_scrubber or self._scrubber_helper

            -- 1. Resaltados / Notas de texto (Highlights)
            if scrubber_source and scrubber_source._cached_hl then
                for _, it in ipairs(scrubber_source._cached_hl) do
                    local p = it.page or (it.pos0 and doc and doc.getPageFromXPointer and pcall(function() return doc:getPageFromXPointer(it.pos0) end))
                    p = tonumber(p)
                    if p and p >= start_page and p <= end_page then
                        hl_cnt = hl_cnt + 1
                    end
                end
            else
                local anns_list = raw_anns
                if type(anns_list) == "table" then
                    for _, it in pairs(anns_list) do
                        if type(it) == "table" then
                            local is_bookmark = (it.type == "bookmark" or it.is_bookmark == true or (not it.text and not it.drawer and not it.highlight))
                            if not is_bookmark then
                                local p = getPage(it)
                                if p and p >= start_page and p <= end_page then
                                    hl_cnt = hl_cnt + 1
                                end
                            end
                        end
                    end
                end
            end

            -- 2. Marcadores de página (Bookmarks)
            local bms_seen = {}
            local function check_and_add_bm(p)
                p = tonumber(p)
                if p and p >= start_page and p <= end_page and not bms_seen[p] then
                    bms_seen[p] = true
                    bm_cnt = bm_cnt + 1
                end
            end

            if scrubber_source and scrubber_source._getAllBookmarks then
                local all_b = scrubber_source:_getAllBookmarks()
                if type(all_b) == "table" then
                    for _, bp in ipairs(all_b) do
                        check_and_add_bm(bp)
                    end
                end
            end

            -- Fallback si el scrubber_helper no devolvió bookmarks
            if bm_cnt == 0 then
                local ui = self.ui
                if ui and ui.bookmark then
                    if type(ui.bookmark.getBookmarks) == "function" then
                        local ok_bms, bms = pcall(ui.bookmark.getBookmarks, ui.bookmark)
                        if ok_bms and type(bms) == "table" then
                            for _, b in ipairs(bms) do
                                check_and_add_bm(b.page or b.pageno or getPage(b))
                            end
                        end
                    end
                    local raw_bms = ui.bookmark._bookmarks or ui.bookmark.bookmarks
                    if type(raw_bms) == "table" then
                        for k, v in pairs(raw_bms) do
                            local p = type(v) == "table" and (v.page or v.pageno or getPage(v)) or tonumber(k)
                            check_and_add_bm(p)
                        end
                    end
                end

                if ui and ui.doc_settings then
                    local saved_bms = ui.doc_settings:readSetting("bookmarks")
                    if type(saved_bms) == "table" then
                        for k, v in pairs(saved_bms) do
                            local p = type(v) == "table" and (v.page or v.pageno or getPage(v)) or tonumber(k)
                            check_and_add_bm(p)
                        end
                    end
                end

                if ui and ui.doc_props and type(ui.doc_props.bookmarks) == "table" then
                    for k, v in pairs(ui.doc_props.bookmarks) do
                        local p = type(v) == "table" and (v.page or v.pageno or getPage(v)) or tonumber(k)
                        check_and_add_bm(p)
                    end
                end
            end
        end

        -- Cálculo jerárquico de páginas del capítulo (incluye subcapítulos y respeta pagemap)
        local ch_pages = 0
        if start_page and end_page then
            local ui = self.ui
            if ui and ui.pagemap and type(ui.pagemap.wantsPageLabels) == "function" and ui.pagemap:wantsPageLabels() and ui.toc and type(ui.toc.getPagePagemapIndex) == "function" then
                local p_start = ui.toc:getPagePagemapIndex(start_page)
                local p_end = ui.toc:getPagePagemapIndex(end_page + 1) or ui.toc:getPagePagemapIndex(end_page)
                if p_start and p_end and p_end >= p_start then
                    ch_pages = (p_end - p_start)
                    if ch_pages == 0 then ch_pages = 1 end
                end
            end
            if ch_pages == 0 then
                ch_pages = math.max(1, end_page - start_page + 1)
            end
        else
            ch_pages = 0
        end

        local lvl1_cy = (self._lvl1_y or (bd.y + S(8))) + math.floor((self._lvl1_h or S(40)) / 2)
        local icon_gap = S(6)
        local pair_gap = S(16)
        local c1 = math.floor(sw * 0.20)
        local c2 = math.floor(sw * 0.80)

        -- Nivel 1 Izquierda: [book-open-text.svg] (Solo ícono al arrastrar, número al soltar)
        if self.icon_stat_pages and self._tw_stat_pages_cnt then
            local isz = self.icon_stat_pages:getSize()
            if is_scrubbing or ch_pages <= 0 then
                local lx = c1 - math.floor(isz.w / 2)
                self.icon_stat_pages:paintTo(bb, lx, lvl1_cy - math.floor(isz.h / 2))
            else
                self._tw_stat_pages_cnt:setText(tostring(ch_pages))
                self._tw_stat_pages_cnt.fgcolor = Blitbuffer.COLOR_BLACK

                local tsz = self._tw_stat_pages_cnt:getSize()
                local total_left_w = isz.w + icon_gap + tsz.w
                local lx = c1 - math.floor(total_left_w / 2)

                self.icon_stat_pages:paintTo(bb, lx, lvl1_cy - math.floor(isz.h / 2))
                self._tw_stat_pages_cnt:paintTo(bb, lx + isz.w + icon_gap, lvl1_cy - math.floor(tsz.h / 2))
            end
        end

        -- Nivel 1 Derecha: [Marcadores] y [Destacados] agrupados juntos
        local bm_w, hl_w = 0, 0
        local bm_isz, bm_tsz
        local hl_isz, hl_tsz

        if self.icon_stat_bm and self._tw_stat_bm_cnt then
            self._tw_stat_bm_cnt:setText(tostring(bm_cnt))
            self._tw_stat_bm_cnt.fgcolor = (bm_cnt > 0) and Blitbuffer.COLOR_BLACK or Blitbuffer.COLOR_DARK_GRAY
            bm_isz = self.icon_stat_bm:getSize()
            bm_tsz = self._tw_stat_bm_cnt:getSize()
            bm_w = bm_isz.w + icon_gap + bm_tsz.w
        end

        if self.icon_stat_hl and self._tw_stat_hl_cnt then
            self._tw_stat_hl_cnt:setText(tostring(hl_cnt))
            self._tw_stat_hl_cnt.fgcolor = (hl_cnt > 0) and Blitbuffer.COLOR_BLACK or Blitbuffer.COLOR_DARK_GRAY
            hl_isz = self.icon_stat_hl:getSize()
            hl_tsz = self._tw_stat_hl_cnt:getSize()
            hl_w = hl_isz.w + icon_gap + hl_tsz.w
        end

        local total_right_w = bm_w + ((bm_w > 0 and hl_w > 0) and pair_gap or 0) + hl_w
        local cur_rx = c2 - math.floor(total_right_w / 2)

        if bm_isz and bm_tsz then
            self.icon_stat_bm:paintTo(bb, cur_rx, lvl1_cy - math.floor(bm_isz.h / 2))
            self._tw_stat_bm_cnt:paintTo(bb, cur_rx + bm_isz.w + icon_gap, lvl1_cy - math.floor(bm_tsz.h / 2))
            cur_rx = cur_rx + bm_w + pair_gap
        end

        if hl_isz and hl_tsz then
            self.icon_stat_hl:paintTo(bb, cur_rx, lvl1_cy - math.floor(hl_isz.h / 2))
            self._tw_stat_hl_cnt:paintTo(bb, cur_rx + hl_isz.w + icon_gap, lvl1_cy - math.floor(hl_tsz.h / 2))
        end

        local bloom_toc = S(4)
        local rad_toc = S(10)

        if self._toc_page > 1 then
            local asz_f = self.icon_toc_first:getSize()
            local f_x = self._first_toc_dimen.x + math.floor((self._first_toc_dimen.w - asz_f.w)/2)
            local f_y = self._first_toc_dimen.y + math.floor((self._first_toc_dimen.h - asz_f.h)/2)
            if self._pressed_btn == "first_toc" then 
                local d = self._first_toc_dimen
                paintRoundRect(bb, d.x - bloom_toc, d.y - bloom_toc, d.w + bloom_toc*2, d.h + bloom_toc*2, rad_toc, Blitbuffer.COLOR_BLACK)
                self.icon_toc_first_inv:paintTo(bb, f_x, f_y)
            else
                self.icon_toc_first:paintTo(bb, f_x, f_y)
            end

            local asz_p = self.icon_toc_prev:getSize()
            local p_x = self._prev_toc_dimen.x + math.floor((self._prev_toc_dimen.w - asz_p.w)/2)
            local p_y = self._prev_toc_dimen.y + math.floor((self._prev_toc_dimen.h - asz_p.h)/2)
            if self._pressed_btn == "prev_toc" then 
                local d = self._prev_toc_dimen
                paintRoundRect(bb, d.x - bloom_toc, d.y - bloom_toc, d.w + bloom_toc*2, d.h + bloom_toc*2, rad_toc, Blitbuffer.COLOR_BLACK)
                self.icon_toc_prev_inv:paintTo(bb, p_x, p_y)
            else
                self.icon_toc_prev:paintTo(bb, p_x, p_y)
            end
        end

        if self._toc_page < total_pages then
            local asz_n = self.icon_toc_next:getSize()
            local n_x = self._next_toc_dimen.x + math.floor((self._next_toc_dimen.w - asz_n.w)/2)
            local n_y = self._next_toc_dimen.y + math.floor((self._next_toc_dimen.h - asz_n.h)/2)
            if self._pressed_btn == "next_toc" then 
                local d = self._next_toc_dimen
                paintRoundRect(bb, d.x - bloom_toc, d.y - bloom_toc, d.w + bloom_toc*2, d.h + bloom_toc*2, rad_toc, Blitbuffer.COLOR_BLACK)
                self.icon_toc_next_inv:paintTo(bb, n_x, n_y)
            else
                self.icon_toc_next:paintTo(bb, n_x, n_y)
            end

            local asz_l = self.icon_toc_last:getSize()
            local l_x = self._last_toc_dimen.x + math.floor((self._last_toc_dimen.w - asz_l.w)/2)
            local l_y = self._last_toc_dimen.y + math.floor((self._last_toc_dimen.h - asz_l.h)/2)
            if self._pressed_btn == "last_toc" then 
                local d = self._last_toc_dimen
                paintRoundRect(bb, d.x - bloom_toc, d.y - bloom_toc, d.w + bloom_toc*2, d.h + bloom_toc*2, rad_toc, Blitbuffer.COLOR_BLACK)
                self.icon_toc_last_inv:paintTo(bb, l_x, l_y)
            else
                self.icon_toc_last:paintTo(bb, l_x, l_y)
            end
        end

        self._slider.value = self._cur_page
        self._slider:paintTo(bb, self._slider_x, self.slider_y_pos)

        local pr = self._preview_dimen
        local pr_b_thick = S(4)
        local pr_radius = S(10)
        local inner_r = math.max(1, pr_radius - pr_b_thick)

        -- Recordar las dimensiones exactas de la página para que la tarjeta en blanco mantenga el tamaño
        if self._preview_tile and self._preview_tile.bb then
            self._cached_thumb_w = self._preview_tile.bb:getWidth()
            self._cached_thumb_h = self._preview_tile.bb:getHeight()
        end

        local inner_w = self._cached_thumb_w or self._thumb_req_w
        local inner_h = self._cached_thumb_h or self._thumb_req_h

        local pr_w = inner_w + (pr_b_thick * 2)
        local pr_h = inner_h + (pr_b_thick * 2)
        local pr_x = math.floor((sw - pr_w) / 2)
        local pr_y = self.slider_y_pos - pr_h - S(4)
        self._preview_dimen = Geom:new{ x = pr_x, y = pr_y, w = pr_w, h = pr_h }

        local slider_dragging = HIDE_CARD_WHILE_DRAGGING and self._slider and self._slider._dragging

        local ox = pr_x + pr_b_thick
        local oy = pr_y + pr_b_thick

        if slider_dragging then
            -- Arrastrando el knob: no se pinta nada (ni sombra, ni contorno, ni página).
            -- Reaparece sola al soltar, cuando _previewPage(..., false) pide el refresh.
        else
            paintRoundRect(bb, pr_x, pr_y + S(3), pr_w, pr_h, pr_radius, Blitbuffer.COLOR_DARK_GRAY)
            paintRoundRect(bb, pr_x, pr_y, pr_w, pr_h, pr_radius, Blitbuffer.COLOR_BLACK)
        end

        if slider_dragging then
            -- nada
        elseif is_scrubbing then
            -- Durante el arrastre: marco blanco liso sin números
            paintRoundRect(bb, ox, oy, inner_w, inner_h, inner_r, Blitbuffer.COLOR_WHITE)
        elseif self._preview_tile and self._preview_tile.bb then
            bb:paintRect(ox, oy, inner_w, inner_h, Blitbuffer.COLOR_WHITE)
            bb:blitFrom(self._preview_tile.bb, ox, oy, 0, 0, inner_w, inner_h)

            -- Fundido curvo: recorta las 4 esquinas cuadradas integrándolas al marco
            for j = 0, inner_r - 1 do
                local arc = math.ceil(math.sqrt(inner_r * inner_r - (inner_r - j - 0.5) * (inner_r - j - 0.5)))
                local clen = inner_r - arc
                if clen > 0 then
                    bb:paintRect(ox, oy + j, clen, 1, Blitbuffer.COLOR_BLACK)
                    bb:paintRect(ox + inner_w - clen, oy + j, clen, 1, Blitbuffer.COLOR_BLACK)
                    bb:paintRect(ox, oy + inner_h - 1 - j, clen, 1, Blitbuffer.COLOR_BLACK)
                    bb:paintRect(ox + inner_w - clen, oy + inner_h - 1 - j, clen, 1, Blitbuffer.COLOR_BLACK)
                end
            end
        else
            paintRoundRect(bb, ox, oy, inner_w, inner_h, inner_r, Blitbuffer.COLOR_WHITE)
            bb:paintRect(pr_x + math.floor(pr_w / 2) - 1, pr_y + math.floor(pr_h / 2) - 1, 2, 2, Blitbuffer.COLOR_GRAY)
        end
    end
end

function ScrubberToc:_flashAndDo(btn_id, rect, action_func)
    if self._closing then return end
    self._pressed_btn = btn_id
    UIManager:setDirty(self, "ui", rect)
    UIManager:scheduleIn(0.05, function()
        self._pressed_btn = nil
        action_func()
    end)
end

function ScrubberToc:onHold(arg1, arg2)
    local ges = arg2 or arg1
    if self._closing then return true end

    if not self._is_expanded then
        if self._sw <= self._sh and self._preview_dimen and ges.pos:intersectWith(self._preview_dimen) then
            local target_page = self._cur_page
            self:_flashAndDo("hold_preview", self._preview_dimen, function()
                self:_gotoPageDirectly(target_page)
            end)
            return true
        elseif self._sw > self._sh and self._lnd_left_dimen and ges.pos:intersectWith(self._lnd_left_dimen) then
            local target_page = self._cur_page
            self:_flashAndDo("hold_preview_lnd", self._lnd_left_dimen, function()
                self:_gotoPageDirectly(target_page)
            end)
            return true
        end
    end

    if self._toc_rows then
        for _, row in ipairs(self._toc_rows) do
            if ges.pos:intersectWith(row.dimen) then
                local target_page = row.page
                self:_flashAndDo("hold_row_" .. tostring(target_page), row.dimen, function()
                    self:_gotoPageDirectly(target_page)
                end)
                return true
            end
        end
    end

    -- Botones de capítulo eliminados en ToC

    return true
end

function ScrubberToc:onTap(arg1, arg2)
    local ges = arg2 or arg1
    if self._closing then return true end

    self:_stopRepeatAction()
    if self._slider then self._slider._dragging = false end

    -- Botón Cerrar (✕)
    if self._close_dimen and ges.pos:intersectWith(self._close_dimen) then
        self:_flashAndDo("x", self._close_dimen, function() 
            self:_closeReturn()
        end)
        return true
    end

    -- Botón de la Persiana (Expandir / Contraer)
    if self._toggle_expand_dimen and ges.pos:intersectWith(self._toggle_expand_dimen) then
        self:_toggleShutter()
        return true
    end

    -- Botón Filtro Subcapítulos
    if self._filter_dimen and ges.pos:intersectWith(self._filter_dimen) then
        if self._has_multiple_levels then
            self:_flashAndDo("filter", self._filter_dimen, function()
                local toggle_limit = (self._max_toc_depth == 1) and 2 or 3
                self._filter_level = (self._filter_level + 1) % toggle_limit
                
                self.refreshFilter()
                if self._sw > self._sh then
                    UIManager:setDirty(self, "ui", self.dimen)
                else
                    UIManager:setDirty(self, "ui", self._top_panel_dimen)
                end
            end)
        end
        return true
    end

    -- Solo procesar toque en miniatura si la persiana NO está expandida a pantalla completa
    if not self._is_expanded then
        if self._sw <= self._sh and self._preview_dimen and ges.pos:intersectWith(self._preview_dimen) then
            self:_returnToGrid(self._cur_page)
            return true
        elseif self._sw > self._sh and self._lnd_left_dimen and ges.pos:intersectWith(self._lnd_left_dimen) then
            self:_returnToGrid(self._cur_page)
            return true
        end
    end

    if not self._is_expanded and self._first_toc_dimen and ges.pos:intersectWith(self._first_toc_dimen) then
        if self._toc_page > 1 then
            self:_flashAndDo("first_toc", self._first_toc_dimen, function()
                self._toc_page = 1
                UIManager:setDirty(self, "ui", self.dimen)
            end)
        end
        return true
    end

    if not self._is_expanded and self._prev_toc_dimen and ges.pos:intersectWith(self._prev_toc_dimen) then
        if self._toc_page > 1 then
            self:_flashAndDo("prev_toc", self._prev_toc_dimen, function()
                self._toc_page = self._toc_page - 1
                UIManager:setDirty(self, "ui", self.dimen)
            end)
        end
        return true
    end

    if not self._is_expanded and self._next_toc_dimen and ges.pos:intersectWith(self._next_toc_dimen) then
        local total_pages = math.max(1, math.ceil(#self._filtered_toc / (self._items_per_page or 6)))
        if self._toc_page < total_pages then
            self:_flashAndDo("next_toc", self._next_toc_dimen, function()
                self._toc_page = self._toc_page + 1
                UIManager:setDirty(self, "ui", self.dimen)
            end)
        end
        return true
    end

    if not self._is_expanded and self._last_toc_dimen and ges.pos:intersectWith(self._last_toc_dimen) then
        local total_pages = math.max(1, math.ceil(#self._filtered_toc / (self._items_per_page or 6)))
        if self._toc_page < total_pages then
            self:_flashAndDo("last_toc", self._last_toc_dimen, function()
                self._toc_page = total_pages
                UIManager:setDirty(self, "ui", self.dimen)
            end)
        end
        return true
    end

    -- Botón volver al origen (Landscape barra inferior)
    if self._grid_back_dimen and ges.pos:intersectWith(self._grid_back_dimen) then
        self:_flashAndDo("grid_back", self._grid_back_dimen, function()
            self:_previewPage(self._origin_page, false)
        end)
        return true
    end

    if self._pill_dimen and ges.pos:intersectWith(self._pill_dimen) then
        if self._pill_info and self._pill_info.is_dots then
            local rel_x = ges.pos.x - self._pill_dimen.x - self._pill_info.pad_h - self._pill_info.r_max
            local idx = math.floor(rel_x / self._pill_info.pitch + 0.5) + 1
            idx = math.max(1, math.min(self._pill_info.nb, idx))
            
            if idx ~= self._toc_page then
                self._toc_page = idx
                UIManager:setDirty(self, "ui", self.dimen)
            end
        end
        return true
    end

    if self._toc_rows then
        for _, row in ipairs(self._toc_rows) do
            if ges.pos:intersectWith(row.dimen) then
                local active_idx = self:_getActiveChapterIndex()
                if active_idx == row.index then
                    -- Si toca la fila que YA está activa/seleccionada, abre la página
                    self:_returnToGrid(row.page)
                else
                    -- Cambia de selección activa (incluso si comparten la misma página)
                    self._active_toc_idx = row.index
                    self:_previewPage(row.page, false, row.index)
                end
                return true
            end
        end
    end

    -- Delegar toques a la barra inferior (incluyendo slider y botones apaisados)
    if not self._is_expanded and self._bar_dimen and ges.pos:intersectWith(self._bar_dimen) then
        if self._slider and self._slider:handleTap(ges) then return true end
        
        if self._sw > self._sh then
            if self._first_toc_dimen and ges.pos:intersectWith(self._first_toc_dimen) then
                if self._toc_page > 1 then
                    self:_flashAndDo("first_toc", self._first_toc_dimen, function()
                        self._toc_page = 1
                        UIManager:setDirty(self, "ui", self.dimen)
                    end)
                end
                return true
            end
            if self._prev_toc_dimen and ges.pos:intersectWith(self._prev_toc_dimen) then
                if self._toc_page > 1 then
                    self:_flashAndDo("prev_toc", self._prev_toc_dimen, function()
                        self._toc_page = self._toc_page - 1
                        UIManager:setDirty(self, "ui", self.dimen)
                    end)
                end
                return true
            end
            local total_pages = math.max(1, math.ceil(#self._filtered_toc / (self._items_per_page or 6)))
            if self._next_toc_dimen and ges.pos:intersectWith(self._next_toc_dimen) then
                if self._toc_page < total_pages then
                    self:_flashAndDo("next_toc", self._next_toc_dimen, function()
                        self._toc_page = self._toc_page + 1
                        UIManager:setDirty(self, "ui", self.dimen)
                    end)
                end
                return true
            end
            if self._last_toc_dimen and ges.pos:intersectWith(self._last_toc_dimen) then
                if self._toc_page < total_pages then
                    self:_flashAndDo("last_toc", self._last_toc_dimen, function()
                        self._toc_page = total_pages
                        UIManager:setDirty(self, "ui", self.dimen)
                    end)
                end
                return true
            end
        end
        return true
    end

    -- Cierre automático si se toca el área central de la pantalla (fuera de controles)
    if not self._is_expanded and self._top_panel_dimen and self._bar_dimen then
        local in_dead_zone = false
        if self._sw > self._sh then
            -- Landscape: entre panel top y list/preview
            in_dead_zone = (ges.pos.y > self._top_panel_dimen.h and ges.pos.y < self._bar_dimen.y)
            if in_dead_zone and self._lnd_left_dimen and ges.pos:intersectWith(self._lnd_left_dimen) then in_dead_zone = false end
            if in_dead_zone and self._lnd_right_dimen and ges.pos:intersectWith(self._lnd_right_dimen) then in_dead_zone = false end
        else
            -- Portrait: entre panel top y barra inferior
            in_dead_zone = (ges.pos.y > self._top_panel_dimen.h and ges.pos.y < self._bar_dimen.y)
            if in_dead_zone and self._preview_dimen and ges.pos:intersectWith(self._preview_dimen) then in_dead_zone = false end
        end

        if in_dead_zone then
            self:_closeReturn()
            return true
        end
    end

    return true
end

function ScrubberToc:onPan(arg1, arg2)
    local ges = arg2 or arg1
    if self._closing or self._is_expanded then return true end
    
    local on_bar = (self._slider and self._slider._dragging)
        or (self._bar_dimen and ges.pos and (ges.pos.y >= self._bar_dimen.y - self.S(15)))

    if on_bar and self._slider and self._slider:handlePan(ges) then
        if self._slider._dragging then
            self:_previewPage(self._slider.value, true)
        end
        return true
    end
    return true
end

function ScrubberToc:onPanRelease(arg1, arg2)
    local ges = arg2 or arg1
    if self._closing or self._is_expanded then return true end
    
    local was_dragging = self._slider and self._slider._dragging
    if was_dragging then
        pcall(function() self._slider:handlePanRelease(ges) end)
        self._slider._dragging = false
        self:_previewPage(self._slider.value, false)
        return true
    end
    return true
end

function ScrubberToc:onSwipe(arg1, arg2)
    local ges = arg2 or arg1
    if self._closing then return true end
    
    if self._slider and self._slider._dragging then
        pcall(function() self._slider:handlePanRelease(ges) end)
        self._slider._dragging = false
        self:_previewPage(self._slider.value, false)
        return true 
    end

    local on_bar = self._bar_dimen and ges.pos and (ges.pos.y >= self._bar_dimen.y - self.S(15))
    if on_bar then
        if self._slider and self._slider.handleSwipe and self._slider:handleSwipe(ges) then
            self:_previewPage(self._slider.value, false)
        end
        return true
    end

    local total_pages = math.max(1, math.ceil(#self._filtered_toc / (self._items_per_page or 6)))

    if ges.direction == "west" then
        if self._toc_page < total_pages then
            self._toc_page = self._toc_page + 1
            UIManager:setDirty(self, "ui", self.dimen)
            return true
        end
    elseif ges.direction == "east" then
        if self._toc_page > 1 then
            self._toc_page = self._toc_page - 1
            UIManager:setDirty(self, "ui", self.dimen)
            return true
        end
    elseif ges.direction == "south" then
        self:_closeReturn()
        return true
    end
    return false
end

function ScrubberToc:onRelease(arg1, arg2)
    local ges = arg2 or arg1
    
    local was_repeating = self._repeat_running
    self:_stopRepeatAction()
    
    if self._closing then return true end

    if self._repeat_running_id or was_repeating then
        self._repeat_running_id = nil
        if not self._is_expanded then
            self:_updatePreviewTile() 
        end
        UIManager:setDirty(self, "ui", self.dimen)
    end

    if self._slider and self._slider._dragging then
        pcall(function() self._slider:handlePanRelease(ges) end)
        self._slider._dragging = false
        self:_previewPage(self._slider.value, false)
        return true
    end
    return true
end

function ScrubberToc:onHoldRelease(arg1, arg2)
    return self:onRelease(arg1, arg2)
end

function ScrubberToc:onCloseWidget()
    self._closing = true
    self:_stopRepeatAction()

    if self._scrubber_helper and self._scrubber_helper.free then
        pcall(function() self._scrubber_helper:free() end)
    end
    self._scrubber_helper = nil

    if self._preview_tile and self._preview_tile.is_scaled and self._preview_tile.bb then
        pcall(function() self._preview_tile.bb:free() end)
    end
    self._preview_tile = nil

    if self._swipe_pushed then
        self._swipe_pushed = false
        require("scrubber_state").popNoSwipe(Device, Screen)
    end

    local widgets_to_free = { 
        self._tw_toc_empty, self._tw_pnum_normal, self._tw_pnum_bold,
        self._tw_ch_normal, self._tw_ch_bold,
        self.tw_author, self._tw_time, self._tw_origin_dot,
        self.icon_stat_bm, self.icon_stat_hl, self.icon_stat_pages,
        self._tw_stat_bm_cnt, self._tw_stat_hl_cnt, self._tw_stat_pages_cnt,
        self._slider,
        self.icon_wifi_0, self.icon_wifi_1, self.icon_wifi_2,
        self.icon_ch_prev, self.icon_ch_prev_inv,
        self.icon_ch_next, self.icon_ch_next_inv,
        self.icon_toc_first, self.icon_toc_first_inv,
        self.icon_toc_prev, self.icon_toc_prev_inv,
        self.icon_toc_next, self.icon_toc_next_inv,
        self.icon_toc_last, self.icon_toc_last_inv,
        self.icon_chevron_down, self.icon_chevron_down_inv,
        self.icon_chevron_up, self.icon_chevron_up_inv,
        self.tw_x, self.tw_x_inv
    }
    
    if self.tw_titles then
        for _, tw in ipairs(self.tw_titles) do
            if tw and tw.free then pcall(function() tw:free() end) end
        end
    end
    
    -- Aparte de la lista: si es nil (el time left no se mostró) ipairs cortaría la liberación del resto
    if self._tw_origin_time and self._tw_origin_time.free then pcall(function() self._tw_origin_time:free() end) end
    self._tw_origin_time = nil
    for _, w in ipairs(widgets_to_free) do
        if w and w.free then pcall(function() w:free() end) end
    end
end

function ScrubberToc:onPrevPage()
    if self._closing then return true end
    self:_previewPage(math.max(1, self._cur_page - 1), false)
    return true
end

function ScrubberToc:onNextPage()
    if self._closing then return true end
    self:_previewPage(math.min(self._total_pages, self._cur_page + 1), false)
    return true
end

function ScrubberToc:onPrevChapterKey()
    if self._closing then return true end
    self:_previewPage(self:_getPrevChapterPage(), false)
    return true
end

function ScrubberToc:onNextChapterKey()
    if self._closing then return true end
    self:_previewPage(self:_getNextChapterPage(), false)
    return true
end

function ScrubberToc:onSelect()
    if self._closing then return true end
    self:_gotoPageDirectly(self._cur_page)
    return true
end

return ScrubberToc
