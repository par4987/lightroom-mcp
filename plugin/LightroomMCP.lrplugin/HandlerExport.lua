local LrApplication = import 'LrApplication'
local LrExportSession = import 'LrExportSession'
local LrFileUtils = import 'LrFileUtils'
local LrPathUtils = import 'LrPathUtils'

local JSON = require 'JSON'
local ExportPresets = require 'ExportPresets'
local PhotoLookup = require 'PhotoLookup'
local Log = require 'Log'

local ExportHandler = {}

-- Lightroom's default collision handling is "ask", which opens a modal
-- ("The following files already exist") and blocks the export task until a
-- human clicks. Over the bridge that hangs the request until the server
-- timeout and queues every later request behind it, so re-exporting the same
-- photo to the same folder wedged the plugin. Never prompt.
local COLLISION_HANDLING = {
    rename = 'rename',
    overwrite = 'overwrite',
    skip = 'skip',
}
local DEFAULT_COLLISION_HANDLING = 'rename'

local EXPORT_FORMATS = {
    jpeg = 'JPEG',
    png = 'PNG',
    tiff = 'TIFF',
    original = 'ORIGINAL',
}

function ExportHandler.exportPhotos(args)
    if not args.photo_ids or #args.photo_ids == 0 then
        error("photo_ids is required")
    end

    if not args.destination then
        error("destination is required")
    end

    -- Lightroom does not create the destination folder: exporting into a path
    -- that does not exist fails with a message in the UI's language, which
    -- cost the skill a round trip every time it exported to its own temp dir.
    -- Create it here and fail with a path we control when we cannot.
    local createdDirectory = false
    if LrFileUtils.exists(args.destination) ~= "directory" then
        -- The SDK function is createAllDirectories (SDK 1.3+). The
        -- mkdirAllDirectories name does not exist and fails at runtime with
        -- "attempt to call a nil value" (measured on LrC 15.x). It reports
        -- failures through its return values (made, detail) rather than by
        -- raising, so keep the pcall for a nil/throwing implementation AND
        -- read them back; exists() is the ground truth either way.
        local ok, made, detail = pcall(LrFileUtils.createAllDirectories, args.destination)
        if ok and made and LrFileUtils.exists(args.destination) == "directory" then
            createdDirectory = true
        else
            error("Destination folder does not exist and could not be created: "
                .. tostring(args.destination)
                .. (ok and "" or (" (" .. tostring(detail or made) .. ")")))
        end
    end

    local catalog = LrApplication.activeCatalog()

    -- Resolve photos under read access, then RELEASE the lock before
    -- exporting. doExportOnCurrentTask() can run for minutes on a large
    -- batch; holding catalog read access for that whole span blocks every
    -- other handler (list_collections, get_selected_photos, ...) and on
    -- macOS wedged the bridge until a manual restart (issue #128).
    -- LrExportSession acquires its own catalog access during rendering, so
    -- the lock is only needed for the lookup itself.
    local photosToExport = {}
    catalog:withReadAccessDo(function()
        local resolved = PhotoLookup.resolveMany(catalog, args.photo_ids)
        for _, entry in ipairs(resolved) do
            if entry.photo then
                table.insert(photosToExport, entry.photo)
            end
        end
    end)

    if #photosToExport == 0 then
        error("No photos found to export")
    end

    -- A saved export preset supplies defaults; explicit arguments win.
    local presetSettings, presetTitle
    if args.preset_name ~= nil then
        if type(args.preset_name) ~= "string" or args.preset_name == "" then
            error("preset_name must be a non-empty string")
        end
        local matches = {}
        for _, preset in ipairs(ExportPresets.list(args.preset_folder)) do
            if preset.title and preset.title:lower() == args.preset_name:lower() then
                matches[#matches + 1] = preset
            end
        end
        if #matches == 0 then
            error("Export preset not found: " .. args.preset_name
                .. " (list_export_presets shows the saved names)")
        end
        if #matches > 1 then
            error("Export preset name is ambiguous: " .. args.preset_name .. " (use preset_folder)")
        end
        if not matches[1].usable then
            error("That export preset cannot write to disk: " .. tostring(matches[1].unusable_reason))
        end
        presetTitle = matches[1].title
        presetSettings = ExportPresets.readSettings(matches[1].file) or {}
    end

    -- destinationType=specificFolder makes LR honour
    -- LR_export_destinationPathPrefix; sourceFolder ignores it and
    -- writes next to the original. LR_format is set in the
    -- format-specific block below.
    local collisionHandling = args.on_existing
        or (presetSettings and presetSettings.collisionHandling)
        or DEFAULT_COLLISION_HANDLING
    -- A PRESET's "ask" opens a modal that would hang the bridge: never
    -- prompt. An explicit on_existing="ask" is still rejected below, because
    -- that one is the caller's mistake and deserves an error.
    if args.on_existing == nil and collisionHandling == "ask" then
        collisionHandling = "rename"
    end
    if not COLLISION_HANDLING[collisionHandling] then
        error("on_existing must be one of: rename, overwrite, skip")
    end

    local exportSettings = {
        LR_export_destinationType = 'specificFolder',
        LR_export_destinationPathPrefix = args.destination,
        LR_export_useSubfolder = (presetSettings and presetSettings.export_useSubfolder == true) or false,
        LR_jpeg_quality = args.quality
            or (presetSettings and tonumber(presetSettings.jpeg_quality))
            or 90,
        LR_collisionHandling = COLLISION_HANDLING[collisionHandling],
    }

    -- Set dimensions if specified
    if args.width or args.height then
        exportSettings.LR_size_doConstrain = true
        exportSettings.LR_size_maxWidth = args.width
        exportSettings.LR_size_maxHeight = args.height
        exportSettings.LR_size_resizeType = 'longEdge'
    elseif presetSettings and presetSettings.jpeg_useLimitSize == true
        and tonumber(presetSettings.jpeg_limitSize) then
        -- The preset's "limit to N pixels" resizes the long edge.
        local limit = tonumber(presetSettings.jpeg_limitSize)
        exportSettings.LR_size_doConstrain = true
        exportSettings.LR_size_resizeType = 'longEdge'
        exportSettings.LR_size_maxWidth = limit
        exportSettings.LR_size_maxHeight = limit
    end

    -- Handle different formats (the preset's format is the default)
    local requestedFormat = args.format
    if requestedFormat == nil and presetSettings and type(presetSettings.format) == "string" then
        requestedFormat = presetSettings.format:lower()
    end
    if requestedFormat ~= nil and type(requestedFormat) ~= "string" then
        error("format must be one of: jpeg, png, tiff, original")
    end

    local formatKey = requestedFormat and requestedFormat:lower() or 'jpeg'
    local resolvedFormat = EXPORT_FORMATS[formatKey]
    if not resolvedFormat then
        error("format must be one of: jpeg, png, tiff, original")
    end

    exportSettings.LR_format = resolvedFormat
    if resolvedFormat == 'JPEG' then
        exportSettings.LR_export_colorSpace = 'sRGB'
    elseif resolvedFormat == 'TIFF' then
        exportSettings.LR_tiff_compressionMethod = 'compressionMethod_LZW'
    end
    if presetSettings and type(presetSettings.export_colorSpace) == "string"
        and presetSettings.export_colorSpace ~= "" then
        exportSettings.LR_export_colorSpace = presetSettings.export_colorSpace
    end

    -- Watermarking: the export dialog's Watermarking section binds a table
    -- with watermarkEnabled + watermarkSelection (preset name, as listed by
    -- the list_watermarks tool). Watermarking is only applied to JPEG/PNG/
    -- TIFF exports, never to 'original'.
    if args.watermark then
        if type(args.watermark) ~= "string" or args.watermark == "" then
            error("watermark must be the name of a watermark preset")
        end
        if resolvedFormat == 'ORIGINAL' then
            error("watermark cannot be applied when exporting the original format")
        end
        exportSettings.watermarking = {
            watermarkEnabled = true,
            watermarkSelection = args.watermark,
        }
    end

    -- Create export session
    local exportSession = LrExportSession {
        photosToExport = photosToExport,
        exportSettings = exportSettings,
    }

    -- Execute export (outside the read-access block above)
    exportSession:doExportOnCurrentTask()
    local exportedCount = #photosToExport

    Log.info(string.format("Exported %d photos to: %s", exportedCount, args.destination))

    local result = {
        success = true,
        exported = exportedCount,
        destination = args.destination,
        created_directory = createdDirectory,
        message = string.format("Exported %d photos to %s", exportedCount, args.destination)
    }
    if createdDirectory then
        result.message = result.message .. " (destination folder created)"
    end
    if args.watermark then
        result.watermark = args.watermark
        result.message = result.message .. string.format(" with watermark '%s'", args.watermark)
    end
    if presetTitle then
        result.preset = presetTitle
        result.message = result.message .. string.format(" using preset '%s'", presetTitle)
    end

    return result
end

-- =====================================================================
-- list_export_presets -- what is saved on disk, so a preset name can be
-- explained (and so a failed export lookup is diagnosable)
-- =====================================================================

function ExportHandler.listExportPresets(args)
    args = args or {}
    if args.folder ~= nil and (type(args.folder) ~= "string" or args.folder:match("^%s*$")) then
        error("folder must be a non-empty string")
    end
    local presets, diagnostics = ExportPresets.list(args.folder)
    Log.info(string.format("listExportPresets: %d preset(s), root=%s, files=%s",
        #presets, tostring(diagnostics and diagnostics.root),
        tostring(diagnostics and diagnostics.files)))
    local result = {
        presets = presets,
        count = #presets,
    }
    if #presets == 0 then
        result.diagnostics = diagnostics
        result.message = "No export preset was listed; the diagnostics show where the plug-in looked."
    end
    return result
end

-- =====================================================================
-- export_photo_metadata -- metadata of many photos to one JSON file
-- =====================================================================
--
-- Cheaper than one get_photo_metadata round trip per photo when the point is
-- to hand a whole selection to an agent or a spreadsheet. Develop settings are
-- deliberately left out (they can be huge); use get_develop_settings for those.

local MAX_METADATA_EXPORT = 1000

local function expandHome(path)
    if path:sub(1, 1) == "~" then
        return LrPathUtils.getStandardFilePath("home") .. path:sub(2)
    end
    return path
end

local function nonEmpty(fields)
    local out = {}
    for key, value in pairs(fields) do
        if value ~= nil and value ~= "" then out[key] = value end
    end
    if next(out) == nil then return nil end
    return out
end

local function keywordPath(keyword)
    local parts = {}
    local current = keyword
    while current do
        table.insert(parts, 1, current:getName())
        current = current:getParent()
    end
    return table.concat(parts, "|")
end

function ExportHandler.exportPhotoMetadata(args)
    args = args or {}
    local destination = args.destination
    if type(destination) ~= "string" or not destination:lower():match("%.json$") then
        error("destination is required and must end in .json")
    end
    destination = expandHome(destination)
    if LrFileUtils.exists(destination) and args.overwrite ~= true then
        error("destination already exists; pass overwrite=true to replace it: " .. destination)
    end

    local catalog = LrApplication.activeCatalog()
    local ids = args.photo_ids
    if ids == nil then
        -- The selection is a UI read that yields: outside any access gate.
        local selected = catalog:getTargetPhotos() or {}
        if #selected == 0 then selected = catalog:getAllPhotos() or {} end
        ids = {}
        for i, photo in ipairs(selected) do ids[i] = tostring(photo.localIdentifier) end
    end
    if type(ids) ~= "table" or #ids == 0 then
        error("photo_ids is required (or make a selection)")
    end
    if #ids > MAX_METADATA_EXPORT then
        error("photo_ids must contain at most " .. MAX_METADATA_EXPORT .. " photos")
    end

    local records, missing = {}, {}
    catalog:withReadAccessDo(function()
        for _, entry in ipairs(PhotoLookup.resolveMany(catalog, ids)) do
            local photo = entry.photo
            if not photo then
                missing[#missing + 1] = tostring(entry.id)
            else
                local keywords, keywordPaths = {}, {}
                for _, keyword in ipairs(photo:getRawMetadata('keywords') or {}) do
                    keywords[#keywords + 1] = keyword:getName()
                    keywordPaths[#keywordPaths + 1] = keywordPath(keyword)
                end
                local gps = photo:getRawMetadata('gps')
                records[#records + 1] = {
                    id = photo.localIdentifier,
                    path = photo:getRawMetadata('path'),
                    filename = photo:getFormattedMetadata('fileName'),
                    captureTime = photo:getRawMetadata('dateTimeOriginal'),
                    dimensions = photo:getRawMetadata('dimensions'),
                    rating = photo:getRawMetadata('rating'),
                    title = photo:getFormattedMetadata('title'),
                    caption = photo:getFormattedMetadata('caption'),
                    gps = gps and {
                        latitude = gps.latitude,
                        longitude = gps.longitude,
                        altitude = photo:getRawMetadata('gpsAltitude'),
                    } or nil,
                    location = nonEmpty({
                        sublocation = photo:getFormattedMetadata('location'),
                        city = photo:getFormattedMetadata('city'),
                        stateProvince = photo:getFormattedMetadata('stateProvince'),
                        country = photo:getFormattedMetadata('country'),
                        isoCountryCode = photo:getFormattedMetadata('isoCountryCode'),
                    }),
                    keywords = keywords,
                    keywordPaths = keywordPaths,
                }
            end
        end
    end)

    local payload = JSON:encode({
        exported_at = os.time(),
        photos = records,
    })

    local fh, openErr = io.open(destination, "w")
    if not fh then
        error("failed to open destination: " .. tostring(openErr))
    end
    local wrote, writeErr = fh:write(payload)
    local closed, closeErr = fh:close()
    if not wrote then error("failed to write destination: " .. tostring(writeErr)) end
    if not closed then error("failed to flush destination: " .. tostring(closeErr)) end

    -- Report what is on disk, not what we meant to write.
    local bytes = 0
    local verify = io.open(destination, "rb")
    if verify then
        bytes = verify:seek("end") or 0
        verify:close()
    end
    if bytes ~= #payload then
        error(string.format("destination has %d bytes but %d were written", bytes, #payload))
    end

    Log.info(string.format("exportPhotoMetadata: %d photo(s) to %s (%d bytes)",
        #records, destination, bytes))

    return {
        success = true,
        exported = #records,
        destination = destination,
        bytes = bytes,
        missing = missing,
    }
end

return ExportHandler
