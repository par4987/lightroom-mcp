local LrApplication = import 'LrApplication'
local LrTasks = import 'LrTasks'

local PhotoLookup = require 'PhotoLookup'
local PhotoFields = require 'PhotoFields'
local CollectionRules = require 'CollectionRules'
local Log = require 'Log'

local CollectionsHandler = {}

-- Every by-name lookup in this file used to compare against collection:getName()
-- alone, while listCollections DISPLAYS nested collections with their set path
-- prefixed ("Viajes / Catamarca"). The name an agent had just copied from
-- list_collections therefore failed with "Collection not found". Resolve what
-- list shows: the full path first (it disambiguates duplicates), then the bare
-- name, and refuse to guess when a bare name is ambiguous.
--
-- Must run inside a catalog access block: getName/getChildCollections need it.
local function findCollection(catalog, wanted)
    local entries = {}
    local function add(coll, path)
        table.insert(entries, { path = path, bare = coll:getName(), collection = coll })
    end

    for _, coll in ipairs(catalog:getChildCollections()) do
        add(coll, coll:getName())
    end

    local function walk(set, prefix)
        for _, coll in ipairs(set:getChildCollections()) do
            add(coll, prefix .. coll:getName())
        end
        for _, child in ipairs(set:getChildCollectionSets()) do
            walk(child, prefix .. child:getName() .. " / ")
        end
    end

    for _, set in ipairs(catalog:getChildCollectionSets()) do
        walk(set, set:getName() .. " / ")
    end

    for _, entry in ipairs(entries) do
        if entry.path == wanted then return entry.collection end
    end

    local ambiguous = {}
    for _, entry in ipairs(entries) do
        if entry.bare == wanted then table.insert(ambiguous, entry) end
    end
    if #ambiguous == 1 then return ambiguous[1].collection end
    if #ambiguous > 1 then
        local paths = {}
        for _, entry in ipairs(ambiguous) do table.insert(paths, entry.path) end
        error("Collection name is ambiguous: '" .. wanted .. "' matches "
            .. table.concat(paths, ", ")
            .. ". Use the full path as shown by list_collections.")
    end

    return nil
end

function CollectionsHandler.listCollections(args)
    args = args or {}
    local catalog = LrApplication.activeCatalog()
    local all = {}

    local limit = tonumber(args.limit) or 100
    if limit < 0 then limit = 0 end
    local offset = tonumber(args.offset) or 0
    if offset < 0 then offset = 0 end

    catalog:withReadAccessDo(function()
        for _, collection in ipairs(catalog:getChildCollections()) do
            table.insert(all, {
                name = collection:getName(),
                type = collection:type(),
                photoCount = #collection:getPhotos(),
            })
        end

        local function addCollectionsFromSet(collSet, prefix)
            for _, coll in ipairs(collSet:getChildCollections()) do
                table.insert(all, {
                    name = prefix .. coll:getName(),
                    parent = collSet:getName(),
                    type = coll:type(),
                    photoCount = #coll:getPhotos(),
                })
            end
            for _, childSet in ipairs(collSet:getChildCollectionSets()) do
                addCollectionsFromSet(childSet, prefix .. childSet:getName() .. " / ")
            end
        end

        for _, set in ipairs(catalog:getChildCollectionSets()) do
            addCollectionsFromSet(set, set:getName() .. " / ")
        end
    end)

    local total = #all
    local last = math.min(offset + limit, total)
    local slice = {}
    for i = offset + 1, last do
        table.insert(slice, all[i])
    end

    Log.info(string.format("Found %d collections, returning %d (offset=%d, limit=%d)",
        total, #slice, offset, limit))

    return {
        count = total,
        collections = slice,
        has_more = (offset + #slice) < total,
    }
end

function CollectionsHandler.createCollection(args)
    if type(args.name) ~= "string" or args.name:match("^%s*$") then
        error("name is required")
    end

    local catalog = LrApplication.activeCatalog()
    local collectionName = args.name

    -- add_to_collection addresses collections by name, so a second collection
    -- with the same name makes that lookup ambiguous: photos would silently
    -- land in whichever one enumerates first.
    for _, collection in ipairs(catalog:getChildCollections()) do
        if collection:getName() == collectionName then
            error("Collection already exists: " .. collectionName)
        end
    end

    catalog:withWriteAccessDo("Create Collection", function()
        catalog:createCollection(collectionName)
        Log.info("Created collection: " .. collectionName)
    end)

    return {
        success = true,
        message = "Collection created: " .. collectionName
    }
end

function CollectionsHandler.addToCollection(args)
    if not args.collection_name then
        error("collection_name is required")
    end

    if not args.photo_ids or #args.photo_ids == 0 then
        error("photo_ids is required")
    end

    local catalog = LrApplication.activeCatalog()
    local addedCount = 0
    local missingIds = {}
    local missingCount = 0

    catalog:withWriteAccessDo("Add Photos to Collection", function()
        -- Find the collection, by the name list_collections displays.
        local targetCollection = findCollection(catalog, args.collection_name)

        if not targetCollection then
            error("Collection not found: " .. args.collection_name)
        end

        -- Find and add photos
        local photosToAdd = {}
        local resolved = PhotoLookup.resolveMany(catalog, args.photo_ids)
        for _, entry in ipairs(resolved) do
            if entry.photo then
                table.insert(photosToAdd, entry.photo)
            else
                missingCount = missingCount + 1
                missingIds[missingCount] = tostring(entry.id)
            end
        end

        if #photosToAdd > 0 then
            targetCollection:addPhotos(photosToAdd)
            addedCount = #photosToAdd
        end
    end)

    Log.info(string.format("Added %d photos to collection: %s", addedCount, args.collection_name))

    -- Unresolvable ids used to vanish into a "success" with added=0, leaving the
    -- caller no way to tell a typo'd id from an empty add.
    return {
        success = true,
        added = addedCount,
        missing = missingIds,
        message = string.format("Added %d photos to collection (%d ids not found)",
            addedCount, missingCount)
    }
end

-- =====================================================================
-- create_collection_set — folder that groups collections
-- =====================================================================
--
-- catalog:createCollectionSet(name, targetSet, position) works like
-- createCollection. The parent is addressed by name like every other
-- collection tool here; an optional parent set keeps collections
-- organized in the Catalog panel.

function CollectionsHandler.createCollectionSet(args)
    if type(args.name) ~= "string" or args.name:match("^%s*$") then
        error("name is required")
    end

    local parentName = args.parent_set_name

    local catalog = LrApplication.activeCatalog()

    local parentSet = nil
    if parentName ~= nil and parentName ~= "" then
        catalog:withReadAccessDo(function()
            for _, set in ipairs(catalog:getChildCollectionSets()) do
                if set:getName() == parentName then
                    parentSet = set
                    break
                end
            end
        end)
        if not parentSet then
            error("Parent collection set not found: " .. parentName)
        end
    end

    local createdSet = nil
    catalog:withWriteAccessDo("Create Collection Set", function()
        createdSet = catalog:createCollectionSet(args.name, parentSet, true)
    end)

    if not createdSet then
        error("createCollectionSet returned no set (duplicate name?)")
    end

    local verifiedName = nil
    pcall(function() verifiedName = createdSet:getName() end)

    Log.info(string.format("Created collection set '%s'", args.name))

    local result = {
        success = true,
        name = args.name,
        verified_name = verifiedName,
        parent = parentName,
        message = string.format("Collection set created: %s", args.name),
    }
    if verifiedName == nil then
        result.warning = "Set created but its name could not be read back."
    end
    return result
end

-- =====================================================================
-- get_collection_photos — photos inside a named collection
-- =====================================================================
--
-- The same recursive by-name lookup addToCollection uses, then a paginated
-- listing with the fields harnesses need to keep working (id, path,
-- filename, rating, label). Ported from lightroom-cli getCollectionPhotos,
-- which addresses collections by localIdentifier; names fit this fork's
-- conventions better (list_collections exposes names).

-- =====================================================================
-- remove_from_collection / delete_collection
-- =====================================================================

function CollectionsHandler.removeFromCollection(args)
    args = args or {}
    if type(args.collection_name) ~= "string" or args.collection_name == "" then
        error("collection_name is required")
    end
    if not args.photo_ids or #args.photo_ids == 0 then
        error("photo_ids is required")
    end

    local catalog = LrApplication.activeCatalog()
    local removed, notInCollection, missing = 0, {}, {}
    local toRemove = {}

    catalog:withWriteAccessDo("Remove From Collection", function()
        local target = findCollection(catalog, args.collection_name)
        if not target then error("Collection not found: " .. args.collection_name) end
        if target:isSmartCollection() then
            error("Cannot remove photos from a smart collection: its rules decide membership")
        end

        local members = {}
        for _, photo in ipairs(target:getPhotos() or {}) do members[photo] = true end

        for _, entry in ipairs(PhotoLookup.resolveMany(catalog, args.photo_ids)) do
            if not entry.photo then
                missing[#missing + 1] = tostring(entry.id)
            elseif not members[entry.photo] then
                notInCollection[#notInCollection + 1] = tostring(entry.id)
            else
                toRemove[#toRemove + 1] = entry.photo
            end
        end

        if #toRemove > 0 then
            target:removePhotos(toRemove)
            removed = #toRemove
        end
    end)

    -- Verify AFTER the write gate returns. Inside it, getPhotos() served the
    -- pre-removal membership back and a successful removal was reported as a
    -- failure ("Lightroom kept a photo in the collection", measured live).
    if removed > 0 then
        local still = removed
        local waited = 0
        while waited < 5 and still > 0 do
            still = 0
            catalog:withReadAccessDo(function()
                local target = findCollection(catalog, args.collection_name)
                if not target then return end
                local members = {}
                for _, photo in ipairs(target:getPhotos() or {}) do members[photo] = true end
                for _, photo in ipairs(toRemove) do
                    if members[photo] then still = still + 1 end
                end
            end)
            if still > 0 then
                LrTasks.sleep(0.2)
                waited = waited + 0.2
            end
        end
        if still > 0 then
            error(string.format("Lightroom kept %d photo(s) in the collection", still))
        end
    end

    Log.info(string.format("removeFromCollection('%s'): %d removed", args.collection_name, removed))
    return {
        success = true,
        collection = args.collection_name,
        removed = removed,
        not_in_collection = notInCollection,
        missing = missing,
    }
end

function CollectionsHandler.deleteCollection(args)
    args = args or {}
    if type(args.collection_name) ~= "string" or args.collection_name == "" then
        error("collection_name is required")
    end

    local catalog = LrApplication.activeCatalog()
    local photoCount, name = 0, nil

    catalog:withWriteAccessDo("Delete Collection", function()
        local target = findCollection(catalog, args.collection_name)
        if not target then error("Collection not found: " .. args.collection_name) end
        name = target:getName()
        photoCount = #(target:getPhotos() or {})
        target:delete()
    end)

    local still = nil
    catalog:withReadAccessDo(function() still = findCollection(catalog, args.collection_name) end)
    if still then error("Lightroom did not delete the collection") end

    Log.info(string.format("deleteCollection('%s'): %d photo(s) kept in catalog", tostring(name), photoCount))
    return {
        success = true,
        collection = name,
        photo_count = photoCount,
        message = string.format(
            "Deleted collection '%s' (%d photo(s) stay in the catalog).",
            tostring(name), photoCount),
    }
end

function CollectionsHandler.getCollectionPhotos(args)
    if type(args.collection_name) ~= "string" or args.collection_name == "" then
        error("collection_name is required")
    end

    local limit = math.floor(tonumber(args.limit) or 100)
    if limit < 0 then limit = 0 end
    local offset = math.floor(tonumber(args.offset) or 0)
    if offset < 0 then offset = 0 end

    local catalog = LrApplication.activeCatalog()

    -- Find the collection by the name list_collections displays (path or bare),
    -- inside read access: getName/getChildCollections need it.
    local targetCollection = nil
    catalog:withReadAccessDo(function()
        targetCollection = findCollection(catalog, args.collection_name)
    end)

    if not targetCollection then
        error("Collection not found: " .. args.collection_name)
    end

    local allPhotos = nil
    catalog:withReadAccessDo(function()
        allPhotos = targetCollection:getPhotos() or {}
    end)

    local total = #allPhotos

    local results = {}
    local last = math.min(offset + limit, total)
    -- Default true: every existing caller already receives the path.
    local includePath = args.include_path ~= false
    catalog:withReadAccessDo(function()
        for i = offset + 1, last do
            local photo = allPhotos[i]
            table.insert(results, {
                id = photo.localIdentifier,
                path = includePath and photo:getRawMetadata('path') or nil,
                filename = photo:getFormattedMetadata('fileName'),
                rating = photo:getRawMetadata('rating'),
                color_label = PhotoFields.colorLabel(photo),
            })
        end
    end)

    Log.info(string.format("getCollectionPhotos('%s'): %d photo(s), returning %d",
        args.collection_name, total, #results))

    return {
        success = true,
        collection = args.collection_name,
        count = total,
        photos = results,
        returned = #results,
        offset = offset,
        has_more = (offset + #results) < total,
        message = string.format("Collection '%s' has %d photo(s)", args.collection_name, total),
    }
end

-- =====================================================================
-- organize_collection -- rate / flag / label / tag every photo of a collection
-- =====================================================================
--
-- The per-photo tools (set_rating, set_flags, set_color_label, set_keywords)
-- need ids, so organizing an album meant listing and paging it first. This
-- applies the same catalog writes to the collection's whole membership in one
-- transaction, then verifies every field by reading it back.
--
-- The photo list is captured BEFORE the write: a smart collection's
-- membership can change as ratings change, and verifying against the new
-- membership would blame the wrong photos.

local ORGANIZE_COLOR_LABELS = {
    red = "Red",
    yellow = "Yellow",
    green = "Green",
    blue = "Blue",
    purple = "Purple",
}

local MAX_ORGANIZE_PHOTOS = 5000

-- Keyword names currently on a photo, as a set.
local function keywordNames(photo)
    local set = {}
    for _, keyword in ipairs(photo:getRawMetadata('keywords') or {}) do
        set[keyword:getName()] = true
    end
    return set
end

function CollectionsHandler.organizeCollection(args)
    args = args or {}
    if type(args.collection_name) ~= "string" or args.collection_name == "" then
        error("collection_name is required")
    end
    local hasRating = args.rating ~= nil
    local hasFlag = args.flag ~= nil
    local hasLabel = args.color_label ~= nil
    local adds = args.add_keywords
    local removes = args.remove_keywords
    local hasAdds = type(adds) == "table" and #adds > 0
    local hasRemoves = type(removes) == "table" and #removes > 0
    if not (hasRating or hasFlag or hasLabel or hasAdds or hasRemoves) then
        error("give at least one of rating, flag, color_label, add_keywords or remove_keywords")
    end

    if hasRating and (type(args.rating) ~= "number" or args.rating ~= math.floor(args.rating)
        or args.rating < 0 or args.rating > 5) then
        error("rating must be an integer between 0 and 5")
    end

    local pickStatus
    if hasFlag then
        if args.flag == "pick" then pickStatus = 1
        elseif args.flag == "reject" then pickStatus = -1
        elseif args.flag == "none" then pickStatus = 0
        else error("flag must be 'pick', 'reject' or 'none'") end
    end

    local labelValue, expectedLabel
    if hasLabel then
        if args.color_label == "none" then
            labelValue, expectedLabel = nil, "gray"
        else
            labelValue = ORGANIZE_COLOR_LABELS[args.color_label]
            if not labelValue then
                error("color_label must be one of: red, yellow, green, blue, purple, none")
            end
            expectedLabel = labelValue
        end
    end

    for _, list in ipairs({ adds, removes }) do
        if list ~= nil then
            if type(list) ~= "table" then
                error("add_keywords and remove_keywords must be arrays")
            end
            for _, keyword in ipairs(list) do
                if type(keyword) ~= "string" or keyword == "" then
                    error("keywords must be non-empty strings")
                end
            end
        end
    end

    local catalog = LrApplication.activeCatalog()

    local photos = nil
    catalog:withReadAccessDo(function()
        local target = findCollection(catalog, args.collection_name)
        if not target then error("Collection not found: " .. args.collection_name) end
        photos = target:getPhotos() or {}
    end)
    local total = #photos
    if total > MAX_ORGANIZE_PHOTOS then
        error(string.format("The collection has %d photos; at most %d can be organized per call",
            total, MAX_ORGANIZE_PHOTOS))
    end

    local removeSet = {}
    for _, keyword in ipairs(removes or {}) do removeSet[keyword] = true end

    catalog:withWriteAccessDo("Organize Collection", function()
        local keywordObjects = {}
        for _, keyword in ipairs(adds or {}) do
            -- returnExisting=true: an existing keyword is reused, not doubled.
            keywordObjects[#keywordObjects + 1] = catalog:createKeyword(keyword, {}, true, nil, true)
        end

        -- The SDK rejects a literal 0 on rating; nil means "no rating".
        local ratingValue = args.rating
        if ratingValue == 0 then ratingValue = nil end

        for _, photo in ipairs(photos) do
            if hasRating then photo:setRawMetadata('rating', ratingValue) end
            if hasFlag then photo:setRawMetadata('pickStatus', pickStatus) end
            if hasLabel then photo:setRawMetadata('label', labelValue) end
            for _, keyword in ipairs(keywordObjects) do photo:addKeyword(keyword) end
            if next(removeSet) then
                for _, keyword in ipairs(photo:getRawMetadata('keywords') or {}) do
                    if removeSet[keyword:getName()] then photo:removeKeyword(keyword) end
                end
            end
        end
    end)

    -- Verify every requested field on every photo of the captured list.
    local mismatches = {}
    catalog:withReadAccessDo(function()
        for _, photo in ipairs(photos) do
            local bad = {}
            if hasRating then
                if (photo:getRawMetadata('rating') or 0) ~= args.rating then bad[#bad + 1] = "rating" end
            end
            if hasFlag then
                if (photo:getRawMetadata('pickStatus') or 0) ~= pickStatus then bad[#bad + 1] = "flag" end
            end
            if hasLabel then
                local current = photo:getRawMetadata('colorNameForLabel')
                if tostring(current):lower() ~= tostring(expectedLabel):lower() then
                    bad[#bad + 1] = "color_label"
                end
            end
            if hasAdds or hasRemoves then
                local names = keywordNames(photo)
                for _, keyword in ipairs(adds or {}) do
                    if not names[keyword] then bad[#bad + 1] = "add_keywords" break end
                end
                for _, keyword in ipairs(removes or {}) do
                    if names[keyword] then bad[#bad + 1] = "remove_keywords" break end
                end
            end
            if #bad > 0 then mismatches[#mismatches + 1] = { id = photo.localIdentifier, fields = bad } end
        end
    end)

    local verified = total - #mismatches
    Log.info(string.format("organizeCollection('%s'): %d photo(s), %d verified, %d mismatched",
        args.collection_name, total, verified, #mismatches))

    local result = {
        success = #mismatches == 0,
        collection = args.collection_name,
        total = total,
        verified = verified,
        applied = {
            rating = hasRating or nil,
            flag = hasFlag or nil,
            color_label = hasLabel or nil,
            add_keywords = hasAdds or nil,
            remove_keywords = hasRemoves or nil,
        },
        message = string.format("Organized %d of %d photo(s) in '%s'",
            verified, total, args.collection_name),
    }
    if #mismatches > 0 then
        result.mismatches = mismatches
        result.warning = "Lightroom did not keep every change; see mismatches (id + fields)."
    end
    return result
end

-- =====================================================================
-- get_smart_collection / update_smart_collection
-- =====================================================================
--
-- create_smart_collection could only write rules once; there was no way to
-- read them back or change them without deleting the collection. The rules
-- use the same shape as search_photos and create_smart_collection.

local function requireCollectionName(args)
    if type(args.collection_name) ~= "string" or args.collection_name == "" then
        error("collection_name is required")
    end
end

local function requireSmart(catalog, name)
    local target = findCollection(catalog, name)
    if not target then error("Collection not found: " .. name) end
    if not target:isSmartCollection() then error("Not a smart collection: " .. name) end
    return target
end

function CollectionsHandler.getSmartCollection(args)
    args = args or {}
    requireCollectionName(args)

    local catalog = LrApplication.activeCatalog()
    local data
    catalog:withReadAccessDo(function()
        local target = requireSmart(catalog, args.collection_name)
        local searchDesc = target:getSearchDescription() or {}
        data = {
            name = target:getName(),
            combine = CollectionRules.combineOf(searchDesc),
            rules = CollectionRules.toRules(searchDesc),
        }
        -- The count evaluates the rules, and Lightroom's engine can fail on
        -- a stored rule set (e.g., a bad value type). The rules are the point
        -- of this tool, so report the count error instead of losing them.
        local ok, photos = LrTasks.pcall(function() return target:getPhotos() end)
        if ok then
            data.photo_count = #(photos or {})
        else
            data.photo_count_error = tostring(photos)
        end
    end)

    Log.info(string.format("getSmartCollection('%s'): %d rule(s)",
        args.collection_name, #data.rules))
    return { success = true, collection = args.collection_name, smart = data }
end

function CollectionsHandler.updateSmartCollection(args)
    args = args or {}
    requireCollectionName(args)

    local hasName = args.new_name ~= nil
    local hasRules = args.rules ~= nil
    if not hasName and not hasRules then
        error("give new_name and/or rules")
    end
    if hasName and (type(args.new_name) ~= "string" or args.new_name == "") then
        error("new_name must be a non-empty string")
    end
    -- Validate the rules BEFORE opening the write gate.
    local searchDesc = hasRules and CollectionRules.toSearchDesc(args.rules, args.combine) or nil

    local catalog = LrApplication.activeCatalog()
    local updated
    catalog:withWriteAccessDo("Update Smart Collection", function()
        updated = requireSmart(catalog, args.collection_name)
        if hasName then updated:setName(args.new_name) end
        if hasRules then updated:setSearchDescription(searchDesc) end
    end)

    -- Read back from the SAME object: re-finding by name could hit a
    -- same-named collection elsewhere in the tree.
    local verified = {}
    catalog:withReadAccessDo(function()
        local stored = updated:getSearchDescription() or {}
        verified.name = updated:getName()
        verified.combine = CollectionRules.combineOf(stored)
        verified.rules = CollectionRules.toRules(stored)
    end)

    if hasName and verified.name ~= args.new_name then
        error("Lightroom did not rename the collection")
    end

    Log.info(string.format("updateSmartCollection('%s'): name=%s, %d rule(s)",
        args.collection_name, tostring(verified.name), #verified.rules))
    return {
        success = true,
        collection = verified.name,
        verified = verified,
        message = string.format("Updated '%s' (%d rule(s))",
            tostring(verified.name), #verified.rules),
    }
end

return CollectionsHandler
