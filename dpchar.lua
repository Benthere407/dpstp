--[[
dpchar - your character as the calculator sees it: job traits, merits, combat and
magic skills, base stats. Pure data + small helpers; dpstp.lua feeds it.

Data comes from VanaCore's game data (addons/vanacore/libs/gamedata, generated from
the CatsEyeXI server's own sql: traits.lua, merits.lua). If that folder isn't there
the module still works, just without traits / merit names.

Merits: read from the game's memory when the addon loads (the same place the
"timers" addon reads them), and from packet 0x08C, which CatsEyeXI sends at every
zone-in and whenever a merit changes. They are also saved per character so they are
known right after a reload.
]]

local M = {};

---------------------------------------------------------------------------- game data
local GD_DIR = nil;
local function try_dirs()
    local here = (debug.getinfo(1, 'S').source or ''):gsub('^@', ''):gsub('[^/\\]*$', '');
    return {
        here .. '../../vanacore/libs/gamedata/',
        here .. '..\\..\\vanacore\\libs\\gamedata\\',
    };
end
local function load_gd(name)
    for _, d in ipairs(try_dirs()) do
        local f = loadfile(d .. name .. '.lua');
        if f then
            local ok, t = pcall(f);
            if ok and type(t) == 'table' then GD_DIR = d; return t; end
        end
    end
    return nil;
end
M.TRAITS = load_gd('traits');
M.MERITS = load_gd('merits');
M.gamedata_dir = function() return GD_DIR; end

-- LandSandBoat modifier names -> calculator stat keys (what the Best tabs use)
local MOD_KEY = {
    ACC = 'acc', ATT = 'atk', DOUBLE_ATTACK = 'da', TRIPLE_ATTACK = 'ta',
    QUAD_ATTACK = 'qa', CRITHITRATE = 'crit', CRIT_DMG_INCREASE = 'critdmg',
};
M.MOD_KEY = MOD_KEY;

-- BLU spell traits: the bludex addon's CatsEyeXI data (data/spells.lua gives each
-- blue spell's trait category + weight, data/traits.lua the tier ladders).
local function load_bludex(name)
    local here = (debug.getinfo(1, 'S').source or ''):gsub('^@', ''):gsub('[^/\\]*$', '');
    for _, d in ipairs({ here .. '../bludex/data/', here .. '..\\bludex\\data\\' }) do
        local f = loadfile(d .. name .. '.lua');
        if f then
            local ok, t = pcall(f);
            if ok and type(t) == 'table' then return t; end
        end
    end
    return nil;
end
M.BLU_SPELLS = load_bludex('spells');
M.BLU_TRAITS = load_bludex('traits');
M.blu_data = function() return M.BLU_SPELLS ~= nil and M.BLU_TRAITS ~= nil; end

-- the traits your set blue spells give: { [trait id] = { name, key -> value, points } }
-- spells = list of { id, name } (what dpstp reads from your set)
function M.blu_traits(spells)
    local out = {};
    if M.BLU_SPELLS == nil or M.BLU_TRAITS == nil then return out, {}; end
    local pts, used = {}, {};
    for _, sp in ipairs(spells or {}) do
        local d = M.BLU_SPELLS.spells and M.BLU_SPELLS.spells[sp.id or -1] or nil;
        if d and d.trait and d.trait.category then
            local c = d.trait.category;
            pts[c] = (pts[c] or 0) + (d.trait.weight or 0);
            used[c] = used[c] or {};
            used[c][#used[c] + 1] = d.name;
        end
    end
    for c, p in pairs(pts) do
        local cat = M.BLU_TRAITS.categories and M.BLU_TRAITS.categories[c] or nil;
        local tier = nil;
        for _, t in ipairs(cat and cat.tiers or {}) do
            if p >= t.points and (tier == nil or t.points > tier.points) then tier = t; end
        end
        if tier then
            local vals = {};
            for _, m in ipairs(tier.mods or {}) do
                local key = MOD_KEY[m.stat];
                if key then vals[key] = m.value; end
            end
            if next(vals) ~= nil then
                local name = (M.BLU_TRAITS.traitNames and M.BLU_TRAITS.traitNames[tier.traitId]) or cat.name;
                out[tier.traitId] = { name = name, vals = vals, points = p, spells = used[c] };
            end
        end
    end
    return out;
end

-- the stat bonuses your set blue spells give (STR+1 ...): { [key] = value }.
-- The game counts these in the "+N" part of a stat, not the base, so the
-- calculator adds them to your base stats.
local BLU_STAT = { STR = 'str', DEX = 'dex', VIT = 'vit', AGI = 'agi', INT = 'int', MND = 'mnd', CHR = 'chr',
                   ACC = 'acc', ATT = 'atk' };
function M.blu_stats(spells)
    local out = {};
    if M.BLU_SPELLS == nil then return out; end
    for _, sp in ipairs(spells or {}) do
        local d = M.BLU_SPELLS.spells and M.BLU_SPELLS.spells[sp.id or -1] or nil;
        for _, m in ipairs(d and d.mods or {}) do
            local k = BLU_STAT[m.stat];
            if k then out[k] = (out[k] or 0) + (m.value or 0); end
        end
    end
    return out;
end

-- job traits you have from your main and support job (+ BLU spell traits when
-- blu is given). Tiers of one trait don't add up: the highest you qualify for
-- counts -- main, support and blue magic compete (CatsEyeXI: a blue tier above
-- your job's does apply).
-- Returns { [key] = value }, list of { name, value, key, from }.
function M.traits(mj, ml, sj, sl, blu)
    local out, list = {}, {};
    if M.TRAITS == nil and blu == nil then return out, list; end
    local best = {};   -- [trait id] = { [key] = { value, from, name } }
    for tid, t in pairs(M.TRAITS or {}) do
        for _, lv in ipairs(t.levels or {}) do
            local key = MOD_KEY[lv.mod];
            if key ~= nil and (lv.merit or 0) == 0 then
                local from = nil;
                if lv.job == mj and (ml or 0) >= lv.level then from = 'main'; end
                if lv.job == sj and (sl or 0) >= lv.level then from = from or 'sub'; end
                if from then
                    local id = t.id or tid;
                    best[id] = best[id] or {};
                    local b = best[id][key];
                    if b == nil or lv.value > b.value then best[id][key] = { value = lv.value, from = from, name = t.name }; end
                end
            end
        end
    end
    for tid, bt in pairs(blu or {}) do
        for key, v in pairs(bt.vals) do
            best[tid] = best[tid] or {};
            local b = best[tid][key];
            if b == nil or v > b.value then
                best[tid][key] = { value = v, from = 'blue', name = bt.name, points = bt.points, spells = bt.spells };
            end
        end
    end
    for _, keys in pairs(best) do
        for key, b in pairs(keys) do
            out[key] = (out[key] or 0) + b.value;
            list[#list + 1] = { name = b.name, value = b.value, key = key, from = b.from, points = b.points, spells = b.spells };
        end
    end
    table.sort(list, function(a, b) return a.name < b.name; end);
    return out, list;
end

---------------------------------------------------------------------------- merits
-- merits that change melee damage and are NOT already in the numbers the game
-- shows you (skill and stat merits are already in your skills / stats):
--   id = { key, per merit }
M.MERIT_EFFECT = {
    [324]  = { 'crit', 1 },        -- Critical Hit Rate (all jobs)
    [392]  = { 'da', 1 },          -- WAR Double Attack Rate
    [712]  = { 'ta', 1 },          -- THF Triple Attack Rate
    [1092] = { 'store_tp', 2 },    -- SAM Store TP Effect
    [2326] = { 'acc', 5 },         -- melee Accuracy (job group 2)
};

M.merits = {};       -- [id] = count
M.merits_from = nil; -- 'memory' | 'packet' | 'file'

-- packet 0x08C: u16 count, u16 pad, { u16 id, u8 next, u8 count } x count.
-- An odd id is "this merit back to zero" (id | 1).
function M.on_packet(data)
    if type(data) ~= 'string' or #data < 0x0C then return false; end
    local n = (data:byte(0x05) or 0) + (data:byte(0x06) or 0) * 256;
    local got = false;
    for i = 0, n - 1 do
        local off = 0x08 + i * 4;
        if off + 4 > #data then break; end
        local id = (data:byte(off + 1) or 0) + (data:byte(off + 2) or 0) * 256;
        local cnt = data:byte(off + 4) or 0;
        if id % 2 == 1 then id = id - 1; cnt = 0; end
        if id > 0 then M.merits[id] = cnt; got = true; end
    end
    if got then M.merits_from = 'packet'; end
    return got;
end

-- the merit list in game memory (as the timers addon reads it)
function M.read_memory()
    local ok, n = pcall(function()
        local inv = AshitaCore:GetPointerManager():Get('inventory');
        if inv == nil or inv == 0 then return 0; end
        local p = ashita.memory.read_uint32(inv);
        if p == 0 then return 0; end
        p = ashita.memory.read_uint32(p);
        if p == 0 then return 0; end
        p = p + 0x28A44;
        local count = ashita.memory.read_uint16(p + 2);
        local mp = ashita.memory.read_uint32(p + 4);
        if count == nil or count == 0 or count > 1024 or mp == 0 then return 0; end
        local t = {};
        for _ = 1, count do
            local id = ashita.memory.read_uint16(mp);
            t[id] = ashita.memory.read_uint8(mp + 3);
            mp = mp + 4;
        end
        local real = 0;
        for id, c in pairs(t) do if M.MERITS == nil or M.MERITS[id] ~= nil then real = real + 1; end end
        if real == 0 then return 0; end
        M.merits = t;
        return count;
    end);
    if ok and (n or 0) > 0 then M.merits_from = 'memory'; return true; end
    return false;
end

local function job_bit(mask, job)
    if mask == nil or job == nil or job < 1 then return false; end
    return math.floor(mask / 2 ^ (job - 1)) % 2 == 1;
end

-- what your merits add for this main job: { [key] = value }, list of { name, count, value, key }
function M.merit_bonus(mj)
    local out, list = {}, {};
    for id, eff in pairs(M.MERIT_EFFECT) do
        local cnt = M.merits[id] or 0;
        local def = M.MERITS and M.MERITS[id] or nil;
        local applies = (def == nil) or job_bit(def.jobs, mj);
        if cnt > 0 and applies then
            local v = cnt * eff[2];
            out[eff[1]] = (out[eff[1]] or 0) + v;
            list[#list + 1] = { name = def and def.display or ('merit ' .. id), count = cnt, value = v, key = eff[1] };
        end
    end
    table.sort(list, function(a, b) return a.name < b.name; end);
    return out, list;
end

-- every merit you have, for the Character tooltip: list of { name, count }
function M.merit_list()
    local list = {};
    for id, cnt in pairs(M.merits) do
        if cnt > 0 then
            local def = M.MERITS and M.MERITS[id] or nil;
            list[#list + 1] = { id = id, name = def and def.display or ('#' .. id), count = cnt, cat = def and def.category or 99 };
        end
    end
    table.sort(list, function(a, b) if a.cat ~= b.cat then return a.cat < b.cat; end return a.name < b.name; end);
    return list;
end

-- save / load: one "id count" per line
function M.save(path)
    local f = io.open(path, 'w');
    if f == nil then return false; end
    for id, c in pairs(M.merits) do f:write(('%d %d\n'):format(id, c)); end
    f:close();
    return true;
end
function M.load(path)
    local f = io.open(path, 'r');
    if f == nil then return false; end
    local t, any = {}, false;
    for line in f:lines() do
        local id, c = line:match('^(%d+)%s+(%d+)');
        if id then t[tonumber(id)] = tonumber(c); any = true; end
    end
    f:close();
    if any then M.merits = t; M.merits_from = 'file'; end
    return any;
end

---------------------------------------------------------------------------- skills
-- skill ids (LandSandBoat): combat 1-12, ranged 25-27, defensive 28-31, magic 32-45
M.SKILL_NAMES = {
    [1] = 'Hand-to-Hand', [2] = 'Dagger', [3] = 'Sword', [4] = 'Great Sword', [5] = 'Axe',
    [6] = 'Great Axe', [7] = 'Scythe', [8] = 'Polearm', [9] = 'Katana', [10] = 'Great Katana',
    [11] = 'Club', [12] = 'Staff', [25] = 'Archery', [26] = 'Marksmanship', [27] = 'Throwing',
    [28] = 'Guarding', [29] = 'Evasion', [30] = 'Shield', [31] = 'Parrying',
    [32] = 'Divine', [33] = 'Healing', [34] = 'Enhancing', [35] = 'Enfeebling', [36] = 'Elemental',
    [37] = 'Dark', [38] = 'Summoning', [39] = 'Ninjutsu', [40] = 'Singing', [41] = 'String',
    [42] = 'Wind', [43] = 'Blue', [44] = 'Geomancy', [45] = 'Handbell',
};
M.COMBAT_SKILLS = { 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 25, 26, 27, 28, 29, 30, 31 };
M.MAGIC_SKILLS = { 32, 33, 34, 35, 36, 37, 38, 39, 40, 41, 42, 43, 44, 45 };

return M;
