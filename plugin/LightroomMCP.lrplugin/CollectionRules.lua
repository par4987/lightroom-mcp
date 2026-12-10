-- Shared translation between the MCP rule list and Lightroom's searchDesc,
-- the shape findPhotos / createSmartCollection / setSearchDescription all
-- take: { combine = "intersect"|"union", { criteria, operation, value, value2? }, ... }.
--
-- One module so create_smart_collection, get_smart_collection and
-- update_smart_collection cannot drift apart in what they accept.

local CollectionRules = {}

CollectionRules.MAX_RULES = 20

local function requireCombine(combine)
    if combine == nil then return "intersect" end
    if combine ~= "intersect" and combine ~= "union" then
        error("combine must be 'intersect' (AND, default) or 'union' (OR)")
    end
    return combine
end

-- rules: [{ criteria, operation, value, value2? }] -> searchDesc
function CollectionRules.toSearchDesc(rules, combine)
    if type(rules) ~= "table" or #rules == 0 then
        error("rules is required (at least one)")
    end
    if #rules > CollectionRules.MAX_RULES then
        error("rules must contain at most " .. CollectionRules.MAX_RULES .. " entries")
    end

    local searchDesc = { combine = requireCombine(combine) }
    for i, rule in ipairs(rules) do
        if type(rule) ~= "table" then
            error("rules[" .. i .. "] must be an object")
        end
        if type(rule.criteria) ~= "string" or rule.criteria == "" then
            error("rules[" .. i .. "].criteria is required (e.g. 'keywords', 'rating', 'filename', 'captureTime')")
        end
        if type(rule.operation) ~= "string" or rule.operation == "" then
            error("rules[" .. i .. "].operation is required (e.g. 'all', 'any', '==', '>=', 'in', 'startsWith')")
        end
        if rule.value == nil then
            error("rules[" .. i .. "].value is required")
        end
        -- Keep the value's TYPE: a rating rule with value "4" (a string)
        -- makes Lightroom's search engine fail with "attempt to compare
        -- string with number" when it evaluates the collection (measured
        -- live). JSON delivers numbers as numbers; do not flatten them.
        local entry = {
            criteria = rule.criteria,
            operation = rule.operation,
            value = rule.value,
        }
        if rule.value2 ~= nil then entry.value2 = rule.value2 end
        table.insert(searchDesc, entry)
    end
    return searchDesc
end

-- searchDesc -> [{ criteria, operation, value, value2? }]
function CollectionRules.toRules(searchDesc)
    local rules = {}
    for _, entry in ipairs(searchDesc or {}) do
        if type(entry) == "table" and entry.criteria ~= nil then
            rules[#rules + 1] = {
                criteria = entry.criteria,
                operation = entry.operation,
                value = entry.value,
                value2 = entry.value2,
            }
        end
    end
    return rules
end

function CollectionRules.combineOf(searchDesc)
    local combine = type(searchDesc) == "table" and searchDesc.combine or nil
    return combine or "intersect"
end

return CollectionRules
