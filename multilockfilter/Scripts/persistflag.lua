-- [general] one_lock_per_target=1. Equipped weapon CDOs that allow duplicate seekers
-- (bMultipleLockOn=true, MultipleLockOnMaxNum>=2, not excluded; 8AGM in the base game) keep
-- bMultipleLockOn=false, so the game assigns one target per seeker when it next toggles or spawns
-- the weapon (game-confirmed 2026-11-29 with 8AGM: dup=0, staggered targets added natively).
-- The value stays until online, config change or close. No seeker writes or game function calls.
return function(env, S, isExcluded)
    local P, applied, scanned, stopped = {}, {}, nil, false
    local function call(fn) local ok, v = pcall(fn); if ok then return v end end
    local function name(o) return call(function() return o:GetClass():GetFName():ToString() end) or '?' end
    function P.active() return next(applied) ~= nil end
    -- Once per player plane. Configs is retried each frame until it can be read.
    function P.tick(pawn)
        if stopped then return end
        local key = S.id(pawn)
        if not key or key == scanned then return end
        local configs = call(function() return pawn.PlayerWeaponActivator.EquippedWeapons.Configs end)
        local count = configs and (call(function() return configs:GetArrayNum() end)
            or (type(configs) == 'table' and #configs))
        if type(count) ~= 'number' or count < 1 or count > 16 then return end
        scanned = key
        for i = 1, count do
            local w = call(function() return configs[i].WeaponClassDefaultObject end)
            local id = S.id(w)
            if id and not applied[id] then
                local multi = call(function() return w.bMultipleLockOn end)
                local max = multi == true and call(function() return w.MultipleLockOnMaxNum end)
                if type(max) == 'number' and max % 1 == 0 and max >= 2 and
                    call(function() return isExcluded(w) end) == false then
                    local ok = pcall(function() w.bMultipleLockOn = false end)
                    if ok and call(function() return w.bMultipleLockOn end) == false then
                        applied[id] = {obj = w, label = name(w)}
                        env.log('FLAG applied: ' .. applied[id].label .. ' bMultipleLockOn=false (kept; takes effect ' ..
                            'when the weapon is toggled or spawned again)')
                    else
                        pcall(function() if w.bMultipleLockOn == false then w.bMultipleLockOn = true end end)
                        stopped = true
                        env.log('FLAG write failed for ' .. name(w) .. '; stopped until config change')
                        return
                    end
                end
            end
        end
    end
    -- Put back only our own value; a value another mod changed meanwhile is left alone.
    function P.restore(reason)
        local failed
        for id, rec in pairs(applied) do
            local ok, restored = pcall(function()
                if not env.valid(rec.obj) or rec.obj.bMultipleLockOn ~= false then return true end
                rec.obj.bMultipleLockOn = true
                return rec.obj.bMultipleLockOn == true
            end)
            if ok and restored then applied[id] = nil else failed = rec.label end
        end
        scanned = nil
        if failed then return false, 'FLAG restore failed for ' .. failed end
        env.log('FLAG restored original bMultipleLockOn (' .. tostring(reason) .. ')')
        return true
    end
    function P.reset() scanned = nil end
    return P
end
