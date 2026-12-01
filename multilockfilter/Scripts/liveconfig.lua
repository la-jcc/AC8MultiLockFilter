-- One-second checks, two matching reads before applying, validation before closing the old
-- runtime. No engine reads here. The caller owns a single permanent dispatch loop.
local M = {}
local numbers = {
    ['general.live_config']={1,0,1}, ['general.part_selection_filter']={0,0,2},
    ['general.selection_cycle_limit']={8,1,64}, ['general.part_multilock_filter']={1,0,1},
    ['general.multilock_weapon_only']={0,0,1}, ['general.one_lock_per_target']={0,0,1},
    ['general.select_broadcast']={1,0,1},
    ['general.diagnose_multilock_candidates']={0,0,1},
    ['general.seeker_search_seconds']={6,1,30},
}
local strings = {'include_mainlock','exclude_mainlock','include_category','exclude_category','exclude_one_lock_weapons'}
function M.parse(raw)
    if type(raw)~='string' or #raw==0 or #raw>65536 then return nil,'empty/oversized config' end
    local data, section = {}, nil
    for line in (raw:gsub('^\239\187\191','')..'\n'):gmatch('(.-)\n') do
        line=line:gsub('[;#].*$',''):match('^%s*(.-)%s*$')
        if line~='' then
            local s=line:match('^%[([%w_]+)%]$')
            if s then section=s:lower()
            else
                local k,v=line:match('^([%w_]+)%s*=%s*(.-)%s*$')
                if not section or not k then return nil,'incomplete INI line' end
                k=section..'.'..k:lower()
                if data[k]~=nil then return nil,'duplicate key: '..k end
                data[k]=v
            end
        end
    end
    if next(data)==nil then return nil,'config has no values' end
    data['general.diagnose_multilock_candidates'] = data['general.diagnose_multilock_candidates']
        or data['general.diagnose_6aam_candidates']
    local normalized={}
    for k,r in pairs(numbers) do
        local n=r[1]
        if data[k]~=nil then n=tonumber(data[k]) end
        if not n or n~=n or n<r[2] or n>r[3] or (not r[4] and n%1~=0) then return nil,'invalid value: '..k end
        normalized[#normalized+1]=k..'='..tostring(n)
        data[k]=n
    end
    for _,k in ipairs(strings) do
        local key='general.'..k
        data[key]=data[key] or ''
        normalized[#normalized+1]=key..'='..data[key]
    end
    local rules=dofile(MULTILOCK_SCRIPTS..'targetfilter.lua')
    local filter,err=rules.new(data['general.include_mainlock'],data['general.exclude_mainlock'],{},
        data['general.include_category'],data['general.exclude_category'])
    if not filter then return nil,err end
    local excluded=data['general.exclude_one_lock_weapons']
    if excluded~='' then
        for entry in (excluded..','):gmatch('(.-),') do
            local kind,value=entry:match('^%s*([%a_]+)%s*:%s*([%w_]+)%s*$')
            kind=kind and kind:lower()
            if not ((kind=='id' and value:match('^%d+$') and tonumber(value)<=65535) or kind=='class') then
                return nil,'invalid exclude_one_lock_weapons'
            end
        end
    end
    table.sort(normalized)
    return data,table.concat(normalized,'\n')
end
function M.new(env, raw, runtime)
    local initial,signature=M.parse(raw)
    local enabled=not initial or initial['general.live_config']==1
    if not initial then
        local section
        for line in (raw..'\n'):gmatch('(.-)\n') do
            line=line:gsub('[;#].*$',''):match('^%s*(.-)%s*$')
            section=line:match('^%[([%w_]+)%]$') or section
            if section and section:lower()=='general' and line:lower():match('^live_config%s*=%s*0%s*$') then enabled=false end
        end
    end
    local applied,candidate,rejected,nextAt=raw,nil,nil,-1e9
    local prepared,lastFailure
    local C={}
    function C.tick(now)
        if not enabled or now<nextAt then return end
        nextAt=now+1
        local content,readError=env.read()
        if not content then
            candidate,prepared=nil,nil
            if rejected~=readError then rejected=readError; env.log('LIVE read deferred: '..tostring(readError)) end
            return
        end
        if content==applied then candidate,rejected,prepared=nil,nil,nil; return end
        if content==rejected then return end
        if content~=candidate then candidate,prepared,lastFailure=content,nil,nil; return end
        local data,sig=M.parse(content)
        if not data then rejected=content; env.log('LIVE rejected: '..tostring(sig)); return end
        if sig==signature then applied=content; candidate=nil; return end -- comments/format only
        if not prepared then
            local built,nextRuntime,flush=pcall(env.build,content,true)
            if not built then rejected=content; env.log('LIVE prepare failed: '..tostring(nextRuntime)); return end
            prepared={runtime=nextRuntime,flush=flush}
        end
        if runtime then
            local ok,closed,reason,retry=pcall(runtime.close)
            if not ok or not closed then
                if not retry then rejected,prepared=content,nil end
                reason=tostring(reason or closed)
                if reason~=lastFailure then env.log('LIVE change deferred; previous settings kept: '..reason); lastFailure=reason end
                return
            end
        end
        local nextRuntime,flush=prepared.runtime,prepared.flush
        runtime,applied,signature,candidate,prepared,lastFailure=nextRuntime,content,sig,nil,nil,nil
        enabled=data['general.live_config']==1
        if flush then flush() end
        env.log('LIVE applied'..(not enabled and '; watching disabled until restart' or ''))
    end
    function C.frame() if runtime then runtime.tick() end end
    function C.watching() return enabled end
    return C
end
return M
