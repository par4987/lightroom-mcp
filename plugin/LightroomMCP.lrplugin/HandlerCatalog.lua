-- HandlerCatalog.lua
-- Catalog-level inventory tools: folders, keyword tree and the Library view
-- filter. Ported from znznzna/lightroom-cli (MIT) CatalogModule.lua and
-- adapted to this plugin's gate/verification conventions.

local LrApplication = import 'LrApplication'
local LrTasks = import 'LrTasks'

local Paging = require 'Paging'
local PhotoLookup = require 'PhotoLookup'
local Log = require 'Log'

local CatalogHandler = {}

-- =====================================================================
-- list_folders — folder tree with photo counts
-- =====================================================================
--
-- LrCatalog:getFolders() returns the root folders shown in the Folders
-- panel; each LrFolder exposes getPath()/getName()/getPhotos(false|true)/
-- getChildren()/getParent(). Folders have no localIdentifier, so the path
-- doubles as the id (same convention as lightroom-cli). The tree is walked
-- inside a read gate — these are plain catalog reads like the collection
-- enumeration in HandlerCollections (unlike getAllPhotos/findPhotos, they
-- do not yield, see issues #124/#134 for the calls that must stay outside).

function CatalogHandler.listFolders(args)
    args = args or {}
    local includeSubfolders = args.include_subfolders == true

    local catalog = LrApplication.activeCatalog()

    local function describeFolder(folder, depth)
        local path = folder:getPath()
        local entry = {
            id = path,
            name = folder:getName(),
            path = path,
            type = folder:type(),
            depth = depth,
            photo_count = #(folder:getPhotos(false) or {}),
            total_photo_count = #(folder:getPhotos(true) or {}),
        }

        local parent = folder:getParent()
        if parent then
            entry.parent = parent:getPath()
        end

        if includeSubfolders then
            entry.subfolders = {}
            local children = folder:getChildren() or {}
            for _, child in ipairs(children) do
                table.insert(entry.subfolders, describeFolder(child, depth + 1))
            end
        end

        return entry
    end

    -- Every folder property read stays inside the gate, like the keyword
    -- reads in list_keywords: outside it, real Lightroom refuses them.
    local result = {}
    catalog:withReadAccessDo(function()
        for _, folder in ipairs(catalog:getFolders() or {}) do
            table.insert(result, describeFolder(folder, 0))
        end
    end)

    -- Paging applies to ROOT folders. With include_subfolders each entry still
    -- carries its whole subtree, so a page is a page of trees, not of folders.
    local page, meta = Paging.slice(result, args)

    Log.info(string.format("listFolders: %d/%d root folder(s), subfolders=%s",
        meta.count, meta.total, tostring(includeSubfolders)))

    return {
        success = true,
        folders = page,
        count = meta.count,
        total = meta.total,
        offset = meta.offset,
        limit = meta.limit,
        has_more = meta.has_more,
        include_subfolders = includeSubfolders,
        message = string.format("Found %d root folder(s) (showing %d)",
            meta.total, meta.count),
    }
end

-- =====================================================================
-- list_keywords — keyword tree entries with photo counts
-- =====================================================================
--
-- LrCatalog:getKeywords() returns the top-level keyword objects; each one
-- exposes getName()/getPhotos(). The SDK does not expose a child-keyword
-- walk, so this lists the flat top-level set (same coverage as
-- lightroom-cli's `catalog keywords`). Use set_keywords to attach them.

function CatalogHandler.listKeywords(args)
    args = args or {}

    local catalog = LrApplication.activeCatalog()

    local result = {}
    catalog:withReadAccessDo(function()
        -- EVERY keyword property read stays inside the gate, and LrTasks.pcall
        -- (not plain pcall) in case the SDK access yields: measured live on
        -- LrC 16.0.1, plain pcall around getName() came back empty for every
        -- top-level keyword.
        for _, keyword in ipairs(catalog:getKeywords() or {}) do
            local ok, name = LrTasks.pcall(function() return keyword:getName() end)
            local okCount, photos = LrTasks.pcall(function() return keyword:getPhotos() end)
            local entry = {
                id = keyword.localIdentifier,
                name = ok and name or nil,
                photo_count = (okCount and type(photos) == "table") and #photos or 0,
            }
            if not ok then entry.name_error = tostring(name) end
            table.insert(result, entry)
        end
    end)

    table.sort(result, function(a, b) return tostring(a.name) < tostring(b.name) end)

    local page, meta = Paging.slice(result, args)

    Log.info(string.format("listKeywords: %d/%d keyword(s)", meta.count, meta.total))

    return {
        success = true,
        keywords = page,
        count = meta.count,
        total = meta.total,
        offset = meta.offset,
        limit = meta.limit,
        has_more = meta.has_more,
        message = string.format("Found %d top-level keyword(s) (showing %d)",
            meta.total, meta.count),
    }
end

-- =====================================================================
-- get_folder_photos — the photos of one folder from list_folders
-- =====================================================================

function CatalogHandler.getFolderPhotos(args)
    args = args or {}
    if type(args.folder_path) ~= "string" or args.folder_path == "" then
        error("folder_path is required")
    end
    local limit = math.floor(tonumber(args.limit) or 100)
    if limit < 0 then limit = 0 end
    local offset = math.floor(tonumber(args.offset) or 0)
    if offset < 0 then offset = 0 end

    local catalog = LrApplication.activeCatalog()
    local photos = nil
    catalog:withReadAccessDo(function()
        local folder = catalog:getFolderByPath(args.folder_path)
        if not folder then error("Folder not found: " .. args.folder_path) end
        photos = folder:getPhotos(args.include_subfolders == true) or {}
    end)

    local total = #photos
    local last = math.min(offset + limit, total)
    local result = {}
    catalog:withReadAccessDo(function()
        for i = offset + 1, last do
            local photo = photos[i]
            table.insert(result, {
                id = photo.localIdentifier,
                path = photo:getRawMetadata('path'),
                filename = photo:getFormattedMetadata('fileName'),
                rating = photo:getRawMetadata('rating'),
                dateTimeOriginal = photo:getFormattedMetadata('dateTimeOriginal'),
            })
        end
    end)

    Log.info(string.format("getFolderPhotos('%s'): %d photo(s), returning %d",
        args.folder_path, total, #result))

    return {
        success = true,
        folder = args.folder_path,
        include_subfolders = args.include_subfolders == true,
        count = total,
        photos = result,
        returned = #result,
        offset = offset,
        limit = limit,
        has_more = (offset + #result) < total,
    }
end

-- =====================================================================
-- Keyword tree: rename_keyword / remove_keyword_subtree
-- =====================================================================
--
-- LrKeyword has no delete and no direct setName: a rename is
-- keyword:setAttributes{ keywordName = ..., ignoreCase = true }, and removing
-- a subtree means detaching each keyword from its photos (the nodes stay in
-- the catalog, as the SDK offers no way to delete them).

local function keywordPath(keyword)
    local parts = {}
    local current = keyword
    while current do
        table.insert(parts, 1, current:getName())
        current = current:getParent()
    end
    return table.concat(parts, "|")
end

-- Index the whole tree by lowercased path and by lowercased plain name.
-- Must run inside a catalog access block.
local function keywordIndex(catalog)
    local byPath, byName = {}, {}
    local function walk(keyword, prefix)
        local name = keyword:getName()
        local path = prefix and (prefix .. "|" .. name) or name
        byPath[path:lower()] = keyword
        local bare = name:lower()
        byName[bare] = byName[bare] or {}
        table.insert(byName[bare], keyword)
        for _, child in ipairs(keyword:getChildren() or {}) do
            walk(child, path)
        end
    end
    for _, keyword in ipairs(catalog:getKeywords() or {}) do walk(keyword, nil) end
    return byPath, byName
end

local function resolveKeyword(catalog, wanted)
    local byPath, byName = keywordIndex(catalog)
    local found = byPath[wanted:lower()]
    if found then return found end
    local matches = byName[wanted:lower()] or {}
    if #matches == 1 then return matches[1] end
    if #matches > 1 then
        error("Keyword name is ambiguous: '" .. wanted
            .. "' matches several nodes. Use a 'Parent|Child' path.")
    end
    return nil
end

function CatalogHandler.renameKeyword(args)
    args = args or {}
    if type(args.keyword) ~= "string" or args.keyword == "" then
        error("keyword is required")
    end
    if type(args.new_name) ~= "string" or args.new_name == "" then
        error("new_name is required")
    end
    if args.new_name:find("|", 1, true) then
        error("new_name must be a single name, not a path")
    end

    local catalog = LrApplication.activeCatalog()
    local oldPath, parentPath, photoCount = nil, nil, 0

    catalog:withWriteAccessDo("Rename Keyword", function()
        local keyword = resolveKeyword(catalog, args.keyword)
        if not keyword then error("Keyword not found: " .. args.keyword) end
        oldPath = keywordPath(keyword)
        local parent = keyword:getParent()
        parentPath = parent and keywordPath(parent) or nil
        photoCount = #(keyword:getPhotos() or {})
        local ok = keyword:setAttributes({ keywordName = args.new_name, ignoreCase = true })
        if not ok then
            error("Lightroom refused the rename: a sibling keyword already has that name")
        end
    end)

    local newPath = parentPath and (parentPath .. "|" .. args.new_name) or args.new_name
    local renamed = nil
    catalog:withReadAccessDo(function() renamed = resolveKeyword(catalog, newPath) end)
    if not renamed then error("The keyword could not be found under its new name") end

    Log.info(string.format("renameKeyword('%s' -> '%s'): %d photo(s)",
        tostring(oldPath), newPath, photoCount))
    return {
        success = true,
        old_path = oldPath,
        new_path = newPath,
        photo_count = photoCount,
    }
end

function CatalogHandler.removeKeywordSubtree(args)
    args = args or {}
    if type(args.parent) ~= "string" or args.parent == "" then
        error("parent is required")
    end
    if args.catalog_wide ~= nil and type(args.catalog_wide) ~= "boolean" then
        error("catalog_wide must be a boolean")
    end
    if args.catalog_wide == true and args.photo_ids ~= nil then
        error("photo_ids and catalog_wide cannot be used together")
    end
    if args.catalog_wide ~= true and (not args.photo_ids or #args.photo_ids == 0) then
        error("photo_ids is required unless catalog_wide is true")
    end

    local catalog = LrApplication.activeCatalog()
    local updated, removedAssignments = 0, 0
    local missing = {}
    local photos, subtreeIds = {}, {}

    catalog:withWriteAccessDo("Remove Keyword Subtree", function()
        local parent = resolveKeyword(catalog, args.parent)
        if not parent then error("Keyword not found: " .. args.parent) end

        local function walk(keyword)
            subtreeIds[keyword.localIdentifier] = true
            for _, child in ipairs(keyword:getChildren() or {}) do walk(child) end
        end
        walk(parent)

        local seen = {}
        if args.catalog_wide == true then
            -- Every photo tagged with any node of the subtree, not just the
            -- parent: children carry their own assignments.
            local function collect(keyword)
                for _, photo in ipairs(keyword:getPhotos() or {}) do
                    if not seen[photo] then seen[photo] = true; photos[#photos + 1] = photo end
                end
                for _, child in ipairs(keyword:getChildren() or {}) do collect(child) end
            end
            collect(parent)
        else
            for _, entry in ipairs(PhotoLookup.resolveMany(catalog, args.photo_ids)) do
                if entry.photo then
                    if not seen[entry.photo] then
                        seen[entry.photo] = true
                        photos[#photos + 1] = entry.photo
                    end
                else
                    missing[#missing + 1] = tostring(entry.id)
                end
            end
        end

        for _, photo in ipairs(photos) do
            local changed = false
            for _, keyword in ipairs(photo:getRawMetadata('keywords') or {}) do
                if subtreeIds[keyword.localIdentifier] then
                    photo:removeKeyword(keyword)
                    removedAssignments = removedAssignments + 1
                    changed = true
                end
            end
            if changed then updated = updated + 1 end
        end
    end)

    -- Verify AFTER the write gate returns: inside it the membership read is
    -- stale, and an error there rolls the whole removal back (measured live).
    if #photos > 0 then
        local kept = 0
        local waited = 0
        while waited < 5 do
            kept = 0
            catalog:withReadAccessDo(function()
                for _, photo in ipairs(photos) do
                    for _, keyword in ipairs(photo:getRawMetadata('keywords') or {}) do
                        if subtreeIds[keyword.localIdentifier] then kept = kept + 1 end
                    end
                end
            end)
            if kept == 0 then break end
            LrTasks.sleep(0.2)
            waited = waited + 0.2
        end
        if kept > 0 then
            error(string.format("Lightroom kept %d keyword assignment(s) of the subtree", kept))
        end
    end

    Log.info(string.format("removeKeywordSubtree('%s'): %d photo(s), %d assignment(s)",
        args.parent, updated, removedAssignments))
    return {
        success = true,
        parent = args.parent,
        updated = updated,
        removed = removedAssignments,
        missing = missing,
        note = "Keyword nodes stay in the catalog; only the photo assignments were removed.",
    }
end

-- =====================================================================
-- manage_view_filter — Library grid filter (get / set / clear)
-- =====================================================================
--
-- catalog:setViewFilter(filterDesc) applies the Library filter bar; the
-- descriptor uses the same { combine, { criteria, operation, value } }
-- shape as findPhotos (documented for LrCatalog:setViewFilter in the SDK).
-- lightroom-cli calls it without a write gate (their tested
-- implementation, CatalogModule.lua:1637) — matched here, pcall-wrapped
-- so an LrC version that does gate it surfaces as an honest error instead
-- of wedging the bridge. `clear` passes an empty descriptor, which LrC
-- treats as "no filter" (the Filters Off state).

local MAX_VIEW_FILTER_RULES = 20

local function buildViewFilterDesc(rules, combine)
    local desc = { combine = combine or "intersect" }
    for i, rule in ipairs(rules) do
        if type(rule) ~= "table" then
            error("rules[" .. i .. "] must be an object", 0)
        end
        if type(rule.criteria) ~= "string" or rule.criteria == "" then
            error("rules[" .. i .. "].criteria is required (e.g. 'keywords', 'rating', 'filename', 'cameraModel', 'copyName')", 0)
        end
        if type(rule.operation) ~= "string" or rule.operation == "" then
            error("rules[" .. i .. "].operation is required (e.g. 'all', 'any', '==', '>=', 'in', 'startsWith')", 0)
        end
        if rule.value == nil then
            error("rules[" .. i .. "].value is required", 0)
        end
        local r = {
            criteria = rule.criteria,
            operation = rule.operation,
            value = tostring(rule.value),
        }
        if rule.value2 ~= nil then r.value2 = tostring(rule.value2) end
        table.insert(desc, r)
    end
    return desc
end

function CatalogHandler.manageViewFilter(args)
    args = args or {}
    local action = args.action or "get"

    if action ~= "get" and action ~= "set" and action ~= "clear" then
        error("action must be 'get', 'set' or 'clear'", 0)
    end

    local catalog = LrApplication.activeCatalog()

    if action == "get" then
        local current = nil
        local ok, err = pcall(function()
            catalog:withReadAccessDo(function()
                current = catalog:getCurrentViewFilter()
            end)
        end)
        if not ok then
            -- Fall back to a bare call the way lightroom-cli reads it.
            local bareOk, bareErr = pcall(function()
                return catalog:getCurrentViewFilter()
            end)
            if not bareOk then
                error("getCurrentViewFilter failed: " .. tostring(err) .. " / " .. tostring(bareErr), 0)
            end
            current = bareErr
        end
        return {
            success = true,
            action = "get",
            filter = current,
            has_filter = type(current) == "table" and next(current) ~= nil,
            message = "Current Library view filter read"
                .. (type(current) == "table" and next(current) ~= nil and "" or " (no filter active)"),
        }
    end

    if action == "set" then
        local rules = args.rules
        if type(rules) ~= "table" or #rules == 0 then
            error("rules is required when action is 'set'", 0)
        end
        if #rules > MAX_VIEW_FILTER_RULES then
            error("rules must contain at most " .. MAX_VIEW_FILTER_RULES .. " entries", 0)
        end
        local combine = args.combine or "intersect"
        if combine ~= "intersect" and combine ~= "union" then
            error("combine must be 'intersect' (AND, default) or 'union' (OR)", 0)
        end

        local desc = buildViewFilterDesc(rules, combine)

        local ok, err = pcall(function()
            catalog:setViewFilter(desc)
        end)
        if not ok then
            error("setViewFilter failed: " .. tostring(err), 0)
        end

        Log.info(string.format("manageViewFilter: set %d rule(s)", #rules))

        return {
            success = true,
            action = "set",
            rule_count = #rules,
            combine = combine,
            message = string.format("Library view filter set (%d rule(s))", #rules),
        }
    end

    -- action == "clear"
    local ok, err = pcall(function()
        catalog:setViewFilter(nil)
    end)
    if not ok then
        -- Some LrC builds reject nil; an empty descriptor is the fallback.
        local emptyOk, emptyErr = pcall(function()
            catalog:setViewFilter({})
        end)
        if not emptyOk then
            error("could not clear the view filter: " .. tostring(err) .. " / " .. tostring(emptyErr), 0)
        end
    end

    Log.info("manageViewFilter: cleared")

    return {
        success = true,
        action = "clear",
        message = "Library view filter cleared",
    }
end

return CatalogHandler
