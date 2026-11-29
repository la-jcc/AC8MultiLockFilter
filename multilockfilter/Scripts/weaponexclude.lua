-- [general] exclude_one_lock_weapons parser for one_lock_per_target.
-- Returns a predicate(weaponCDO) -> true when excluded, or nil plus an error for a bad entry.
return function(raw)
    local ids, classes, hasIDs, hasClasses = {}, {}, false, false
    raw = (raw or ''):match('^%s*(.-)%s*$')
    if raw ~= '' then
        for entry in (raw .. ','):gmatch('(.-),') do
            local kind, value = entry:match('^%s*([%a_]+)%s*:%s*([%w_]+)%s*$')
            if kind then kind = kind:lower() end
            if kind == 'id' and value:match('^%d+$') and tonumber(value) <= 65535 then
                ids[tonumber(value)] = true
                hasIDs = true
            elseif kind == 'class' then
                classes[value:lower()] = true
                hasClasses = true
            else
                return nil, 'invalid exclude_one_lock_weapons entry: ' .. entry
            end
        end
    end
    return function(weapon)
        if hasIDs then
            local id = weapon.WeaponID
            local number = (type(id) == 'number' or type(id) == 'string') and tonumber(id)
            if number and ids[number] then return true end
        end
        if hasClasses then
            local name = weapon:GetClass():GetFName():ToString()
            if type(name) == 'string' and classes[name:lower()] then return true end
        end
        return false
    end
end
