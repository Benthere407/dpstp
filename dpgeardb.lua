-- dpstp: gear you do NOT own, for the "Upgrades" part of the Best TP / Best WS tabs.
--
-- Two sources:
--   * your game client's own item data (every item the client knows; read by
--     dpstp.lua, passed in as `client`): base stats from the item description.
--   * dpgear.lua: CatsEyeXI's custom and modified gear from the bg-wiki CatsEyeXI
--     equipment pages, fully augmented, with where it comes from and which game
--     modes (ACE / CW / WEW) can get it. A wiki entry replaces the client's text
--     for that item; an item with several augment paths gives one entry each.
-- No game access here, so it can be tested offline.
local M = {};

local okg, dpgear = pcall(require, 'dpgear');
-- items that exist on CatsEyeXI (the server's item list)
local oks, srvitems = pcall(require, 'dpserveritems');
if not oks or type(srvitems) ~= 'table' then srvitems = nil; end
M.server_items = srvitems;
if not okg or type(dpgear) ~= 'table' then dpgear = nil; end
M.dpgear = dpgear;

M.JOBS = { 'WAR', 'MNK', 'WHM', 'BLM', 'RDM', 'THF', 'PLD', 'DRK', 'BST', 'BRD', 'RNG', 'SAM', 'NIN', 'DRG',
    'SMN', 'BLU', 'COR', 'PUP', 'DNC', 'SCH', 'GEO', 'RUN' };

-- wiki slot text -> equipment slot bits (Ashita: bit n = slot n)
local SLOT_BITS = {
    ammo = { 3 }, head = { 4 }, body = { 5 }, hands = { 6 }, legs = { 7 }, feet = { 8 }, neck = { 9 },
    waist = { 10 }, ear = { 11, 12 }, earring = { 11, 12 }, ring = { 13, 14 }, back = { 15 },
};
-- weapons: game skill id -> two-handed?  (1 hand-to-hand, 2 dagger, 3 sword, 4 great sword,
-- 5 axe, 6 great axe, 7 scythe, 8 polearm, 9 katana, 10 great katana, 11 club, 12 staff)
M.TWO_HANDED = { [4] = true, [6] = true, [7] = true, [8] = true, [10] = true, [12] = true };
-- "Occasionally attacks X times" weapons. LSB item_weapon.hit (most swings one hand can
-- make in a round) for the weapons that have it; others are read from the item text.
M.OAX_IDS = {
    [16555] = 3, [16850] = 3, [17440] = 8, [17586] = 5, [17652] = 2, [17813] = 3, [17969] = 2, [18020] = 3,
    [18061] = 3, [18377] = 4, [18507] = 3, [19314] = 5, [20526] = 2, [20602] = 2, [20708] = 2, [20709] = 2,
    [20712] = 2, [20803] = 2, [20850] = 2, [20897] = 2, [20941] = 2, [20985] = 2, [21029] = 3, [21030] = 3,
    [21033] = 2, [21094] = 2, [21158] = 2, [21536] = 3, [21537] = 3, [21538] = 3, [21539] = 3, [21540] = 3,
    [21541] = 3, [21701] = 2,
};
-- LSB battleutils::getHitCount: chance (%) of 1, 2, ... n swings for a weapon with n.
M.OAX_DIST = {
    [2] = { 55, 45 }, [3] = { 30, 50, 20 }, [4] = { 20, 30, 30, 20 }, [5] = { 10, 20, 30, 30, 10 },
    [6] = { 10, 20, 20, 20, 20, 10 }, [7] = { 5, 15, 25, 25, 15, 10, 5 }, [8] = { 5, 15, 25, 25, 15, 10, 3, 2 },
};
local WORD_N = { twice = 2, ['two times'] = 2, ['three times'] = 3, ['four times'] = 4, ['five times'] = 5 };
-- most swings (2..8) for this weapon, or nil
function M.oax_max(id, name, desc)
    local n = id and M.OAX_IDS[id] or nil;
    if n == nil then
        local t = (' ' .. tostring(desc or '') .. ' '):lower():gsub('%s+', ' ');
        local _, b = t:match('occasionally attacks (%d+) to (%d+) times');
        if b == nil then _, b = t:match('occasionally attacks (%d+) or (%d+) times'); end
        if b == nil then b = t:match('occasionally attacks (%d+) times'); end
        if b == nil then
            for w_, v in pairs(WORD_N) do if t:find('occasionally attacks ' .. w_, 1, true) then b = v; end end
        end
        n = tonumber(b);
    end
    if n == nil and tostring(name or ''):lower():find('kraken club', 1, true) then n = 8; end
    if n == nil or n < 2 then return nil; end
    return math.min(8, n);
end
-- average swings of one hand, at most `room` (the round's 8-swing cap less the other hand)
function M.oax_mean(m, room)
    local d = M.OAX_DIST[m];
    if d == nil then return 1; end
    local avg = 0;
    for k, p in ipairs(d) do avg = avg + math.min(k, room or 8) * p / 100; end
    return avg;
end

-- Weapon description for the search: { id, name, skill, damage, delay, h2h, two_handed,
-- oax = most swings for an "occasionally attacks X times" weapon }.
function M.weapon(skill, damage, delay, id, name, desc)
    if (skill or 0) < 1 or (skill or 0) > 12 or (delay or 0) <= 0 then return nil; end
    local h2h = skill == 1;
    -- Client item data lists hand-to-hand delay as (real delay - 240): Shlng. Baghnakhs 291 = 531,
    -- Trainee Scissors 306 = 546. Real h2h delays (server / wiki) are all 480 or more.
    -- The client also lists hand-to-hand damage +3 (Shlng. 24 = 21): /dpstp checkdata found
    -- every one of 187 H2H weapons 240 / 3 off. A delay under 480 means client numbers.
    if h2h and delay < 480 then delay = delay + 240; damage = math.max(0, (damage or 0) - 3); end
    return { skill = skill, damage = damage or 0, delay = delay, h2h = h2h, two_handed = M.TWO_HANDED[skill] == true,
        oax = M.oax_max(id, name, desc) };
end

function M.slot_mask(text, w)
    if w ~= nil then
        -- main hand; one-handed weapons also go in the off hand
        return (w.two_handed or w.h2h) and 1 or 3;
    end
    local t = (text or ''):lower();
    for k, bits in pairs(SLOT_BITS) do
        if t == k or t:find('^' .. k) then
            local m = 0;
            for _, b in ipairs(bits) do m = m + 2 ^ b; end
            return m;
        end
    end
    return 0;
end

-- "WAR, THF, PLD" / "All Jobs" -> does `job` (abbreviation) wear it?
function M.job_ok(text, job)
    if job == nil then return true; end
    local t = (text or ''):upper();
    if t == '' or t:find('ALL JOBS', 1, true) then return true; end
    return t:find('%f[%a]' .. job .. '%f[%A]') ~= nil;
end

-- Haste / Store TP / Dual Wield / Quad Attack / Martial Arts from text (the main
-- parser leaves these to the addon's item tables, which only know owned items).
local SKIP = { 'latent', 'set:', 'set bonus', 'pet:', 'avatar:', 'wyvern:', 'automaton:', 'luopan:', 'during',
    'when ', 'while ', 'vs. ', 'nighttime', 'daytime', 'weather', 'if ', 'dynamis:', 'enchantment:' };
function M.extra_stats(text)
    local st = { haste = 0, store_tp = 0, dual_wield = 0, martial_arts = 0 };
    -- a latent effect's stats follow its header on the next lines: stop at the header
    text = text or '';
    local lat_at = text:lower():find('latent', 1, true);
    if lat_at then text = text:sub(1, lat_at - 1); end
    for raw in (text .. '\n'):gmatch('([^\n]*)\n') do
        local l = raw:lower();
        local skip = false;
        for _, k in ipairs(SKIP) do if l:find(k, 1, true) then skip = true; break; end end
        if not skip then
            for s, n in l:gmatch('()haste%s*"?%s*([%+%-]%d+)%%') do
                local before = l:sub(math.max(1, s - 8), s - 1);
                if not before:find('magic') and not before:find('pet') then st.haste = st.haste + tonumber(n); end
            end
            for n in l:gmatch('%f[%a]slow%s*([%+%-]%d+)%%') do st.haste = st.haste - tonumber(n); end
            for n in l:gmatch('store%s*tp"?%s*([%+%-]%d+)') do st.store_tp = st.store_tp + tonumber(n); end
            for n in l:gmatch('dual%s*wield"?%s*([%+%-]%d+)') do st.dual_wield = st.dual_wield + tonumber(n); end
            for n in l:gmatch('martial%s*arts"?%s*([%+%-]%d+)') do st.martial_arts = st.martial_arts + tonumber(n); end
        end
    end
    return st;
end

-- Full stats of a wiki entry (base + fully augmented), with the addon's parser.
function M.wiki_stats(e, parse_description, keys)
    local text = (e.b or '') .. '\n' .. (e.a or '');
    local st = parse_description(text);
    local ex = M.extra_stats(text);
    -- quad attack is read by parse_description; the rest come from extra_stats
    for k, v in pairs(ex) do st[k] = (st[k] or 0) + v; end
    for _, k in ipairs(keys) do st[k] = st[k] or 0; end
    return st;
end

local function relevant(st, keys)
    for _, k in ipairs(keys) do if (st[k] or 0) ~= 0 then return true; end end
    return false;
end

-- client items at or past this id are post-75-era retail gear (Seekers / Adoulin on)
M.ERA_MAX_ID = 20000;

local function mode_ok(m, want)
    if want == nil or want == 'any' or m == nil or m == '' then return true; end
    for x in m:gmatch('[^/]+') do if x == want then return true; end end
    return false;
end

-- opts:
--   job ('WAR'), level, mode ('any' | 'ACE' | 'CW' | 'WEW'), keys (dpbest.KEYS),
--   parse (dpbest.parse_description),
--   client = list of { id, name, lname (full name, lower), slots, jobs_ok, level, race_ok, rare, st }
--            (items your client knows that this job / level / race can wear),
--   owned = { [item id] = 'where' } (items you already have, anywhere)
--   weapons = true to include weapons (client entries carry w = M.weapon(...))
-- Returns a list of { id, name, slots, rare, st, src, modes, wiki, aug, pick, owned, w }
-- (w = weapon numbers, weapons only).
function M.build(opts)
    local keys = opts.keys;
    local out = {};
    local by_name = {};
    for _, c in ipairs(opts.client or {}) do
        by_name[(c.name or ''):lower()] = c;
        if c.lname then by_name[c.lname] = by_name[c.lname] or c; end
    end
    local wiki_ids = {};
    if dpgear ~= nil then
        for _, e in ipairs(dpgear.LIST) do
            local c = by_name[e.n:lower()];
            local lvl_ok = (e.l or 0) <= (opts.level or 99);
            local ok = lvl_ok and M.job_ok(e.j, opts.job) and mode_ok(e.m, opts.mode);
            if c ~= nil then
                ok = ok and c.race_ok ~= false;
                wiki_ids[c.id] = true;
            end
            -- weapon damage / delay: the server's when it has them (the wiki's are often retail's)
            local svw = (c ~= nil and opts.server ~= nil) and opts.server[c.id] or nil;
            local w = e.k and M.weapon(e.k, (svw and svw.d) or e.d, (svw and svw.y) or e.y, c and c.id or nil, e.n, e.b) or nil;
            if e.k and (w == nil or not opts.weapons) then ok = false; end
            if ok then
                local st = M.wiki_stats(e, opts.parse, keys);
                -- the server has this item: its numbers, plus the wiki's augments (if any)
                local sv = (c ~= nil and opts.server ~= nil) and opts.server[c.id] or nil;
                if sv ~= nil then
                    local aug = e.a and M.wiki_stats({ b = e.a }, opts.parse, keys) or nil;
                    st = {};
                    for _, k in ipairs(keys) do st[k] = (tonumber(sv[k]) or 0) + (aug and aug[k] or 0); end
                    st._lat, st._set = sv.lat, sv.set;
                end
                if w ~= nil or relevant(st, keys) then
                    if w ~= nil then w.id, w.name = c and c.id or nil, e.n; end
                    out[#out + 1] = {
                        w = w,
                        id = c and c.id or nil, name = e.n, slots = c and c.slots or M.slot_mask(e.s, w),
                        rare = (c and c.rare) or e.r or false, st = st, src = e.src, modes = e.m,
                        wiki = true, aug = e.a ~= nil, pick = e.p or false, level = e.l,
                        owned = c and opts.owned and opts.owned[c.id] or nil,
                    };
                end
            end
        end
    end
    -- the client's own items the wiki doesn't list (retail-accurate gear). They must
    -- exist on CatsEyeXI (dpserveritems.lua), and with a game mode picked (ACE by
    -- default) only the 75-era item ranges count: later retail gear (Adoulin and on,
    -- ids 20000+) isn't obtainable there. Gear you own always counts.
    local era_only = opts.mode ~= nil and opts.mode ~= 'any';
    for _, c in ipairs(opts.client or {}) do
        local w = c.w;
        if w ~= nil and not opts.weapons then w = false; end
        local owned_c = opts.owned and opts.owned[c.id] or nil;
        local era_ok = owned_c ~= nil
            or ((srvitems == nil or srvitems.has(c.id)) and (not era_only or (c.id or 0) < M.ERA_MAX_ID));
        if era_ok and w ~= false and not wiki_ids[c.id] and c.race_ok ~= false and c.st ~= nil and (w ~= nil or relevant(c.st, keys)) then
            out[#out + 1] = {
                w = w,
                id = c.id, name = c.name, slots = c.slots, rare = c.rare or false, st = c.st,
                src = nil, modes = nil, wiki = false, level = c.level,
                owned = opts.owned and opts.owned[c.id] or nil,
            };
        end
    end
    return out;
end

return M;
