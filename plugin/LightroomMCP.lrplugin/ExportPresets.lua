local LrFileUtils = import 'LrFileUtils'
local LrPathUtils = import 'LrPathUtils'

-- Reads the export presets Lightroom has saved on disk. The SDK has no API
-- for them, so the .lrtemplate files are parsed as TEXT -- never executed.
-- Their format is Lua-like but not Lua (`title = ZSTR "..."`), so a tolerant
-- line parser extracts the handful of fields that matter and omits the rest
-- instead of failing.

local ExportPresets = {}

local function rootCandidates()
    local home = LrPathUtils.getStandardFilePath("home")
    local function join(...)
        local path = home
        for _, part in ipairs({ ... }) do path = LrPathUtils.child(path, part) end
        return path
    end
    return {
        -- Windows
        join("AppData", "Roaming", "Adobe", "Lightroom", "Export Presets"),
        -- macOS
        join("Library", "Application Support", "Adobe", "Lightroom", "Export Presets"),
    }
end

-- The preset file is `s = { ... }`; values may be plain, quoted, ZSTR-wrapped
-- or booleans. Unparseable values are returned as their raw text.
local function parseValue(raw)
    local value = raw:gsub("^%s+", ""):gsub("%s+$", ""):gsub("[,;]%s*$", "")
    local number = tonumber(value)
    if number ~= nil then return number end
    if value == "true" then return true end
    if value == "false" then return false end
    local zstr = value:match('^ZSTR%s+"(.-)"$')
    if zstr then
        -- Localized: "$$$/AgExport/Preset/Key=Display name"
        return zstr:match("=(.+)$") or zstr
    end
    local quoted = value:match('^"(.-)"$')
    if quoted ~= nil then return quoted end
    return value
end

local function field(content, name)
    local raw = content:match("\n[ \t]*" .. name .. "[ \t]*=%s*([^\n]*)")
    if raw == nil then return nil end
    return parseValue(raw)
end

local function parsePreset(path, folder)
    local ok, content = pcall(LrFileUtils.readFile, path)
    if not ok or type(content) ~= "string" then return nil end
    if field(content, "type") ~= "Export" then return nil end

    local provider = field(content, "exportServiceProvider")
    local preset = {
        file = path,
        folder = folder,
        id = field(content, "id"),
        title = field(content, "internalName") or field(content, "title"),
        format = field(content, "format"),
        quality = field(content, "jpeg_quality"),
        file_naming = field(content, "tokens"),
        destination = field(content, "export_destinationPathPrefix")
            or field(content, "export_destinationType"),
        size = {
            do_constrain = field(content, "size_doConstrain"),
            percentage = field(content, "size_percentage"),
            limit_size = field(content, "jpeg_useLimitSize"),
            limit_px = field(content, "jpeg_limitSize"),
            resolution = field(content, "size_resolution"),
            resolution_units = field(content, "size_resolutionUnits"),
        },
        usable = provider == "com.adobe.ag.export.file",
    }
    if not preset.usable then
        preset.unusable_reason = "Not a hard-drive export (service: " .. tostring(provider) .. ")"
    end
    return preset
end

local function walk(directory, label, files, diagnostics)
    -- The documented shape is an ITERATOR whose handle stays open until the
    -- loop ends; some builds hand back a plain array instead. Accept both,
    -- collect the names first and recurse afterwards, and keep the real error
    -- in the diagnostics instead of swallowing it.
    local names = {}
    local ok, err = pcall(function()
        local entries = LrFileUtils.directoryEntries(directory)
        diagnostics.entries_type = diagnostics.entries_type or type(entries)
        if type(entries) == "function" then
            for name in entries do names[#names + 1] = name end
        elseif type(entries) == "table" then
            for _, name in ipairs(entries) do names[#names + 1] = name end
        end
    end)
    if not ok then
        diagnostics.error = tostring(err)
        return
    end

    for _, name in ipairs(names) do
        local text = tostring(name)
        -- Entries can be bare names or full paths.
        local full = text:find("[/\\]") and text or LrPathUtils.child(directory, text)
        local leaf = full:match("([^/\\]+)$") or text
        local kind = LrFileUtils.exists(full)
        if kind == "directory" then
            walk(full, label == "" and leaf or (label .. "/" .. leaf), files, diagnostics)
        elseif kind == "file" and leaf:lower():match("%.lrtemplate$") then
            files[#files + 1] = { file = full, folder = label }
        end
    end
end

-- Returns the presets (optionally only one folder), sorted by folder + title,
-- plus diagnostics: where it looked and how many files it saw. A read-only
-- tool that silently returns nothing is indistinguishable from "no presets",
-- and the two have different fixes.
function ExportPresets.list(folderFilter)
    local candidates = rootCandidates()
    local diagnostics = { roots = candidates, root = nil, files = 0, parsed = 0 }

    local root
    for _, candidate in ipairs(candidates) do
        if LrFileUtils.exists(candidate) == "directory" then
            root = candidate
            break
        end
    end
    diagnostics.root = root
    if root == nil then return {}, diagnostics end

    local files = {}
    walk(root, "", files, diagnostics)
    diagnostics.files = #files

    local presets = {}
    for _, entry in ipairs(files) do
        local preset = parsePreset(entry.file, entry.folder)
        if preset ~= nil then
            diagnostics.parsed = diagnostics.parsed + 1
            if folderFilter == nil or preset.folder == folderFilter then
                presets[#presets + 1] = preset
            end
        end
    end
    table.sort(presets, function(a, b)
        if a.folder == b.folder then return tostring(a.title) < tostring(b.title) end
        return a.folder < b.folder
    end)
    return presets, diagnostics
end

-- Settings export_photos can take from a saved preset. Only the ones whose
-- export-session key names are already proven by our own export code: the
-- rest of the preset file stays informational rather than guessed at.
local VALUE_FIELDS = {
    "format", "jpeg_quality", "jpeg_limitSize", "jpeg_useLimitSize",
    "size_doConstrain", "size_maxWidth", "size_maxHeight",
    "export_colorSpace", "export_useSubfolder", "collisionHandling",
}

function ExportPresets.readSettings(file)
    local ok, content = pcall(LrFileUtils.readFile, file)
    if not ok or type(content) ~= "string" then return nil end
    local settings = {}
    for _, name in ipairs(VALUE_FIELDS) do
        local value = field(content, name)
        if value ~= nil then settings[name] = value end
    end
    return settings
end

ExportPresets.parsePreset = parsePreset
ExportPresets.parseValue = parseValue

return ExportPresets
