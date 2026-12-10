local helper = require 'spec_helper'

-- Preset files on disk are read as TEXT (never executed), so the spec fakes
-- the filesystem with an in-memory tree.
local ROOT = "HOME/AppData/Roaming/Adobe/Lightroom/Export Presets"

local JPEG_PRESET = [[
s = {
	id = "E9DD6936-A418-4B0A-B527-BD1957B8255B",
	internalName = "Instagram",
	title = "Instagram",
	type = "Export",
	value = {
		exportServiceProvider = "com.adobe.ag.export.file",
		export_destinationType = "pictures",
		export_destinationPathSuffix = "11-5-23",
		format = "JPEG",
		jpeg_limitSize = 2048,
		jpeg_quality = 80,
		jpeg_useLimitSize = true,
		size_doConstrain = false,
		size_percentage = 100,
		size_resolution = 240,
		size_resolutionUnits = "inch",
		tokens = "{{date_YYYYMMDD}}-{{image_name}}",
	},
	version = 0,
}
]]

local PUBLISH_PRESET = [[
s = {
	id = "11111111-2222-3333-4444-555555555555",
	title = ZSTR "$$$/AgExport/Preset/ToSmugMug=To SmugMug",
	type = "Export",
	value = {
		exportServiceProvider = "com.adobe.ag.export.smugmug",
		format = "JPEG",
	},
}
]]

local NOT_EXPORT = [[
s = {
	id = "99999999-2222-3333-4444-555555555555",
	internalName = "A develop preset",
	type = "Develop",
	value = {},
}
]]

local function setup(opts)
    opts = opts or {}
    local tree = {
        [ROOT] = "directory",
        [ROOT .. "/Ajustes"] = "directory",
        [ROOT .. "/PAR"] = "directory",
        [ROOT .. "/Ajustes/Instagram.lrtemplate"] = "file",
        [ROOT .. "/Ajustes/SmugMug.lrtemplate"] = "file",
        [ROOT .. "/Ajustes/NotExport.lrtemplate"] = "file",
        [ROOT .. "/PAR/Fotos RPA.lrtemplate"] = "file",
        [ROOT .. "/Ajustes/notes.txt"] = "file",
    }
    if opts.noRoot then tree[ROOT] = nil end
    local contents = {
        [ROOT .. "/Ajustes/Instagram.lrtemplate"] = JPEG_PRESET,
        [ROOT .. "/Ajustes/SmugMug.lrtemplate"] = PUBLISH_PRESET,
        [ROOT .. "/Ajustes/NotExport.lrtemplate"] = NOT_EXPORT,
        [ROOT .. "/PAR/Fotos RPA.lrtemplate"] = nil, -- unreadable file
    }
    local children = {}
    for path, kind in pairs(tree) do
        local parent, name = path:match("^(.*)/([^/]+)$")
        if parent then
            children[parent] = children[parent] or {}
            table.insert(children[parent], name)
        end
    end
    helper.installImport({
        LrPathUtils = {
            getStandardFilePath = function() return "HOME" end,
            child = function(parent, name) return parent .. "/" .. name end,
        },
        LrFileUtils = {
            exists = function(path) return tree[path] or false end,
            -- The real SDK returns an ITERATOR, not a table.
            directoryEntries = function(path)
                local list = children[path] or {}
                local index = 0
                return function()
                    index = index + 1
                    return list[index]
                end
            end,
            readFile = function(path)
                if contents[path] == nil then error("cannot read " .. path) end
                return contents[path]
            end,
        },
    })
    package.loaded.ExportPresets = nil
    return require 'ExportPresets'
end

describe("ExportPresets.list", function()
    it("lists the Export presets with their settings", function()
        local Presets = setup()
        local presets = Presets.list()

        -- The non-Export file and the unreadable one are skipped.
        assert.are.equal(2, #presets)
        assert.are.equal("Instagram", presets[1].title)
        assert.are.equal("Ajustes", presets[1].folder)
        assert.are.equal("JPEG", presets[1].format)
        assert.are.equal(80, presets[1].quality)
        assert.is_true(presets[1].usable)
        assert.are.equal("pictures", presets[1].destination)
        assert.are.equal("{{date_YYYYMMDD}}-{{image_name}}", presets[1].file_naming)
        assert.is_true(presets[1].size.limit_size)
        assert.are.equal(2048, presets[1].size.limit_px)
    end)

    it("marks presets that cannot export to disk as unusable", function()
        local Presets = setup()
        local byTitle = {}
        for _, preset in ipairs(Presets.list()) do byTitle[preset.title] = preset end

        local smugmug = byTitle["To SmugMug"]
        assert.is_not_nil(smugmug)
        assert.is_false(smugmug.usable)
        assert.is_not_nil(smugmug.unusable_reason:find("com.adobe.ag.export.smugmug", 1, true))
    end)

    it("filters by folder", function()
        local Presets = setup()
        assert.are.equal(0, #Presets.list("PAR")) -- its only preset is unreadable
        assert.are.equal(2, #Presets.list("Ajustes"))
    end)

    it("returns nothing when the presets folder does not exist", function()
        local Presets = setup({ noRoot = true })
        assert.are.same({}, Presets.list())
    end)
end)
