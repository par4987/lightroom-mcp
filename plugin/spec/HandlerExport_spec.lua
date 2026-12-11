local helper = require 'spec_helper'

local function setup(opts)
    opts = opts or {}
    local exportSessionCalls = {}
    local catalog = helper.fakeCatalog({ photos = opts.photos or {} })
    -- In-memory destination tree (path -> "directory"). Lightroom does NOT
    -- create the destination folder, so the handler has to -- which means the
    -- specs need a filesystem where the folder starts missing.
    local fs = opts.fs or {}
    local mkdirCalls = {}
    -- Real SDK name/contract: LrFileUtils.createAllDirectories (SDK 1.3+)
    -- returns (made, detail); it does not raise.
    local fileUtils = opts.fileUtils or {
        exists = function(p) return fs[p] end,
        createAllDirectories = function(p)
            table.insert(mkdirCalls, p)
            fs[p] = "directory"
            return true
        end,
        -- Real shape: an ITERATOR, not a table.
        directoryEntries = function(path)
            local list = (opts.directoryEntries and opts.directoryEntries[path]) or {}
            local index = 0
            return function()
                index = index + 1
                return list[index]
            end
        end,
        readFile = function(path)
            return opts.fileContents and opts.fileContents[path]
        end,
    }
    helper.installImport({
        LrApplication = { activeCatalog = function() return catalog end },
        LrLogger = helper.defaultLrLogger(),
        LrFileUtils = fileUtils,
        LrPathUtils = opts.pathUtils or {},
        LrExportSession = function(args)
            table.insert(exportSessionCalls, args)
            return {
                doExportOnCurrentTask = function() end,
            }
        end,
    })
    package.loaded.HandlerExport = nil
    -- ExportPresets captures LrFileUtils/LrPathUtils at load time; another
    -- spec may have loaded it with a different mock tree.
    package.loaded.ExportPresets = nil
    return catalog, require 'HandlerExport', exportSessionCalls, mkdirCalls
end

describe("HandlerExport.exportPhotos", function()
    it("exports found photos with default JPEG settings", function()
        local p = helper.fakePhoto({ id = "1", path = "/a.jpg" })
        local _, Handler, calls = setup({ photos = { p } })

        local r = Handler.exportPhotos({ photo_ids = { "1" }, destination = "/out" })

        assert.is_true(r.success)
        assert.are.equal(1, r.exported)
        assert.are.equal("/out", r.destination)
        assert.are.equal("JPEG", calls[1].exportSettings.LR_format)
    end)

    it("never lets Lightroom prompt about existing files", function()
        local p = helper.fakePhoto({ id = "1", path = "/a.jpg" })
        local _, Handler, calls = setup({ photos = { p } })

        Handler.exportPhotos({ photo_ids = { "1" }, destination = "/out" })
        assert.are.equal("rename", calls[1].exportSettings.LR_collisionHandling)

        Handler.exportPhotos({ photo_ids = { "1" }, destination = "/out", on_existing = "overwrite" })
        assert.are.equal("overwrite", calls[2].exportSettings.LR_collisionHandling)

        Handler.exportPhotos({ photo_ids = { "1" }, destination = "/out", on_existing = "skip" })
        assert.are.equal("skip", calls[3].exportSettings.LR_collisionHandling)
    end)

    it("rejects an unknown on_existing mode, including Lightroom's own ask", function()
        local p = helper.fakePhoto({ id = "1", path = "/a.jpg" })
        local _, Handler = setup({ photos = { p } })

        assert.has_error(function()
            Handler.exportPhotos({ photo_ids = { "1" }, destination = "/out", on_existing = "ask" })
        end, "on_existing must be one of: rename, overwrite, skip")
    end)

    it("rejects an unsupported format instead of silently exporting another", function()
        local p = helper.fakePhoto({ id = "1", path = "/a.jpg" })
        local _, Handler = setup({ photos = { p } })

        assert.has_error(function()
            Handler.exportPhotos({ photo_ids = { "1" }, destination = "/out", format = "bmp" })
        end, "format must be one of: jpeg, png, tiff, original")
        assert.has_error(function()
            Handler.exportPhotos({ photo_ids = { "1" }, destination = "/out", format = 7 })
        end, "format must be one of: jpeg, png, tiff, original")
    end)

    it("applies width/height constraint", function()
        local p = helper.fakePhoto({ id = "1", path = "/a.jpg" })
        local _, Handler, calls = setup({ photos = { p } })

        Handler.exportPhotos({ photo_ids = { "1" }, destination = "/out", width = 2000 })

        local s = calls[1].exportSettings
        assert.is_true(s.LR_size_doConstrain)
        assert.are.equal(2000, s.LR_size_maxWidth)
    end)

    it("maps format strings", function()
        local p = helper.fakePhoto({ id = "1", path = "/a.jpg" })
        local _, Handler, calls = setup({ photos = { p } })

        Handler.exportPhotos({ photo_ids = { "1" }, destination = "/out", format = "tiff" })
        assert.are.equal("TIFF", calls[1].exportSettings.LR_format)
    end)

    it("requires photo_ids and destination", function()
        local _, Handler = setup({})
        assert.has_error(function() Handler.exportPhotos({ destination = "/x" }) end)
        assert.has_error(function() Handler.exportPhotos({ photo_ids = { "1" } }) end)
    end)

    it("errors when no photos match", function()
        local _, Handler = setup({ photos = {} })
        assert.has_error(function()
            Handler.exportPhotos({ photo_ids = { "missing" }, destination = "/out" })
        end)
    end)

    it("runs the export after releasing catalog read access", function()
        -- Holding read access for the whole export wedged the bridge on
        -- macOS (issue #128). The lock must be released before
        -- doExportOnCurrentTask runs.
        local p = helper.fakePhoto({ id = "1", path = "/a.jpg" })
        local insideReadAccess = false
        local exportRanInsideReadAccess = nil
        local catalog = helper.fakeCatalog({ photos = { p } })
        local realWithRead = catalog.withReadAccessDo
        catalog.withReadAccessDo = function(self, fn)
            insideReadAccess = true
            realWithRead(self, fn)
            insideReadAccess = false
        end
        helper.installImport({
            LrApplication = { activeCatalog = function() return catalog end },
            LrLogger = helper.defaultLrLogger(),
            LrFileUtils = { exists = function() return "directory" end },
            LrPathUtils = {},
            LrExportSession = function()
                return {
                    doExportOnCurrentTask = function()
                        exportRanInsideReadAccess = insideReadAccess
                    end,
                }
            end,
        })
        package.loaded.HandlerExport = nil
        local Handler = require 'HandlerExport'

        local r = Handler.exportPhotos({ photo_ids = { "1" }, destination = "/out" })

        assert.is_true(r.success)
        assert.are.equal(1, r.exported)
        assert.is_false(exportRanInsideReadAccess)
    end)

    it("creates the destination folder when it does not exist", function()
        -- Exporting into a missing folder fails with a Lightroom message in
        -- the UI's language; the handler creates it instead.
        local p = helper.fakePhoto({ id = "1", path = "/a.jpg" })
        local _, Handler, calls, mkdirs = setup({ photos = { p } })

        local r = Handler.exportPhotos({ photo_ids = { "1" }, destination = "/tmp/new-dir" })

        assert.are.same({ "/tmp/new-dir" }, mkdirs)
        assert.is_true(r.created_directory)
        assert.is_true(r.success)
        assert.are.equal(1, #calls)
        assert.is_not_nil(r.message:find("destination folder created", 1, true))
    end)

    it("leaves an existing destination folder alone", function()
        local p = helper.fakePhoto({ id = "1", path = "/a.jpg" })
        local _, Handler, _, mkdirs = setup({
            photos = { p },
            fs = { ["/out"] = "directory" },
        })

        local r = Handler.exportPhotos({ photo_ids = { "1" }, destination = "/out" })

        assert.are.same({}, mkdirs)
        assert.is_false(r.created_directory)
        assert.is_nil(r.message:find("destination folder created", 1, true))
    end)

    it("fails with the path when the folder cannot be created", function()
        local p = helper.fakePhoto({ id = "1", path = "/a.jpg" })
        local _, Handler = setup({
            photos = { p },
            fileUtils = {
                exists = function() return nil end,
                createAllDirectories = function() return nil end,
            },
        })

        assert.has_error(function()
            Handler.exportPhotos({ photo_ids = { "1" }, destination = "/nope" })
        end, "Destination folder does not exist and could not be created: /nope")
    end)
end)

describe("HandlerExport.exportPhotos with a saved preset", function()
    local ROOT = "HOME/AppData/Roaming/Adobe/Lightroom/Export Presets"
    local PRESET = ROOT .. "/Mios/Instagram.lrtemplate"

    local PRESET_TEXT = [[
s = {
	internalName = "Instagram",
	type = "Export",
	value = {
		exportServiceProvider = "com.adobe.ag.export.file",
		format = "JPEG",
		jpeg_quality = 72,
		jpeg_useLimitSize = true,
		jpeg_limitSize = 1600,
		export_useSubfolder = true,
		collisionHandling = "ask",
		export_colorSpace = "AdobeRGB",
	},
}
]]

    local function presetSetup(opts)
        opts = opts or {}
        return setup({
            photos = { helper.fakePhoto({ id = "1", path = "/a.jpg" }) },
            fs = {
                [ROOT] = "directory",
                [ROOT .. "/Mios"] = "directory",
                [PRESET] = "file",
            },
            pathUtils = {
                getStandardFilePath = function() return "HOME" end,
                child = function(parent, name) return parent .. "/" .. name end,
            },
            directoryEntries = { [ROOT] = { "Mios" }, [ROOT .. "/Mios"] = { "Instagram.lrtemplate" } },
            fileContents = opts.fileContents or { [PRESET] = PRESET_TEXT },
        })
    end

    it("takes format, quality, size, subfolder and collision handling from it", function()
        local _, Handler, sessions = presetSetup()

        local r = Handler.exportPhotos({
            photo_ids = { "1" }, destination = "/out", preset_name = "instagram",
        })

        assert.is_true(r.success)
        assert.are.equal("Instagram", r.preset)
        local settings = sessions[1].exportSettings
        assert.are.equal("JPEG", settings.LR_format)
        assert.are.equal(72, settings.LR_jpeg_quality)
        assert.is_true(settings.LR_size_doConstrain)
        assert.are.equal(1600, settings.LR_size_maxWidth)
        assert.is_true(settings.LR_export_useSubfolder)
        assert.are.equal("AdobeRGB", settings.LR_export_colorSpace)
        -- "ask" would open a modal that hangs the bridge: mapped to rename.
        assert.are.equal("rename", settings.LR_collisionHandling)
    end)

    it("lets explicit arguments win over the preset", function()
        local _, Handler, sessions = presetSetup()

        Handler.exportPhotos({
            photo_ids = { "1" }, destination = "/out", preset_name = "Instagram",
            format = "png", quality = 50, width = 800, on_existing = "skip",
        })

        local settings = sessions[1].exportSettings
        assert.are.equal("PNG", settings.LR_format)
        assert.are.equal(50, settings.LR_jpeg_quality)
        assert.are.equal(800, settings.LR_size_maxWidth)
        assert.are.equal("skip", settings.LR_collisionHandling)
    end)

    it("fails when the preset does not exist", function()
        local _, Handler = presetSetup()
        assert.has_error(function()
            Handler.exportPhotos({ photo_ids = { "1" }, destination = "/out", preset_name = "Nope" })
        end, "Export preset not found: Nope (list_export_presets shows the saved names)")
    end)
end)

describe("HandlerExport.exportPhotoMetadata", function()
    -- In-memory file so the handler's write + read-back size check runs for real.
    local function withFileSystem(fs, fn)
        local realOpen = io.open
        io.open = function(path, mode)
            if mode == "w" then
                fs[path] = ""
                return {
                    write = function(_, data) fs[path] = fs[path] .. data; return true end,
                    close = function() return true end,
                }
            end
            if mode == "rb" and fs[path] ~= nil then
                local content = fs[path]
                return {
                    seek = function(_, whence)
                        if whence == "end" then return #content end
                        return 0
                    end,
                    close = function() return true end,
                }
            end
            return realOpen(path, mode)
        end
        local ok, err = pcall(fn, fs)
        io.open = realOpen
        if not ok then error(err, 0) end
    end

    it("writes one JSON file with the metadata and verifies the bytes", function()
        local p1 = helper.fakePhoto({
            id = "1", path = "/a.jpg", fileName = "a.jpg", rating = 5,
            title = "Atardecer", keywords = {
                { getName = function() return "verano" end, getParent = function() return nil end },
            },
        })
        local _, Handler = setup({ photos = { p1 } })
        local fs = {}
        withFileSystem(fs, function()
            local r = Handler.exportPhotoMetadata({
                photo_ids = { "1", "ghost" }, destination = "C:/out/meta.json",
            })
            assert.is_true(r.success)
            assert.are.equal(1, r.exported)
            assert.are.same({ "ghost" }, r.missing)
            assert.are.equal(#fs["C:/out/meta.json"], r.bytes)
            assert.is_not_nil(fs["C:/out/meta.json"]:find('"verano"', 1, true))
            assert.is_not_nil(fs["C:/out/meta.json"]:find('"Atardecer"', 1, true))
        end)
    end)

    it("refuses to replace an existing destination unless overwrite is true", function()
        local p1 = helper.fakePhoto({ id = "1" })
        local _, Handler = setup({
            photos = { p1 },
            fs = { ["C:/out/meta.json"] = "file" },
        })

        assert.has_error(function()
            Handler.exportPhotoMetadata({ photo_ids = { "1" }, destination = "C:/out/meta.json" })
        end, "destination already exists; pass overwrite=true to replace it: C:/out/meta.json")

        local fs = {}
        withFileSystem(fs, function()
            local r = Handler.exportPhotoMetadata({
                photo_ids = { "1" }, destination = "C:/out/meta.json", overwrite = true,
            })
            assert.is_true(r.success)
        end)
    end)

    it("requires a .json destination", function()
        local _, Handler = setup({})
        assert.has_error(function()
            Handler.exportPhotoMetadata({ photo_ids = { "1" }, destination = "C:/out/meta.txt" })
        end, "destination is required and must end in .json")
    end)
end)
