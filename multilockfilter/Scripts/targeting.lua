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
    function C:lists()
        if not self._lists then self._lists = S.lists(self.tsc) end
        return self._lists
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
    -- Explicit seeker exclusions apply even when the main body cannot take the lock.
    function C:part(o, filter)
        local excluded
        if filter then
            local rejected
            rejected, excluded = filter.rejectsTarget(o)
            if not rejected then return end
        end
        local root, id = self:root(o)
        if not id and not excluded then return end
        if filter and not filter.allows(root or o) then return root, id, 'keep_mainlock_filtered' end
        if not id then return nil, nil, 'clear_excluded', 'main body unavailable' end
        local l = self:lists()
        local decision = l.ok and parts.decide(id, l.cand, l.untarget) or 'keep_lists_unreadable'
        local rootExcluded = decision == 'replace' and filter and select(2, filter.rejectsTarget(root))
        if rootExcluded then return root, id, 'clear_excluded', 'main body also excluded' end
        if excluded and decision ~= 'replace' then return root, id, 'clear_excluded', decision end
        return root, id, decision
    end
    local function seekerTarget(seeker)
        local target = seeker.LockonTarget
        if target == nil or not target:IsValid() then return target end
        local id = target:GetAddress()
        assert(type(id) == 'number' and id ~= 0, 'seeker target address unavailable')
        return target, id
    end
    function C:entries()
        if self._entries == nil then
            self._entries = {}
            local ok = S.each(call(function() return self.tsc.LockonSeekers end), function(seeker, i)
                local target, id = seekerTarget(seeker)
                self._entries[i] = {i = i, seeker = seeker, target = target, id = id}
            end, 64)
            if not ok then self._entries = false end
        end
        return self._entries or nil
    end
    function C:held()
        local held = {}
        for _, e in ipairs(self:entries() or {}) do
            if e.id then held[e.id] = (held[e.id] or 0) + 1 end
        end
        return held
    end
    function C:write(e, target, id)
        local ok = pcall(function() e.seeker.LockonTarget = target end)
        local read, actual, actualId = pcall(seekerTarget, e.seeker)
        if not read then self._entries = false; return false, false end
        e.target, e.id = actual, actualId
        return ok and actualId == id, true
    end
    function C:fillEmpty(e, target, id)
        local read, actual, actualId = pcall(seekerTarget, e.seeker)
        if not read then self._entries = false; return false, 'slot unreadable' end
        e.target, e.id = actual, actualId
        if actualId then return false, 'slot already occupied' end
        if not self:write(e, target, id) then return false, 'write not confirmed' end
        return true
    end
    function C:clear(e, preferred)
        for _, way in ipairs(preferred and {preferred} or {'nil', 'invalid'}) do
            local ok, target = true, nil
            if way == 'invalid' then ok, target = pcall(CreateInvalidObject) end
            if ok then
                local written, readable = self:write(e, target, nil)
                if written then return true, way end
                if not readable then return false end
                -- The setter can report an error after changing the field. Trust the
                -- verified empty slot, but do not remember a method that raised an error.
                if e.id == nil then return true end
            end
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
    function C:aim(o, id)
        self._geometry = self._geometry or {}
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
    -- Build only on the first alternate search that can use the candidate list.
    function C:alternates(lists, cat, sub)
        if not self._alternates then
            local groups = {}
            for _, o in ipairs(lists.candList) do
                local f = S.info(o)
                if f and type(f.cat) == 'number' and f.cat == f.cat and
                    type(f.sub) == 'number' and f.sub == f.sub and not lists.untarget[f.id] then
                    local category = groups[f.cat] or {}
                    groups[f.cat] = category
                    local group = category[f.sub] or {}
                    category[f.sub] = group
                    group[#group + 1] = {target = o, id = f.id}
                end
            end
            self._alternates = groups
        end
        local category = self._alternates[cat]
        return category and category[sub]
    end

    function C:another(e, cat, sub, held, accepts)
        local c, r = self:cone(e)
        if not c then return nil, 'seeker cone unreadable' end
        if not self:getView() then return nil, 'aircraft position unreadable' end
        local pc, pd = self:aim(e.target, e.id)
        if not pc then return nil, 'target position unreadable' end
        if pc < c - 0.02 or pd > r * 1.05 then return nil, 'cone model does not hold', {pc, pd, c, r} end
        return self:bestAlternate(cat, sub, held, accepts, c, r)
    end

    function C:bestAlternate(cat, sub, held, accepts, c, r)
        local l = self:lists()
        if not l.ok then return nil, 'candidate lists unreadable' end
        local candidates = self:alternates(l, cat, sub)
        if not candidates then return nil, 'no free target in the cone' end
        local best, bestCos
        for _, candidate in ipairs(candidates) do
            local target, id = candidate.target, candidate.id
            if (held[id] or 0) == 0 and accepts(target, id) then
                local oc, od = self:aim(target, id)
                if oc and oc >= c and od <= r and (not bestCos or oc > bestCos) then best, bestCos = target, oc end
            end
        end
        return best, not best and 'no free target in the cone' or nil
    end
    function T.frame(pawn, tsc) return setmetatable({pawn = pawn, tsc = tsc}, C) end
    return T
end
