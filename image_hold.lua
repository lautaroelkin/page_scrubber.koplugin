--[[
    page_scrubber.koplugin/image_hold.lua

    Mantener apretado una imagen en el libro (EPUB abierto con crengine): en vez de abrir directo el visor
    nativo, aparece un cartelito pegado al dedo con dos opciones:

      * bookmark: marca la imagen como favorita (la misma lista que usa el tab Images del split y la
        ventana Pins). Si ya era favorita, la quita.
      * expandir: lo que hacía antes el mantener apretado (el visor de imágenes nativo de KOReader).

    El cartel es el de ZenOS (modules/reader/references.lua, imageMenu): un ButtonDialog de solo ícono con
    compact() y resolveLocalIcon(). El enganche, en cambio, NO es el de ZenOS (parchear onHold): se parchea
    ImageViewer.new, que es por donde siempre pasa el visor, y solo se interviene si lo pide ReaderHighlight
    (ver M.install). El visor real se crea al tocar "expandir" con la fábrica original. Fuera de EPUB / crengine
    no se toca nada.

    Cómo se sabe qué imagen es:
      1. xpointer del <img> / <svg> bajo el dedo (la misma búsqueda de nodos que ZenOS) y su "src" en el HTML
         del nodo padre, resuelto contra el índice de archivos del EPUB (image_scanner.lua), que es la misma
         clave (ruta dentro del EPUB) con la que se guardan los favoritos.
      2. Si eso falla: de las imágenes de la página, la única que calza en tamaño con la que se tocó
         (o la única que hay).
    Si no se la puede identificar, el botón de bookmark queda deshabilitado y "expandir" sigue funcionando.

    Solo está activo cuando el Selection menu del plugin está activado (no tiene ajuste propio); con el
    Selection menu apagado, mantener apretado una imagen abre directo el visor nativo de KOReader.

    Se guarda la página donde estaba al marcarla (junto con la firma del layout), así Pins puede mostrar
    "Pág N" y el capítulo aunque ese libro nunca se haya escaneado.
]]--

local UIManager = require("ui/uimanager")
local logger = require("logger")
local _ = require("ps_i18n").gettext   -- cargador único de traducciones del plugin
local Scanner = require("image_scanner")

local plugin_path = debug.getinfo(1, "S").source:match("^@?(.*[/\\])") or "./"

local M = {}

-- ── Ayudas ─────────────────────────────────────────────────────────────────
local icons_dir = plugin_path .. "icons/"

-- En el Kindle KOReader carga los plugins por una ruta RELATIVA ("plugins/page_scrubber.koplugin/..."), no absoluta
-- como en Android. El IconWidget solo toma `icon` como archivo si es una ruta absoluta: con una relativa la tomaba
-- por un nombre de ícono, no lo encontraba y dibujaba el triángulo de advertencia. Por eso se pasa siempre absoluta.
local function absolutePath(p)
    if p:sub(1, 1) == "/" then return p end
    local okF, ffiUtil = pcall(require, "ffi/util")
    local rp = okF and ffiUtil and ffiUtil.realpath and ffiUtil.realpath(p) or nil
    if rp and rp ~= "" then return rp end
    local lfs = require("libs/libkoreader-lfs")
    local cwd = lfs.currentdir()
    if cwd and cwd ~= "" then return cwd .. "/" .. (p:gsub("^%./", "")) end
    return p
end

-- Igual que utils.resolveLocalIcon de ZenOS: ruta absoluta (con extensión) del ícono, o nil si no existe.
-- Es lo que se le pasa a Button como `icon`.
local function resolveLocalIcon(dir, name)
    if not dir or not name then return nil end
    local lfs = require("libs/libkoreader-lfs")
    for _i, ext in ipairs({ ".svg", ".png" }) do
        local p = dir .. name .. ext
        if lfs.attributes(p, "mode") == "file" then return absolutePath(p) end
    end
    return nil
end

-- Igual que compact() de highlight_menu_items.lua de ZenOS: sin esto los botones de solo ícono no muestran
-- el svg (hace falta un alto y un tamaño de ícono explícitos).
local function compact(buttons)
    local Screen = require("device").screen
    for _i, row in ipairs(buttons) do
        for _j, button in ipairs(row) do
            if button.icon then
                button.height = Screen:scaleBySize(button.text and 28 or 32)
                if not button.text then button.icon_width, button.icon_height = button.height, button.height end
            end
        end
    end
end

-- Va atado al Selection menu del plugin (no tiene un ajuste propio): con el Selection menu activado, mantener
-- apretado una imagen muestra este cartel; con el Selection menu apagado se abre directo el visor nativo de
-- KOReader, como siempre. Se evalúa en cada mantener apretado, así que el cambio vale al instante.
function M.enabled(ui)
    if not (G_reader_settings and G_reader_settings:readSetting("page_scrubber_selection_menu_enabled") == true) then
        return false
    end
    return (ui and ui.rolling and ui.document and Scanner.isSupported(ui)) and true or false
end

-- Misma firma del layout que usan el escaneo y Pins (si cambia la fuente / márgenes, la página guardada no vale)
local function layoutSig(ui)
    local Screen = require("device").screen
    local total = (ui.document and ui.document.getPageCount and ui.document:getPageCount()) or 0
    return table.concat({ tostring(total), tostring(Screen:getDPI()),
                          tostring(Screen:getWidth()), tostring(Screen:getHeight()) }, "|")
end

-- Todos los <img> en orden (false si no hay src: así los índices siguen alineados con los nodos)
local function imgSrcs(html)
    local out = {}
    for tag in html:gmatch("<[iI][mM][gG]%f[%s/>][^>]*>") do
        out[#out + 1] = tag:match('[sS][rR][cC]%s*=%s*"([^"]+)"') or tag:match("[sS][rR][cC]%s*=%s*'([^']+)'") or false
    end
    return out
end

-- Todos los <image> (dentro de un <svg>, típico de las portadas) en orden
local function svgRefs(html)
    local out = {}
    for tag in html:gmatch("<[iI][mM][aA][gG][eE]%f[%s/>][^>]*>") do
        out[#out + 1] = tag:match('[hH][rR][eE][fF]%s*=%s*"([^"]+)"') or tag:match("[hH][rR][eE][fF]%s*=%s*'([^']+)'") or false
    end
    return out
end

-- Busca el <img> / <svg> que hay bajo `pos` (coordenadas del documento). Misma búsqueda de nodos que
-- imageXPointer de ZenOS: sube por los padres del texto más cercano y prueba las cajas de cada nodo.
-- Devuelve: etiqueta ("img" | "svg"), número de orden de esa etiqueta dentro del HTML del padre, y ese HTML.
local function heldNode(document, pos)
    local raw = document._document
    local okr, range = pcall(raw.getTextFromPositions, raw, pos.x, pos.y, pos.x, pos.y, false, false, true)
    local parent = okr and range and range.pos0 and range.pos0:match("^(.*)/")
    local guard = 0
    while parent and parent ~= "" and guard < 16 do
        guard = guard + 1
        local okh, html, _css, nodes = pcall(document.getHTMLFromXPointer, document, parent, 0x8000, false)
        if okh and nodes then
            if type(html) ~= "string" or html == "" then
                local ok2, h2 = pcall(document.getHTMLFromXPointer, document, parent, 0, false)
                html = ok2 and h2 or nil
            end
            local paths, counts = {}, {}
            local n_img, n_svg = 0, 0
            for row in tostring(nodes):gmatch("[^\n]+") do
                local level, tag = row:match("^%d+\t(%d+)\t%d+\t([^\t]+)")
                if level then
                    level = tonumber(level)
                    if not next(paths) then
                        paths[level] = parent
                    else
                        counts[level] = counts[level] or {}
                        counts[level][tag] = (counts[level][tag] or 0) + 1
                        paths[level] = (paths[level - 1] or parent) .. "/" .. tag .. "[" .. counts[level][tag] .. "]"
                    end
                    counts[level + 1] = nil
                    if tag == "img" or tag == "svg" then
                        if tag == "img" then n_img = n_img + 1 else n_svg = n_svg + 1 end
                        local xp = paths[level] .. ".0"
                        local okb, boxes = pcall(raw.getWordBoxesFromPositions, raw, xp, xp, true, true)
                        for _i, box in ipairs(okb and boxes or {}) do
                            if pos.x >= box.x0 and pos.x < box.x1 and pos.y >= box.y0 and pos.y < box.y1 then
                                if type(html) == "string" and html ~= "" then
                                    return tag, (tag == "img") and n_img or n_svg, html
                                end
                                return nil
                            end
                        end
                    end
                end
            end
        end
        parent = parent:match("^(.*)/")
    end
    return nil
end

-- Ruta (dentro del EPUB) de la imagen que se tocó, o nil
local function resolvePath(ui, doc_pos, image)
    local by_base = Scanner.getFileIndex(ui)
    if not by_base then return nil end

    -- 1) por el nodo bajo el dedo
    local ok, path = pcall(function()
        local tag, idx, html = heldNode(ui.document, doc_pos)
        if not tag then return nil end
        local refs = (tag == "img") and imgSrcs(html) or svgRefs(html)
        local ref = refs[idx] or ((#refs == 1) and refs[1]) or nil
        if ref then return Scanner._resolveRef(by_base, ref) end
        return nil
    end)
    if ok and path then return path end

    -- 2) por tamaño entre las imágenes de la página (o la única que haya)
    local ok2, found = pcall(function()
        local cands = Scanner.listPageImages(ui, ui:getCurrentPage())
        if #cands == 0 then return nil end
        local w, h
        if type(image) == "table" and image.getWidth then w, h = image:getWidth(), image:getHeight() end
        if w and h then
            local match, n = nil, 0
            for _i, c in ipairs(cands) do
                local cw, ch = Scanner.probeSize(c.data)
                if cw == w and ch == h then match, n = c, n + 1 end
            end
            if n == 1 then return match.path end
        end
        if #cands == 1 then return cands[1].path end
        return nil
    end)
    if ok2 then return found end
    return nil
end

-- Marca / desmarca como favorita. Devuelve true si quedó marcada.
local function toggleFavorite(ui, path)
    local book = Scanner.getBook(ui)
    book.fav = book.fav or {}
    local now
    if book.fav[path] then
        book.fav[path] = nil
        now = false
    else
        -- Se guarda la página de ahora y la firma del layout (Pins la usa si el libro no se escaneó)
        local page = ui.document and ui:getCurrentPage() or nil
        book.fav[path] = { page = page, sig = layoutSig(ui) }
        now = true
    end
    Scanner.flush(ui)
    return now
end

local function isFavorite(ui, path)
    local book = Scanner.getBook(ui)
    return (book and book.fav and path and book.fav[path]) and true or false
end

-- ── El cartel ──────────────────────────────────────────────────────────────
-- Copia de References.imageMenu de ZenOS (modules/reader/references.lua): un ButtonDialog con botones de solo
-- ícono, anclado al dedo. Primer botón: pin (marca la imagen como favorita; pin-off si ya lo está); segundo: expandir (el visor nativo).

-- Muestra un aviso de error ARRIBA del visor nativo (si se mostrara antes, el visor lo taparía)
local function showErrorLater(err)
    UIManager:scheduleIn(0.8, function()
        local okI, InfoMessage = pcall(require, "ui/widget/infomessage")
        if okI and InfoMessage then
            UIManager:show(InfoMessage:new{
                text = "Page Scrubber (image_hold): " .. tostring(err):sub(1, 400),
                timeout = 10,
            })
        end
    end)
end

-- highlight: el ReaderHighlight; ges: el gesto de mantener apretado; spec: lo que iba al ImageViewer
-- (spec.image es la imagen); open: crea el visor real (la fábrica original de ImageViewer)
function M.menu(highlight, ges, spec, open)
    local ButtonDialog = require("ui/widget/buttondialog")
    local ui = highlight.ui
    local position = ges.pos
    local image = spec.image

    -- Qué imagen es (ruta dentro del EPUB), para el favorito
    local doc_pos = highlight.view:screenToPageTransform(position)
    local path = nil
    if doc_pos then
        local okp, res = pcall(resolvePath, ui, doc_pos, image)
        if okp then path = res end
    end
    local fav = isFavorite(ui, path)

    local buttons = {{}}
    if path then
        buttons[1][#buttons[1] + 1] = {
            icon = resolveLocalIcon(icons_dir, fav and "pin-off" or "pin"),   -- pin.svg; pin-off.svg si ya está marcada
            callback = function()
                local now = toggleFavorite(ui, path)
                highlight:onClose()
                local okN, Notification = pcall(require, "ui/widget/notification")
                if okN and Notification then
                    UIManager:show(Notification:new{
                        text = now and _("Image bookmarked") or _("Bookmark removed"),
                    })
                end
            end,
        }
    end
    buttons[1][#buttons[1] + 1] = {
        icon = resolveLocalIcon(icons_dir, "expand"),
        callback = function()
            local viewer = open()
            image = nil -- El visor se queda con la imagen.
            highlight:onClose()
            UIManager:show(viewer)
        end,
    }
    compact(buttons)
    logger.info("page_scrubber image_hold: iconos del cartel:", tostring(buttons[1][1] and buttons[1][1].icon),
        tostring(buttons[1][2] and buttons[1][2].icon))
    local dialog = ButtonDialog:new{
        name = "highlight_image_dialog", buttons = buttons,
        shrink_unneeded_width = true,
        anchor = function() return position end,
    }
    dialog.onCloseWidget = function(self)
        if image then
            if type(image) == "function" then image(false)
            elseif spec.image_disposable ~= false and image.free then image:free() end
            image = nil
        end
        if highlight.highlight_dialog == self then highlight.highlight_dialog = nil end
        ButtonDialog.onCloseWidget(self)
    end
    highlight.highlight_dialog = dialog
    return dialog
end

-- ── Íconos por ruta ──────────────────────────────────────────────────────────
-- El IconWidget de KOReader NO acepta una ruta absoluta como `icon`: la toma por un nombre, no lo conoce y dibuja
-- el triángulo de advertencia. ZenOS lo resuelve parcheando IconWidget.init (install_icon_hook en
-- common/icon_packs.lua): si `icon` es una ruta absoluta a un archivo, se usa como `file`. Es lo mismo que se
-- hace acá (solo para rutas absolutas existentes; el resto del comportamiento queda igual).
local function installIconPathHook()
    local okW, IconWidget = pcall(require, "ui/widget/iconwidget")
    if not okW or not IconWidget or IconWidget._ps_icon_path_hook then return end
    IconWidget._ps_icon_path_hook = true
    local original_init = IconWidget.init
    function IconWidget:init(...)
        -- Cualquier `icon` con "/" es una ruta (los nombres de ícono de KOReader nunca la llevan); si existe el archivo,
        -- se usa como `file`. Antes solo valían las absolutas y en el Kindle (ruta relativa) fallaba.
        if not self.image and not self.file and type(self.icon) == "string" and self.icon:find("/", 1, true) then
            local lfs = require("libs/libkoreader-lfs")
            if lfs.attributes(self.icon, "mode") == "file" then self.file = self.icon end
        end
        return original_init(self, ...)
    end
end

-- ── Instalación (una sola vez por sesión de KOReader) ───────────────────────────
-- Antes se parcheaba ReaderHighlight:onHold (como ZenOS), pero con otros plugins que también tocan ese gesto
-- el parche podía quedar fuera de la cadena (en el log aparecía "hold on image" y el visor nativo, sin ninguna
-- línea de este módulo). Ahora se parchea ImageViewer.new de forma permanente: es el punto por donde pasa SIEMPRE
-- el visor al mantener apretado una imagen, sin importar quién más haya parcheado onHold. Solo se interviene
-- cuando quien lo crea es ReaderHighlight; cualquier otro uso de ImageViewer queda igual.
function M.install()
    installIconPathHook()
    local okI, ImageViewer = pcall(require, "ui/widget/imageviewer")
    if not (okI and ImageViewer) or ImageViewer._ps_image_hold_patched then return end
    ImageViewer._ps_image_hold_patched = true
    local factory = ImageViewer.new

    ImageViewer.new = function(class, spec)
        local info = debug.getinfo(2, "S")
        local source = info and info.source or ""
        if source:find("readerhighlight", 1, true) then
            -- Quién llama: el onHold de ReaderHighlight. Sus variables locales (self, ges) dan el gesto exacto.
            local highlight, ges
            for i = 1, 8 do
                local name, value = debug.getlocal(2, i)
                if not name then break end
                if name == "self" then highlight = value elseif name == "ges" then ges = value end
            end
            local ui = highlight and highlight.ui
            if not (ges and ges.pos) and highlight then
                -- Respaldo: la posición del mantener apretado que guarda ReaderHighlight (en rolling = pantalla)
                local pos = highlight.hold_ges_pos or highlight.hold_pos
                if pos and pos.x and pos.y then ges = { pos = pos } end
            end
            logger.info("page_scrubber image_hold: ImageViewer pedido por ReaderHighlight; cartel:",
                (ui and M.enabled(ui) and ges and ges.pos) and "si" or "no (deshabilitado o sin posicion)")
            if ui and M.enabled(ui) and ges and ges.pos then
                local okm, dialog = pcall(M.menu, highlight, ges, spec, function() return factory(class, spec) end)
                if okm and dialog then return dialog end
                logger.warn("page_scrubber image_hold: no se pudo armar el cartel, se abre el visor:", dialog)
                showErrorLater(dialog)
            end
        end
        return factory(class, spec)
    end
    logger.info("page_scrubber image_hold: instalado (ImageViewer.new)")
end

return M
