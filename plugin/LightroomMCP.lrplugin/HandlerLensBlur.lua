local LrApplication = import 'LrApplication'
local LrApplicationView = import 'LrApplicationView'
local LrDevelopController = import 'LrDevelopController'
local LrTasks = import 'LrTasks'

local PhotoLookup = require 'PhotoLookup'
local Log = require 'Log'

-- Lens Blur is a Develop-module UI tool: its controls live in
-- LrDevelopController and its depth map is computed by Lightroom when it is
-- switched on. This handler therefore activates the photo in Develop and puts
-- the module and selection back afterwards.
--
-- A first port (boolean true, like the upstream) measured as a no-op on
-- LrC 16.0.1: setValue returned and nothing was stored. varunkumar's port
-- passes numeric 1/0 instead (inside a write gate, which this codebase
-- measured as rejected -- so the gate is not kept here). This version uses
-- the numeric form plus our read-back check, so a silently ignored value is
-- reported instead of claimed as applied.

local Handler = {}

local SLIDERS = {
    { key = 'amount', parameter = 'LensBlurAmount', stored = 'BlurAmount' },
    { key = 'cat_eye', parameter = 'LensBlurCatEye', stored = 'CatEyeAmount' },
    { key = 'highlights_boost', parameter = 'LensBlurHighlightsBoost', stored = 'HighlightsBoost' },
}
local BOKEH = { Circle = true, SoapBubble = true, Blade = true, Ring = true, Anamorphic = true }

local SELECT_TIMEOUT_SECONDS = 10
local POLL_SECONDS = 0.2
local SAVE_TIMEOUT_SECONDS = 10

local function sdk(fn, ...)
    local ok, value = LrTasks.pcall(fn, ...)
    if not ok then error(tostring(value), 0) end
    return value
end

local function finite(value)
    return type(value) == 'number' and value == value and math.abs(value) < math.huge
end

local function close(left, right)
    return finite(left) and finite(right) and math.abs(left - right) <= 0.001
end

local function waitFor(predicate, timeoutSeconds)
    local waited = 0
    while waited < timeoutSeconds do
        if predicate() then return true end
        LrTasks.sleep(POLL_SECONDS)
        waited = waited + POLL_SECONDS
    end
    return predicate()
end

local function requireApi()
    local version = LrApplication.versionTable()
    if version.major < 13 or (version.major == 13 and version.minor < 3) then
        error('Lens Blur needs Lightroom Classic 13.3 or later')
    end
    for _, name in ipairs({ 'getValue', 'setValue', 'getRange',
        'getSelectedLensBlurBokeh', 'setLensBlurBokeh' }) do
        if type(LrDevelopController[name]) ~= 'function' then
            error('Lens Blur needs Lightroom Classic 13.3 or later: missing ' .. name)
        end
    end
end

local function target(args)
    requireApi()
    local id = args.photo_id
    if (type(id) ~= 'string' or not id:find('%S')) and not finite(id) then
        error('photo_id is required')
    end
    local catalog = LrApplication.activeCatalog()
    local photo = PhotoLookup.resolveOne(catalog, id)
    if not photo then error('Photo not found: ' .. tostring(id)) end
    return catalog, photo
end

-- Activate the photo in Develop for the duration of `fn`, then put the
-- module and the selection back. Selection yields, so it stays outside any
-- catalog access gate.
local function withPhoto(catalog, photo, fn)
    local previousModule = LrApplicationView.getCurrentModuleName()
    local previousActive = catalog:getTargetPhoto()
    local previousSelection = catalog:getTargetPhotos() or {}

    local ok, result = LrTasks.pcall(function()
        LrApplicationView.switchToModule('develop')
        if not waitFor(function()
            catalog:setSelectedPhotos(photo, { photo })
            return catalog:getTargetPhoto() == photo
        end, SELECT_TIMEOUT_SECONDS) then
            error('Lightroom did not select the photo in Develop')
        end
        return fn()
    end)

    LrTasks.pcall(function()
        if previousModule ~= nil then LrApplicationView.switchToModule(previousModule) end
        if previousActive ~= nil then
            catalog:setSelectedPhotos(previousActive, previousSelection)
        end
    end)

    if not ok then error(result, 0) end
    return result
end

local function assertActive(catalog, photo)
    if catalog:getTargetPhoto() ~= photo then
        error('Another photo became active; Lens Blur stopped')
    end
end

local function requireProcess()
    if type(LrDevelopController.getProcessVersion) ~= 'function' then return end
    local version = sdk(LrDevelopController.getProcessVersion)
    local number = type(version) == 'string' and tonumber(version:match('^Version (%d+)$'))
    if number and number < 3 then
        error('Lens Blur needs Process Version 3 or later; this photo uses ' .. tostring(version))
    end
end

-- "x near far y": Lightroom stores the focal band with outer falloff.
local function focalRange(value)
    if type(value) ~= 'string' then return nil end
    local points = {}
    for token in value:gmatch('%S+') do
        local number = tonumber(token)
        if not finite(number) then return nil end
        points[#points + 1] = number
    end
    if #points ~= 4 then return nil end
    return { near = points[2], far = points[3] }
end

local function stored(photo)
    return sdk(function() return photo:getDevelopSettings().LensBlur or {} end)
end

-- The Lens Blur controls only exist once their panel has been shown: the
-- controller exposes revealPanel('lensBlurPanel') for exactly that, and a
-- setValue without it measured as a silent no-op. Optional, since it is a
-- newer API than the rest.
local function revealLensBlur()
    if type(LrDevelopController.revealPanel) == 'function' then
        LrTasks.pcall(LrDevelopController.revealPanel, 'lensBlurPanel')
        LrTasks.sleep(0.5)
    end
end

local function read(catalog, photo)
    assertActive(catalog, photo)
    revealLensBlur()
    local active = sdk(LrDevelopController.getValue, 'LensBlurActive')
    local result = { active = (active == true or active == 1), unavailable = {} }
    for _, slider in ipairs(SLIDERS) do
        result[slider.key] = sdk(LrDevelopController.getValue, slider.parameter)
        if result[slider.key] == nil then result.unavailable[#result.unavailable + 1] = slider.key end
    end
    result.focal_range_raw = sdk(LrDevelopController.getValue, 'LensBlurFocalRange')
    result.focal_range = focalRange(result.focal_range_raw)
    result.bokeh = sdk(LrDevelopController.getSelectedLensBlurBokeh)
    if not result.focal_range then result.unavailable[#result.unavailable + 1] = 'focal_range' end
    if not result.bokeh then result.unavailable[#result.unavailable + 1] = 'bokeh' end
    return result
end

local function range(parameter, value, label)
    local ok, low, high = LrTasks.pcall(LrDevelopController.getRange, parameter)
    if not ok or not finite(low) or not finite(high) or low > high then
        error('Lightroom did not report a valid range for ' .. label .. '; nothing was written')
    end
    if not finite(value) or value < low or value > high then
        error(string.format('%s must be within Lightroom range %s to %s; nothing was written',
            label, tostring(low), tostring(high)))
    end
end

local function validate(args)
    local changed = args.active ~= nil or args.bokeh ~= nil or args.focal_range ~= nil
    if args.active ~= nil and type(args.active) ~= 'boolean' then error('active must be a boolean') end
    if args.bokeh ~= nil and not BOKEH[args.bokeh] then error('Unknown Lens Blur bokeh style') end
    for _, slider in ipairs(SLIDERS) do
        local value = args[slider.key]
        if value ~= nil then
            changed = true
            range(slider.parameter, value, slider.key)
        end
    end
    if args.focal_range ~= nil then
        local focal = args.focal_range
        if type(focal) ~= 'table' or not finite(focal.near) or not finite(focal.far)
            or focal.near < 0 or focal.far > 100 or focal.near > focal.far then
            error('focal_range needs near <= far within 0 to 100; nothing was written')
        end
        changed = true
        range('LensBlurFocalRange', focal.near, 'focal_range.near')
        range('LensBlurFocalRange', focal.far, 'focal_range.far')
    end
    if not changed then error('Provide at least one Lens Blur value') end
end

function Handler.get(args)
    args = args or {}
    local catalog, photo = target(args)
    return withPhoto(catalog, photo, function()
        requireProcess()
        local result = read(catalog, photo)
        result.photo_id = tostring(photo.localIdentifier)
        return result
    end)
end

function Handler.set(args)
    args = args or {}
    local catalog, photo = target(args)
    return withPhoto(catalog, photo, function()
        requireProcess()
        validate(args)

        local adjustments = args.bokeh ~= nil or args.focal_range ~= nil
        for _, slider in ipairs(SLIDERS) do
            adjustments = adjustments or args[slider.key] ~= nil
        end

        -- Bare calls, no write gate: LrDevelopController commands manage
        -- their own catalog transaction, and nesting one inside our gate is
        -- rejected by Lightroom (measured before for reset_develop).
        -- The one thing taken from varunkumar's port is the NUMERIC 1/0 --
        -- the boolean form measured as a silent no-op here.
        assertActive(catalog, photo)
        revealLensBlur()
        if adjustments or args.active == true then
            LrDevelopController.setValue('LensBlurActive', 1)
            -- The depth map is computed during activation and absorbs writes
            -- made while it runs (measured: amount=20 came back as the
            -- default 50). Wait for activation before touching the sliders.
            waitFor(function()
                return LrDevelopController.getValue('LensBlurActive') == true
            end, 20)
        end
        for _, slider in ipairs(SLIDERS) do
            if args[slider.key] ~= nil then
                LrDevelopController.setValue(slider.parameter, args[slider.key])
            end
        end
        if args.focal_range then
            local near, far = args.focal_range.near, args.focal_range.far
            LrDevelopController.setValue('LensBlurFocalRange',
                string.format('%.10g %.10g %.10g %.10g', near - 80, near, far, far + 80))
        end
        if args.active == false then
            LrDevelopController.setValue('LensBlurActive', 0)
        end

        if args.bokeh then
            assertActive(catalog, photo)
            LrTasks.pcall(LrDevelopController.setLensBlurBokeh, args.bokeh)
        end

        -- What Lightroom STORED is the truth, not what the controller echoed.
        local pending = {}
        waitFor(function()
            pending = {}
            local settings = stored(photo)
            if args.active ~= nil and settings.Active ~= args.active then
                pending[#pending + 1] = 'active'
            end
            for _, slider in ipairs(SLIDERS) do
                if args[slider.key] ~= nil and not close(settings[slider.stored], args[slider.key]) then
                    pending[#pending + 1] = slider.key
                end
            end
            if args.focal_range then
                local saved = focalRange(settings.FocalRange)
                if not saved or not close(saved.near, args.focal_range.near)
                    or not close(saved.far, args.focal_range.far) then
                    pending[#pending + 1] = 'focal_range'
                end
            end
            return #pending == 0
        end, SAVE_TIMEOUT_SECONDS)

        local result = read(catalog, photo)
        result.photo_id = tostring(photo.localIdentifier)
        result.success = #pending == 0
        if #pending > 0 then
            result.not_verified = pending
            result.message = 'Lightroom did not store: ' .. table.concat(pending, ', ')
                .. '. Earlier changes may remain.'
        end
        Log.info(string.format('setLensBlur on photo %s: %s',
            tostring(photo.localIdentifier), tostring(result.success)))
        return result
    end)
end

return Handler
