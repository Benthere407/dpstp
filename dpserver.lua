-- dpstp: server-side storage (Mog Vault, Squire) for the Equipment tab search.
--
-- These live on the CatsEyeXI server, not in the client's bags. The server answers
-- custom packet 0x1A4 (the same requests the Dupefinder and Trove addons use):
--   TAB_SUMMARY (13, source at 0x06: 0 Squire, 1 Vault) -> one reply with the
--     categories (22 bytes each from 0x08: name[20], count u16)
--   TAB_CATEGORY (14, name at 0x08) -> TAB_ENTRY (8) rows (item id u16 at 0x06), END_LIST (2)
-- Requests go one at a time, each waiting for its reply (or 6 seconds). Read-only:
-- nothing is ever moved. Results are saved per character in dpstp_server_<name>.txt.
local M = {};

local PKT = 0x1A4;
local A = { TAB_SUMMARY = 13, TAB_CATEGORY = 14 };
local R = { END_LIST = 2, TAB_ENTRY = 8, TAB_SUMMARY = 12 };
local SRC_SQUIRE, SRC_VAULT = 0, 1;
local REQ_TIMEOUT, REQ_GAP = 6, 0.25;

-- items = { { id, place } }; status: 'idle' | 'reading' | 'done' | 'error'
M.vault  = { status = 'idle', msg = '', items = {}, at = nil };
M.squire = { status = 'idle', msg = '', items = {}, at = nil };
M.version = 0;            -- bumps whenever the item lists change (the tab rescans)

local req = { queue = {}, cur = nil, sent = 0, gap_until = 0 };
local loaded_for = nil;

---------------------------------------------------------------------------- bytes
local function u8(d, o)  return d:byte(o + 1) or 0; end
local function u16(d, o) return u8(d, o) + u8(d, o + 1) * 256; end
local function rstr(d, o, n)
    local t = {};
    for i = 0, n - 1 do
        local b = u8(d, o + i);
        if b == 0 then break; end
        t[#t + 1] = string.char(b);
    end
    return table.concat(t);
end

local function send(fill)
    local p = {};
    for i = 1, 64 do p[i] = 0; end
    fill(p);
    return pcall(function() AshitaCore:GetPacketManager():AddOutgoingPacket(PKT, p); end);
end
local function put_str(p, off, s, max)   -- p[k] is byte k-1
    for i = 1, math.min(#s, max) do p[off + i] = s:byte(i); end
end

---------------------------------------------------------------------------- save / load
local function char_name()
    local ok, n = pcall(function() return AshitaCore:GetMemoryManager():GetParty():GetMemberName(0); end);
    if ok and type(n) == 'string' and n ~= '' then return n; end
    return nil;
end
local function file_for(name)
    return (addon and addon.path or '') .. 'dpstp_server_' .. name:gsub('[^%w]', '') .. '.txt';
end

local function save()
    local name = loaded_for;
    if name == nil then return; end
    local f = io.open(file_for(name), 'w');
    if f == nil then return; end
    f:write('-- dpstp: Mog Vault / Squire contents for ', name, ' (id<TAB>place)\n');
    for _, sys in ipairs({ 'vault', 'squire' }) do
        local s = M[sys];
        if s.at then f:write('@', sys, '\t', tostring(s.at), '\n'); end
        for _, it in ipairs(s.items) do f:write(sys, '\t', tostring(it.id), '\t', it.place, '\n'); end
    end
    f:close();
end

-- Load the saved lists for whoever is logged in (once per character).
function M.load()
    local name = char_name();
    if name == nil or name == loaded_for then return; end
    loaded_for = name;
    for _, sys in ipairs({ 'vault', 'squire' }) do
        M[sys].items, M[sys].at, M[sys].status, M[sys].msg = {}, nil, 'idle', '';
    end
    req.queue, req.cur = {}, nil;
    M.version = M.version + 1;
    local f = io.open(file_for(name), 'r');
    if f == nil then return; end
    for line in f:lines() do
        local sys, at = line:match('^@(%a+)\t(%d+)');
        if sys and M[sys] then
            M[sys].at, M[sys].status = tonumber(at), 'done';
        else
            local s2, id, place = line:match('^(%a+)\t(%d+)\t(.*)$');
            if s2 and M[s2] then
                local list = M[s2].items;
                list[#list + 1] = { id = tonumber(id), place = place };
            end
        end
    end
    f:close();
end

---------------------------------------------------------------------------- requests
local function pending(sys)
    for _, q in ipairs(req.queue) do if q.sys == sys then return true; end end
    return false;
end

local function done(ok, msg)
    local r = req.cur;
    req.cur = nil;
    req.gap_until = os.clock() + REQ_GAP;
    if r == nil then return; end
    local s = M[r.sys];
    if not ok then
        for i = #req.queue, 1, -1 do if req.queue[i].sys == r.sys then table.remove(req.queue, i); end end
        s.status, s.msg = 'error', msg or 'No reply from the server.';
        -- keep whatever was read before
        if s.old ~= nil then s.items, s.old = s.old, nil; end
        return;
    end
    if s.status == 'reading' and not pending(r.sys) then
        s.status, s.msg, s.at, s.old = 'done', '', os.time(), nil;
        M.version = M.version + 1;
        save();
    end
end

local SENDERS = {
    vault_sum  = function() return send(function(p) p[5] = A.TAB_SUMMARY; p[7] = SRC_VAULT; end); end,
    squire_sum = function() return send(function(p) p[5] = A.TAB_SUMMARY; p[7] = SRC_SQUIRE; end); end,
    vault_cat  = function(r) return send(function(p) p[5] = A.TAB_CATEGORY; p[7] = SRC_VAULT; put_str(p, 0x08, r.name, 20); end); end,
    squire_cat = function(r) return send(function(p) p[5] = A.TAB_CATEGORY; p[7] = SRC_SQUIRE; put_str(p, 0x08, r.name, 20); end); end,
};

-- Ask the server for the Vault and the Squire (which = 'all' | 'vault' | 'squire').
function M.refresh(which)
    M.load();
    which = which or 'all';
    for _, sys in ipairs({ 'vault', 'squire' }) do
        if (which == 'all' or which == sys) and M[sys].status ~= 'reading' then
            M[sys].status, M[sys].msg = 'reading', '';
            req.queue[#req.queue + 1] = { sys = sys, kind = sys .. '_sum' };
        end
    end
end

function M.busy() return req.cur ~= nil or #req.queue > 0; end

local function handle(d)
    local r = req.cur;
    if r == nil then return; end
    local act = u8(d, 0x04);
    local src = (r.sys == 'vault') and SRC_VAULT or SRC_SQUIRE;

    if (r.kind == 'vault_sum' or r.kind == 'squire_sum') and act == R.TAB_SUMMARY and u8(d, 0x06) == src then
        local s = M[r.sys];
        s.old, s.items = s.items, {};
        local cats = {};
        for i = 0, u8(d, 0x05) - 1 do
            local off = 0x08 + i * 22;
            local name, cnt = rstr(d, off, 20), u16(d, off + 20);
            if cnt > 0 and name ~= '' then
                cats[#cats + 1] = { sys = r.sys, kind = r.sys .. '_cat', name = name };
            end
        end
        -- categories go to the front, so this system finishes before the next starts
        for i = #cats, 1, -1 do table.insert(req.queue, 1, cats[i]); end
        done(true);
    elseif (r.kind == 'vault_cat' or r.kind == 'squire_cat') and act == R.TAB_ENTRY and u8(d, 0x05) == src then
        local id = u16(d, 0x06);
        if id ~= 0 and id ~= 65535 then
            local list = M[r.sys].items;
            local place = (r.sys == 'vault') and ('Mog Vault: ' .. r.name) or ('Squire: ' .. r.name);
            list[#list + 1] = { id = id, place = place };
        end
    elseif (r.kind == 'vault_cat' or r.kind == 'squire_cat') and act == R.END_LIST and u8(d, 0x05) == src then
        done(true);
    end
end
M._handle = handle;   -- (tests)
M._req = req;

function M.tick()
    local now = os.clock();
    if req.cur ~= nil then
        if now - req.sent > REQ_TIMEOUT then
            done(false, 'The server did not answer (not available on this character or server?).');
        end
        return;
    end
    if #req.queue == 0 or now < req.gap_until then return; end
    local r = table.remove(req.queue, 1);
    req.cur, req.sent = r, now;
    local ok, err = SENDERS[r.kind](r);
    if not ok then done(false, 'Could not send the request: ' .. tostring(err)); end
end

if ashita and ashita.events then
    ashita.events.register('packet_in', 'dpstp_server_packet_in', function(e)
        if e.id ~= PKT or req.cur == nil then return; end
        local ok, err = pcall(handle, e.data_modified or e.data);
        if not ok then done(false, 'Could not read the reply: ' .. tostring(err)); end
    end);
    ashita.events.register('d3d_present', 'dpstp_server_tick', function() M.tick(); end);
end

return M;
