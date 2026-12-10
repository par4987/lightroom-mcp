local LrApplication = import 'LrApplication'

local PhotoLookup = require 'PhotoLookup'
local PhotoFields = require 'PhotoFields'
local Log = require 'Log'

local MetadataHandler = {}

-- Return the group only when it carries at least one value, so empty IPTC
-- sections are omitted from the response (consistent with the gps group)
-- instead of surfacing a table full of empty strings.
local function nonEmptyGroup(fields)
    for _, v in pairs(fields) do
        if v ~= nil and v ~= "" then return fields end
    end
    return nil
end

local function hslDevelopSettings(developSettings)
    return nonEmptyGroup({
        SaturationAdjustmentRed = developSettings.SaturationAdjustmentRed,
        SaturationAdjustmentOrange = developSettings.SaturationAdjustmentOrange,
        SaturationAdjustmentYellow = developSettings.SaturationAdjustmentYellow,
        SaturationAdjustmentGreen = developSettings.SaturationAdjustmentGreen,
        SaturationAdjustmentAqua = developSettings.SaturationAdjustmentAqua,
        SaturationAdjustmentBlue = developSettings.SaturationAdjustmentBlue,
        SaturationAdjustmentPurple = developSettings.SaturationAdjustmentPurple,
        SaturationAdjustmentMagenta = developSettings.SaturationAdjustmentMagenta,
        HueAdjustmentRed = developSettings.HueAdjustmentRed,
        HueAdjustmentOrange = developSettings.HueAdjustmentOrange,
        HueAdjustmentYellow = developSettings.HueAdjustmentYellow,
        HueAdjustmentGreen = developSettings.HueAdjustmentGreen,
        HueAdjustmentAqua = developSettings.HueAdjustmentAqua,
        HueAdjustmentBlue = developSettings.HueAdjustmentBlue,
        HueAdjustmentPurple = developSettings.HueAdjustmentPurple,
        HueAdjustmentMagenta = developSettings.HueAdjustmentMagenta,
        LuminanceAdjustmentRed = developSettings.LuminanceAdjustmentRed,
        LuminanceAdjustmentOrange = developSettings.LuminanceAdjustmentOrange,
        LuminanceAdjustmentYellow = developSettings.LuminanceAdjustmentYellow,
        LuminanceAdjustmentGreen = developSettings.LuminanceAdjustmentGreen,
        LuminanceAdjustmentAqua = developSettings.LuminanceAdjustmentAqua,
        LuminanceAdjustmentBlue = developSettings.LuminanceAdjustmentBlue,
        LuminanceAdjustmentPurple = developSettings.LuminanceAdjustmentPurple,
        LuminanceAdjustmentMagenta = developSettings.LuminanceAdjustmentMagenta,
    })
end

-- The compact Develop summary this tool has always returned (kept as the
-- default so existing callers are unchanged).
local function summarizeDevelopSettings(developSettings)
    return {
        whiteBalance = developSettings.WhiteBalance,
        temperature = developSettings.Temperature,
        tint = developSettings.Tint,
        exposure = developSettings.Exposure2012,
        contrast = developSettings.Contrast2012,
        highlights = developSettings.Highlights2012,
        shadows = developSettings.Shadows2012,
        whites = developSettings.Whites2012,
        blacks = developSettings.Blacks2012,
        texture = developSettings.Texture,
        clarity = developSettings.Clarity2012,
        dehaze = developSettings.Dehaze,
        vibrance = developSettings.Vibrance,
        saturation = developSettings.Saturation,
        hsl = hslDevelopSettings(developSettings),
        convertToGrayscale = developSettings.ConvertToGrayscale,
        toneCurveName = developSettings.ToneCurveName2012,
        toneCurve = developSettings.ToneCurvePV2012,
        toneCurveRed = developSettings.ToneCurvePV2012Red,
        toneCurveGreen = developSettings.ToneCurvePV2012Green,
        toneCurveBlue = developSettings.ToneCurvePV2012Blue,
        parametricShadows = developSettings.ParametricShadows,
        parametricDarks = developSettings.ParametricDarks,
        parametricLights = developSettings.ParametricLights,
        parametricHighlights = developSettings.ParametricHighlights,
    }
end

local SECTION_NAMES = { developSettings = true, masks = true }

-- nil means "not requested": the legacy compact summary is returned. An
-- explicit list (even an empty one) selects exactly those sections.
local function parseSections(value)
    if value == nil then return nil end
    if type(value) ~= "table" then
        error("sections must be an array of 'developSettings' and/or 'masks'")
    end
    local requested = {}
    for _, name in ipairs(value) do
        if not SECTION_NAMES[name] then
            error("sections must contain only 'developSettings' or 'masks'")
        end
        requested[name] = true
    end
    return requested
end

function MetadataHandler.getPhotoMetadata(args)
    if not args.photo_id then
        error("photo_id is required")
    end
    local sections = parseSections(args.sections)

    local catalog = LrApplication.activeCatalog()
    local photoData = nil

    catalog:withReadAccessDo(function()
        local photo = PhotoLookup.resolveOne(catalog, args.photo_id)

        if not photo then
            error("Photo not found: " .. args.photo_id)
        end

        -- Get keywords
        local keywords = {}
        local photoKeywords = photo:getRawMetadata('keywords')
        if photoKeywords then
            for _, kw in ipairs(photoKeywords) do
                table.insert(keywords, kw:getName())
            end
        end

        -- Get develop settings
        local developSettings = photo:getDevelopSettings()

        -- Accessibility fields are SDK 13.2+ and getRawMetadata THROWS on a
        -- key the running Lightroom does not know, which would take the whole
        -- read gate down. pcall each one and omit the group when unsupported
        -- or empty.
        local accessibility
        do
            local altOk, altText = pcall(function() return photo:getRawMetadata('altTextAccessibility') end)
            local descOk, extended = pcall(function() return photo:getRawMetadata('extDescrAccessibility') end)
            accessibility = nonEmptyGroup({
                altText = altOk and altText or nil,
                extendedDescription = descOk and extended or nil,
            })
        end

        -- GPS is a raw {latitude, longitude} table; omit the group when absent
        -- or when present but carrying no coordinates.
        local gps = photo:getRawMetadata('gps')
        local gpsData = nil
        if gps then
            gpsData = nonEmptyGroup({
                latitude = gps.latitude,
                longitude = gps.longitude,
                altitude = photo:getRawMetadata('gpsAltitude'),
            })
        end

        local developSection, masksSection
        if sections == nil then
            developSection = summarizeDevelopSettings(developSettings)
        else
            if sections.developSettings then
                -- Every stored key, grouped by the client; masks have their
                -- own section so the two never mix.
                developSection = {}
                for key, value in pairs(developSettings) do
                    if key ~= "MaskGroupBasedCorrections" then
                        developSection[key] = value
                    end
                end
            end
            if sections.masks then
                local stored = developSettings.MaskGroupBasedCorrections
                if type(stored) ~= "table" then stored = {} end
                masksSection = { count = #stored, corrections = stored }
            end
        end

        photoData = {
            id = photo.localIdentifier,
            path = photo:getRawMetadata('path'),
            filename = photo:getFormattedMetadata('fileName'),
            rating = photo:getRawMetadata('rating'),
            colorLabel = PhotoFields.colorLabel(photo),
            pickStatus = photo:getRawMetadata('pickStatus'),
            keywords = keywords,
            -- Title / caption / headline (IPTC content description).
            title = photo:getFormattedMetadata('title'),
            caption = photo:getFormattedMetadata('caption'),
            headline = photo:getFormattedMetadata('headline'),
            -- EXIF capture data.
            dateTimeOriginal = photo:getFormattedMetadata('dateTimeOriginal'),
            dateTimeDigitized = photo:getFormattedMetadata('dateTimeDigitized'),
            cameraMake = photo:getFormattedMetadata('cameraMake'),
            cameraModel = photo:getFormattedMetadata('cameraModel'),
            cameraSerialNumber = photo:getFormattedMetadata('cameraSerialNumber'),
            lens = photo:getFormattedMetadata('lens'),
            isoSpeedRating = photo:getFormattedMetadata('isoSpeedRating'),
            focalLength = photo:getFormattedMetadata('focalLength'),
            focalLength35mm = photo:getFormattedMetadata('focalLength35mm'),
            aperture = photo:getFormattedMetadata('aperture'),
            shutterSpeed = photo:getFormattedMetadata('shutterSpeed'),
            exposureBias = photo:getFormattedMetadata('exposureBias'),
            exposureProgram = photo:getFormattedMetadata('exposureProgram'),
            meteringMode = photo:getFormattedMetadata('meteringMode'),
            flash = photo:getFormattedMetadata('flash'),
            dimensions = photo:getFormattedMetadata('dimensions'),
            fileSize = photo:getFormattedMetadata('fileSize'),
            fileFormat = photo:getRawMetadata('fileFormat'),
            artist = photo:getFormattedMetadata('artist'),
            software = photo:getFormattedMetadata('software'),
            gps = gpsData,
            -- IPTC location ("Sublocation" is the SDK `location` field).
            location = nonEmptyGroup({
                sublocation = photo:getFormattedMetadata('location'),
                city = photo:getFormattedMetadata('city'),
                stateProvince = photo:getFormattedMetadata('stateProvince'),
                country = photo:getFormattedMetadata('country'),
                isoCountryCode = photo:getFormattedMetadata('isoCountryCode'),
            }),
            copyright = nonEmptyGroup({
                creator = photo:getFormattedMetadata('creator'),
                notice = photo:getFormattedMetadata('copyright'),
                status = photo:getFormattedMetadata('copyrightState'),
                rightsUsageTerms = photo:getFormattedMetadata('rightsUsageTerms'),
            }),
            accessibility = accessibility,
            developSettings = developSection,
            masks = masksSection,
        }
    end)

    Log.info("Retrieved metadata for photo: " .. args.photo_id)

    return photoData
end

-- =====================================================================
-- set_gps / set_location — focused writers for the get_photo_metadata groups
-- =====================================================================
--
-- batch_metadata covers IPTC text in one call; these two exist because GPS
-- goes through its own raw-metadata keys, and because a caller reading
-- get_photo_metadata should be able to write back the exact field names it
-- saw. Like batch_metadata, both verify by reading every field back.

local MIN_ALTITUDE, MAX_ALTITUDE = -20000, 100000

local LOCATION_FIELDS = {
    { arg = "sublocation", key = "location" },
    { arg = "city", key = "city" },
    { arg = "state_province", key = "stateProvince" },
    { arg = "country", key = "country" },
    { arg = "iso_country_code", key = "isoCountryCode" },
}

local function requireCoordinate(value, name, bound)
    if type(value) ~= "number" or value ~= value
        or value < -bound or value > bound then
        error(string.format("%s must be a number between -%d and %d", name, bound, bound))
    end
end

local function verifyFields(catalog, ids, fields)
    local verified, mismatches = 0, {}
    catalog:withReadAccessDo(function()
        for _, entry in ipairs(PhotoLookup.resolveMany(catalog, ids)) do
            local photo = entry.photo
            if photo then
                local bad = {}
                for _, field in ipairs(fields) do
                    local current = photo:getRawMetadata(field.key)
                    local expected = field.value
                    local matches
                    if field.key == "gps" then
                        local gps = current or {}
                        matches = gps.latitude == expected.latitude
                            and gps.longitude == expected.longitude
                    elseif expected == nil then
                        matches = current == nil or current == ""
                    else
                        matches = current == expected
                    end
                    if not matches then bad[#bad + 1] = field.key end
                end
                if #bad == 0 then verified = verified + 1
                else mismatches[#mismatches + 1] = { id = photo.localIdentifier, fields = bad } end
            end
        end
    end)
    return verified, mismatches
end

function MetadataHandler.setGps(args)
    args = args or {}
    if not args.photo_ids or #args.photo_ids == 0 then
        error("photo_ids is required")
    end
    requireCoordinate(args.latitude, "latitude", 90)
    requireCoordinate(args.longitude, "longitude", 180)
    if args.altitude ~= nil and (type(args.altitude) ~= "number" or args.altitude ~= args.altitude
        or args.altitude < MIN_ALTITUDE or args.altitude > MAX_ALTITUDE) then
        error(string.format("altitude must be a number between %d and %d (metres)",
            MIN_ALTITUDE, MAX_ALTITUDE))
    end
    if args.clear_altitude ~= nil and type(args.clear_altitude) ~= "boolean" then
        error("clear_altitude must be a boolean")
    end
    local clearAltitude = args.clear_altitude == true
    if clearAltitude and args.altitude ~= nil then
        error("altitude and clear_altitude cannot be used together")
    end

    local catalog = LrApplication.activeCatalog()
    local updated, missing = 0, {}
    catalog:withWriteAccessDo("Set GPS", function()
        for _, entry in ipairs(PhotoLookup.resolveMany(catalog, args.photo_ids)) do
            if entry.photo then
                entry.photo:setRawMetadata('gps', {
                    latitude = args.latitude,
                    longitude = args.longitude,
                })
                if args.altitude ~= nil then
                    entry.photo:setRawMetadata('gpsAltitude', args.altitude)
                elseif clearAltitude then
                    entry.photo:setRawMetadata('gpsAltitude', nil)
                end
                updated = updated + 1
            else
                missing[#missing + 1] = tostring(entry.id)
            end
        end
    end)

    local fields = { { key = "gps", value = { latitude = args.latitude, longitude = args.longitude } } }
    local verified, mismatches = verifyFields(catalog, args.photo_ids, fields)
    Log.info(string.format("setGps: %d updated, %d verified for %s, %s",
        updated, verified, tostring(args.latitude), tostring(args.longitude)))

    return {
        success = true,
        updated = updated,
        verified = verified,
        missing = missing,
        mismatches = #mismatches > 0 and mismatches or nil,
    }
end

function MetadataHandler.setLocation(args)
    args = args or {}
    if not args.photo_ids or #args.photo_ids == 0 then
        error("photo_ids is required")
    end

    local changes, names = {}, {}
    for _, field in ipairs(LOCATION_FIELDS) do
        local value = args[field.arg]
        if value ~= nil then
            if type(value) ~= "string" then
                error(field.arg .. " must be a string")
            end
            -- An empty string clears the field; Lightroom stores nil as "nil".
            changes[#changes + 1] = { key = field.key, value = value }
            names[#names + 1] = field.arg
        end
    end
    if #changes == 0 then
        error("give at least one of sublocation, city, state_province, country, iso_country_code")
    end

    local catalog = LrApplication.activeCatalog()
    local updated, missing = 0, {}
    catalog:withWriteAccessDo("Set Location", function()
        for _, entry in ipairs(PhotoLookup.resolveMany(catalog, args.photo_ids)) do
            if entry.photo then
                for _, change in ipairs(changes) do
                    entry.photo:setRawMetadata(change.key, change.value)
                end
                updated = updated + 1
            else
                missing[#missing + 1] = tostring(entry.id)
            end
        end
    end)

    local verified, mismatches = verifyFields(catalog, args.photo_ids, changes)
    Log.info(string.format("setLocation (%s) for %d photos, %d verified",
        table.concat(names, ", "), updated, verified))

    return {
        success = true,
        updated = updated,
        verified = verified,
        fields = names,
        missing = missing,
        mismatches = #mismatches > 0 and mismatches or nil,
    }
end

return MetadataHandler
