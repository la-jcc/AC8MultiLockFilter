-- [general] root scope and actual-target category rules. Root names are matched by stable
-- model/class/type, not by transient instance address; results are cached per sortie.
local M = {}

local aliases = {
    tu95 = {t95 = true, tu95 = true},
    tu160 = {t160 = true, tu160 = true},
    b1 = {b1 = true, b1b = true, b01b = true},
}

local function trim(s) return s:match('^%s*(.-)%s*$') end
local function modelName(s) return s:lower():gsub('[^%w]', '') end
local function parse(raw, key)
    local out = {}
    raw = raw or ''
    if trim(raw) == '' then return out end
    for item in (raw .. ','):gmatch('(.-),') do
        item = trim(item)
        local kind, value = item:match('^(%a+)%s*:%s*(.-)%s*$')
        if not kind then return nil, key .. ': invalid entry ' .. item end
        kind = kind:lower()
        if kind == 'model' then
            value = modelName(value)
            if not aliases[value] then return nil, key .. ': unknown model ' .. item end
            out[#out + 1] = {kind = kind, value = value}
        elseif kind == 'class' then
            if not value:match('^[%w_]+$') then return nil, key .. ': invalid class ' .. item end
            out[#out + 1] = {kind = kind, value = value:lower()}
        elseif kind == 'type' then
            local cat, sub = value:match('^(%d+)%s*/%s*(%d+)$')
            if not cat then return nil, key .. ': invalid type ' .. item end
            out[#out + 1] = {kind = kind, cat = tonumber(cat), sub = tonumber(sub)}
        else
            return nil, key .. ': unknown kind ' .. item
        end
    end
    return out
end

local function parseCategories(raw, key)
    local out = {}
    raw = raw or ''
    if trim(raw) == '' then return out end
    for item in (raw .. ','):gmatch('(.-),') do
        item = trim(item)
        local cat, sub = item:match('^(%d+)%s*/%s*(%d+)$')
        if not cat then return nil, key .. ': invalid category ' .. item end
        out[#out + 1] = {cat = tonumber(cat), sub = tonumber(sub)}
    end
    return out
end

local function hasModel(name, model)
    if type(name) ~= 'string' then return false end
    for token in name:lower():gmatch('[%w]+') do
        if aliases[model][token] then return true end
    end
    return false
end

function M.new(includeRaw, excludeRaw, S, includeCategoryRaw, excludeCategoryRaw)
    local include, err = parse(includeRaw, 'include_mainlock')
    if not include then return nil, err end
    local exclude
    exclude, err = parse(excludeRaw, 'exclude_mainlock')
    if not exclude then return nil, err end
    local includeCategory
    includeCategory, err = parseCategories(includeCategoryRaw, 'include_category')
    if not includeCategory then return nil, err end
    local excludeCategory
    excludeCategory, err = parseCategories(excludeCategoryRaw, 'exclude_category')
    if not excludeCategory then return nil, err end
    local cache = {}
    local filter = {}
    local function matches(entries, root, info)
        for _, entry in ipairs(entries) do
            if entry.kind == 'type' then
                if info.cat == entry.cat and info.sub == entry.sub then return true end
            else
                if entry.kind == 'class' then
                    local class = S.className(root)
                    if class and class:lower() == entry.value then return true end
                elseif hasModel(info.name, entry.value) or hasModel(S.className(root), entry.value) then
                    return true
                end
            end
        end
        return false
    end
    function filter.allows(root)
        local info = S.info(root)
        if not info then return false end
        local known = cache[info.id]
        if known ~= nil then return known end
        local allowed = (#include == 0 or matches(include, root, info)) and not matches(exclude, root, info)
        cache[info.id] = allowed
        return allowed
    end
    local function matchesCategory(entries, info)
        for _, entry in ipairs(entries) do
            if info.cat == entry.cat and info.sub == entry.sub then return true end
        end
        return false
    end
    -- Only callers that already found an attached part use this. Missing enum values stay untouched.
    function filter.rejectsTarget(target)
        local info = S.info(target)
        if not info or type(info.cat) ~= 'number' or type(info.sub) ~= 'number' then return false end
        return matchesCategory(excludeCategory, info) or
            (#includeCategory > 0 and not matchesCategory(includeCategory, info))
    end
    function filter.reset() cache = {} end
    return filter
end

return M
