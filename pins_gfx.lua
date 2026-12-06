--[[
    page_scrubber.koplugin/pins_gfx.lua

    Piezas de dibujo de la ventana Pins (pins_view.lua: visor con zoom y galería, todo en la misma ventana)
    No inventa nada nuevo: reúne lo que el plugin ya usa en otros lados
    (Kit de svg_picker.lua para fuentes/íconos, el recorte de esquinas de scrubber_ui.lua y el
    fillRounded de ps_sheet.lua) para que las dos ventanas se vean igual.

    Paleta: negro / blanco / grises suaves, igual que el resto del plugin (pensada para e-ink).
]]--

local Blitbuffer = require("ffi/blitbuffer")
local Device     = require("device")
local TextWidget = require("ui/widget/textwidget")
local Kit        = require("svg_picker").kit

local G = {}

G.U    = Kit.U           -- Screen:scaleBySize
G.face = Kit.face        -- Font:getFace("cfont", n) con "UI Scale (%)" aplicado

G.COLORS = {
    black = Blitbuffer.COLOR_BLACK,
    white = Blitbuffer.COLOR_WHITE,
    muted = Blitbuffer.Color8(0x66),   -- textos secundarios
    soft  = Blitbuffer.Color8(0x99),
    hair  = Blitbuffer.Color8(0xC4),   -- puntitos inactivos, agarrador
    line  = Blitbuffer.Color8(0x88),   -- contornos finos
    field = Kit.C_FIELD or Blitbuffer.Color8(0xE8),   -- fondos de baldosas y botones
}

function G.eink()
    if G._eink == nil then
        G._eink = (Device.hasEinkScreen and Device:hasEinkScreen()) and true or false
    end
    return G._eink
end

-- Refresco de navegación: "ui" evita parpadeos invasivos en e-ink
function G.bigMode() return "ui" end

function G.clamp(v, lo, hi) return math.max(lo, math.min(hi, v)) end

function G.monoNow()
    local ok, socket = pcall(require, "socket")
    if ok and socket and socket.gettime then return socket.gettime() end
    return os.time()
end

function G.inside(r, pos)
    return r and pos and pos.x >= r.x and pos.x < r.x + r.w and pos.y >= r.y and pos.y < r.y + r.h
end

-- ---------------------------------------------------------------------------
-- Formas
-- ---------------------------------------------------------------------------

-- Rectángulo con las esquinas de arriba de radio rt y las de abajo de radio rb (0: recto).
-- (Misma función que ps_sheet.lua.)
function G.fillRounded(bb, x, y, w, h, color, rt, rb)
    local limit = math.floor(math.min(w, h) / 2)
    rt = math.max(0, math.min(rt or 0, limit))
    rb = math.max(0, math.min(rb or 0, limit))
    if h - rt - rb > 0 then bb:paintRect(x, y + rt, w, h - rt - rb, color) end
    if rt > 0 then bb:paintRoundedRect(x, y, w, 2 * rt, color, rt) end
    if rb > 0 then bb:paintRoundedRect(x, y + h - 2 * rb, w, 2 * rb, color, rb) end
end

-- Cuánto entra el borde de afuera de una esquina redondeada en la fila j (igual que cornerOutsideInset
-- de scrubber_ui.lua)
local function inset(j, r)
    if r <= 0 or j >= r then return 0 end
    local d = r - j - 0.5
    return r - math.ceil(math.sqrt(r * r - d * d))
end

-- Contorno redondeado dibujado POR ENCIMA de lo que haya adentro (una miniatura ya pintada) y esquinas de
-- afuera en el color del fondo. Es la técnica de paintFrameOver (scrubber_ui.lua) con colores a elección.
function G.frame(bb, x, y, w, h, r, thick, border, bg)
    r = math.max(0, math.min(r, math.floor(w / 2), math.floor(h / 2)))
    thick = math.max(1, thick)
    local ri = math.max(0, r - thick)
    local function row_at(row)
        local edge = math.min(row, h - 1 - row)
        local o = inset(edge, r)
        if o > 0 then
            bb:paintRect(x, y + row, o, 1, bg)
            bb:paintRect(x + w - o, y + row, o, 1, bg)
        end
        if edge < thick then
            bb:paintRect(x + o, y + row, w - o * 2, 1, border)
        else
            local ii = thick + inset(edge - thick, ri)
            if ii > o then
                bb:paintRect(x + o, y + row, ii - o, 1, border)
                bb:paintRect(x + w - ii, y + row, ii - o, 1, border)
            end
        end
    end
    -- Solo las filas de las esquinas y del borde de arriba / abajo se dibujan una por una; el tramo recto
    -- del medio son dos barras verticales (mucho menos llamadas de dibujo en una miniatura alta)
    local band = r + thick
    if h <= 2 * band + 2 then
        for row = 0, h - 1 do row_at(row) end
        return
    end
    for row = 0, band - 1 do row_at(row); row_at(h - 1 - row) end
    bb:paintRect(x, y + band, thick, h - 2 * band, border)
    bb:paintRect(x + w - thick, y + band, thick, h - 2 * band, border)
end


-- Tarjeta pegada a la esquina de abajo a la derecha de la pantalla: solo la esquina de arriba a la izquierda
-- es redonda y el contorno (grosor t) se ve únicamente arriba y a la izquierda; a la derecha y abajo el
-- blanco llega hasta el borde de la pantalla, sin línea negra.
function G.dockCard(bb, x, y, w, h, r, t, border, fill)
    r = math.max(t + 1, math.min(r, math.floor(math.min(w, h) / 2)))
    G.fillRounded(bb, x, y, w, h, border, r, 0)
    bb:paintRect(x + w - r, y, r, r, border)              -- esquina de arriba a la derecha: recta
    G.fillRounded(bb, x + t, y + t, w - t, h - t, fill, r - t, 0)
    bb:paintRect(x + w - r, y + t, r, r - t, fill)
end

-- Tarjeta flotante: contorno (grosor t) y esquinas redondeadas en los cuatro lados. Las esquinas de afuera
-- no se pintan, así que se ve lo que haya debajo (el libro).
function G.card(bb, x, y, w, h, r, t, border, fill)
    r = math.max(t + 1, math.min(r, math.floor(math.min(w, h) / 2)))
    G.fillRounded(bb, x, y, w, h, border, r, r)
    G.fillRounded(bb, x + t, y + t, w - 2 * t, h - 2 * t, fill, r - t, r - t)
end

-- Sombra de la tarjeta: la MISMA del Quick Menu (dithering Bayer 8x8, scrubber_menu.lua), con los mismos
-- parámetros (desenfoque 5, desplazamiento 3, opacidad 0.35 de día y 0.55 de noche). Se dibuja ANTES que la
-- tarjeta. Si por algo no se puede cargar, la ventana simplemente queda sin sombra.
G.SHADOW_BLUR, G.SHADOW_DY = 5, 3   -- (se escalan con U) alcance de la sombra: lo usa la ventana para refrescar

function G.shadow(bb, x, y, w, h, r, blur, dy)   -- blur / dy opcionales (en unidades de U; por defecto los del Quick Menu)
    local ok_m, Menu = pcall(require, "scrubber_menu")
    if not (ok_m and type(Menu) == "table" and Menu.paintDropShadow) then return end
    local night = false
    if Device.screen and Device.screen.night_mode ~= nil then
        night = Device.screen.night_mode and true or false
    elseif G_reader_settings then
        night = G_reader_settings:readSetting("night_mode") == true
    end
    pcall(Menu.paintDropShadow, bb, x, y, w, h, r, G.U(blur or G.SHADOW_BLUR), G.U(dy or G.SHADOW_DY), 0.35, 0.55, true, night)
end

-- Esquinas de afuera de una tarjeta redondeada (misma técnica que _snapCorners / _restoreCorners de
-- scrubber_ui.lua, la del panel de detalle del split): con la imagen del zoom ocupando TODA la ventana, el
-- blanco y la imagen asoman fuera de la curva. Se guardan las 4 esquinas del fondo (libro + sombra) ANTES de
-- pintar y se restauran DESPUÉS, así no dependen del grosor del borde y respetan cualquier fondo.
function G.snapCorners(bb, x, y, w, h, r)
    r = math.max(0, math.min(r or 0, math.floor(w / 2), math.floor(h / 2)))
    if r <= 0 then return nil end
    local ok, snap = pcall(function()
        local t = bb:getType()
        local function patch(px, py)
            local pb = Blitbuffer.new(r, r, t)
            pb:blitFrom(bb, 0, 0, px, py, r, r)
            return pb
        end
        return { r = r, x = x, y = y, w = w, h = h,
                 tl = patch(x, y), tr = patch(x + w - r, y),
                 bl = patch(x, y + h - r), br = patch(x + w - r, y + h - r) }
    end)
    return ok and snap or nil
end

function G.restoreCorners(bb, snap)
    if not snap then return end
    pcall(function()
        local r, x, y, w, h = snap.r, snap.x, snap.y, snap.w, snap.h
        for j = 0, r - 1 do
            local o = inset(j, r)
            if o > 0 then
                bb:blitFrom(snap.tl, x, y + j, 0, j, o, 1)
                bb:blitFrom(snap.tr, x + w - o, y + j, r - o, j, o, 1)
                bb:blitFrom(snap.bl, x, y + h - 1 - j, 0, r - 1 - j, o, 1)
                bb:blitFrom(snap.br, x + w - o, y + h - 1 - j, r - o, r - 1 - j, o, 1)
            end
        end
    end)
    for _, k in ipairs({ "tl", "tr", "bl", "br" }) do
        pcall(function() snap[k]:free() end)
    end
end

-- Círculo / píldora rellena
function G.pill(bb, x, y, w, h, color)
    bb:paintRoundedRect(x, y, w, h, color, math.floor(math.min(w, h) / 2))
end

-- ---------------------------------------------------------------------------
-- Caché de textos e íconos (se arman una vez y se liberan al cerrar la ventana)
-- ---------------------------------------------------------------------------
local Cache = {}
Cache.__index = Cache

function G.newCache()
    return setmetatable({ texts = {}, icons = {} }, Cache)
end

-- opts: bold, fg ("black" | "muted" | "white" ...), max_w
function Cache:text(str, size, opts)
    opts = opts or {}
    str = tostring(str or "")
    local key = table.concat({ str, tostring(size), opts.bold and "b" or "n", opts.fg or "black",
                               tostring(opts.max_w or 0) }, "\1")
    local w = self.texts[key]
    if not w then
        w = TextWidget:new{
            text = str, face = G.face(size), bold = opts.bold and true or false,
            fgcolor = G.COLORS[opts.fg or "black"],
            max_width = opts.max_w, truncate_with_ellipsis = opts.max_w ~= nil,
        }
        self.texts[key] = w
    end
    return w
end

-- Dibuja un texto con la esquina de arriba a la izquierda en (x, y). Devuelve ancho y alto.
function Cache:draw(bb, x, y, str, size, opts)
    local w = self:text(str, size, opts)
    local sz = w:getSize()
    w:paintTo(bb, x, y)
    return sz.w, sz.h
end

-- Dibuja un texto centrado en cx (y con la parte de arriba en y)
function Cache:drawCentered(bb, cx, y, str, size, opts)
    local w = self:text(str, size, opts)
    local sz = w:getSize()
    w:paintTo(bb, cx - math.floor(sz.w / 2), y)
    return sz.w, sz.h
end

function Cache:icon(name, size, fg)
    local key = name .. "|" .. tostring(size) .. "|" .. (fg or "black")
    local w = self.icons[key]
    if not w then
        w = Kit.iconWidget(name, size, G.COLORS[fg or "black"])
        self.icons[key] = w
    end
    return w
end

-- Ícono centrado en el cuadro (x, y, w, h). Los svg no se tiñen de blanco con fgcolor: para un ícono
-- BLANCO (sobre una píldora / fondo negro) se usa la misma técnica del resto del plugin (ps_sheet.lua,
-- scrubber_ui.lua): rect blanco, ícono negro encima e invertRect. Hay que llamarlo sobre fondo negro.
function Cache:drawIcon(bb, name, size, fg, x, y, w, h)
    if fg == "white" then
        local ic = self:icon(name, size, "black")
        local sz = ic:getSize()
        local ix = x + math.floor((w - sz.w) / 2)
        local iy = y + math.floor((h - sz.h) / 2)
        bb:paintRect(ix, iy, sz.w, sz.h, G.COLORS.white)
        ic:paintTo(bb, ix, iy)
        bb:invertRect(ix, iy, sz.w, sz.h)
        return
    end
    local ic = self:icon(name, size, fg)
    ic:paintTo(bb, x + math.floor((w - size) / 2), y + math.floor((h - size) / 2))
end

function Cache:free()
    for _, w in pairs(self.texts) do pcall(function() w:free() end) end
    for _, w in pairs(self.icons) do pcall(function() w:free() end) end
    self.texts, self.icons = {}, {}
end

return G
