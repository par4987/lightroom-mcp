local helper = require 'spec_helper'

-- Lens Blur is driven through LrDevelopController while the photo is active in
-- Develop. The mock mirrors what Lightroom 16.0.1 does: setValue('LensBlurActive', 1)
-- echoes as a boolean and stores Active in the photo's LensBlur setting.
local function setup(opts)
    opts = opts or {}
    local photo = helper.fakePhoto({
        id = "914", path = "/a.jpg", fileName = "a.jpg",
        developSettings = { LensBlur = { Active = opts.active or false, BlurAmount = 0 } },
    })
    local other = helper.fakePhoto({ id = "915", path = "/b.jpg", fileName = "b.jpg" })
    local catalog = helper.fakeCatalog({ photos = { photo, other } })

    local view = { module = "library", switches = {} }
    local controller = {
        values = {
            LensBlurActive = opts.active or false,
            LensBlurAmount = 0,
            LensBlurCatEye = 0,
            LensBlurHighlightsBoost = 0,
            LensBlurFocalRange = "0 25 50 100",
        },
        bokeh = "Circle",
        ranges = {
            LensBlurAmount = { 0, 100 },
            LensBlurCatEye = { 0, 100 },
            LensBlurHighlightsBoost = { 0, 100 },
            LensBlurFocalRange = { 0, 100 },
        },
    }
    controller.getValue = function(name) return controller.values[name] end
    controller.setValue = function(name, value)
        if opts.ignoreWrites then return end
        local lensBlur = photo.__meta.developSettings.LensBlur
        if name == "LensBlurActive" then
            local active = value == 1 or value == true
            controller.values[name] = active
            lensBlur.Active = active
        elseif name == "LensBlurAmount" then
            controller.values[name] = value
            lensBlur.BlurAmount = value
        elseif name == "LensBlurCatEye" then
            controller.values[name] = value
            lensBlur.CatEyeAmount = value
        elseif name == "LensBlurHighlightsBoost" then
            controller.values[name] = value
            lensBlur.HighlightsBoost = value
        elseif name == "LensBlurFocalRange" then
            controller.values[name] = value
            lensBlur.FocalRange = value
        end
    end
    controller.getRange = function(name)
        local r = controller.ranges[name]
        return r[1], r[2]
    end
    controller.getSelectedLensBlurBokeh = function() return controller.bokeh end
    controller.setLensBlurBokeh = function(value)
        if not opts.ignoreWrites then controller.bokeh = value end
    end
    controller.getProcessVersion = function() return opts.processVersion or "Version 6" end

    helper.installImport({
        LrApplication = {
            activeCatalog = function() return catalog end,
            versionTable = function() return opts.version or { major = 16, minor = 0 } end,
        },
        LrApplicationView = {
            getCurrentModuleName = function() return view.module end,
            switchToModule = function(name)
                table.insert(view.switches, name)
                view.module = name
            end,
        },
        LrDevelopController = controller,
        LrLogger = helper.defaultLrLogger(),
        LrTasks = { sleep = function() end, pcall = function(fn, ...) return pcall(fn, ...) end },
    })
    package.loaded.HandlerLensBlur = nil
    return {
        handler = require 'HandlerLensBlur',
        photo = photo,
        other = other,
        catalog = catalog,
        controller = controller,
        view = view,
    }
end

describe("HandlerLensBlur.get", function()
    it("reads the controls and restores the module and selection", function()
        local ctx = setup()
        ctx.catalog:setSelectedPhotos(ctx.other, { ctx.other })

        local r = ctx.handler.get({ photo_id = "914" })

        assert.is_false(r.active)
        assert.are.same({ near = 25, far = 50 }, r.focal_range)
        assert.are.equal("Circle", r.bokeh)
        assert.are.same({}, r.unavailable)
        assert.are.same({ "develop", "library" }, ctx.view.switches)
        assert.are.equal(ctx.other, ctx.catalog.getTargetPhoto())
    end)

    it("refuses Lightroom older than 13.3", function()
        local ctx = setup({ version = { major = 13, minor = 2 } })
        assert.has_error(function() ctx.handler.get({ photo_id = "914" }) end,
            "Lens Blur needs Lightroom Classic 13.3 or later")
    end)

    it("reports controls this Lightroom does not expose", function()
        local ctx = setup()
        ctx.controller.values.LensBlurAmount = nil
        ctx.controller.getSelectedLensBlurBokeh = function() return nil end

        local r = ctx.handler.get({ photo_id = "914" })

        local unavailable = table.concat(r.unavailable, ",")
        assert.is_not_nil(unavailable:find("amount", 1, true))
        assert.is_not_nil(unavailable:find("bokeh", 1, true))
    end)
end)

describe("HandlerLensBlur.set", function()
    it("enables first, writes the sliders and verifies what was stored", function()
        local ctx = setup()

        local r = ctx.handler.set({ photo_id = "914", amount = 40 })

        assert.is_true(r.success)
        assert.is_true(r.active)
        assert.is_nil(r.not_verified)
        assert.are.equal(40, ctx.photo.__meta.developSettings.LensBlur.BlurAmount)
    end)

    it("writes focal range and bokeh", function()
        local ctx = setup()

        ctx.handler.set({ photo_id = "914", focal_range = { near = 30, far = 60 }, bokeh = "Ring" })

        assert.are.equal("Ring", ctx.controller.bokeh)
        assert.are.same({ near = 30, far = 60 }, ctx.handler.get({ photo_id = "914" }).focal_range)
    end)

    it("disables after the other changes when active=false", function()
        local ctx = setup({ active = true })

        local r = ctx.handler.set({ photo_id = "914", active = false })

        assert.is_true(r.success)
        assert.is_false(r.active)
    end)

    it("reports values Lightroom ignored instead of claiming success", function()
        -- The measured failure mode of the first port: setValue returns but
        -- nothing is stored. The read-back must catch it.
        local ctx = setup({ ignoreWrites = true })

        local r = ctx.handler.set({ photo_id = "914", amount = 20 })

        assert.is_false(r.success)
        assert.is_not_nil(r.not_verified)
        assert.are.equal("Lightroom did not store: amount. Earlier changes may remain.", r.message)
    end)

    it("validates before writing", function()
        local ctx = setup()
        assert.has_error(function() ctx.handler.set({ photo_id = "914" }) end,
            "Provide at least one Lens Blur value")
        assert.has_error(function() ctx.handler.set({ photo_id = "914", bokeh = "Star" }) end,
            "Unknown Lens Blur bokeh style")
        assert.has_error(function()
            ctx.handler.set({ photo_id = "914", focal_range = { near = 70, far = 30 } })
        end, "focal_range needs near <= far within 0 to 100; nothing was written")
        assert.is_false(ctx.controller.values.LensBlurActive)
    end)

    it("refuses an old process version", function()
        local ctx = setup({ processVersion = "Version 2" })
        assert.has_error(function() ctx.handler.set({ photo_id = "914", amount = 20 }) end,
            "Lens Blur needs Process Version 3 or later; this photo uses Version 2")
    end)
end)
