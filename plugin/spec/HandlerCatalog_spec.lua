local helper = require 'spec_helper'

local function setup(opts)
    opts = opts or {}
    local catalog = helper.fakeCatalog(opts)
    helper.installImport({
        LrApplication = { activeCatalog = function() return catalog end },
        LrLogger = helper.defaultLrLogger(),
        LrTasks = { sleep = function() end, pcall = function(fn, ...) return pcall(fn, ...) end },
    })
    package.loaded.HandlerCatalog = nil
    local Handler = require 'HandlerCatalog'
    return Handler, catalog
end

describe("HandlerCatalog.getFolderPhotos", function()
    it("lists one folder's photos with paging", function()
        local p1 = helper.fakePhoto({ id = "1", path = "/f/a.jpg", fileName = "a.jpg", rating = 5 })
        local p2 = helper.fakePhoto({ id = "2", path = "/f/b.jpg", fileName = "b.jpg" })
        local Handler, _ = setup({
            folders = {
                helper.fakeFolder({ name = "f", path = "C:/fotos/f", photos = { p1, p2 } }),
            },
        })

        local r = Handler.getFolderPhotos({ folder_path = "C:/fotos/f", limit = 1 })

        assert.is_true(r.success)
        assert.are.equal(2, r.count)
        assert.are.equal(1, #r.photos)
        assert.are.equal("1", r.photos[1].id)
        assert.is_true(r.has_more)
    end)

    it("errors on an unknown folder and requires the path", function()
        local Handler = setup({})
        assert.has_error(function() Handler.getFolderPhotos({}) end, "folder_path is required")
        assert.has_error(function()
            Handler.getFolderPhotos({ folder_path = "C:/nope" })
        end, "Folder not found: C:/nope")
    end)
end)

describe("HandlerCatalog.renameKeyword", function()
    local function tree()
        local children = {}
        local animals = helper.fakeKeyword("Animals", 0, { id = "kw-a", children = children })
        local cat = helper.fakeKeyword("Cat", 3, { id = "kw-cat", parent = animals })
        table.insert(children, cat)
        return { animals }, cat
    end

    it("renames by full path, ignoring case, and keeps the tree", function()
        local keywords, cat = tree()
        local Handler = setup({ keywords = keywords })

        local r = Handler.renameKeyword({ keyword = "animals|cat", new_name = "Feline" })

        assert.is_true(r.success)
        assert.are.equal("Animals|Cat", r.old_path)
        assert.are.equal("Animals|Feline", r.new_path)
        assert.are.equal(3, r.photo_count)
        assert.are.equal("Feline", cat:getName())
    end)

    it("refuses a sibling conflict and a path as the new name", function()
        local keywords, cat = tree()
        cat.setAttributes = function() return false end
        local Handler = setup({ keywords = keywords })

        assert.has_error(function()
            Handler.renameKeyword({ keyword = "Cat", new_name = "Perro" })
        end, "Lightroom refused the rename: a sibling keyword already has that name")
        assert.has_error(function()
            Handler.renameKeyword({ keyword = "Cat", new_name = "Animals|Perro" })
        end, "new_name must be a single name, not a path")
    end)

    it("rejects an ambiguous bare name and an unknown keyword", function()
        -- Two nested "Cat" nodes under different parents: no top-level path
        -- can disambiguate the bare name.
        local animalChildren, dogChildren = {}, {}
        local animals = helper.fakeKeyword("Animals", 0, { id = "kw-a", children = animalChildren })
        local dogs = helper.fakeKeyword("Dogs", 0, { id = "kw-d", children = dogChildren })
        table.insert(animalChildren, helper.fakeKeyword("Cat", 1, { id = "kw-c1", parent = animals }))
        table.insert(dogChildren, helper.fakeKeyword("Cat", 1, { id = "kw-c2", parent = dogs }))
        local Handler = setup({ keywords = { animals, dogs } })

        assert.has_error(function()
            Handler.renameKeyword({ keyword = "Cat", new_name = "X" })
        end, "Keyword name is ambiguous: 'Cat' matches several nodes. Use a 'Parent|Child' path.")
        assert.has_error(function()
            Handler.renameKeyword({ keyword = "Nope", new_name = "X" })
        end, "Keyword not found: Nope")
    end)
end)

describe("HandlerCatalog.removeKeywordSubtree", function()
    it("detaches the whole subtree from the given photos and verifies", function()
        local children = {}
        local animals = helper.fakeKeyword("Animals", 0, { id = "kw-a", children = children })
        local cat = helper.fakeKeyword("Cat", 0, { id = "kw-cat", parent = animals })
        table.insert(children, cat)
        local dog = helper.fakeKeyword("Dog", 0, { id = "kw-dog" })
        local p1 = helper.fakePhoto({ id = "1", keywords = { cat, dog } })
        local Handler = setup({ photos = { p1 }, keywords = { animals, dog } })

        local r = Handler.removeKeywordSubtree({ parent = "Animals", photo_ids = { "1" } })

        assert.is_true(r.success)
        assert.are.equal(1, r.updated)
        assert.are.equal(1, r.removed)
        assert.are.same({ dog }, p1.getRawMetadata(p1, "keywords"))
    end)

    it("works catalog-wide and rejects combining it with photo_ids", function()
        local parent = helper.fakeKeyword("AI Keywords", 0, { id = "kw-ai" })
        local p1 = helper.fakePhoto({ id = "1", keywords = { parent } })
        parent.getPhotos = function() return { p1 } end
        local Handler = setup({ keywords = { parent } })

        assert.has_error(function()
            Handler.removeKeywordSubtree({ parent = "AI Keywords", photo_ids = { "1" }, catalog_wide = true })
        end, "photo_ids and catalog_wide cannot be used together")

        local r = Handler.removeKeywordSubtree({ parent = "AI Keywords", catalog_wide = true })
        assert.is_true(r.success)
        assert.are.equal(1, r.updated)
    end)

    it("requires a target and an existing parent", function()
        local Handler = setup({})
        assert.has_error(function() Handler.removeKeywordSubtree({ parent = "X" }) end,
            "photo_ids is required unless catalog_wide is true")
        assert.has_error(function()
            Handler.removeKeywordSubtree({ parent = "X", photo_ids = { "1" } })
        end, "Keyword not found: X")
    end)

    it("fails honestly when Lightroom keeps the assignment", function()
        -- Measured shape of a refused removal: removeKeyword does nothing.
        local parent = helper.fakeKeyword("Tags", 0, { id = "kw-t" })
        local p1 = helper.fakePhoto({ id = "1", keywords = { parent } })
        p1.removeKeyword = function() end
        local Handler = setup({ photos = { p1 }, keywords = { parent } })

        assert.has_error(function()
            Handler.removeKeywordSubtree({ parent = "Tags", photo_ids = { "1" } })
        end, "Lightroom kept 1 keyword assignment(s) of the subtree")
    end)
end)

describe("HandlerCatalog.listFolders", function()
    it("lists root folders with photo counts", function()
        local p1 = helper.fakePhoto({ id = "1", fileName = "a.jpg" })
        local p2 = helper.fakePhoto({ id = "2", fileName = "b.jpg" })
        local Handler, _ = setup({
            folders = {
                helper.fakeFolder({ name = "2025", path = "C:/fotos/2025", photos = { p1, p2 } }),
                helper.fakeFolder({ name = "2026", path = "C:/fotos/2026", photos = {} }),
            },
        })

        local r = Handler.listFolders({})

        assert.is_true(r.success)
        assert.are.equal(2, r.count)
        assert.are.equal("2025", r.folders[1].name)
        assert.are.equal("C:/fotos/2025", r.folders[1].id)
        assert.are.equal(2, r.folders[1].photo_count)
        assert.are.equal(0, r.folders[2].photo_count)
        assert.is_nil(r.folders[1].subfolders)
    end)

    it("walks subfolders when include_subfolders is set", function()
        local p1 = helper.fakePhoto({ id = "1", fileName = "a.jpg" })
        local child = helper.fakeFolder({
            name = "enero", path = "C:/fotos/2026/enero", photos = { p1 },
        })
        local Handler, _ = setup({
            folders = {
                helper.fakeFolder({
                    name = "2026", path = "C:/fotos/2026", photos = {},
                    children = { child },
                }),
            },
        })

        local r = Handler.listFolders({ include_subfolders = true })

        assert.is_true(r.success)
        assert.are.equal(1, r.folders[1].total_photo_count)
        assert.are.equal(1, #r.folders[1].subfolders)
        assert.are.equal("enero", r.folders[1].subfolders[1].name)
        assert.are.equal(1, r.folders[1].subfolders[1].depth)
    end)
end)

describe("HandlerCatalog.listKeywords", function()
    it("lists top-level keywords sorted by name with photo counts", function()
        local Handler, _ = setup({
            keywords = {
                helper.fakeKeyword("playa", 4),
                helper.fakeKeyword("montaña", 12),
                helper.fakeKeyword("atardecer", 0),
            },
        })

        local r = Handler.listKeywords({})

        assert.is_true(r.success)
        assert.are.equal(3, r.count)
        assert.are.equal("atardecer", r.keywords[1].name)
        assert.are.equal("montaña", r.keywords[2].name)
        assert.are.equal("playa", r.keywords[3].name)
        assert.are.equal(12, r.keywords[2].photo_count)
    end)
end)

describe("HandlerCatalog.manageViewFilter", function()
    it("reads the current filter", function()
        local Handler, catalog = setup({})
        catalog.setViewFilter(catalog, { combine = "intersect" })

        local r = Handler.manageViewFilter({})

        assert.is_true(r.success)
        assert.are.equal("get", r.action)
        assert.is_true(r.has_filter)
    end)

    it("reports no filter when none is active", function()
        local Handler, _ = setup({})

        local r = Handler.manageViewFilter({})

        assert.is_true(r.success)
        assert.is_false(r.has_filter)
    end)

    it("applies rules to the grid filter", function()
        local Handler, catalog = setup({})

        local r = Handler.manageViewFilter({
            action = "set",
            rules = {
                { criteria = "rating", operation = ">=", value = 3 },
                { criteria = "keywords", operation = "all", value = "boda" },
            },
        })

        assert.is_true(r.success)
        assert.are.equal(1, catalog.getViewFilterCallCount())
        local applied = catalog.getViewFilterHistory()[1]
        assert.are.equal("intersect", applied.combine)
        assert.are.equal("3", applied[1].value)
        assert.are.equal("boda", applied[2].value)
    end)

    it("clears the filter", function()
        local Handler, catalog = setup({})

        local r = Handler.manageViewFilter({ action = "clear" })

        assert.is_true(r.success)
        assert.are.equal(1, catalog.getViewFilterCallCount())
    end)

    it("validates action, rules shape and combine", function()
        local Handler, _ = setup({})

        assert.has_error(function() Handler.manageViewFilter({ action = "apply" }) end,
            "action must be 'get', 'set' or 'clear'")
        assert.has_error(function() Handler.manageViewFilter({ action = "set" }) end,
            "rules is required when action is 'set'")
        assert.has_error(function()
            Handler.manageViewFilter({
                action = "set",
                rules = { { criteria = "rating" } },
            })
        end, "rules[1].operation is required (e.g. 'all', 'any', '==', '>=', 'in', 'startsWith')")
        assert.has_error(function()
            Handler.manageViewFilter({
                action = "set",
                combine = "xor",
                rules = { { criteria = "rating", operation = ">=", value = 3 } },
            })
        end, "combine must be 'intersect' (AND, default) or 'union' (OR)")
    end)
end)
