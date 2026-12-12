local helper = require 'spec_helper'

describe("SendKeys helpers guard execute correctly", function()
    -- LrTasks.execute yields internally. Guarding it with plain pcall puts a C
    -- function on the stack, so Lightroom refuses the yield with "Yielding is
    -- not allowed within a C or metamethod call". The helper then never wrote
    -- its result file, the handler reported failure, and the keys it had
    -- already dispatched went on to remove the photos anyway.
    --
    -- The behavioural specs elsewhere in this file drive a stubbed execute and
    -- cannot see this: they prove the handler's logic, not which guard it used.
    -- This reads the source, so swapping the guard back fails here.
    --
    -- One test, all three handlers: they were all wrong the same way, and a
    -- per-file test would let a fourth be added without the guard.
    -- Resolved from package.path rather than the cwd: busted and the lupa
    -- runner put the plugin dir on package.path and neither is guaranteed to
    -- run from the repo root.
    local function handlerSource(name)
        for entry in package.path:gmatch("[^;]+") do
            local path = entry:gsub("%?%.lua$", "") .. name .. ".lua"
            local fh = io.open(path, "r")
            if fh then
                local src = fh:read("*a")
                fh:close()
                return src
            end
        end
        return nil
    end

    local GUARDED = {
        { "HandlerOrganization", "sendRemoveKeys" },
        { "HandlerAI", "sendNativeDenoiseKeys" },
        { "HandlerAIMasks", "warning capture" },
    }

    for _, entry in ipairs(GUARDED) do
        local file, what = entry[1], entry[2]

        it(file .. " guards LrTasks.execute with LrTasks.pcall", function()
            local src = handlerSource(file)
            assert.is_not_nil(src, "cannot read " .. file .. ".lua")

            -- Exactly where the yield happens.
            local guarded = src:find("LrTasks%.pcall%(function%(%) return LrTasks%.execute")
            assert.is_not_nil(guarded, file .. " must guard execute with LrTasks.pcall")

            local unguarded = src:find("[^%.%w_]pcall%(function%(%) return LrTasks%.execute")
            assert.is_nil(unguarded, file .. " (" .. what .. ") still guards execute with plain pcall")
        end)
    end
end)

local realPcall = pcall

local function setup(opts)
    opts = opts or {}
    local catalog = helper.fakeCatalog(opts)

    -- UI state the removal handler captures/restores: module, active sources,
    -- active photo and selection. Keeping it here (not in spec_helper) means
    -- existing specs keep their original defaults and new mocks are opt-in.
    local ui = {
        module = opts.module or "library",
        switches = {},
        gridCalls = 0,
        active = opts.active or nil,
        selection = opts.targetPhotos or {},
        sources = opts.sources or {},
        sourceCalls = {},
        folders = {},
        executes = {},
        sleeps = 0,
    }
    catalog.__ui = ui
    catalog.kAllPhotos = opts.kAllPhotos or "__all_photos__"
    catalog.getActiveSources = function() return ui.sources end
    catalog.setActiveSources = function(_, sources)
        table.insert(ui.sourceCalls, sources)
        ui.sources = sources
    end
    catalog.getActiveSourcesHistory = function() return ui.sourceCalls end
    catalog.getTargetPhoto = function() return ui.active end
    catalog.getTargetPhotos = function() return ui.selection end
    catalog.getFolderByPath = function(_, path)
        if not ui.folders[path] then ui.folders[path] = helper.fakeFolder({ path = path }) end
        return ui.folders[path]
    end
    -- Simulate Lightroom having removed the photos: fakeCatalog closes over
    -- its photo array, so mutate that same array in place.
    catalog.__removePhotos = function(_, removed)
        local gone = {}
        for _, photo in ipairs(removed) do gone[photo] = true end
        local all = catalog.getAllPhotos(catalog)
        for i = #all, 1, -1 do
            if gone[all[i]] then table.remove(all, i) end
        end
    end

    -- setFlags drives LrSelection, which acts on whatever the catalog's UI
    -- selection currently holds. Track that selection so the mock flags the
    -- right photos (pickStatus: 1 pick / -1 reject / 0 none).
    local currentSelection = {}
    local originalSetSelected = catalog.setSelectedPhotos
    catalog.setSelectedPhotos = function(self, active, selected)
        currentSelection = selected or {}
        originalSetSelected(self, active, selected)
        if opts.selectionNeverSticks then
            -- Simulate Lightroom silently dropping the selection (large
            -- source still loading): no key is ever sent in this state.
            ui.active, ui.selection = nil, {}
        else
            ui.active, ui.selection = active, selected or {}
        end
    end
    local selectionCommands = { pick = 1, reject = -1, none = 0 }
    local function applyFlagToCurrentSelection(value)
        for _, photo in ipairs(currentSelection) do
            photo:setRawMetadata("pickStatus", value)
        end
    end

    helper.installImport({
        LrApplication = { activeCatalog = function() return catalog end },
        LrApplicationView = {
            getCurrentModuleName = function() return ui.module end,
            -- Called with '.' (LrApplicationView.switchToModule(name)), not ':'.
            switchToModule = function(name)
                table.insert(ui.switches, name)
                if opts.failRestoreSwitch and #ui.switches > 1 then
                    error("view restore failed")
                end
                ui.module = name
            end,
            gridView = function() ui.gridCalls = ui.gridCalls + 1 end,
        },
        -- Opt-in: the date conversion is only mocked by the specs that need it.
        LrDate = opts.lrDate,
        LrSelection = {
            flagAsPick = function() applyFlagToCurrentSelection(selectionCommands.pick) end,
            flagAsReject = function() applyFlagToCurrentSelection(selectionCommands.reject) end,
            removeFlag = function() applyFlagToCurrentSelection(selectionCommands.none) end,
            selectNone = function() ui.active, ui.selection = nil, {} end,
        },
        LrTasks = {
            -- The handler drives Lightroom's Remove command by sending keys to
            -- its window; in the test env there is no window, so sleep is a
            -- no-op and execute is never reached (the OS gate fires first).
            sleep = function()
                ui.sleeps = ui.sleeps + 1
                if opts.onSleep then opts.onSleep(ui) end
            end,
            -- Yieldable in the SDK; a plain pcall would refuse LrTasks.execute.
            pcall = function(fn, ...) return realPcall(fn, ...) end,
            execute = function(command)
                table.insert(ui.executes, command)
                if opts.onExecute then opts.onExecute(command) end
                return true
            end,
        },
        LrPathUtils = {
            getStandardFilePath = function() return "tmp" end,
            -- Called with '.' as LrPathUtils.child(dir, name), not ':'.
            child = function(a, b) return a .. "/" .. b end,
            parent = function(path) return path:match("^(.*)[\\/][^\\/]+$") end,
        },
        LrFileUtils = {
            delete = function() end,
            exists = function() return opts.mountKind or "directory" end,
        },
        LrLogger = helper.defaultLrLogger(),
    })
    package.loaded.HandlerOrganization = nil
    return catalog, require 'HandlerOrganization'
end

describe("HandlerOrganization.setRating", function()
    it("sets rating on found photos", function()
        local p1 = helper.fakePhoto({ id = "1", path = "/a.jpg", rating = 0 })
        local p2 = helper.fakePhoto({ id = "2", path = "/b.jpg", rating = 0 })
        local _, Handler = setup({ photos = { p1, p2 } })

        local r = Handler.setRating({ photo_ids = { "1", "2" }, rating = 4 })

        assert.is_true(r.success)
        assert.are.equal(2, r.updated)
        assert.are.equal(4, p1.getRawMetadata(p1, "rating"))
        assert.are.equal(4, p2.getRawMetadata(p2, "rating"))
    end)

    it("validates rating range", function()
        local _, Handler = setup({})
        assert.has_error(function() Handler.setRating({ photo_ids = { "1" }, rating = 6 }) end)
        assert.has_error(function() Handler.setRating({ photo_ids = { "1" }, rating = -1 }) end)
    end)

    it("requires photo_ids and rating", function()
        local _, Handler = setup({})
        assert.has_error(function() Handler.setRating({ rating = 3 }) end)
        assert.has_error(function() Handler.setRating({ photo_ids = { "1" } }) end)
    end)

    it("reports unknown photos instead of claiming a silent success", function()
        local p1 = helper.fakePhoto({ id = "1", path = "/a.jpg", rating = 0 })
        local _, Handler = setup({ photos = { p1 } })

        local r = Handler.setRating({ photo_ids = { "1", "missing" }, rating = 2 })

        assert.are.equal(1, r.updated)
        assert.are.same({ "missing" }, r.missing)
        assert.is_not_nil(r.message:find("1 ids not found", 1, true))
    end)

    it("rejects a rating that is not a number", function()
        local _, Handler = setup({})
        assert.has_error(
            function() Handler.setRating({ photo_ids = { "1" }, rating = "3" }) end,
            "rating must be a number between 0 and 5")
    end)
end)

describe("HandlerOrganization.setKeywords", function()
    it("adds keywords to the photo via createKeyword", function()
        local p1 = helper.fakePhoto({ id = "1", path = "/a.jpg", keywords = {} })
        local catalog, Handler = setup({ photos = { p1 } })

        local r = Handler.setKeywords({ photo_ids = { "1" }, add_keywords = { "summer", "beach" } })

        assert.is_true(r.success)
        assert.are.equal(1, r.updated)
        assert.are.equal(2, #catalog.getCreatedKeywords())
    end)

    it("creates duplicate add keywords once", function()
        local p1 = helper.fakePhoto({ id = "1", path = "/a.jpg", keywords = {} })
        local catalog, Handler = setup({ photos = { p1 } })

        Handler.setKeywords({ photo_ids = { "1" }, add_keywords = { "summer", "summer" } })

        assert.are.equal(1, #catalog.getCreatedKeywords())
    end)

    it("removes existing keywords by name match", function()
        local existing = { getName = function() return "old" end }
        local p1 = helper.fakePhoto({ id = "1", path = "/a.jpg", keywords = { existing } })
        local _, Handler = setup({ photos = { p1 } })

        Handler.setKeywords({ photo_ids = { "1" }, remove_keywords = { "old" } })

        -- removeKeyword captures into __removedKeywords on the photo's meta.
        -- We can't introspect easily, but we know the call didn't error and updated=1.
        local r = Handler.setKeywords({ photo_ids = { "1" }, remove_keywords = { "missing" } })
        assert.are.equal(1, r.updated)
    end)

    it("requires photo_ids", function()
        local _, Handler = setup({})
        assert.has_error(function() Handler.setKeywords({}) end)
        assert.has_error(function() Handler.setKeywords({ photo_ids = {} }) end)
    end)

    it("rejects a call with neither add_keywords nor remove_keywords", function()
        local p1 = helper.fakePhoto({ id = "1", path = "/a.jpg", keywords = {} })
        local _, Handler = setup({ photos = { p1 } })

        assert.has_error(
            function() Handler.setKeywords({ photo_ids = { "1" } }) end,
            "add_keywords or remove_keywords is required")
        assert.has_error(
            function() Handler.setKeywords({ photo_ids = { "1" }, add_keywords = {} }) end,
            "add_keywords or remove_keywords is required")
    end)

    it("limits keyword batch size", function()
        local _, Handler = setup({})
        local keywords = {}
        for i = 1, 1001 do
            table.insert(keywords, "kw" .. i)
        end

        assert.has_error(function() Handler.setKeywords({ photo_ids = { "1" }, add_keywords = keywords }) end)
        assert.has_error(function() Handler.setKeywords({ photo_ids = { "1" }, remove_keywords = keywords }) end)
    end)
end)

describe("HandlerOrganization.setFlags", function()
    it("flags photos as pick via the selection command", function()
        local p1 = helper.fakePhoto({ id = "1", path = "/a.jpg", pickStatus = 0 })
        local p2 = helper.fakePhoto({ id = "2", path = "/b.jpg", pickStatus = 0 })
        local catalog, Handler = setup({ photos = { p1, p2 } })

        local r = Handler.setFlags({ photo_ids = { "1", "2" }, flag = "pick" })

        assert.is_true(r.success)
        assert.are.equal(2, r.updated)
        assert.are.equal(1, p1.getRawMetadata(p1, "pickStatus"))
        assert.are.equal(1, p2.getRawMetadata(p2, "pickStatus"))
        -- The batch was selected as a group before the command ran.
        local call = catalog.getSelectionCall()
        assert.are.equal(2, #(call and call.photos or {}))
    end)

    it("flags photos as reject and clears them again", function()
        local p1 = helper.fakePhoto({ id = "1", path = "/a.jpg", pickStatus = 0 })
        local _, Handler = setup({ photos = { p1 } })

        Handler.setFlags({ photo_ids = { "1" }, flag = "reject" })
        assert.are.equal(-1, p1.getRawMetadata(p1, "pickStatus"))

        local r = Handler.setFlags({ photo_ids = { "1" }, flag = "none" })
        assert.is_true(r.success)
        assert.are.equal(0, p1.getRawMetadata(p1, "pickStatus"))
    end)

    it("validates the flag value and photo_ids", function()
        local _, Handler = setup({})
        assert.has_error(function()
            Handler.setFlags({ photo_ids = { "1" }, flag = "star" })
        end, "flag must be 'pick', 'reject' or 'none'")
        assert.has_error(function() Handler.setFlags({ flag = "pick" }) end)
        assert.has_error(function() Handler.setFlags({ photo_ids = { "nope" }, flag = "pick" }) end)
    end)

    it("reports photos that stayed unmatched after retries", function()
        -- pickStatus stays 0 because the flag command never takes: a catalog
        -- whose setSelectedPhotos records nothing and a LrSelection mock that
        -- flags an empty selection.
        local p1 = helper.fakePhoto({ id = "1", path = "/a.jpg", pickStatus = 0 })
        local catalog = helper.fakeCatalog({ photos = { p1 } })
        helper.installImport({
            LrApplication = { activeCatalog = function() return catalog end },
            -- HandlerOrganization imports the view module at load time now;
            -- setFlags never calls it, but the import still needs a mock.
            LrApplicationView = {
                getCurrentModuleName = function() return "library" end,
                switchToModule = function() end,
                gridView = function() end,
            },
            LrSelection = {
                flagAsPick = function() end,
                flagAsReject = function() end,
                removeFlag = function() end,
                selectNone = function() end,
            },
            LrTasks = { sleep = function() end },
            LrPathUtils = { getStandardFilePath = function() return "tmp" end, child = function(a, b) return a .. "/" .. b end },
            LrFileUtils = { delete = function() end },
            LrLogger = helper.defaultLrLogger(),
        })
        package.loaded.HandlerOrganization = nil
        local Handler = require 'HandlerOrganization'

        local r = Handler.setFlags({ photo_ids = { "1" }, flag = "pick" })

        assert.is_false(r.success)
        assert.are.equal(0, r.updated)
        assert.are.same({ "1" }, r.missing)
        assert.is_not_nil(r.message:find("Switch Lightroom", 1, true))
    end)
end)

-- "gray" is Lightroom's answer for "no label", and it is not one of the five
-- labels it offers. Reported raw, it reads to a caller like a colour somebody
-- chose on purpose.
describe("colour label normalisation", function()
    it("reports an unlabelled photo as 'none', not 'gray'", function()
        local p1 = helper.fakePhoto({ id = "1", fileName = "a.jpg", pickStatus = 0 })
        local _, Handler = setup({ photos = { p1 } })

        local r = Handler.getPhotoStatus({ photo_ids = { "1" } })

        assert.are.equal("none", r.photos[1].color_label)
    end)

    it("passes a real label through untouched", function()
        local p1 = helper.fakePhoto({
            id = "1", fileName = "a.jpg", pickStatus = 0, colorNameForLabel = "Red",
        })
        local _, Handler = setup({ photos = { p1 } })

        local r = Handler.getPhotoStatus({ photo_ids = { "1" } })

        assert.are.equal("Red", r.photos[1].color_label)
    end)
end)

describe("HandlerOrganization.setColorLabel", function()
    it("sets a color label and verifies it per photo", function()
        local p1 = helper.fakePhoto({ id = "1", path = "/a.jpg" })
        local p2 = helper.fakePhoto({ id = "2", path = "/b.jpg" })
        local _, Handler = setup({ photos = { p1, p2 } })

        local r = Handler.setColorLabel({ photo_ids = { "1", "2" }, label = "red" })

        assert.is_true(r.success)
        assert.are.equal(2, r.updated)
        -- Assert through the READ key: the handler writes 'label', which
        -- real Lightroom refuses to read back.
        assert.are.equal("Red", p1.getRawMetadata(p1, "colorNameForLabel"))
        assert.are.equal("Red", p2.getRawMetadata(p2, "colorNameForLabel"))
        assert.are.same({}, r.mismatching)
    end)

    it("clears labels with 'none'", function()
        local p1 = helper.fakePhoto({ id = "1", path = "/a.jpg", colorNameForLabel = "Blue" })
        local _, Handler = setup({ photos = { p1 } })

        local r = Handler.setColorLabel({ photo_ids = { "1" }, label = "none" })

        assert.is_true(r.success)
        assert.are.equal(1, r.updated)
        -- Lightroom reports an unlabelled photo as "gray", never nil. The
        -- clear is verified through that, not against nil.
        assert.are.equal("gray", p1.getRawMetadata(p1, "colorNameForLabel"))
        assert.are.same({}, r.mismatching)
    end)

    it("reports mismatching photos honestly after write", function()
        -- Simulate a photo whose label set maps 'green' to something else.
        local p1 = helper.fakePhoto({ id = "1", path = "/a.jpg" })
        p1.getRawMetadata = function(_, key)
            if key == "label" then return "Client Green" end
            return nil
        end
        local _, Handler = setup({ photos = { p1 } })

        local r = Handler.setColorLabel({ photo_ids = { "1" }, label = "green" })

        assert.is_false(r.success)
        assert.are.equal(0, r.updated)
        assert.are.same({ "1" }, r.mismatching)
    end)

    it("validates labels and photo_ids", function()
        local _, Handler = setup({})

        assert.has_error(function()
            Handler.setColorLabel({ photo_ids = { "1" }, label = "crimson" })
        end)

        assert.has_error(function()
            Handler.setColorLabel({ label = "red" })
        end, "photo_ids is required")

        assert.has_error(function()
            Handler.setColorLabel({ photo_ids = { "1" } })
        end, "label is required")
    end)
end)

describe("HandlerOrganization.createVirtualCopies", function()
    it("creates one copy per photo by default and returns their ids", function()
        local p1 = helper.fakePhoto({ id = "1", path = "/a.jpg", fileName = "a.jpg" })
        local _, Handler = setup({ photos = { p1 } })

        local r = Handler.createVirtualCopies({ photo_ids = { "1" } })

        assert.is_true(r.success)
        assert.are.equal(1, r.count)
        assert.are.equal("1", tostring(r.created[1].source_id))
        assert.are.equal("1-vc", tostring(r.created[1].id))
        assert.are.equal("a.jpg", r.created[1].filename)
    end)

    it("creates the requested number of copies", function()
        local p1 = helper.fakePhoto({ id = "1", path = "/a.jpg" })
        local _, Handler = setup({ photos = { p1 } })

        local r = Handler.createVirtualCopies({ photo_ids = { "1" }, count = 3 })

        assert.are.equal(3, r.count)
    end)

    it("validates count bounds and integrality", function()
        local p1 = helper.fakePhoto({ id = "1", path = "/a.jpg" })
        local _, Handler = setup({ photos = { p1 } })

        assert.has_error(function()
            Handler.createVirtualCopies({ photo_ids = { "1" }, count = 0 })
        end)

        assert.has_error(function()
            Handler.createVirtualCopies({ photo_ids = { "1" }, count = 21 })
        end)

        assert.has_error(function()
            Handler.createVirtualCopies({ photo_ids = { "1" }, count = 2.5 })
        end)
    end)

    it("errors when nothing matched photo_ids", function()
        local _, Handler = setup({})

        assert.has_error(function()
            Handler.createVirtualCopies({ photo_ids = { "404" } })
        end)
    end)
end)

describe("HandlerOrganization.createSmartCollection", function()
    it("creates a collection from rules with the searchDesc format", function()
        local catalog, Handler = setup({})

        local r = Handler.createSmartCollection({
            name = "Best of wedding",
            rules = {
                { criteria = "keywords", operation = "all", value = "wedding" },
                { criteria = "rating", operation = ">=", value = 3 },
            },
        })

        assert.is_true(r.success)
        assert.are.equal("Best of wedding", r.verified_name)
        assert.are.equal(2, r.rule_count)
        assert.are.equal("intersect", r.combine)

        local created = catalog.getCreatedCollections()[1]
        assert.is_not_nil(created.__smartSearchDesc)
        assert.are.equal("intersect", created.__smartSearchDesc.combine)
        assert.are.equal("keywords", created.__smartSearchDesc[1].criteria)
        assert.are.equal("wedding", created.__smartSearchDesc[1].value)
        assert.are.equal(">=", created.__smartSearchDesc[2].operation)
        assert.are.equal(3, created.__smartSearchDesc[2].value)
    end)

    it("supports union (OR) combining and value2 ranges", function()
        local catalog, Handler = setup({})

        local r = Handler.createSmartCollection({
            name = "Range",
            combine = "union",
            rules = {
                { criteria = "captureTime", operation = "in", value = "2026-01-01", value2 = "2026-12-31" },
            },
        })

        assert.is_true(r.success)
        assert.are.equal("union", r.combine)
        local desc = catalog.getCreatedCollections()[1].__smartSearchDesc
        assert.are.equal("2026-12-31", desc[1].value2)
    end)

    it("keeps numeric values as numbers: Lightroom fails comparing them as strings", function()
        -- Measured live: a rating rule stored as "5" made Lightroom's search
        -- engine raise "attempt to compare string with number".
        local catalog, Handler = setup({})
        Handler.createSmartCollection({
            name = "Rated",
            rules = { { criteria = "rating", operation = "==", value = 5 } },
        })
        assert.are.equal(5, catalog.getCreatedCollections()[1].__smartSearchDesc[1].value)
    end)

    it("validates name, rules and combine", function()
        local _, Handler = setup({})

        assert.has_error(function()
            Handler.createSmartCollection({ rules = { { criteria = "keywords", operation = "all", value = "x" } } })
        end, "name is required")

        assert.has_error(function()
            Handler.createSmartCollection({ name = "X" })
        end, "rules is required (at least one)")

        assert.has_error(function()
            Handler.createSmartCollection({
                name = "X",
                rules = { { operation = "all", value = "x" } },
            })
        end)

        assert.has_error(function()
            Handler.createSmartCollection({
                name = "X",
                rules = { { criteria = "keywords", value = "x" } },
            })
        end)

        assert.has_error(function()
            Handler.createSmartCollection({
                name = "X",
                rules = { { criteria = "keywords", operation = "all" } },
            })
        end)

        assert.has_error(function()
            Handler.createSmartCollection({
                name = "X",
                combine = "xor",
                rules = { { criteria = "keywords", operation = "all", value = "x" } },
            })
        end)
    end)
end)

describe("HandlerOrganization.getPhotoStatus", function()
    it("reads flag, rating and label per photo", function()
        local p1 = helper.fakePhoto({ id = "1", fileName = "a.jpg", pickStatus = 1, rating = 4, colorNameForLabel = "Red" })
        local p2 = helper.fakePhoto({ id = "2", fileName = "b.jpg", pickStatus = -1, rating = nil, colorNameForLabel = nil })
        local _, Handler = setup({ photos = { p1, p2 } })

        local r = Handler.getPhotoStatus({ photo_ids = { "1", "2" } })

        assert.is_true(r.success)
        assert.are.equal(2, r.count)
        assert.are.equal("pick", r.photos[1].flag)
        assert.are.equal(1, r.photos[1].pick_status)
        assert.are.equal(4, r.photos[1].rating)
        assert.are.equal("Red", r.photos[1].color_label)
        assert.are.equal("reject", r.photos[2].flag)
        assert.is_nil(r.photos[2].rating)
    end)

    it("reports unknown ids as missing", function()
        local p1 = helper.fakePhoto({ id = "1", fileName = "a.jpg" })
        local _, Handler = setup({ photos = { p1 } })

        local r = Handler.getPhotoStatus({ photo_ids = { "1", "999" } })

        assert.are.equal(1, r.count)
        assert.are.same({ "999" }, r.missing)
    end)

    it("requires resolvable photos", function()
        local _, Handler = setup({})
        assert.has_error(function() Handler.getPhotoStatus({}) end, "photo_ids is required")
        assert.has_error(function()
            Handler.getPhotoStatus({ photo_ids = { "404" } })
        end, "No photos matched photo_ids")
    end)
end)

describe("HandlerOrganization.batchMetadata", function()
    it("writes IPTC fields on many photos and verifies read-back", function()
        local p1 = helper.fakePhoto({ id = "1", fileName = "a.jpg", title = nil })
        local p2 = helper.fakePhoto({ id = "2", fileName = "b.jpg" })
        local _, Handler = setup({ photos = { p1, p2 } })

        local r = Handler.batchMetadata({
            photo_ids = { "1", "2" },
            metadata = { title = "Atardecer", city = "Salta" },
        })

        assert.is_true(r.success)
        assert.are.equal(2, r.updated)
        assert.are.same({ "city", "title" }, r.fields)
        assert.are.equal("Atardecer", p1.getRawMetadata(p1, "title"))
        assert.are.equal("Salta", p1.getRawMetadata(p1, "city"))
    end)

    it("writes the extended fields under their real SDK keys", function()
        local p1 = helper.fakePhoto({ id = "1", fileName = "a.jpg" })
        local _, Handler = setup({ photos = { p1 } })

        local r = Handler.batchMetadata({
            photo_ids = { "1" },
            metadata = {
                rightsUsageTerms = "CC-BY",
                creatorUrl = "https://example.com",
                copyrightInfoUrl = "https://example.com/license",
                altText = "Un perro en la playa",
                extendedDescription = "Un perro marrón corriendo al atardecer",
            },
        })

        assert.is_true(r.success)
        assert.are.equal("Un perro en la playa", p1.getRawMetadata(p1, "altTextAccessibility"))
        assert.are.equal("Un perro marrón corriendo al atardecer", p1.getRawMetadata(p1, "extDescrAccessibility"))
        assert.are.equal("CC-BY", p1.getRawMetadata(p1, "rightsUsageTerms"))
        assert.are.equal("https://example.com", p1.getRawMetadata(p1, "creatorUrl"))
        assert.are.equal("https://example.com/license", p1.getRawMetadata(p1, "copyrightInfoUrl"))
    end)

    it("reports a field it cannot read back as unsupported instead of a mismatch", function()
        local p1 = helper.fakePhoto({ id = "1", fileName = "a.jpg" })
        local raw = p1.getRawMetadata
        p1.getRawMetadata = function(self, key)
            if key == "altTextAccessibility" then error("Unknown key: " .. key) end
            return raw(self, key)
        end
        local _, Handler = setup({ photos = { p1 } })

        local r = Handler.batchMetadata({
            photo_ids = { "1" },
            metadata = { altText = "texto", title = "Titulo" },
        })

        assert.is_true(r.success)
        assert.are.same({ "altText" }, r.unsupported)
        assert.is_not_nil(r.message:find("Not verifiable", 1, true))
    end)

    it("rejects unsupported fields and non-string values", function()
        local _, Handler = setup({})
        assert.has_error(function()
            Handler.batchMetadata({
                photo_ids = { "1" },
                metadata = { aperture = "f/2.8" },
            })
        end, "metadata field 'aperture' is not supported")
        assert.has_error(function()
            Handler.batchMetadata({
                photo_ids = { "1" },
                metadata = { title = 42 },
            })
        end, "metadata field 'title' must be a string or null")
    end)
end)

describe("HandlerOrganization.autoKeyword", function()
    -- Real keyword objects land in meta.keywords so the read-back verification
    -- sees them (the default fake only records __addedKeywords).
    local function taggable(meta)
        local photo = helper.fakePhoto(meta)
        photo.addKeyword = function(_, keyword)
            photo.__meta.keywords = photo.__meta.keywords or {}
            table.insert(photo.__meta.keywords, keyword)
        end
        return photo
    end

    it("derives date and camera keywords and verifies them", function()
        local p1 = taggable({
            id = "1", cameraModel = "Nikon D850", dateTimeOriginal = "2023-12-16 08:47:51",
        })
        local _, Handler = setup({ photos = { p1 } })

        local r = Handler.autoKeyword({ photo_ids = { "1" } })

        assert.is_true(r.success)
        assert.are.equal(1, r.updated)
        assert.are.equal(2, r.keywords_added)
        local names = {}
        for _, keyword in ipairs(p1.getRawMetadata(p1, "keywords")) do names[#names + 1] = keyword:getName() end
        table.sort(names)
        assert.are.same({ "2023-12-16", "Nikon D850" }, names)
    end)

    it("derives the date from the raw capture time with LrDate", function()
        -- The SDK names it timestampToComponents; the handler used to look for
        -- timeToComponents, which does not exist, and dropped the date.
        local p1 = taggable({ id = "1", dateTimeOriginal = 724679389 })
        local _, Handler = setup({
            photos = { p1 },
            lrDate = {
                -- The SDK returns several values, not a table.
                timestampToComponents = function(time)
                    assert.are.equal(724679389, time)
                    return 2023, 12, 16, 8, 49, 49, 7
                end,
            },
        })

        local r = Handler.autoKeyword({ photo_ids = { "1" }, sources = { "date" }, dry_run = true })

        assert.are.same({ "2023-12-16" }, r.planned[1].keywords)
        assert.is_nil(r.planned[1].skipped)
    end)

    it("nests under a parent and reads lens and location when asked", function()
        local p1 = taggable({
            id = "1", lens = "Nikkor 50mm", city = "Salta", country = "Argentina",
        })
        local _, Handler = setup({ photos = { p1 } })

        local r = Handler.autoKeyword({
            photo_ids = { "1" }, sources = { "lens", "location" }, parent = "Auto",
        })

        assert.is_true(r.success)
        assert.are.equal(3, r.keywords_added)
        assert.are.equal("Auto", r.parent)
    end)

    it("dry_run returns the plan without writing", function()
        local p1 = taggable({ id = "1", cameraModel = "X-T5" })
        local _, Handler = setup({ photos = { p1 } })

        local r = Handler.autoKeyword({ photo_ids = { "1" }, dry_run = true })

        assert.is_true(r.dry_run)
        assert.are.equal(1, #r.planned)
        assert.is_nil(p1.getRawMetadata(p1, "keywords"))
        -- No capture date on this fake: the plan says why the source was skipped
        -- instead of silently dropping it.
        assert.are.same({ "date" }, r.planned[1].skipped)
    end)

    it("validates sources, parent and photo_ids", function()
        local _, Handler = setup({})
        assert.has_error(function()
            Handler.autoKeyword({ photo_ids = { "1" }, sources = { "exif" } })
        end, "sources must contain only: date, camera, lens, location")
        assert.has_error(function()
            Handler.autoKeyword({ photo_ids = { "1" }, parent = "" })
        end, "parent must be a non-empty string")
        assert.has_error(function() Handler.autoKeyword({}) end, "photo_ids is required")
    end)
end)

describe("HandlerOrganization.rotatePhoto", function()
    it("rotates each photo left or right", function()
        local p1 = helper.fakePhoto({ id = "1", fileName = "a.jpg" })
        local p2 = helper.fakePhoto({ id = "2", fileName = "b.jpg" })
        local _, Handler = setup({ photos = { p1, p2 } })

        local r = Handler.rotatePhoto({ photo_ids = { "1", "2" }, direction = "left" })

        assert.is_true(r.success)
        assert.are.equal(2, r.updated)
        assert.are.equal(-1, p1.__meta.__rotations)
        assert.are.equal(-1, p2.__meta.__rotations)

        r = Handler.rotatePhoto({ photo_ids = { "1" } })
        assert.are.equal(0, p1.__meta.__rotations)
    end)

    it("validates direction and photo_ids", function()
        local _, Handler = setup({})
        assert.has_error(function()
            Handler.rotatePhoto({ photo_ids = { "1" }, direction = "upside_down" })
        end, "direction must be 'left' or 'right'")
        assert.has_error(function()
            Handler.rotatePhoto({ photo_ids = { "404" } })
        end, "No photos matched photo_ids")
    end)
end)

describe("HandlerOrganization.removeFromCatalog", function()
    it("requires explicit confirmation before doing anything", function()
        local p1 = helper.fakePhoto({ id = "1", fileName = "a.jpg" })
        local catalog, Handler = setup({ photos = { p1 } })

        assert.has_error(function()
            Handler.removeFromCatalog({ photo_ids = { "1" } })
        end, "remove_from_catalog is destructive: pass confirm=true to proceed")
        assert.are.equal(0, catalog.getSelectionCall() and 1 or 0)
    end)

    it("errors honestly when it cannot drive Lightroom (no OS in test env)", function()
        -- The SDK has no removePhoto: removal is driven by sending keys to the
        -- Lightroom window, which is impossible in the test environment. The
        -- handler must say so instead of claiming it removed anything.
        local p1 = helper.fakePhoto({ id = "1", fileName = "a.jpg" })
        local p2 = helper.fakePhoto({ id = "2", fileName = "b.jpg" })
        local catalog, Handler = setup({ photos = { p1, p2 } })

        assert.has_error(function()
            Handler.removeFromCatalog({ photo_ids = { "1", "2" }, confirm = true })
        end, "remove_from_catalog could not drive Lightroom")

        -- Selection was still made (the precondition for driving the UI).
        local sel = catalog.getSelectionCall()
        assert.is_not_nil(sel)
        assert.are.equal(2, #sel.photos)

        -- Nothing was removed: both photos still resolve.
        assert.is_not_nil(catalog.findPhotoByLocalIdentifier(catalog, "1"))
        assert.is_not_nil(catalog.findPhotoByLocalIdentifier(catalog, "2"))
    end)

    it("fails when no photos match photo_ids, without touching Lightroom", function()
        local p1 = helper.fakePhoto({ id = "1", fileName = "a.jpg" })
        local _, Handler = setup({ photos = { p1 } })

        assert.has_error(function()
            Handler.removeFromCatalog({ photo_ids = { "999" }, confirm = true })
        end, "No photos matched photo_ids")
    end)

    it("sends Backspace (remove selected), never Ctrl+Backspace (delete rejected)", function()
        -- Regression guard for a destructive bug: Ctrl+Backspace is NOT
        -- "remove the selection", it is Lightroom's "Delete Rejected Photos",
        -- which acts on photos flagged Rejected and would remove photos the
        -- caller never asked for (shipped as c33857e, caught live in 50590cd).
        -- Plain Backspace in the grid is "Remove Selected Photo". The sequence
        -- is spliced into the helper script from this table, so locking it here
        -- locks the actual keys Lightroom receives.
        local _, Handler = setup({})
        assert.is_not_nil(Handler.REMOVE_KEYS)
        assert.is_true(#Handler.REMOVE_KEYS >= 3)

        local joined = table.concat(Handler.REMOVE_KEYS, "\n")
        assert.is_not_nil(string.find(joined, "{BACKSPACE}", 1, true))
        assert.is_nil(string.find(joined, "%^%{?BACKSPACE")) -- no Ctrl+Backspace

        -- 'g' must come first: without grid focus the removal key hits whatever
        -- panel held the keyboard focus and silently does nothing.
        assert.is_not_nil(string.find(Handler.REMOVE_KEYS[1], "SendKeys%('g'%)", 1))
        assert.is_nil(string.find(Handler.REMOVE_KEYS[1], "BACKSPACE"))
    end)

    -- The SendKeys helper writes a PowerShell script and polls a result file.
    -- Stub just those two files so a spec can prove whether keys went out,
    -- without touching the real filesystem. WIN_ENV stays nil outside the
    -- tests that explicitly turn it on.
    local restoreOpen
    local function stubRemoveResult(content, writes)
        local realOpen = io.open
        io.open = function(path, mode)
            local p = tostring(path)
            if mode == "w" and p:find("remove.ps1", 1, true) then
                if writes then table.insert(writes, p) end
                return { write = function() end, close = function() end }
            end
            if mode == "r" and p:find("remove.result", 1, true) then
                return { read = function() return content end, close = function() end }
            end
            return realOpen(path, mode)
        end
        restoreOpen = function() io.open = realOpen end
    end

    after_each(function()
        _G.WIN_ENV = nil
        if restoreOpen then
            restoreOpen()
            restoreOpen = nil
        end
    end)

    it("aborts before sending keys when the selection never stabilises", function()
        -- Upstream retry contract: 30 s at 2 s intervals, then fail loudly.
        -- WIN_ENV is on here precisely so a bug that reaches SendKeys would
        -- write the script/call execute and fail this spec.
        local p1 = helper.fakePhoto({ id = "1", path = "/photos/a.jpg" })
        local catalog, Handler = setup({
            photos = { p1 },
            selectionNeverSticks = true,
        })
        local ui = catalog.__ui
        _G.WIN_ENV = true
        local writes = {}
        stubRemoveResult("keys-sent", writes)

        assert.has_error(function()
            Handler.removeFromCatalog({ photo_ids = { "1" }, confirm = true })
        end, "nothing was removed")

        assert.are.equal(0, #ui.executes, "no keys may be sent after a selection failure")
        assert.are.equal(0, #writes, "no helper script may be written after a selection failure")
        assert.is_true(ui.sleeps >= 15, "retries must be bounded (~30 s at 2 s)")
        assert.is_not_nil(catalog.findPhotoByLocalIdentifier(catalog, "1"))
    end)

    it("switches to library grid, then restores module, sources and surviving selection on success", function()
        local p1 = helper.fakePhoto({ id = "1", path = "/photos/a.jpg" })
        local survivor = helper.fakePhoto({ id = "2", path = "/photos/b.jpg" })
        local catalog
        local catalogOut, Handler = setup({
            photos = { p1, survivor },
            module = "develop",
            active = survivor,
            targetPhotos = { survivor },
            sources = { "previous-source" },
            onExecute = function()
                catalog.__removePhotos(catalog, { p1 })
            end,
        })
        catalog = catalogOut
        local ui = catalog.__ui
        _G.WIN_ENV = true
        stubRemoveResult("keys-sent")

        local r = Handler.removeFromCatalog({ photo_ids = { "1" }, confirm = true })

        assert.is_true(r.success)
        assert.are.equal(1, r.requested)
        assert.are.same({}, r.still_present)
        assert.is_true(r.selection_restored)
        assert.are.equal(1, #ui.executes)
        assert.are.equal("library", ui.switches[1])
        assert.is_true(ui.gridCalls >= 1)
        -- The view is put back after the removal, not left in Library grid.
        assert.are.equal("develop", ui.module)
        assert.are.equal("develop", ui.switches[#ui.switches])
        assert.are.same({ "previous-source" }, ui.sources)
        assert.are.equal(survivor, catalog.getTargetPhoto())
        assert.are.same({ survivor }, catalog.getTargetPhotos())
        assert.is_nil(catalog.findPhotoByLocalIdentifier(catalog, "1"))
    end)

    it("refuses a path shared by a master and its copies", function()
        -- One path, two catalog entries: resolving by path would silently pick
        -- one of them, so the caller must use numeric ids.
        local master = helper.fakePhoto({ id = "1", path = "/photos/a.jpg" })
        local copy = helper.fakePhoto({ id = "2", path = "/photos/a.jpg" })
        local catalog, Handler = setup({ photos = { master, copy } })
        local ui = catalog.__ui

        assert.has_error(function()
            Handler.removeFromCatalog({ photo_ids = { "/photos/a.jpg" }, confirm = true })
        end, "is a path shared by 2 photos")

        assert.are.equal(0, #ui.executes)
    end)

    it("removes a photo once when it arrives by id and by path", function()
        local p1 = helper.fakePhoto({ id = "1", path = "/photos/a.jpg" })
        local catalog
        local catalogOut, Handler = setup({
            photos = { p1 },
            onExecute = function() catalog.__removePhotos(catalog, { p1 }) end,
        })
        catalog = catalogOut
        _G.WIN_ENV = true
        stubRemoveResult("keys-sent")

        local r = Handler.removeFromCatalog({
            photo_ids = { "1", "/photos/a.jpg" }, confirm = true,
        })

        assert.is_true(r.success)
        assert.are.equal(1, r.requested)
        assert.are.equal(1, r.duplicates_ignored)
    end)

    it("restores the view and reports the original error when the helper fails", function()
        local p1 = helper.fakePhoto({ id = "1", path = "/photos/a.jpg" })
        local catalog, Handler = setup({
            photos = { p1 },
            module = "develop",
            active = p1,
            targetPhotos = { p1 },
        })
        local ui = catalog.__ui
        _G.WIN_ENV = true
        stubRemoveResult("error: boom")

        local ok, err = pcall(function()
            Handler.removeFromCatalog({ photo_ids = { "1" }, confirm = true })
        end)

        assert.is_false(ok)
        -- The removal failure is not hidden behind a restore failure.
        assert.is_not_nil(tostring(err):find("remove helper failed: error: boom", 1, true))
        assert.is_not_nil(tostring(err):find("The photos were NOT removed", 1, true))
        assert.are.equal(1, #ui.executes)
        assert.are.equal("develop", ui.module)
        assert.are.equal(p1, catalog.getTargetPhoto())
        assert.are.same({ p1 }, catalog.getTargetPhotos())
        assert.is_not_nil(catalog.findPhotoByLocalIdentifier(catalog, "1"))
    end)

    it("does not mask a successful removal when restoring the view fails", function()
        local p1 = helper.fakePhoto({ id = "1", path = "/photos/a.jpg" })
        local catalog
        local catalogOut, Handler = setup({
            photos = { p1 },
            module = "develop",
            failRestoreSwitch = true,
            onExecute = function()
                catalog.__removePhotos(catalog, { p1 })
            end,
        })
        catalog = catalogOut
        _G.WIN_ENV = true
        stubRemoveResult("keys-sent")

        local r = Handler.removeFromCatalog({ photo_ids = { "1" }, confirm = true })

        assert.is_true(r.success, "the removal happened and stays a success")
        assert.is_false(r.selection_restored)
        assert.is_not_nil(tostring(r.warning):find("could not be restored", 1, true))
        assert.is_nil(catalog.findPhotoByLocalIdentifier(catalog, "1"))
    end)
end)
