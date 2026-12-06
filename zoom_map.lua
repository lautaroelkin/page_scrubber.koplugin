--[[
    Zoom map (mini mapa), inspirado en el de Glimpse (GlimpseMiniMap): una miniatura de la imagen ENTERA,
    descolorida, con el cuadro que se está viendo ahora resaltado (con los colores de la imagen y un contorno
    negro fino, de esquinas rectas). Dentro de un marco redondeado con contorno negro, sin sombra. Tocar el
    mapa recentra la vista.

    Lo usan los dos lugares donde se hace zoom a una imagen:
      * el panel de detalle del split menu (scrubber_ui.lua)
      * la ventana Pins (pins_view.lua)

    Uso:
      local zm = ZoomMap.new(src, max_w, max_h)          -- src: BlitBuffer de la imagen completa (nil si falla)
      zm:paint(bb, x, y, vx, vy, vw, vh)                 -- (x, y) esquina del mapa; vx, vy, vw, vh: el cuadro visible
                                                         --   como fracción (0..1) de la imagen
      local fx, fy = zm:hit(pos)                         -- fracción de la imagen tocada, o nil si fue afuera
      zm.w, zm.h                                         -- tamaño del mapa (con el marco)
      zm:free()
]]

local Blitbuffer = require("ffi/blitbuffer")
local Device = require("device")
local Screen = Device.screen

local ZoomMap = {}
ZoomMap.__index = ZoomMap

ZoomMap.FADE = 0.68   -- cuánto se descolora hacia el blanco lo que está fuera del cuadro visible (igual que Glimpse)

local function U(n) return Screen:scaleBySize(n) end

local function freeBB(bb)
    if bb and bb.free then pcall(function() bb:free() end) end
end

-- Miniatura RGB32 de src, de w x h
local function makeThumb(src, w, h)
    local scaled
    local okR, RenderImage = pcall(require, "ui/renderimage")
    if okR and RenderImage and RenderImage.scaleBlitBuffer then
        local ok, res = pcall(RenderImage.scaleBlitBuffer, RenderImage, src, w, h, false)
        if ok and res then scaled = res end
    end
    if not scaled then
        local ok, res = pcall(function() return src:scale(w, h) end)
        if ok and res then scaled = res end
    end
    if not scaled then return nil end
    local ok, thumb = pcall(function()
        local t = Blitbuffer.new(w, h, Blitbuffer.TYPE_BBRGB32)
        t:blitFrom(scaled, 0, 0, 0, 0, w, h)
        return t
    end)
    if scaled ~= src then freeBB(scaled) end
    return ok and thumb or nil
end

-- Copia de la miniatura mezclada hacia el blanco
local function makeDim(thumb, w, h, fade)
    local ok, dim = pcall(function()
        local d = thumb:copy()
        local paper = 0xFF
        for py = 0, h - 1 do
            for px = 0, w - 1 do
                local c = d:getPixel(px, py):getColorRGB32()
                d:setPixel(px, py, Blitbuffer.ColorRGB32(
                    math.floor(c.r * (1 - fade) + paper * fade + 0.5),
                    math.floor(c.g * (1 - fade) + paper * fade + 0.5),
                    math.floor(c.b * (1 - fade) + paper * fade + 0.5), 0xFF))
            end
        end
        return d
    end)
    return ok and dim or nil
end

local function blit(bb, img, dx, dy, ox, oy, w, h)
    local okS, Scanner = pcall(require, "image_scanner")
    if okS and Scanner and Scanner.blitImage then
        Scanner.blitImage(bb, img, dx, dy, ox, oy, w, h)   -- en modo oscuro la imagen va invertida (sin negativo)
    else
        bb:blitFrom(img, dx, dy, ox, oy, w, h)
    end
end

function ZoomMap.new(src, max_w, max_h)
    if not (src and src.getWidth) then return nil end
    local sw, sh = src:getWidth(), src:getHeight()
    if sw < 1 or sh < 1 then return nil end
    local border = math.max(1, U(2))
    local iw, ih = math.max(1, max_w - 2 * border), math.max(1, max_h - 2 * border)
    local k = math.min(iw / sw, ih / sh)
    local dw, dh = math.max(1, math.floor(sw * k + 0.5)), math.max(1, math.floor(sh * k + 0.5))
    local bright = makeThumb(src, dw, dh)
    if not bright then return nil end
    local dim = makeDim(bright, dw, dh, ZoomMap.FADE)
    if not dim then freeBB(bright); return nil end
    return setmetatable({
        bright = bright, dim = dim, dw = dw, dh = dh,
        border = border, radius = U(8),
        w = dw + 2 * border, h = dh + 2 * border,
    }, ZoomMap)
end

-- Pinta el mapa con su esquina arriba a la izquierda en (x, y). vx, vy, vw, vh: cuadro visible (fracciones 0..1).
function ZoomMap:paint(bb, x, y, vx, vy, vw, vh)
    local w, h, b = self.w, self.h, self.border
    self.rect = { x = x, y = y, w = w, h = h }
    local okG, Gfx = pcall(require, "pins_gfx")
    local black, white = Blitbuffer.COLOR_BLACK, Blitbuffer.COLOR_WHITE
    local r = math.min(self.radius, math.floor(w / 2), math.floor(h / 2))

    -- Antes de pintar, las 4 esquinas del fondo: el marco redondeado se dibuja encima y las esquinas de
    -- afuera se restauran con lo que había (la imagen)
    local snap
    if okG and Gfx then snap = Gfx.snapCorners(bb, x, y, w, h, r) end

    -- Miniatura descolorida entera
    local ix, iy = x + b, y + b
    blit(bb, self.dim, ix, iy, 0, 0, self.dw, self.dh)

    -- Cuadro visible: con los colores de la imagen y contorno negro fino por adentro, cuadrado (esquinas rectas)
    vx, vy, vw, vh = vx or 0, vy or 0, vw or 1, vh or 1
    local rx = math.max(0, math.min(self.dw - 1, math.floor(vx * self.dw + 0.5)))
    local ry = math.max(0, math.min(self.dh - 1, math.floor(vy * self.dh + 0.5)))
    local rw = math.max(2, math.min(self.dw - rx, math.floor(vw * self.dw + 0.5)))
    local rh = math.max(2, math.min(self.dh - ry, math.floor(vh * self.dh + 0.5)))
    local t = math.max(1, U(2))
    local X, Y = ix + rx, iy + ry
    blit(bb, self.bright, X, Y, rx, ry, rw, rh)
    bb:paintRect(X, Y, rw, t, black)
    bb:paintRect(X, Y + rh - t, rw, t, black)
    bb:paintRect(X, Y, t, rh, black)
    bb:paintRect(X + rw - t, Y, t, rh, black)

    -- Marco redondeado con contorno negro
    if okG and Gfx then
        Gfx.frame(bb, x, y, w, h, r, b, black, white)
        Gfx.restoreCorners(bb, snap)
    else
        pcall(function() bb:paintBorder(x, y, w, h, b, black, 0) end)
    end
end

-- Fracción (0..1) de la imagen que corresponde al punto tocado, o nil si cayó afuera del mapa
function ZoomMap:hit(pos)
    local r = self.rect
    if not (r and pos and pos.x and pos.y) then return nil end
    if pos.x < r.x or pos.x >= r.x + r.w or pos.y < r.y or pos.y >= r.y + r.h then return nil end
    local fx = (pos.x - (r.x + self.border)) / self.dw
    local fy = (pos.y - (r.y + self.border)) / self.dh
    return math.max(0, math.min(1, fx)), math.max(0, math.min(1, fy))
end

function ZoomMap:free()
    freeBB(self.bright); freeBB(self.dim)
    self.bright, self.dim, self.rect = nil, nil, nil
end

return ZoomMap
