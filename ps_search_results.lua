--[[
    page_scrubber.koplugin/ps_search_results.lua

    El buscador de texto del libro de KOReader (Menú > Búsqueda > "Book text search") con el diseño del
    plugin. KOReader sigue haciendo toda la búsqueda (ReaderSearch); acá solo cambia lo que se ve:

      · la caja donde se escribe: el panel de KiKome sobre el teclado (ps_search_prompt.lua), con la píldora
        negra "All" (todos los resultados) y las flechas de resultado anterior / siguiente, sin opciones;
      · la lista "Search results": a pantalla completa, con el capítulo de cada resultado arriba, la página a
      la derecha y el texto encontrado en negrita. La píldora "Filter" tiene los tres filtros del menú de
      KOReader (todos, capítulo actual, página actual); "volver a la página original" no es un filtro, así que
      va aparte: subrayado a la derecha del título de la hoja.

    La barra de siguiente / anterior que aparece sobre el libro sigue siendo la de KOReader.

      require("ps_search_results").install(ui.search)

    Parchea solo esa instancia (onShowFulltextSearchInput y onShowFindAllResults). Si algo falla, se llama a la
    función original de KOReader, así que la búsqueda nunca se rompe.
]]--

local Blitbuffer     = require("ffi/blitbuffer")
local Geom           = require("ui/geometry")
local KOGettext      = require("gettext")
local LeftContainer  = require("ui/widget/container/leftcontainer")
local LineWidget     = require("ui/widget/linewidget")
local OverlapGroup   = require("ui/widget/overlapgroup")
local RightContainer = require("ui/widget/container/rightcontainer")
local T              = require("ffi/util").template
local TextBoxWidget  = require("ui/widget/textboxwidget")
local TextWidget     = require("ui/widget/textwidget")
local UIManager      = require("ui/uimanager")
local VerticalGroup  = require("ui/widget/verticalgroup")
local VerticalSpan   = require("ui/widget/verticalspan")
local logger         = require("logger")
local Kit            = require("svg_picker").kit

local U, face, fixed, subtitleColor, _ = Kit.U, Kit.face, Kit.fixed, Kit.subtitleColor, Kit._
local C_LINE = Blitbuffer.COLOR_LIGHT_GRAY

local M = {}

-- Settings > Reading Pop-Ups > Search (prendido por defecto)
local function enabled()
    return not (G_reader_settings and G_reader_settings:readSetting("page_scrubber_custom_search") == false)
end
M.enabled = enabled

-- ════════════════════════════════════════════════════════════════════════════
-- La caja donde se escribe
-- ════════════════════════════════════════════════════════════════════════════
function M.showInput(search, text)
    local ok_p, Prompt = pcall(require, "ps_search_prompt")
    if not (ok_p and type(Prompt) == "table") then error("ps_search_prompt no carga: " .. tostring(Prompt)) end
    local ui = search.ui

    local initial = text
    if initial == nil then
        initial = search.last_search_text
    end
    if initial == nil then
        pcall(function() initial = ui.doc_settings:readSetting("fulltext_search_last_search_text") end)
    end

    -- Las opciones de KOReader, detrás del botón de filtro de la caja (no se ven hasta tocarlo): mayúsculas, y en
    -- libros reflowables ignorar acentos y expresión regular (y palabras enteras en las versiones que la tienen).
    -- Igual que en KOReader, el tipo de búsqueda y las palabras enteras quedan para la próxima búsqueda.
    local rolling = ui.rolling and true or false
    local case_on = not search.case_insensitive
    local has_whole = (search.whole_words ~= nil)
    local types = rolling and search.search_types or {}

    local function optionsActive()
        if case_on then return true end
        if has_whole and search.whole_words then return true end
        return search.current_search_type ~= nil and search.current_search_type ~= search.default_search_type
    end

    local prompt
    local function openOptions()
        local ok_s, Sheet = pcall(require, "ps_sheet")
        if not (ok_s and type(Sheet) == "table" and Sheet.options) then return end

        -- Fila 1: las opciones que van por su cuenta (cada una se prende o se apaga sola)
        local row_a = { multi = true, selected = {}, options = { { id = "case", label = KOGettext("Case sensitive") } } }
        if case_on then row_a.selected.case = true end
        if has_whole then
            row_a.options[#row_a.options + 1] = { id = "whole", label = KOGettext("Whole words") }
            if search.whole_words then row_a.selected.whole = true end
        end

        -- Fila 2: los tipos de búsqueda, que se excluyen entre sí (puede quedar ninguno: la búsqueda simple)
        local row_b
        if #types > 0 then
            row_b = { toggle = true, options = {} }
            for i, st in ipairs(types) do
                -- la ayuda de la expresión regular es una pulsación larga que acá no existe: se quita del texto
                local label = ((st.text or ""):gsub("%s*%b()%s*$", ""))
                row_b.options[i] = { id = i, label = label }
                if search.current_search_type == st then row_b.selected = i end
            end
            row_b.on_pick = function(value)
                local st = value and types[value] or nil
                search.current_search_type = st or search.default_search_type
                if st and st.regex and has_whole then
                    search.whole_words = false
                    row_a.selected.whole = nil
                end
            end
        end

        row_a.on_pick = function(id, now_on)
            if id == "case" then
                case_on = now_on and true or false
            elseif id == "whole" then
                search.whole_words = now_on and true or false
                if now_on and rolling and search.current_search_type and search.current_search_type.regex then
                    search.current_search_type = search.default_search_type
                    if row_b then row_b.selected = nil end
                end
            end
        end

        Sheet.options{
            title = _("Search"),
            rows = row_b and { row_a, row_b } or { row_a },
            on_close = function()
                if prompt and not prompt._closed then prompt:refreshOptions() end
            end,
        }
    end

    prompt = Prompt.show{
        title = _("Search"),
        text = type(initial) == "string" and initial or "",
        all_text = KOGettext.pgettext("Search text", "All"),
        on_options = openOptions,
        options_active = optionsActive,
        -- Los botones llaman a ReaderSearch:searchCallback como los de KOReader: nil = todos los resultados,
        -- 0 = hacia adelante, 1 = hacia atrás. searchCallback lee el texto de search.input_dialog y la opción de
        -- mayúsculas de search.check_button_case.
        on_search = function(_value, kind, p)
            search.input_dialog = p
            search.check_button_case = { checked = case_on }
            local reverse = (kind == "prev" and 1) or (kind == "next" and 0) or nil
            UIManager:nextTick(function() search:searchCallback(reverse) end)
        end,
    }
    return true
end

-- ════════════════════════════════════════════════════════════════════════════
-- La lista de resultados
-- ════════════════════════════════════════════════════════════════════════════

-- El texto de cada resultado (con el encontrado en negrita) y su página: lo mismo que arma KOReader en
-- ReaderSearch:onShowFindAllResults cuando la búsqueda es nueva.
local function buildItemTexts(search)
    local ui = search.ui
    for _i, item in ipairs(search.findall_results) do
        local text = { TextBoxWidget.PTF_HEADER }
        if item.prev_text then
            table.insert(text, item.prev_text)
            if not item.prev_text:find("%s$") then table.insert(text, " ") end
        end
        table.insert(text, TextBoxWidget.PTF_BOLD_START)
        table.insert(text, item.matched_word_prefix)
        table.insert(text, item.matched_text)
        table.insert(text, item.matched_word_suffix)
        table.insert(text, TextBoxWidget.PTF_BOLD_END)
        if item.next_text then
            if not item.next_text:find("^[%s%p]") then table.insert(text, " ") end
            table.insert(text, item.next_text)
        end
        item.text = table.concat(text)

        local pageno = ui.rolling and ui.document:getPageFromXPointer(item.start) or item.start
        item.mandatory = ui.annotation:getPageRef(item.start, pageno) or pageno
        item.mandatory_dim_func = function() return pageno > ui:getCurrentPage() end
    end
end

-- El capítulo de un resultado (se pide solo para las filas que se dibujan y se guarda en el resultado).
local function chapterOf(search, item)
    if item._ps_chapter == nil then
        local title = ""
        local ok, res = pcall(function() return search.ui.toc:getTocTitleByPage(item.start) end)
        if ok and type(res) == "string" then title = res end
        item._ps_chapter = title
    end
    return item._ps_chapter
end

-- Una fila: el capítulo (gris, chico) a la izquierda y la página a la derecha, y debajo el texto encontrado.
local function makeItemRow(search)
    return function(_picker, row, row_w, row_h)
        local item = row.item
        local gap, line_h = U(12), U(1)
        local body_h = row_h - line_h
        local subc = subtitleColor()

        local page_w = TextWidget:new{
            text = _("Page") .. " " .. tostring(item.mandatory or ""), face = face(14), fgcolor = subc,
        }
        local psz = page_w:getSize()
        local chapter_w = TextWidget:new{
            text = chapterOf(search, item), face = face(14), fgcolor = subc,
            max_width = math.max(U(40), row_w - psz.w - gap),
        }
        local head_h = math.max(psz.h, chapter_w:getSize().h)
        local head = OverlapGroup:new{
            dimen = Geom:new{ w = row_w, h = head_h },
            LeftContainer:new{ dimen = Geom:new{ w = row_w, h = head_h }, chapter_w },
            RightContainer:new{ dimen = Geom:new{ w = row_w, h = head_h }, page_w },
        }
        local space = U(6)
        local avail = math.max(U(30), body_h - head_h - space - 2 * U(8))
        local snippet = TextBoxWidget:new{
            text = item.text or "", face = face(16), width = row_w,
            height = avail, height_adjust = true, height_overflow_show_ellipsis = true,
        }
        local col = VerticalGroup:new{ align = "left", head, VerticalSpan:new{ width = space }, snippet }
        return VerticalGroup:new{
            align = "left",
            fixed(row_w, body_h, LeftContainer:new{ dimen = Geom:new{ w = row_w, h = body_h }, col }),
            LineWidget:new{ dimen = Geom:new{ w = row_w, h = line_h }, background = C_LINE },
        }
    end
end

-- true si mostró la lista; false: que lo haga KOReader
function M.showResults(search, not_cached)
    if not search.last_search_hash or (not not_cached and search.findall_results == nil) then
        search:onShowFulltextSearchInput()   -- sin resultados guardados: la caja de búsqueda
        return true
    end
    local ok_lp, ListPicker = pcall(require, "ps_list_picker")
    if not (ok_lp and ListPicker) then return false end
    if not_cached then buildItemTexts(search) end

    local ui = search.ui
    local all = search.findall_results
    local state = { cur = all }   -- lo que se muestra ahora: todos los resultados o los de un filtro
    local picker

    local function firstVisible()
        if picker and picker.per_page and picker.page then return (picker.page - 1) * picker.per_page + 1 end
        return 1
    end

    -- ReaderSearch:gotoResultsItem y "Go back to original page" trabajan con search.result_menu
    local function syncShim()
        search.result_menu = search.result_menu or {}
        search.result_menu.item_table = state.cur
        search.result_menu.close_callback = function() if picker then picker:dismiss() end end
        search.result_menu.getFirstVisibleItemIndex = firstVisible
    end
    syncShim()

    local function pageOf(item)
        return ui.rolling and ui.document:getPageFromXPointer(item.start) or item.start
    end

    local function showFilter()
        local Sheet = require("ps_sheet")
        local cur_label, start_label = KOGettext("Current page"), KOGettext("Go back to original page")
        pcall(function()
            local pn = ui:getCurrentPage()
            local pn_or_xp = ui.rolling and ui.rolling:getLastProgress() or pn
            cur_label = T(KOGettext("Current page: %1"), ui.annotation:getPageRef(pn_or_xp, pn) or pn)
        end)
        pcall(function()
            local pn = ui.rolling and ui.document:getPageFromXPointer(search.start_page) or search.start_page
            start_label = T(KOGettext("Go back to original page: %1"), ui.annotation:getPageRef(search.start_page, pn) or pn)
        end)
        Sheet.options{
            title = _("Filter"),
            -- "Go back to original page" no es un filtro: va del lado derecho del título, subrayado
            header_action = {
                label = start_label,
                on_tap = function()
                    if not picker or picker.closed then return end
                    picker:dismiss()
                    search:onGoToStartPage()
                end,
            },
            rows = { {
                options = {
                    { id = "all", label = KOGettext("All results") },
                    { id = "chapter", label = KOGettext("Results in current chapter") },
                    { id = "page", label = cur_label },
                },
                close = true,
                on_pick = function(id)
                    if not picker or picker.closed then return end
                    if id == "all" then
                        state.cur = all
                        syncShim()
                        picker:reload(true)
                    elseif id == "chapter" then
                        local current_chapter = ui.toc:getTocTitleOfCurrentPage()
                        local new_items, started = {}, false
                        for _i, item in ipairs(state.cur) do
                            if chapterOf(search, item) == current_chapter then
                                new_items[#new_items + 1] = item
                                started = true
                            elseif started then
                                break   -- el capítulo terminó
                            end
                        end
                        state.cur = new_items
                        syncShim()
                        picker:reload(true)
                    elseif id == "page" then
                        local current_page = ui:getCurrentPage()
                        local index
                        for i, item in ipairs(state.cur) do
                            local item_page = pageOf(item)
                            if item_page == current_page then
                                index = i
                                break
                            elseif item_page > current_page then   -- no hay resultados en la página actual
                                index = i - 1
                                break
                            end
                        end
                        index = math.max(1, index or #state.cur)
                        picker.page = math.max(1, math.ceil(index / (picker.per_page or 1)))
                        picker:reload()
                    end
                end,
            } },
        }
    end

    local start_index = search.findall_results_item_index
    picker = ListPicker.show{
        title = function() return T(KOGettext("Search results (%1)"), #state.cur) end,
        subtitle = function() return T(KOGettext("Query: %1"), search.last_search_text or "") end,
        cancel_label = KOGettext("Close"),
        action_label = _("Filter"),
        action_keep_open = true,
        on_finish = function() showFilter() end,
        row_scale = 0.2,
        empty_text = KOGettext("No results in the document"),
        rows = function()
            local rows = {}
            for pos, item in ipairs(state.cur) do rows[pos] = { item = item, pos = pos } end
            return rows
        end,
        item_row = makeItemRow(search),
        on_tap = function(row, pk)
            pk:dismiss()   -- on_close guarda la página de la lista para volver a abrirla donde estaba
            local ok, err = pcall(search.gotoResultsItem, search, row.pos, true)   -- (true: guardar la ubicación actual)
            if not ok then logger.warn("PageScrubber: no se pudo ir al resultado:", err) end
        end,
        on_close = function()
            search.findall_results_item_index = firstVisible()
        end,
    }
    -- Reabrir donde se había quedado (por ejemplo, al volver desde el contador de la barra)
    if tonumber(start_index) and start_index > 1 and picker.per_page then
        picker:goToPage(math.ceil(start_index / picker.per_page))
    end
    search:showErrorNotification(#all)
    return true
end

-- ════════════════════════════════════════════════════════════════════════════
-- Los carteles de la búsqueda
-- ════════════════════════════════════════════════════════════════════════════
-- "Searching… (tap to cancel)", "No results in the document", "No results on following pages", "Too many hits"…
-- los crea ReaderSearch con InfoMessage:new / Notification:new. Cuando el que los crea es ese archivo (y solo
-- ese: se mira desde qué archivo se llama), en su lugar sale el cartel del plugin con el mismo texto; los demás
-- carteles de KOReader no se tocan. El de "tap to cancel" se cierra con un toque, que es lo que corta la búsqueda.
-- Los textos son los mismos de KOReader (ya traducidos), así que no hay nada nuevo que traducir.
local notices_installed = false
local function installNotices()
    if notices_installed then return end
    notices_installed = true
    local ok, Dialogs = pcall(require, "ps_dialogs")
    if not (ok and type(Dialogs) == "table" and Dialogs.Cancelable and Dialogs.InfoMessage) then return end
    local searching = KOGettext("Searching… (tap to cancel)")

    local function make(o)
        if o.text == searching then
            return Dialogs.Cancelable:new{ text = o.text, dismiss_callback = o.dismiss_callback }
        end
        return Dialogs.InfoMessage:new{ text = o.text, timeout = o.timeout, dismiss_callback = o.dismiss_callback }
    end

    local function wrap(Class)
        local orig = Class.new
        Class.new = function(self, o, ...)
            if enabled() and type(o) == "table" and o.text then
                local info = debug.getinfo(2, "S")
                local src = info and (info.short_src or info.source) or ""
                if src:find("readersearch", 1, true) then
                    local made_ok, widget = pcall(make, o)
                    if made_ok and widget then return widget end
                end
            end
            return orig(self, o, ...)
        end
    end

    pcall(function() wrap(require("ui/widget/infomessage")) end)
    pcall(function() wrap(require("ui/widget/notification")) end)
end

-- ════════════════════════════════════════════════════════════════════════════
-- Enganche
-- ════════════════════════════════════════════════════════════════════════════
function M.install(search)
    if type(search) ~= "table" or search._ps_search_installed then return end
    search._ps_search_installed = true
    installNotices()
    local orig_input = search.onShowFulltextSearchInput
    local orig_results = search.onShowFindAllResults

    -- Otras versiones de KOReader tienen un ReaderSearch distinto: cada parte se cambia solo si existen las
    -- funciones de KOReader de las que depende; si no, esa parte queda como la de KOReader.
    local fn = function(name) return type(search[name]) == "function" end
    local can_input = fn("searchCallback") and fn("onShowFulltextSearchInput")
    local can_results = can_input and fn("onShowFindAllResults") and fn("gotoResultsItem")
        and fn("showErrorNotification") and fn("onGoToStartPage")

    if can_input then
        search.onShowFulltextSearchInput = function(self, text)
            if not enabled() then return orig_input(self, text) end
            local ok, err = pcall(M.showInput, self, text)
            if ok then return true end
            logger.warn("PageScrubber: falló la caja de búsqueda propia, se usa la de KOReader:", err)
            return orig_input(self, text)
        end
    else
        logger.warn("PageScrubber: este KOReader no tiene lo que necesita la caja de búsqueda propia")
    end

    if can_results then
        search.onShowFindAllResults = function(self, not_cached)
            if not enabled() then return orig_results(self, not_cached) end
            local ok, handled = pcall(M.showResults, self, not_cached)
            if ok and handled then return true end
            if not ok then
                logger.warn("PageScrubber: falló la lista de resultados propia, se usa la de KOReader:", handled)
            end
            return orig_results(self, not_cached)
        end
    else
        logger.warn("PageScrubber: este KOReader no tiene lo que necesita la lista de resultados propia")
    end
end

return M
