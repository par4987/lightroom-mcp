local LrApplication = import 'LrApplication'
local LrApplicationView = import 'LrApplicationView'
local LrSelection = import 'LrSelection'
local LrTasks = import 'LrTasks'
local LrPathUtils = import 'LrPathUtils'
local LrFileUtils = import 'LrFileUtils'

local PhotoLookup = require 'PhotoLookup'
local PhotoFields = require 'PhotoFields'
local CollectionRules = require 'CollectionRules'
local Log = require 'Log'

local OrganizationHandler = {}
local MAX_KEYWORDS_PER_REQUEST = 1000

local function validateKeywordLimit(keywords, fieldName)
    if keywords and #keywords > MAX_KEYWORDS_PER_REQUEST then
        error(fieldName .. " must contain at most " .. MAX_KEYWORDS_PER_REQUEST .. " keywords")
    end
end

function OrganizationHandler.setKeywords(args)
    if not args.photo_ids or #args.photo_ids == 0 then
        error("photo_ids is required")
    end
    validateKeywordLimit(args.add_keywords, "add_keywords")
    validateKeywordLimit(args.remove_keywords, "remove_keywords")

    -- Neither list means there is nothing to do; reporting "Updated keywords
    -- for 1 photos" for that claimed work that never happened.
    local hasAdds = args.add_keywords ~= nil and args.add_keywords[1] ~= nil
    local hasRemoves = args.remove_keywords ~= nil and args.remove_keywords[1] ~= nil
    if not hasAdds and not hasRemoves then
        error("add_keywords or remove_keywords is required")
    end

    local catalog = LrApplication.activeCatalog()
    local updatedCount = 0

    local addKeywordNames = {}
    local addSet = {}
    if args.add_keywords then
        for _, kw in ipairs(args.add_keywords) do
            if not addSet[kw] then
                addSet[kw] = true
                table.insert(addKeywordNames, kw)
            end
        end
    end

    local removeSet = {}
    if args.remove_keywords then
        for _, kw in ipairs(args.remove_keywords) do
            removeSet[kw] = true
        end
    end

    catalog:withWriteAccessDo("Set Keywords", function()
        -- createKeyword is not idempotent within one write transaction.
        local keywordObjs = {}
        for _, kw in ipairs(addKeywordNames) do
            table.insert(keywordObjs, catalog:createKeyword(kw, {}, true, nil, true))
        end

        local resolved = PhotoLookup.resolveMany(catalog, args.photo_ids)
        for _, entry in ipairs(resolved) do
            local photo = entry.photo
            if photo then
                for _, kwObj in ipairs(keywordObjs) do
                    photo:addKeyword(kwObj)
                end

                if next(removeSet) then
                    local existingKeywords = photo:getRawMetadata('keywords')
                    if existingKeywords then
                        for _, kw in ipairs(existingKeywords) do
                            if removeSet[kw:getName()] then
                                photo:removeKeyword(kw)
                            end
                        end
                    end
                end

                updatedCount = updatedCount + 1
            end
        end
    end)

    Log.info(string.format("Updated keywords for %d photos", updatedCount))

    return {
        success = true,
        updated = updatedCount,
        message = string.format("Updated keywords for %d photos", updatedCount)
    }
end

function OrganizationHandler.setRating(args)
    if not args.photo_ids or #args.photo_ids == 0 then
        error("photo_ids is required")
    end

    if not args.rating then
        error("rating is required")
    end

    -- Comparing a string to a number raised a raw Lua type error that leaked
    -- the handler's file and line to the client.
    if type(args.rating) ~= "number" then
        error("rating must be a number between 0 and 5")
    end

    if args.rating < 0 or args.rating > 5 then
        error("rating must be between 0 and 5")
    end

    local catalog = LrApplication.activeCatalog()
    local updatedCount = 0
    local missingIds = {}
    local missingCount = 0

    -- LrSDK rejects literal 0 on the rating field; nil means "no rating".
    local ratingValue = args.rating
    if ratingValue == 0 then ratingValue = nil end

    catalog:withWriteAccessDo("Set Rating", function()
        local resolved = PhotoLookup.resolveMany(catalog, args.photo_ids)
        for _, entry in ipairs(resolved) do
            if entry.photo then
                entry.photo:setRawMetadata('rating', ratingValue)
                updatedCount = updatedCount + 1
            else
                missingCount = missingCount + 1
                missingIds[missingCount] = tostring(entry.id)
            end
        end
    end)

    Log.info(string.format("Set rating to %d for %d photos", args.rating, updatedCount))

    return {
        success = true,
        updated = updatedCount,
        rating = args.rating,
        missing = missingIds,
        message = string.format("Set rating to %d for %d photos (%d ids not found)",
            args.rating, updatedCount, missingCount)
    }
end

function OrganizationHandler.setFlags(args)
    if not args.photo_ids or #args.photo_ids == 0 then
        error("photo_ids is required")
    end

    local flag = args.flag
    if flag ~= "pick" and flag ~= "reject" and flag ~= "none" then
        error("flag must be 'pick', 'reject' or 'none'")
    end

    local catalog = LrApplication.activeCatalog()

    -- LrSelection commands behave like the main-menu commands: they act on
    -- the UI selection (grid view: all selected; loupe: active photo only).
    -- We therefore select the target photos first, run the command, then
    -- verify per photo via pickStatus. Yields to the UI thread, so the
    -- selection must stay OUTSIDE any catalog access gate (issues #134/#124).
    local photos = {}
    catalog:withReadAccessDo(function()
        local resolved = PhotoLookup.resolveMany(catalog, args.photo_ids)
        for _, entry in ipairs(resolved) do
            if entry.photo then
                table.insert(photos, entry.photo)
            end
        end
    end)

    if #photos == 0 then
        error("No photos matched photo_ids")
    end

    local command = (flag == "pick" and LrSelection.flagAsPick)
        or (flag == "reject" and LrSelection.flagAsReject)
        or LrSelection.removeFlag

    local function pickValueOf(photo)
        return photo:getRawMetadata('pickStatus')
    end

    local function applyCommandToSelection(target)
        catalog:setSelectedPhotos(target[1], target)
        command()
    end

    local function flagMatches(photo)
        local status = pickValueOf(photo)
        if flag == "pick" then return status == 1 end
        if flag == "reject" then return status == -1 end
        return status == 0 or status == nil
    end

    -- First pass: whole batch as one selection (fast path; works when the
    -- photos are visible in the current view source, e.g. All Photographs).
    pcall(applyCommandToSelection, photos)

    -- Verify and retry photo-by-photo where the batch command did not take
    -- (hidden photos, view-source mismatch, loupe view applying to the
    -- active photo only).
    local updated = 0
    local retried = 0
    local failed = {}
    for _, photo in ipairs(photos) do
        if not flagMatches(photo) then
            retried = retried + 1
            pcall(applyCommandToSelection, { photo })
        end
        if flagMatches(photo) then
            updated = updated + 1
        else
            table.insert(failed, tostring(photo.localIdentifier))
        end
    end

    Log.info(string.format("Set flag '%s' on %d/%d photos (%d single retries)",
        flag, updated, #photos, retried))

    local result = {
        success = #failed == 0,
        updated = updated,
        requested = #photos,
        single_retries = retried,
        missing = {},
        message = string.format("Set flag '%s' on %d of %d photos", flag, updated, #photos),
    }
    if #failed > 0 then
        result.missing = failed
        result.message = result.message
            .. ". Photos not updated: " .. table.concat(failed, ", ")
            .. ". Switch Lightroom to a source containing them (e.g. All Photographs) and retry."
    end
    return result
end

-- =====================================================================
-- Color labels
-- =====================================================================
--
-- Labels are stored as plain text via setRawMetadata('label', ...). The
-- five standard UI colors map to their capitalized names; matching against
-- the catalog's label set is done by Lightroom itself on read-back (a
-- custom label set can rename them, hence the case-insensitive compare).

local COLOR_LABELS = {
    red = "Red",
    yellow = "Yellow",
    green = "Green",
    blue = "Blue",
    purple = "Purple",
}

function OrganizationHandler.setColorLabel(args)
    if not args.photo_ids or #args.photo_ids == 0 then
        error("photo_ids is required")
    end

    local label = args.label
    if label == nil then
        error("label is required")
    end

    local labelValue = nil
    if label ~= "none" then
        labelValue = COLOR_LABELS[label]
        if not labelValue then
            error("label must be one of: red, yellow, green, blue, purple, none")
        end
    end

    local catalog = LrApplication.activeCatalog()

    catalog:withWriteAccessDo("Set Color Label", function()
        local resolved = PhotoLookup.resolveMany(catalog, args.photo_ids)
        for _, entry in ipairs(resolved) do
            if entry.photo then
                -- nil clears the label, exactly like the rating handler.
                entry.photo:setRawMetadata('label', labelValue)
            end
        end
    end)

    -- Verify per photo by reading back: 'none' expects an empty label, the
    -- colors compare case-insensitively to tolerate label-set variations.
    local updatedCount = 0
    local mismatchIds = {}
    local mismatchCount = 0

    catalog:withReadAccessDo(function()
        local resolved = PhotoLookup.resolveMany(catalog, args.photo_ids)
        for _, entry in ipairs(resolved) do
            local photo = entry.photo
            if photo then
                -- PhotoFields handles both traps: the write key ('label')
                -- cannot be read back, and an unlabelled photo reads as
                -- "gray", not nil. Comparing against nil here reported every
                -- successful CLEAR as a mismatch.
                local current = PhotoFields.colorLabel(photo)
                local matches
                if label == "none" then
                    matches = current == PhotoFields.NO_LABEL
                else
                    matches = current:lower() == labelValue:lower()
                end
                if matches then
                    updatedCount = updatedCount + 1
                else
                    mismatchCount = mismatchCount + 1
                    table.insert(mismatchIds, tostring(photo.localIdentifier))
                end
            end
        end
    end)

    Log.info(string.format("Set color label '%s' on %d photos", label, updatedCount))

    local result = {
        success = mismatchCount == 0,
        label = label,
        updated = updatedCount,
        mismatching = mismatchIds,
        message = string.format("Set color label '%s' on %d photos (%d mismatched after write)",
            label, updatedCount, mismatchCount),
    }
    if mismatchCount > 0 then
        result.message = result.message
            .. ". Photos not verified: " .. table.concat(mismatchIds, ", ")
    end
    return result
end

-- =====================================================================
-- Virtual copies
-- =====================================================================
--
-- photo:createVirtualCopy() was removed from the Lightroom SDK. The
-- supported way is catalog:createVirtualCopies(), which clones the
-- current selection, so we select each source photo first and then ask
-- for the copies. setSelectedPhotos and createVirtualCopies both yield
-- to the UI thread, so they must stay OUTSIDE any catalog write gate
-- (same rule as flag_photo / remove_from_catalog, issues #134/#124).
-- This handler runs inside the LrTasks.startAsyncTask wrapper that
-- dispatchAction already provides.

function OrganizationHandler.createVirtualCopies(args)
    if not args.photo_ids or #args.photo_ids == 0 then
        error("photo_ids is required")
    end

    local count = args.count or 1
    if type(count) ~= "number" or count ~= math.floor(count) or count < 1 or count > 20 then
        error("count must be an integer between 1 and 20")
    end

    local catalog = LrApplication.activeCatalog()
    local created = {}

    local resolved = PhotoLookup.resolveMany(catalog, args.photo_ids)
    for _, entry in ipairs(resolved) do
        local photo = entry.photo
        if photo then
            for _ = 1, count do
                -- createVirtualCopies() clones the current selection and
                -- then selects the copies, so re-select the source photo
                -- on every iteration or we would copy the copies.
                catalog:setSelectedPhotos(photo, { photo })
                local copies = catalog:createVirtualCopies()
                if copies and #copies > 0 then
                    local newPhoto = copies[1]
                    table.insert(created, {
                        source_id = photo.localIdentifier,
                        id = newPhoto.localIdentifier,
                        path = newPhoto:getRawMetadata('path'),
                        filename = newPhoto:getFormattedMetadata('fileName'),
                    })
                end
            end
        end
    end

    if #created == 0 then
        error("No virtual copies were created (check that photo_ids matched photos)")
    end

    Log.info(string.format("Created %d virtual copies", #created))

    return {
        success = true,
        created = created,
        count = #created,
        message = string.format("Created %d virtual cop%s",
            #created, #created == 1 and "y" or "ies"),
    }
end

-- =====================================================================
-- Smart collections
-- =====================================================================
--
-- catalog:createSmartCollection(name, criteria, targetSet, position) uses
-- the same searchDesc shape as findPhotos: a combine field plus an array
-- of { criteria, operation, value, value2? } rules. Common criteria:
-- keywords, rating, filename, captureTime, copyName, cameraModel, lens,
-- isoSpeedRating, hasAdjustments, text; operations: all/any (containment),
-- ==/</>/>=/in (comparisons), startsWith/endsWith.

local MAX_SMART_COLLECTION_RULES = 20

function OrganizationHandler.createSmartCollection(args)
    local name = args.name
    if type(name) ~= "string" or name == "" then
        error("name is required")
    end
    if #name > 255 then
        error("name must be at most 255 characters")
    end

    -- One shared validator, so create/get/update cannot drift apart.
    local searchDesc = CollectionRules.toSearchDesc(args.rules, args.combine)

    local catalog = LrApplication.activeCatalog()
    local createdCollection = nil
    local createError = nil

    catalog:withWriteAccessDo("Create Smart Collection", function()
        -- LrTasks.pcall, not plain pcall: createSmartCollection yields, and a
        -- C-level pcall frame refuses that ("Yielding is not allowed within a
        -- C or metamethod call", measured live).
        local ok, result = LrTasks.pcall(function()
            return catalog:createSmartCollection(name, searchDesc, nil, true)
        end)
        if ok then
            createdCollection = result
        else
            createError = result
        end
    end)

    if createError ~= nil then
        error("createSmartCollection failed: " .. tostring(createError))
    end
    if not createdCollection then
        error("createSmartCollection returned no collection (duplicate name?)")
    end

    -- Read back the name through the returned collection object, INSIDE a read
    -- gate: collection properties are gated (the same reason list_collections
    -- reads its names there), and an ungated read came back empty live.
    local verifiedName = nil
    catalog:withReadAccessDo(function()
        local ok, name = LrTasks.pcall(function() return createdCollection:getName() end)
        if ok then verifiedName = name end
    end)

    -- #searchDesc counts only the array part; the combine key is not a rule.
    local ruleCount = #CollectionRules.toRules(searchDesc)
    Log.info(string.format("Created smart collection '%s' (%d rule(s))",
        name, ruleCount))

    local result = {
        success = true,
        name = name,
        verified_name = verifiedName,
        rule_count = ruleCount,
        combine = searchDesc.combine,
        message = string.format("Created smart collection '%s' with %d rule(s)",
            name, ruleCount),
    }
    if verifiedName == nil then
        result.warning = "Collection created but its name could not be read back."
    end
    return result
end

-- =====================================================================
-- get_photo_status — flag, rating and color label per photo
-- =====================================================================
--
-- Read-only counterpart of set_flags/set_rating/set_color_label: one
-- round-trip returns all three status fields for a batch. Ported from
-- lightroom-cli getFlag/getRating/getColorLabel (three commands there,
-- one here). pickStatus maps to flag names; label keeps the raw stored
-- text (custom label sets can rename colors, cf. setColorLabel).

local FLAG_NAMES = {
    [1] = "pick",
    [-1] = "reject",
    [0] = "none",
}

function OrganizationHandler.getPhotoStatus(args)
    if not args.photo_ids or #args.photo_ids == 0 then
        error("photo_ids is required")
    end

    local catalog = LrApplication.activeCatalog()

    local results = {}
    local missing = {}

    catalog:withReadAccessDo(function()
        local resolved = PhotoLookup.resolveMany(catalog, args.photo_ids)
        for _, entry in ipairs(resolved) do
            local photo = entry.photo
            if photo then
                local pickStatus = photo:getRawMetadata('pickStatus')
                table.insert(results, {
                    id = photo.localIdentifier,
                    path = photo:getRawMetadata('path'),
                    filename = photo:getFormattedMetadata('fileName'),
                    flag = FLAG_NAMES[pickStatus] or ("unknown (" .. tostring(pickStatus) .. ")"),
                    pick_status = pickStatus,
                    rating = photo:getRawMetadata('rating'),
                    -- RAW Cocoa seconds (a number), not the localized display
                    -- string: culling groups by it. Reading it here costs nothing.
                    capture_time = photo:getRawMetadata('dateTimeOriginal'),
                    color_label = PhotoFields.colorLabel(photo),
                })
            else
                table.insert(missing, tostring(entry.id))
            end
        end
    end)

    if #results == 0 then
        error("No photos matched photo_ids")
    end

    Log.info(string.format("getPhotoStatus: %d photo(s)", #results))

    return {
        success = true,
        photos = results,
        count = #results,
        missing = missing,
        message = string.format("Read status for %d photo(s) (%d ids not found)",
            #results, #missing),
    }
end

-- =====================================================================
-- batch_metadata — IPTC text fields for many photos at once
-- =====================================================================
--
-- setRawMetadata over a whitelisted set of writable IPTC string fields
-- (title, caption, headline, location, city, stateProvince, country,
-- creator, copyright), then a read-back verification pass — nil clears a
-- field exactly like the rating/label handlers. Ported from lightroom-cli
-- batch-metadata/set-metadata.

-- Argument name -> raw SDK metadata key. The accessibility fields are stored
-- under different key names than the tool exposes.
local BATCH_METADATA_FIELDS = {
    title = "title",
    caption = "caption",
    headline = "headline",
    location = "location",
    city = "city",
    stateProvince = "stateProvince",
    country = "country",
    isoCountryCode = "isoCountryCode",
    creator = "creator",
    copyright = "copyright",
    rightsUsageTerms = "rightsUsageTerms",
    creatorUrl = "creatorUrl",
    copyrightInfoUrl = "copyrightInfoUrl",
    altText = "altTextAccessibility",
    extendedDescription = "extDescrAccessibility",
}

local ALLOWED_METADATA_FIELDS = (function()
    local names = {}
    for key in pairs(BATCH_METADATA_FIELDS) do names[#names + 1] = key end
    table.sort(names)
    return table.concat(names, ", ")
end)()

function OrganizationHandler.batchMetadata(args)
    if not args.photo_ids or #args.photo_ids == 0 then
        error("photo_ids is required")
    end

    local metadata = args.metadata
    if type(metadata) ~= "table" then
        error("metadata object is required")
    end

    local fields = {}
    for key, _ in pairs(metadata) do
        if not BATCH_METADATA_FIELDS[key] then
            error("metadata field '" .. tostring(key)
                .. "' is not supported (allowed: " .. ALLOWED_METADATA_FIELDS .. ")")
        end
        if metadata[key] ~= nil and type(metadata[key]) ~= "string" then
            error("metadata field '" .. tostring(key) .. "' must be a string or null")
        end
        table.insert(fields, key)
    end

    if #fields == 0 then
        error("metadata must contain at least one field")
    end
    table.sort(fields)

    local catalog = LrApplication.activeCatalog()

    catalog:withWriteAccessDo("Batch Metadata", function()
        local resolved = PhotoLookup.resolveMany(catalog, args.photo_ids)
        for _, entry in ipairs(resolved) do
            if entry.photo then
                for _, key in ipairs(fields) do
                    entry.photo:setRawMetadata(BATCH_METADATA_FIELDS[key], metadata[key])
                end
            end
        end
    end)

    -- Verify by reading every field back; a mismatch is reported honestly
    -- rather than failing the whole batch (per-photo, like setColorLabel).
    local updatedCount = 0
    local mismatches = {}
    local unsupported = {}

    catalog:withReadAccessDo(function()
        local resolved = PhotoLookup.resolveMany(catalog, args.photo_ids)
        for _, entry in ipairs(resolved) do
            local photo = entry.photo
            if photo then
                local badFields = {}
                for _, key in ipairs(fields) do
                    -- A key this Lightroom does not know THROWS on read (the
                    -- accessibility fields before 13.2, for instance): that is
                    -- "cannot verify", not a mismatch.
                    local ok, current = pcall(function()
                        return photo:getRawMetadata(BATCH_METADATA_FIELDS[key])
                    end)
                    if not ok then
                        unsupported[key] = true
                    else
                        local expected = metadata[key]
                        local matches
                        if expected == nil then
                            matches = current == nil or current == ""
                        else
                            matches = current == expected
                        end
                        if not matches then
                            table.insert(badFields, key)
                        end
                    end
                end
                if #badFields == 0 then
                    updatedCount = updatedCount + 1
                else
                    table.insert(mismatches, {
                        id = photo.localIdentifier,
                        fields = badFields,
                    })
                end
            end
        end
    end)

    Log.info(string.format("batchMetadata: %d photo(s) verified", updatedCount))

    local result = {
        success = #mismatches == 0,
        updated = updatedCount,
        fields = fields,
        mismatching = mismatches,
        message = string.format("Set %d metadata field(s) on %d photo(s) (%d mismatched after write)",
            #fields, updatedCount, #mismatches),
    }
    if #mismatches > 0 then
        result.message = result.message
            .. ". Check the 'mismatching' entries — the write may be pending or the field unsupported."
    end

    local unsupportedFields = {}
    for key in pairs(unsupported) do unsupportedFields[#unsupportedFields + 1] = key end
    if #unsupportedFields > 0 then
        table.sort(unsupportedFields)
        result.unsupported = unsupportedFields
        result.message = result.message .. ". Not verifiable on this Lightroom: "
            .. table.concat(unsupportedFields, ", ")
    end
    return result
end

-- =====================================================================
-- auto_keyword -- keywords derived from each photo's own metadata
-- =====================================================================
--
-- The values are the photo's own facts (capture date, camera, lens, city,
-- country), so re-running it is safe: createKeyword with returnExisting=true
-- reuses the node and addKeyword is a no-op for an existing assignment.

local AUTO_KEYWORD_SOURCES = { date = true, camera = true, lens = true, location = true }

-- Raw dateTimeOriginal is Cocoa seconds (Lightroom epoch). LrDate is imported
-- lazily so catalog-only specs do not need a mock for it.
local function dateKeyword(raw)
    if type(raw) == "number" then
        local imported, LrDate = pcall(import, 'LrDate')
        if imported and LrDate then
            -- The SDK names it timestampToComponents; timeToComponents was a
            -- guess that does not exist, which silently dropped the date.
            local converter = LrDate.timestampToComponents or LrDate.timeToComponents
            if type(converter) == "function" then
                -- It returns several values (year, month, day, hour, ...),
                -- not a table: assigning it to one variable kept only the year.
                local ok, year, month, day = pcall(converter, raw)
                if ok and type(year) == "number" then
                    return string.format("%04d-%02d-%02d", year, month or 1, day or 1)
                end
            end
        end
        return nil
    end
    -- Some formats (and specs) hand a string instead.
    local y, m, d = tostring(raw):match("(%d%d%d%d)[-/:](%d%d)[-/:](%d%d)")
    if y then return string.format("%s-%s-%s", y, m, d) end
    return nil
end

function OrganizationHandler.autoKeyword(args)
    args = args or {}
    if not args.photo_ids or #args.photo_ids == 0 then
        error("photo_ids is required")
    end

    local sources = args.sources or { "date", "camera" }
    if type(sources) ~= "table" or #sources == 0 then
        error("sources must be a non-empty array")
    end
    for _, source in ipairs(sources) do
        if not AUTO_KEYWORD_SOURCES[source] then
            error("sources must contain only: date, camera, lens, location")
        end
    end
    local wanted = {}
    for _, source in ipairs(sources) do wanted[source] = true end

    local parentName = args.parent
    if parentName ~= nil and (type(parentName) ~= "string" or parentName == "") then
        error("parent must be a non-empty string")
    end
    if args.dry_run ~= nil and type(args.dry_run) ~= "boolean" then
        error("dry_run must be a boolean")
    end

    local catalog = LrApplication.activeCatalog()
    local planned, missing = {}, {}

    catalog:withReadAccessDo(function()
        for _, entry in ipairs(PhotoLookup.resolveMany(catalog, args.photo_ids)) do
            local photo = entry.photo
            if not photo then
                missing[#missing + 1] = tostring(entry.id)
            else
                local keywords, skipped = {}, {}
                if wanted.date then
                    local keyword = dateKeyword(photo:getRawMetadata('dateTimeOriginal'))
                    if keyword then keywords[#keywords + 1] = keyword else skipped[#skipped + 1] = "date" end
                end
                if wanted.camera then
                    local camera = photo:getFormattedMetadata('cameraModel')
                    if type(camera) == "string" and camera ~= "" then keywords[#keywords + 1] = camera
                    else skipped[#skipped + 1] = "camera" end
                end
                if wanted.lens then
                    local lens = photo:getFormattedMetadata('lens')
                    if type(lens) == "string" and lens ~= "" then keywords[#keywords + 1] = lens
                    else skipped[#skipped + 1] = "lens" end
                end
                if wanted.location then
                    local city = photo:getFormattedMetadata('city')
                    local country = photo:getFormattedMetadata('country')
                    local any = false
                    if type(city) == "string" and city ~= "" then keywords[#keywords + 1] = city; any = true end
                    if type(country) == "string" and country ~= "" then keywords[#keywords + 1] = country; any = true end
                    if not any then skipped[#skipped + 1] = "location" end
                end
                planned[#planned + 1] = {
                    photo = photo,
                    id = tostring(entry.id),
                    keywords = keywords,
                    -- Why a requested source produced nothing (e.g. a localized
                    -- date string the parser will not guess at).
                    skipped = (#skipped > 0) and skipped or nil,
                }
            end
        end
    end)

    if args.dry_run == true then
        return {
            success = true,
            dry_run = true,
            planned = planned,
            missing = missing,
            parent = parentName,
        }
    end

    local added = 0
    catalog:withWriteAccessDo("Auto Keyword", function()
        local parent = nil
        if parentName then
            parent = catalog:createKeyword(parentName, {}, true, nil, true)
        end
        local objects = {}
        for _, entry in ipairs(planned) do
            for _, name in ipairs(entry.keywords) do
                local full = (parentName and (parentName .. "|") or "") .. name
                if not objects[full] then
                    objects[full] = catalog:createKeyword(name, {}, true, parent, true)
                end
                entry.photo:addKeyword(objects[full])
                added = added + 1
            end
        end
    end)

    -- Verify per photo: every planned keyword must read back.
    local updated, mismatches = 0, {}
    catalog:withReadAccessDo(function()
        for _, entry in ipairs(planned) do
            local present = {}
            for _, keyword in ipairs(entry.photo:getRawMetadata('keywords') or {}) do
                present[keyword:getName()] = true
            end
            local missingKeywords = {}
            for _, name in ipairs(entry.keywords) do
                if not present[name] then missingKeywords[#missingKeywords + 1] = name end
            end
            if #missingKeywords == 0 then updated = updated + 1
            else mismatches[#mismatches + 1] = { id = entry.id, keywords = missingKeywords } end
        end
    end)

    Log.info(string.format("autoKeyword: %d photo(s), %d keyword assignment(s)", updated, added))
    return {
        success = #mismatches == 0,
        updated = updated,
        keywords_added = added,
        parent = parentName,
        missing = missing,
        mismatching = #mismatches > 0 and mismatches or nil,
        message = string.format("Tagged %d photo(s) with %d keyword assignment(s)",
            updated, added),
    }
end

-- =====================================================================
-- rotate_photo — 90-degree rotation, batch
-- =====================================================================
--
-- photo:rotateLeft()/rotateRight() inside one write gate; the rotation
-- is applied to the stored orientation, so previews/exports pick it up.
-- Ported from lightroom-cli rotateLeft/rotateRight (one tool here).

function OrganizationHandler.rotatePhoto(args)
    if not args.photo_ids or #args.photo_ids == 0 then
        error("photo_ids is required")
    end

    local direction = args.direction or "right"
    if direction ~= "left" and direction ~= "right" then
        error("direction must be 'left' or 'right'")
    end

    local catalog = LrApplication.activeCatalog()

    local updatedCount = 0
    local missing = {}

    catalog:withWriteAccessDo("Rotate Photos", function()
        local resolved = PhotoLookup.resolveMany(catalog, args.photo_ids)
        for _, entry in ipairs(resolved) do
            if entry.photo then
                if direction == "left" then
                    entry.photo:rotateLeft()
                else
                    entry.photo:rotateRight()
                end
                updatedCount = updatedCount + 1
            else
                table.insert(missing, tostring(entry.id))
            end
        end
    end)

    if updatedCount == 0 then
        error("No photos matched photo_ids")
    end

    Log.info(string.format("Rotated %d photo(s) %s", updatedCount, direction))

    return {
        success = true,
        updated = updatedCount,
        direction = direction,
        missing = missing,
        message = string.format("Rotated %d photo(s) %s (%d ids not found)",
            updatedCount, direction, #missing),
    }
end

-- =====================================================================
-- remove_from_catalog — destructive, confirm-gated
-- =====================================================================
--
-- The Lightroom SDK has NO catalog:removePhoto: it cannot remove a photo
-- from the catalog programmatically (verified against the official SDK
-- reference). The only programmatic path is to ask Lightroom itself: select
-- the photos, send Delete, and confirm the "Remove from catalog" dialog.
-- Same SendKeys + result-file protocol as HandlerAI.sendNativeDenoiseKeys.
-- Windows-only; on a locked session the foreground gate fails honestly with
-- 'window-not-foreground' rather than send keys to the wrong window.
-- Activation details matter: AppActivate("Lightroom") by TITLE fails even
-- with the window visible and enabled, so the helper activates by PID after
-- a synthetic keystroke earns the focus-change right, then verifies the
-- foreground before sending anything. Key findings: 'g' switches to Library
-- Grid view and puts keyboard focus in the grid (a SDK selection alone does
-- not move the focus, so the key lands on whatever panel had it). In the
-- grid, plain Backspace is "Remove Selected Photo" and opens the Confirmar
-- dialog whose default button is "Remove from Lightroom" (catalog only;
-- the file on disk is kept). Ctrl+Backspace is a DIFFERENT command,
-- "Delete Rejected Photos", which acts on photos flagged Rejected rather
-- than on the selection - wrong tool for this job.
-- Destructive and hard to undo, so the tool contract demands confirm=true
-- and the handler re-checks it. Verification: the ids must no longer resolve.

-- The keystrokes that drive Lightroom's own "Remove Selected Photo". These are
-- spliced into the PowerShell helper below, and live at module level instead of
-- buried in the script string so HandlerOrganization_spec can lock them: sending
-- the wrong key here is silent, and destructive to the wrong photos.
--
-- 'g'            Library Grid view. An SDK selection does NOT move keyboard
--                focus, so without this the removal key lands on whatever panel
--                had it and does nothing.
-- '{BACKSPACE}'  "Remove Selected Photo" - opens the Confirmar dialog whose
--                focused default button is "Remove from Lightroom" (catalog
--                only; the file on disk survives).
-- '~'            Enter, confirming that default button.
--
-- Deliberately NOT Ctrl+Backspace: that is a DIFFERENT command, "Delete Rejected
-- Photos", which acts on photos flagged Rejected rather than on the selection.
-- It would remove photos the caller never asked for (regression shipped as
-- c33857e, caught by a live E2E, fixed in 50590cd).
OrganizationHandler.REMOVE_KEYS = {
    "    $shell.SendKeys('g')",
    "    Start-Sleep -Milliseconds 500",
    "    $shell.SendKeys('{BACKSPACE}')",
    "    Start-Sleep -Milliseconds $KeyDelay",
    "    $shell.SendKeys('~')",
}

-- Returns { ok = true } or { ok = false, error = "..." }.
local function sendRemoveKeys(photoCount)
    if WIN_ENV == nil and MAC_ENV == nil then
        -- Test environment (busted): no OS to automate. Report failure so the
        -- caller's honest path reports it instead of pretending removal worked.
        return { ok = false, error = "no OS automation in this environment (test)" }
    end
    if not WIN_ENV then
        return { ok = false, error = "remove_from_catalog is Windows-only" }
    end

    local tempDir = LrPathUtils.getStandardFilePath("temp")
    local scriptPath = LrPathUtils.child(tempDir, "lightroom-mcp-remove.ps1")
    local resultPath = LrPathUtils.child(tempDir, "lightroom-mcp-remove.result")

    pcall(function() LrFileUtils.delete(resultPath) end)

    -- Activation findings (verified live against Lightroom Classic on Windows):
    -- AppActivate("Lightroom") by TITLE returns False even with the window
    -- visible, enabled and unminimized; AppActivate by PID works, but only
    -- after a synthetic keystroke, which earns the focus-change right the OS
    -- otherwise denies a background process. The foreground is then verified
    -- before any removal key is sent, so keys never go to the wrong window.
    -- Key findings: 'g' switches to Library Grid view and puts keyboard focus
    -- in the grid (a SDK selection alone does not move the focus, so the key
    -- hits whatever panel had it). In the grid, plain Backspace is "Remove
    -- Selected Photo" and opens the Confirmar dialog whose default button is
    -- "Remove from Lightroom" (catalog only; the file on disk is kept).
    -- Ctrl+Backspace is a DIFFERENT command, "Delete Rejected Photos", which
    -- acts on photos flagged Rejected rather than on the selection - it
    -- would remove the wrong photos, so it must NOT be used here.
    local script = table.concat({
        "param(",
        "    [string]$ResultPath,",
        "    [int]$KeyDelay",
        ")",
        "Add-Type -AssemblyName System.Windows.Forms",
        "Add-Type @\"",
        "using System;",
        "using System.Runtime.InteropServices;",
        "public class LrWinFocus {",
        "    [DllImport(\"user32.dll\")] public static extern IntPtr GetForegroundWindow();",
        "    [DllImport(\"user32.dll\")] public static extern uint GetWindowThreadProcessId(IntPtr h, out uint pid);",
        "}",
        "\"@",
        "$shell = New-Object -ComObject WScript.Shell",
        "$status = 'error: unknown'",
        "try {",
        "    $proc = Get-Process -Name Lightroom -ErrorAction Stop | Where-Object { $_.MainWindowHandle -ne 0 } | Select-Object -First 1",
        "    if (-not $proc) { $status = 'no-window'; $status | Out-File -FilePath $ResultPath -Encoding ascii; exit 2 }",
        "    [System.Windows.Forms.SendKeys]::SendWait('{ESC}')",
        "    Start-Sleep -Milliseconds 200",
        "    $activated = $shell.AppActivate($proc.Id)",
        "    if (-not $activated) { $status = 'activate-failed'; $status | Out-File -FilePath $ResultPath -Encoding ascii; exit 2 }",
        "    Start-Sleep -Milliseconds 400",
        "    $fg = [LrWinFocus]::GetForegroundWindow()",
        "    $fgPid = 0",
        "    [void][LrWinFocus]::GetWindowThreadProcessId($fg, [ref]$fgPid)",
        "    if ($fgPid -ne $proc.Id) { $status = 'window-not-foreground (Lightroom could not be brought to the front - the session may be locked)'; $status | Out-File -FilePath $ResultPath -Encoding ascii; exit 2 }",
    }, "\r\n")
        .. "\r\n" .. table.concat(OrganizationHandler.REMOVE_KEYS, "\r\n") .. "\r\n" .. table.concat({
        "    $status = 'keys-sent'",
        "} catch {",
        "    $status = 'error: ' + $_.Exception.Message",
        "}",
        "$status | Out-File -FilePath $ResultPath -Encoding ascii",
    }, "\r\n")

    local fh, openErr = io.open(scriptPath, "w")
    if not fh then
        return { ok = false, error = "failed to write helper script: " .. tostring(openErr) }
    end
    fh:write(script)
    fh:close()

    local command = 'powershell -NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File "'
        .. scriptPath
        .. '" -ResultPath "' .. resultPath
        .. '" -KeyDelay ' .. tostring(600)
    -- LrTasks.pcall, NOT pcall. LrTasks.execute yields internally and plain
    -- pcall is a C function, so the yield is refused: "Yielding is not allowed
    -- within a C or metamethod call". The helper then never wrote its result
    -- file and remove_from_catalog reported failure - even though the keys had
    -- already gone out and the photos WERE removed. LrTasks.pcall is the SDK
    -- call that permits a yield inside the protected call.
    local execOk, execResult = LrTasks.pcall(function() return LrTasks.execute(command) end)

    local resultContent = nil
    for _ = 1, 10 do
        local rf = io.open(resultPath, "r")
        if rf then
            resultContent = rf:read("*a") or ""
            rf:close()
            break
        end
        LrTasks.sleep(0.2)
    end

    pcall(function() LrFileUtils.delete(scriptPath) end)
    pcall(function() LrFileUtils.delete(resultPath) end)

    if resultContent == nil then
        return {
            ok = false,
            error = "remove helper produced no result (execute ok="
                .. tostring(execOk) .. ", status " .. tostring(execResult) .. ")",
        }
    end

    resultContent = resultContent:gsub("^%s+", ""):gsub("%s+$", "")
    if resultContent == "keys-sent" then
        return { ok = true }
    end
    if resultContent == "activate-failed" or resultContent == "no-window" then
        return {
            ok = false,
            error = "could not activate the Lightroom window - keep Lightroom in the foreground",
        }
    end
    return { ok = false, error = "remove helper failed: " .. resultContent }
end

-- Lightroom drops a selection while a large source (All Photographs) is still
-- loading, so selection is retried instead of trusted once. Bounded by an
-- attempt counter, not by os.clock: sleep is a no-op in specs and the clock can
-- jump in Lightroom, but the loop still ends.
-- Adapted from the upstream Automaat/lightroom-mcp handler, which retries for
-- 30 s at 2 s intervals; our removal mechanism stays the SendKeys helper above.
local REMOVE_SELECT_TIMEOUT_SECONDS = 30
local REMOVE_SELECT_RETRY_SECONDS = 2
local REMOVE_RESTORE_TIMEOUT_SECONDS = 10
local REMOVE_POLL_SECONDS = 0.2

-- The active photo AND the whole selection must match, exactly. A partial
-- selection is dangerous here: the removal key would act on fewer photos than
-- the caller asked for (or on a different one).
local function sameSelection(catalog, photos)
    if catalog:getTargetPhoto() ~= photos[1] then return false end
    local expected = {}
    for _, photo in ipairs(photos) do expected[photo] = true end
    local actual = catalog:getTargetPhotos() or {}
    if #actual ~= #photos then return false end
    for _, photo in ipairs(actual) do
        if not expected[photo] then return false end
        expected[photo] = nil
    end
    return next(expected) == nil
end

local function retryUntil(done, action, timeoutSeconds, intervalSeconds)
    local elapsed = 0
    while elapsed <= timeoutSeconds do
        if done() then return true end
        action()
        if done() then return true end
        if elapsed + intervalSeconds > timeoutSeconds then break end
        LrTasks.sleep(intervalSeconds)
        elapsed = elapsed + intervalSeconds
    end
    return done()
end

local function selectExactly(catalog, photos)
    return retryUntil(
        function() return sameSelection(catalog, photos) end,
        function() catalog:setSelectedPhotos(photos[1], photos) end,
        REMOVE_SELECT_TIMEOUT_SECONDS, REMOVE_SELECT_RETRY_SECONDS)
end

-- Keep the user's current source when it already shows every requested photo.
-- `getPhotos(true)` covers folders (including subfolders) and collections; the
-- All Photographs sentinel needs no querying at all.
local function sourcesCoverPhotos(catalog, sources, photos)
    if type(sources) ~= "table" or #sources == 0 then return false end
    local wanted = {}
    for _, photo in ipairs(photos) do wanted[photo] = true end
    local found = 0
    for _, source in ipairs(sources) do
        if source == catalog.kAllPhotos then return true end
        local ok, sourcePhotos = LrTasks.pcall(function() return source:getPhotos(true) end)
        if not ok or type(sourcePhotos) ~= "table" then return false end
        for _, photo in ipairs(sourcePhotos) do
            if wanted[photo] then
                wanted[photo] = nil
                found = found + 1
                if found == #photos then return true end
            end
        end
    end
    return false
end

-- Conservative local equivalent of upstream PhotoSources.foldersOrAll: use the
-- documented 'path' raw metadata (the SDK does not document a 'folder' object
-- key) and resolve each parent through the catalog. A missing/unmounted folder
-- is rejected rather than activated, because Lightroom then opens a modal
-- alert that blocks the plugin. Returns nil when the folders cannot be
-- determined with confidence; the caller then leaves the sources untouched.
local function foldersForPhotos(catalog, photos)
    local folders, seen = {}, {}
    for _, photo in ipairs(photos) do
        local ok, path = LrTasks.pcall(function() return photo:getRawMetadata('path') end)
        if not ok or type(path) ~= "string" then return nil end
        local parent = LrPathUtils.parent(path)
        if type(parent) ~= "string" then return nil end
        if not seen[parent] then
            local existsOk, kind = LrTasks.pcall(LrFileUtils.exists, parent)
            if not existsOk or kind ~= "directory" then return nil end
            local foundOk, folder = LrTasks.pcall(function()
                return catalog:getFolderByPath(parent)
            end)
            if not foundOk or not folder then return nil end
            seen[parent] = true
            folders[#folders + 1] = folder
        end
    end
    return folders
end

local function sourcesForPhotos(catalog, currentSources, photos)
    if sourcesCoverPhotos(catalog, currentSources, photos) then
        return currentSources, false
    end
    local folders = foldersForPhotos(catalog, photos)
    if folders then return folders, true end
    if catalog.kAllPhotos then return { catalog.kAllPhotos }, true end
    -- Cannot resolve a safe source: do NOT change the user's sources. The 'g'
    -- key sent by the helper still puts the grid in focus.
    return nil, false
end

-- Re-resolve by local identifier so only photos still in the catalog are
-- selected again after the removal.
local function survivingSelection(catalog, selection)
    if #selection == 0 then return {} end
    local ids = {}
    for _, photo in ipairs(selection) do table.insert(ids, tostring(photo.localIdentifier)) end
    local survivorsById = {}
    catalog:withReadAccessDo(function()
        for _, entry in ipairs(PhotoLookup.resolveMany(catalog, ids)) do
            if entry.photo then survivorsById[tostring(entry.id)] = entry.photo end
        end
    end)
    local ordered = {}
    for _, photo in ipairs(selection) do
        local survivor = survivorsById[tostring(photo.localIdentifier)]
        if survivor then table.insert(ordered, survivor) end
    end
    return ordered
end

local function restoreView(catalog, view)
    catalog:setActiveSources(view.sources)
    local survivors = survivingSelection(catalog, view.selection or {})
    if #survivors > 0 then
        local active = survivors[1]
        for _, photo in ipairs(survivors) do
            if view.active and tostring(photo.localIdentifier) == tostring(view.active.localIdentifier) then
                active = photo
            end
        end
        local ordered = { active }
        for _, photo in ipairs(survivors) do
            if photo ~= active then table.insert(ordered, photo) end
        end
        if not selectExactly(catalog, ordered) then
            error("Lightroom did not restore the surviving selection")
        end
    else
        -- Nothing survived, so there is no selection to put back: an empty
        -- selection is the absence of state, and after a removal Lightroom
        -- re-selects photos on its own. Forcing it empty measured unreliable
        -- (10 s of retries still ended with a non-empty target), so it is not
        -- treated as a restoration failure -- the warning it produced was
        -- noise on every removal with an empty prior selection.
        if type(LrSelection.selectNone) == "function" then
            pcall(LrSelection.selectNone)
        end
    end
    LrApplicationView.switchToModule(view.module)
end

function OrganizationHandler.removeFromCatalog(args)
    if not args.photo_ids or #args.photo_ids == 0 then
        error("photo_ids is required")
    end

    if args.confirm ~= true then
        error("remove_from_catalog is destructive: pass confirm=true to proceed "
            .. "(files on disk are kept; only the catalog entries are removed)")
    end

    local catalog = LrApplication.activeCatalog()

    -- Resolve first, outside any write gate, and bail if nothing matched so we
    -- never send keys to Lightroom for a no-op.
    --
    -- Two safety rules, both about removing MORE than the caller meant:
    --   * a path shared by a master and its virtual copies is ambiguous
    --     (resolveMany would silently pick one), so it is refused and the
    --     caller is asked for numeric ids;
    --   * the same photo can arrive twice (once by id, once by path), so the
    --     selection list is deduplicated.
    local photos = {}
    local duplicates = 0
    catalog:withReadAccessDo(function()
        local pathCounts = {}
        for _, p in ipairs(catalog:getAllPhotos()) do
            local path = p:getRawMetadata('path')
            if path ~= nil then pathCounts[path] = (pathCounts[path] or 0) + 1 end
        end
        for _, id in ipairs(args.photo_ids) do
            if type(id) == "string" and pathCounts[id] ~= nil and pathCounts[id] > 1 then
                error(string.format(
                    "photo id '%s' is a path shared by %d photos (a master and its copies): "
                        .. "use the numeric photo ids so exactly one is removed", id, pathCounts[id]), 0)
            end
        end

        local seen = {}
        for _, entry in ipairs(PhotoLookup.resolveMany(catalog, args.photo_ids)) do
            local photo = entry.photo
            if photo ~= nil then
                if seen[photo] then
                    duplicates = duplicates + 1
                else
                    seen[photo] = true
                    table.insert(photos, photo)
                end
            end
        end
    end)

    if #photos == 0 then
        error("No photos matched photo_ids")
    end

    -- Capture the view BEFORE changing anything so it can be put back whether
    -- the removal succeeds, fails at selection, or fails at the SendKeys gate.
    local captured, viewOrError = LrTasks.pcall(function()
        return {
            module = LrApplicationView.getCurrentModuleName(),
            sources = catalog:getActiveSources(),
            active = catalog:getTargetPhoto(),
            selection = catalog:getTargetPhotos() or {},
        }
    end)
    local view = captured and viewOrError or nil
    if not captured then
        Log.warn("removeFromCatalog: could not capture the current view: " .. tostring(viewOrError))
    end

    -- Everything below may yield (setActiveSources/setSelectedPhotos/execute),
    -- so it must be guarded by LrTasks.pcall, not plain pcall, and stay outside
    -- any catalog access gate (same rule as flag_photo, issues #134/#124).
    local ok, result = LrTasks.pcall(function()
        LrApplicationView.switchToModule("library")
        if type(LrApplicationView.gridView) == "function" then LrApplicationView.gridView() end

        local sources, sourcesChanged = sourcesForPhotos(catalog, view and view.sources, photos)
        if sources then catalog:setActiveSources(sources) end
        Log.info(string.format("removeFromCatalog: selecting %d photo(s) in %s",
            #photos, sourcesChanged and "the photos' folders" or "the current source(s)"))

        if not selectExactly(catalog, photos) then
            error("Lightroom did not select exactly the requested photos; nothing was removed")
        end
        -- Re-check immediately before sending keys: a late UI change must not
        -- turn a targeted removal into a removal of whatever is selected now.
        if LrApplicationView.getCurrentModuleName() ~= "library" or not sameSelection(catalog, photos) then
            error("The selection changed; nothing was removed")
        end

        -- The SDK cannot remove catalog entries; drive Lightroom's own command.
        local sent = sendRemoveKeys(#photos)
        if not sent.ok then
            error("remove_from_catalog could not drive Lightroom: " .. sent.error
                .. ". The photos were NOT removed. Select them in Lightroom and press Delete manually, "
                .. "or retry with Lightroom in the foreground.")
        end

        -- Give the catalog a beat to process the removal before re-resolving.
        LrTasks.sleep(1)

        -- Verify: every id that resolved before must now be gone.
        local stillPresent = {}
        catalog:withReadAccessDo(function()
            local resolved = PhotoLookup.resolveMany(catalog, args.photo_ids)
            for _, entry in ipairs(resolved) do
                if entry.photo then
                    table.insert(stillPresent, tostring(entry.id))
                end
            end
        end)

        Log.info(string.format("removeFromCatalog: %d removed, %d still present",
            #photos - #stillPresent, #stillPresent))

        local outcome = {
            success = #stillPresent == 0,
            requested = #photos,
            still_present = stillPresent,
            message = string.format("Removed %d photo(s) from the catalog",
                #photos - #stillPresent),
        }
        if #stillPresent > 0 then
            outcome.warning = "Some photos are still in the catalog: "
                .. table.concat(stillPresent, ", ")
                .. ". Re-run for those ids."
        end
        return outcome
    end)

    -- Restore after BOTH outcomes. A restoration failure is reported, but it
    -- never overwrites the removal's own result: a successful removal stays a
    -- success with a warning, and a failed removal keeps its original error.
    local restored, restoreError = false, "no view was captured"
    if view then
        restored, restoreError = LrTasks.pcall(restoreView, catalog, view)
    end

    if not ok then
        local message = tostring(result)
        if not restored then
            message = message .. "; could not restore the view: " .. tostring(restoreError)
        end
        error(message, 0)
    end

    result.selection_restored = restored
    if duplicates > 0 then
        result.duplicates_ignored = duplicates
    end
    if not restored then
        local note = "The photos were removed, but the previous module/sources/selection "
            .. "could not be restored: " .. tostring(restoreError)
        result.warning = result.warning and (result.warning .. " " .. note) or note
    end
    return result
end

return OrganizationHandler
