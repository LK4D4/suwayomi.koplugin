package.path = "?.lua;" .. package.path

-- Pure query-builder coverage: these specs pin the JSON/GraphQL contracts
-- without installing HTTP or parser stubs.
describe("suwayomi/api/queries", function()
    local json = require("dkjson")
    local queries

    before_each(function()
        package.loaded["suwayomi/api/queries"] = nil
        queries = require("suwayomi/api/queries")
    end)

    local function decode_request(request_body)
        local payload = json.decode(request_body)
        assert.is_table(payload)
        return payload
    end

    it("builds the sources queries", function()
        local query = queries._buildSourcesQuery()
        assert.truthy(query:match("query getSources"))
        assert.truthy(query:match("sources { nodes { id name displayName lang iconUrl isNsfw supportsLatest } }"))

        local legacy_query = queries._buildLegacySourcesQuery()
        assert.truthy(legacy_query:match("query getSources"))
        assert.truthy(legacy_query:match("sources { nodes { id name displayName lang } }"))
        assert.is_nil(legacy_query:match("isNsfw"))
        assert.is_nil(legacy_query:match("supportsLatest"))
    end)

    it("builds a source filter schema query", function()
        local payload = decode_request(queries._buildSourceFiltersQuery("2499283573021220255"))

        assert.truthy(payload.query:match("GET_SOURCE_FILTERS"))
        assert.is_nil(payload.query:match("Long!"))
        assert.is_nil(payload.query:match("%$id:%s*ID!"))
        assert.is_nil(payload.query:match("%$id:%s*String!"))
        assert.truthy(payload.query:match('source%(id:%s*"2499283573021220255"%)'))
        assert.truthy(payload.query:match("%.%.%. on HeaderFilter"))
        assert.truthy(payload.query:match("%.%.%. on SeparatorFilter"))
        assert.truthy(payload.query:match("%.%.%. on CheckBoxFilter"))
        assert.truthy(payload.query:match("%.%.%. on TriStateFilter"))
        assert.truthy(payload.query:match("%.%.%. on SortFilter"))
        assert.truthy(payload.query:match("selectDefault:%s*default"))
        assert.truthy(payload.query:match("textDefault:%s*default"))
        assert.truthy(payload.query:match("checkBoxDefault:%s*default"))
        assert.truthy(payload.query:match("triStateDefault:%s*default"))
        assert.truthy(payload.query:match("sortDefault:%s*default%s*{%s*index%s+ascending%s*}"))
        assert.is_nil(payload.query:match("%.%.%. on SortFilter%s*{%s*name%s+values%s+default"))
        local _, sort_default_count = payload.query:gsub("sortDefault:%s*default", "")
        assert.is_true(sort_default_count >= 3)
        assert.truthy(payload.query:match("%.%.%. on GroupFilter"))
        assert.truthy(payload.query:match("filters"))
        assert.is_nil(payload.variables)

        local string_id_payload = decode_request(queries._buildSourceFiltersQuery('local "source"'))
        assert.truthy(string_id_payload.query:match('source%(id:%s*"local \\"source\\""%)'))
    end)

    it("builds source metadata queries and saved searches mutations", function()
        local metadata_payload = decode_request(queries._buildSourceMetadataQuery("2499283573021220255"))

        assert.truthy(metadata_payload.query:match("GET_SOURCE_METADATA"))
        assert.truthy(metadata_payload.query:match('source%(id:%s*"2499283573021220255"%)'))
        assert.truthy(metadata_payload.query:match("meta%s*{%s*key%s+value%s*}"))
        assert.is_nil(metadata_payload.variables)

        local mutation_payload = decode_request(queries._buildSetSourceSavedSearchesMutation("2499283573021220255", '{"One":{}}'))

        assert.truthy(mutation_payload.query:match("SET_SOURCE_METAS"))
        assert.truthy(mutation_payload.query:match("setSourceMetas"))
        assert.truthy(mutation_payload.query:match("metas%s*{%s*key%s+value%s+sourceId%s*}"))
        assert.are.same({
            input = {
                items = {
                    {
                        sourceIds = { "2499283573021220255" },
                        metas = {
                            { key = "webUI_savedSearches", value = '{"One":{}}' },
                        },
                    },
                },
            },
        }, mutation_payload.variables)
    end)

    it("builds manga browse queries with normalized input", function()
        local payload = decode_request(queries._buildMangaQuery({
            source_id = "2499283573021220255",
            page = "2",
            type = "SEARCH",
            query = "lantern",
            filters = { genre = "ink" },
        }))

        assert.truthy(payload.query:match("fetchSourceManga"))
        assert.truthy(payload.query:match("chapters%s*{%s*totalCount%s*}"))
        assert.truthy(payload.query:match("author"))
        assert.truthy(payload.query:match("artist"))
        assert.truthy(payload.query:match("description"))
        assert.truthy(payload.query:match("genre"))
        assert.truthy(payload.query:match("status"))
        assert.truthy(payload.query:match("thumbnailUrl"))
        assert.are.equal("2499283573021220255", payload.variables.input.source)
        assert.are.equal(2, payload.variables.input.page)
        assert.are.equal("SEARCH", payload.variables.input.type)
        assert.are.equal("lantern", payload.variables.input.query)
        assert.are.equal("ink", payload.variables.input.filters.genre)

        local popular = decode_request(queries._buildMangaQuery({
            source_id = "2499283573021220255",
            page = "1",
            type = "POPULAR",
            filters = { genre = "ink" },
        }))
        assert.is_nil(popular.variables.input.filters)

        local legacy = decode_request(queries._buildLegacyMangaQuery({
            source_id = "2499283573021220255",
            page = "2",
            type = "SEARCH",
            query = "lantern",
        }))
        assert.truthy(legacy.query:match("fetchSourceManga"))
        assert.truthy(legacy.query:match("thumbnailUrl"))
        assert.is_nil(legacy.query:match("author"))
        assert.is_nil(legacy.query:match("artist"))
        assert.is_nil(legacy.query:match("description"))
        assert.is_nil(legacy.query:match("genre"))
        assert.is_nil(legacy.query:match("status"))
    end)

    it("builds library and category queries", function()
        local library = decode_request(queries._buildLibraryMangaQuery({ first = "50", offset = "10", order = { { by = "TITLE" } } }))
        assert.truthy(library.query:match("GET_LIBRARY_MANGAS"))
        assert.truthy(library.query:match("author"))
        assert.truthy(library.query:match("artist"))
        assert.truthy(library.query:match("description"))
        assert.truthy(library.query:match("genre"))
        assert.truthy(library.query:match("status"))
        assert.truthy(library.query:match("thumbnailUrl"))
        assert.truthy(library.query:match("firstUnreadChapter"))
        assert.truthy(library.query:match("latestFetchedChapter { fetchedAt }"))
        assert.are.equal(true, library.variables.filter.inLibrary.equalTo)
        assert.are.equal(50, library.variables.first)
        assert.are.equal(10, library.variables.offset)
        assert.are.equal("TITLE", library.variables.order[1].by)

        local legacy_library = decode_request(queries._buildLegacyLibraryMangaQuery({ first = "50", offset = "10" }))
        assert.truthy(legacy_library.query:match("GET_LIBRARY_MANGAS"))
        assert.truthy(legacy_library.query:match("thumbnailUrl"))
        assert.is_nil(legacy_library.query:match("author"))
        assert.is_nil(legacy_library.query:match("artist"))
        assert.is_nil(legacy_library.query:match("description"))
        assert.is_nil(legacy_library.query:match("genre"))
        assert.is_nil(legacy_library.query:match("status"))

        local categories = queries._buildCategoryQuery()
        assert.truthy(categories:match("GET_LIBRARY_CATEGORIES"))
        assert.truthy(categories:match("mangas { totalCount }"))
    end)

    it("builds single manga metadata queries", function()
        local manga = decode_request(queries._buildMangaByIdQuery("17"))

        assert.truthy(manga.query:match("GET_MANGA_BY_ID"))
        assert.truthy(manga.query:match("inLibrary"))
        assert.truthy(manga.query:match("source%s*{"))
        assert.are.equal(17, manga.variables.filter.id.equalTo)
        assert.are.equal(1, manga.variables.first)

        local legacy = decode_request(queries._buildLegacyMangaByIdQuery("17"))
        assert.truthy(legacy.query:match("GET_MANGA_BY_ID"))
        assert.truthy(legacy.query:match("thumbnailUrl"))
        assert.is_nil(legacy.query:match("author"))
        assert.is_nil(legacy.query:match("artist"))
        assert.is_nil(legacy.query:match("description"))
        assert.is_nil(legacy.query:match("genre"))
        assert.is_nil(legacy.query:match("status"))
    end)

    it("builds extension query and fetch/update mutations", function()
        local stored = decode_request(queries._buildExtensionsQuery())
        assert.truthy(stored.query:match("GET_EXTENSIONS"))
        assert.truthy(stored.query:match("extensions%s*{%s*nodes%s*{"))
        assert.truthy(stored.query:match("pkgName"))
        assert.truthy(stored.query:match("iconUrl"))
        assert.truthy(stored.query:match("apkName"))
        assert.truthy(stored.query:match("repo"))
        assert.is_nil(stored.query:match("fetchExtensions"))
        assert.is_nil(stored.variables)

        local legacy_stored = decode_request(queries._buildLegacyExtensionsQuery())
        assert.truthy(legacy_stored.query:match("GET_EXTENSIONS"))
        assert.truthy(legacy_stored.query:match("extensions%s*{%s*nodes%s*{"))
        assert.truthy(legacy_stored.query:match("pkgName"))
        assert.is_nil(legacy_stored.query:match("iconUrl"))
        assert.is_nil(legacy_stored.query:match("apkName"))
        assert.is_nil(legacy_stored.query:match("repo"))
        assert.is_nil(legacy_stored.variables)

        local fetch = decode_request(queries._buildFetchExtensionsMutation())
        assert.truthy(fetch.query:match("fetchExtensions"))
        assert.truthy(fetch.query:match("pkgName"))
        assert.is_nil(fetch.variables)

        local legacy_fetch = decode_request(queries._buildLegacyFetchExtensionsMutation())
        assert.truthy(legacy_fetch.query:match("fetchExtensions"))
        assert.truthy(legacy_fetch.query:match("pkgName"))
        assert.is_nil(legacy_fetch.query:match("iconUrl"))
        assert.is_nil(legacy_fetch.query:match("apkName"))
        assert.is_nil(legacy_fetch.query:match("repo"))

        local install = decode_request(queries._buildUpdateExtensionMutation("pkg.mangadex", "install"))
        assert.truthy(install.query:match("updateExtension"))
        assert.are.equal("pkg.mangadex", install.variables.input.id)
        assert.are.equal(true, install.variables.input.patch.install)
        assert.is_nil(install.variables.input.patch.update)
        assert.is_nil(install.variables.input.patch.uninstall)

        local update = decode_request(queries._buildUpdateExtensionMutation("pkg.mangadex", "update"))
        assert.are.equal(true, update.variables.input.patch.update)

        local legacy_update = decode_request(queries._buildLegacyUpdateExtensionMutation("pkg.mangadex", "update"))
        assert.truthy(legacy_update.query:match("updateExtension"))
        assert.are.equal("pkg.mangadex", legacy_update.variables.input.id)
        assert.are.equal(true, legacy_update.variables.input.patch.update)
        assert.is_nil(legacy_update.query:match("iconUrl"))
        assert.is_nil(legacy_update.query:match("apkName"))
        assert.is_nil(legacy_update.query:match("repo"))

        local uninstall = decode_request(queries._buildUpdateExtensionMutation("pkg.mangadex", "uninstall"))
        assert.are.equal(true, uninstall.variables.input.patch.uninstall)
    end)

    it("builds manga update and refresh mutations", function()
        local update = decode_request(queries._buildUpdateMangaLibraryMutation("17", true))
        assert.truthy(update.query:match("UPDATE_MANGA_LIBRARY"))
        assert.are.equal(17, update.variables.input.id)
        assert.are.equal(true, update.variables.input.patch.inLibrary)

        local refresh = decode_request(queries._buildRefreshMangaMutation("17"))
        assert.truthy(refresh.query:match("REFRESH_MANGA"))
        assert.truthy(refresh.query:match("fetchManga"))
        assert.truthy(refresh.query:match("fetchChapters"))
        assert.truthy(refresh.query:match("author"))
        assert.truthy(refresh.query:match("artist"))
        assert.truthy(refresh.query:match("description"))
        assert.truthy(refresh.query:match("genre"))
        assert.truthy(refresh.query:match("status"))
        assert.truthy(refresh.query:match("thumbnailUrl"))
        assert.are.equal(17, refresh.variables.manga.id)
        assert.are.equal(17, refresh.variables.chapters.mangaId)

        local legacy_refresh = decode_request(queries._buildLegacyRefreshMangaMutation("17"))
        assert.truthy(legacy_refresh.query:match("REFRESH_MANGA"))
        assert.truthy(legacy_refresh.query:match("thumbnailUrl"))
        assert.is_nil(legacy_refresh.query:match("author"))
        assert.is_nil(legacy_refresh.query:match("artist"))
        assert.is_nil(legacy_refresh.query:match("description"))
        assert.is_nil(legacy_refresh.query:match("genre"))
        assert.is_nil(legacy_refresh.query:match("status"))
        assert.is_nil(legacy_refresh.query:match("inLibrary"))
    end)

    it("builds chapter queries and read-state mutations", function()
        local fetched = decode_request(queries._buildChapterQuery("17"))
        assert.truthy(fetched.query:match("GET_MANGA_CHAPTERS_FETCH"))
        assert.are.equal(17, fetched.variables.input.mangaId)

        local pages = decode_request(queries._buildChapterPagesQuery("398"))
        assert.truthy(pages.query:match("fetchChapterPages"))
        assert.are.equal(398, pages.variables.input.chapterId)

        local stored = decode_request(queries._buildStoredChapterQuery("17"))
        assert.truthy(stored.query:match("GET_CHAPTERS_MANGA"))
        assert.are.equal(17, stored.variables.filter.mangaId.equalTo)
        assert.are.equal(200, stored.variables.first)

        local read = decode_request(queries._buildUpdateChapterReadMutation("398", true))
        assert.truthy(read.query:match("UPDATE_CHAPTER_READ"))
        assert.are.equal(398, read.variables.input.id)
        assert.are.equal(true, read.variables.input.patch.isRead)

        local bulk = decode_request(queries._buildUpdateChaptersReadMutation({ "398", "399" }, false))
        assert.truthy(bulk.query:match("UPDATE_CHAPTERS_READ"))
        assert.are.same({ 398, 399 }, bulk.variables.input.ids)
        assert.are.equal(false, bulk.variables.input.patch.isRead)

        assert.are.equal(queries._buildUpdateChapterReadMutation("398", true), queries._buildMarkChapterReadMutation("398"))
        assert.are.equal(queries._buildUpdateChapterReadMutation("398", false), queries._buildMarkChapterUnreadMutation("398"))
    end)
end)
