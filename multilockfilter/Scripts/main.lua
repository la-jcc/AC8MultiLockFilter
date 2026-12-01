-- Single dispatcher for live INI replacement. No frame-loop duplication on reload.
local VERSION = '0.12.5'
local scripts=assert(debug.getinfo(1,'S').source:match('^@(.*[/\\])'))
MULTILOCK_SCRIPTS=scripts
local dir=scripts:gsub('[/\\]Scripts[/\\]$','/')
local path=dir..'config.ini'
local function read()
    local f=io.open(path,'r')
    if not f then return nil,'config.ini unavailable' end
    local raw=f:read(65537); f:close()
    if not raw or #raw>65536 then return nil,'empty/oversized config.ini' end
    return raw
end
local function log(text)
    local f=io.open(MULTILOCK_LOG or (dir..'AC8MultiLockFilter.log'),'a')
    if f then f:write(os.date('%H:%M:%S '),text,'\n'); f:close() end
    pcall(print,'[AC8MultiLockFilter] '..text..'\n')
end
local registered={}
local function register(spec)
    local signature=spec.BelongsToClass..':'..tostring(spec.Type)..':'..tostring(spec.OffsetInternal)
    if registered[spec.Name] then
        assert(registered[spec.Name]==signature,'custom property definition changed')
        return
    end
    RegisterCustomProperty(spec)
    registered[spec.Name]=signature
end
local factory=dofile(scripts..'runtime.lua')
local refillLedger = {}
local function build(raw,reloading)
    local buffered=reloading and {} or nil
    local function output(text)
        if buffered then buffered[#buffered+1]=text else log(text) end
    end
    local runtime=factory({raw=raw,version=VERSION,register=register,reloading=reloading,refillLedger=refillLedger,
        log=reloading and output or nil})
    local function flush()
        local lines=buffered; buffered=nil
        for _,text in ipairs(lines or {}) do log(text) end
    end
    return runtime,flush
end
local raw=read() or ''
local runtime=build(raw,false)
local live=dofile(scripts..'liveconfig.lua').new({read=read,build=build,log=log},raw,runtime)
if not runtime and not live.watching() then return end
if not runtime and live.watching() then
    local f=io.open(MULTILOCK_LOG or (dir..'AC8MultiLockFilter.log'),'w')
    if f then f:write('AC8MultiLockFilter ',VERSION,'\n');f:close() end
end
if live.watching() then log('LIVE watching config.ini every 1 s; two stable reads required') end
LoopInGameThreadAfterFrames(1,function()
    local ok,err=pcall(function() live.tick(os.time()); live.frame() end)
    if not ok then log('LIVE dispatcher error: '..tostring(err)) end
end)
