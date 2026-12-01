-- Reads of the player's TargetSelectionComponent and its targets, by reflected names only
-- (no hidden offsets). Addresses can be reused during a sortie; cache facts only for this update.
local parts = dofile(MULTILOCK_SCRIPTS .. 'parts.lua')

return function(env)
    local valid = env.valid
    local S = {}
    local MAX_INFO = 512
    local info, infoCount = nil, 0

    local function call(fn) local ok, v = pcall(fn); if ok then return v end end
    function S.id(o)
        if not valid(o) then return nil end
        local a = call(function() return o:GetAddress() end)
        if a and a ~= 0 then return a end
    end
    local id = S.id

    -- A reflected TArray (userdata with ForEach; tests use a table whose metatable has ForEach).
    local function isArray(list)
        if type(list) == 'userdata' then return true end
        local mt = type(list) == 'table' and getmetatable(list)
        return mt and type(mt.__index) == 'table' and mt.__index.ForEach ~= nil or false
    end
    -- A reflected TArray (ForEach with e:get()) or a Lua table returned by a native function.
    function S.each(list, fn, limit)
        limit = limit or 256
        local n = 0
        if list == nil then return false, 0 end
        local ok = pcall(function()
            if not isArray(list) then
                for _, e in ipairs(list) do
                    n = n + 1; if n > limit then return end
                    -- An entry may be the object or a wrapper with get() (as gamelock.lua reads it).
                    local o = e
                    if not valid(e) then
                        local okG, got = pcall(function() return e:get() end)
                        if okG and valid(got) then o = got end
                    end
                    fn(o, n)
                end
            else
                list:ForEach(function(_, e)
                    n = n + 1; if n > limit then return true end
                    fn(e:get(), n)
                end)
            end
        end)
        return ok and n <= limit, math.min(n, limit)
    end

    -- Facts about one target, read once per address per update.
    function S.info(o)
        local a = id(o)
        if not a then return nil end
        local f = info and info[a]
        if f then return f end
        f = {id = a}
        f.cat = call(function() return o.GameObjectCategory end)
        f.sub = call(function() return o.GameObjectSubCategory end)
        if not info or infoCount >= MAX_INFO then info, infoCount = {}, 0 end
        info[a], infoCount = f, infoCount + 1
        return f
    end

    local function name(o, f)
        if not f.name then
            local n = call(function() return o:GetFName():ToString() end)
            f.name = type(n) == 'string' and n or '?'
        end
        return f.name
    end

    function S.name(o)
        local f = S.info(o)
        return f and name(o, f) or nil
    end

    function S.label(o)
        local f = S.info(o)
        return f and string.format('%s#%08x', name(o, f), math.floor(f.id)) or '-'
    end

    -- Class names are stable across spawned instances; read only when a filter needs one.
    function S.className(o)
        local f = S.info(o)
        if not f then return nil end
        if f.classChecked then return f.class end
        f.classChecked = true
        local name = call(function() return o:GetClass():GetFName():ToString() end)
        f.class = type(name) == 'string' and name or nil
        return f.class
    end

    function S.parentOf(o)
        local f = S.info(o)
        if not f then return nil end
        if f.parent == nil then
            local parent = call(function() return o.AttachedParentGameObject end)
            f.parent = id(parent) and parent or false
        end
        return f.parent or nil
    end
    -- Root of a part (nil when o is not a part) and the chain depth.
    function S.root(o) return parts.root(o, S.parentOf, id) end

    -- Candidate and untargetable lists: address sets plus ordered objects.
    function S.lists(tsc)
        local r = {cand = {}, untarget = {}, candList = {}, untargetList = {}, ok = true}
        for _, pair in ipairs({{'TargetCandidates', r.cand, r.candList}, {'UnTargetableCandidates', r.untarget, r.untargetList}}) do
            local list = call(function() return tsc[pair[1]] end)
            local done = S.each(list, function(o)
                local a = id(o)
                if a and not pair[2][a] then pair[2][a] = true; pair[3][#pair[3] + 1] = o end
            end)
            r.ok = r.ok and done
        end
        return r
    end

    function S.reset() info, infoCount = nil, 0 end
    return S
end
