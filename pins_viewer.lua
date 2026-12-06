--[[
    page_scrubber.koplugin/pins_viewer.lua

    Visor a pantalla completa de la ventana Pins: una página marcada o una imagen favorita en grande,
    con zoom. Arriba: cerrar, el título y "Go to page". Abajo: puntitos de posición y flechas.

      * Pinch / spread: zoom (hasta 6x en imágenes; en páginas hasta donde alcanza la resolución).
      * Arrastre con un dedo: mover la imagen cuando hay zoom.
      * Doble toque: acerca al punto tocado (2.5x) y, con zoom, vuelve al ajuste.
      * Deslizar a los costados (sin zoom): anterior / siguiente. Deslizar hacia abajo: cerrar.

    El zoom es el mismo de scrubber_ui.lua (_paintZoomedImage / _imgZoomApply / _imgZoomPan): la imagen se
    decodifica UNA vez (image_scanner.lua: decodeSource), se recorta lo visible, se escala y ese cuadro se
    guarda mientras no cambie; en e-ink se refresca solo al soltar (sin ghosting por cada movimiento).
]]--

local Blitbuffer     = require("ffi/blitbuffer")
local Device         = require("device")
local Geom           = require("ui/geometry")
local GestureRange   = require("ui/gesturerange")
local InputContainer = require("ui/widget/container/inputcontainer")
local UIManager      = require("ui/uimanager")
local logger         = require("logger")
local Gfx            = require("pins_gfx")
local Scanner        = require("image_scanner")

local Screen = Device.screen
local U = Gfx.U
local _ = require("ps_i18n").gettext

local ZOOM_MAX = 6
local DOUBLE_TAP_ZOOM = 2.5
local DOUBLE_TAP_SECS = 0.4
local IMG_SRC_MAX = 2048   -- lado máximo (px) de la imagen decodificada (igual que scrubber_ui.lua)

-- Lado máximo de la fuente: como mucho el doble del lado mayor de la pantalla
local function srcMax()
    local m = math.max(Screen:getWidth(), Screen:getHeight())
    return math.max(1024, math.min(IMG_SRC_MAX, m * 2))
end

-- Escala un blitbuffer (libera el original si lo logra); nil si falla (igual que scaleBB de scrubber_ui.lua)
local function scaleBB(bb, w, h)
    local okR, RenderImage = pcall(require, "ui/renderimage")
    if okR and RenderImage and RenderImage.scaleBlitBuffer then
        local ok, res = pcall(RenderImage.scaleBlitBuffer, RenderImage, bb, w, h, true)
        if ok and res then return res end
    end
    local ok, res = pcall(function() return bb:scale(w, h) end)
    if ok and res then
        pcall(function() bb:free() end)
        return res
    end
    return nil
end

local function freeBB(bb)
    if bb then pcall(function() bb:free() end) end
end

local Viewer = InputContainer:extend{
    modal = true,
    name = "page_scrubber_pins_viewer",
    ui = nil,
    items = nil,          -- { { kind = "page"|"image", page, label, chapter, note, path, img }, ... }
    index = 1,
    origin = nil,         -- página donde está leyendo el usuario
    get_preview = nil,    -- function(item) -> bb de la miniatura ya cargada (se usa mientras llega la grande)
    on_goto = nil,        -- function(page)
}

function Viewer:init()
    local W, H = Screen:getWidth(), Screen:getHeight()
    self.W, self.H = W, H
    self.dimen = Geom:new{ x = 0, y = 0, w = W, h = H }
    self.cache = Gfx.newCache()
    self.pad = U(18)
    self.top_h = U(78)
    self.bot_h = U(66)
    self.area = Geom:new{ x = 0, y = self.top_h, w = W, h = H - self.top_h - self.bot_h }
    self.btn_d = U(40)
    self.batch_id = "page_scrubber_pins_view_" .. tostring(os.time()) .. "_" .. tostring(math.random(10000))
    self.z, self.cx, self.cy = 1, 0.5, 0.5

    self.ges_events = {
        Tap         = { GestureRange:new{ ges = "tap",         range = self.dimen } },
        Pan         = { GestureRange:new{ ges = "pan",         range = self.dimen } },
        PanRelease  = { GestureRange:new{ ges = "pan_release", range = self.dimen } },
        Swipe       = { GestureRange:new{ ges = "swipe",       range = self.dimen } },
        Pinch       = { GestureRange:new{ ges = "pinch",       range = self.dimen } },
        Spread      = { GestureRange:new{ ges = "spread",      range = self.dimen } },
        Hold        = { GestureRange:new{ ges = "hold",        range = self.dimen } },
        HoldRelease = { GestureRange:new{ ges = "hold_release", range = self.dimen } },
    }
    self.key_events = self.key_events or {}
    if Device:hasKeys() then
        self.key_events.Close = { { Device.input.group.Back } }
    end

    self:_layoutButtons()
    self:_load(self.index)
end

function Viewer:_layoutButtons()
    local W, H, d, pad = self.W, self.H, self.btn_d, self.pad
    self.close_dimen = Geom:new{ x = pad, y = math.floor((self.top_h - d) / 2), w = d, h = d }
    local label = _("Go to page")
    local tw = self.cache:text(label, 14, { bold = true })
    local sz = tw:getSize()
    self.goto_w = sz.w + U(32)
    self.goto_h = U(38)
    self.goto_dimen = Geom:new{ x = W - pad - self.goto_w, y = math.floor((self.top_h - self.goto_h) / 2),
                                w = self.goto_w, h = self.goto_h }
    local by = H - self.bot_h + math.floor((self.bot_h - d) / 2)
    self.prev_dimen = Geom:new{ x = pad, y = by, w = d, h = d }
    self.next_dimen = Geom:new{ x = W - pad - d, y = by, w = d, h = d }
end

-- ── Carga ──────────────────────────────────────────────────────────────────
function Viewer:_freeSource()
    freeBB(self.src); self.src = nil
    freeBB(self._render and self._render.bb); self._render = nil
end

function Viewer:_item() return self.items[self.index] end

function Viewer:_load(index)
    self:_freeSource()
    self.index = index
    self.z, self.cx, self.cy = 1, 0.5, 0.5
    self._draw, self._last_tap, self._pan_last = nil, nil, nil
    self.failed = false
    self.token = (self.token or 0) + 1
    local token = self.token
    local item = self:_item()
    if not item then self.failed = true; return end
    self.preview = self.get_preview and self.get_preview(item) or nil
    self.loading = true

    if item.kind == "image" then
        -- Se decodifica en el turno siguiente: así el primer cuadro (con la barra de arriba) sale antes
        UIManager:nextTick(function()
            if self.closed or token ~= self.token then return end
            local ok, src = pcall(Scanner.decodeSource, self.ui, item.img, srcMax())
            if self.closed or token ~= self.token then
                if ok then freeBB(src) end
                return
            end
            self.src = ok and src or nil
            self.loading = false
            self.failed = (self.src == nil)
            self:_dirty()
        end)
    else
        local thumbnail = self.ui and self.ui.thumbnail
        if not (thumbnail and thumbnail.getPageThumbnail) then
            self.loading, self.failed = false, true
            return
        end
        -- Página grande: 1.6x la pantalla (con tope) para que el zoom todavía se vea nítido
        local rw = math.floor(math.min(self.W * 1.6, IMG_SRC_MAX))
        local rh = math.floor(math.min(self.H * 1.6, IMG_SRC_MAX))
        thumbnail:getPageThumbnail(item.page, rw, rh, self.batch_id, function(tile)
            if self.closed or token ~= self.token then return end
            local copied
            if tile and tile.bb then
                local ok, c = pcall(function() return tile.bb:copy() end)
                if ok then copied = c end
            end
            self.src = copied
            self.loading = false
            self.failed = (copied == nil and self.preview == nil)
            self:_dirty()
        end)
    end
end

function Viewer:_step(delta)
    local n = self.index + delta
    if n < 1 or n > #self.items then return end
    self:_load(n)
    UIManager:setDirty(self, Gfx.bigMode(), self.dimen)
end

-- ── Zoom ───────────────────────────────────────────────────────────────────
function Viewer:_active() return self.src or self.preview end

-- Escala que ajusta la imagen entera al recuadro (en imágenes se limita el agrandado, como fitFrom)
function Viewer:_baseScale()
    local bb = self:_active()
    if not bb then return 1 end
    local sw, sh = bb:getWidth(), bb:getHeight()
    local base = math.min(self.area.w / sw, self.area.h / sh)
    local item = self:_item()
    if self.src and item and item.kind == "image" then base = math.min(base, 2) end
    return base
end

-- Zoom máximo: hasta 4 px de pantalla por px de imagen (imágenes) o 1.25 (páginas, que ya vienen a 1.6x)
function Viewer:_zoomMax()
    if not self.src then return 1 end
    local item = self:_item()
    local smax = (item and item.kind == "image") and 4 or 1.25
    return math.max(1, math.min(ZOOM_MAX, smax / self:_baseScale()))
end

function Viewer:_setZoom(z, cx, cy)
    z = Gfx.clamp(z, 1, self:_zoomMax())
    if z <= 1.05 then
        self.z, self.cx, self.cy = 1, 0.5, 0.5
    else
        self.z = z
        if cx then self.cx, self.cy = cx, cy end
    end
    self:_dirty()
end

function Viewer:_dirty(region)
    if self.closed then return end
    UIManager:setDirty(self, Gfx.eink() and "partial" or "ui", region or self.area)
end

function Viewer:onPinch(_, ges) return self:_pinch(ges, false) end
function Viewer:onSpread(_, ges) return self:_pinch(ges, true) end

function Viewer:_pinch(ges, zoom_in)
    if self.closed or not self:_active() then return true end
    local f = 1.6
    local span = ges and tonumber(ges.span)
    if span and span > 0 then f = math.max(1.25, 1 + math.min(2, 2 * span / self.W)) end
    self:_setZoom(zoom_in and (self.z * f) or (self.z / f))
    return true
end

function Viewer:_doubleTap(pos)
    if not self.src then return end
    if self.z > 1 then
        self:_setZoom(1)
        return
    end
    local d = self._draw
    local cx, cy = 0.5, 0.5
    if d and d.s > 0 then
        cx = Gfx.clamp((d.sx + (pos.x - d.x) / d.s) / d.sw, 0, 1)
        cy = Gfx.clamp((d.sy + (pos.y - d.y) / d.s) / d.sh, 0, 1)
    end
    self:_setZoom(math.min(DOUBLE_TAP_ZOOM, self:_zoomMax()), cx, cy)
end

function Viewer:onPan(_, ges)
    if self.closed or not (ges and ges.pos) then return true end
    local d = self._draw
    if self.z <= 1 or not d then return true end
    local now = Gfx.monoNow()
    local last = self._pan_last
    if last and now - (self._pan_t or 0) > 0.6 then last = nil end   -- arrastre nuevo
    self._pan_last = { x = ges.pos.x, y = ges.pos.y }
    self._pan_t = now
    if not last then return true end
    self._pan_seen = true
    self.cx = self.cx - (ges.pos.x - last.x) / (d.sw * d.s)
    self.cy = self.cy - (ges.pos.y - last.y) / (d.sh * d.s)
    -- Pantallas fluidas: se sigue el dedo (con tope de cuadros); e-ink: se repinta al soltar
    if not Gfx.eink() and (not self._pan_draw or now - self._pan_draw > 0.08) then
        self._pan_draw = now
        UIManager:setDirty(self, "ui", self.area)
    end
    return true
end

function Viewer:onPanRelease()
    if self.closed then return true end
    local moved = self._pan_last ~= nil
    self._pan_last, self._pan_seen, self._pan_draw = nil, nil, nil
    if moved and self.z > 1 then self:_dirty() end
    return true
end

function Viewer:onSwipe(_, ges)
    if self.closed or not ges then return true end
    local dir = ges.direction
    if self.z > 1 then
        -- Un arrastre rápido termina en "swipe" sin eventos de pan: se mueve según la dirección y distancia
        local d = self._draw
        if d and not self._pan_seen and dir then
            local dist = tonumber(ges.distance) or 0
            local dx = (dir:find("east") and dist or 0) - (dir:find("west") and dist or 0)
            local dy = (dir:find("south") and dist or 0) - (dir:find("north") and dist or 0)
            self.cx = self.cx - dx / (d.sw * d.s)
            self.cy = self.cy - dy / (d.sh * d.s)
        end
        self._pan_last, self._pan_seen, self._pan_draw = nil, nil, nil
        self:_dirty()
        return true
    end
    if dir == "west" then self:_step(1)
    elseif dir == "east" then self:_step(-1)
    elseif dir == "south" then self:close()
    end
    return true
end

function Viewer:onTap(_, ges)
    if self.closed or not (ges and ges.pos) then return true end
    local pos = ges.pos
    local m = U(10)
    local function hit(r) return Gfx.inside(Geom:new{ x = r.x - m, y = r.y - m, w = r.w + 2 * m, h = r.h + 2 * m }, pos) end
    local item = self:_item()
    if hit(self.close_dimen) then self:close(); return true end
    if item and item.page and Gfx.inside(self.goto_dimen, pos) then
        self:close()
        if self.on_goto then self.on_goto(item.page) end
        return true
    end
    if #self.items > 1 then
        if self.index > 1 and hit(self.prev_dimen) then self:_step(-1); return true end
        if self.index < #self.items and hit(self.next_dimen) then self:_step(1); return true end
    end
    -- Doble toque dentro de la imagen
    if Gfx.inside(self.area, pos) then
        local now = Gfx.monoNow()
        local last = self._last_tap
        if last and now - last.t < DOUBLE_TAP_SECS and math.abs(pos.x - last.x) < U(50) and math.abs(pos.y - last.y) < U(50) then
            self._last_tap = nil
            self:_doubleTap(pos)
        else
            self._last_tap = { t = now, x = pos.x, y = pos.y }
        end
    end
    return true
end

function Viewer:onHold() return true end
function Viewer:onHoldRelease() return true end
function Viewer:onClose() self:close(); return true end
function Viewer:onSetDimensions() self:close() end
function Viewer:onScreenResize() self:close() end
function Viewer:onSetRotationMode() self:close() end

function Viewer:close()
    if self.closed then return end
    self.closed = true
    local thumbnail = self.ui and self.ui.thumbnail
    if thumbnail and thumbnail.cancelPageThumbnailRequests then
        pcall(function() thumbnail:cancelPageThumbnailRequests(self.batch_id) end)
    end
    UIManager:close(self, Gfx.bigMode(), self.dimen)
end

function Viewer:onCloseWidget()
    self.closed = true
    self:_freeSource()
    if self.cache then self.cache:free() end
end

-- ── Dibujo ─────────────────────────────────────────────────────────────────
function Viewer:paintTo(bb, _x, _y)
    local ok, err = pcall(self._paint, self, bb)
    if not ok then logger.warn("page_scrubber pins viewer: error al dibujar:", err) end
end

function Viewer:_paint(bb)
    local COL = Gfx.COLORS
    bb:paintRect(0, 0, self.W, self.H, COL.white)
    self:_paintImage(bb)
    self:_paintBars(bb)
end

-- Igual que PageScrubber:_paintZoomedImage: recorta lo visible de la fuente, lo escala y guarda ese cuadro
function Viewer:_paintImage(bb)
    local COL, C = Gfx.COLORS, self.cache
    local src = self:_active()
    local area = self.area
    if not src then
        local msg = self.failed and _("Could not load this image.") or _("Loading…")
        local sz = C:text(msg, 15, { fg = "muted" }):getSize()
        C:drawCentered(bb, math.floor(self.W / 2), area.y + math.floor((area.h - sz.h) / 2), msg, 15, { fg = "muted" })
        self._draw = nil
        return
    end
    local sw, sh = src:getWidth(), src:getHeight()
    if sw < 1 or sh < 1 then return end

    local base = self:_baseScale()
    local z = self.src and self.z or 1
    local s = base * z
    local vis_w, vis_h = math.min(sw, area.w / s), math.min(sh, area.h / s)
    local sx = Gfx.clamp(self.cx * sw - vis_w / 2, 0, sw - vis_w)
    local sy = Gfx.clamp(self.cy * sh - vis_h / 2, 0, sh - vis_h)
    self.cx, self.cy = (sx + vis_w / 2) / sw, (sy + vis_h / 2) / sh

    local sxi, syi = math.floor(sx), math.floor(sy)
    local cw = math.max(1, math.min(sw - sxi, math.ceil(vis_w)))
    local ch = math.max(1, math.min(sh - syi, math.ceil(vis_h)))
    local dw = math.min(area.w, math.max(1, math.floor(cw * s + 0.5)))
    local dh = math.min(area.h, math.max(1, math.floor(ch * s + 0.5)))

    -- Mismo cuadro que la vez anterior (repintados por otros motivos): se reutiliza, recortar y escalar es lo caro
    local sig = table.concat({ self.src and "s" or "p", self.index, sxi, syi, cw, ch, dw, dh }, "|")
    local rc = self._render
    local scaled = (rc and rc.sig == sig and rc.bb) or nil
    if not scaled then
        local okc, crop = pcall(function()
            local c = Blitbuffer.new(cw, ch, src:getType())
            c:blitFrom(src, 0, 0, sxi, syi, cw, ch)
            return c
        end)
        if not (okc and crop) then return end
        scaled = scaleBB(crop, dw, dh)
        if not scaled then freeBB(crop); return end
        freeBB(rc and rc.bb)
        self._render = { sig = sig, bb = scaled }
    end
    local dx = area.x + math.floor((area.w - dw) / 2)
    local dy = area.y + math.floor((area.h - dh) / 2)
    bb:blitFrom(scaled, dx, dy, 0, 0, dw, dh)
    if z <= 1.05 then bb:paintBorder(dx, dy, dw, dh, math.max(1, U(1)), COL.hair, 0) end
    self._draw = { x = dx, y = dy, s = s, sx = sx, sy = sy, sw = sw, sh = sh }
end

function Viewer:_paintBars(bb)
    local C, COL = self.cache, Gfx.COLORS
    local item = self:_item()
    local W, H = self.W, self.H

    -- Arriba: cerrar | título | Go to page
    local cd = self.close_dimen
    Gfx.pill(bb, cd.x, cd.y, cd.w, cd.h, COL.field)
    C:drawIcon(bb, "x", U(16), "muted", cd.x, cd.y, cd.w, cd.h)

    local has_goto = item and item.page ~= nil
    local side = math.max(cd.x + cd.w, has_goto and (W - self.goto_dimen.x) or 0) + U(14)
    local max_w = W - 2 * side
    if item and max_w > U(60) then
        local title = item.label and (_("Page") .. " " .. item.label) or _("Image")
        local sub = item.note or item.chapter
        local tw = C:text(title, 17, { bold = true, max_w = max_w })
        local tsz = tw:getSize()
        local sub_h = 0
        local sw_
        if sub then
            sw_ = C:text(sub, 13, { fg = "muted", max_w = max_w })
            sub_h = sw_:getSize().h
        end
        local total = tsz.h + (sub and (sub_h + U(1)) or 0)
        local y = math.floor((self.top_h - total) / 2)
        tw:paintTo(bb, math.floor((W - tsz.w) / 2), y)
        if sw_ then sw_:paintTo(bb, math.floor((W - sw_:getSize().w) / 2), y + tsz.h + U(1)) end
    end
    if has_goto then
        local g = self.goto_dimen
        Gfx.pill(bb, g.x, g.y, g.w, g.h, COL.black)
        local lw = C:text(_("Go to page"), 14, { bold = true, fg = "white" })
        local sz = lw:getSize()
        lw:paintTo(bb, g.x + math.floor((g.w - sz.w) / 2), g.y + math.floor((g.h - sz.h) / 2))
    end

    -- Abajo: flechas y puntitos / contador
    local n = #self.items
    if n > 1 then
        if self.index > 1 then
            local p = self.prev_dimen
            Gfx.pill(bb, p.x, p.y, p.w, p.h, COL.field)
            C:drawIcon(bb, "chevron-left", U(18), "muted", p.x, p.y, p.w, p.h)
        end
        if self.index < n then
            local p = self.next_dimen
            Gfx.pill(bb, p.x, p.y, p.w, p.h, COL.field)
            C:drawIcon(bb, "chevron-right", U(18), "muted", p.x, p.y, p.w, p.h)
        end
        local cy = H - self.bot_h + math.floor(self.bot_h / 2)
        if n <= 9 then
            local d, gap = U(8), U(11)
            local total_w = n * d + (n - 1) * gap
            local x = math.floor((W - total_w) / 2)
            for i = 1, n do
                Gfx.pill(bb, x + (i - 1) * (d + gap), cy - math.floor(d / 2), d, d, i == self.index and COL.black or COL.hair)
            end
        else
            local label = self.index .. " / " .. n
            local sz = C:text(label, 14, { fg = "muted" }):getSize()
            C:drawCentered(bb, math.floor(W / 2), cy - math.floor(sz.h / 2), label, 14, { fg = "muted" })
        end
    end
end

return Viewer
