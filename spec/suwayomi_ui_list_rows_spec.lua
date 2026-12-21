package.path = "?.lua;" .. package.path

local Marker = require("spec/support/i18n_marker")

describe("suwayomi/ui/list_rows", function()
    before_each(function()
        package.preload["ffi/util"] = nil
        package.loaded["ffi/util"] = nil
        package.loaded["gettext"] = nil
        package.loaded["suwayomi/ui/list_rows"] = nil
        package.loaded["suwayomi/i18n"] = nil
        package.loaded["suwayomi/source_languages"] = nil
        package.preload["gettext"] = function()
            return function(text) return text end
        end
    end)

    after_each(function()
        Marker.uninstall()
        package.preload["ffi/util"] = nil
        package.loaded["ffi/util"] = nil
        package.preload["gettext"] = nil
        package.loaded["gettext"] = nil
        package.loaded["suwayomi/ui/list_rows"] = nil
        package.loaded["suwayomi/i18n"] = nil
        package.loaded["suwayomi/source_languages"] = nil
        package.preload.datetime = nil
        package.loaded.datetime = nil
    end)

    it("uses manga title, id, then an empty title fallback", function()
        local rows = require("suwayomi/ui/list_rows")

        assert.are.equal("Frieren", rows.getMangaTitle({ title = "Frieren", id = "m1" }))
        assert.are.equal("m2", rows.getMangaTitle({ id = "m2" }))
        assert.are.equal("", rows.getMangaTitle(nil))
    end)

    it("qualifies Library metadata without changing Browse rows or external source labels", function()
        package.preload.datetime = function()
            return { secondsToDate = function(seconds, locale)
                assert.are.equal(1700000000, seconds)
                assert.is_false(locale)
                return "2023-11-14"
            end }
        end
        local rows = require("suwayomi/ui/list_rows")
        local manga = { id = 7, title = "長いタイトル", source = { name = "Source α" },
            unread_count = 0, latest_fetched_at = 1700000000 }
        local row = rows.buildMangaRow(manga, { library = true, library_pending = { [manga] = true } })
        assert.are.equal("長いタイトル", row.text)
        assert.matches("Source α", row.subtitle, 1, true)
        assert.matches("Latest found 2023-11-14", row.mandatory, 1, true)
        assert.matches("Server unread: 0", row.mandatory, 1, true)
        assert.matches("Sync pending", row.mandatory, 1, true)
        assert.is_nil(rows.buildMangaRow(manga, {}).mandatory)
        local unknown = rows.buildMangaRow({ title = "Old cache" }, { library = true })
        assert.are.equal("Arrival date unknown", unknown.mandatory)
        assert.is_nil(unknown.mandatory:find("Server unread: 0", 1, true))
    end)

    it("shows manga in-library state only when requested and true", function()
        local rows = require("suwayomi/ui/list_rows")

        assert.are.equal("In Library", rows.getMangaMandatory({ in_library = true }, {
            show_in_library = true,
        }))
        assert.is_nil(rows.getMangaMandatory({ in_library = false }, {
            show_in_library = true,
        }))
        assert.is_nil(rows.getMangaMandatory({ in_library = true }, {
            show_in_library = false,
        }))
    end)

    it("shows manga chapter count in the status column", function()
        local rows = require("suwayomi/ui/list_rows")

        assert.are.equal("12 chapters", rows.getMangaMandatory({ chapter_count = 12 }))
        assert.are.equal("1 chapter", rows.getMangaMandatory({ chapter_count = 1 }))
        assert.is_nil(rows.getMangaMandatory({ chapter_count = 0 }))
        assert.are.equal("Checking chapters", rows.getMangaMandatory({ chapter_count_loading = true }))
        assert.are.equal("0 chapters", rows.getMangaMandatory({
            chapter_count = 0,
            chapter_count_verified = true,
        }))
        assert.are.equal("In Library · 12 chapters", rows.getMangaMandatory({
            in_library = true,
            chapter_count = 12,
        }, {
            show_in_library = true,
        }))
    end)

    it("routes built-in row labels through i18n without translating server data", function()
        package.preload["gettext"] = function()
            return function(text)
                return "tx:" .. text
            end
        end
        package.loaded["gettext"] = nil
        package.loaded["suwayomi/ui/list_rows"] = nil
        package.loaded["suwayomi/i18n"] = nil

        local rows = require("suwayomi/ui/list_rows")

        assert.are.equal("tx:In Librarytx: · tx:12 chapters", rows.getMangaMandatory({
            in_library = true,
            chapter_count = 12,
        }, {
            show_in_library = true,
        }))
        assert.are.equal("MangaDex", rows.getSourceTitle({ name = "MangaDex" }))
        assert.are.equal("tx:Not installed\n18+tx: · v1.4.0", rows.getExtensionMandatory({
            is_installed = false,
            is_nsfw = true,
            version_name = "1.4.0",
        }))
        assert.are.equal("tx:1 result", rows.getGlobalSearchSummaryMandatory({
            status = "ok",
            result_count = 1,
        }))
    end)

    it("can override paged global search result formatting within one test", function()
        package.preload["ffi/util"] = function()
            return {
                template = function(_, value)
                    return "seed:" .. tostring(value)
                end,
            }
        end
        package.loaded["suwayomi/ui/list_rows"] = nil
        package.loaded["suwayomi/i18n"] = nil

        local rows = require("suwayomi/ui/list_rows")

        assert.are.equal("seed:1+", rows.getGlobalSearchSummaryMandatory({
            status = "ok",
            result_count = 1,
            has_next_page = true,
        }))
    end)

    it("shows paged global search counts as visible plural results text", function()
        local rows = require("suwayomi/ui/list_rows")

        assert.are.equal("1+ results", rows.getGlobalSearchSummaryMandatory({
            status = "ok",
            result_count = 1,
            has_next_page = true,
        }))
    end)

    it("shows chapter-count timeout guidance when browse count loading fails", function()
        local rows = require("suwayomi/ui/list_rows")

        assert.are.equal(
            "Chapter count timed out; open manga to load chapters",
            rows.getMangaMandatory({
                chapter_count_error = "Chapter count timed out; open manga to load chapters",
            })
        )
    end)

    it("uses source names as manga secondary row text", function()
        local rows = require("suwayomi/ui/list_rows")

        assert.are.equal("MangaDex", rows.getMangaSubtitle({
            source = { displayName = "MangaDex", name = "mangadex" },
        }))
        assert.are.equal("Local Source", rows.getMangaSubtitle({
            source = { name = "Local Source" },
        }))
        assert.is_nil(rows.getMangaSubtitle({}))
    end)

    it("builds manga rows without mutating manga tables", function()
        local rows = require("suwayomi/ui/list_rows")
        local manga = {
            id = "m1",
            title = "Frieren",
            in_library = true,
            thumbnail_url = "/covers/frieren.jpg",
            source = { displayName = "MangaDex" },
        }
        local selected

        local row = rows.buildMangaRow(manga, {
            show_in_library = true,
            on_select = function(value)
                selected = value
            end,
        })

        assert.are.equal("Frieren", row.text)
        assert.are.equal("MangaDex", row.subtitle)
        assert.are.equal("In Library", row.mandatory)
        assert.are.equal("/covers/frieren.jpg", row.thumbnail_url)
        assert.is_true(row.thumbnail_placeholder)
        assert.are.equal("manga_cover", row.thumbnail_variant)
        assert.are.equal(64, row.thumbnail_width)
        assert.are.equal(96, row.thumbnail_height)
        assert.are.same(manga, row.manga)
        assert.is_nil(manga.menu_text)

        row.callback()
        assert.are.same(manga, selected)
    end)

    it("builds manga menu tables in source order", function()
        local rows = require("suwayomi/ui/list_rows")
        local selected = {}
        local manga = {
            { id = "m1", title = "Added", in_library = true },
            { id = "m2", title = "New", in_library = false },
        }

        local menu_table = rows.buildMangaMenuTable(manga, {
            show_in_library = true,
            on_select = function(value)
                table.insert(selected, value.id)
            end,
        })

        assert.are.equal("Added", menu_table[1].text)
        assert.are.equal("In Library", menu_table[1].mandatory)
        assert.are.equal("New", menu_table[2].text)
        assert.is_nil(menu_table[2].mandatory)

        menu_table[1].callback()
        menu_table[2].callback()
        assert.are.same({ "m1", "m2" }, selected)
    end)

    it("builds source rows with icon, language subtitle, and adult marker", function()
        local rows = require("suwayomi/ui/list_rows")
        local source = {
            id = "s1",
            name = "MangaDex",
            lang = "en",
            icon_url = "/icons/mangadex.png",
            is_nsfw = true,
        }
        local selected

        local row = rows.buildSourceRow(source, {
            show_language = true,
            on_select = function(value)
                selected = value
            end,
        })

        assert.are.equal("MangaDex", row.text)
        assert.are.equal("English", row.subtitle)
        assert.are.equal("18+", row.mandatory)
        assert.are.equal("/icons/mangadex.png", row.thumbnail_url)
        assert.is_true(row.thumbnail_placeholder)
        assert.is_nil(row.thumbnail_variant)
        assert.is_nil(row.thumbnail_width)
        assert.is_nil(row.thumbnail_height)
        assert.are.same(source, row.source)

        row.callback()
        assert.are.same(source, selected)
    end)

    it("uses language names for source row subtitles", function()
        local rows = require("suwayomi/ui/list_rows")

        assert.are.equal("Español", rows.getSourceSubtitle({
            lang = "es",
        }, {
            show_language = true,
        }))
        assert.are.equal("日本語", rows.getSourceSubtitle({
            lang = "ja",
        }, {
            show_language = true,
        }))
        assert.are.equal("All", rows.getSourceSubtitle({
            lang = "all",
        }, {
            show_language = true,
        }))
    end)

    it("hides local source language and absent adult markers", function()
        local rows = require("suwayomi/ui/list_rows")

        local row = rows.buildSourceRow({
            id = "local",
            name = "Local Source",
            lang = "localsourcelang",
            is_nsfw = false,
        }, {
            show_language = true,
        })

        assert.are.equal("Local Source", row.text)
        assert.is_nil(row.subtitle)
        assert.is_nil(row.mandatory)
        assert.is_true(row.thumbnail_placeholder)
    end)

    it("builds global search summary rows with source columns and result status", function()
        local rows = require("suwayomi/ui/list_rows")
        local selected = {}
        local summaries = {
            {
                source = { id = "s1", name = "MangaDex", icon_url = "/icons/md.png" },
                status = "ok",
                result_count = 1,
            },
            {
                source = { id = "s2", name = "Slow Source" },
                status = "error",
                error = "Timed out",
            },
            {
                source = { id = "s3", name = "More Source" },
                status = "pageable_empty",
                result_count = 2,
                has_next_page = true,
            },
        }

        local menu_table = rows.buildGlobalSearchSummaryMenuTable(summaries, {
            on_select = function(summary)
                table.insert(selected, summary.source.id)
            end,
        })

        assert.are.equal("MangaDex", menu_table[1].text)
        assert.are.equal("1 result", menu_table[1].mandatory)
        assert.are.equal("/icons/md.png", menu_table[1].thumbnail_url)
        assert.is_true(menu_table[1].thumbnail_placeholder)
        assert.are.equal("Slow Source", menu_table[2].text)
        assert.are.equal("Error", menu_table[2].mandatory)
        assert.are.equal("Timed out", menu_table[2].subtitle)
        assert.is_false(menu_table[2].select_enabled)
        assert.are.equal("More Source", menu_table[3].text)
        assert.are.equal("2+ results", menu_table[3].mandatory)

        menu_table[1].callback()
        menu_table[2].callback()
        menu_table[3].callback()
        assert.are.same({ "s1", "s3" }, selected)
    end)

    it("disables selection on non-openable global search summary rows", function()
        local rows = require("suwayomi/ui/list_rows")
        local summaries = {
            {
                source = { id = "s1", name = "Empty Source" },
                status = "empty",
            },
            {
                source = { id = "s2", name = "Searching Source" },
                status = "searching",
            },
            {
                source = { id = "s3", name = "Error Source" },
                status = "error",
                error = "Timed out",
            },
        }

        local menu_table = rows.buildGlobalSearchSummaryMenuTable(summaries, {
            on_select = function()
                error("non-openable summary rows must not navigate")
            end,
        })

        for _, row in ipairs(menu_table) do
            assert.is_false(row.select_enabled)
            row.callback()
        end
    end)

    it("wires retry callbacks for failed global search summary rows", function()
        local rows = require("suwayomi/ui/list_rows")
        local retried = {}
        local summaries = {
            {
                source = { id = "s1", name = "Error Source" },
                status = "error",
                error = "HTTP 403",
            },
            {
                source = { id = "s2", name = "Slow Source" },
                status = "timed_out",
            },
        }

        local menu_table = rows.buildGlobalSearchSummaryMenuTable(summaries, {
            on_retry = function(summary)
                table.insert(retried, summary.source.id)
            end,
        })

        assert.is_true(menu_table[1].select_enabled)
        assert.are.equal("Retry", menu_table[1].mandatory)
        assert.are.equal("HTTP 403", menu_table[1].subtitle)
        assert.is_true(menu_table[2].select_enabled)
        assert.are.equal("Retry", menu_table[2].mandatory)

        menu_table[1].callback()
        menu_table[2].callback()

        assert.are.same({ "s1", "s2" }, retried)
    end)

    it("groups extension rows with installed entries above available entries", function()
        local rows = require("suwayomi/ui/list_rows")
        local selected = {}
        local extensions = {
            {
                pkg_name = "pkg.available",
                name = "Available Source",
                is_installed = false,
            },
            {
                pkg_name = "pkg.installed",
                name = "Installed Source",
                is_installed = true,
            },
            {
                pkg_name = "pkg.update",
                name = "Update Source",
                is_installed = true,
                has_update = true,
            },
        }

        local menu_table = rows.buildExtensionMenuTable(extensions, {
            on_select = function(extension)
                table.insert(selected, extension.pkg_name)
            end,
        })

        assert.are.equal("Updates (1)", menu_table[1].text)
        assert.is_true(menu_table[1].is_section_header)
        assert.is_false(menu_table[1].select_enabled)
        assert.is_nil(menu_table[1].thumbnail_placeholder)

        assert.are.equal("Update Source", menu_table[2].text)
        assert.are.same(extensions[3], menu_table[2].extension)
        assert.is_true(menu_table[2].keep_menu_open)
        assert.are.equal("Installed (1)", menu_table[3].text)
        assert.is_true(menu_table[3].is_section_header)
        assert.are.equal("Installed Source", menu_table[4].text)
        assert.are.same(extensions[2], menu_table[4].extension)
        assert.is_true(menu_table[4].keep_menu_open)
        assert.are.equal("Available (1)", menu_table[5].text)
        assert.is_true(menu_table[5].is_section_header)
        assert.are.equal("Available Source", menu_table[6].text)
        assert.are.same(extensions[1], menu_table[6].extension)
        assert.is_true(menu_table[6].keep_menu_open)

        menu_table[2].callback()
        menu_table[4].callback()
        menu_table[6].callback()
        assert.are.same({ "pkg.update", "pkg.installed", "pkg.available" }, selected)
    end)

    it("keeps empty installed and available extension sections when requested", function()
        local rows = require("suwayomi/ui/list_rows")
        local menu_table = rows.buildExtensionMenuTable({
            {
                pkg_name = "pkg.installed",
                name = "Installed Source",
                is_installed = true,
            },
        }, {
            show_empty_sections = true,
        })

        assert.are.equal("Installed (1)", menu_table[1].text)
        assert.are.equal("Installed Source", menu_table[2].text)
        assert.are.equal("Available (0)", menu_table[3].text)
    end)

    it("groups obsolete extensions in their own section only when non-empty and sorts each section deterministically", function()
        local rows = require("suwayomi/ui/list_rows")
        local menu_table = rows.buildExtensionMenuTable({
            { pkg_name = "pkg.z", name = "zeta", is_installed = false },
            { pkg_name = "pkg.b", name = "Alpha", is_installed = false },
            { pkg_name = "pkg.a", name = "alpha", is_installed = false },
            { pkg_name = "pkg.inst2", name = "Beta", is_installed = true },
            { pkg_name = "pkg.inst1", name = "alpha", is_installed = true },
            { pkg_name = "pkg.obs2", name = "Old Z", is_installed = true, is_obsolete = true },
            { pkg_name = "pkg.obs1", name = "old A", is_installed = true, is_obsolete = true },
            { pkg_name = "pkg.upd2", name = "Upd B", is_installed = true, has_update = true, is_obsolete = true },
            { pkg_name = "pkg.upd1", name = "upd A", is_installed = true, has_update = true },
        })

        local texts = {}
        for _, row in ipairs(menu_table) do
            table.insert(texts, row.text)
        end

        assert.are.same({
            "Updates (2)",
            "upd A",
            "Upd B",
            "Obsolete (2)",
            "old A",
            "Old Z",
            "Installed (2)",
            "alpha",
            "Beta",
            "Available (3)",
            "alpha",
            "Alpha",
            "zeta",
        }, texts)
        -- Tie-broken by pkg_name when case-folded titles match.
        assert.are.equal("pkg.a", menu_table[11].extension.pkg_name)
        assert.are.equal("pkg.b", menu_table[12].extension.pkg_name)
    end)

    it("renders installed sections cleanly when available is empty and shows empty_text only when nothing matches", function()
        local rows = require("suwayomi/ui/list_rows")

        local installed_only = rows.buildExtensionMenuTable({
            { pkg_name = "pkg.installed", name = "Installed Source", is_installed = true },
        }, {
            empty_text = "No extensions match the current filters",
        })
        assert.are.equal(2, #installed_only)
        assert.are.equal("Installed (1)", installed_only[1].text)
        assert.are.equal("Installed Source", installed_only[2].text)

        local none_matching = rows.buildExtensionMenuTable({}, {
            empty_text = "No extensions match the current filters",
            show_empty_sections = true,
        })
        assert.are.equal(1, #none_matching)
        assert.are.equal("No extensions match the current filters", none_matching[1].text)
        assert.is_false(none_matching[1].select_enabled)
    end)

    it("inserts an inline Update all row only when 2+ updates exist and on_update_all is provided", function()
        local rows = require("suwayomi/ui/list_rows")
        local called = 0
        local on_update_all = function()
            called = called + 1
        end

        local zero_updates = rows.buildExtensionMenuTable({
            { pkg_name = "pkg.a", name = "A", is_installed = true },
        }, { on_update_all = on_update_all })
        assert.are.equal("Installed (1)", zero_updates[1].text)
        assert.is_nil(zero_updates[1].is_update_all_row)

        local one_update = rows.buildExtensionMenuTable({
            { pkg_name = "pkg.a", name = "A", is_installed = true, has_update = true },
        }, { on_update_all = on_update_all })
        assert.are.equal("Updates (1)", one_update[1].text)
        assert.are.equal("A", one_update[2].text)
        assert.is_nil(one_update[2].is_update_all_row)

        local no_callback = rows.buildExtensionMenuTable({
            { pkg_name = "pkg.a", name = "A", is_installed = true, has_update = true },
            { pkg_name = "pkg.b", name = "B", is_installed = true, has_update = true },
        }, {})
        assert.are.equal("Updates (2)", no_callback[1].text)
        assert.are.equal("A", no_callback[2].text)

        local two_updates = rows.buildExtensionMenuTable({
            { pkg_name = "pkg.a", name = "A", is_installed = true, has_update = true },
            { pkg_name = "pkg.b", name = "B", is_installed = true, has_update = true },
        }, { on_update_all = on_update_all })
        assert.are.equal("Updates (2)", two_updates[1].text)
        assert.are.equal("Update all (2)", two_updates[2].text)
        assert.is_true(two_updates[2].title_bold)
        assert.is_true(two_updates[2].keep_menu_open)
        assert.is_true(two_updates[2].is_action_row)
        assert.is_true(two_updates[2].is_update_all_row)
        assert.are.equal("A", two_updates[3].text)
        assert.are.equal("B", two_updates[4].text)

        two_updates[2].callback()
        assert.are.equal(1, called)

        local filtered_update = rows.buildExtensionMenuTable({
            { pkg_name = "pkg.a", name = "A", is_installed = true, has_update = true },
        }, {
            on_update_all = on_update_all,
            update_all_count = 3,
        })
        assert.are.equal("Updates (1)", filtered_update[1].text)
        assert.are.equal("Update all (3)", filtered_update[2].text)
        assert.is_true(filtered_update[2].is_action_row)
        assert.is_true(filtered_update[2].is_update_all_row)
        assert.are.equal("A", filtered_update[3].text)
    end)

    it("keeps extension status on the first right-column line and markers on the second", function()
        local rows = require("suwayomi/ui/list_rows")

        assert.are.equal("Not installed\n18+ · v1.4.0", rows.getExtensionMandatory({
            is_installed = false,
            is_nsfw = true,
            version_name = "1.4.0",
        }))
        assert.are.equal("Update available\nv1.2.0", rows.getExtensionMandatory({
            is_installed = true,
            has_update = true,
            version_name = "1.2.0",
        }))
        assert.are.equal("Installed", rows.getExtensionMandatory({
            is_installed = true,
        }))
    end)

    it("builds library category rows with manga counts in the status column", function()
        local rows = require("suwayomi/ui/list_rows")
        local selected
        local row = rows.buildLibraryCategoryRow({
            id = 7,
            name = "Favorites",
            manga_count = 2,
        }, {
            on_select = function(category)
                selected = category
            end,
        })

        assert.are.equal("Favorites", row.text)
        assert.are.equal("2 manga", row.mandatory)
        row.callback()
        assert.are.same({ id = 7, name = "Favorites", manga_count = 2 }, selected)
    end)

    it("routes library category and chapter row chrome through i18n without translating external data", function()
        Marker.install()
        package.loaded["suwayomi/ui/list_rows"] = nil
        package.loaded["suwayomi/i18n"] = nil

        local rows = require("suwayomi/ui/list_rows")

        assert.are.equal("Reading", rows.getLibraryCategoryTitle({ name = "Reading" }))
        assert.are.equal("tx:12 manga", rows.getLibraryCategoryMandatory({ manga_count = 12 }))

        local chapter_row = rows.buildChapterRow({
            id = "c1",
            name = "Chapter 1",
            scanlator = "Asura",
            menu_status = "tx:Read",
        }, {})

        assert.are.equal("Chapter 1", chapter_row.text)
        assert.truthy(tostring(chapter_row.subtitle or ""):find("Asura", 1, true))
        assert.are.equal("tx:Read", chapter_row.mandatory)
    end)

    it("builds chapter rows with shared text columns and no thumbnail slot", function()
        local rows = require("suwayomi/ui/list_rows")
        local chapter = {
            id = "c1",
            name = "Chapter 1",
            menu_text = "Chapter 1",
            menu_status = "Read · Downloaded",
            scanlator = "Official",
        }
        local selected

        local row = rows.buildChapterRow(chapter, {
            on_select = function(value)
                selected = value
            end,
        })

        assert.are.equal("Chapter 1", row.text)
        assert.are.equal("Official", row.subtitle)
        assert.are.equal("Read · Downloaded", row.mandatory)
        assert.is_nil(row.thumbnail_url)
        assert.is_nil(row.thumbnail_placeholder)
        assert.are.same(chapter, row.chapter)

        row.callback()
        assert.are.same(chapter, selected)
    end)

    it("builds chapter menu tables in source order", function()
        local rows = require("suwayomi/ui/list_rows")
        local selected = {}
        local chapters = {
            { id = "c1", name = "Chapter 1", scanlator = "Official" },
            { id = "c2", name = "Chapter 2" },
        }

        local menu_table = rows.buildChapterMenuTable(chapters, {
            on_select = function(value)
                table.insert(selected, value.id)
            end,
        })

        assert.are.equal("Chapter 1", menu_table[1].text)
        assert.are.equal("Official", menu_table[1].subtitle)
        assert.are.equal("Chapter 2", menu_table[2].text)
        assert.is_nil(menu_table[2].subtitle)

        menu_table[1].callback()
        menu_table[2].callback()
        assert.are.same({ "c1", "c2" }, selected)
    end)
end)
