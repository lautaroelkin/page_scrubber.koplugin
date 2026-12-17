--[[
    page_scrubber.koplugin/pins_view.lua

    "Pin Browser" (antes "Pins"): una ventana chica (flotante) que junta en un solo lugar las páginas que marcaste
    (bookmarks) y las imágenes que dejaste como favoritas. TODO ocurre adentro de la ventana, nada se abre
    a pantalla completa. Tiene dos modos:

      * Visor (el modo con el que abre): sin filtro muestra bookmarks e imágenes MEZCLADOS (ordenados por
        página), ya parado en el más cercano a la página que estás leyendo; a la izquierda del título lleva
        un círculo con el svg relleno del tipo (bookmark / imagen). Los botones bookmark e image de arriba
        filtran (tocar el activo de nuevo vuelve a la mezcla; en el filtro no hay círculo). Flechas /
        deslizar para pasar al anterior o siguiente, "Go to page" para ir a esa página. Las páginas se ven
        sin contorno; las imágenes se pueden agrandar con pinch / spread, mover con un dedo y doble toque.
      * Galería (el svg gallery del control de arriba): todas las páginas marcadas e imágenes en
        una grilla paginada. Cada tarjeta lleva debajo su svg (bookmark o image), la página y el capítulo.
        Tocar una tarjeta vuelve al visor en esa entrada.

    Arriba a la derecha hay un control segmentado de tres svg de LÍNEA: bookmark (gravity-ui--bookmark), pin
    (solo donde existe el tab de imágenes: EPUB) y gallery (la grilla) a la derecha de todo, y el botón
    chevron-down para cerrar. Desde la galería, bookmark y pin sacan de la galería (abren el visor filtrado). En cambio los dos
    contadores de arriba a la izquierda de la galería (bookmark y pin, cada uno con su número) filtran DENTRO de
    la galería: el que no está seleccionado queda con el svg sin relleno y el número en gris; tocar el activo de
    nuevo vuelve a la mezcla. Los svg RELLENOS (gravity-ui--bookmark-fill, image-svgrepo-com) son los del contenido: círculo del
    visor, pie de las tarjetas de la galería, cartel vacío. El título "Pins" lleva delante pin.svg.
    Pie del visor: [anterior] [Go to page] [siguiente]. El botón del split menu (notebook-pen.svg, el mismo
    del scrubber) vive solo en la galería: abajo del todo, centrado. Abre el scrubber en el split menu parado en
    la primera entrada de la hoja que se ve, pero con la página de ORIGEN (donde abriste Pins) intacta.
    Tamaño: el alto de la ventana es fijo (PORTRAIT_H_FRAC) y el ancho sale de la proporción de la página.
    Los botones de filtro bookmark / pin van en la pastilla solo si se activan en los ajustes (Reading Pop-Ups >
    Pin Browser menu > Filter buttons); por defecto está apagado y la pastilla solo lleva la galería. Ahí
    también se elige el tamaño de la ventana (Small / Medium / Large) y si abre en el visor o en la galería.
    Quitar: mantener apretada la imagen / página (visor) o la tarjeta (galería). En el visor el escenario gris
    pasa a negro; en la galería el contorno de la tarjeta pasa a negro. Sale un cartel de una sola fila
    ("Remove pin" / "Remove bookmark"), entero y centrado respecto de lo apretado (visor: abajo del escenario;
    galería: debajo de la tarjeta); tocarlo quita (imagen: quita
    el favorito; página: quita el bookmark, con la misma rutina del botón de basura del split), tocar en otro
    lado cancela.
    Modo oscuro: las imágenes se pintan invertidas (Scanner.blitImage) para no verse en negativo.
    La ventana queda en la esquina que se elige en los ajustes (Reading Menus > Position of pin browser menu;
    por defecto abajo a la derecha), separada de los bordes de la pantalla, con contorno en los cuatro
    lados y la misma sombra del Quick Menu alrededor.

    Páginas nítidas: la página del visor se pide a ReaderThumbnail EXACTAMENTE del tamaño en que se dibuja
    (mismo método y mismo processTile que el split menu: alto a partir de la proporción de la pantalla,
    sin reescalar al pintar). Mientras llega se muestra un marcador blanco con la forma de la página, nunca
    una miniatura chica estirada (eso era lo que se veía borroso). Las páginas vecinas se precargan.

    Qué se reutiliza (no se inventó nada):
      - bookmarks: misma lógica que PageScrubber:_getAllBookmarks / _getNumericalPage (scrubber_ui.lua)
      - número de página visible: misma lógica que PageScrubber:_getDisplayPageInfo
      - páginas: ui.thumbnail:getPageThumbnail con lotes "page_scrubber_*" (así también las toma el
        render en el mismo proceso de scrubber_thumbs.lua en Android)
      - imágenes: image_scanner.lua (getBook, decodeFit, decodeSource)
      - zoom: copia del panel de detalle del split (scrubber_ui.lua: _paintZoomedImage, _imgZoomApply,
        _imgZoomPan, doble toque): se decodifica UNA vez, se recorta lo visible y ese cuadro se guarda mientras
        no cambie; en e-ink se refresca solo al soltar. Con zoom la imagen ocupa TODA la ventana (tapa
        encabezado y pie), el contorno se redibuja encima y las 4 esquinas se guardan / restauran
        (_snapCorners / _restoreCorners). Un botón con undo.svg (arriba a la derecha) sale del zoom
      - salto de página: la misma secuencia de PageScrubber:_commitGoto
      - esquinas, fuentes e íconos: svg_picker.kit, ps_sheet.lua, scrubber_ui.lua (vía pins_gfx.lua)

      require("pins_view").open(ui)
]]--

local Blitbuffer     = require("ffi/blitbuffer")
local Device         = require("device")
local Event          = require("ui/event")
local Geom           = require("ui/geometry")
local GestureRange   = require("ui/gesturerange")
local InputContainer = require("ui/widget/container/inputcontainer")
local UIManager      = require("ui/uimanager")
local logger         = require("logger")
local Gfx            = require("pins_gfx")
local Scanner        = require("image_scanner")
local ScrubberState  = require("scrubber_state")

local Screen = Device.screen
local U = Gfx.U
local _ = require("ps_i18n").gettext   -- cargador único de traducciones (ver ps_i18n.lua)

local M = {}

-- Ajustes de la ventana (un solo lugar para probar en el Kindle / el celular)
local PORTRAIT_H_FRAC  = 0.78    -- alto de la ventana en vertical (fracción del alto de pantalla); el ANCHO sale de la página

-- ═══════════════════════════════════════════════════════════════════════════
-- DATOS
-- ═══════════════════════════════════════════════════════════════════════════

local function totalPages(ui)
    local ok, n = pcall(function() return ui.document:getPageCount() end)
    return (ok and tonumber(n)) or 1
end

local function currentPage(ui)
    local p = ui.view and ui.view.state and ui.view.state.page
    if type(p) ~= "number" or p < 1 then
        local ok, res = pcall(function() return ui.document:getCurrentPage() end)
        p = ok and res or nil
    end
    return tonumber(p)
end

-- Igual que PageScrubber:_getNumericalPage: en reflowables manda el xpointer (el pageno guardado queda viejo
-- cuando cambia el layout)
local function numericalPage(ui, v)
    if type(v) ~= "table" then return nil end
    local doc = ui and ui.document
    if doc and type(doc.getPageFromXPointer) == "function" then
        for _, xp in ipairs({ v.page, v.pos0, v.xpointer }) do
            if type(xp) == "string" and not tonumber(xp) then
                local ok, res = pcall(function() return doc:getPageFromXPointer(xp) end)
                if ok and type(res) == "number" then return res end
            end
        end
    end
    if v.pageno and tonumber(v.pageno) then return tonumber(v.pageno) end
    local function try_convert(xp)
        if not xp then return nil end
        if tonumber(xp) then return tonumber(xp) end
        if doc and doc.getPageFromXPointer then
            local ok, res = pcall(function() return doc:getPageFromXPointer(xp) end)
            if ok and type(res) == "number" then return res end
        end
        return nil
    end
    return try_convert(v.page) or try_convert(v.pos0) or try_convert(v.xpointer)
end

-- Número de página tal como lo ve el lector (páginas estables / etiquetas del libro). Mismos pasos que
-- PageScrubber:_getDisplayPageInfo.
local function displayPage(ui, raw_page, cache)
    if cache[raw_page] then return cache[raw_page] end
    local fallback = tostring(raw_page)
    local pagemap, doc = ui.pagemap, ui.document
    local has_labels = false
    if pagemap then
        if type(pagemap.wantsPageLabels) == "function" and pagemap:wantsPageLabels() then
            has_labels = true
        elseif type(pagemap.hasPageLabels) == "function" and pagemap:hasPageLabels() then
            has_labels = true
        end
    end
    if not has_labels then
        cache[raw_page] = fallback
        return fallback
    end

    local label
    if doc and type(doc.getPageXPointer) == "function" and pagemap and type(pagemap.getXPointerPageLabel) == "function" then
        local ok_xp, xp = pcall(doc.getPageXPointer, doc, raw_page)
        if ok_xp and xp then
            local ok_l, lbl = pcall(pagemap.getXPointerPageLabel, pagemap, xp, true)
            if ok_l and lbl and lbl ~= "" then label = lbl end
        end
        -- La etiqueta puede cambiar a mitad de pantalla: se mira el límite con la página siguiente
        local cand
        local ok_n, nxp = pcall(doc.getPageXPointer, doc, raw_page + 1)
        if ok_n and nxp then
            local ok_c, clbl = pcall(pagemap.getXPointerPageLabel, pagemap, nxp, true)
            if ok_c and clbl and clbl ~= "" then cand = clbl end
        elseif type(pagemap.getLastPageLabel) == "function" then
            local ok_l, llbl = pcall(pagemap.getLastPageLabel, pagemap, true)
            if ok_l and llbl and llbl ~= "" then cand = llbl end
        end
        if cand and cand ~= label and type(pagemap.getPageLabelProps) == "function" then
            local ok_p, _idx, label_pn = pcall(pagemap.getPageLabelProps, pagemap, cand)
            if ok_p and label_pn and label_pn == raw_page then label = cand end
        end
    end
    if not label and doc and type(doc.getPageLabel) == "function" then
        local ok, lbl = pcall(doc.getPageLabel, doc, raw_page)
        if ok and lbl and lbl ~= "" then label = lbl end
    end
    if not label and pagemap and type(pagemap.getPageLabel) == "function" then
        local ok, lbl = pcall(pagemap.getPageLabel, pagemap, raw_page, true)
        if ok and lbl and lbl ~= "" then label = lbl end
    end
    if label and pagemap and type(pagemap.cleanPageLabel) == "function" then
        local ok, cleaned = pcall(pagemap.cleanPageLabel, pagemap, label)
        if ok and cleaned and cleaned ~= "" then label = cleaned end
    end
    cache[raw_page] = label and tostring(label) or fallback
    return cache[raw_page]
end

-- Página donde está el libro ahora, con la MISMA fórmula con la que ScrubberUI fija su página de origen
-- (scrubber_ui.lua: reader_cur_page). Es la que se le pasa al scrubber como initial_origin.
local function readerPage(ui)
    local doc = ui and ui.document
    return (ui.rolling and ui.rolling.current_page)
        or (ui.view and ui.view.state and ui.view.state.page)
        or (doc and doc.getCurrentPage and doc:getCurrentPage())
        or 1
end

local function chapterOf(ui, page)
    local toc = ui.toc
    if toc and type(toc.getTocTitleByPage) == "function" then
        local ok, t = pcall(toc.getTocTitleByPage, toc, page)
        if ok and type(t) == "string" and t ~= "" then return t end
    end
    return nil
end

local function oneLine(s)
    if type(s) ~= "string" then return nil end
    s = s:gsub("%s+", " "):gsub("^ ", ""):gsub(" $", "")
    return s ~= "" and s or nil
end

-- Bookmarks del libro (solo páginas marcadas, no highlights). Misma extracción que
-- PageScrubber:_getAllBookmarks, y de paso se guarda la nota si la tiene.
local function collectBookmarks(ui, label_cache)
    local tp = totalPages(ui)
    local map = {}
    local function add_page(p, v)
        if type(p) ~= "number" or p < 1 or p > tp then return end
        p = math.floor(p)
        local e = map[p]
        if not e then e = { kind = "page", page = p }; map[p] = e end
        if type(v) == "table" and not e.note then e.note = oneLine(v.note) end
    end
    local function extract(list, strict_bookmark_only)
        if type(list) ~= "table" then return end
        for k, v in pairs(list) do
            if type(v) == "table" then
                local is_bm = (v.bookmark == true) or (v.type == "bookmark")
                local has_drawer = v.drawer ~= nil
                if not strict_bookmark_only or is_bm or (not has_drawer and not v.highlight) then
                    local p = numericalPage(ui, v)
                    if p then add_page(p, v) end
                end
            else
                if type(k) == "number" and (type(v) == "string" or type(v) == "boolean") then add_page(k) end
            end
        end
    end
    pcall(function() extract(ui.doc_props and ui.doc_props.bookmarks, false) end)
    pcall(function() extract(ui.bookmark and ui.bookmark._bookmarks, false) end)
    pcall(function() extract(ui.bookmark and ui.bookmark.bookmarks, false) end)
    pcall(function() extract(ui.annotation and ui.annotation.annotations, true) end)

    local list = {}
    for _p, e in pairs(map) do list[#list + 1] = e end
    table.sort(list, function(a, b) return a.page < b.page end)
    for _i, e in ipairs(list) do
        e.label = displayPage(ui, e.page, label_cache)
        e.chapter = chapterOf(ui, e.page)
    end
    return list
end

-- Imágenes favoritas (las mismas que marca el tab Images del split). Solo EPUB, como el resto de ese tab.
-- No se corta en la página del lector: una favorita ya la viste cuando la marcaste.
local function collectImages(ui, label_cache)
    if not Scanner.isSupported(ui) then return {} end
    local book = Scanner.getBook(ui)
    local fav = book and book.fav
    if type(fav) ~= "table" or next(fav) == nil then return {} end

    -- El número de página solo vale si el layout de la última búsqueda es el de ahora (misma firma que
    -- images_tab.lua: _imgSig); si cambió la fuente / márgenes, esa página ya no corresponde.
    local sc = book.scan
    local sig = table.concat({ tostring(totalPages(ui)), tostring(Screen:getDPI()),
                               tostring(Screen:getWidth()), tostring(Screen:getHeight()) }, "|")
    local sig_ok = sc and sc.sig == sig
    local by_path = {}
    if sc and type(sc.items) == "table" then
        for _i, it in ipairs(sc.items) do
            if it.path then by_path[it.path] = it end
        end
    end

    local list = {}
    for path, on in pairs(fav) do
        if on then
            local it = by_path[path] or { path = path }
            local page = sig_ok and tonumber(it.page) or nil
            -- Marcada con el cartel del libro: guarda la página y la firma del layout (no hace falta escanear)
            if not page and type(on) == "table" and on.sig == sig then page = tonumber(on.page) end
            local e = { kind = "image", path = path, img = it, page = page, seq = tonumber(it.seq) or 0 }
            if page then
                e.label = displayPage(ui, page, label_cache)
                e.chapter = chapterOf(ui, page)
            end
            list[#list + 1] = e
        end
    end
    table.sort(list, function(a, b)
        if (a.page ~= nil) ~= (b.page ~= nil) then return a.page ~= nil end   -- sin página, al final
        if a.page and b.page and a.page ~= b.page then return a.page < b.page end
        if a.seq ~= b.seq then return a.seq < b.seq end
        return tostring(a.path) < tostring(b.path)
    end)
    return list
end

-- Salto de página: la misma secuencia de PageScrubber:_commitGoto (la posición de origen queda en la pila de
-- "volver" de KOReader, y una red de seguridad vuelve a fijar la página si algo mueve el libro).
local function jumpTo(ui, page)
    if not (ui and ui.document and page) then return end
    local function applyGoto()
        if ui.view and ui.view.state then ui.view.state.page = -1 end
        if ui.rolling then ui.rolling.current_page = nil end
        if ui.paging then ui.paging.current_page = nil end
        ui:handleEvent(Event:new("GotoPage", page))
        UIManager:setDirty(nil, "full")
    end
    UIManager:nextTick(function()
        if not (ui and ui.document) then return end
        if page ~= currentPage(ui) then
            pcall(function()
                if ui.link and ui.link.addCurrentLocationToStack then ui.link:addCurrentLocationToStack() end
            end)
        end
        applyGoto()
        UIManager:scheduleIn(0.16, function()
            if not (ui and ui.document) then return end
            local actual = (ui.rolling and ui.rolling.current_page)
                or (ui.view and ui.view.state and ui.view.state.page)
                or (ui.document.getCurrentPage and ui.document:getCurrentPage())
            if actual and tonumber(actual) ~= tonumber(page) then applyGoto() end
        end)
    end)
end
M.jumpTo = jumpTo

-- Copia una miniatura que entrega ReaderThumbnail (igual que processTile de scrubber_ui.lua: se aísla la
-- memoria para no depender de la caché del motor).
local function processTile(tile, req_w, req_h)
    if not tile or not tile.bb then return nil end
    local ok_dim, w, h = pcall(function() return tile.bb:getWidth(), tile.bb:getHeight() end)
    if not ok_dim or not w or not h or w <= 0 or h <= 0 then return nil end
    if w > req_w + 4 or h > req_h + 4 then
        local f = math.min(req_w / w, req_h / h)
        local nw, nh = math.max(1, math.floor(w * f)), math.max(1, math.floor(h * f))
        local ok, scaled = pcall(function() return tile.bb:scale(nw, nh) end)
        if ok and scaled then return scaled end
    end
    local ok_cp, copied = pcall(function() return tile.bb:copy() end)
    if ok_cp and copied then return copied end
    return nil
end

local function freeBB(bb)
    if bb then pcall(function() bb:free() end) end
end


-- ═══════════════════════════════════════════════════════════════════════════
-- AYUDAS DE LA VENTANA
-- ═══════════════════════════════════════════════════════════════════════════
local THUMB_CACHE_MAX = 36   -- miniaturas de la galería
local BIG_CACHE_MAX   = 6    -- páginas del visor (la actual y sus vecinas)
local IMG_CACHE_MAX   = 24
local ZOOM_MAX        = 6
local DOUBLE_TAP_ZOOM = 2.5
local DOUBLE_TAP_SECS = 0.5   -- igual que el panel de detalle del split
local IMG_SRC_MAX     = 2048   -- lado máximo (px) de la imagen decodificada (igual que scrubber_ui.lua)

-- "all" = visor sin filtro (bookmarks e imágenes mezclados); "gallery" = la grilla
local TAB_IDS = { "all", "gallery", "bookmarks", "images" }

-- Lado máximo de la fuente de una imagen: como mucho el doble del lado mayor de la pantalla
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

-- Páginas marcadas e imágenes juntas, ordenadas por página (las imágenes sin página, al final)
local function mergeAll(bookmarks, images)
    local list = {}
    for _i, e in ipairs(bookmarks) do list[#list + 1] = e end
    for _i, e in ipairs(images) do list[#list + 1] = e end
    table.sort(list, function(a, b)
        if (a.page ~= nil) ~= (b.page ~= nil) then return a.page ~= nil end
        if a.page and b.page and a.page ~= b.page then return a.page < b.page end
        if a.kind ~= b.kind then return a.kind == "page" end
        local sa, sb = a.seq or 0, b.seq or 0
        if sa ~= sb then return sa < sb end
        return tostring(a.path or "") < tostring(b.path or "")
    end)
    return list
end

-- La entrada más cercana a una página (la primera si empatan): con eso la ventana abre ya mostrando algo
local function nearestIndex(list, page)
    if not page or #list == 0 then return 1 end
    local best, best_d
    for i, it in ipairs(list) do
        if it.page then
            local d = math.abs(it.page - page)
            if not best_d or d < best_d then best, best_d = i, d end
        end
    end
    return best or 1
end

-- ═══════════════════════════════════════════════════════════════════════════
-- LA VENTANA
-- ═══════════════════════════════════════════════════════════════════════════
-- Dos tipos de svg: de LÍNEA en los botones de arriba, RELLENOS en el contenido (círculo, galería)
local BM_LINE  = "gravity-ui--bookmark"        -- botón de arriba: bookmarks
local IMG_LINE = "image"                       -- botón de arriba: imágenes
local BM_ICON  = "gravity-ui--bookmark-fill"   -- contenido: página marcada
local IMG_ICON = "pin-filled"                  -- contenido: imagen

-- Quita el bookmark de una página con la misma rutina que usa el botón de basura del split
-- (PageScrubber:_removeBookmarkDirectly); solo necesita `ui` y la conversión a número de página.
local function removeBookmark(ui, page)
    local okM, PageScrubber = pcall(require, "scrubber_ui")
    if not (okM and type(PageScrubber) == "table" and PageScrubber._removeBookmarkDirectly) then return false end
    local shim = { ui = ui, _getNumericalPage = function(_s, item) return numericalPage(ui, item) end }
    local ok, removed = pcall(PageScrubber._removeBookmarkDirectly, shim, page)
    if not (ok and removed) then return false end
    -- La orejita del libro: se actualiza si la página marcada es la que se ve
    pcall(function()
        if ui.bookmark and ui.bookmark.setDogearVisibility then
            ui.bookmark:setDogearVisibility(ui.rolling and ui.document:getXPointer() or ui:getCurrentPage())
        end
    end)
    return true
end

local Pins = InputContainer:extend{
    modal = true,
    name = "page_scrubber_pins",
    ui = nil,
}

function Pins:init()
    local W, H = Screen:getWidth(), Screen:getHeight()
    self.W, self.H = W, H
    self.dimen = Geom:new{ x = 0, y = 0, w = W, h = H }   -- todo el alto: un toque afuera de la ventana la cierra
    self.cache = Gfx.newCache()
    self.label_cache = {}
    self.origin = currentPage(self.ui)
    self.origin_page = readerPage(self.ui)   -- la que recibe el split menu como página de origen

    local bookmarks = collectBookmarks(self.ui, self.label_cache)
    local images = collectImages(self.ui, self.label_cache)
    -- El tab de imágenes solo existe donde el escáner funciona (EPUB), igual que en el split
    self.has_images = Scanner.isSupported(self.ui) and true or false
    -- "gallery" junta las páginas marcadas y las imágenes
    -- "all" (visor sin filtro) y "gallery" (grilla) llevan lo mismo: páginas marcadas e imágenes juntas
    self.data = { bookmarks = bookmarks, images = images,
                  all = mergeAll(bookmarks, images), gallery = mergeAll(bookmarks, images) }
    -- Sin los botones de filtro (ajuste "Filter buttons", apagado por defecto) solo queda el botón de la galería;
    -- la mezcla ya muestra todo
    local show_filters = G_reader_settings and G_reader_settings:readSetting("page_scrubber_pin_browser_filters") == true
    if not show_filters then
        self.tab_ids = { "gallery" }
    else
        -- El botón de la galería va a la derecha de todo: bookmark | pin | galería
        self.tab_ids = self.has_images and { "bookmarks", "images", "gallery" } or { "bookmarks", "gallery" }
    end
    -- Abre en el visor SIN filtro: bookmarks e imágenes mezclados (ningún botón de arriba queda marcado)
    self.tab = "all"
    self.last_viewer_tab = "all"
    self.mode = "viewer"   -- "viewer" | "gallery"
    self.gallery_filter = nil   -- filtro DENTRO de la galería: nil (mezcla) | "bookmarks" | "images"

    -- Qué entrada se ve en el visor (por tab) y qué hoja de la galería: abre en la más cercana a donde lees
    self.index, self.gallery_page = {}, {}
    for _i, id in ipairs(TAB_IDS) do
        self.index[id] = nearestIndex(self.data[id] or {}, self.origin)
        self.gallery_page[id] = 1
    end

    -- Galería
    self.thumbs, self.thumb_order = {}, {}   -- página -> bb de la miniatura
    self.pending, self.failed = {}, {}
    self.img_bbs, self.img_order, self.img_failed = {}, {}, {}
    -- Visor: páginas grandes (se piden del tamaño exacto en que se dibujan)
    self.big, self.big_order = {}, {}
    self.big_pending, self.big_failed = {}, {}
    self.z, self.cx, self.cy = 1, 0.5, 0.5
    self.batch_id = "page_scrubber_pins_" .. tostring(os.time()) .. "_" .. tostring(math.random(10000))
    self.v_loading = #self:_items() > 0

    self.ges_events = {
        Tap   = { GestureRange:new{ ges = "tap",   range = self.dimen } },
        Swipe = { GestureRange:new{ ges = "swipe", range = self.dimen } },
        Pan         = { GestureRange:new{ ges = "pan",         range = self.dimen } },
        PanRelease  = { GestureRange:new{ ges = "pan_release", range = self.dimen } },
        -- Los demás gestos se tragan: sin esto el libro de abajo los recibiría
        Hold        = { GestureRange:new{ ges = "hold",        range = self.dimen } },
        HoldRelease = { GestureRange:new{ ges = "hold_release", range = self.dimen } },
        Pinch       = { GestureRange:new{ ges = "pinch",       range = self.dimen } },
        Spread      = { GestureRange:new{ ges = "spread",      range = self.dimen } },
    }
    self.key_events = self.key_events or {}
    if Device:hasKeys() then
        self.key_events.Close = { { Device.input.group.Back } }
    end

    self:_layout()
    -- Abre directo en la galería si así se eligió en los ajustes (Pin Browser menu > Open in)
    if G_reader_settings and G_reader_settings:readSetting("page_scrubber_pin_browser_open_in") == "gallery" then
        self.tab, self.mode = "gallery", "gallery"
        self.gallery_page.gallery = math.max(1, math.ceil((self.index.gallery or 1) / self.per_page))
        self.v_loading = #self:_items() > 0
    end
    self:_afterShown()
end

-- ── Medidas ────────────────────────────────────────────────────────────────
function Pins:_layout()
    local W, H, C = self.W, self.H, self.cache
    local landscape = W > H
    local p = U(16)
    self.pad = p
    self.radius = U(26)
    self.line = math.max(1, U(1))

    -- La ventana: chica, en la esquina de abajo a la derecha pero separada de los bordes de la pantalla
    -- (margen abajo y a la derecha), con contorno en los cuatro lados
    local margin = U(12)
    self.margin = margin
    local hh, foot_h = U(44), U(44)
    local stage_pad = U(8)
    -- El ancho sale de la PÁGINA que se muestra: se fija el alto de la ventana y el ancho es el que necesita
    -- una página con la proporción de la pantalla (celular: más angosta; Kindle: algo más ancha), nunca más
    -- que el máximo ni menos que lo que piden el encabezado y el pie.
    -- Tamaño elegido en los ajustes (Pin Browser menu > Size): Medium es el de siempre
    local size_pref = G_reader_settings and G_reader_settings:readSetting("page_scrubber_pin_browser_size") or "medium"
    local size_k = (size_pref == "small") and 0.86 or (size_pref == "large") and 1.12 or 1
    local ch = landscape and math.floor(H * 0.88 * size_k) or math.floor(H * PORTRAIT_H_FRAC * size_k)
    ch = math.min(ch, H - 2 * margin)
    local chrome_v = 2 * p + hh + U(8) + U(26) + foot_h + 2 * stage_pad
    local ar = H / W
    local ideal_tw = math.floor(math.max(U(60), ch - chrome_v) / ar)
    local min_cw = U(300)
    local max_cw = landscape and math.min(math.floor(W * 0.62), U(560)) or math.min(math.floor(W * 0.88), U(460))
    local cw = ideal_tw + 2 * stage_pad + 2 * p
    cw = math.max(min_cw, math.min(cw, max_cw))
    cw = math.min(cw, W - 2 * margin)
    -- Esquina elegida en los ajustes (Reading Menus > Position of pin browser menu); por defecto abajo a la derecha
    local pos_pref = G_reader_settings and G_reader_settings:readSetting("page_scrubber_pin_browser_position") or "bottom_right"
    local left = (pos_pref == "top_left" or pos_pref == "bottom_left")
    local top = (pos_pref == "top_left" or pos_pref == "top_right")
    local cx = left and margin or (W - margin - cw)
    local cy = top and margin or (H - margin - ch)
    self.card = Geom:new{ x = cx, y = cy, w = cw, h = ch }
    -- Región que se refresca: la tarjeta más el alcance de la sombra (igual que el Quick Menu, que expande 8)
    local sp = U(Gfx.SHADOW_BLUR + Gfx.SHADOW_DY) + U(2)
    local rx, ry = math.max(0, cx - sp), math.max(0, cy - sp)
    self.region = Geom:new{ x = rx, y = ry, w = math.min(W, cx + cw + sp) - rx, h = math.min(H, cy + ch + sp) - ry }
    self.inner_x, self.inner_w = cx + p, cw - 2 * p
    local bottom = cy + ch - p
    self.bottom = bottom

    -- Encabezado: título y subtítulo a la izquierda; a la derecha el control segmentado y cerrar
    self.head_y, self.head_h = cy + p, hh
    local btn = U(36)
    local by = cy + p + math.floor((hh - btn) / 2)
    self.btn_d = btn
    self.close_dimen = Geom:new{ x = cx + cw - p - btn, y = by, w = btn, h = btn }

    -- Control segmentado, todo con svg: galería | página (bookmarks) | imagen
    local ico_w = (#self.tab_ids > 2) and U(40) or U(44)   -- con tres botones cada uno es un poco más angosto
    local seg_w = ico_w * #self.tab_ids
    local seg_x = self.close_dimen.x - U(10) - seg_w
    self.seg = Geom:new{ x = seg_x, y = by, w = seg_w, h = btn }
    self.tab_dimens = {}
    local sx = seg_x
    for i, id in ipairs(self.tab_ids) do
        self.tab_dimens[id] = Geom:new{ x = sx, y = by, w = ico_w, h = btn }
        sx = sx + ico_w
    end

    -- Con las tabs arriba, el espacio de la fila de abajo lo usa el contenido
    local y = cy + p + hh + U(8)
    self.body_top = y
    self.body = Geom:new{ x = self.inner_x, y = y, w = self.inner_w, h = math.max(U(60), bottom - y) }

    -- ── Visor ──
    self.foot_y, self.foot_h = bottom - foot_h, foot_h
    self.v_dots_cy = self.foot_y - U(8) - U(5)
    local stage_bottom = self.foot_y - U(26)
    self.stage = Geom:new{ x = self.inner_x, y = y, w = self.inner_w, h = math.max(U(80), stage_bottom - y) }
    self.stage_pad = stage_pad
    self.stage_inner = Geom:new{ x = self.stage.x + self.stage_pad, y = self.stage.y + self.stage_pad,
                                 w = self.stage.w - 2 * self.stage_pad, h = self.stage.h - 2 * self.stage_pad }
    -- Tamaño de la página del visor: mismo método que el split menu (el alto sale de la proporción de la
    -- pantalla) y se pide exactamente de este tamaño, así que se pinta 1:1 y se ve nítida
    local tw = math.min(self.stage_inner.w, math.floor(self.stage_inner.h / ar))
    self.tile_w = math.max(1, tw)
    self.tile_h = math.max(1, math.floor(self.tile_w * ar))
    -- Pie: [anterior] [Go to page] [siguiente]
    --      (sin flechas si hay una sola entrada: [Go to page] solo)
    local gap = U(10)
    self.prev_dimen  = Geom:new{ x = self.inner_x, y = self.foot_y, w = foot_h, h = foot_h }
    self.next_dimen  = Geom:new{ x = self.inner_x + self.inner_w - foot_h, y = self.foot_y, w = foot_h, h = foot_h }
    local goto_x = self.prev_dimen.x + foot_h + gap
    self.goto_nav    = Geom:new{ x = goto_x, y = self.foot_y, w = self.next_dimen.x - gap - goto_x, h = foot_h }
    self.goto_solo   = Geom:new{ x = self.inner_x, y = self.foot_y, w = self.inner_w, h = foot_h }

    -- ── Galería: se elige la cantidad de columnas para que entren al menos dos filas (si se puede) ──
    -- Abajo del todo, centrado: el botón del split menu (solo existe en la galería); encima, los puntitos
    local gdots_h = U(18)
    self.split_dimen = Geom:new{ x = cx + math.floor((cw - foot_h) / 2), y = bottom - foot_h, w = foot_h, h = foot_h }
    local dots_bottom = self.split_dimen.y - U(8)
    self.g_dots_cy = dots_bottom - math.floor(gdots_h / 2)
    self.g_dots_dimen = Geom:new{ x = cx, y = dots_bottom - gdots_h - U(6), w = cw, h = gdots_h + U(12) }
    local grid_top = y
    local grid_bottom = dots_bottom - gdots_h - U(8)
    local avail_h = grid_bottom - grid_top
    local gap_x, gap_y = U(12), U(12)
    local cap_h = C:text("Ag", 16, { bold = true }):getSize().h + C:text("Ag", 14):getSize().h + U(10)
    local car = Gfx.clamp(H / W, 0.62, 1.55)   -- alto / ancho de una página
    local best
    for cols = 3, 5 do
        local tw_c = math.floor((self.inner_w - gap_x * (cols - 1)) / cols)
        if best and tw_c < U(78) then break end
        local th_c = math.floor(tw_c * car)
        local rows = math.floor((avail_h + gap_y) / (th_c + cap_h + gap_y))
        best = { cols = cols, tw = tw_c, th = th_c, rows = rows }
        if rows >= 2 then break end
    end
    if best.rows < 1 then
        best.rows = 1
        best.th = math.max(U(60), avail_h - cap_h)
    end
    self.cols, self.rows, self.tw, self.th = best.cols, best.rows, best.tw, best.th
    self.cap_h, self.gap_x, self.gap_y = cap_h, gap_x, gap_y
    self.per_page = self.cols * self.rows
    self.corner = U(12)
    self.img_inset = U(8)

    local block_w = self.cols * self.tw + (self.cols - 1) * gap_x
    local block_h = self.rows * (self.th + cap_h) + (self.rows - 1) * gap_y
    self.grid_x = cx + math.floor((cw - block_w) / 2)
    self.grid_y = grid_top + math.max(0, math.floor((avail_h - block_h) / 2))
end

-- ── Listas ─────────────────────────────────────────────────────────────────
function Pins:_items()
    -- En la galería, los contadores de arriba a la izquierda filtran la grilla (sin salir de la galería)
    if self.tab == "gallery" and self.gallery_filter then return self.data[self.gallery_filter] or {} end
    return self.data[self.tab] or {}
end

function Pins:_item() return self:_items()[self.index[self.tab]] end

function Pins:_pageCount()
    return math.max(1, math.ceil(#self:_items() / self.per_page))
end

-- Entradas visibles en la hoja actual de la galería, con su recuadro: { item, x, y, index }
function Pins:_visible()
    local items = self:_items()
    local first = (self.gallery_page[self.tab] - 1) * self.per_page
    local out = {}
    for i = 1, self.per_page do
        local item = items[first + i]
        if not item then break end
        local col, row = (i - 1) % self.cols, math.floor((i - 1) / self.cols)
        out[#out + 1] = {
            item = item, index = first + i,
            x = self.grid_x + col * (self.tw + self.gap_x),
            y = self.grid_y + row * (self.th + self.cap_h + self.gap_y),
        }
    end
    return out
end

function Pins:_cellDimen(v)
    return Geom:new{ x = v.x - U(2), y = v.y - U(2), w = self.tw + U(4), h = self.th + self.cap_h + U(4) }
end

function Pins:_titleOf(item)
    return item.label and (_("Page") .. " " .. item.label) or _("Image")
end

-- ── Cachés ─────────────────────────────────────────────────────────────────
-- LRU simple: `keep` son las claves que no se pueden soltar (lo que está en pantalla)
function Pins:_remember(store, order, key, bb, max, keep)
    if store[key] then freeBB(store[key]) end
    store[key] = bb
    for i = #order, 1, -1 do if order[i] == key then table.remove(order, i) end end
    order[#order + 1] = key
    if #order > max then
        keep = keep or {}
        keep[key] = true
        local i = 1
        while #order > max and i <= #order do
            local k = order[i]
            if keep[k] then i = i + 1 else freeBB(store[k]); store[k] = nil; table.remove(order, i) end
        end
    end
end

function Pins:_visibleKeep(field)
    local keep = {}
    for _i, v in ipairs(self:_visible()) do
        if field == "page" and v.item.kind == "page" then keep[v.item.page] = true end
        if field == "path" and v.item.kind == "image" then keep[v.item.path] = true end
    end
    return keep
end

function Pins:_refreshCell(item)
    if self.closed or self.mode ~= "gallery" then return end
    for _i, v in ipairs(self:_visible()) do
        if v.item == item or (item.kind == "page" and v.item.kind == "page" and v.item.page == item.page) then
            UIManager:setDirty(self, "ui", self:_cellDimen(v))
            self:_settle()
            return
        end
    end
end

-- ── Galería: miniaturas e imágenes ─────────────────────────────────────────
function Pins:_requestThumbs()
    if self.closed or self.mode ~= "gallery" then return end
    local thumbnail = self.ui and self.ui.thumbnail
    if not (thumbnail and thumbnail.getPageThumbnail) then return end
    for _i, v in ipairs(self:_visible()) do
        local item = v.item
        local p = item.page
        if item.kind == "page" and p and not self.thumbs[p] and not self.pending[p] and not self.failed[p] then
            self.pending[p] = true
            thumbnail:getPageThumbnail(p, self.tw, self.th, self.batch_id, function(tile)
                self.pending[p] = nil
                if self.closed then return end
                local bb = processTile(tile, self.tw, self.th)
                if bb then
                    self:_remember(self.thumbs, self.thumb_order, p, bb, THUMB_CACHE_MAX, self:_visibleKeep("page"))
                else
                    self.failed[p] = true
                end
                self:_refreshCell(item)
            end)
        end
    end
end

-- Las imágenes se decodifican de a una por turno para no congelar la interfaz
function Pins:_pumpImages()
    if self.closed or self.mode ~= "gallery" or self._img_busy then return end
    local target
    for _i, v in ipairs(self:_visible()) do
        local it = v.item
        if it.kind == "image" and not self.img_bbs[it.path] and not self.img_failed[it.path] then target = it; break end
    end
    if not target then return end
    self._img_busy = true
    UIManager:scheduleIn(0.05, function()
        self._img_busy = false
        if self.closed then return end
        local key = target.path
        local ok, bb = pcall(Scanner.decodeFit, self.ui, target.img,
            self.tw, self.th)
        if ok and bb then
            self:_remember(self.img_bbs, self.img_order, key, bb, IMG_CACHE_MAX, self:_visibleKeep("path"))
        else
            self.img_failed[key] = true
        end
        self:_refreshCell(target)
        self:_pumpImages()
    end)
end

-- ── Visor: carga de la entrada actual ──────────────────────────────────────
function Pins:_freeZoomMap()
    if self.zmap then pcall(function() self.zmap:free() end) end
    self.zmap, self.zmap_src = nil, nil
end

function Pins:_freeViewerSource()
    self:_freeZoomMap()
    freeBB(self.src); self.src = nil
    freeBB(self._render and self._render.bb); self._render = nil
end

-- Páginas que no se pueden soltar de la caché del visor: la actual y sus vecinas
function Pins:_bigKeep()
    local keep = {}
    local items, idx = self:_items(), self.index[self.tab]
    for off = -1, 1 do
        local it = items[idx + off]
        if it and it.kind == "page" and it.page then keep[it.page] = true end
    end
    return keep
end

-- Pide la página al motor del tamaño exacto del visor (igual que el split menu)
function Pins:_requestBig(page)
    if self.closed or not page then return end
    if self.big[page] or self.big_pending[page] or self.big_failed[page] then return end
    local thumbnail = self.ui and self.ui.thumbnail
    if not (thumbnail and thumbnail.getPageThumbnail) then self.big_failed[page] = true; return end
    local tw, th = self.tile_w, self.tile_h
    self.big_pending[page] = true
    thumbnail:getPageThumbnail(page, tw, th, self.batch_id, function(tile)
        self.big_pending[page] = nil
        if self.closed then return end
        local bb = processTile(tile, tw, th)
        if bb then
            self:_remember(self.big, self.big_order, page, bb, BIG_CACHE_MAX, self:_bigKeep())
        else
            self.big_failed[page] = true
        end
        local cur = self:_item()
        if self.mode == "viewer" and cur and cur.kind == "page" and cur.page == page then
            self.v_loading = false
            self:_dirty()
            self:_settle()
        end
    end)
end

function Pins:_loadViewer()
    self:_freeViewerSource()
    self.z, self.cx, self.cy = 1, 0.5, 0.5
    self._draw, self._last_tap, self._pan_last = nil, nil, nil
    self.v_failed = false
    self.token = (self.token or 0) + 1
    local token = self.token
    local item = self:_item()
    if not item then self.v_loading = false; return end

    if item.kind == "image" then
        self.v_loading = true
        -- Se decodifica en el turno siguiente: así el primer cuadro (con el encabezado) sale antes
        UIManager:nextTick(function()
            if self.closed or token ~= self.token then return end
            local ok, src = pcall(Scanner.decodeSource, self.ui, item.img, srcMax())
            if self.closed or token ~= self.token then
                if ok then freeBB(src) end
                return
            end
            self.src = ok and src or nil
            self.v_loading = false
            self.v_failed = (self.src == nil)
            self:_dirty()
            self:_settle()
        end)
    else
        self.big_failed[item.page] = nil   -- al volver a entrar se reintenta
        self.v_loading = (self.big[item.page] == nil)
        self:_requestBig(item.page)
        -- Precarga de las vecinas: pasar a la siguiente / anterior ya la encuentra lista
        local items, idx = self:_items(), self.index[self.tab]
        for _i, off in ipairs({ 1, -1 }) do
            local nb = items[idx + off]
            if nb and nb.kind == "page" and nb.page then self:_requestBig(nb.page) end
        end
    end
end

function Pins:_afterShown()
    UIManager:nextTick(function()
        if self.closed then return end
        if self.mode == "gallery" then
            self:_requestThumbs()
            self:_pumpImages()
        else
            self:_loadViewer()
        end
    end)
end

-- ── Dibujo ─────────────────────────────────────────────────────────────────
function Pins:paintTo(bb, _x, _y)
    local ok, err = pcall(self._paint, self, bb)
    if not ok then logger.warn("page_scrubber pins: error al dibujar:", err) end
end

function Pins:_paint(bb)
    local COL = Gfx.COLORS
    local card = self.card

    -- Sombra del Quick Menu alrededor y, encima, la ventana: contorno fino gris en los cuatro lados
    Gfx.shadow(bb, card.x, card.y, card.w, card.h, self.radius)

    -- Con zoom (igual que el panel de detalle del split): la imagen ocupa TODA la ventana y tapa el encabezado
    -- y el pie; el contorno se redibuja encima y las 4 esquinas se restauran con lo que había antes (libro +
    -- sombra), así quedan bien aunque la imagen asome fuera de la curva
    if self.mode == "viewer" and self:_zoomed() then
        local item = self:_item()
        local snap = Gfx.snapCorners(bb, card.x, card.y, card.w, card.h, self.radius)
        if item and self:_paintImageStage(bb, item) then
            Gfx.frame(bb, card.x, card.y, card.w, card.h, self.radius, self.line, COL.line, COL.white)
            self:_paintUndo(bb)
            self:_paintZoomMap(bb)
            Gfx.restoreCorners(bb, snap)
            return
        end
        Gfx.restoreCorners(bb, snap)   -- no se pintó nada: se sigue con la ventana normal
    end

    Gfx.card(bb, card.x, card.y, card.w, card.h, self.radius, self.line, COL.line, COL.white)

    self:_paintHeader(bb)

    local items = self:_items()
    if #items == 0 then
        self:_paintEmpty(bb)
    elseif self.mode == "viewer" then
        self:_paintViewer(bb)
    else
        self:_paintGallery(bb)
    end

    if self.confirm then self:_paintConfirm(bb) end
end

-- Zoom map (zoom_map.lua, el mini mapa de Glimpse): miniatura de la imagen entera con el cuadro que se ve
-- resaltado, arriba a la izquierda de la ventana. Solo aparece si el cuadro visible es más chico que la imagen.
function Pins:_paintZoomMap(bb)
    if self.zmap then self.zmap.rect = nil end
    local d = self._draw
    if not (d and d.vw and d.vh and self.src) then return end
    local fw, fh = d.vw / d.sw, d.vh / d.sh
    if fw >= 0.995 and fh >= 0.995 then return end
    if not (self.zmap and self.zmap_src == self.src) then
        self:_freeZoomMap()
        local ok, ZoomMap = pcall(require, "zoom_map")
        if not ok then return end
        self.zmap = ZoomMap.new(self.src, U(84), U(84))
        self.zmap_src = self.src
        if not self.zmap then return end
    end
    local a, m, zm = self:_zoomArea(), U(12), self.zmap
    zm:paint(bb, a.x + m, a.y + m, d.sx / d.sw, d.sy / d.sh, fw, fh)
end

-- Botón de salir del zoom, encima de la imagen (el mismo del panel de detalle: cuadrado redondeado de contorno
-- fino con undo.svg), en el lugar del botón de cerrar
function Pins:_paintUndo(bb)
    local C, COL = self.cache, Gfx.COLORS
    local cd = self.close_dimen
    local thin = math.max(1, U(1))
    local bx, by, bsz = cd.x + U(3), cd.y + U(3), cd.w - U(6)
    local r = U(8)
    Gfx.fillRounded(bb, bx, by, bsz, bsz, COL.black, r, r)
    local ri = math.max(0, r - thin)
    Gfx.fillRounded(bb, bx + thin, by + thin, bsz - 2 * thin, bsz - 2 * thin, COL.white, ri, ri)
    C:drawIcon(bb, "undo", U(18), "black", bx, by, bsz, bsz)
end

-- ── Cartel para quitar un favorito / bookmark ───────────────────────────────────
-- Una sola fila, siempre ENTERA (nunca cortada): en el visor es blanco con contorno negro de 2px (texto y
-- svg negros) y ocupa toda la fila inferior (de inner_x a inner_w, tapando "Go to page" y las flechas); en la
-- galería es negro con texto y svg blancos, centrado horizontalmente sobre el botón del split menu
-- (tapándolo por completo en su misma posición vertical). Tocar la pastilla quita; tocar afuera cancela.
function Pins:_confirmGeom()
    local C = self.cache
    local item = self.confirm.item
    local label = (item.kind == "image") and _("Remove pin") or _("Remove bookmark")
    local gallery = (self.mode == "gallery")
    local fg = gallery and "white" or "black"
    local h = gallery and self.split_dimen.h or self.foot_h
    local side, isz = U(12), U(16)
    local lo, hi, cx, y, max_w
    if gallery then
        -- Límites: el interior de la ventana; centrado horizontalmente y en el mismo Y/alto que el split menu
        lo, hi = self.card.x + U(8), self.card.x + self.card.w - U(8)
        cx = self.split_dimen.x + math.floor(self.split_dimen.w / 2)
        y = self.split_dimen.y
        max_w = hi - lo
    else
        -- Ocupa toda la fila inferior del visor (tapa "Go to page" y las flechas < >)
        y = self.foot_y
        max_w = self.inner_w
    end
    -- Solo si no entra (ventana muy angosta) se achica el texto y, al final, se saca el svg
    local size, with_icon = 17, true
    local need
    while true do
        local tw = C:text(label, size, { bold = true, fg = fg }):getSize().w
        need = 2 * side + tw + (with_icon and (isz + U(8)) or 0)
        if need <= max_w then break end
        if size > 12 then size = size - 1
        elseif with_icon then with_icon = false
        else break end
    end
    local w = gallery and math.min(max_w, need) or self.inner_w
    local x = gallery and Gfx.clamp(cx - math.floor(w / 2), lo, hi - w) or self.inner_x
    return { btn = Geom:new{ x = x, y = y, w = w, h = h }, label = label, size = size,
             with_icon = with_icon, isz = isz, side = side, gallery = gallery, fg = fg }
end

function Pins:_paintConfirm(bb)
    local C, COL = self.cache, Gfx.COLORS
    local g = self:_confirmGeom()
    local b = g.btn
    local t = math.max(2, U(2))
    if g.gallery then
        -- Galería: pastilla negra con aro blanco exterior y contenido blanco
        Gfx.pill(bb, b.x - t, b.y - t, b.w + 2 * t, b.h + 2 * t, COL.white)
        Gfx.pill(bb, b.x, b.y, b.w, b.h, COL.black)
    else
        -- Visor: pastilla blanca con contorno negro grueso (2px) y contenido negro
        Gfx.pill(bb, b.x, b.y, b.w, b.h, COL.black)
        Gfx.pill(bb, b.x + t, b.y + t, b.w - 2 * t, b.h - 2 * t, COL.white)
    end
    local extra = g.with_icon and (g.isz + U(8)) or 0
    local lw = C:text(g.label, g.size, { bold = true, fg = g.fg, max_w = math.max(U(20), b.w - 2 * g.side - extra) })
    local lsz = lw:getSize()
    local gw = extra + lsz.w
    local gx = b.x + math.floor((b.w - gw) / 2)
    if g.with_icon then C:drawIcon(bb, "trash-2", g.isz, g.fg, gx, b.y, g.isz, b.h) end
    lw:paintTo(bb, gx + extra, b.y + math.floor((b.h - lsz.h) / 2))
end

-- Quita el favorito de la imagen o el bookmark de la página, y la saca de las listas de la ventana
function Pins:_removeItem(item)
    local ok = false
    if item.kind == "image" then
        local book = Scanner.getBook(self.ui)
        if book and type(book.fav) == "table" then
            book.fav[item.path] = nil
            pcall(Scanner.flush, self.ui)
            ok = true
        end
    else
        ok = removeBookmark(self.ui, item.page)
    end
    if not ok then return end

    for _i, id in ipairs(TAB_IDS) do
        local list = self.data[id]
        for i = #list, 1, -1 do
            if list[i] == item then
                table.remove(list, i)
                if i < self.index[id] then self.index[id] = self.index[id] - 1 end
            end
        end
        self.index[id] = math.max(1, math.min(self.index[id], math.max(1, #list)))
        local pages = math.max(1, math.ceil(#list / self.per_page))
        self.gallery_page[id] = math.max(1, math.min(self.gallery_page[id], pages))
    end
    -- La galería filtrada tiene menos hojas que la lista completa: la hoja actual no puede pasarse
    self.gallery_page[self.tab] = math.max(1, math.min(self.gallery_page[self.tab], self:_pageCount()))
    self.v_loading = #self:_items() > 0
    self:_afterShown()
    self:_redrawAll()
end

-- Puntitos: el activo es una píldora más larga
function Pins:_paintDots(bb, cy, n, cur, key)
    self._dots = self._dots or {}
    self._dots[key] = nil
    if n <= 1 then return end
    local C, COL = self.cache, Gfx.COLORS
    local mid = self.card.x + math.floor(self.card.w / 2)
    if n <= 9 then
        local d, gap, aw = U(7), U(9), U(20)
        local total = (n - 1) * d + aw + (n - 1) * gap
        local x = mid - math.floor(total / 2)
        local y = cy - math.floor(d / 2)
        local centers = {}
        for i = 1, n do
            if i == cur then
                Gfx.pill(bb, x, y, aw, d, COL.black)
                centers[i] = x + math.floor(aw / 2)
                x = x + aw + gap
            else
                Gfx.pill(bb, x, y, d, d, COL.hair)
                centers[i] = x + math.floor(d / 2)
                x = x + d + gap
            end
        end
        -- Posiciones de los puntitos, para que un toque salte al más cercano (como en el panel de detalle)
        self._dots[key] = { n = n, centers = centers, cy = cy }
    else
        local label = cur .. " / " .. n
        local h = C:text(label, 14, { fg = "muted" }):getSize().h
        C:drawCentered(bb, mid, cy - math.floor(h / 2), label, 14, { fg = "muted" })
    end
end

function Pins:_paintHeader(bb)
    local C, COL = self.cache, Gfx.COLORS
    local viewer = (self.mode == "viewer")
    local item = viewer and self:_item() or nil

    -- Cerrar
    local cd = self.close_dimen
    Gfx.pill(bb, cd.x, cd.y, cd.w, cd.h, COL.field)
    C:drawIcon(bb, "chevron-down", U(20), "black", cd.x, cd.y, cd.w, cd.h)

    -- Gallery | página | imagen
    self:_paintTabs(bb)

    -- En galería: contadores de bookmarks y pins en lugar del título "Pin Browser"
    if not viewer then
        local icon_sz = U(20)
        local flt = self.gallery_filter
        self.count_dimens = {}
        -- Cada contador es un botón que filtra la galería. El que no está seleccionado (hay otro filtro puesto)
        -- se ve apagado: svg sin relleno y el número en gris
        local function drawCount(key, x, count, filled_icon, line_icon)
            local active = count > 0 and (flt == nil or flt == key)
            local fg = active and "black" or "muted"
            local nw = C:text(tostring(count), 19, { bold = true, fg = fg })
            local nsz = nw:getSize()
            local ty = self.head_y + math.floor((self.head_h - nsz.h) / 2)
            C:drawIcon(bb, active and filled_icon or line_icon, icon_sz, fg, x, ty, icon_sz, nsz.h)
            nw:paintTo(bb, x + icon_sz + U(6), ty)
            self.count_dimens[key] = Geom:new{ x = x - U(6), y = self.head_y, w = icon_sz + U(6) + nsz.w + U(12), h = self.head_h }
            return x + icon_sz + U(6) + nsz.w
        end
        local x = drawCount("bookmarks", self.inner_x, #(self.data.bookmarks or {}), BM_ICON, BM_LINE)
        drawCount("images", x + U(16), #(self.data.images or {}), IMG_ICON, "pin")
        return
    end

    -- Título y subtítulo
    local text_x = self.inner_x
    local max_w = self.seg.x - U(12) - text_x
    local title, sub
    local pin_title = not item   -- visor vacío: el título es "Pin Browser", con su pin.svg delante
    local pin_w = pin_title and U(26) or 0
    -- Visor sin filtro: círculo con el svg relleno del tipo (bookmark / imagen) a la izquierda de "Page N"
    local badge = (item and self.tab == "all") and true or false
    local badge_d = U(34)
    local badge_w = badge and (badge_d + U(10)) or 0
    max_w = max_w - pin_w - badge_w
    title = item and self:_titleOf(item) or _("Pin Browser")
    sub = item and (item.note or item.chapter) or nil
    local here = viewer and item and item.page and self.origin and item.page == self.origin
    local here_w = here and C:text(_("Here"), 13, { bold = true, fg = "white" }) or nil
    local reserve = here_w and (here_w:getSize().w + U(16) + U(8)) or 0
    local tw_ = C:text(title, 19, { bold = true, max_w = math.max(U(40), max_w - reserve) })
    local tsz = tw_:getSize()
    local sw_
    local sub_h = 0
    if sub and max_w > U(60) then
        sw_ = C:text(sub, 14, { fg = "muted", max_w = max_w })
        sub_h = sw_:getSize().h
    end
    -- Las dos líneas bien juntas: los cuadros de texto traen aire arriba y abajo, así que el de abajo se
    -- sube un poco (sin llegar a tocar la "g" de "Page")
    local tight = U(3)
    local total = tsz.h + (sw_ and (sub_h - tight) or 0)
    local ty = self.head_y + math.floor((self.head_h - total) / 2)
    if pin_title then
        C:drawIcon(bb, "pin", U(20), "black", text_x, ty, U(20), tsz.h)
        text_x = text_x + pin_w
    end
    if badge then
        local by_ = self.head_y + math.floor((self.head_h - badge_d) / 2)
        Gfx.pill(bb, text_x, by_, badge_d, badge_d, COL.field)
        C:drawIcon(bb, item.kind == "image" and IMG_ICON or BM_ICON, U(16), "black", text_x, by_, badge_d, badge_d)
        text_x = text_x + badge_w
    end
    tw_:paintTo(bb, text_x, ty)
    if sw_ then sw_:paintTo(bb, text_x, ty + tsz.h - tight) end

    -- Insignia "Here": estás leyendo esa página
    if here_w then
        local hsz = here_w:getSize()
        local bw, bh = hsz.w + U(16), hsz.h + U(4)
        local bx = text_x + tsz.w + U(8)
        local by = ty + math.floor((tsz.h - bh) / 2)
        Gfx.pill(bb, bx, by, bw, bh, COL.black)
        here_w:paintTo(bb, bx + U(8), by + U(2))
    end
end

function Pins:_paintTabs(bb)
    local C, COL = self.cache, Gfx.COLORS
    local s = self.seg
    Gfx.pill(bb, s.x, s.y, s.w, s.h, COL.field)
    local icons = { gallery = "gallery", bookmarks = BM_LINE, images = "pin" }
    for _i, id in ipairs(self.tab_ids) do
        local d = self.tab_dimens[id]
        local on = (self.tab == id)
        if on then
            local m = U(3)
            Gfx.pill(bb, d.x + m, d.y + m, d.w - 2 * m, d.h - 2 * m, COL.black)
        end
        -- svg; blanco (técnica invertRect del plugin) sobre el negro del tab activo, negro en los demás
        C:drawIcon(bb, icons[id], U(18), on and "white" or "black", d.x, d.y, d.w, d.h)
    end
end

function Pins:_paintEmpty(bb)
    local C = self.cache
    local a = self.body
    local cx = self.card.x + math.floor(self.card.w / 2)
    local icon_d = U(64)
    -- En la galería con un filtro puesto, el cartel vacío es el de ese filtro
    local which = (self.tab == "gallery") and (self.gallery_filter or "all") or self.tab
    local imgs = (which == "images")
    local title, hint
    if which == "all" or which == "gallery" then
        title = _("Nothing pinned yet")
        hint = _("Bookmarks and pinned images appear here.")
    else
        title = imgs and _("No pinned images yet") or _("No bookmarks yet")
        hint = imgs and _("Images you pin appear here.") or _("Tap the top corner of a page to bookmark it.")
    end
    local mw = self.inner_w - U(20)
    local th = C:text(title, 19, { bold = true }):getSize().h
    local total = icon_d + U(16) + th + U(6) + C:text(hint, 16, { max_w = mw }):getSize().h
    local y = a.y + math.max(0, math.floor((a.h - total) / 2))
    Gfx.pill(bb, cx - math.floor(icon_d / 2), y, icon_d, icon_d, Gfx.COLORS.field)
    C:drawIcon(bb, imgs and IMG_ICON or BM_ICON, U(26), "muted", cx - math.floor(icon_d / 2), y, icon_d, icon_d)
    y = y + icon_d + U(16)
    C:drawCentered(bb, cx, y, title, 19, { bold = true })
    C:drawCentered(bb, cx, y + th + U(6), hint, 16, { fg = "muted", max_w = mw })
end

-- ── Visor ──────────────────────────────────────────────────────────────────
function Pins:_gotoDimen()
    return #self:_items() > 1 and self.goto_nav or self.goto_solo
end

function Pins:_paintViewer(bb)
    local C, COL = self.cache, Gfx.COLORS
    local s = self.stage
    local item = self:_item()
    if not item then return end

    -- Escenario: fondo gris suave con esquinas redondas (negro mientras está el cartel de quitar). Por eso las
    -- páginas no necesitan contorno
    Gfx.fillRounded(bb, s.x, s.y, s.w, s.h, self:_stageBg(), U(18), U(18))
    if item.kind == "image" then self:_paintImageStage(bb, item) else self:_paintPageStage(bb, item) end

    -- Puntitos
    local items = self:_items()
    local n = #items
    self:_paintDots(bb, self.v_dots_cy, n, self.index[self.tab], "viewer")

    -- Pie: anterior | Go to page | siguiente
    if n > 1 then
        local idx = self.index[self.tab]
        local function nav(d, icon, enabled)
            Gfx.pill(bb, d.x, d.y, d.w, d.h, COL.field)
            if enabled then C:drawIcon(bb, icon, U(18), "black", d.x, d.y, d.w, d.h) end
        end
        nav(self.prev_dimen, "chevron-left", idx > 1)
        nav(self.next_dimen, "chevron-right", idx < n)
    end
    local g = self:_gotoDimen()
    local can = item.page ~= nil
    Gfx.pill(bb, g.x, g.y, g.w, g.h, can and COL.black or COL.field)
    local fg = can and "white" or "soft"
    local icon_sz = U(18)
    local lw = C:text(_("Go to page"), 17, { bold = true, fg = fg })
    local lsz = lw:getSize()
    if icon_sz + U(8) + lsz.w + U(28) <= g.w then
        local group_w = icon_sz + U(8) + lsz.w
        local gx = g.x + math.floor((g.w - group_w) / 2)
        C:drawIcon(bb, "book-open-text", icon_sz, fg, gx, g.y, icon_sz, g.h)
        lw:paintTo(bb, gx + icon_sz + U(8), g.y + math.floor((g.h - lsz.h) / 2))
    else
        -- Sin lugar para el texto (pantallas angostas): solo el svg, centrado
        C:drawIcon(bb, "book-open-text", icon_sz, fg, g.x, g.y, g.w, g.h)
    end
end

-- Color del escenario del visor: gris suave; negro mientras está el cartel de quitar
function Pins:_stageBg()
    local COL = Gfx.COLORS
    return (self.confirm and self.mode == "viewer") and COL.black or COL.field
end

function Pins:_paintPageStage(bb, item)
    local C, COL = self.cache, Gfx.COLORS
    local s = self.stage
    local page = item.page
    local big = self.big[page]
    if big then
        local iw, ih = big:getWidth(), big:getHeight()
        local ix = s.x + math.floor((s.w - iw) / 2)
        local iy = s.y + math.floor((s.h - ih) / 2)
        bb:blitFrom(big, ix, iy, 0, 0, iw, ih)
        -- Esquinas redondeadas SIN contorno: el "borde" va del color del escenario
        local bg = self:_stageBg()
        Gfx.frame(bb, ix, iy, iw, ih, U(8), 1, bg, bg)
    else
        -- Marcador blanco con la forma de la página mientras llega la real (nada borroso)
        local tx = s.x + math.floor((s.w - self.tile_w) / 2)
        local ty = s.y + math.floor((s.h - self.tile_h) / 2)
        bb:paintRoundedRect(tx, ty, self.tile_w, self.tile_h, COL.white, U(8))
        local mark = self.big_failed[page] and "!" or "…"
        local sz = C:text(mark, 22, { bold = true, fg = "soft" }):getSize()
        C:drawCentered(bb, tx + math.floor(self.tile_w / 2), ty + math.floor((self.tile_h - sz.h) / 2),
            mark, 22, { bold = true, fg = "soft" })
    end
end

-- Igual que PageScrubber:_paintZoomedImage: recorta lo visible de la fuente, lo escala y guarda ese cuadro
function Pins:_paintImageStage(bb, item)
    local C, COL = self.cache, Gfx.COLORS
    local src = self.src
    -- Con zoom la imagen ocupa TODO el interior de la ventana (adentro del contorno), como en el panel de detalle
    local zoomed = self:_zoomed()
    local area = zoomed and self:_zoomArea() or self.stage_inner
    if not src then
        local msg = self.v_failed and _("Could not load this image.") or _("Loading…")
        local sz = C:text(msg, 17, { fg = "muted" }):getSize()
        C:drawCentered(bb, self.stage.x + math.floor(self.stage.w / 2),
            self.stage.y + math.floor((self.stage.h - sz.h) / 2), msg, 15, { fg = "muted" })
        self._draw = nil
        return
    end
    local sw, sh = src:getWidth(), src:getHeight()
    if sw < 1 or sh < 1 then return false end

    local base = self:_baseScale()
    local z = self.z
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
    local sig = table.concat({ self.token or 0, sxi, syi, cw, ch, dw, dh }, "|")
    local rc = self._render
    local scaled = (rc and rc.sig == sig and rc.bb) or nil
    if not scaled then
        local okc, crop = pcall(function()
            local c = Blitbuffer.new(cw, ch, src:getType())
            c:blitFrom(src, 0, 0, sxi, syi, cw, ch)
            return c
        end)
        if not (okc and crop) then return false end
        scaled = scaleBB(crop, dw, dh)
        if not scaled then freeBB(crop); return false end
        freeBB(rc and rc.bb)
        self._render = { sig = sig, bb = scaled }
    end
    local dx = area.x + math.floor((area.w - dw) / 2)
    local dy = area.y + math.floor((area.h - dh) / 2)
    -- fondo blanco: tapa el encabezado, el pie y lo que haya debajo
    if zoomed then bb:paintRect(area.x, area.y, area.w, area.h, COL.white) end
    Scanner.blitImage(bb, scaled, dx, dy, 0, 0, dw, dh)
    if z <= 1.05 then local bg = self:_stageBg(); Gfx.frame(bb, dx, dy, dw, dh, U(8), 1, bg, bg) end
    self._draw = { x = dx, y = dy, w = dw, h = dh, s = s, sx = sx, sy = sy, sw = sw, sh = sh, vw = vis_w, vh = vis_h }
    return true
end

-- ── Galería ────────────────────────────────────────────────────────────────
function Pins:_paintGallery(bb)
    for _i, v in ipairs(self:_visible()) do
        if v.item.kind == "page" then self:_paintPageCard(bb, v) else self:_paintImageCard(bb, v) end
    end
    self:_paintDots(bb, self.g_dots_cy, self:_pageCount(), self.gallery_page[self.tab], "gallery")

    -- Split menu, abajo y centrado: el mismo svg del botón del split menu de Page Scrubber (notebook-pen.svg)
    local C, COL = self.cache, Gfx.COLORS
    local sd = self.split_dimen
    local can = self:_galleryItem() ~= nil
    Gfx.pill(bb, sd.x, sd.y, sd.w, sd.h, COL.field)
    C:drawIcon(bb, "notebook-pen", U(18), can and "black" or "soft", sd.x, sd.y, sd.w, sd.h)
end

-- Entrada "actual" de la galería: la primera de la hoja que se ve (la misma convención de _setTab)
function Pins:_galleryItem()
    local list = self:_items()
    return list[(self.gallery_page[self.tab] - 1) * self.per_page + 1]
end

-- Debajo de cada tarjeta: svg del tipo (bookmark / image) + "Pág N" y el capítulo (o la nota). Todo CENTRADO
-- respecto a la página: la miniatura se dibuja centrada en su recuadro (queda más angosta que la celda), así
-- que el centro de la celda es el centro de la página.
function Pins:_paintCaption(bb, v)
    local C = self.cache
    local item = v.item
    local y = v.y + self.th + U(8)
    local icon_sz = U(14)
    local mid = v.x + math.floor(self.tw / 2)
    local title = self:_titleOf(item)
    local tw1 = C:text(title, 16, { bold = true, max_w = self.tw - icon_sz - U(10) })
    local tsz = tw1:getSize()
    local group_w = icon_sz + U(6) + tsz.w
    local gx = mid - math.floor(group_w / 2)
    C:drawIcon(bb, item.kind == "image" and IMG_ICON or BM_ICON, icon_sz, "black", gx, y, icon_sz, tsz.h)
    tw1:paintTo(bb, gx + icon_sz + U(6), y)
    local sub = item.note or item.chapter
    if sub then
        C:drawCentered(bb, mid, y + tsz.h + U(1), sub, 14, { fg = "muted", max_w = self.tw - U(4) })
    end
end

function Pins:_paintHere(bb, v, tx, ty)
    if not (self.origin and v.item.page == self.origin) then return end
    local C, COL = self.cache, Gfx.COLORS
    local lw = C:text(_("Here"), 13, { bold = true, fg = "white" })
    local sz = lw:getSize()
    local bw, bh = sz.w + U(16), sz.h + U(6)
    Gfx.pill(bb, tx + U(8), ty + U(8), bw, bh, COL.black)
    lw:paintTo(bb, tx + U(8) + U(8), ty + U(8) + U(3))
end

-- Contorno de una tarjeta de la galería: el de siempre; negro (y algo más grueso) en la que tiene el cartel de quitar
function Pins:_cardColor(item)
    local COL = Gfx.COLORS
    return (self.confirm and self.confirm.item == item) and COL.black or COL.line
end
function Pins:_cardLine(item)
    return (self.confirm and self.confirm.item == item) and math.max(2, U(2)) or self.line
end

function Pins:_paintPageCard(bb, v)
    local C, COL = self.cache, Gfx.COLORS
    local item = v.item
    local thumb = self.thumbs[item.page]
    local tx, ty, tw, th = v.x, v.y, self.tw, self.th
    if thumb then
        local iw, ih = thumb:getWidth(), thumb:getHeight()
        local ix = tx + math.floor((tw - iw) / 2)
        local iy = ty + math.floor((th - ih) / 2)
        bb:blitFrom(thumb, ix, iy, 0, 0, iw, ih)
        Gfx.frame(bb, ix, iy, iw, ih, self.corner, self:_cardLine(item), self:_cardColor(item), COL.white)
        tx, ty, tw, th = ix, iy, iw, ih
    else
        -- Sin fondo gris: tarjeta blanca con contorno
        Gfx.frame(bb, tx, ty, tw, th, self.corner, self:_cardLine(item), self:_cardColor(item), COL.white)
        local mark = self.failed[item.page] and "!" or "…"
        local sz = C:text(mark, 20, { bold = true, fg = "muted" }):getSize()
        C:drawCentered(bb, tx + math.floor(tw / 2), ty + math.floor((th - sz.h) / 2), mark, 20, { bold = true, fg = "muted" })
    end
    self:_paintHere(bb, v, tx, ty)
    self:_paintCaption(bb, v)
end

function Pins:_paintImageCard(bb, v)
    local C, COL = self.cache, Gfx.COLORS
    local item = v.item
    local img = self.img_bbs[item.path]
    local tx, ty = v.x, v.y
    if img then
        -- Igual que las páginas: la imagen a su tamaño, con contorno y sin fondo gris
        local iw, ih = img:getWidth(), img:getHeight()
        local ix = v.x + math.floor((self.tw - iw) / 2)
        local iy = v.y + math.floor((self.th - ih) / 2)
        Scanner.blitImage(bb, img, ix, iy, 0, 0, iw, ih)
        Gfx.frame(bb, ix, iy, iw, ih, self.corner, self:_cardLine(item), self:_cardColor(item), COL.white)
        tx, ty = ix, iy
    else
        Gfx.frame(bb, v.x, v.y, self.tw, self.th, self.corner, self:_cardLine(item), self:_cardColor(item), COL.white)
        local failed = self.img_failed[item.path]
        C:drawIcon(bb, failed and "alert-circle" or IMG_ICON, U(28), "black", v.x, v.y, self.tw, self.th)
    end
    self:_paintHere(bb, v, tx, ty)
    self:_paintCaption(bb, v)
end

-- ── Navegación ─────────────────────────────────────────────────────────────
function Pins:_dirty(region)
    if self.closed then return end
    -- Con zoom la imagen ocupa toda la ventana: se refresca entera (como el panel de detalle)
    UIManager:setDirty(self, "ui", region or ((self.z or 1) > 1 and self.card or self.stage))
end

-- Asentar (solo e-ink): cuando termina de cargar todo y la pantalla quedó quieta, hace un refresco "ui"
-- sobre todo el widget (sin recortar región) para restaurar la escala de grises del antialiasing del texto.
-- Durante el arrastre continuo se sigue usando "fast"; este refresco es solo el de cierre.
function Pins:_settle(tries)
    if self.closed or not Gfx.eink() then return end
    if self._settle_fn then UIManager:unschedule(self._settle_fn) end
    tries = tries or 0
    self._settle_fn = function()
        self._settle_fn = nil
        if self.closed then return end
        local loading = self.v_loading or self._img_busy or next(self.pending) ~= nil or next(self.big_pending) ~= nil
        if loading and tries < 10 then return self:_settle(tries + 1) end
        if self.confirm or self:_zoomed() then return end
        UIManager:setDirty(self, "ui")
    end
    UIManager:scheduleIn(0.45, self._settle_fn)
end

function Pins:_redrawAll()
    UIManager:setDirty(self, Gfx.bigMode(), self.region)
end

function Pins:_setTab(tab)
    if tab == self.tab then
        -- Tocar de nuevo el botón activo lo apaga: el filtro vuelve a la mezcla; la galería, al visor de antes
        tab = (tab == "gallery") and (self.last_viewer_tab or "all") or "all"
    end
    local cur = self:_item()
    if self.tab == "gallery" then
        -- En la galería la "entrada actual" es la primera de la hoja que se ve (respeta el filtro de la galería)
        cur = self:_galleryItem()
        self.gallery_filter = nil   -- al salir de la galería su filtro se apaga
    else
        self.last_viewer_tab = self.tab
    end
    local list = self.data[tab] or {}
    local idx
    if cur then
        for i, it in ipairs(list) do if it == cur then idx = i; break end end
    end
    if not idx then idx = nearestIndex(list, (cur and cur.page) or self.origin) end
    if tab == "gallery" then self:_freeViewerSource() end   -- la imagen grande no hace falta en la galería
    self.tab = tab
    self.mode = (tab == "gallery") and "gallery" or "viewer"
    self.index[tab] = math.max(1, math.min(idx, math.max(1, #list)))
    self.gallery_page[tab] = math.max(1, math.ceil(self.index[tab] / self.per_page))
    self.v_loading = #list > 0
    self:_afterShown()
    self:_redrawAll()
end

-- Puntito más cercano a x (como el panel de detalle: salta al más cercano al toque), o nil si no hay puntitos
function Pins:_dotNear(key, x)
    local dg = self._dots and self._dots[key]
    if not dg then return nil end
    local best, bd
    for i, c in ipairs(dg.centers) do
        local d = math.abs(x - c)
        if not bd or d < bd then best, bd = i, d end
    end
    return best
end

-- ¿Cayó el toque sobre la fila de puntitos del visor? (una franja un poco más grande que los puntos)
function Pins:_inViewerDots(pos)
    local dg = self._dots and self._dots.viewer
    if not dg then return false end
    local x1, x2 = dg.centers[1] - U(16), dg.centers[#dg.centers] + U(16)
    return pos.x >= x1 and pos.x <= x2 and math.abs(pos.y - dg.cy) <= U(12)
end

-- Visor: salta a la entrada n (puntitos)
function Pins:_goIndex(n)
    n = Gfx.clamp(n, 1, #self:_items())
    if n == self.index[self.tab] then return end
    self.index[self.tab] = n
    self:_loadViewer()
    self:_redrawAll()
end

-- Galería: filtra la grilla por bookmarks o por pins sin salir de la galería (tocar el activo vuelve a la mezcla)
function Pins:_setGalleryFilter(key)
    if self.mode ~= "gallery" then return end
    if key == self.gallery_filter then key = nil end
    self.gallery_filter = key
    self.gallery_page.gallery = 1
    self:_afterShown()
    self:_redrawAll()
end

-- Galería: salta a la hoja n (puntitos)
function Pins:_goGalleryPage(n)
    n = Gfx.clamp(n, 1, self:_pageCount())
    if n == self.gallery_page[self.tab] then return end
    self.gallery_page[self.tab] = n
    self:_afterShown()
    self:_redrawAll()
end

-- Visor: anterior / siguiente
function Pins:_step(delta)
    local n = self.index[self.tab] + delta
    if n < 1 or n > #self:_items() then return end
    self.index[self.tab] = n
    self:_loadViewer()
    self:_redrawAll()
end

-- Galería: hoja anterior / siguiente
function Pins:_turn(delta)
    local n = self.gallery_page[self.tab] + delta
    if n < 1 or n > self:_pageCount() then return end
    self.gallery_page[self.tab] = n
    self:_afterShown()
    self:_redrawAll()
end

-- De la galería al visor, en la entrada tocada (todo dentro de la misma ventana). Vuelve al filtro que había
-- antes si la entrada está en él; si no, a la mezcla.
function Pins:_openItem(item)
    local function find(tab)
        for i, it in ipairs(self.data[tab] or {}) do if it == item then return i end end
    end
    local tab = self.last_viewer_tab or "all"
    local idx = find(tab)
    if not idx then tab = "all"; idx = find(tab) or 1 end
    self.tab, self.mode = tab, "viewer"
    self.gallery_filter = nil
    self.last_viewer_tab = tab
    self.index[tab] = idx
    self.v_loading = true
    self:_afterShown()
    self:_redrawAll()
end

-- Abre Page Scrubber en el split menu parado en la página de la entrada que se ve (y en el tab que le
-- corresponde: images / bookmarks), pero con la página de ORIGEN intacta: la de donde se abrió Pins. Es el
-- mismo relanzamiento que usa el scrubber al cambiar de vista (initial_origin + initial_page); el libro no se
-- movió, así que "volver" del scrubber sigue llevando al origen.
function Pins:_openSplit(item)
    local page = item and item.page
    if not page then return end
    local ui, origin = self.ui, self.origin_page
    local tab = (item.kind == "image") and "images" or "bookmarks"
    self:close()
    ScrubberState.beginLaunch()
    UIManager:nextTick(function()
        ScrubberState.endLaunch()
        if not (ui and ui.document) then return end
        if ScrubberState.rotating or ScrubberState.openInstance() then return end
        local ok, ScrubberUI = pcall(require, "scrubber_ui")
        if not (ok and ScrubberUI) then
            logger.warn("page_scrubber pins: no se pudo cargar scrubber_ui:", ScrubberUI)
            return
        end
        local scale = G_reader_settings and G_reader_settings:readSetting("page_scrubber_ui_scale")
        if type(scale) ~= "number" then scale = 1.0 end
        UIManager:show(ScrubberUI:new{
            ui                = ui,
            document          = ui.document,
            initial_view_mode = "split",
            initial_tab       = tab,
            initial_page      = page,
            initial_origin    = origin,
            ui_scale          = scale,
        })
        if Device:isKindle() then UIManager:setDirty(nil, "full") end
    end)
end

function Pins:_goAndClose(page)
    self:close()
    jumpTo(self.ui, page)
end

function Pins:close()
    if self.closed then return end
    self.closed = true
    local thumbnail = self.ui and self.ui.thumbnail
    if thumbnail and thumbnail.cancelPageThumbnailRequests then
        pcall(function() thumbnail:cancelPageThumbnailRequests(self.batch_id) end)
    end
    if self._settle_fn then UIManager:unschedule(self._settle_fn); self._settle_fn = nil end
    -- Al cerrar, un único partial en e-ink repinta el libro de abajo sin dejar rastro de la ventana
    UIManager:close(self, Gfx.eink() and "partial" or "ui", self.region)
end

function Pins:onCloseWidget()
    self.closed = true
    for _k, bb in pairs(self.thumbs or {}) do freeBB(bb) end
    for _k, bb in pairs(self.img_bbs or {}) do freeBB(bb) end
    for _k, bb in pairs(self.big or {}) do freeBB(bb) end
    self.thumbs, self.img_bbs, self.big = {}, {}, {}
    self.thumb_order, self.img_order, self.big_order = {}, {}, {}
    self:_freeViewerSource()
    if self.cache then self.cache:free() end
    if ScrubberState.pins == self then ScrubberState.pins = nil end
end

-- ── Zoom (solo imágenes del visor) ─────────────────────────────────────────
function Pins:_zoomable()
    local item = self.mode == "viewer" and self:_item() or nil
    return item ~= nil and item.kind == "image" and self.src ~= nil
end

-- Escala que ajusta la imagen entera al recuadro (se limita el agrandado, como fitFrom)
function Pins:_baseScale()
    local src = self.src
    if not src then return 1 end
    local a = self.stage_inner
    return math.min(a.w / src:getWidth(), a.h / src:getHeight(), 2)
end

-- Zoom máximo: el mismo del panel de detalle (IMG_ZOOM_MAX)
function Pins:_zoomMax()
    if not self.src then return 1 end
    return ZOOM_MAX
end

-- ¿Hay una imagen con zoom aplicado? (entonces ocupa toda la ventana)
function Pins:_zoomed()
    return self:_zoomable() and (self.z or 1) > 1
end

-- Interior de la ventana (adentro del contorno): lo que ocupa la imagen con zoom
function Pins:_zoomArea()
    local c, t = self.card, self.line
    return { x = c.x + t, y = c.y + t, w = c.w - 2 * t, h = c.h - 2 * t }
end

function Pins:_setZoom(z, cx, cy)
    local prev = self.z or 1
    z = Gfx.clamp(z, 1, self:_zoomMax())
    if z <= 1.05 then
        self.z, self.cx, self.cy = 1, 0.5, 0.5
    else
        self.z = z
        if cx then self.cx, self.cy = cx, cy end
    end
    -- Al entrar o salir del zoom cambia toda la ventana (aparece / desaparece el encabezado y el pie)
    self:_dirty((prev > 1 or self.z > 1) and self.card or nil)
end

function Pins:_pinch(ges, zoom_in)
    if self.closed or self.confirm or not self:_zoomable() then return true end
    local f = 1.6
    local span = ges and tonumber(ges.span)
    if span and span > 0 then f = math.max(1.25, 1 + math.min(2, 2 * span / Screen:getWidth())) end
    self:_setZoom(zoom_in and (self.z * f) or (self.z / f))
    return true
end

function Pins:_doubleTap(pos)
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

-- Doble toque sobre la imagen (copia del panel de detalle): sin zoom acerca donde tocaste; con zoom, vuelve
function Pins:_imageTap(pos)
    local now = Gfx.monoNow()
    local last = self._last_tap
    if last and now - last.t < DOUBLE_TAP_SECS and math.abs(pos.x - last.x) < U(60) and math.abs(pos.y - last.y) < U(60) then
        self._last_tap, self._pan_last = nil, nil
        self:_doubleTap(pos)
    else
        self._last_tap = { t = now, x = pos.x, y = pos.y }
    end
end

function Pins:onPinch(_evt, ges) return self:_pinch(ges, false) end
function Pins:onSpread(_evt, ges) return self:_pinch(ges, true) end

function Pins:onPan(_evt, ges)
    if self.closed or self.confirm or not (ges and ges.pos) then return true end
    local d = self._draw
    if not self:_zoomable() or self.z <= 1 or not d then return true end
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
        UIManager:setDirty(self, "ui", self.card)
    end
    return true
end

function Pins:onPanRelease()
    if self.closed then return true end
    local moved = self._pan_last ~= nil
    self._pan_last, self._pan_seen, self._pan_draw = nil, nil, nil
    if moved and self.z > 1 then self:_dirty() end
    return true
end

-- ── Gestos ─────────────────────────────────────────────────────────────────
function Pins:onTap(_evt, ges)
    if self.closed or not ges or not ges.pos then return true end
    local pos = ges.pos

    -- El cartel de quitar tiene prioridad: Cancelar / tocar afuera lo cierra, Quitar elimina
    if self.confirm then
        local g = self:_confirmGeom()
        local item = self.confirm.item
        self.confirm = nil
        local bt = g.btn
        if Gfx.inside(Geom:new{ x = bt.x - U(6), y = bt.y - U(6), w = bt.w + U(12), h = bt.h + U(12) }, pos) then
            self:_removeItem(item)
        else
            self:_redrawAll()
        end
        return true
    end

    -- Afuera de la ventana: se cierra
    if not Gfx.inside(self.card, pos) then self:close(); return true end

    local function hit(r, m)
        m = m or U(4)
        return Gfx.inside(Geom:new{ x = r.x - m, y = r.y - m, w = r.w + 2 * m, h = r.h + 2 * m }, pos)
    end
    local items = self:_items()
    local viewer = (self.mode == "viewer")

    -- Con zoom la imagen tapa toda la ventana: el botón de volver sale del zoom y lo demás es doble toque
    if self:_zoomed() then
        if hit(self.close_dimen) then
            self._last_tap, self._pan_last = nil, nil
            self:_setZoom(1)
        else
            -- Tocar el zoom map recentra la vista en ese punto de la imagen
            local fx, fy = nil, nil
            if self.zmap then fx, fy = self.zmap:hit(pos) end
            if fx then
                self.cx, self.cy = fx, fy
                self._last_tap, self._pan_last = nil, nil
                self:_dirty()
            else
                self:_imageTap(pos)
            end
        end
        return true
    end

    if hit(self.close_dimen) then self:close(); return true end
    for id, d in pairs(self.tab_dimens) do
        if Gfx.inside(d, pos) then self:_setTab(id); return true end
    end
    -- Galería: los contadores de arriba a la izquierda (bookmark / pin) filtran la grilla
    if not viewer and self.count_dimens then
        for key, d in pairs(self.count_dimens) do
            if Gfx.inside(d, pos) then self:_setGalleryFilter(key); return true end
        end
    end
    if #items == 0 then return true end

    if viewer then
        local item = self:_item()
        local n, idx = #items, self.index[self.tab]
        if n > 1 then
            if idx > 1 and hit(self.prev_dimen, U(6)) then self:_step(-1); return true end
            if idx < n and hit(self.next_dimen, U(6)) then self:_step(1); return true end
        end
        if #items > 1 and self:_inViewerDots(pos) then
            self:_goIndex(self:_dotNear("viewer", pos.x))
            return true
        end
        if item and item.page and Gfx.inside(self:_gotoDimen(), pos) then
            self:_goAndClose(item.page)
            return true
        end
        -- Doble toque dentro de la imagen (solo imágenes tienen zoom)
        if self:_zoomable() and Gfx.inside(self.stage, pos) then
            self:_imageTap(pos)
        end
        return true
    end

    -- Galería: el botón del split menu (abajo, centrado) abre el scrubber en la primera entrada de la hoja
    if hit(self.split_dimen, U(6)) then
        local it = self:_galleryItem()
        if it and it.page then self:_openSplit(it) end
        return true
    end
    if self:_pageCount() > 1 and Gfx.inside(self.g_dots_dimen, pos) then
        local t = self:_dotNear("gallery", pos.x)
        if t then
            self:_goGalleryPage(t)   -- puntitos: salta a la hoja del más cercano
        else
            -- Con muchas hojas no hay puntitos (se ve "3 / 12"): medio izquierdo = anterior, derecho = siguiente
            self:_turn(pos.x < self.card.x + self.card.w / 2 and -1 or 1)
        end
        return true
    end
    for _i, v in ipairs(self:_visible()) do
        if Gfx.inside(Geom:new{ x = v.x, y = v.y, w = self.tw, h = self.th + self.cap_h }, pos) then
            self:_openItem(v.item)
            return true
        end
    end
    return true
end

function Pins:onSwipe(_evt, ges)
    if self.closed or not ges or self.confirm then return true end
    local dir = ges.direction
    if self.mode == "viewer" then
        if self:_zoomable() and self.z > 1 then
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
    else
        if dir == "west" then self:_turn(1)
        elseif dir == "east" then self:_turn(-1)
        elseif dir == "south" then self:close()
        end
    end
    return true
end

function Pins:onHold(_evt, ges)
    if self.closed or self.confirm or not (ges and ges.pos) then return true end
    if not Gfx.inside(self.card, ges.pos) then return true end
    if self.mode == "gallery" then
        for _i, v in ipairs(self:_visible()) do
            if Gfx.inside(Geom:new{ x = v.x, y = v.y, w = self.tw, h = self.th + self.cap_h }, ges.pos) then
                self.confirm = { item = v.item }
                self:_redrawAll()
                return true
            end
        end
        return true
    end
    -- Visor: mantener apretada la imagen / página (con zoom no: ahí se mueve y se da doble toque)
    if self:_zoomed() then return true end
    local item = self:_item()
    if item and Gfx.inside(self.stage, ges.pos) then
        self.confirm = { item = item }
        self:_redrawAll()
    end
    return true
end
function Pins:onHoldRelease() return true end

function Pins:onClose()
    if self.confirm then
        self.confirm = nil
        self:_redrawAll()
    else
        self:close()
    end
    return true
end

-- Al rotar la pantalla las medidas ya no sirven: se cierra (igual que el resto del plugin, que no abre
-- nada con las medidas de la orientación anterior)
function Pins:onSetDimensions() self:close() end
function Pins:onScreenResize() self:close() end
function Pins:onSetRotationMode() self:close() end

-- ═══════════════════════════════════════════════════════════════════════════
-- API
-- ═══════════════════════════════════════════════════════════════════════════
function M.open(ui)
    if not (ui and ui.document) then return end
    if ScrubberState.rotating then return end
    if ScrubberState.isBusy() or ScrubberState.openPins() then return end
    local w = Pins:new{ ui = ui }
    ScrubberState.pins = w
    UIManager:show(w, "ui", w.region)
end

M.Pins = Pins
return M
