--[[--
Bookmark (dogear) del libro: diseño, tamaño y márgenes.

Basado en el plugin DogEar Manager. Usa las MISMAS claves de ajustes y la misma marca de "ya parcheado"
(ReaderDogear._dm_patched), así que si el otro plugin también está instalado los dos comparten valores y
nunca se aplica el parche dos veces (el tamaño se multiplicaría dos veces).

Los diseños son íconos del propio plugin (icons/, ver BUILTIN) y, además, cualquier SVG que el usuario
elija con el "+" de la grilla: ese archivo se copia a settings/page_scrubber/dogear_icons/ para que siga
funcionando aunque el original se mueva o se borre.
--]]--

local DataStorage = require("datastorage")
local Device = require("device")
local Geom = require("ui/geometry")
local UIManager = require("ui/uimanager")
local _ = require("ps_i18n").gettext
local lfs = require("libs/libkoreader-lfs")
local logger = require("logger")

local Screen = Device.screen

local plugin_path = debug.getinfo(1, "S").source:match("^@?(.*[/\\])") or "./"

-- Claves de ajustes (las mismas que usa DogEar Manager)
local S_ICON      = "dogear_custom_icon"
local S_ICON_NAME = "dogear_custom_icon_name"
local S_SCALE     = "dogear_scale_factor"
local S_MT        = "dogear_margin_top"
local S_MR        = "dogear_margin_right"

local DogearManager = {
    SCALE_MIN = 0.5,
    SCALE_MAX = 4.0,
    MAX_STEPS = 20,
    -- El margen de arriba admite un poco de negativo: algunos SVG traen aire adentro y así el ícono
    -- puede quedar pegado al borde de la pantalla
    MIN_TOP_STEPS = -3,
}

-- ---------------------------------------------------------------------------
-- Ajustes
-- ---------------------------------------------------------------------------
function DogearManager.read()
    local gs = G_reader_settings
    local icon = gs and gs:readSetting(S_ICON) or nil
    if icon and lfs.attributes(icon, "mode") ~= "file" then icon = nil end
    return {
        icon  = icon,
        scale = (gs and gs:readSetting(S_SCALE)) or 1,
        mt    = (gs and gs:readSetting(S_MT)) or 0,
        mr    = (gs and gs:readSetting(S_MR)) or 0,
    }
end

-- ¿Hay algún ajuste distinto del de fábrica?
function DogearManager.hasCustom()
    local gs = G_reader_settings
    if not gs then return false end
    return gs:readSetting(S_ICON) ~= nil or gs:readSetting(S_SCALE) ~= nil
        or gs:readSetting(S_MT) ~= nil or gs:readSetting(S_MR) ~= nil
end

local function save(v)
    local gs = G_reader_settings
    if not gs then return end
    if v.icon then
        gs:saveSetting(S_ICON, v.icon)
        gs:saveSetting(S_ICON_NAME, DogearManager.designName(v.icon) .. (v.icon:match("(%.[^%.]+)$") or ""))
    else
        gs:delSetting(S_ICON)
        gs:delSetting(S_ICON_NAME)
    end
    -- Los valores de fábrica se borran (así hasCustom() vuelve a ser falso)
    if math.abs((v.scale or 1) - 1) < 0.0001 then gs:delSetting(S_SCALE) else gs:saveSetting(S_SCALE, v.scale) end
    if (v.mt or 0) == 0 then gs:delSetting(S_MT) else gs:saveSetting(S_MT, v.mt) end
    if (v.mr or 0) == 0 then gs:delSetting(S_MR) else gs:saveSetting(S_MR, v.mr) end
end

function DogearManager.clampScale(x)
    x = math.floor(x * 10 + 0.5) / 10
    return math.max(DogearManager.SCALE_MIN, math.min(DogearManager.SCALE_MAX, x))
end

function DogearManager.clampSteps(n, min)
    return math.max(min or 0, math.min(DogearManager.MAX_STEPS, math.floor(n + 0.5)))
end

-- ---------------------------------------------------------------------------
-- Diseños
-- ---------------------------------------------------------------------------
-- Íconos del plugin que se ofrecen como diseños (por ahora son provisorios).
-- name es un texto traducible: se resuelve al listar, no al cargar el módulo.
local BUILTIN = {
    { file = "gravity-ui--bookmark-fill.svg", name = "Solid" },
    { file = "dogear-folded.svg",             name = "Folded" },
    { file = "gravity-ui--bookmark.svg",      name = "Bookmark" },
    { file = "bookmark.svg",                  name = "Ribbon" },
    { file = "award.svg",                     name = "Award" },
    { file = "pin.svg",                       name = "Pin" },
    { file = "paperclip.svg",                 name = "Clip" },
    { file = "img-folder-fav-filled.svg",     name = "Star" },
}

local function fileExists(p)
    return p ~= nil and lfs.attributes(p, "mode") == "file"
end

local function builtinPath(file)
    local ok, IconManager = pcall(require, "icon_manager")
    if ok and IconManager and IconManager.resolvePath then
        local p = IconManager.resolvePath(file)
        if p then return p end
    end
    local p = plugin_path .. "icons/" .. file
    return fileExists(p) and p or nil
end

local MAX_SVG_BYTES = 512 * 1024   -- igual que el resto de los íconos del plugin

function DogearManager.customDir()
    return DataStorage:getSettingsDir() .. "/page_scrubber/dogear_icons"
end

function DogearManager.designName(path)
    if not path then return nil end
    local base = path:match("([^/\\]+)$") or path
    for _i, b in ipairs(BUILTIN) do
        if b.file == base then return _(b.name) end
    end
    return (base:gsub("%.[^%.]+$", ""))
end

-- Los SVG que el usuario trajo con el "+" (normalmente uno solo, ver pruneCustom)
function DogearManager.listCustom()
    local out = {}
    local dir = DogearManager.customDir()
    local ok, iter, dir_obj = pcall(lfs.dir, dir)
    if not ok then return out end
    for entry in iter, dir_obj do
        if entry:lower():match("%.svg$") then
            out[#out + 1] = { name = DogearManager.designName(entry), path = dir .. "/" .. entry, custom = true }
        end
    end
    table.sort(out, function(a, b) return a.name:lower() < b.name:lower() end)
    return out
end

-- Los diseños que muestra la grilla: los del plugin y después los traídos con el "+"
function DogearManager.listDesigns()
    local designs = {}
    for _i, b in ipairs(BUILTIN) do
        local p = builtinPath(b.file)
        if p then designs[#designs + 1] = { name = _(b.name), path = p } end
    end
    for _i, c in ipairs(DogearManager.listCustom()) do designs[#designs + 1] = c end
    return designs
end

-- Trae un SVG elegido por el usuario. Devuelve la ruta que se guarda como diseño:
-- un ícono del plugin o uno ya importado se usan tal cual; cualquier otro se copia a la carpeta propia.
function DogearManager.importCustom(src)
    if type(src) ~= "string" or not src:lower():match("%.svg$") then return nil, "not an .svg" end
    if src:sub(1, #plugin_path) == plugin_path then return src end
    local dir = DogearManager.customDir()
    if src:sub(1, #dir + 1) == dir .. "/" then return src end

    local fin = io.open(src, "rb")
    if not fin then return nil, "cannot open source" end
    local data = fin:read("*a")
    fin:close()
    if not data or #data == 0 then return nil, "empty file" end
    if #data > MAX_SVG_BYTES then return nil, "file too big" end
    if not data:lower():find("<svg", 1, true) then return nil, "not a valid SVG" end

    if lfs.attributes(dir, "mode") ~= "directory" then
        pcall(function() require("util").makePath(dir) end)
    end
    local base = (src:match("([^/\\]+)$") or "icon.svg"):gsub("[^%w%._%- ]", "_")
    local dst = dir .. "/" .. base
    local tmp = dst .. ".tmp"
    local fout = io.open(tmp, "wb")
    if not fout then return nil, "cannot write" end
    local ok_w = fout:write(data)
    fout:close()
    if not ok_w then os.remove(tmp); return nil, "write failed" end
    os.remove(dst)
    local ok_r, err = os.rename(tmp, dst)
    if not ok_r then os.remove(tmp); return nil, err or "rename failed" end
    return dst
end

-- Borra los SVG importados menos el que se está usando (se llama al confirmar o cancelar la grilla)
function DogearManager.pruneCustom(keep)
    for _i, c in ipairs(DogearManager.listCustom()) do
        if c.path ~= keep then pcall(os.remove, c.path) end
    end
end

-- Copia del SVG sin fill-opacity / opacity: así siempre se ve al 100% sin importar cómo se exportó.
-- Para un raster devuelve la ruta original. out_name: nombre del archivo procesado (en la carpeta cache).
function DogearManager.processedPath(src_path, out_name)
    if not src_path or not src_path:lower():match("%.svg$") then return src_path end
    local cache_dir = DataStorage:getDataDir() .. "/cache"
    pcall(lfs.mkdir, cache_dir)
    local out_path = cache_dir .. "/" .. (out_name or "dogear_icon_processed.svg")
    -- Las vistas previas se reutilizan mientras el original no cambie
    if out_name then
        local a, b = lfs.attributes(src_path, "modification"), lfs.attributes(out_path, "modification")
        if a and b and b >= a then return out_path end
    end
    local f = io.open(src_path, "r")
    if not f then return src_path end
    local content = f:read("*a")
    f:close()
    content = content:gsub('%s+fill%-opacity%s*=%s*"[^"]*"', "")
    content = content:gsub("%s+fill%-opacity%s*=%s*'[^']*'", "")
    content = content:gsub('%s+opacity%s*=%s*"[^"]*"', "")
    content = content:gsub("%s+opacity%s*=%s*'[^']*'", "")
    local fw = io.open(out_path, "w")
    if not fw then return src_path end
    fw:write(content)
    fw:close()
    return out_path
end

-- Ruta de la vista previa de un diseño (para las casillas del selector)
function DogearManager.previewPath(path)
    local key = (path:match("([^/\\]+)$") or "icon"):gsub("[^%w%._%-]", "_")
    return DogearManager.processedPath(path, "dogear_preview_" .. key)
end

-- ---------------------------------------------------------------------------
-- Parche de ReaderDogear
-- ---------------------------------------------------------------------------
local function marginStepPx()
    local screen_min = math.min(Screen:getWidth(), Screen:getHeight())
    return math.max(2, math.ceil(screen_min / 128))
end

function DogearManager.topPx(steps) return steps * marginStepPx() end
function DogearManager.rightPx(steps) return steps * marginStepPx() end

-- Modo noche. ImageWidget invierte por su cuenta todo lo que dibuja cuando original_in_nightmode es true
-- (el valor por defecto) y no es un ícono: en un Kindle (inversión por hardware) eso deja el bookmark con los
-- colores originales, fondo blanco e ícono negro sobre la página negra. Los íconos tienen que quedar como el
-- resto de la interfaz, así que ese flag se apaga en el widget del bookmark. Es un valor que ImageWidget lee
-- recién al dibujar, por eso alcanza con cambiarlo después de que el widget ya está armado.
local function fixNightMode(rd_self)
    local icon = rd_self and rd_self.icon
    if icon and icon.original_in_nightmode ~= false then
        icon.original_in_nightmode = false
    end
end
DogearManager.fixNightMode = fixNightMode

-- Cuando DogEar Manager (el otro plugin) ya parcheó ReaderDogear, el parche de acá no se vuelve a aplicar
-- (el tamaño se multiplicaría dos veces) y el bookmark lo arma el otro plugin, que no resuelve el modo noche.
-- En ese caso solo se agrega un paso al final de setupDogear que corrige el modo noche.
local function patchNightModeOnly(ReaderDogear)
    if ReaderDogear._ps_night_patched then return end
    ReaderDogear._ps_night_patched = true
    local current = ReaderDogear.setupDogear
    if type(current) ~= "function" then return end
    ReaderDogear.setupDogear = function(rd_self, ...)
        local r1, r2 = current(rd_self, ...)
        pcall(fixNightMode, rd_self)
        return r1, r2
    end
end

function DogearManager.patch()
    local ok, err = pcall(function()
        local ReaderDogear = require("apps/reader/modules/readerdogear")
        -- Misma marca que DogEar Manager: si alguno de los dos ya lo parcheó, no se hace de nuevo
        if ReaderDogear._dm_patched then
            if not ReaderDogear._ps_patched then patchNightModeOnly(ReaderDogear) end
            return
        end
        ReaderDogear._dm_patched = true
        ReaderDogear._ps_patched = true   -- lo parcheó Page Scrubber (y no el otro plugin)

        local HorizontalGroup = require("ui/widget/horizontalgroup")
        local HorizontalSpan = require("ui/widget/horizontalspan")
        local ImageWidget = require("ui/widget/imagewidget")

        -- Margen de arriba negativo: ningún espaciador puede ser negativo, así que el ícono se pinta
        -- corrido hacia arriba (lo que sale de la pantalla se recorta solo).
        -- Tiene que ser un widget de verdad (WidgetContainer): KOReader les propaga eventos a todos los hijos
        -- del bookmark (widget:handleEvent) y, si faltaba ese método, crasheaba al primer evento.
        local WidgetContainer = require("ui/widget/container/widgetcontainer")
        local Shift = WidgetContainer:extend{ dy = 0 }
        function Shift:getSize()
            local child = self[1]
            return child and child:getSize() or Geom:new{ w = 0, h = 0 }
        end
        function Shift:paintTo(bb, x, y)
            local child = self[1]
            if child then child:paintTo(bb, x, y + self.dy) end
        end
        function Shift:resetLayout()
            local child = self[1]
            if child and child.resetLayout then child:resetLayout() end
        end
        function Shift:free() end   -- el hijo es del bookmark: no se libera acá

        local orig_setupDogear = ReaderDogear.setupDogear
        local orig_resetLayout = ReaderDogear.resetLayout
        local orig_updateDogearOffset = ReaderDogear.updateDogearOffset

        local function applyMarginOffset(rd_self)
            if not (rd_self.vgroup and rd_self.icon and rd_self.top_pad) then return end
            -- dogear_size puede ser nil mientras se re-renderiza el documento: sin esta guarda la
            -- aritmética falla y el error llega al ciclo de eventos de C (SIGABRT)
            if not rd_self.dogear_size or rd_self.dogear_size <= 0 then return end

            local ok_m, err_m = pcall(function()
                local gs = G_reader_settings
                local mt = DogearManager.topPx((gs and gs:readSetting(S_MT)) or 0)
                local mr = DogearManager.rightPx((gs and gs:readSetting(S_MR)) or 0)

                -- Distancia al borde de arriba; si queda negativa, el ícono sube ese tanto
                local eff = (rd_self.dogear_y_offset or 0) + mt
                local dy = math.min(0, eff)

                if rd_self[1] and rd_self[1].dimen then
                    rd_self[1].dimen.w = Screen:getWidth()
                    rd_self[1].dimen.h = math.max(1, eff + rd_self.dogear_size)
                end
                rd_self.top_pad.width = math.max(0, eff)

                local inner = rd_self.icon
                if mr > 0 then
                    if rd_self._dm_wrapper then
                        rd_self._dm_wrapper[1] = nil
                        rd_self._dm_wrapper:free()
                    end
                    rd_self._dm_wrapper = HorizontalGroup:new{
                        align = "top",
                        rd_self.icon,
                        HorizontalSpan:new{ width = mr },
                    }
                    inner = rd_self._dm_wrapper
                elseif rd_self._dm_wrapper then
                    rd_self._dm_wrapper[1] = nil
                    rd_self._dm_wrapper:free()
                    rd_self._dm_wrapper = nil
                end
                rd_self.vgroup[2] = (dy < 0) and Shift:new{ inner, dy = dy } or inner
                rd_self.vgroup:resetLayout()
            end)
            if not ok_m then logger.warn("page-scrubber dogear: applyMarginOffset failed:", err_m) end
        end

        ReaderDogear.setupDogear = function(rd_self, new_dogear_size)
            local gs = G_reader_settings
            local sf = (gs and gs:readSetting(S_SCALE)) or 1
            local icon_path = gs and gs:readSetting(S_ICON)

            -- Tamaño "de fábrica" (el que dicta KOReader según los márgenes), para poder reaplicar el factor
            rd_self._ps_base_size = new_dogear_size or rd_self.dogear_max_size

            if sf ~= 1 then
                if new_dogear_size then
                    new_dogear_size = math.ceil(new_dogear_size * sf)
                elseif rd_self.dogear_max_size then
                    new_dogear_size = math.ceil(rd_self.dogear_max_size * sf)
                end
            end

            if rd_self._dm_wrapper then
                rd_self._dm_wrapper[1] = nil
                rd_self._dm_wrapper:free()
                rd_self._dm_wrapper = nil
            end
            if rd_self._dm_custom_icon then
                rd_self._dm_custom_icon:free()
                rd_self._dm_custom_icon = nil
            end
            if rd_self.icon and rd_self.icon.text == nil then
                rd_self.icon:free()
                rd_self.icon = nil
            end

            orig_setupDogear(rd_self, new_dogear_size)

            if icon_path and lfs.attributes(icon_path, "mode") == "file" and rd_self.icon then
                rd_self.icon:free()
                -- Se usa IconWidget (el mismo widget con el que KOReader dibuja su propio dogear), no ImageWidget:
                -- así el modo noche se resuelve igual que con el ícono nativo en TODOS los dispositivos. Con
                -- ImageWidget + is_icon el celular lo invertía bien pero el Kindle (modo noche por hardware) lo
                -- dejaba con los colores originales: fondo blanco e ícono negro sobre la página negra.
                -- El archivo procesado lleva el nombre del ícono + fecha: IconWidget cachea por ruta y tamaño, y un
                -- nombre fijo mostraría el ícono anterior al cambiar de diseño.
                local key = (icon_path:match("([^/\\]+)$") or "icon"):gsub("[^%w%._%-]", "_")
                local stamp = lfs.attributes(icon_path, "modification") or 0
                local file = DogearManager.processedPath(icon_path, "dogear_active_" .. key .. "_" .. stamp .. ".svg")
                local ok_i, icon_w = pcall(function()
                    local IconWidget = require("ui/widget/iconwidget")
                    return IconWidget:new{
                        file = file,
                        width = rd_self.dogear_size,
                        height = rd_self.dogear_size,
                        alpha = true,
                    }
                end)
                if not (ok_i and icon_w) then
                    logger.warn("page-scrubber dogear: IconWidget falló, se usa ImageWidget:", icon_w)
                    icon_w = ImageWidget:new{
                        file = DogearManager.processedPath(icon_path),
                        width = rd_self.dogear_size,
                        height = rd_self.dogear_size,
                        alpha = true,
                        original_in_nightmode = false,
                        file_do_cache = false,
                    }
                end
                rd_self.icon = icon_w
                rd_self._dm_custom_icon = rd_self.icon
            end

            applyMarginOffset(rd_self)
        end

        if orig_resetLayout then
            ReaderDogear.resetLayout = function(rd_self, ...)
                orig_resetLayout(rd_self, ...)
                applyMarginOffset(rd_self)
            end
        end
        if orig_updateDogearOffset then
            ReaderDogear.updateDogearOffset = function(rd_self, ...)
                orig_updateDogearOffset(rd_self, ...)
                applyMarginOffset(rd_self)
            end
        end
    end)
    if not ok then logger.err("page-scrubber dogear: patch failed:", err) end
end

-- Repinta la franja de arriba (donde está el bookmark). Cubre también el tamaño anterior, por si el
-- bookmark achicó o se movió.
function DogearManager.refreshTop(ui)
    local dogear = ui and ui.view and ui.view.dogear
    if not dogear then return end
    local mt = DogearManager.topPx((G_reader_settings and G_reader_settings:readSetting(S_MT)) or 0)
    local h = math.max(1, (dogear.dogear_y_offset or 0) + (dogear.dogear_size or 0) + mt)
    local prev_h = DogearManager._last_h or 0
    DogearManager._last_h = h
    local region = Geom:new{ x = 0, y = 0, w = Screen:getWidth(), h = math.min(Screen:getHeight(), math.max(prev_h, h) + 4) }
    UIManager:setDirty(ui, "ui", region)
end

-- Reconstruye el bookmark del libro abierto con los ajustes actuales y repinta la franja de arriba
function DogearManager.applyLive(ui)
    local view = ui and ui.view
    local dogear = view and view.dogear
    if not dogear then return end
    pcall(function()
        -- Tamaño "de fábrica" que KOReader le dio según los márgenes del libro. Si el bookmark se armó antes del
        -- parche, su tamaño actual todavía es ese (sin factor). Si el parche es del otro plugin, no se toca.
        local base = dogear._ps_base_size
        local RD = package.loaded["apps/reader/modules/readerdogear"]
        if base == nil and RD and RD._ps_patched then base = dogear.dogear_size end
        dogear.dogear_size = nil   -- fuerza a reconstruir el ícono
        dogear:setupDogear(base)
        fixNightMode(dogear)
        dogear:resetLayout()
    end)
    DogearManager.refreshTop(ui)
end

-- Guarda los valores y los aplica en vivo. v = { icon = ruta | nil, scale, mt, mr }
function DogearManager.apply(ui, v)
    save(v)
    DogearManager.patch()
    DogearManager.applyLive(ui)
end

function DogearManager.reset(ui)
    DogearManager.apply(ui, { icon = nil, scale = 1, mt = 0, mr = 0 })
end

-- Al abrir un libro: solo se parchea si el usuario ya cambió algo (si no, KOReader queda intacto)
function DogearManager.onReaderReady(ui)
    if not DogearManager.hasCustom() then return end
    DogearManager.patch()
    DogearManager.applyLive(ui)
end

return DogearManager
