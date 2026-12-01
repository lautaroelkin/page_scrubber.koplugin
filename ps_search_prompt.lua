--[[
    page_scrubber.koplugin/ps_search_prompt.lua

    La caja del buscador de texto del libro, con el diseño del prompt de KiKome (rename_prompt.lua): un panel
    blanco de esquinas redondeadas arriba que se apoya sobre el teclado del plugin (ps_keyboard.lua), con la
    página visible debajo. Arriba: Cancel a la izquierda, el título en el medio y una píldora negra "All"
    (todos los resultados) a la derecha; debajo, la píldora gris donde se escribe y, al lado, las dos flechas
    (resultado anterior / siguiente). Sin opciones: la búsqueda no distingue mayúsculas y no pide palabras enteras.
    La tecla de ocultar del teclado baja el panel; tocar la píldora lo vuelve a subir.
    En pantalla horizontal el contenido se queda de un ancho cómodo, centrado.

      require("ps_search_prompt").show{
          title       = "Search",
          text        = "texto inicial",          -- opcional
          pos         = 5,                        -- opcional: dónde empieza el cursor (bytes); por defecto, al final
          all_text    = "All",                    -- lo que dice la píldora negra ("Save" en Exportar)
          arrows      = true,                     -- false: sin las flechas anterior / siguiente (queda solo la píldora)
          on_options  = function(prompt) end,     -- opcional: agrega un botón de filtro al lado de las flechas que lo llama
          options_active = function() return true end,   -- opcional: el botón de filtro se ve negro mientras devuelva true
          on_search   = function(text, kind, prompt) end,   -- kind: "all" | "prev" | "next"; text ya sin espacios de más
      }
    (Lo usan el buscador del libro y Exportar notas.)
]]--

local Blitbuffer      = require("ffi/blitbuffer")
local CenterContainer = require("ui/widget/container/centercontainer")
local Device          = require("device")
local FrameContainer  = require("ui/widget/container/framecontainer")
local Geom            = require("ui/geometry")
local GestureRange    = require("ui/gesturerange")
local HorizontalGroup = require("ui/widget/horizontalgroup")
local HorizontalSpan  = require("ui/widget/horizontalspan")
local InputContainer  = require("ui/widget/container/inputcontainer")
local LeftContainer   = require("ui/widget/container/leftcontainer")
local LineWidget      = require("ui/widget/linewidget")
local OverlapGroup    = require("ui/widget/overlapgroup")
local RightContainer  = require("ui/widget/container/rightcontainer")
local TextWidget      = require("ui/widget/textwidget")
local UIManager       = require("ui/uimanager")
local VerticalGroup   = require("ui/widget/verticalgroup")
local VerticalSpan    = require("ui/widget/verticalspan")
local Widget          = require("ui/widget/widget")
local Keyboard        = require("ps_keyboard")
local Kit             = require("svg_picker").kit

local Screen = Device.screen
local BLACK, WHITE = Blitbuffer.COLOR_BLACK, Blitbuffer.COLOR_WHITE
local U, face, fixed, pill, iconWidget, inside, _ = Kit.U, Kit.face, Kit.fixed, Kit.pill, Kit.iconWidget, Kit.inside, Kit._
local fitTitle = Kit.fitTitle
local C_FIELD, C_PLACEHOLDER = Kit.C_FIELD, Kit.C_PLACEHOLDER

local function trim(s)
    return (s:match("^%s*(.-)%s*$"))
end

-- Ancho de un texto con la fuente del campo, y un texto como lista de letras (una letra puede ser varios bytes).
local function measure(text, f)
    if text == "" then return 0 end
    local t = TextWidget:new{ text = text, face = f }
    local w = t:getSize().w
    t:free()
    return w
end

local function lettersOf(text)
    local out = {}
    for ch in text:gmatch("[%z\1-\127\194-\244][\128-\191]*") do out[#out + 1] = ch end
    return out
end

-- Inicio (base 1) de la letra que termina en el byte `pos`.
local function prevCharStart(text, pos)
    local i = pos
    while i > 1 and text:byte(i) >= 0x80 and text:byte(i) < 0xC0 do i = i - 1 end
    return i
end

local Prompt = InputContainer:extend{
    modal = true,
    name = "page_scrubber_search_prompt",
    title = "",
    text = "",
    all_text = nil,
    on_search = nil,
    arrows = true,
    start_pos = nil,
    on_options = nil,
    options_active = nil,
}

function Prompt:init()
    local W, H = Screen:getWidth(), Screen:getHeight()
    self.dimen = Geom:new{ x = 0, y = 0, w = W, h = H }
    self.value = self.text or ""
    self.pos = math.max(0, math.min(self.start_pos or #self.value, #self.value))   -- el cursor: bytes dentro del texto
    self.scroll = 0            -- letras escondidas a la izquierda de un texto largo
    self.kb_open = true
    self.kb = Keyboard.new{
        -- escribir y borrar pasan donde está el cursor
        on_insert = function(c)
            self.value = self.value:sub(1, self.pos) .. c .. self.value:sub(self.pos + 1)
            self.pos = self.pos + #c
        end,
        on_delete = function()
            if self.pos > 0 then
                local i = prevCharStart(self.value, self.pos)
                self.value = self.value:sub(1, i - 1) .. self.value:sub(self.pos + 1)
                self.pos = i - 1
            end
        end,
        -- borrar sostenido: todo lo que está a la izquierda del cursor (lo de la derecha queda)
        on_clear = function()
            self.value = self.value:sub(math.min(self.pos, #self.value) + 1)
            self.pos, self.scroll = 0, 0
        end,
        -- deslizar sobre la barra espaciadora mueve el cursor
        on_move = function(delta) self.pos = Keyboard.moveCaret(self.value, self.pos, delta) end,
        on_hide = function() self:setKeyboard(false) end,
        is_empty = function() return self.value == "" end,
        -- una tecla soltada: se dibuja sin el oscurecido y solo se refresca esa tecla
        on_redraw = function(rects)
            if not (self.kb_open and self.kb_y) then return end
            self:rebuild()
            self:refreshRects(rects)
        end,
    }
    self.kb:reset(self.value == "")
    self:rebuild()
    if Device:hasKeys() then
        self.key_events = { Close = { { Device.input.group.Back } } }
    end
    if Device:isTouchDevice() then
        self.ges_events = {
            TapPrompt = { GestureRange:new{ ges = "tap", range = self.dimen } },
            HoldPrompt = { GestureRange:new{ ges = "hold", range = self.dimen } },
            PanPrompt = { GestureRange:new{ ges = "pan", range = self.dimen } },
            HoldPanPrompt = { GestureRange:new{ ges = "hold_pan", range = self.dimen } },
            PanReleasePrompt = { GestureRange:new{ ges = "pan_release", range = self.dimen } },
            HoldReleasePrompt = { GestureRange:new{ ges = "hold_release", range = self.dimen } },
            SwipePrompt = { GestureRange:new{ ges = "swipe", range = self.dimen } },
        }
    end
end

-- Hay algo para buscar
function Prompt:canSearch()
    return trim(self.value) ~= ""
end

-- Lo que usa ReaderSearch:searchCallback cuando se lo pide como la caja de KOReader
function Prompt:getInputText()
    return trim(self.value)
end

-- La píldora gris con el texto, con el cursor (en su lugar dentro del texto) mientras el teclado está arriba.
-- Un texto más largo que la píldora se desplaza lo justo para que se vea el cursor.
function Prompt:field(w, h)
    local pad = U(18)
    local inner_w = w - 2 * pad
    local f = face(16)
    local caret_w = self.kb_open and (U(2) + U(3)) or 0
    local avail = inner_w - caret_w - U(4)
    local function caret()
        local th = TextWidget:new{ text = "Ag", face = f }:getSize().h
        return HorizontalGroup:new{
            HorizontalSpan:new{ width = U(3) },
            LineWidget:new{ dimen = Geom:new{ w = U(2), h = th }, background = BLACK },
        }
    end
    self.field_pad = pad
    local row = HorizontalGroup:new{ align = "center" }
    if self.value == "" then
        self.pos, self.scroll, self.letters = 0, 0, {}
        if self.kb_open then row[#row + 1] = caret() end
        row[#row + 1] = TextWidget:new{
            text = self.placeholder or _("Search"), face = f, fgcolor = C_PLACEHOLDER,
            bgcolor = C_FIELD, max_width = avail,
        }
    else
        local letters = lettersOf(self.value)
        local n = #letters
        self.pos = math.max(0, math.min(self.pos or #self.value, #self.value))
        -- el cursor como cantidad de letras
        local c, bytes = 0, 0
        while c < n and bytes + #letters[c + 1] <= self.pos do
            bytes = bytes + #letters[c + 1]
            c = c + 1
        end
        self.pos = bytes
        local function span(i, j) return table.concat(letters, "", i, j) end
        local scroll = 0
        if measure(self.value, f) > avail then
            scroll = math.min(self.scroll or 0, c)
            -- la primera letra que se ve, para que el cursor entre en la píldora
            local room = avail - U(12)
            if measure(span(scroll + 1, c), f) > room then
                local lo, hi = scroll, c
                while lo < hi do
                    local mid = math.floor((lo + hi) / 2)
                    if measure(span(mid + 1, c), f) <= room then hi = mid else lo = mid + 1 end
                end
                scroll = lo
            end
            -- con el cursor en el borde izquierdo se ven algunas letras antes
            while scroll > 0 and measure(span(scroll + 1, c), f) < avail * 0.3 do
                scroll = scroll - 1
            end
        end
        self.scroll, self.letters, self.caret_letter = scroll, letters, c
        local left = span(scroll + 1, c)
        local left_w = measure(left, f)
        -- el texto después del cursor, todo lo que entre
        local right = ""
        if c < n then
            local lo, hi = 0, n - c
            local room = avail - left_w
            while lo < hi do
                local mid = math.ceil((lo + hi) / 2)
                if measure(span(c + 1, c + mid), f) <= room then lo = mid else hi = mid - 1 end
            end
            right = span(c + 1, c + lo)
        end
        if left ~= "" then
            row[#row + 1] = TextWidget:new{ text = left, face = f, bgcolor = C_FIELD }
        end
        if self.kb_open then row[#row + 1] = caret() end
        if right ~= "" then
            row[#row + 1] = TextWidget:new{ text = right, face = f, bgcolor = C_FIELD }
        end
    end
    return FrameContainer:new{
        bordersize = 0, radius = math.floor(h / 2), background = C_FIELD,
        padding = 0, padding_left = pad, padding_right = pad,
        fixed(inner_w, h, LeftContainer:new{
            dimen = Geom:new{ w = inner_w, h = h }, row,
        }),
    }
end

-- Un botón redondo gris con una flecha adentro
local function arrowButton(name, size)
    local icon = iconWidget(name, U(22), BLACK)
    return FrameContainer:new{
        bordersize = 0, padding = 0, radius = math.floor(size / 2), background = C_FIELD,
        fixed(size, size, CenterContainer:new{ dimen = Geom:new{ w = size, h = size }, icon }),
    }
end

-- Un ícono dibujado en blanco sobre fondo negro: se pinta en negro sobre blanco y se invierte (pedirle blanco a la
-- imagen no se veía).
local InvertedIcon = Widget:extend{ icon = nil }
function InvertedIcon:getSize() return self.icon:getSize() end
function InvertedIcon:paintTo(bb, x, y)
    local sz = self.icon:getSize()
    bb:paintRect(x, y, sz.w, sz.h, WHITE)
    self.icon:paintTo(bb, x, y)
    bb:invertRect(x, y, sz.w, sz.h)
end
function InvertedIcon:free()
    if self.icon and self.icon.free then self.icon:free() end
end

-- El botón de filtro (el mismo ícono del filtro del split menu): gris; negro con el ícono blanco si hay algo elegido
local function optionsButton(size, active)
    local icon = iconWidget("list-filter", U(22), BLACK)
    return FrameContainer:new{
        bordersize = 0, padding = 0, radius = math.floor(size / 2), background = active and BLACK or C_FIELD,
        fixed(size, size, CenterContainer:new{
            dimen = Geom:new{ w = size, h = size },
            active and InvertedIcon:new{ icon = icon } or icon,
        }),
    }
end

-- En qué lugar del texto cayó un toque: el cursor queda entre las dos letras más cercanas al dedo.
function Prompt:caretFromTap(x)
    local letters = self.letters
    if not letters or #letters == 0 then return #self.value end
    local f = face(16)
    local caret_w = self.kb_open and (U(2) + U(3)) or 0
    local rel_x = x - (self.field_rect.x + (self.field_pad or U(18)))
    local scroll, c = self.scroll or 0, self.caret_letter or #letters
    local prev, chosen = 0, scroll
    for k = scroll + 1, #letters do
        local w = measure(table.concat(letters, "", scroll + 1, k), f)
        if k > c then w = w + caret_w end   -- las letras después del cursor quedan más allá de él
        if w >= rel_x then
            chosen = (rel_x - prev < w - rel_x) and (k - 1) or k
            break
        end
        prev = w
        chosen = k
    end
    local bytes = 0
    for k = 1, chosen do bytes = bytes + #letters[k] end
    return bytes
end

function Prompt:rebuild()
    local W, H = Screen:getWidth(), Screen:getHeight()
    local margin = U(30)
    -- En pantalla horizontal el contenido no se estira a todo el ancho: queda centrado y de un ancho cómodo
    local content_w = math.min(W - 2 * margin, U(820))
    local x0 = math.floor((W - content_w) / 2)
    local border, radius = U(2), U(14)
    local gap = U(12)

    -- Encabezado: Cancel, el título y la píldora All.
    local header_h = U(52)
    local can = self:canSearch()
    -- lo que muestra el encabezado ahora, para refrescarlo solo cuando cambia
    self.shown_can = can
    local all, all_w = pill(self.all_text or _("All"), U(40),
        can and BLACK or C_FIELD, can and WHITE or C_PLACEHOLDER, true)
    local cancel = TextWidget:new{ text = _("Cancel"), face = face(16) }
    local side_w = math.max(all_w, cancel:getSize().w) + U(8)
    local title = fitTitle(self.title or "", math.max(U(60), content_w - 2 * side_w - gap))
    local field_h = U(48)
    local btn = field_h
    local n_btn = (self.arrows and 2 or 0) + (self.on_options and 1 or 0)
    local field_w = content_w - n_btn * (btn + gap)
    local content_h = U(12) + header_h + U(8) + field_h + U(18)
    local kb_h = self.kb_open and self.kb:height() or 0
    -- Con el teclado abajo el panel deja un poco de aire bajo la píldora.
    local bottom_air = self.kb_open and 0 or U(16)
    local panel_top = H - kb_h - bottom_air - content_h - border

    local body = VerticalGroup:new{ align = "left" }
    body[#body + 1] = VerticalSpan:new{ width = U(12) }
    body[#body + 1] = fixed(content_w, header_h, HorizontalGroup:new{
        align = "center",
        LeftContainer:new{ dimen = Geom:new{ w = side_w, h = header_h }, cancel },
        CenterContainer:new{ dimen = Geom:new{ w = content_w - 2 * side_w, h = header_h }, title },
        RightContainer:new{ dimen = Geom:new{ w = side_w, h = header_h }, all },
    })
    body[#body + 1] = VerticalSpan:new{ width = U(8) }
    if n_btn > 0 then
        local row = HorizontalGroup:new{ align = "center", self:field(field_w, field_h) }
        if self.arrows then
            row[#row + 1] = HorizontalSpan:new{ width = gap }
            row[#row + 1] = arrowButton("chevron-left", btn)
            row[#row + 1] = HorizontalSpan:new{ width = gap }
            row[#row + 1] = arrowButton("chevron-right", btn)
        end
        if self.on_options then
            local active = false
            if self.options_active then
                local ok, a = pcall(self.options_active)
                active = ok and a and true or false
            end
            row[#row + 1] = HorizontalSpan:new{ width = gap }
            row[#row + 1] = optionsButton(btn, active)
        end
        body[#body + 1] = row
    else
        body[#body + 1] = self:field(field_w, field_h)
    end
    body[#body + 1] = VerticalSpan:new{ width = U(18) }

    -- Zonas de toque, en coordenadas de pantalla.
    local y0 = panel_top + border + U(12)
    local fy = y0 + header_h + U(8)
    self.panel_top = panel_top
    self.cancel_rect = Geom:new{ x = x0, y = y0, w = side_w, h = header_h }
    self.all_rect = Geom:new{ x = x0 + content_w - side_w, y = y0, w = side_w, h = header_h }
    self.field_rect = Geom:new{ x = x0, y = fy, w = field_w, h = field_h }
    self.prev_rect, self.next_rect, self.options_rect = nil, nil, nil
    local bx = x0 + field_w + gap
    if self.arrows then
        self.prev_rect = Geom:new{ x = bx, y = fy, w = btn, h = btn }
        bx = bx + btn + gap
        self.next_rect = Geom:new{ x = bx, y = fy, w = btn, h = btn }
        bx = bx + btn + gap
    end
    if self.on_options then
        self.options_rect = Geom:new{ x = bx, y = fy, w = btn, h = btn }
    end

    -- El panel llega más abajo de la pantalla: solo se ven sus esquinas de arriba.
    local panel = FrameContainer:new{
        bordersize = border, radius = radius, background = WHITE,
        padding = 0, padding_left = x0 - border,
        width = W, height = content_h + kb_h + bottom_air + radius * 3,
        body,
    }
    panel.overlap_offset = { 0, panel_top }
    local layers = OverlapGroup:new{
        dimen = Geom:new{ x = 0, y = 0, w = W, h = H },
        panel,
    }
    self.kb_y = nil
    if self.kb_open then
        self.kb_y = H - kb_h
        local kb = VerticalGroup:new{
            align = "left",
            VerticalSpan:new{ width = self.kb_y },
            self.kb:build(W),
        }
        layers[#layers + 1] = kb
    else
        self.kb:free()
    end
    self[1] = layers
end

-- El área que cubren el panel y el teclado.
function Prompt:panelRegion()
    local H = Screen:getHeight()
    local top = math.max(0, (self.panel_top or 0) - U(4))
    return Geom:new{ x = 0, y = top, w = Screen:getWidth(), h = H - top }
end

-- Redibuja el panel. `part` lo acota (importa en e-ink): "top" es el encabezado y la píldora (lo que cambia una
-- letra), "keyboard" solo las teclas; sin nada, el panel y el teclado.
function Prompt:refreshPanel(part)
    local region = self:panelRegion()
    if part and self.kb_open and self.kb_y then
        if part == "top" then
            region = Geom:new{ x = 0, y = region.y, w = region.w, h = self.kb_y - region.y }
        elseif part == "keyboard" then
            region = Geom:new{ x = 0, y = self.kb_y, w = region.w, h = Screen:getHeight() - self.kb_y }
        end
    end
    UIManager:setDirty(self, function() return "ui", region end)
end

-- Refresca solo estas áreas (Geom de pantalla): las pocas teclas cuyo aspecto cambió. Sin ninguna, todo el teclado.
function Prompt:refreshRects(rects)
    if not rects or #rects == 0 then
        self:refreshPanel("keyboard")
        return
    end
    for _i, r in ipairs(rects) do
        UIManager:setDirty(self, function() return "ui", r end)
    end
end

-- Después de escribir: solo lo que cambió la tecla, nunca todo el panel. Una letra cambia la píldora (y la
-- píldora All solo cuando se enciende o se apaga); una tecla cambia solo su casillero, salvo que cambien las
-- teclas (mayúscula, 123, acento): entonces se redibuja el teclado.
function Prompt:refreshTyping(text_changed, kb_changed, rects, prev_can)
    if not (self.kb_open and self.kb_y) then
        self:refreshPanel()
        return
    end
    local function grow(r, n)
        return Geom:new{ x = r.x - n, y = r.y - n, w = r.w + 2 * n, h = r.h + 2 * n }
    end
    local n = U(2)
    -- la píldora en el modo rápido, el resto en "ui"
    local fast, regions = {}, {}
    if text_changed then
        fast[#fast + 1] = grow(self.field_rect, n)
        if self.shown_can ~= prev_can then
            regions[#regions + 1] = grow(self.all_rect, n)
        end
    end
    if kb_changed then
        regions[#regions + 1] = Geom:new{ x = 0, y = self.kb_y, w = Screen:getWidth(), h = Screen:getHeight() - self.kb_y }
    else
        for _i, r in ipairs(rects or {}) do regions[#regions + 1] = r end
    end
    for _i, r in ipairs(regions) do
        UIManager:setDirty(self, function() return "ui", r end)
    end
    for _i, r in ipairs(fast) do
        UIManager:setDirty(self, function() return Keyboard.REFRESH, r end)
    end
end

-- Teclado arriba o abajo; el panel lo acompaña, así que también se limpia el área vieja.
function Prompt:setKeyboard(open)
    if self.kb_open == open then return end
    local old = self:panelRegion()
    self.kb_open = open
    self.kb:reset(self.value == "")
    self:rebuild()
    local new = self:panelRegion()
    local top = math.min(old.y, new.y)
    local region = Geom:new{ x = 0, y = top, w = old.w, h = Screen:getHeight() - top }
    UIManager:setDirty(nil, function() return "ui", region end)
    UIManager:setDirty(self, function() return "ui", region end)
end

-- Después de cambiar las opciones: el botón de filtro se vuelve a dibujar (negro si hay algo elegido)
function Prompt:refreshOptions()
    if self._closed then return end
    self:rebuild()
    self:refreshPanel()
end

function Prompt:dismiss()
    UIManager:close(self)
    return true
end

-- Cierra el panel y busca: kind = "all" (todos los resultados), "prev" o "next"
function Prompt:finish(kind)
    if not self:canSearch() then return true end
    local text = trim(self.value)
    UIManager:close(self)
    if self.on_search then self.on_search(text, kind, self) end
    return true
end

function Prompt:onTapPrompt(_ev, ges)
    local pos = ges.pos
    if pos.y < self.panel_top then return self:dismiss() end   -- un toque afuera lo cierra
    if inside(self.cancel_rect, pos) then return self:dismiss() end
    if inside(self.all_rect, pos) then return self:finish("all") end
    if self.options_rect and inside(self.options_rect, pos) then
        if self.on_options then self.on_options(self) end
        return true
    end
    if self.prev_rect and inside(self.prev_rect, pos) then return self:finish("prev") end
    if self.next_rect and inside(self.next_rect, pos) then return self:finish("next") end
    if self.kb_open and self.kb_y and pos.y >= self.kb_y then
        local handled, text_changed, kb_changed, rects = self.kb:tap(pos, self.kb_y)
        if handled and self.kb_open and (text_changed or kb_changed) then
            local prev_can = self.shown_can
            self:rebuild()
            -- solo la píldora y la tecla tocada; una mayúscula o un cambio de teclas también cambia las teclas
            self:refreshTyping(text_changed, kb_changed, rects, prev_can)
        end
        return true
    end
    if inside(self.field_rect, pos) then
        -- el cursor va donde está el dedo (y sube el teclado si estaba abajo)
        self.pos = self:caretFromTap(pos.x)
        if self.kb_open then
            local prev_can = self.shown_can
            self:rebuild()
            self:refreshTyping(true, false, nil, prev_can)
        else
            self:setKeyboard(true)
        end
    end
    return true
end

-- Sostener la tecla de borrar del teclado: se borra todo el texto.
function Prompt:onHoldPrompt(_ev, ges)
    if self.kb_open and self.kb_y and ges.pos.y >= self.kb_y then
        local _handled, text_changed, kb_changed, rects = self.kb:hold(ges.pos, self.kb_y)
        if self.kb_open and (text_changed or kb_changed) then
            local prev_can = self.shown_can
            self:rebuild()
            self:refreshTyping(text_changed, kb_changed, rects, prev_can)
        end
    end
    return true
end

-- El dedo deslizándose sobre la barra espaciadora: el cursor lo sigue y solo se redibuja la píldora.
function Prompt:onPanPrompt(_ev, ges)
    if not (self.kb_open and self.kb_y) then return false end
    local handled, moved = self.kb:pan(ges, self.kb_y)
    if moved then
        local prev_can = self.shown_can
        self:rebuild()
        self:refreshTyping(true, false, nil, prev_can)
    end
    return handled
end

function Prompt:onHoldPanPrompt(ev, ges) return self:onPanPrompt(ev, ges) end

-- El dedo suelta el deslizamiento de la barra espaciadora: la píldora, movida en modo rápido, se dibuja bien.
function Prompt:onPanReleasePrompt()
    local was = self.kb:panEnd()
    if was and self.kb_open and self.field_rect then
        local n, f = U(2), self.field_rect
        local region = Geom:new{ x = f.x - n, y = f.y - n, w = f.w + 2 * n, h = f.h + 2 * n }
        UIManager:setDirty(self, function() return "ui", region end)
    end
    return was
end
function Prompt:onHoldReleasePrompt() return self:onPanReleasePrompt() end

-- El deslizamiento que podría cerrar uno rápido se descarta. Cualquier otro que empezó sobre una tecla cuenta
-- como toque (ver Keyboard:swipe): escribiendo rápido, el driver táctil a veces lee un toque como un deslizamiento
-- corto y se perdería la letra.
function Prompt:onSwipePrompt(_ev, ges)
    if self.kb:recentDrag() then return true end
    if not (self.kb_open and self.kb_y) then return false end
    local handled, text_changed, kb_changed, rects = self.kb:swipe(ges, self.kb_y)
    if handled and self.kb_open and (text_changed or kb_changed) then
        local prev_can = self.shown_can
        self:rebuild()
        self:refreshTyping(text_changed, kb_changed, rects, prev_can)
    end
    return handled
end

function Prompt:onClose()
    return self:dismiss()
end

function Prompt:onShow()
    self:refreshPanel()
    return true
end

function Prompt:onCloseWidget()
    if self._closed then return end   -- ReaderSearch lo cierra otra vez al buscar
    self._closed = true
    local region = self:panelRegion()
    self.kb:free()
    UIManager:setDirty(nil, function() return "ui", region end)
end

local SearchPrompt = {}

function SearchPrompt.show(opts)
    local prompt = Prompt:new{
        title = opts.title, text = opts.text, placeholder = opts.placeholder,
        all_text = opts.all_text, on_search = opts.on_search,
        arrows = opts.arrows ~= false, start_pos = opts.pos,
        on_options = opts.on_options, options_active = opts.options_active,
    }
    UIManager:show(prompt)
    return prompt
end

return SearchPrompt
