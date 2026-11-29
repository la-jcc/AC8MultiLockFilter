-- Lazy, frame-local reads shared by independent seeker policies. Never retain geometry or
-- candidate snapshots across frames. Only verified writes change the occupancy decisions.
local parts = dofile(MULTILOCK_SCRIPTS .. 'parts.lua')

return function(env, S)
    local T = {}
    local function call(fn) local ok, v = pcall(fn); if ok then return v end end
    local function finite(n) return type(n) == 'number' and n == n and n > -math.huge and n < math.huge end
    local function vec(v)
        if not v then return end
        local x, y, z = call(function() return v.X end), call(function() return v.Y end), call(function() return v.Z end)
        if finite(x) and finite(y) and finite(z) then return {x, y, z} end
    end
    local C = {}
    C.__index = C
    function C:special()
        if self._special == nil then self._special = call(function() return self.pawn:IsSpecialWeaponArmed() end) == true end
        return self._special
    end
    function C:lists()
        if not self._lists then self._lists = S.lists(self.tsc) end
        return self._lists
    end
    function C:info(o)
        self._facts = self._facts or {}
        local id = S.id(o)
        if not id then return end
        if self._facts[id] == nil then self._facts[id] = S.info(o) or false end
        return self._facts[id] or nil
    end
    function C:root(o)
        self._roots = self._roots or {}
        local id = S.id(o)
        if not id then return end
        if self._roots[id] == nil then
            local root = S.root(o)
            self._roots[id] = root and {root, S.id(root)} or false
        end
        local r = self._roots[id]
        if r then return r[1], r[2] end
    end
    -- Cheap, stable scope checks precede dynamic candidate reads. Boss protection still
    -- applies whenever a part could otherwise be replaced.
    function C:part(o, filter)
        local root, id = self:root(o)
        if not id then return nil, nil, 'not_part' end
        if filter then
            if not filter.allows(root) then return root, id, 'keep_mainlock_filtered' end
            if not filter.rejectsTarget(o) then return root, id, 'keep_category_allowed' end
        end
        local l = self:lists()
        if not l.ok then return root, id, 'keep_lists_unreadable' end
        return root, id, parts.decide(id, l.cand, l.untarget)
    end
    function C:entries()
        if self._entries == nil then
            self._entries = {}
            local ok = S.each(call(function() return self.tsc.LockonSeekers end), function(seeker, i)
                local target = call(function() return seeker.LockonTarget end)
                self._entries[i] = {i = i, seeker = seeker, target = target, id = S.id(target)}
            end, 64)
            if not ok then self._entries = false end
        end
        return self._entries or nil
    end
    function C:refreshEntries() self._entries=nil; return self:entries() end
    function C:held()
        local held = {}
        for _, e in ipairs(self:entries() or {}) do
            if e.id then held[e.id] = (held[e.id] or 0) + 1 end
        end
        return held
    end
    function C:write(e, target, id)
        local ok = pcall(function() e.seeker.LockonTarget = target end)
        -- Also refresh on failure: a following independent policy must see the actual field.
        e.target = call(function() return e.seeker.LockonTarget end)
        e.id = S.id(e.target)
        return ok and e.id == id
    end
    function C:clear(e, preferred)
        for _, way in ipairs(preferred and {preferred} or {'nil', 'invalid'}) do
            local ok, target = true, nil
            if way == 'invalid' then ok, target = pcall(CreateInvalidObject) end
            if ok and self:write(e, target, nil) then return true, way end
        end
        return false
    end
    function C:getView()
        if self._view ~= nil then return self._view or nil end
        self._view = false
        local at = vec(call(function() return self.pawn:K2_GetActorLocation() end))
        local mesh = call(function() return self.pawn.PlaneBodyMesh end)
        if not env.valid(mesh) then mesh = call(function() return self.pawn.RootComponent end) end
        local nose = env.valid(mesh) and vec(call(function() return mesh:GetForwardVector() end))
        if not (at and nose) then return end
        local n = math.sqrt(nose[1]^2 + nose[2]^2 + nose[3]^2)
        if n < 1e-6 then return end
        self._view = {at = at, nose = {nose[1]/n, nose[2]/n, nose[3]/n}}
        return self._view
    end
    function C:aim(o)
        self._geometry = self._geometry or {}
        local id = S.id(o)
        if not id then return end
        if self._geometry[id] == nil then
            self._geometry[id] = false
            local v = self:getView()
            local p = v and vec(call(function() return o:K2_GetActorLocation() end))
            if p then
                local x, y, z = p[1]-v.at[1], p[2]-v.at[2], p[3]-v.at[3]
                local d = math.sqrt(x*x + y*y + z*z)
                if d >= 1 then self._geometry[id] = {(x*v.nose[1]+y*v.nose[2]+z*v.nose[3])/d, d} end
            end
        end
        local g = self._geometry[id]
        if g then return g[1], g[2] end
    end
    function C:cone(e)
        self._cones = self._cones or {}
        if self._cones[e.i] == nil then
            local c = call(function() return e.seeker.MultiLockSeekerAngleCos end)
            local r = call(function() return e.seeker.MultiLockSeekerRange end)
            self._cones[e.i] = finite(c) and c >= -1 and c <= 1 and finite(r) and r >= 100 and r <= 1e9 and {c, r} or false
        end
        local v = self._cones[e.i]
        if v then return v[1], v[2] end
    end
    -- Policy supplies its own category/subcategory and candidate predicate. Geometry and
    -- iteration are shared; the policies' target identities and scopes remain distinct.
    function C:another(e, cat, sub, held, accepts)
        local c, r = self:cone(e)
        if not c then return nil, 'seeker cone unreadable' end
        if not self:getView() then return nil, 'aircraft position unreadable' end
        local pc, pd = self:aim(e.target)
        if not pc then return nil, 'target position unreadable' end
        if pc < c - 0.02 or pd > r * 1.05 then return nil, 'cone model does not hold', {pc, pd, c, r} end
        local l = self:lists()
        if not l.ok then return nil, 'candidate lists unreadable' end
        local best, bestCos
        for _, o in ipairs(l.candList) do
            local f = self:info(o)
            if f and cat ~= nil and f.cat == cat and (sub == nil or f.sub == sub) and (held[f.id] or 0) == 0
                and not l.untarget[f.id] and (not accepts or accepts(o)) then
                local oc, od = self:aim(o)
                if oc and oc >= c and od <= r and (not bestCos or oc > bestCos) then best, bestCos = o, oc end
            end
        end
        return best, not best and 'no free target in the cone' or nil
    end
    function T.frame(pawn, tsc) return setmetatable({pawn = pawn, tsc = tsc}, C) end
    return T
end
