-- Fondo "difuminado" del índice y del Review.
--   "checker" = tablero de píxeles negros alternados, como el del Kindle (la página se sigue viendo detrás)
--   "lines"   = las rayas diagonales de antes
local Blitbuffer = require("ffi/blitbuffer")
local Screen = require("device").screen

local M = {}

M.STYLE = "checker"
M.CELL = 2.5    -- tamaño de cada píxel del tablero (antes de escalar): más grande = más visible

local tile -- patrón ya armado, se reutiliza en cada repintado

-- Se dibujan a mano solo las dos primeras filas de celdas; el resto se copia duplicando, que es rápido
local function buildTile(w, h, cell)
    local bb = Blitbuffer.new(w, h, Blitbuffer.TYPE_BB8A)
    local on, off = Blitbuffer.Color8A(0, 0xFF), Blitbuffer.Color8A(0, 0)
    local period = cell * 2
    local seed_h = math.min(period, h)
    for py = 0, seed_h - 1 do
        local row = math.floor(py / cell)
        for px = 0, w - 1 do
            bb:setPixel(px, py, (math.floor(px / cell) + row) % 2 == 0 and on or off)
        end
    end
    local done = seed_h
    while done < h do
        local n = math.min(done, h - done)
        bb:blitFrom(bb, 0, done, 0, 0, w, n)
        done = done + n
    end
    return bb
end

function M.paint(bb, x, y, w, h)
    if w <= 0 or h <= 0 then return end
    if M.STYLE == "lines" then
        bb:hatchRect(x, y, w, h, math.max(1, Screen:scaleBySize(2)), Blitbuffer.COLOR_BLACK, 0.4)
        return
    end
    local cell = math.max(2, math.floor(Screen:scaleBySize(M.CELL) + 0.5))
    local period = cell * 2
    local need_w, need_h = w + period, h + period
    if not tile or tile.cell ~= cell or tile.w < need_w or tile.h < need_h then
        local tw = math.max(need_w, tile and tile.w or 0)
        local th = math.max(need_h, tile and tile.h or 0)
        if tile then tile.bb:free() end
        tile = { bb = buildTile(tw, th, cell), w = tw, h = th, cell = cell }
    end
    -- Alineado a la pantalla: dos zonas contiguas continúan el mismo tablero
    bb:alphablitFrom(tile.bb, x, y, x % period, y % period, w, h)
end

return M
