local helper = require 'spec_helper'

local function setup(photos)
    local catalog = helper.fakeCatalog({ photos = photos or {} })
    helper.installImport({
        LrApplication = { activeCatalog = function() return catalog end },
        LrLogger = helper.defaultLrLogger(),
    })
    package.loaded.HandlerMetadata = nil
    return catalog, require 'HandlerMetadata'
end

describe("HandlerMetadata.getPhotoMetadata", function()
    it("returns full metadata for a found photo", function()
        local photo = helper.fakePhoto({
            id = "42",
            path = "/p/sunset.jpg",
            fileName = "sunset.jpg",
            rating = 5,
            colorNameForLabel = "red",
            pickStatus = 1,
            keywords = {
                { getName = function() return "summer" end },
                { getName = function() return "beach" end },
            },
            cameraMake = "Canon",
            cameraModel = "R5",
            developSettings = {
                Exposure2012 = 0.5,
                WhiteBalance = "Custom",
                ConvertToGrayscale = true,
                ToneCurveName2012 = "Custom",
                ToneCurvePV2012 = { 0, 0, 64, 48, 255, 255 },
                ToneCurvePV2012Red = { 0, 0, 255, 250 },
            },
        })
        local _, Handler = setup({ photo })

        local r = Handler.getPhotoMetadata({ photo_id = "42" })

        assert.are.equal("/p/sunset.jpg", r.path)
        assert.are.equal(5, r.rating)
        assert.are.equal("Canon", r.cameraMake)
        assert.are.equal(0.5, r.developSettings.exposure)
        assert.is_true(r.developSettings.convertToGrayscale)
        assert.are.equal("Custom", r.developSettings.toneCurveName)
        assert.are.same({ 0, 0, 64, 48, 255, 255 }, r.developSettings.toneCurve)
        assert.are.same({ 0, 0, 255, 250 }, r.developSettings.toneCurveRed)
        assert.are.same({ "summer", "beach" }, r.keywords)
    end)

    it("exposes HSL develop settings with SDK keys", function()
        local photo = helper.fakePhoto({
            id = "43",
            path = "/p/portrait.jpg",
            fileName = "portrait.jpg",
            developSettings = {
                HueAdjustmentRed = -8,
                SaturationAdjustmentOrange = -15,
                LuminanceAdjustmentYellow = 6,
            },
        })
        local _, Handler = setup({ photo })

        local r = Handler.getPhotoMetadata({ photo_id = "43" })

        assert.are.equal(-8, r.developSettings.hsl.HueAdjustmentRed)
        assert.are.equal(-15, r.developSettings.hsl.SaturationAdjustmentOrange)
        assert.are.equal(6, r.developSettings.hsl.LuminanceAdjustmentYellow)
    end)

    it("omits HSL group when no HSL develop settings are present", function()
        local photo = helper.fakePhoto({
            id = "44",
            path = "/p/no-hsl.jpg",
            fileName = "no-hsl.jpg",
            developSettings = { Exposure2012 = 0.25 },
        })
        local _, Handler = setup({ photo })

        local r = Handler.getPhotoMetadata({ photo_id = "44" })

        assert.is_nil(r.developSettings.hsl)
    end)

    it("exposes IPTC location, GPS, and copyright metadata", function()
        local photo = helper.fakePhoto({
            id = "7",
            path = "/p/street.jpg",
            fileName = "street.jpg",
            title = "Main Street",
            caption = "Downtown at dusk",
            headline = "Evening commute",
            location = "5th Avenue",
            city = "New York",
            stateProvince = "NY",
            country = "USA",
            isoCountryCode = "US",
            gps = { latitude = 40.7128, longitude = -74.006 },
            gpsAltitude = 10.5,
            creator = "Jane Doe",
            copyright = "© Jane Doe",
            copyrightState = "Copyrighted",
            rightsUsageTerms = "All rights reserved",
        })
        local _, Handler = setup({ photo })

        local r = Handler.getPhotoMetadata({ photo_id = "7" })

        assert.are.equal("Main Street", r.title)
        assert.are.equal("Downtown at dusk", r.caption)
        assert.are.equal("5th Avenue", r.location.sublocation)
        assert.are.equal("New York", r.location.city)
        assert.are.equal("US", r.location.isoCountryCode)
        assert.are.equal(40.7128, r.gps.latitude)
        assert.are.equal(-74.006, r.gps.longitude)
        assert.are.equal(10.5, r.gps.altitude)
        assert.are.equal("Jane Doe", r.copyright.creator)
        assert.are.equal("Copyrighted", r.copyright.status)
    end)

    it("omits gps, location, and copyright groups when empty", function()
        local photo = helper.fakePhoto({ id = "8", path = "/p/no-gps.jpg", fileName = "no-gps.jpg" })
        local _, Handler = setup({ photo })

        local r = Handler.getPhotoMetadata({ photo_id = "8" })
        assert.is_nil(r.gps)
        assert.is_nil(r.location)
        assert.is_nil(r.copyright)
    end)

    it("omits the gps group when the raw table carries no coordinates", function()
        local photo = helper.fakePhoto({ id = "10", fileName = "empty-gps.jpg", gps = {} })
        local _, Handler = setup({ photo })

        local r = Handler.getPhotoMetadata({ photo_id = "10" })
        assert.is_nil(r.gps)
    end)

    it("reads only valid SDK metadata keys (mock rejects typos)", function()
        -- Guards against a typo'd key that would throw inside withReadAccessDo
        -- in real Lightroom. The mock errors on keys absent from the SDK allowlist.
        local photo = helper.fakePhoto({ id = "9", fileName = "f.jpg" })
        assert.has_error(function() photo:getFormattedMetadata("copyrightStatus") end)
        assert.has_no.errors(function() photo:getFormattedMetadata("copyrightState") end)
    end)

    it("falls back to lookup by path when local id misses", function()
        local photo = helper.fakePhoto({
            id = "99",
            path = "/match-by-path.jpg",
            fileName = "f.jpg",
        })
        local _, Handler = setup({ photo })

        local r = Handler.getPhotoMetadata({ photo_id = "/match-by-path.jpg" })
        assert.are.equal("/match-by-path.jpg", r.path)
    end)

    it("errors when photo not found", function()
        local _, Handler = setup({})
        assert.has_error(function()
            Handler.getPhotoMetadata({ photo_id = "missing" })
        end)
    end)

    it("errors without photo_id", function()
        local _, Handler = setup({})
        assert.has_error(function() Handler.getPhotoMetadata({}) end)
    end)

    describe("sections", function()
        local function maskPhoto()
            return helper.fakePhoto({
                id = "7",
                fileName = "f.jpg",
                developSettings = {
                    Exposure2012 = 0.5,
                    Contrast2012 = 12,
                    MaskGroupBasedCorrections = {
                        { What = "Correction", CorrectionID = "c1", CorrectionMasks = { { What = "Mask/Image" } } },
                        { What = "Correction", CorrectionID = "c2", CorrectionMasks = { { What = "Mask/Gradient" }, { What = "Mask/Image" } } },
                    },
                },
            })
        end

        it("keeps the compact summary when sections is omitted", function()
            local _, Handler = setup({ maskPhoto() })
            local r = Handler.getPhotoMetadata({ photo_id = "7" })
            assert.are.equal(0.5, r.developSettings.exposure)
            assert.is_nil(r.masks)
        end)

        it("an explicit empty list omits both sections", function()
            local _, Handler = setup({ maskPhoto() })
            local r = Handler.getPhotoMetadata({ photo_id = "7", sections = {} })
            assert.is_nil(r.developSettings)
            assert.is_nil(r.masks)
        end)

        it("developSettings returns every stored key except the mask table", function()
            local _, Handler = setup({ maskPhoto() })
            local r = Handler.getPhotoMetadata({ photo_id = "7", sections = { "developSettings" } })
            assert.are.equal(0.5, r.developSettings.Exposure2012)
            assert.are.equal(12, r.developSettings.Contrast2012)
            assert.is_nil(r.developSettings.MaskGroupBasedCorrections)
            assert.is_nil(r.masks)
        end)

        it("masks returns the stored corrections with a mask count", function()
            local _, Handler = setup({ maskPhoto() })
            local r = Handler.getPhotoMetadata({ photo_id = "7", sections = { "masks" } })
            assert.is_nil(r.developSettings)
            assert.are.equal(2, r.masks.count)
            assert.are.equal("c1", r.masks.corrections[1].CorrectionID)
        end)

        it("rejects an unknown section name", function()
            local _, Handler = setup({ maskPhoto() })
            assert.has_error(function()
                Handler.getPhotoMetadata({ photo_id = "7", sections = { "history" } })
            end, "sections must contain only 'developSettings' or 'masks'")
        end)
    end)
end)

describe("HandlerMetadata accessibility", function()
    it("returns the accessibility text when Lightroom supports it", function()
        local photo = helper.fakePhoto({
            id = "42", fileName = "f.jpg",
            altTextAccessibility = "A dog on a beach",
            extDescrAccessibility = "A brown dog running on the sand at sunset.",
        })
        local _, Handler = setup({ photo })

        local r = Handler.getPhotoMetadata({ photo_id = "42" })

        assert.are.equal("A dog on a beach", r.accessibility.altText)
        assert.are.equal("A brown dog running on the sand at sunset.", r.accessibility.extendedDescription)
    end)

    it("omits accessibility on a Lightroom that does not support the keys", function()
        -- getRawMetadata THROWS on an unknown key; that must not kill the read.
        local photo = helper.fakePhoto({ id = "42", fileName = "f.jpg" })
        local raw = photo.getRawMetadata
        photo.getRawMetadata = function(self, key)
            if key == "altTextAccessibility" or key == "extDescrAccessibility" then
                error("Unknown key: " .. tostring(key))
            end
            return raw(self, key)
        end
        local _, Handler = setup({ photo })

        local r = Handler.getPhotoMetadata({ photo_id = "42" })

        assert.is_nil(r.accessibility)
        assert.are.equal("f.jpg", r.filename)
    end)
end)

describe("HandlerMetadata.setGps", function()
    it("writes coordinates and altitude, verifies them and lists missing ids", function()
        local p1 = helper.fakePhoto({ id = "1" })
        local _, Handler = setup({ p1 })

        local r = Handler.setGps({
            photo_ids = { "1", "ghost" },
            latitude = -26.83, longitude = -65.70, altitude = 450,
        })

        assert.is_true(r.success)
        assert.are.equal(1, r.updated)
        assert.are.equal(1, r.verified)
        assert.are.same({ "ghost" }, r.missing)
        assert.are.equal(-26.83, p1.__meta.gps.latitude)
        assert.are.equal(-65.70, p1.__meta.gps.longitude)
        assert.are.equal(450, p1.__meta.gpsAltitude)
    end)

    it("keeps altitude unless asked, and clears it explicitly", function()
        local p1 = helper.fakePhoto({ id = "1", gpsAltitude = 120 })
        local _, Handler = setup({ p1 })

        Handler.setGps({ photo_ids = { "1" }, latitude = 1, longitude = 2 })
        assert.are.equal(120, p1.__meta.gpsAltitude)

        Handler.setGps({ photo_ids = { "1" }, latitude = 1, longitude = 2, clear_altitude = true })
        assert.is_nil(p1.__meta.gpsAltitude)
    end)

    it("validates coordinates before touching the catalog", function()
        local catalog, Handler = setup({})
        assert.has_error(function() Handler.setGps({ photo_ids = { "1" }, latitude = 91, longitude = 0 }) end,
            "latitude must be a number between -90 and 90")
        assert.has_error(function() Handler.setGps({ photo_ids = { "1" }, latitude = 0, longitude = -181 }) end,
            "longitude must be a number between -180 and 180")
        assert.has_error(function()
            Handler.setGps({ photo_ids = { "1" }, latitude = 0, longitude = 0, altitude = 1, clear_altitude = true })
        end, "altitude and clear_altitude cannot be used together")
        assert.has_error(function() Handler.setGps({ latitude = 0, longitude = 0 }) end,
            "photo_ids is required")
        assert.are.equal(0, catalog.getWriteAccessCount())
    end)
end)

describe("HandlerMetadata.setLocation", function()
    it("writes the requested IPTC fields and verifies them", function()
        local p1 = helper.fakePhoto({ id = "1" })
        local _, Handler = setup({ p1 })

        local r = Handler.setLocation({
            photo_ids = { "1" },
            sublocation = "Pucará",
            city = "Belén",
            country = "Argentina",
        })

        assert.is_true(r.success)
        assert.are.equal(1, r.updated)
        assert.are.equal(1, r.verified)
        assert.are.same({ "sublocation", "city", "country" }, r.fields)
        assert.are.equal("Pucará", p1.__meta.location)
        assert.are.equal("Belén", p1.__meta.city)
        assert.are.equal("Argentina", p1.__meta.country)
    end)

    it("clears a field with an empty string", function()
        local p1 = helper.fakePhoto({ id = "1", city = "Belén" })
        local _, Handler = setup({ p1 })

        Handler.setLocation({ photo_ids = { "1" }, city = "" })

        assert.are.equal("", p1.__meta.city)
    end)

    it("requires at least one field and string values", function()
        local catalog, Handler = setup({})
        assert.has_error(function() Handler.setLocation({ photo_ids = { "1" } }) end,
            "give at least one of sublocation, city, state_province, country, iso_country_code")
        assert.has_error(function() Handler.setLocation({ photo_ids = { "1" }, city = 5 }) end,
            "city must be a string")
        assert.are.equal(0, catalog.getWriteAccessCount())
    end)
end)
