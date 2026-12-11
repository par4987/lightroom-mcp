-- Common test helpers + LR SDK mock factory.
-- Usage from a spec file:
--   local helper = require 'spec.spec_helper'
--   local catalog, photos = helper.mockCatalog({...})
--   helper.installImport({ LrApplication = { activeCatalog = function() return catalog end } })
--   local Handler = require 'HandlerSearch'

local M = {}

-- Make plugin sources requireable.
local lfs_ok = pcall(function() return require 'lfs' end)
local sep = package.config:sub(1, 1)
local pluginRoot = "plugin" .. sep .. "LightroomMCP.lrplugin" .. sep .. "?.lua"
if not package.path:find(pluginRoot, 1, true) then
    package.path = package.path .. ";" .. pluginRoot
end

-- Write-gate tracking — the counterpart of the insideReadAccess guard in
-- fakeCatalog, for the failure mode that has now bitten this codebase four
-- times: an LrDevelopController command invoked INSIDE catalog:withWriteAccessDo.
-- Those commands drive the Develop module's UI and open their own catalog
-- transaction, so nesting one inside our own write gate makes real Lightroom
-- reject it every single time with "blocked by another write access call".
-- The old mock was a bare passthrough, so the bug shipped green in
-- reset_develop, apply_auto (x2) and set_process_version. These guards throw
-- the way Lightroom does, which means a handler that nests fails its spec
-- without anyone having to remember to assert it.
--
-- Getters are exempt: only commands take a transaction. The "^get" test keeps
-- the guard correct for SDK functions nobody has written yet.
local writeGateDepth = 0
local developCommandInsideWriteAccess = false

local function blockedByWriteAccess(actionName)
    return "LrCatalog:withWriteAccessDo: could not execute action '"
        .. tostring(actionName) .. "'. It was blocked by another write access "
        .. "call, and no timeout parameters were provided."
end

local function enterWriteGate(actionName)
    if writeGateDepth > 0 then
        error(blockedByWriteAccess(actionName), 0)
    end
    writeGateDepth = writeGateDepth + 1
end

local function leaveWriteGate()
    writeGateDepth = writeGateDepth - 1
end

local function guardDevelopCommand(name)
    if writeGateDepth > 0 and not tostring(name):match("^get") then
        developCommandInsideWriteAccess = true
        error(blockedByWriteAccess(name), 0)
    end
end

-- True if any LrDevelopController command was called inside a write gate
-- during this test. Companion to getQueriedInsideReadAccess().
function M.getDevelopCommandInsideWriteAccess()
    return developCommandInsideWriteAccess
end

-- Wrap an LrDevelopController mock so the guard applies no matter which spec
-- supplied it. Done centrally here rather than per spec, so a future handler
-- cannot opt out by bringing its own controller.
--
-- This is a live proxy, not a snapshot: several specs swap a function in after
-- installImport has run (`ctx.controller.toggleOverlay = function() ... end`),
-- so both the lookup and the call must hit the underlying table at call time.
local function guardController(controller)
    return setmetatable({}, {
        __index = function(_, key)
            if type(controller[key]) ~= "function" then return controller[key] end
            return function(...)
                guardDevelopCommand(key)
                return controller[key](...)
            end
        end,
        __newindex = function(_, key, value) controller[key] = value end,
    })
end

-- Install a mock `import` global. Subsequent `import 'X'` calls return the mock for X.
function M.installImport(modules)
    writeGateDepth = 0
    developCommandInsideWriteAccess = false

    local resolved = {}
    for key, value in pairs(modules) do resolved[key] = value end
    if type(resolved.LrDevelopController) == "table" then
        resolved.LrDevelopController = guardController(resolved.LrDevelopController)
    end

    _G.import = function(name)
        local m = resolved[name]
        if m == nil then
            error("No mock installed for import('" .. tostring(name) .. "')", 2)
        end
        return m
    end
end

-- Default LrLogger stub used by every handler.
function M.defaultLrLogger()
    return setmetatable({}, {
        __call = function()
            return {
                info = function() end,
                warn = function() end,
                error = function() end,
                enable = function() end,
            }
        end,
    })
end

-- Valid Lightroom SDK metadata keys. The real getRawMetadata/getFormattedMetadata
-- THROW on an unsupported key, taking down the enclosing withReadAccessDo. The
-- non-validating mock used to return a value for any key, so a typo'd/invalid key
-- (e.g. `copyrightStatus` for `copyrightState`) shipped green. Validate against
-- this allowlist so specs catch it. Add genuinely-new SDK keys here.
--
-- READ and WRITE vocabularies differ, and listing a write-only key here hides
-- a real bug: get_photo_status read 'label' (the setRawMetadata key for colour
-- labels) and shipped green because the mock accepted it, while real Lightroom
-- answers every call with "Unknown key: label". Reads go through
-- VALID_METADATA_KEYS; keys that are only valid to write belong in
-- WRITE_ONLY_METADATA_KEYS. Reading one of those throws here, exactly as it
-- does in Lightroom.
local VALID_METADATA_KEYS = {}
for _, key in ipairs({
    -- File / catalog
    "fileName", "fileSize", "fileFormat", "path", "dimensions",
    "rating", "colorNameForLabel", "pickStatus", "keywords", "isExported",
    -- EXIF
    "dateTimeOriginal", "dateTimeDigitized", "cameraMake", "cameraModel",
    "cameraSerialNumber", "lens", "isoSpeedRating", "focalLength",
    "focalLength35mm", "aperture", "shutterSpeed", "exposureBias",
    "exposureProgram", "meteringMode", "flash", "artist", "software",
    "gps", "gpsAltitude",
    -- IPTC content / location / rights
    "title", "caption", "headline", "location", "city", "stateProvince",
    "country", "isoCountryCode", "creator", "copyright", "copyrightState",
    "rightsUsageTerms", "creatorUrl", "copyrightInfoUrl",
    -- Accessibility (SDK 13.2+)
    "altTextAccessibility", "extDescrAccessibility",
}) do
    VALID_METADATA_KEYS[key] = true
end
local WRITE_ONLY_METADATA_KEYS = { label = true }
M.WRITE_ONLY_METADATA_KEYS = WRITE_ONLY_METADATA_KEYS
M.VALID_METADATA_KEYS = VALID_METADATA_KEYS

local function readMetadata(meta, key)
    -- `__`-prefixed keys are test-internal sentinels (e.g. __appliedSettings)
    -- that specs read back to assert what a handler wrote; never SDK keys.
    if key:sub(1, 2) ~= "__" and WRITE_ONLY_METADATA_KEYS[key] then
        error("Unknown key: \"" .. tostring(key) .. "\"", 0)
    end
    -- An UNLABELLED photo does not read back as nil: Lightroom answers
    -- "gray". Handlers that compared against nil reported every successful
    -- label CLEAR as a mismatch, and passed specs only because this mock was
    -- kinder than the SDK.
    if key == "colorNameForLabel" and meta[key] == nil then
        return "gray"
    end
    if key:sub(1, 2) ~= "__" and not VALID_METADATA_KEYS[key] then
        error("unsupported metadata key '" .. tostring(key)
            .. "' (add it to spec_helper VALID_METADATA_KEYS if it is a real SDK key)", 2)
    end
    return meta[key]
end

-- Build a fake photo with the given metadata table.
-- meta keys correspond to keys passed to getRawMetadata / getFormattedMetadata / localIdentifier.
function M.fakePhoto(meta)
    return {
        -- Test-only window into the closed-over metadata table (e.g. to
        -- assert rotations/snapshots recorded by the SDK-method mocks).
        __meta = meta,
        localIdentifier = meta.localIdentifier or meta.id or "photo-id",
        getRawMetadata = function(_, key) return readMetadata(meta, key) end,
        getFormattedMetadata = function(_, key) return readMetadata(meta, key) end,
        getDevelopSettings = function() return meta.developSettings or {} end,
        addKeyword = function(_, kw)
            meta.__addedKeywords = meta.__addedKeywords or {}
            table.insert(meta.__addedKeywords, kw)
        end,
        removeKeyword = function(_, kw)
            meta.__removedKeywords = meta.__removedKeywords or {}
            table.insert(meta.__removedKeywords, kw)
            -- Real Lightroom drops the assignment; a handler that verifies by
            -- reading keywords back must see that here too.
            if type(meta.keywords) == "table" then
                for i = #meta.keywords, 1, -1 do
                    if meta.keywords[i] == kw then table.remove(meta.keywords, i) end
                end
            end
        end,
        setRawMetadata = function(_, key, value)
            meta[key] = value
            -- Colour labels are written as 'label' and read as
            -- 'colorNameForLabel'. Mirror that here, or a handler's read-back
            -- verification passes in specs only because the mock let it read
            -- the write key back.
            if key == "label" then meta.colorNameForLabel = value end
        end,
        applyDevelopPreset = function(_, preset, plugin)
            meta.__appliedPreset = preset
            meta.__appliedPresetPlugin = plugin
        end,
        applyDevelopSettings = function(_, settings)
            meta.__appliedSettings = settings
            -- Mirror Lightroom: what was accepted lands in the stored settings.
            -- Without this every read-back verification (set_color_label,
            -- apply_auto, set_develop_settings) reads a table this mock never
            -- heard its own write through, so the verification is untestable
            -- rather than merely untested.
            local stored = meta.developSettings
            if type(stored) ~= "table" then
                stored = {}
                meta.developSettings = stored
            end
            for k, v in pairs(settings) do
                stored[k] = v
            end
        end,
        createVirtualCopy = function(_)
            local copy = M.fakePhoto({
                localIdentifier = (meta.localIdentifier or meta.id or "photo-id") .. "-vc",
                id = (meta.localIdentifier or meta.id or "photo-id") .. "-vc",
                path = meta.path,
                fileName = meta.fileName,
            })
            meta.__virtualCopies = meta.__virtualCopies or {}
            table.insert(meta.__virtualCopies, copy)
            return copy
        end,
        rotateLeft = function(_)
            meta.__rotations = (meta.__rotations or 0) - 1
        end,
        rotateRight = function(_)
            meta.__rotations = (meta.__rotations or 0) + 1
        end,
        createDevelopSnapshot = function(_, name, replace)
            meta.__snapshots = meta.__snapshots or {}
            meta.__snapshotIds = meta.__snapshotIds or {}
            meta.__snapshotSeq = meta.__snapshotSeq or 0
            if replace then
                for i, existing in ipairs(meta.__snapshots) do
                    if existing == name then
                        table.remove(meta.__snapshots, i)
                        table.remove(meta.__snapshotIds, i)
                        break
                    end
                end
            end
            meta.__snapshotSeq = meta.__snapshotSeq + 1
            table.insert(meta.__snapshots, name)
            table.insert(meta.__snapshotIds, meta.__snapshotSeq)
            return true
        end,
        -- Snapshot entries mirror the SDK: the visible id is snapshotID, and
        -- deleteDevelopSnapshot takes id_global instead. Ids are STABLE (a
        -- deletion must not renumber the survivors, as real Lightroom does
        -- not either).
        getDevelopSnapshots = function(_)
            meta.__snapshots = meta.__snapshots or {}
            meta.__snapshotIds = meta.__snapshotIds or {}
            for i = 1, #meta.__snapshots do
                if not meta.__snapshotIds[i] then
                    meta.__snapshotIds[i] = i
                    meta.__snapshotSeq = math.max(meta.__snapshotSeq or 0, i)
                end
            end
            local out = {}
            for i, name in ipairs(meta.__snapshots) do
                local id = meta.__snapshotIds[i]
                out[i] = { snapshotID = id, id_global = "global-" .. id, name = name }
            end
            return out
        end,
        deleteDevelopSnapshot = function(_, id)
            meta.__deletedSnapshots = meta.__deletedSnapshots or {}
            table.insert(meta.__deletedSnapshots, id)
            local wanted = tonumber(tostring(id):match("global%-(%d+)"))
            if wanted and meta.__snapshots and meta.__snapshotIds then
                for i, snapshotId in ipairs(meta.__snapshotIds) do
                    if snapshotId == wanted then
                        table.remove(meta.__snapshots, i)
                        table.remove(meta.__snapshotIds, i)
                        break
                    end
                end
            end
        end,
        applyDevelopSnapshot = function(_, id)
            meta.__appliedSnapshot = id
        end,
    }
end

-- Build a fake keyword (catalog:getKeywords() entries).
-- opts.children: child keywords; opts.parent: parent keyword;
-- opts.photos: real photo objects (else photoCount empty stubs are returned);
-- opts.refuseRename: setAttributes answers false (a sibling conflict).
function M.fakeKeyword(name, photoCount, opts)
    opts = opts or {}
    local currentName = name
    return {
        localIdentifier = opts.id or ("kw-" .. name),
        getName = function() return currentName end,
        getPhotos = function()
            local photos = {}
            if opts.photos then
                for _, photo in ipairs(opts.photos) do table.insert(photos, photo) end
            end
            for _ = 1, (photoCount or 0) do table.insert(photos, {}) end
            return photos
        end,
        getChildren = function() return opts.children or {} end,
        getParent = function() return opts.parent end,
        setAttributes = function(_, info)
            if opts.refuseRename then return false end
            if info.keywordName ~= nil then currentName = info.keywordName end
            return true
        end,
    }
end

-- Build a fake folder (catalog:getFolders() entries).
function M.fakeFolder(opts)
    opts = opts or {}
    local photos = opts.photos or {}
    local children = opts.children or {}
    return {
        getPath = function() return opts.path or "/photos" end,
        getName = function() return opts.name or "photos" end,
        type = function() return opts.folderType or "LrFolder" end,
        getPhotos = function(_, includeSubfolders)
            if not includeSubfolders then return photos end
            local all = {}
            for _, p in ipairs(photos) do table.insert(all, p) end
            local function collectFrom(folder)
                for _, child in ipairs(folder:getChildren() or {}) do
                    for _, p in ipairs(child:getPhotos(false)) do table.insert(all, p) end
                    collectFrom(child)
                end
            end
            collectFrom({ getChildren = function() return children end })
            return all
        end,
        getChildren = function() return children end,
        getParent = function() return opts.parent end,
    }
end

-- Build a fake collection.
function M.fakeCollection(name, photos, opts)
    photos = photos or {}
    opts = opts or {}
    local addedPhotos = {}
    local currentName = name
    local searchDesc = opts.searchDesc
    return {
        getName = function() return currentName end,
        setName = function(_, newName) currentName = newName end,
        getSearchDescription = function() return searchDesc end,
        setSearchDescription = function(_, desc) searchDesc = desc end,
        type = function() return opts.smart and "LrSmartCollection" or "LrCollection" end,
        isSmartCollection = function() return opts.smart == true end,
        getPhotos = function() return photos end,
        addPhotos = function(_, ps)
            for _, p in ipairs(ps) do
                table.insert(addedPhotos, p)
                table.insert(photos, p)
            end
        end,
        removePhotos = function(_, ps)
            for _, p in ipairs(ps) do
                for i = #photos, 1, -1 do
                    if photos[i] == p then table.remove(photos, i) end
                end
            end
        end,
        delete = function()
            if opts.onDelete then opts.onDelete() end
        end,
        getAddedPhotos = function() return addedPhotos end,
    }
end

-- Build a fake collection set for getChildCollectionSets fixtures.
function M.fakeCollectionSet(name, collections)
    collections = collections or {}
    return {
        getName = function() return name end,
        type = function() return "LrCollectionSet" end,
        getChildCollections = function() return collections end,
        getChildCollectionSets = function() return {} end,
    }
end

-- Build a fake catalog. opts:
--   photos: array of fake photos
--   collections: array of fake collections
--   collectionSets: array of fake collection sets
--   folders: array of fake folders
--   keywords: array of fake keywords
function M.fakeCatalog(opts)
    opts = opts or {}
    local photos = opts.photos or {}
    local collections = opts.collections or {}
    local collectionSets = opts.collectionSets or {}
    local createdCollections = {}
    local createdCollectionSets = {}
    local createdKeywords = {}
    local readAccessCount = 0
    local writeAccessCount = 0
    local currentViewFilter = nil
    local viewFilterCalls = 0
    local viewFilterHistory = {}
    local removedPhotos = 0
    -- Tracks whether a catalog query (getTargetPhotos/findPhotos/getAllPhotos)
    -- was invoked while a withReadAccessDo gate was open. The Windows deadlock
    -- (#134/#124) is exactly that nesting, so handlers must keep their query
    -- OUTSIDE the gate; specs assert getQueriedInsideReadAccess() == false.
    local insideReadAccess = false
    local queriedInsideReadAccess = false
    local selectionCall = nil
local copyCounter = 0
    local function markQuery()
        if insideReadAccess then queriedInsideReadAccess = true end
    end

    local function photoMatches(photo, criterion)
        local crit = criterion.criteria
        local op = criterion.operation
        if crit == "filename" and op == "any" then
            local name = photo:getFormattedMetadata('fileName')
            if not name then return false end
            return name:lower():find(criterion.value:lower(), 1, true) ~= nil
        elseif crit == "rating" and op == "==" then
            local r = photo:getRawMetadata('rating')
            -- Simplified filters pass numbers, searchDesc rules pass strings.
            local expected = tonumber(criterion.value)
            if expected ~= nil then return r == expected end
            return r == criterion.value
        elseif crit == "rating" and op == ">=" then
            local r = photo:getRawMetadata('rating')
            local bound = tonumber(criterion.value)
            if bound == nil then
                error("fakeCatalog.findPhotos: rating comparison needs a numeric value, got " .. tostring(criterion.value))
            end
            return r ~= nil and r >= bound
        elseif crit == "keywords" and op == "all" then
            local kws = photo:getRawMetadata('keywords') or {}
            local target = criterion.value:lower()
            for _, kw in ipairs(kws) do
                if kw:getName():lower() == target then return true end
            end
            return false
        elseif crit == "captureTime" then
            local t = photo:getRawMetadata('dateTimeOriginal')
            if not t then return false end
            if op == "in" then
                return t >= criterion.value and t <= criterion.value2
            elseif op == ">" then
                return t > criterion.value
            elseif op == "<" then
                return t < criterion.value
            end
        end
        error("fakeCatalog.findPhotos: unsupported criterion " .. tostring(crit) .. "/" .. tostring(op))
    end

    return {
        getAllPhotos = function() markQuery() return photos end,
        getTargetPhotos = function() markQuery() return opts.targetPhotos or photos end,
        findPhotos = function(_, opts)
            markQuery()
            local desc = opts and opts.searchDesc or {}
            local out = {}
            for _, photo in ipairs(photos) do
                local ok = true
                for _, criterion in ipairs(desc) do
                    if not photoMatches(photo, criterion) then
                        ok = false
                        break
                    end
                end
                if ok then table.insert(out, photo) end
            end
            return out
        end,
        getChildCollections = function() return collections end,
        getChildCollectionSets = function() return collectionSets end,
        getFolders = function() return opts.folders or {} end,
        getFolderByPath = function(_, wanted)
            local function walk(list)
                for _, folder in ipairs(list) do
                    if folder:getPath() == wanted then return folder end
                    local found = walk(folder:getChildren() or {})
                    if found then return found end
                end
                return nil
            end
            return walk(opts.folders or {})
        end,
        getKeywords = function() return opts.keywords or {} end,
        getCurrentViewFilter = function() return currentViewFilter end,
        setViewFilter = function(_, filter)
            viewFilterCalls = viewFilterCalls + 1
            table.insert(viewFilterHistory, filter)
            currentViewFilter = filter
        end,
        getViewFilterCallCount = function() return viewFilterCalls end,
        getViewFilterHistory = function() return viewFilterHistory end,
        getRemovedPhotoCount = function() return removedPhotos end,
        withReadAccessDo = function(_, fn)
            readAccessCount = readAccessCount + 1
            insideReadAccess = true
            local ok, err = pcall(fn)
            insideReadAccess = false
            if not ok then error(err, 0) end
        end,
        getQueriedInsideReadAccess = function() return queriedInsideReadAccess end,
        setSelectedPhotos = function(_, activePhoto, selected)
            markQuery()
            selectionCall = { active = activePhoto, photos = selected }
        end,
        getSelectionCall = function() return selectionCall end,
        getTargetPhoto = function()
            return selectionCall and selectionCall.active or nil
        end,
        -- photo:createVirtualCopy() was removed from the SDK, so the handler
        -- uses catalog:createVirtualCopies(), which clones the CURRENT
        -- SELECTION and then selects the copies it made. That second half is
        -- the whole reason the handler re-selects the source on every
        -- iteration, so the mock has to reproduce it: without this the spec
        -- would pass a handler that copies the copies.
        createVirtualCopies = function(self)
            local sel = selectionCall and selectionCall.photos or {}
            if #sel == 0 then return {} end
            local clones = {}
            for _, src in ipairs(sel) do
                local n = copyCounter + 1
                copyCounter = n
                local clone = M.fakePhoto({
                    id = tostring(src.localIdentifier) .. "-vc",
                    -- Read through the SDK methods, not off fields: fakePhoto
                    -- keeps its metadata behind getRawMetadata /
                    -- getFormattedMetadata, exactly as a real photo does.
                    path = src:getRawMetadata("path"),
                    fileName = src:getFormattedMetadata("fileName"),
                })
                table.insert(clones, clone)
            end
            selectionCall = { active = clones[1], photos = clones }
            return clones
        end,
        getCopyCounter = function() return copyCounter end,
        withWriteAccessDo = function(_, actionName, fn)
            writeAccessCount = writeAccessCount + 1
            enterWriteGate(actionName)
            local ok, err = pcall(fn)
            leaveWriteGate()
            if not ok then error(err, 0) end
        end,
        findPhotoByLocalIdentifier = function(_, id)
            local target = tostring(id)
            for _, p in ipairs(photos) do
                if tostring(p.localIdentifier) == target then return p end
            end
            return nil
        end,
        createCollection = function(_, name)
            local c = M.fakeCollection(name, {})
            table.insert(createdCollections, c)
            table.insert(collections, c)
            return c
        end,
        createCollectionSet = function(_, name, parentSet, position)
            local s = {
                getName = function() return name end,
                type = function() return "LrCollectionSet" end,
                getParent = function() return parentSet end,
                __position = position,
                getChildCollections = function() return {} end,
                getChildCollectionSets = function() return {} end,
            }
            table.insert(createdCollectionSets, s)
            table.insert(collectionSets, s)
            return s
        end,
        createSmartCollection = function(_, name, searchDesc, targetSet, position)
            local c = M.fakeCollection(name, {})
            c.__smartSearchDesc = searchDesc
            c.__smartTargetSet = targetSet
            c.__smartPosition = position
            table.insert(createdCollections, c)
            table.insert(collections, c)
            return c
        end,
        createKeyword = function(_, name)
            local kw = { getName = function() return name end }
            table.insert(createdKeywords, kw)
            return kw
        end,
        addPhoto = function(_, path)
            local p = M.fakePhoto({ path = path, id = path })
            table.insert(photos, p)
            return p
        end,
        getCreatedCollections = function() return createdCollections end,
        getCreatedCollectionSets = function() return createdCollectionSets end,
        getCreatedKeywords = function() return createdKeywords end,
        getReadAccessCount = function() return readAccessCount end,
        getWriteAccessCount = function() return writeAccessCount end,
    }
end

return M
