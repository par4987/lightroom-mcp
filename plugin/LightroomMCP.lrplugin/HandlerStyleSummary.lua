local LrApplication = import 'LrApplication'

local JSON = require 'JSON'
local Log = require 'Log'

-- summarize_develop_settings: what a photographer's own keepers look like,
-- grouped by camera and ISO band, so an edit can start from evidence instead
-- of a guess ("my 5-star D850 shots at ISO 800 sit around +0.35 EV").
--
-- Adapted from the upstream Automaat/lightroom-mcp HandlerStyleSummary, with
-- two changes this codebase needs:
--   * findPhotos() runs OUTSIDE withReadAccessDo. It is an async catalog
--     search that yields, and inside the read gate on Windows it deadlocks
--     (issue #124, same root cause as #134).
--   * Metadata is read per photo instead of through batchGet*: cheaper to
--     mock and identical for the few hundred photos this ever scans.

local Handler = {}

local MAX_SETTINGS_PER_GROUP = 5900

local function integer(value, fallback, name, minimum, maximum)
    if value == nil then return fallback end
    if type(value) ~= "number" or value ~= value or value % 1 ~= 0
        or value < minimum or value > maximum then
        error(name .. " must be an integer from " .. minimum .. " to " .. maximum, 0)
    end
    return value
end

local function bucket(iso)
    if type(iso) ~= "number" or iso ~= iso or iso <= 0 or iso == math.huge then return "unknown" end
    if iso <= 400 then return "1-400" end
    if iso <= 1600 then return "401-1600" end
    if iso <= 6400 then return "1601-6400" end
    return "6401+"
end

-- Which Develop keys describe the scene rather than the photographer's choice?
-- Crop and perspective depend on framing, and Temperature/Tint are white
-- balance (already excluded upstream): summarising them would mix geometry
-- with style.
local function isStyleSetting(key, value)
    if type(key) ~= "string" or type(value) ~= "number" then return false end
    if key:match("^Crop") or key:match("^Perspective") then return false end
    if key == "Temperature" or key == "Tint" then return false end
    if value ~= value or value == math.huge or value == -math.huge then return false end
    return true
end

-- Median/min/max per key, dropping all-zero keys and any key that would push
-- the group over the size limit. The encoder is the real measure of size, so
-- the check is done on the encoded group, not on an estimate.
local function summarize(group)
    local values = group.values
    group.values = nil
    group.settings = {}
    group.settings_omitted = 0
    if #JSON:encode(group) > MAX_SETTINGS_PER_GROUP then
        error("Camera model exceeds the summary size limit", 0)
    end
    local keys = {}
    for key in pairs(values) do keys[#keys + 1] = key end
    table.sort(keys)
    for _, key in ipairs(keys) do
        local list = values[key]
        table.sort(list)
        local count = #list
        local low, high = list[1], list[count]
        if low ~= 0 or high ~= 0 then
            local middle = math.floor((count + 1) / 2)
            local median = list[middle]
            if count % 2 == 0 then median = median / 2 + list[middle + 1] / 2 end
            group.settings[key] = { median = median, min = low, max = high, count = count }
            if #JSON:encode(group) > MAX_SETTINGS_PER_GROUP then
                group.settings[key] = nil
                group.settings_omitted = group.settings_omitted + 1
            end
        end
    end
    return group
end

function Handler.summarize(args)
    args = args or {}
    local minRating = integer(args.min_rating, 4, "min_rating", 0, 5)
    local maximum = integer(args.max_photos, 200, "max_photos", 1, 200)
    if args.exported_only ~= nil and type(args.exported_only) ~= "boolean" then
        error("exported_only must be a boolean", 0)
    end

    local catalog = LrApplication.activeCatalog()

    -- Outside any access gate on purpose: findPhotos yields (issue #124).
    local candidates = catalog:findPhotos({ searchDesc = {
        combine = "intersect", { criteria = "rating", operation = ">=", value = minRating },
    } })

    local selected = candidates
    local exportedUnknown = 0
    if args.exported_only then
        selected = {}
        for _, photo in ipairs(candidates) do
            -- isExported exists since LrC 13.3. If this build does not know
            -- the key, keep the photo rather than silently dropping it from a
            -- read-only summary, and say so in the result.
            local ok, exported = pcall(function() return photo:getRawMetadata('isExported') end)
            if not ok then
                exportedUnknown = exportedUnknown + 1
                selected[#selected + 1] = photo
            elseif exported == true then
                selected[#selected + 1] = photo
            end
        end
    end

    local matched = #selected
    local page = {}
    for index = 1, math.min(maximum, matched) do page[index] = selected[index] end

    local groups, byCamera = {}, {}
    catalog:withReadAccessDo(function()
        for _, photo in ipairs(page) do
            local camera = photo:getFormattedMetadata('cameraModel')
            if type(camera) ~= "string" or camera == "" then camera = "unknown" end
            local iso = bucket(photo:getRawMetadata('isoSpeedRating'))
            byCamera[camera] = byCamera[camera] or {}
            local group = byCamera[camera][iso]
            if not group then
                group = { camera_model = camera, iso_bucket = iso, count = 0, values = {} }
                byCamera[camera][iso] = group
                groups[#groups + 1] = group
            end
            group.count = group.count + 1
            for key, value in pairs(photo:getDevelopSettings()) do
                if isStyleSetting(key, value) then
                    local list = group.values[key] or {}
                    group.values[key] = list
                    list[#list + 1] = value
                end
            end
        end
    end)

    table.sort(groups, function(a, b)
        if a.camera_model == b.camera_model then return a.iso_bucket < b.iso_bucket end
        return a.camera_model < b.camera_model
    end)
    for _, group in ipairs(groups) do summarize(group) end

    Log.info(string.format("summarizeDevelopSettings: %d scanned, %d matched, %d group(s)",
        #page, matched, #groups))

    local result = {
        groups = groups,
        scanned = #page,
        matched = matched,
        truncated = matched > #page,
        min_rating = minRating,
        exported_only = args.exported_only == true,
    }
    if exportedUnknown > 0 then
        result.exported_check_unavailable = exportedUnknown
    end
    return result
end

return Handler
