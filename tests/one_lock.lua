return function(H)
    -- persistflag.lua (one_lock_per_target=1)
    do
        local p = H.scenario()
        local agm = H.obj('BP_plwp_8agm_a0_C', {bMultipleLockOn=true, MultipleLockOnMaxNum=2, WeaponID=9})
        local aam = H.obj('BP_plwp_4aam_a0_C', {bMultipleLockOn=false, MultipleLockOnMaxNum=4})
        local odd = H.obj('Odd', {bMultipleLockOn=true, MultipleLockOnMaxNum=1})
        p.pawn.PlayerWeaponActivator.EquippedWeapons.Configs = {{}, {WeaponClassDefaultObject=aam},
            {WeaponClassDefaultObject=agm}, {WeaponClassDefaultObject=odd}}
        local never = function() return false end
        local F = dofile(MULTILOCK_SCRIPTS .. 'persistflag.lua')(p.env, p.S, never)
        F.tick(p.pawn)
        H.check(agm.bMultipleLockOn == false and aam.bMultipleLockOn == false and odd.bMultipleLockOn == true and
            F.active(), 'one lock flag: only duplicate-capable weapons (max>=2) change; 4AAM and max 1 untouched')
        local lines = #p.lines
        F.tick(p.pawn)
        H.check(#p.lines == lines, 'one lock flag: one scan per player plane, no per-frame log')
        H.check(F.restore('test') and agm.bMultipleLockOn == true and not F.active(),
            'one lock flag: restore puts back the original value')
        F.tick(p.pawn); agm.bMultipleLockOn = 7
        F.restore('other mod')
        H.check(agm.bMultipleLockOn == 7, 'one lock flag: restore leaves a value another mod changed meanwhile')
        local retryValue, rejectRestore = true, true
        local retry = H.obj('Retry', {MultipleLockOnMaxNum=2})
        local index = getmetatable(retry).__index
        setmetatable(retry, {__index=function(_, k)
            if k == 'bMultipleLockOn' then return retryValue end
            return index[k]
        end, __newindex=function(o, k, value)
            if k ~= 'bMultipleLockOn' then rawset(o, k, value)
            elseif not (value == true and rejectRestore) then retryValue = value end
        end})
        p.pawn.PlayerWeaponActivator.EquippedWeapons.Configs = {{WeaponClassDefaultObject=retry}}
        F.tick(p.pawn)
        H.check(retryValue == false and not F.restore('test') and F.active(),
            'one lock flag: silently rejected restore remains tracked')
        rejectRestore = false
        H.check(F.restore('retry') and retryValue == true and not F.active(),
            'one lock flag: a later restore can succeed')
        agm.bMultipleLockOn = true
        local stuck = H.obj('Stuck', {MultipleLockOnMaxNum=2})
        setmetatable(stuck, {__index=function(_, k) if k == 'bMultipleLockOn' then return true end return H.obj('X')[k] end,
            __newindex=function() end})
        p.pawn.PlayerWeaponActivator.EquippedWeapons.Configs = {{}, {WeaponClassDefaultObject=agm}}
        local G = dofile(MULTILOCK_SCRIPTS .. 'persistflag.lua')(p.env, p.S, never)
        p.pawn.PlayerWeaponActivator.EquippedWeapons.Configs[2].WeaponClassDefaultObject = stuck
        G.tick(p.pawn)
        H.check(H.has(p.lines, 'FLAG write failed') and not G.active(), 'one lock flag: a write that does not hold stops the feature')
        p.pawn.PlayerWeaponActivator = nil
        local K = dofile(MULTILOCK_SCRIPTS .. 'persistflag.lua')(p.env, p.S, never)
        K.tick(p.pawn)
        H.check(not K.active(), 'one lock flag: unreadable loadout changes nothing')
    end
end
