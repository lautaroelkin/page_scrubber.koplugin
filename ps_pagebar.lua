--[[
    Barra de página gris (la misma del diccionario flotante): pista gris clara + perilla gris oscura,
    redondeadas, que marca en qué "página" de un texto largo se está. Se usa en el panel de detalle del
    split y en las cards del modo estudio (cita / nota que no entran completas).

    Cada texto largo se desplaza de a una página entera (sin solapar líneas): en e-ink no hay animación,
    así que un salto de pocas líneas desorienta.
]]

local Blitbuffer = require("ffi/blitbuffer")
local Geom = require("ui/geometry")
local UIManager = require("ui/uimanager")

local PageBar = {}

-- ÚNICO lugar con las medidas de la barra (en px base: cada pantalla las escala con su propia función).
-- Lo usan el diccionario flotante, el menú de notas, el panel de detalle del split y las cards de estudio:
-- para cambiar el ancho de la barra o de la zona tocable se cambia acá y vale para todos.
--   hit_left:  cuánto entra la zona tocable hacia la IZQUIERDA del borde derecho de la barra (hacia el texto;
--              chica para no pisar los swipes del texto)
--   hit_right: cuánto se extiende hacia la DERECHA (donde ya no hay texto)
PageBar.METRICS = { bar_w = 5, min_thumb = 28, hit_left = 20, hit_right = 18 }

-- Medidas ya escaladas: PageBar.px(scale_fn) -> { bar_w, min_thumb, hit = { left, right } }
function PageBar.px(scale_fn)
    local m = PageBar.METRICS
    return {
        bar_w = scale_fn(m.bar_w),
        min_thumb = scale_fn(m.min_thumb),
        hit = { left = scale_fn(m.hit_left), right = scale_fn(m.hit_right) },
    }
end

-- Rectángulo con esquinas redondeadas (mismo arco que paintCornerRect del resto del plugin)
local function paintPill(bb, x, y, w, h, color)
    if w <= 0 or h <= 0 then return end
    local r = math.min(math.floor(w / 2), math.floor(h / 2))
    if r <= 0 then bb:paintRect(x, y, w, h, color); return end
    bb:paintRect(x + r, y, w - 2 * r, h, color)
    bb:paintRect(x, y + r, r, math.max(1, h - 2 * r), color)
    bb:paintRect(x + w - r, y + r, r, math.max(1, h - 2 * r), color)
    for j = 0, r - 1 do
        local arc = math.ceil(math.sqrt(r * r - (r - j - 0.5) * (r - j - 0.5)))
        if arc > 0 then
            bb:paintRect(x + r - arc, y + j, arc, 1, color)
            bb:paintRect(x + w - r, y + j, arc, 1, color)
            bb:paintRect(x + r - arc, y + h - 1 - j, arc, 1, color)
            bb:paintRect(x + w - r, y + h - 1 - j, arc, 1, color)
        end
    end
end

-- Cantidad de páginas de un texto de `total` líneas con `per` líneas por página
function PageBar.pages(total, per)
    return math.max(1, math.ceil(total / math.max(1, per)))
end

-- Número de página (1..n) de la línea `first` (primera línea visible)
function PageBar.pageOf(first, per)
    return math.floor((math.max(1, first) - 1) / math.max(1, per)) + 1
end

-- Primera línea de una página, y la primera línea de la última página
function PageBar.firstOf(page, per) return (page - 1) * per + 1 end
function PageBar.lastFirst(total, per) return (PageBar.pages(total, per) - 1) * per + 1 end

-- Pinta la barra. Devuelve el estado (para los toques) o nil si el texto cabe en una sola página.
--   x, y: esquina de arriba a la izquierda; bar_w: ancho; track_h: alto de la pista
--   hit = { left, right } (px): zona tocable (st.rect); ver PageBar.METRICS
function PageBar.paint(bb, x, y, bar_w, track_h, page, pages, min_thumb, hit)
    if pages <= 1 or track_h <= 0 then return nil end
    page = math.max(1, math.min(pages, page))
    local thumb_h = math.min(track_h, math.max(min_thumb or 0, math.floor(track_h / pages)))
    local thumb_y = math.floor((page - 1) / (pages - 1) * (track_h - thumb_h) + 0.5)
    paintPill(bb, x, y, bar_w, track_h, Blitbuffer.COLOR_LIGHT_GRAY)
    paintPill(bb, x, y + thumb_y, bar_w, thumb_h, Blitbuffer.COLOR_DARK_GRAY)
    local st = { x = x, y = y, w = bar_w, h = track_h, page = page, pages = pages,
                 thumb_y = y + thumb_y, thumb_h = thumb_h }
    if hit then
        st.rect = Geom:new{ x = x + bar_w - hit.left, y = y, w = hit.left + hit.right, h = track_h }
    end
    return st
end

-- Página (1..pages) a la que corresponde una altura de la pantalla sobre la barra: la perilla queda centrada
-- en el dedo, igual que en la barra del diccionario. Sirve para saltar directo al lugar tocado.
function PageBar.pageAt(st, tap_y)
    if not st or st.pages <= 1 then return 1 end
    local usable = math.max(1, st.h - st.thumb_h)
    local rel = math.max(0, math.min(usable, tap_y - st.y - math.floor(st.thumb_h / 2)))
    return math.floor(rel / usable * (st.pages - 1) + 0.5) + 1
end

-- Barra CONTINUA (para texto que se desplaza por líneas, como el editor de notas): el cursor mide lo que se ve
-- del texto (high - low) y se mueve con el scroll real, sin saltos de página. low / high: fracción del texto
-- visible (la que reporta la barra de KOReader). Devuelve el estado (st.continuous) o nil si todo el texto cabe.
-- thumb_span (opcional): fracción visible con la que se calcula el ALTO del cursor; si se la fija, el cursor mide
-- siempre lo mismo (lo visible de KOReader varía unos píxeles según qué líneas quedan a la vista al arrastrar).
function PageBar.paintRatio(bb, x, y, bar_w, track_h, low, high, min_thumb, hit, thumb_span)
    local span = math.max(0, (high or 1) - (low or 0))
    if span >= 0.999 or track_h <= 0 then return nil end
    local thumb_h = math.min(track_h, math.max(min_thumb or 0, math.floor((thumb_span or span) * track_h + 0.5)))
    local progress = math.max(0, math.min(1, (low or 0) / math.max(0.001, 1 - span)))
    local thumb_y = math.floor(progress * (track_h - thumb_h) + 0.5)
    paintPill(bb, x, y, bar_w, track_h, Blitbuffer.COLOR_LIGHT_GRAY)
    paintPill(bb, x, y + thumb_y, bar_w, thumb_h, Blitbuffer.COLOR_DARK_GRAY)
    local st = { x = x, y = y, w = bar_w, h = track_h, continuous = true, progress = progress,
                 thumb_y = y + thumb_y, thumb_h = thumb_h }
    if hit then
        st.rect = Geom:new{ x = x + bar_w - hit.left, y = y, w = hit.left + hit.right, h = track_h }
    end
    return st
end

-- Posición (0 = arriba, 1 = abajo) que corresponde a una altura de la pantalla en una barra continua: el cursor
-- queda centrado en el dedo
function PageBar.ratioAt(st, tap_y)
    local usable = math.max(1, st.h - st.thumb_h)
    local rel = math.max(0, math.min(usable, tap_y - st.y - math.floor(st.thumb_h / 2)))
    return rel / usable
end

-- ── Controlador de toques de la barra (el mismo para todas las pantallas) ──────────────────────────
-- opts.state()        -> estado de la barra tal como lo devolvió PageBar.paint (con rect), o nil
-- opts.go(page, prev) -> mover el texto a esa página (prev: la página en la que estaba)
-- Cada pantalla solo cablea sus gestos a estos métodos; devuelven true si consumieron el gesto:
--   touch(ges)           el dedo bajó (marca si fue sobre la zona tocable; nunca consume)
--   tap(ges)             toque en la barra: salta al lugar exacto
--   drag(ges, can_start) pan / hold_pan: arrastra la perilla. Solo arranca si el dedo BAJÓ sobre la zona (touch);
--                        con can_start=true (hold) también si el gesto empieza sobre ella. Una vez arrancado
--                        sigue al dedo en cualquier x hasta soltar, así un swipe del texto que pasa cerca de la
--                        barra no la agarra.
--   release()            pan_release / hold_release
--   swipe()              consume el swipe que cierra un arrastre rápido sobre la barra
function PageBar.controller(opts)
    local c = { dragging = false, touch_in = false }

    local function state()
        local st = opts.state()
        if st and st.rect and (st.continuous or (st.pages and st.pages > 1)) then return st end
        return nil
    end
    local function inZone(ges)
        local st = state()
        return st ~= nil and ges ~= nil and ges.pos ~= nil and ges.pos:intersectWith(st.rect) and true or false
    end
    local function jumpTo(st, y)
        if st.continuous then
            -- Barra continua: go(posición 0..1, posición anterior)
            local target = PageBar.ratioAt(st, y)
            if math.abs(target - st.progress) >= 0.004 then
                local prev = st.progress
                st.progress = target
                opts.go(target, prev)
            end
            return
        end
        local target = PageBar.pageAt(st, y)
        if target ~= st.page then
            local prev = st.page
            st.page = target
            opts.go(target, prev)
        end
    end

    function c:clear() self.dragging, self.touch_in = false, false end

    function c:touch(ges)
        self.dragging = false
        self.touch_in = inZone(ges)
        return false
    end

    function c:tap(ges)
        if inZone(ges) then
            local st = state()
            self:clear()
            jumpTo(st, ges.pos.y)
            return true
        end
        self.touch_in = false
        return false
    end

    function c:drag(ges, can_start_here)
        local st = state()
        if not (st and ges and ges.pos) then return false end
        if not self.dragging then
            if not (self.touch_in or (can_start_here and inZone(ges))) then return false end
            self.dragging = true
        end
        jumpTo(st, ges.pos.y)
        return true
    end

    function c:release()
        if self.dragging then
            self:clear()
            return true
        end
        self.touch_in = false
        return false
    end

    function c:swipe()
        if self.dragging or self.touch_in then
            self:clear()
            return true
        end
        return false
    end

    return c
end

-- ── Reemplazo de la barra de scroll de un widget de KOReader ────────────────────────────────────────
-- Busca la barra de scroll de un ScrollHtmlWidget / ScrollTextWidget
local function findScrollBar(widget)
    if not widget then return nil end
    if widget.v_scroll_bar then return widget.v_scroll_bar end
    if widget.scroll_bar then return widget.scroll_bar end
    if widget.vscroll_bar then return widget.vscroll_bar end
    if widget.scrollbar then return widget.scrollbar end
    local function scan(node)
        if type(node) ~= "table" then return nil end
        if type(node.set) == "function" and node.low ~= nil and node.high ~= nil then
            return node
        end
        for _, child in ipairs(node) do
            local found = scan(child)
            if found then return found end
        end
        return nil
    end
    return scan(widget[1])
end

-- Cambia la barra de scroll de w (ScrollHtmlWidget: diccionario y menú de notas; ScrollTextWidget: editor de
-- notas) por la barra gris paginada: tocar salta al lugar exacto, se arrastra con el dedo (aunque se corra de
-- costado) y no se mezcla con los swipes del texto. Es la ÚNICA implementación: se arregla acá y vale para todos.
--   fallback_dialog: diálogo donde se registran los toques si el widget no trae el suyo (w.dialog)
--   scale_fn:        función de escala de la pantalla que la usa (px base -> px)
--   opts.continuous: true para texto que se desplaza por líneas (editor de notas): la barra mide lo que se ve y
--                    se mueve sin saltos de página; por defecto es paginada (ScrollHtmlWidget)
-- Devuelve release(): desregistra los toques (se llama sola al hacer w:free(); hay que llamarla a mano si el widget
-- se reemplaza sin liberarlo, como hace el InputText al editar).
function PageBar.attach(w, fallback_dialog, scale_fn, opts)
    local sb = findScrollBar(w)
    if not sb then return nil end

    local px = PageBar.px(scale_fn)
    -- Nunca más ancha que el lugar que el widget le reservó en su layout (el editor lo calcula KOReader)
    local sb_w = math.min(sb.width or px.bar_w, px.bar_w)
    sb.width = sb_w
    if sb.dimen then sb.dimen.w = sb_w end

    local target_dialog = w.dialog or fallback_dialog

    local continuous = opts and opts.continuous

    -- Fracción visible "de referencia" del texto: líneas a la vista / líneas totales (no cambia al desplazar)
    local locked_span = nil
    local function stableSpan()
        local inner = w.text_widget
        if type(inner) ~= "table" then return nil end
        local ok, vis, all = pcall(function() return inner:getVisLineCount(), inner:getAllLineCount() end)
        if ok and vis and all and all > 0 and vis > 0 and vis < all then
            return vis / all
        end
        return nil
    end

    -- Posición actual del texto (0 = arriba, 1 = abajo) según lo último que reportó la barra de KOReader
    local function currentProgress()
        local span = (sb.high or 1) - (sb.low or 0)
        if span >= 0.999 then return 0 end
        return math.max(0, math.min(1, (sb.low or 0) / math.max(0.001, 1 - span)))
    end

    local function refreshWidget()
        if target_dialog then
            UIManager:setDirty(target_dialog, function()
                return "ui", w.dimen
            end)
        end
    end

    -- Mover el texto a una página (la perilla ya la dibuja PageBar según el scroll)
    local function goToPage(target_page)
        local st = sb._bar_state
        if not st or not st.pages or st.pages <= 1 then return end
        local ratio = (st.pages > 1) and ((target_page - 1) / (st.pages - 1)) or 0
        if type(w.scrollToRatio) == "function" then
            w:scrollToRatio(ratio)
        end
        refreshWidget()
    end

    -- Mover el texto a una posición 0..1 (barra continua). scrollToRatio de KOReader no siempre mide "ratio"
    -- como la posición de la perilla, así que se corrige leyendo dónde quedó realmente el texto (a lo sumo 3 veces).
    local function goToRatio(target)
        if type(w.scrollToRatio) ~= "function" then return end
        local r = math.max(0, math.min(1, target))
        for _i = 1, 3 do
            local before = sb.low
            w:scrollToRatio(r)
            if sb.low == before then break end   -- la barra no se actualizó: no hay nada que corregir
            local err = target - currentProgress()
            if math.abs(err) < 0.02 then break end
            r = math.max(0, math.min(1, r + err))
        end
        refreshWidget()
    end

    -- Pinta la barra con PageBar (el mismo dibujo y la misma zona tocable que en el resto del plugin)
    sb.paintTo = function(self_sb, bb, x, y)
        local low = self_sb.low or 0
        local high = self_sb.high or 1
        local span = high - low

        if span >= 0.999 then
            self_sb._bar_state = nil
            return
        end

        if continuous then
            local bar_w = self_sb.width or sb_w
            local track_h = (self_sb.dimen and self_sb.dimen.h) or self_sb.height or 0
            if track_h <= 0 then return end
            -- El alto del cursor se fija una sola vez por widget (el editor arma uno nuevo con cada cambio del
            -- texto): así no se achica ni se agranda al arrastrar, igual que al hacer swipe.
            if not locked_span then
                locked_span = stableSpan() or span
            end
            self_sb._bar_state = PageBar.paintRatio(bb, x, y, bar_w, track_h, low, high, px.min_thumb, px.hit,
                locked_span)
            return
        end

        local pages = math.max(2, math.ceil(1 / math.max(0.01, span) - 0.001))
        local progress = math.max(0, math.min(1, low / math.max(0.001, 1 - span)))
        local page = math.max(1, math.min(pages, math.floor(progress * (pages - 1) + 0.5) + 1))

        local bar_w = self_sb.width or sb_w
        local track_h = (self_sb.dimen and self_sb.dimen.h) or self_sb.height or 0
        if track_h <= 0 then return end

        self_sb._bar_state = PageBar.paint(bb, x, y, bar_w, track_h, page, pages, px.min_thumb, px.hit)
    end

    local released = false
    local zone_ids = nil

    if target_dialog and type(target_dialog.registerTouchZones) == "function" then
        local uid = tostring(w)
        local full_zone = { ratio_x = 0, ratio_y = 0, ratio_w = 1, ratio_h = 1 }

        local ctl = PageBar.controller({
            state = function() return sb._bar_state end,
            go = continuous and goToRatio or goToPage,
        })

        zone_ids = {
            "PSBarTap_" .. uid,
            "PSBarHold_" .. uid,
            "PSBarPan_" .. uid,
            "PSBarHoldPan_" .. uid,
            "PSBarPanRel_" .. uid,
            "PSBarHoldRel_" .. uid,
            "PSBarTouch_" .. uid,
            "PSBarSwipe_" .. uid,
        }

        target_dialog:registerTouchZones({
            { id = zone_ids[1], ges = "tap",          screen_zone = full_zone, handler = function(ges) return ctl:tap(ges) end },
            { id = zone_ids[2], ges = "hold",         screen_zone = full_zone, handler = function(ges) return ctl:drag(ges, true) end },
            { id = zone_ids[3], ges = "pan",          screen_zone = full_zone, handler = function(ges) return ctl:drag(ges, false) end },
            { id = zone_ids[4], ges = "hold_pan",     screen_zone = full_zone, handler = function(ges) return ctl:drag(ges, false) end },
            { id = zone_ids[5], ges = "pan_release",  screen_zone = full_zone, handler = function() return ctl:release() end },
            { id = zone_ids[6], ges = "hold_release", screen_zone = full_zone, handler = function() return ctl:release() end },
            { id = zone_ids[7], ges = "touch",        screen_zone = full_zone, handler = function(ges) return ctl:touch(ges) end },
            { id = zone_ids[8], ges = "swipe",        screen_zone = full_zone, handler = function() return ctl:swipe() end },
        })
    end

    local function release()
        if released then return end
        released = true
        if zone_ids and target_dialog and type(target_dialog.unregisterTouchZones) == "function" then
            pcall(function() target_dialog:unregisterTouchZones(zone_ids) end)
        end
        sb._bar_state = nil
    end

    local orig_free = w.free
    w.free = function(self_w, ...)
        release()
        if orig_free then
            return orig_free(self_w, ...)
        end
    end

    return release
end

return PageBar
