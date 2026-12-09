-- dpstp: Hero window (equipment layout).
--
--   rail | inventory (filter, search, item grid) | equipment grid (4 x 4, the
--   game's own order) | attributes (the TP computer's numbers)
--
-- Items are the game's own icons (dpicons). This window only shows gear and
-- works out what is best: it never equips or removes anything (no equip packets,
-- no /equip commands). Change gear yourself in game.
local imgui = require('imgui');
local icons_ok, icons = pcall(require, 'dpicons');
if not icons_ok then icons = nil; end
local pr_ok, prestige = pcall(require, 'dpprestige');
if not pr_ok or type(prestige) ~= 'table' then prestige = nil; end
local sv_ok, server = pcall(require, 'dpserver');   -- Mog Vault / Squire (server-side storage)
if not sv_ok or type(server) ~= 'table' then server = nil; end

local M = {};
local U;                 -- helpers handed over by dpstp.lua (M.setup)
-- Window scale (the header's < 100% > box, 75% to 150%): text follows the font size,
-- Z(n) is n pixels at the scale for the fixed sizes.
local S = 1;
local function Z(n) return n * S; end

local CORNERS_ALL = ImDrawFlags_RoundCornersAll or ImDrawCornerFlags_All or 15;

---------------------------------------------------------------------------- slots
local SLOT = {
    [0] = { key = 'main',  label = 'Main',    short = 'MAIN'  },
    [1] = { key = 'sub',   label = 'Sub',     short = 'SUB'   },
    [2] = { key = 'range', label = 'Range',   short = 'RNG'   },
    [3] = { key = 'ammo',  label = 'Ammo',    short = 'AMMO'  },
    [4] = { key = 'head',  label = 'Head',    short = 'HEAD'  },
    [5] = { key = 'body',  label = 'Body',    short = 'BODY'  },
    [6] = { key = 'hands', label = 'Hands',   short = 'HANDS' },
    [7] = { key = 'legs',  label = 'Legs',    short = 'LEGS'  },
    [8] = { key = 'feet',  label = 'Feet',    short = 'FEET'  },
    [9] = { key = 'neck',  label = 'Neck',    short = 'NECK'  },
    [10] = { key = 'waist', label = 'Waist',  short = 'WAIST' },
    [11] = { key = 'ear1',  label = 'Ear 1',  short = 'EAR'   },
    [12] = { key = 'ear2',  label = 'Ear 2',  short = 'EAR'   },
    [13] = { key = 'ring1', label = 'Ring 1', short = 'RING'  },
    [14] = { key = 'ring2', label = 'Ring 2', short = 'RING'  },
    [15] = { key = 'back',  label = 'Back',   short = 'BACK'  },
};

local function bit_of(s) return bit.lshift(1, s); end
local MASK_WEAPON = 0x000F;
local MASK_ARMOR  = bit.bor(0x01F0, 0x8000);
local MASK_ACC    = 0x7E00;

-- Bags the game lets you equip from.
local BAGS = {
    { id = 0,  name = 'Inventory' }, { id = 8,  name = 'Wardrobe' },
    { id = 10, name = 'Wardrobe 2' }, { id = 11, name = 'Wardrobe 3' }, { id = 12, name = 'Wardrobe 4' },
    { id = 13, name = 'Wardrobe 5' }, { id = 14, name = 'Wardrobe 6' }, { id = 15, name = 'Wardrobe 7' },
    { id = 16, name = 'Wardrobe 8' },
};
local BAG_NAME = {};
for _, b in ipairs(BAGS) do BAG_NAME[b.id] = b.name; end

-- Everywhere else gear can be kept (searched, not equippable). Same container list
-- and Storage Slip decoding as the Dupefinder addon.
local STORE_NAME = {
    [1] = 'Mog Safe', [2] = 'Storage', [4] = 'Mog Locker', [5] = 'Mog Satchel', [6] = 'Mog Sack',
    [7] = 'Mog Case', [9] = 'Mog Safe 2',
};
local STORE_SKIP = { [3] = true };   -- 3 = Temporary items
local MAX_CONTAINER = 63;
local SLIP_FIRST, SLIP_LAST = 29312, 29339;
local SLIP_DATA = nil;   -- [slip item id] = { item id, ... } (loaded on first use)
local function slip_data()
    if SLIP_DATA ~= nil then return SLIP_DATA; end
    SLIP_DATA = {};
    local base = (addon and addon.path) or '';
    for _, rel in ipairs({ '..\\trove\\data\\slip_data.lua', '..\\Dupefinder\\dupe_slips.lua' }) do
        local ok, fn = pcall(loadfile, base .. rel);
        if ok and fn ~= nil then
            local ok2, t = pcall(fn);
            if ok2 and type(t) == 'table' then SLIP_DATA = t; break; end
        end
    end
    return SLIP_DATA;
end
-- A slip keeps one bit per item, in list order: item n is bit (n-1)%8 of byte (n-1)/8.
local function slip_has(extra, idx)
    if type(extra) ~= 'string' then return false; end
    local b = extra:byte(math.floor((idx - 1) / 8) + 1) or 0;
    return bit.band(bit.rshift(b, (idx - 1) % 8), 1) ~= 0;
end

-- Filter dropdown: groups first, then one entry per slot.
local FILTERS = {
    { label = 'All',         mask = 0xFFFF },
    { label = 'Weapons',     mask = MASK_WEAPON },
    { label = 'Armor',       mask = MASK_ARMOR },
    { label = 'Accessories', mask = MASK_ACC },
};
for _, s in ipairs({ 0, 1, 2, 3, 4, 5, 6, 7, 8, 15, 9, 10, 11, 13 }) do
    local lab = SLOT[s].label;
    if s == 11 then lab = 'Earrings'; elseif s == 13 then lab = 'Rings'; end
    FILTERS[#FILTERS + 1] = { label = lab, mask = (s == 11 or s == 13) and bit.bor(bit_of(s), bit_of(s + 1)) or bit_of(s), slot = s };
end

---------------------------------------------------------------------------- state
local ui = {
    tab = 'equip',
    filter = 1,
    search = { '' },
    hide_unusable = false,
    source = 'mine',     -- 'mine': your gear  |  'cat': every CatsEyeXI item your job can wear (the gear list)
    show_storage = true, -- also list gear in the Mog Safe / Storage / Locker / Satchel / Sack / Case / slips
    drag = nil,          -- { kind = 'item'|'slot', id, bag, index, slots, slot }
    slot_rects = {},     -- slot -> { x, y, s } this frame
    inv_rect = nil,
    inv = {},            -- cached equippable items
    inv_time = -10,
    equipped = {},       -- slot -> { id, bag, index, name }
    eq_time = -10,
    flash = nil,         -- { slot, t } after an equip request
};
local best = nil;          -- dpbest module (M.attach_best)

-- Calculate in the background (a progress bar shows while it runs; the game keeps going)
local function run_calc(c, mode, label)
    if best == nil then return; end
    if best.busy and best.busy() then return; end
    local cc = U.get_calc and U.get_calc() or c;
    local function work()
        if best.calculate_all then best.calculate_all(cc, mode); else best.calculate(cc, mode); end
    end
    if best.start_job then
        best.start_job(label or 'Calculating', work, function(ok, err)
            if not ok and best.states[mode] then best.states[mode].error = tostring(err):gsub('^[^:]*:%d+: ', ''); end
        end);
    else work(); end
end

local function res_item(id)
    local ok, r = pcall(function() return AshitaCore:GetResourceManager():GetItemById(id); end);
    if ok then return r; end
    return nil;
end

local function item_name(r)
    if r == nil then return '?'; end
    local n = r.Name;
    if type(n) == 'table' then n = n[1]; end
    return tostring(n or '?');
end

local function item_desc(r)
    if r == nil then return ''; end
    local d = r.Description;
    if type(d) == 'table' then d = d[1]; end
    return (type(d) == 'string') and d or '';
end

local function player_job()
    local ok, j, l = pcall(function()
        local p = AshitaCore:GetMemoryManager():GetPlayer();
        return p:GetMainJob(), p:GetMainJobLevel();
    end);
    if not ok then j, l = 0, 99; end
    -- "Plan as" job / level (Equipment tab)
    local P = best and best.params or nil;
    if P then j, l = P.plan_job or j, P.plan_level or l; end
    return j or 0, l or 99;
end

-- Race id 1-8 (Hume M/F, Elvaan M/F, Taru M/F, Mithra, Galka); 0 if unknown.
local function player_race()
    local ok, r = pcall(function()
        local mm = AshitaCore:GetMemoryManager();
        local idx = mm:GetParty():GetMemberTargetIndex(0);
        return mm:GetEntity():GetRace(idx);
    end);
    if ok and type(r) == 'number' then return r; end
    return 0;
end

local function job_abbr(j)
    local ok, n = pcall(function() return AshitaCore:GetResourceManager():GetString('jobs.names_abbr', j); end);
    if ok and type(n) == 'string' and n ~= '' then return n; end
    return nil;
end

-- The jobs an item is for, as the game lists them ("All Jobs", or "WAR PLD DRK").
local function jobs_text(mask)
    if mask == 0 then return nil; end
    local names, all = {}, true;
    for j = 1, 22 do
        if bit.band(mask, bit_of(j)) ~= 0 then
            names[#names + 1] = job_abbr(j) or tostring(j);
        else
            all = all and (job_abbr(j) == nil);   -- jobs the client doesn't know don't count
        end
    end
    if all and #names >= 20 then return 'All Jobs'; end
    return table.concat(names, ' ');
end

local function refresh_equipped()
    local now = os.clock();
    if now - ui.eq_time < 0.25 then return; end
    ui.eq_time = now;
    local inv = AshitaCore:GetMemoryManager():GetInventory();
    for s = 0, 15 do
        local e = nil;
        pcall(function()
            local eq = inv:GetEquippedItem(s);
            if eq == nil or eq.Index == 0 then return; end
            local bag = bit.rshift(bit.band(eq.Index, 0xFF00), 8);
            local idx = eq.Index % 0x100;
            local it = inv:GetContainerItem(bag, idx);
            if it == nil or it.Id == nil or it.Id == 0 or it.Id == 65535 then return; end
            local r = res_item(it.Id);
            e = { id = it.Id, bag = bag, index = idx, name = item_name(r), desc = item_desc(r) };
        end);
        ui.equipped[s] = e;
    end
end

-- One grid entry for an equippable item (nil for anything else).
local function make_entry(id, bag, index, job, lvl, race)
    local r = res_item(id);
    local slots = r and tonumber(r.Slots) or 0;
    if slots == nil or slots <= 0 then return nil; end
    local jobs = tonumber(r.Jobs) or 0;
    local need = tonumber(r.Level) or 0;
    local races = tonumber(r.Races) or 0;
    -- why it can't be worn right now (nil = it can)
    local why = nil;
    if job ~= 0 and jobs ~= 0 and bit.band(jobs, bit_of(job)) == 0 then
        why = ('Not for %s'):format(job_abbr(job) or 'your job');
    elseif need > (lvl or 99) then
        why = ('Needs Lv.%d (you are %d)'):format(need, lvl or 0);
    elseif race ~= 0 and races ~= 0 and bit.band(races, bit_of(race)) == 0 then
        why = 'Not for your race';
    end
    return {
        id = id, bag = bag, index = index, slots = slots,
        name = item_name(r), desc = item_desc(r), level = need,
        jobs = jobs_text(jobs), why = why, usable = (why == nil), can_wear = (why == nil),
        rare = bit.band(tonumber(r.Flags) or 0, 0x8000) ~= 0,
    };
end

-- weapons, then armour top to bottom, then accessories; A-Z inside. What you can
-- equip now first, then stored gear you could wear, then the rest.
local function sort_items(list)
    local function first_slot(m) for s_ = 0, 15 do if bit.band(m, bit_of(s_)) ~= 0 then return s_; end end return 99; end
    local ORDER = { [0] = 0, 1, 2, 3, 4, 5, 6, 7, 8, 10, 11, 12, 12, 13, 13, 9 };
    for _, e in ipairs(list) do
        e.sort = ORDER[first_slot(e.slots)] or 99; e.lname = e.name:lower(); e.ldesc = e.desc:lower();
        e.rank = e.usable and 0 or ((e.stored and e.can_wear) and 1 or 2);
    end
    table.sort(list, function(a, b)
        if a.rank ~= b.rank then return a.rank < b.rank; end
        if a.sort ~= b.sort then return a.sort < b.sort; end
        if a.lname ~= b.lname then return a.lname < b.lname; end
        return a.bag * 100 + a.index < b.bag * 100 + b.index;
    end);
    return list;
end

-- Every equippable item in the bags the game lets you equip from. include_equipped
-- also returns what you are wearing right now (the grid hides those; the Best tab
-- needs them as candidates).
local function scan_items(include_equipped)
    local list = {};
    local inv = AshitaCore:GetMemoryManager():GetInventory();
    local job, lvl = player_job();
    local race = player_race();
    for _, b in ipairs(BAGS) do
        local max = 80;
        pcall(function() local m = inv:GetContainerCountMax(b.id); if m ~= nil then max = m; end end);
        for i = 1, max do
            local ok, it = pcall(function() return inv:GetContainerItem(b.id, i); end);
            if ok and it ~= nil and it.Id ~= nil and it.Id ~= 0 and it.Id ~= 65535 and (include_equipped or (it.Flags or 0) ~= 5) then
                local e = make_entry(it.Id, b.id, i, job, lvl, race);
                if e ~= nil then
                    e.worn = (it.Flags or 0) == 5;
                    list[#list + 1] = e;
                end
            end
        end
    end
    return sort_items(list);
end

-- Gear kept anywhere you can't equip from: Mog Safe / Safe 2 / Storage / Locker /
-- Satchel / Sack / Case (and any other container the client has), plus every item
-- stored on a Storage Slip you own. Entries are marked stored (search only).
local function scan_storage()
    local list = {};
    local inv = AshitaCore:GetMemoryManager():GetInventory();
    local job, lvl = player_job();
    local race = player_race();
    local slips = {};
    for bag = 0, MAX_CONTAINER do
        if not STORE_SKIP[bag] then
            local max = 0;
            pcall(function() max = inv:GetContainerCountMax(bag) or 0; end);
            for i = 1, max do
                local ok, it = pcall(function() return inv:GetContainerItem(bag, i); end);
                if ok and it ~= nil and it.Id ~= nil and it.Id ~= 0 and it.Id ~= 65535 then
                    if it.Id >= SLIP_FIRST and it.Id <= SLIP_LAST then
                        slips[#slips + 1] = { id = it.Id, bag = bag, extra = it.Extra };
                    elseif BAG_NAME[bag] == nil then
                        local e = make_entry(it.Id, bag, i, job, lvl, race);
                        if e ~= nil then
                            e.stored, e.loc = true, STORE_NAME[bag] or ('Container ' .. bag);
                            e.usable = false;
                            list[#list + 1] = e;
                        end
                    end
                end
            end
        end
    end
    -- Mog Vault / Squire: read from the server (dpserver.lua), saved between sessions
    if server ~= nil then
        for n, sys in ipairs({ 'vault', 'squire' }) do
            for i, it in ipairs(server[sys].items) do
                local e = make_entry(it.id, 2000 + n * 1000, i, job, lvl, race);
                if e ~= nil then
                    e.stored, e.loc, e.server = true, it.place, true;
                    e.usable = false;
                    list[#list + 1] = e;
                end
            end
        end
    end
    local data = slip_data();
    for _, sl in ipairs(slips) do
        local items = data[sl.id];
        if items ~= nil then
            local num = sl.id - SLIP_FIRST + 1;
            local where = BAG_NAME[sl.bag] or STORE_NAME[sl.bag] or ('Container ' .. sl.bag);
            for idx, iid in ipairs(items) do
                if slip_has(sl.extra, idx) then
                    local e = make_entry(iid, 1000 + num, idx, job, lvl, race);
                    if e ~= nil then
                        e.stored, e.loc = true, ('Storage Slip %02d (%s)'):format(num, where);
                        e.usable = false;
                        list[#list + 1] = e;
                    end
                end
            end
        end
    end
    return list;
end

-- Every item of the gear list (dpgeardb.lua: CatsEyeXI gear + the client's items
-- that exist there) your job and level can wear, as inventory entries. Built when
-- the panel switches to it (and again when your job, level or game mode change).
local function cat_entries()
    local key = '?';
    pcall(function()
        local p_ = AshitaCore:GetMemoryManager():GetPlayer();
        key = ('%s:%s:%s'):format(tostring(p_:GetMainJob()), tostring(p_:GetMainJobLevel()), tostring(best and best.params.gear_mode));
    end);
    if ui.cat_list ~= nil and ui.cat_key == key then return ui.cat_list; end
    local list = {};
    local ok, db = false, nil;
    if U.gear_db then ok, db = pcall(U.gear_db); end
    ui.cat_err = (not ok) and tostring(db) or ((U.gear_db == nil or db == nil) and 'The gear list (dpgeardb.lua) is not loaded.' or nil);
    for i, d in ipairs((ok and db) or {}) do
        local r = (d.id and d.id > 0) and res_item(d.id) or nil;
        local desc = r and item_desc(r) or '';
        if d.wiki then
            local parts = {};
            for _, k in ipairs((best and best.KEYS) or {}) do
                local v = d.st and d.st[k] or 0;
                if v ~= 0 then parts[#parts + 1] = ('%s %+d'):format(k, v); end
            end
            desc = 'CatsEyeXI: ' .. table.concat(parts, '  ') .. (d.aug and ' (fully augmented)' or '');
        end
        list[#list + 1] = {
            id = d.id or 0, bag = -2, index = i, slots = d.slots or 0, name = d.name or '?', desc = desc,
            level = d.level or 0, usable = true, can_wear = true, rare = d.rare,
            cat = true, db = d, st = d.st, w = d.w, owned = d.owned,
        };
    end
    sort_items(list);
    ui.cat_list, ui.cat_key = list, key;
    return list;
end

local function refresh_inventory(force)
    local now = os.clock();
    if not force and now - ui.inv_time < 1.0 then return; end
    ui.inv_time = now;
    if ui.source == 'cat' then ui.inv = cat_entries(); return; end
    -- what you wear now is listed too (marked), so it can go in your sets
    local list = scan_items(true);
    if ui.show_storage then
        -- Vault / Squire: the lists saved from your last read (no packets here; the
        -- server is only asked when you press "Read Vault / Squire")
        local srv_changed = false;
        if server ~= nil then
            server.load();
            srv_changed = server.version ~= ui.srv_version;
            ui.srv_version = server.version;
        end
        -- the stored bags change rarely: rescan them every few seconds
        if force or srv_changed or ui.store_cache == nil or now - (ui.store_time or -10) > 4 then
            local ok, st = pcall(scan_storage);
            ui.store_cache = ok and st or {};
            ui.store_time = now;
        end
        for _, e in ipairs(ui.store_cache) do list[#list + 1] = e; end
        sort_items(list);
    end
    ui.inv = list;
end

---------------------------------------------------------------------------- equip
local function queue_cmd(s)
    pcall(function() AshitaCore:GetChatManager():QueueCommand(1, s); end);
end

-- (No equipping: this addon never changes your gear.)

---------------------------------------------------------------------------- drawing helpers
local function DL() return imgui.GetWindowDrawList(); end

local function fg_dl()
    if type(imgui.GetForegroundDrawList) == 'function' then
        local ok, d = pcall(imgui.GetForegroundDrawList);
        if ok and d then return d; end
    end
    return DL();
end

-- Small diamond (the attribute icons).
local function diamond(dl, cx, cy, r, c)
    dl:AddTriangleFilled({ cx, cy - r }, { cx + r, cy }, { cx - r, cy }, c);
    dl:AddTriangleFilled({ cx - r, cy }, { cx + r, cy }, { cx, cy + r }, c);
end

local function draw_icon(id, x, y, size, alpha, dl)
    if icons and icons.draw(id, x, y, size, alpha, nil, dl) then return true; end
    -- no texture (preview, or the client has none): a lettered tile
    dl = dl or DL();
    local r = res_item(id);
    local n = item_name(r);
    dl:AddRectFilled({ x, y }, { x + size, y + size }, U.col(U.VC.frame, alpha or 1), 4);
    local ini = n:sub(1, 2);
    dl:AddText({ x + size * 0.5 - U.text_w(ini) * 0.5, y + size * 0.5 - U.line_h() * 0.5 }, U.col(U.HUD.subtext, alpha or 1), ini);
    return false;
end

-- the augments on the real item (when we know which bag slot it is in)
local function aug_lines(e)
    if best == nil or best.item_stats == nil or e.id == nil or (e.bag or -1) < 0 or (e.index or -1) < 0 then return nil; end
    local out = nil;
    pcall(function()
        local it = AshitaCore:GetMemoryManager():GetInventory():GetContainerItem(e.bag, e.index);
        if it == nil or it.Id ~= e.id then return; end
        local _, aug = best.item_stats(it, res_item(e.id), e.id);
        for _, d in ipairs(aug and aug.decoded or {}) do
            if d.text and d.text ~= '' then
                out = out or {};
                out[#out + 1] = d.text;
            elseif d.skipped == nil and d.id and d.id ~= 0 then
                out = out or {};
                out[#out + 1] = ('(augment #%d, value %d)'):format(d.id, (d.raw or 0) + 1);
            end
        end
    end);
    return out;
end

local function item_tooltip(e, extra)
    local lines = { e.name };
    if e.desc ~= nil and e.desc ~= '' then lines[#lines + 1] = e.desc; end
    local augs = aug_lines(e);
    if augs then lines[#lines + 1] = 'Augments: ' .. table.concat(augs, '  '); end
    -- latent effects / set: from the server data, with whether the last Calculate counted them
    local srv = best and best.server_stats and e.id and best.server_stats[e.id] or nil;
    if srv and srv.lat and best.latent_lines then
        local NAMES = { acc = 'Accuracy', atk = 'Attack', attp = 'Attack%', da = 'Double Attack%', ta = 'Triple Attack%',
            qa = 'Quad Attack%', crit = 'Crit rate%', critdmg = 'Crit dmg%', wsd = 'WS dmg%', store_tp = 'Store TP',
            dual_wield = 'Dual Wield%', haste = 'Haste%', martial_arts = 'Martial Arts' };
        for _, l in ipairs(best.latent_lines(srv.lat, best.last_latent_sit)) do
            local mark;
            if best.last_latent_sit == nil then mark = '';
            elseif l.on >= 1 then mark = '  [counted]';
            elseif l.on > 0 then mark = ('  [counted %d%% of the time]'):format(math.floor(l.on * 100 + 0.5));
            else mark = '  [not counted]'; end
            lines[#lines + 1] = ('Latent: %s %+g  (%s)%s'):format(NAMES[l.key] or l.key:upper(), l.value, l.text, mark);
        end
    end
    if srv and srv.set and best.SETS and best.SETS[srv.set] then
        local d = best.SETS[srv.set];
        local parts = {};
        for k, vs in pairs(d.b) do
            local t = {};
            for i, v in ipairs(vs) do t[#t + 1] = ('%d pc %+g'):format(d.min + i - 1, v); end
            parts[#parts + 1] = k:upper() .. ': ' .. table.concat(t, ', ');
        end
        lines[#lines + 1] = 'Set bonus (counted when the set has the pieces): ' .. table.concat(parts, '; ');
    end
    local foot = {};
    if (e.level or 0) > 0 then foot[#foot + 1] = 'Lv.' .. e.level; end
    if e.jobs then foot[#foot + 1] = e.jobs; end
    if e.loc then foot[#foot + 1] = e.loc; elseif BAG_NAME[e.bag] then foot[#foot + 1] = BAG_NAME[e.bag]; end
    if #foot > 0 then lines[#lines + 1] = table.concat(foot, '  \194\183  '); end
    if extra then lines[#lines + 1] = extra; end
    imgui.SetTooltip(table.concat(lines, '\n'));
end

---------------------------------------------------------------------------- rail
local RAIL = {
    { tab = 'equip',    tip = 'Equipment' },
    { tab = 'best_tp',  tip = 'Best TP Set' },
    { tab = 'best_ws',  tip = 'Best WS Set' },
    { tab = 'upgrades', tip = 'Upgrades' },
    { tab = 'simulate', tip = 'Simulate' },
    { tab = 'prestige', tip = 'Prestige' },
    { tab = 'log',      tip = 'DPS log' },
};

local function rail_glyph(dl, tab, cx, cy, c)
    if tab == 'equip' then
        -- shield
        dl:AddRectFilled({ cx - 8, cy - 9 }, { cx + 8, cy + 1 }, c, 2);
        dl:AddTriangleFilled({ cx - 8, cy + 1 }, { cx + 8, cy + 1 }, { cx, cy + 10 }, c);
        dl:AddRectFilled({ cx - 1, cy - 6 }, { cx + 1, cy + 5 }, U.col(U.VC.side), 0);
        dl:AddRectFilled({ cx - 5, cy - 3 }, { cx + 5, cy - 1 }, U.col(U.VC.side), 0);
    elseif tab == 'prestige' then
        -- star
        local P = {};
        for i = 0, 9 do
            local a = -math.pi / 2 + i * math.pi / 5;
            local r = (i % 2 == 0) and 10 or 4.2;
            P[i] = { cx + math.cos(a) * r, cy + 1 + math.sin(a) * r };
        end
        for i = 0, 9, 2 do
            dl:AddTriangleFilled(P[i], P[(i + 1) % 10], P[(i + 9) % 10], c);
        end
        dl:AddCircleFilled({ cx, cy + 1 }, 4.4, c, 12);
    elseif tab == 'best_tp' then
        -- up arrow over a base line
        dl:AddTriangleFilled({ cx, cy - 10 }, { cx - 9, cy + 0 }, { cx + 9, cy + 0 }, c);
        dl:AddRectFilled({ cx - 3.5, cy - 1 }, { cx + 3.5, cy + 7 }, c, 1);
        dl:AddRectFilled({ cx - 9, cy + 9 }, { cx + 9, cy + 11 }, c, 1);
    elseif tab == 'best_ws' then
        -- lightning bolt
        dl:AddTriangleFilled({ cx + 3, cy - 11 }, { cx - 7, cy + 2 }, { cx + 1, cy + 1 }, c);
        dl:AddTriangleFilled({ cx - 1, cy - 1 }, { cx + 7, cy - 2 }, { cx - 3, cy + 11 }, c);
    elseif tab == 'upgrades' then
        -- a list with an up arrow
        dl:AddRectFilled({ cx - 9, cy - 7 }, { cx + 1, cy - 4 }, c, 1);
        dl:AddRectFilled({ cx - 9, cy - 1 }, { cx + 1, cy + 2 }, c, 1);
        dl:AddRectFilled({ cx - 9, cy + 5 }, { cx + 1, cy + 8 }, c, 1);
        dl:AddTriangleFilled({ cx + 6, cy - 9 }, { cx + 1.5, cy - 2 }, { cx + 10.5, cy - 2 }, c);
        dl:AddRectFilled({ cx + 4.5, cy - 3 }, { cx + 7.5, cy + 8 }, c, 1);
    elseif tab == 'simulate' then
        -- three race lanes of different lengths
        dl:AddRectFilled({ cx - 9, cy - 8 }, { cx + 9, cy - 4 }, c, 1);
        dl:AddRectFilled({ cx - 9, cy - 2 }, { cx + 3, cy + 2 }, c, 1);
        dl:AddRectFilled({ cx - 9, cy + 4 }, { cx + 6, cy + 8 }, c, 1);
    elseif tab == 'log' then
        dl:AddRectFilled({ cx - 9, cy + 1 }, { cx - 4, cy + 9 }, c, 1);
        dl:AddRectFilled({ cx - 2.5, cy - 4 }, { cx + 2.5, cy + 9 }, c, 1);
        dl:AddRectFilled({ cx + 4, cy - 9 }, { cx + 9, cy + 9 }, c, 1);
    end
end

local function draw_rail(x, y, w, h)
    local dl = DL();
    local HUD, VC = U.HUD, U.VC;
    dl:AddRectFilled({ x, y }, { x + w, y + h }, U.col(VC.side), 0);
    dl:AddRectFilled({ x + w - 1, y }, { x + w, y + h }, U.col(VC.line));
    local bs = w - 14;
    local by = y + 12;
    for _, r in ipairs(RAIL) do
        local bx = x + 7;
        local on = ui.tab == r.tab;
        local clicked, hov = U.hit('##dprail_' .. r.tab, bx, by, bs, bs);
        if clicked then ui.tab = r.tab; end
        if on then
            dl:AddRectFilled({ bx, by }, { bx + bs, by + bs }, U.col(VC.accent, 0.16), 7);
            dl:AddRectFilled({ x, by + 6 }, { x + 3, by + bs - 6 }, U.col(VC.accent), 1.5);
        elseif hov then
            dl:AddRectFilled({ bx, by }, { bx + bs, by + bs }, U.col({ 1, 1, 1, 0.05 }), 7);
        end
        rail_glyph(dl, r.tab, bx + bs * 0.5, by + bs * 0.5, U.col(on and VC.accent or (hov and HUD.text or HUD.muted)));
        if hov then imgui.SetTooltip(r.tip); end
        by = by + bs + 8;
    end
end

---------------------------------------------------------------------------- header
-- Window scale (75% to 150% in steps of 5%), saved in dpstp_ui.txt.
ui.scale = nil;
local function scale_file() return ((addon and addon.path) or '') .. 'dpstp_ui.txt'; end
function M.scale()
    if ui.scale == nil then
        ui.scale = 1;
        pcall(function()
            local f = io.open(scale_file(), 'r');
            if f == nil then return; end
            local v = tonumber(((f:read('*l') or '')):match('scale%s+([%d%.]+)'));
            f:close();
            if v then ui.scale = math.max(0.75, math.min(1.5, v)); end
        end);
    end
    return ui.scale;
end
local function set_scale(v)
    v = math.floor(math.max(0.75, math.min(1.5, v)) * 20 + 0.5) / 20;
    local old = M.scale();
    if math.abs(v - old) < 0.001 then return; end
    local ww, wh = imgui.GetWindowSize();
    ui.scale = v;
    if type(ww) == 'number' and type(wh) == 'number' then ui.resize_to = { ww * v / old, wh * v / old }; end
    pcall(function()
        local f = io.open(scale_file(), 'w');
        if f then f:write(('scale %.2f\n'):format(v)); f:close(); end
    end);
end
-- the window size to set after a scale change (once)
function M.take_resize() local r = ui.resize_to; ui.resize_to = nil; return r; end
function M.set_font_dynamic(v) if U then U.font_dynamic = v; end end
-- Without a resizable font, text is scaled per window (each child window too).
local function child_font()
    if S ~= 1 and not U.font_dynamic then pcall(imgui.SetWindowFontScale, S); end
end

local function draw_header(x, y, w, h)
    local dl = DL();
    local HUD, VC = U.HUD, U.VC;
    local lh = U.line_h();
    dl:AddRectFilled({ x, y }, { x + w, y + h }, U.col(VC.side), 0);
    dl:AddRectFilled({ x, y + h - 1 }, { x + w, y + h }, U.col(VC.line));
    local TS = 1.35;
    local ty = y + (h - lh * TS) * 0.5;
    U.text(x + 16, ty, HUD.text, 'DPS', TS);
    U.text(x + 16 + U.text_w('DPS') * TS, ty, HUD.accent, 'TP', TS);
    -- tabs along the top
    local tx = x + 16 + U.text_w('DPSTP') * TS + 22;
    dl:AddRectFilled({ tx - 11, y + h * 0.5 - 8 }, { tx - 10, y + h * 0.5 + 8 }, U.col(VC.line, 0.3));
    for _, r in ipairs(RAIL) do
        local lab = r.tip == 'DPS log' and 'DPS Log' or r.tip;
        local tw = U.text_w(lab) + 20;
        local on = ui.tab == r.tab;
        local clicked, hov = U.hit('##dptop_' .. r.tab, tx, y + 6, tw, h - 6);
        if clicked then ui.tab = r.tab; end
        if hov and not on then dl:AddRectFilled({ tx, y + 8 }, { tx + tw, y + h - 6 }, U.col({ 1, 1, 1, 0.04 }), 6); end
        U.text(tx + 10, y + (h - lh) * 0.5, on and HUD.text or (hov and HUD.subtext or HUD.muted), lab);
        if on then dl:AddRectFilled({ tx + 8, y + h - 3 }, { tx + tw - 8, y + h }, U.col(VC.accent), 1.5); end
        tx = tx + tw + 4;
    end

    -- who / jobs in the middle
    local who, jobs = nil, nil;
    pcall(function()
        local mm = AshitaCore:GetMemoryManager();
        who = mm:GetParty():GetMemberName(0);
        local p = mm:GetPlayer();
        local rm = AshitaCore:GetResourceManager();
        local mj, ml, sj, sl = p:GetMainJob(), p:GetMainJobLevel(), p:GetSubJob(), p:GetSubJobLevel();
        local function ab(id) local ok, n = pcall(function() return rm:GetString('jobs.names_abbr', id); end); return ok and n or '?'; end
        if (ml or 0) > 0 then
            jobs = ('%s%d'):format(ab(mj), ml);
            if (sl or 0) > 0 and (sj or 0) > 0 then jobs = jobs .. ('/%s%d'):format(ab(sj), sl); end
        end
    end);
    ui.who, ui.jobs = who, jobs;

    -- close
    local bs = lh + 6;
    local bx, by = x + w - bs - 12, y + (h - bs) * 0.5;
    local closed, chov = U.hit('##dphero_close', bx, by, bs, bs);
    if closed then U.close(); end
    if chov then dl:AddRectFilled({ bx, by }, { bx + bs, by + bs }, U.col({ 1, 1, 1, 0.06 }), 5); end
    local m, cc = bs * 0.32, chov and HUD.text or HUD.muted;
    dl:AddLine({ bx + m, by + m }, { bx + bs - m, by + bs - m }, U.col(cc), 1.4);
    dl:AddLine({ bx + bs - m, by + m }, { bx + m, by + bs - m }, U.col(cc), 1.4);

    -- log pill
    local logon = U.dps.enabled;
    local ltxt = logon and 'REC' or 'LOG OFF';
    local lw = U.pill_w(ltxt) + (logon and 12 or 0);
    local lx = bx - 12 - lw;
    local ly = y + (h - lh) * 0.5;
    local lclicked, lhov = U.hit('##dphero_log', lx - 2, ly - 3, lw + 4, lh + 6);
    if lclicked then if logon then U.log_stop(); else U.log_start(); end end
    if logon then
        U.dot(lx + 6, ly + lh * 0.5, 3.5, HUD.bad, 0.5 + U.pulse(4) * 0.5);
        U.pill(lx + 12, ly, ltxt, HUD.bad, 0.16);
    else
        U.pill(lx, ly, ltxt, lhov and HUD.subtext or HUD.faint, 0.06);
    end
    if lhov then imgui.SetTooltip(logon and 'Stop the local DPS log' or 'Start logging hits to dpslog.csv / dpslog.txt'); end

    -- window scale, as the other Vanacore windows: < 100% > in a rounded box
    local sw_, sh_ = Z(96), lh + 8;
    local sx0, sy0 = lx - 14 - sw_, y + (h - sh_) * 0.5;
    dl:AddRect({ sx0 + 0.5, sy0 + 0.5 }, { sx0 + sw_ - 0.5, sy0 + sh_ - 0.5 }, U.col(VC.line), 6, CORNERS_ALL, 1);
    local function arrow(id, ax, dir)
        local g = sh_ - 4;
        local clk, hov = U.hit(id, ax, sy0 + 2, g, g);
        if hov then dl:AddRectFilled({ ax, sy0 + 2 }, { ax + g, sy0 + 2 + g }, U.col({ 1, 1, 1, 0.07 }), 4); end
        local mx, my, e = ax + g * 0.5, sy0 + sh_ * 0.5, g * 0.22;
        local cc_ = U.col(hov and HUD.text or HUD.muted);
        dl:AddLine({ mx - dir * e * 0.5, my - e }, { mx + dir * e * 0.5, my }, cc_, 1.5);
        dl:AddLine({ mx + dir * e * 0.5, my }, { mx - dir * e * 0.5, my + e }, cc_, 1.5);
        return clk, hov;
    end
    local c1, h1 = arrow('##dpscale_dn', sx0 + 2, -1);
    if h1 then imgui.SetTooltip('Smaller'); end
    local c2, h2 = arrow('##dpscale_up', sx0 + sw_ - sh_ + 2, 1);
    if h2 then imgui.SetTooltip('Bigger'); end
    local pt = ('%d%%'):format(math.floor(S * 100 + 0.5));
    U.text(sx0 + (sw_ - U.text_w(pt)) * 0.5, y + (h - lh) * 0.5, HUD.text, pt);
    if U.mouse_over(sx0 + sh_, sy0, sw_ - sh_ * 2, sh_) then imgui.SetTooltip('Window size (75% to 150%)'); end
    if c1 then set_scale(S - 0.05); elseif c2 then set_scale(S + 0.05); end
end

---------------------------------------------------------------------------- inventory
local function input_frame(x, y, w, h, active)
    local dl = DL();
    dl:AddRectFilled({ x, y }, { x + w, y + h }, U.col(U.VC.bg), 6);
    dl:AddRect({ x + 0.5, y + 0.5 }, { x + w - 0.5, y + h - 0.5 }, U.col(U.VC.accent, active and 0.7 or 0.18), 6, CORNERS_ALL, 1);
end

local function filter_combo(x, y, w, h)
    local HUD = U.HUD;
    local cur = FILTERS[ui.filter] or FILTERS[1];
    local cx, cy = imgui.GetCursorScreenPos();
    imgui.SetCursorScreenPos({ x, y });
    imgui.PushStyleColor(ImGuiCol_FrameBg, U.VC.bg);
    imgui.PushStyleColor(ImGuiCol_FrameBgHovered, U.VC.card);
    imgui.PushStyleColor(ImGuiCol_Button, U.VC.bg);
    imgui.PushStyleColor(ImGuiCol_ButtonHovered, U.VC.card);
    imgui.PushStyleColor(ImGuiCol_Header, U.rgba(U.VC.accent, 0.25));
    imgui.PushStyleColor(ImGuiCol_HeaderHovered, U.rgba(U.VC.accent, 0.18));
    imgui.PushStyleVar(ImGuiStyleVar_FramePadding, { 10, math.floor((h - U.line_h()) * 0.5) });
    imgui.PushStyleVar(ImGuiStyleVar_FrameRounding, 6);
    imgui.PushItemWidth(w);
    if imgui.BeginCombo('##dpinv_filter', cur.label) then
        for i, f in ipairs(FILTERS) do
            if i == 5 then imgui.Separator(); end
            if imgui.Selectable(f.label, i == ui.filter) then ui.filter = i; end
        end
        imgui.Separator();
        if imgui.Selectable(ui.hide_unusable and '[x] Hide what I can\'t use' or '[ ] Hide what I can\'t use', false) then ui.hide_unusable = not ui.hide_unusable; end
        if imgui.Selectable(ui.show_storage and '[x] Search storage too (safe, locker, sack, slips...)' or '[ ] Search storage too (safe, locker, sack, slips...)', false) then
            ui.show_storage = not ui.show_storage;
            ui.store_cache = nil;
            ui.inv_time = -10;
        end
        if best ~= nil and best.excluded_count() > 0 then
            imgui.Separator();
            if imgui.Selectable(('Count all gear again (%d left out)'):format(best.excluded_count()), false) then best.clear_excluded(); end
        end
        if server ~= nil and imgui.Selectable('Refresh Mog Vault / Squire from the server', false) then
            server.refresh('all');
            ui.show_storage = true;
        end
        imgui.EndCombo();
    end
    imgui.PopItemWidth();
    imgui.PopStyleVar(2);
    imgui.PopStyleColor(6);
    imgui.SetCursorScreenPos({ cx, cy });
    -- drawn over the combo so it matches the search box
    input_frame(x, y, w, h, false);
    U.text(x + 10, y + (h - U.line_h()) * 0.5, HUD.text, cur.label);
    local ax, ay = x + w - 14, y + h * 0.5;
    DL():AddTriangleFilled({ ax - 4, ay - 2 }, { ax + 4, ay - 2 }, { ax, ay + 3 }, U.col(HUD.muted));
end

local function search_input(x, y, w, h)
    local HUD = U.HUD;
    local cx, cy = imgui.GetCursorScreenPos();
    imgui.SetCursorScreenPos({ x, y });
    imgui.PushStyleColor(ImGuiCol_FrameBg, U.VC.bg);
    imgui.PushStyleColor(ImGuiCol_FrameBgHovered, U.VC.bg);
    imgui.PushStyleColor(ImGuiCol_FrameBgActive, U.VC.bg);
    imgui.PushStyleVar(ImGuiStyleVar_FramePadding, { 28, math.floor((h - U.line_h()) * 0.5) });
    imgui.PushStyleVar(ImGuiStyleVar_FrameRounding, 6);
    imgui.PushItemWidth(w);
    imgui.InputText('##dpinv_search', ui.search, 64);
    local active = imgui.IsItemActive();
    imgui.PopItemWidth();
    imgui.PopStyleVar(2);
    imgui.PopStyleColor(3);
    imgui.SetCursorScreenPos({ cx, cy });
    local dl = DL();
    local q = ui.search[1] or '';
    dl:AddRect({ x + 0.5, y + 0.5 }, { x + w - 0.5, y + h - 0.5 }, U.col(U.VC.accent, active and 0.7 or 0.18), 6, CORNERS_ALL, 1);
    local my = y + h * 0.5;
    local mc = U.col((active or q ~= '') and U.VC.accent or HUD.muted);
    if dl.AddCircle then dl:AddCircle({ x + 13, my - 1 }, 4.5, mc, 12, 1.4); end
    dl:AddLine({ x + 16, my + 2 }, { x + 19.5, my + 5.5 }, mc, 1.6);
    if q == '' and not active then U.text(x + 28, y + (h - U.line_h()) * 0.5, HUD.faint, 'Search...'); end
    if q ~= '' then
        local bx = x + w - 22;
        local clicked, hov = U.hit('##dpinv_clear', bx, y + 2, 20, h - 4);
        if clicked then ui.search[1] = ''; end
        local c = U.col(hov and HUD.text or HUD.muted);
        dl:AddLine({ bx + 6, my - 4 }, { bx + 14, my + 4 }, c, 1.4);
        dl:AddLine({ bx + 14, my - 4 }, { bx + 6, my + 4 }, c, 1.4);
    end
end

local function visible_items()
    local f = FILTERS[ui.filter] or FILTERS[1];
    local q = (ui.search[1] or ''):lower():gsub('^%s+', ''):gsub('%s+$', '');
    local out = {};
    for _, e in ipairs(ui.inv) do
        if (e.usable or (e.stored and e.can_wear) or not ui.hide_unusable) and bit.band(e.slots, f.mask) ~= 0 then
            if q == '' or e.lname:find(q, 1, true) or e.ldesc:find(q, 1, true) then out[#out + 1] = e; end
        end
    end
    return out;
end

---------------------------------------------------------------------------- gear sets
-- Gear sets you save (as many as you like, each a TP set or a WS set), your current
-- gear, and the Best tabs' results. Saved sets are built on the Equipment tab: pick
-- one, then click items in the list on the left (nothing is ever equipped). Saved
-- per character in dpstp_gearsets_<name>.txt. Each set is scored with the Best
-- tabs' model.
local ws_type_combo, ws_combo;   -- weaponskill pickers (defined with the Best tabs)
local food_combo;                -- food picker (defined with the Best tabs)
local draw_simulate;             -- the Simulate tab (defined after the Best tabs)
local okgd, geardb = pcall(require, 'dpgeardb');
if not okgd or type(geardb) ~= 'table' then geardb = nil; end

local function trunc(str, maxw)
    str = tostring(str or '');
    if U.text_w(str) <= maxw then return str; end
    while #str > 1 and U.text_w(str .. '..') > maxw do str = str:sub(1, #str - 1); end
    return str .. '..';
end

-- A combo drawn to match the inventory one; body() fills the open list.
local NL = '\n';
local function styled_combo(id, x, y, w, h, label, body)
    local HUD = U.HUD;
    local ox, oy = imgui.GetCursorScreenPos();
    imgui.SetCursorScreenPos({ x, y });
    imgui.PushStyleColor(ImGuiCol_FrameBg, U.VC.bg);
    imgui.PushStyleColor(ImGuiCol_FrameBgHovered, U.VC.card);
    imgui.PushStyleColor(ImGuiCol_Button, U.VC.bg);
    imgui.PushStyleColor(ImGuiCol_ButtonHovered, U.VC.card);
    imgui.PushStyleColor(ImGuiCol_Header, U.rgba(U.VC.accent, 0.25));
    imgui.PushStyleColor(ImGuiCol_HeaderHovered, U.rgba(U.VC.accent, 0.18));
    imgui.PushStyleVar(ImGuiStyleVar_FramePadding, { 10, math.floor((h - U.line_h()) * 0.5) });
    imgui.PushStyleVar(ImGuiStyleVar_FrameRounding, 6);
    imgui.PushItemWidth(w);
    if imgui.BeginCombo(id, label) then
        body();
        imgui.EndCombo();
    end
    imgui.PopItemWidth();
    imgui.PopStyleVar(2);
    imgui.PopStyleColor(6);
    imgui.SetCursorScreenPos({ ox, oy });
    input_frame(x, y, w, h, false);
    U.text(x + 10, y + (h - U.line_h()) * 0.5, HUD.text, trunc(label, w - 30));
    local ax, ay = x + w - 14, y + h * 0.5;
    DL():AddTriangleFilled({ ax - 4, ay - 2 }, { ax + 4, ay - 2 }, { ax, ay + 3 }, U.col(HUD.muted));
end

ui.view = 'current';
ui.sets = {};          -- { id, name, kind = 'tp' | 'ws', items = { [slot] = { id, bag, index, name } } }
ui.sets_for = nil;
ui.next_set = 1;
ui.cmp = { tp = { a = 'current', b = 'mine_tp' }, ws = { a = 'current', b = 'mine_ws' } };

local CALC_VIEWS = { 'mine_tp', 'mine_ws', 'mine_am', 'all_tp', 'all_ws' };
local CALC_LABEL = { mine_tp = 'Best TP set (my gear)', mine_ws = 'Best WS set (my gear)',
    mine_am = 'Aftermath WS set (my gear)',
    all_tp = 'BiS TP set (all gear)', all_ws = 'BiS WS set (all gear)' };
local CALC_SHORT = { mine_tp = 'BEST', mine_ws = 'BEST', mine_am = 'AM WS', all_tp = 'BIS', all_ws = 'BIS' };
local function is_calc(key) return CALC_LABEL[key] ~= nil; end
local function user_set(key)
    local id = (type(key) == 'string') and tonumber(key:match('^u:(%d+)$')) or nil;
    if id == nil then return nil; end
    for _, st in ipairs(ui.sets) do if st.id == id then return st; end end
    return nil;
end
local function view_label(key)
    if key == 'current' then return 'Current gear'; end
    local us = user_set(key);
    if us then return us.name .. (us.kind == 'ws' and '  (WS)' or '  (TP)'); end
    return CALC_LABEL[key] or '(deleted set)';
end
local function view_short(key)
    if key == 'current' then return 'CURRENT'; end
    local us = user_set(key);
    if us then
        local n = us.name:upper();
        if #n > 12 then n = n:sub(1, 11) .. '.'; end
        return n;
    end
    return CALC_SHORT[key] or '?';
end

local function char_key()
    local n = '';
    pcall(function() n = AshitaCore:GetMemoryManager():GetParty():GetMemberName(0) or ''; end);
    return (tostring(n):gsub('[^%w]', ''));
end
local function addon_dir() return (addon and addon.path) or ''; end
local function save_sets()
    local n = ui.sets_for;
    if n == nil or n == '' then return; end
    pcall(function()
        local f = io.open(addon_dir() .. 'dpstp_gearsets_' .. n .. '.txt', 'w');
        if f == nil then return; end
        for _, st in ipairs(ui.sets) do
            f:write(('set %d %s %s\n'):format(st.id, st.kind, (st.name:gsub('[\r\n]', ' '))));
            for slot = 0, 15 do
                local e = st.items[slot];
                if e ~= nil and (e.id or 0) > 0 then f:write(('item %d %d %d %d\n'):format(slot, e.id, e.bag or -1, e.index or -1)); end
            end
        end
        f:close();
    end);
end
local function item_entry(id, bag, idx)
    local r = res_item(id);
    return { id = id, bag = bag, index = idx, name = item_name(r), desc = item_desc(r) };
end
local function copy_items(src)
    local out = {};
    for slot = 0, 15 do
        local e = src and src[slot];
        if e ~= nil and e.id ~= nil and e.id > 0 then
            out[slot] = { id = e.id, bag = e.bag, index = e.index, name = e.name, desc = e.desc };
        end
    end
    return out;
end
local function new_set(kind, name, items)
    local st = { id = ui.next_set, kind = (kind == 'ws') and 'ws' or 'tp', name = name, items = items or {} };
    ui.next_set = ui.next_set + 1;
    ui.sets[#ui.sets + 1] = st;
    save_sets();
    return st;
end
local function delete_set(id)
    for i, st in ipairs(ui.sets) do if st.id == id then table.remove(ui.sets, i); break; end end
    save_sets();
end
local function count_kind(kind)
    local n = 0;
    for _, st in ipairs(ui.sets) do if st.kind == kind then n = n + 1; end end
    return n;
end
local function load_sets()
    local n = char_key();
    if n == '' or n == ui.sets_for then return; end
    ui.sets_for, ui.sets, ui.next_set = n, {}, 1;
    local had_file = false;
    pcall(function()
        local f = io.open(addon_dir() .. 'dpstp_gearsets_' .. n .. '.txt', 'r');
        if f == nil then return; end
        had_file = true;
        local cur = nil;
        for line in f:lines() do
            local id, kind, name = line:match('^set%s+(%d+)%s+(%a+)%s+(.-)%s*$');
            if id then
                cur = { id = tonumber(id), kind = (kind == 'ws') and 'ws' or 'tp', name = name, items = {} };
                ui.sets[#ui.sets + 1] = cur;
                ui.next_set = math.max(ui.next_set, cur.id + 1);
            else
                local sl, iid, bag, idx = line:match('^item%s+(%d+)%s+(%d+)%s+(%-?%d+)%s+(%-?%d+)');
                if sl and cur then cur.items[tonumber(sl)] = item_entry(tonumber(iid), tonumber(bag), tonumber(idx)); end
            end
        end
        f:close();
    end);
    if had_file then return; end
    -- first time: bring over the old Test set 1 / 2
    local old = { test1 = {}, test2 = {} };
    pcall(function()
        local f = io.open(addon_dir() .. 'dpstp_testsets_' .. n .. '.txt', 'r');
        if f == nil then return; end
        for line in f:lines() do
            local k, sl, id, bag, idx = line:match('^(%w+)%s+(%d+)%s+(%d+)%s+(%-?%d+)%s+(%-?%d+)');
            if k and old[k] then old[k][tonumber(sl)] = item_entry(tonumber(id), tonumber(bag), tonumber(idx)); end
        end
        f:close();
    end);
    for _, k in ipairs({ 'test1', 'test2' }) do
        if next(old[k]) ~= nil then new_set('tp', k == 'test1' and 'Test set 1' or 'Test set 2', old[k]); end
    end
end

-- stats of one shown item (augments read from the real item when it is where we saw it)
local stat_cache = {};
local function entry_stats(e)
    if e.st ~= nil then return e.st; end
    if best == nil or e.id == nil or e.id <= 0 then return nil; end
    local key = ('%d:%d:%d'):format(e.id or 0, e.bag or -1, e.index or -1);
    local c = stat_cache[key];
    if c ~= nil then return c; end
    local st = nil;
    pcall(function()
        local r = res_item(e.id);
        local item = nil;
        if (e.bag or -1) >= 0 and (e.index or -1) >= 0 then
            local it = AshitaCore:GetMemoryManager():GetInventory():GetContainerItem(e.bag, e.index);
            if it ~= nil and it.Id == e.id then item = it; end
        end
        st = best.item_stats(item, r, e.id);
    end);
    stat_cache[key] = st;
    return st;
end
local function entry_weapon(e)
    if e.w ~= nil then return e.w; end
    if geardb == nil or e.id == nil or e.id <= 0 then return nil; end
    local r = res_item(e.id);
    if r == nil then return nil; end
    local sv = best and best.server_stats and best.server_stats[e.id] or nil;
    local w = geardb.weapon(tonumber(r.Skill) or 0, (sv and sv.d) or tonumber(r.Damage) or 0, (sv and sv.y) or tonumber(r.Delay) or 0, e.id, e.name, item_desc(r));
    if w ~= nil then w.id, w.name = e.id, e.name; end
    return w;
end

-- the slots of a view (nil = not available, e.g. not calculated yet)
local function view_set(key)
    if key == 'current' then refresh_equipped(); return ui.equipped; end
    local us = user_set(key);
    if us then return us.items; end
    if is_calc(key) and best ~= nil then
        local which, mode = key:match('^(%a+)_(%a+)$');
        return best.result_set(mode, which);
    end
    return nil;
end

-- dropdown body: current gear, your TP sets, your WS sets, the calculated sets
local function set_menu(cur, pick)
    if imgui.Selectable('Current gear##sm_cur', cur == 'current') then pick('current'); end
    for _, kind in ipairs({ 'tp', 'ws' }) do
        imgui.Separator();
        imgui.TextDisabled(kind == 'tp' and 'Your TP sets' or 'Your WS sets');
        local any = false;
        for _, st in ipairs(ui.sets) do
            if st.kind == kind then
                any = true;
                if imgui.Selectable('  ' .. st.name .. '##sm' .. st.id, cur == ('u:' .. st.id)) then pick('u:' .. st.id); end
            end
        end
        if not any then imgui.TextDisabled('  (none yet - New ' .. kind:upper() .. ' set on the Equipment tab)'); end
    end
    imgui.Separator();
    imgui.TextDisabled('Calculated (press Calculate)');
    for _, k in ipairs(CALC_VIEWS) do
        if imgui.Selectable('  ' .. CALC_LABEL[k] .. '##sm' .. k, cur == k) then pick(k); end
    end
end

-- put an item from the list into the saved set shown (the slot picked in the filter
-- if it fits, else the first free slot it fits, else its first slot)
local function set_put(e)
    local us = user_set(ui.view);
    if us == nil or e == nil then return; end
    local set = us.items;
    local fits = {};
    for sl = 0, 15 do if bit.band(e.slots or 0, bit_of(sl)) ~= 0 then fits[#fits + 1] = sl; end end
    if #fits == 0 then return; end
    local target = nil;
    local filt = FILTERS[ui.filter];
    if filt and filt.slot ~= nil then
        for _, sl in ipairs(fits) do if bit.band(filt.mask, bit_of(sl)) ~= 0 and set[sl] == nil then target = sl; break; end end
        if target == nil then for _, sl in ipairs(fits) do if bit.band(filt.mask, bit_of(sl)) ~= 0 then target = sl; break; end end end
    end
    if target == nil then for _, sl in ipairs(fits) do if set[sl] == nil then target = sl; break; end end end
    target = target or fits[1];
    set[target] = { id = e.id, bag = e.bag, index = e.index, name = e.name, desc = e.desc, loc = e.loc,
        st = e.cat and e.st or nil, w = e.cat and e.w or nil, db = e.cat and e.db or nil };
    -- a two-handed weapon empties the off hand
    if target == 0 then
        local w = entry_weapon(set[0]);
        if w ~= nil and (w.two_handed or w.h2h) and set[1] ~= nil and entry_weapon(set[1]) ~= nil then set[1] = nil; end
    end
    ui.flash = { slot = target, t = os.clock() };
    save_sets();
end

-- Scores of the shown set and of your current gear, for both Best tabs' results.
local score_cache = { key = nil, v = nil };
local function full_set(set)
    local out = {};
    for sl = 0, 15 do
        local e = set[sl];
        if e ~= nil then
            out[sl] = { id = e.id, name = e.name, st = entry_stats(e), w = (sl <= 1) and entry_weapon(e) or nil };
        end
    end
    return out;
end
local function set_sig(set)
    local p = {};
    for sl = 0, 15 do local e = set[sl]; p[#p + 1] = e and ((e.id or 0) .. '.' .. (e.bag or '') .. '.' .. (e.index or '')) or '-'; end
    return table.concat(p, ',');
end
local function score_view(set)
    if best == nil then return nil; end
    local rt = function(m) local r = best.states[m].result; return r and tostring(r.time) or '-'; end
    local key = tostring(ui.view) .. '|' .. set_sig(set) .. '|' .. set_sig(ui.equipped) .. '|' .. rt('tp') .. rt('ws');
    if score_cache.key == key then return score_cache.v; end
    local fs, fc = full_set(set), full_set(ui.equipped);
    local v = {};
    for _, mode in ipairs({ 'tp', 'ws' }) do
        if best.states[mode].result ~= nil then
            local ok, e, wsn = pcall(best.score_set, mode, fs);
            local okc, ec = pcall(best.score_set, mode, fc);
            if ok and e ~= nil then
                v[mode] = { e = e, ws = wsn, cur = (okc and ec) or nil };
            else
                v[mode] = { err = ok and wsn or tostring(e) };
            end
        end
    end
    score_cache.key, score_cache.v = key, v;
    return v;
end

local function draw_inventory(x, y, w, h)
    local dl = DL();
    local HUD, VC = U.HUD, U.VC;
    local lh = U.line_h();
    ui.inv_rect = { x, y, w, h };
    dl:AddRectFilled({ x, y }, { x + w, y + h }, U.col(VC.bg, 1), 0);
    dl:AddRectFilled({ x + w - 1, y }, { x + w, y + h }, U.col(VC.line));
    local pad = 14;
    do
        local px_ = x + pad;
        for _, sgm in ipairs({ { 'mine', 'My gear' }, { 'cat', 'CatsEyeXI' } }) do
            local on = ui.source == sgm[1];
            local pw_ = U.text_w(sgm[2]) + 18;
            local clk, hov = U.hit('##dpinv_src_' .. sgm[1], px_, y + 6, pw_, lh + 8);
            dl:AddRectFilled({ px_, y + 6 }, { px_ + pw_, y + 14 + lh }, U.col(VC.accent, on and 0.34 or (hov and 0.16 or 0.06)), 6);
            U.text(px_ + 9, y + 10, (on or hov) and HUD.text or HUD.muted, sgm[2]);
            if hov then
                imgui.SetTooltip(sgm[1] == 'mine' and ('Your gear: carried, wardrobes' .. (ui.show_storage and ' and storage' or '') .. '.')
                    or ('Every item on the gear list your job and level can wear: CatsEyeXI gear (fully augmented)' .. NL
                        .. 'and the game\'s own items that exist on CatsEyeXI, for game mode ' .. tostring(best and best.params.gear_mode or '?') .. '.' .. NL
                        .. 'Green dot = you have it. Click items into one of your sets to try them.'));
            end
            if clk and not on then ui.source = sgm[1]; ui.inv_time = -10; refresh_inventory(true); end
            px_ = px_ + pw_ + 4;
        end
    end
    local items = visible_items();
    local cnt = tostring(#items);
    U.text(x + w - pad - U.text_w(cnt), y + 10, HUD.faint, cnt);

    local fy, fh = y + 20 + lh, lh + 12;
    local fw = math.floor((w - pad * 2) * 0.42);
    filter_combo(x + pad, fy, fw, fh);
    search_input(x + pad + fw + 8, fy, w - pad * 2 - fw - 8, fh);

    -- dropping an equipped slot back here takes it off
    local over = ui.drag and ui.drag.kind == 'slot' and U.mouse_over(x, y, w, h);

    local gy = fy + fh + 12;
    local gh = y + h - gy - lh - 18;
    local tile, gap = Z(46), Z(6);
    local cols = math.max(1, math.floor((w - pad * 2 + gap) / (tile + gap)));
    local gx = x + pad + math.floor((w - pad * 2 - (cols * (tile + gap) - gap)) * 0.5);

    imgui.SetCursorScreenPos({ x + 1, gy });
    imgui.PushStyleColor(ImGuiCol_ChildBg, { 0, 0, 0, 0 });
    imgui.PushStyleColor(ImGuiCol_ScrollbarBg, { 0, 0, 0, 0 });
    imgui.PushStyleColor(ImGuiCol_ScrollbarGrab, U.rgba(VC.accent, 0.25));
    imgui.PushStyleVar(ImGuiStyleVar_ScrollbarSize, 8);
    imgui.BeginChild('##dpinv_grid', { w - 2, gh }, false);
    child_font();
    local ox, oy = imgui.GetCursorScreenPos();   -- moves with the scroll
    local cdl = DL();
    gx = gx - (x + 1) + ox;
    if #items == 0 then
        local msg = (#ui.inv == 0) and 'You have no items to equip.' or 'No items match.';
        if ui.source == 'cat' and #ui.inv == 0 then msg = ui.cat_err or 'Nothing on the gear list for this job.'; end
        if not ui.show_storage and (ui.search[1] or '') ~= '' then msg = msg .. ' (storage is off)'; end
        U.text(ox + (w - 2) * 0.5 - U.text_w(msg) * 0.5, oy + gh * 0.35, HUD.faint, msg);
        imgui.Dummy({ 1, 1 });
    else
        local rows = math.ceil(#items / cols);
        for i, e in ipairs(items) do
            local col_i, row_i = (i - 1) % cols, math.floor((i - 1) / cols);
            local tx, ty = gx + col_i * (tile + gap), oy + 2 + row_i * (tile + gap);
            local dragging_me = ui.drag and ui.drag.kind == 'item' and ui.drag.e == e;
            local clicked, hov = U.hit('##dpinv_' .. e.bag .. '_' .. e.index, tx, ty, tile, tile);
            if clicked and user_set(ui.view) then set_put(e); end
            local left_out = best ~= nil and best.is_excluded(e.name);
            if hov and imgui.IsMouseClicked(1) and best ~= nil then best.set_excluded(e.name, not left_out); left_out = not left_out; end
            if e.cat then
                cdl:AddRectFilled({ tx, ty }, { tx + tile, ty + tile }, U.col(VC.card), 6);
                cdl:AddRect({ tx + 0.5, ty + 0.5 }, { tx + tile - 0.5, ty + tile - 0.5 },
                    U.col(hov and VC.accent or VC.border, hov and 0.7 or nil), 6, CORNERS_ALL, 1);
                if e.id > 0 then
                    draw_icon(e.id, tx + 7, ty + 7, 32, 1, cdl);
                else
                    cdl:AddRectFilled({ tx + 7, ty + 7 }, { tx + 39, ty + 39 }, U.col(VC.frame), 4);
                    local ini = e.name:sub(1, 2);
                    cdl:AddText({ tx + tile * 0.5 - U.text_w(ini) * 0.5, ty + tile * 0.5 - lh * 0.5 }, U.col(HUD.subtext), ini);
                end
                if e.owned then cdl:AddCircleFilled({ tx + tile - 8, ty + 8 }, 3.5, U.col(HUD.good), 10); end
                if e.db and e.db.wiki then
                    cdl:AddTriangleFilled({ tx + 3, ty + tile - 12 }, { tx + 3, ty + tile - 3 }, { tx + 12, ty + tile - 3 }, U.col(VC.accent, 0.8));
                end
            elseif e.stored then
                -- in storage: dimmed icon with a small box badge
                cdl:AddRectFilled({ tx, ty }, { tx + tile, ty + tile }, U.col(VC.side), 6);
                cdl:AddRect({ tx + 0.5, ty + 0.5 }, { tx + tile - 0.5, ty + tile - 0.5 },
                    U.col(hov and VC.accent or VC.line, hov and 0.6 or nil), 6, CORNERS_ALL, 1);
                draw_icon(e.id, tx + 7, ty + 7, 32, e.can_wear and 0.55 or 0.22, cdl);
                local bx_, by_ = tx + tile - 15, ty + tile - 13;
                cdl:AddRectFilled({ bx_, by_ }, { bx_ + 11, by_ + 9 }, U.col(HUD.warn, 0.85), 1.5);
                cdl:AddRectFilled({ bx_ - 1, by_ - 3 }, { bx_ + 12, by_ }, U.col(HUD.warn), 1);
            elseif e.usable then
                cdl:AddRectFilled({ tx, ty }, { tx + tile, ty + tile }, U.col(VC.card), 6);
                cdl:AddRect({ tx + 0.5, ty + 0.5 }, { tx + tile - 0.5, ty + tile - 0.5 },
                    U.col(hov and VC.accent or VC.border, hov and 0.7 or nil), 6, CORNERS_ALL, 1);
                draw_icon(e.id, tx + 7, ty + 7, 32, dragging_me and 0.35 or 1, cdl);
                if e.worn then
                    -- worn now: accent corner dot
                    cdl:AddCircleFilled({ tx + tile - 8, ty + 8 }, 4, U.col(VC.accent), 12);
                end
            else
                -- blanked out: faded icon under a dark veil, with a slash
                cdl:AddRectFilled({ tx, ty }, { tx + tile, ty + tile }, U.col(VC.side), 6);
                cdl:AddRect({ tx + 0.5, ty + 0.5 }, { tx + tile - 0.5, ty + tile - 0.5 }, U.col(VC.line), 6, CORNERS_ALL, 1);
                draw_icon(e.id, tx + 7, ty + 7, 32, 0.22, cdl);
                cdl:AddRectFilled({ tx + 1, ty + 1 }, { tx + tile - 1, ty + tile - 1 }, U.col(VC.side, 0.45), 6);
                cdl:AddLine({ tx + 9, ty + tile - 9 }, { tx + tile - 9, ty + 9 }, U.col(HUD.bad, 0.55), 1.5);
            end
            if left_out then
                cdl:AddRectFilled({ tx + 1, ty + 1 }, { tx + tile - 1, ty + tile - 1 }, U.col(VC.side, 0.55), 6);
                cdl:AddLine({ tx + 8, ty + 8 }, { tx + tile - 8, ty + tile - 8 }, U.col(HUD.bad, 0.85), 2);
                cdl:AddLine({ tx + tile - 8, ty + 8 }, { tx + 8, ty + tile - 8 }, U.col(HUD.bad, 0.85), 2);
            end
            if hov and not ui.drag then
                local tip;
                if e.cat then
                    tip = (e.db and best) and best.upgrade_where(e.db) or '';
                    if e.owned then tip = 'You have it' .. ((e.owned ~= 'carried') and (': ' .. tostring(e.owned)) or '') .. NL .. tip; end
                elseif e.stored then
                    tip = 'Stored in ' .. e.loc .. (e.why and ('\n' .. e.why) or '');
                else
                    tip = e.usable and 'You can wear this now' or ('Can\'t wear: ' .. e.why);
                    if e.worn then tip = 'You are wearing it now' .. NL .. tip; end
                end
                if user_set(ui.view) then tip = tip .. '\nClick: put it in ' .. user_set(ui.view).name; end
                if best ~= nil then
                    tip = tip .. NL .. (left_out and 'LEFT OUT of the calculations. Right-click: count it again.'
                        or 'Right-click: leave it out of the calculations.');
                end
                item_tooltip(e, tip);
            end
        end
        imgui.SetCursorScreenPos({ ox, oy });
        imgui.Dummy({ w - 12, rows * (tile + gap) + 4 });
    end
    imgui.EndChild();
    imgui.PopStyleVar(1);
    imgui.PopStyleColor(3);

    local hint = 'View only: dpstp never changes your gear';
    local hint_c = over and HUD.warn or HUD.faint;
    if not over and ui.show_storage and server ~= nil then
        local v, q = server.vault, server.squire;
        if v.status == 'reading' or q.status == 'reading' then
            hint, hint_c = 'Reading Mog Vault / Squire...', HUD.subtext;
        elseif v.status == 'error' or q.status == 'error' then
            hint, hint_c = 'Vault / Squire: no reply from the server', HUD.warn;
        end
    end
    -- Read Vault / Squire: the only way this window asks the server for anything
    local fy_ = y + h - lh - 10;
    if server ~= nil then
        local busy = server.busy and server.busy();
        local label = busy and 'Reading...' or 'Read Vault / Squire';
        local bw = U.text_w(label) + 20;
        local bx = x + w - pad - bw;
        local clicked, hov = U.hit('##dpinv_srv_read', bx, fy_ - 5, bw, lh + 10);
        dl:AddRectFilled({ bx, fy_ - 5 }, { bx + bw, fy_ + lh + 5 }, U.col(VC.accent, busy and 0.08 or (hov and 0.38 or 0.24)), 6);
        U.text(bx + 10, fy_, busy and HUD.faint or HUD.text, label);
        if hov then
            local function when(s) return s.at and os.date('%b %d %H:%M', s.at) or 'never'; end
            imgui.SetTooltip(('Asks the server for your Mog Vault and Squire lists, so the\n'
                .. 'storage search and the Best tabs know what is in them.\n'
                .. 'Saved per character: you only need it when those change.\n\n'
                .. 'Last read - Mog Vault: %s   Squire: %s'):format(when(server.vault), when(server.squire)));
        end
        if clicked and not busy then
            server.refresh('all');
            ui.show_storage = true;
            ui.inv_time = -10;
        end
        if hint == 'View only: dpstp never changes your gear' then hint = 'View only'; end
    end
    U.text(x + pad, fy_, hint_c, hint);
    if over then
        dl:AddRect({ x + 4.5, y + 4.5 }, { x + w - 5, y + h - 5 }, U.col(HUD.warn, 0.6), 8, CORNERS_ALL, 2);
    end
end

---------------------------------------------------------------------------- equipment
local function accepts(slot)
    local d = ui.drag;
    if d == nil then return nil; end
    if d.kind == 'item' then return bit.band(d.e.slots, bit_of(slot)) ~= 0; end
    return false;
end

local function slot_tile(s, x, y, sz)
    local dl = DL();
    local HUD, VC = U.HUD, U.VC;
    ui.slot_rects[s] = { x, y, sz };
    local e = (ui.shown or ui.equipped)[s];
    local clicked, hov = U.hit('##dpslot_' .. s, x, y, sz, sz);
    local ok = accepts(s);
    local filt = FILTERS[ui.filter];
    local picked = filt and filt.slot ~= nil and bit.band(filt.mask, bit_of(s)) ~= 0;

    if clicked then
        -- click a slot: show what fits it (click again for everything)
        local want = nil;
        for i, f in ipairs(FILTERS) do if f.slot ~= nil and bit.band(f.mask, bit_of(s)) ~= 0 then want = i; break; end end
        ui.filter = (ui.filter == want) and 1 or (want or 1);
    end

    local edge, ea, ew = VC.border, nil, 1;
    if ok == true then
        edge, ea, ew = VC.accent, 0.55 + U.pulse(5) * 0.45, 2;
        if U.mouse_over(x, y, sz, sz) then
            dl:AddRectFilled({ x - 4, y - 4 }, { x + sz + 4, y + sz + 4 }, U.col(VC.accent, 0.18), 10);
        end
    elseif picked or hov then
        edge, ea = VC.accent, 0.6;
    end
    dl:AddRectFilled({ x, y }, { x + sz, y + sz }, U.col(VC.card), 7);
    dl:AddRectFilled({ x + 3, y + 3 }, { x + sz - 3, y + sz - 3 }, U.col(VC.bg, 0.65), 5);
    local dim = (ok == false) and 0.35 or 1;
    if e then
        local isz = sz - 12;
        if e.id ~= nil and e.id > 0 then
            draw_icon(e.id, x + 6, y + 6, isz, dim, dl);
        else
            dl:AddRectFilled({ x + 6, y + 6 }, { x + 6 + isz, y + 6 + isz }, U.col(U.VC.frame, dim), 4);
            local ini = (e.name or '?'):sub(1, 2);
            dl:AddText({ x + sz * 0.5 - U.text_w(ini) * 0.5, y + sz * 0.5 - U.line_h() * 0.5 }, U.col(HUD.subtext, dim), ini);
        end
        -- gear you don't have: a small corner mark
        if e.db ~= nil and not (e.db.owned ~= nil) then
            dl:AddTriangleFilled({ x + sz - 14, y + 3 }, { x + sz - 3, y + 3 }, { x + sz - 3, y + 14 }, U.col(HUD.warn, 0.9));
        end
    else
        -- empty: a faint plus (the slot name is underneath)
        local m, cx, cy = sz * 0.14, x + sz * 0.5, y + sz * 0.5;
        dl:AddLine({ cx - m, cy }, { cx + m, cy }, U.col(HUD.faint, 0.6), 1.5);
        dl:AddLine({ cx, cy - m }, { cx, cy + m }, U.col(HUD.faint, 0.6), 1.5);
    end
    dl:AddRect({ x + 0.5, y + 0.5 }, { x + sz - 0.5, y + sz - 0.5 }, U.col(edge, ea), 7, CORNERS_ALL, ew);
    if ui.flash and ui.flash.slot == s then
        local a = 1 - (os.clock() - ui.flash.t) / 0.8;
        if a > 0 then dl:AddRect({ x - 2, y - 2 }, { x + sz + 2, y + sz + 2 }, U.col(HUD.good, a), 9, CORNERS_ALL, 2); end
    end
    local us_ = user_set(ui.view);
    if us_ and hov and imgui.IsMouseClicked(1) and us_.items[s] ~= nil then
        us_.items[s] = nil;
        save_sets();
    end
    if hov and not ui.drag then
        if e then
            if e.desc == nil and e.id ~= nil and e.id > 0 then e.desc = item_desc(res_item(e.id)); end
            local extra = SLOT[s].label;
            if e.db ~= nil and best ~= nil then extra = extra .. '\n' .. best.upgrade_where(e.db); end
            if us_ then extra = extra .. '\nRight-click: take it out of ' .. us_.name; end
            item_tooltip(e, extra);
        else
            imgui.SetTooltip(SLOT[s].label .. ' (empty)\nClick to list what fits'
                .. (us_ and '\nThen click an item on the left to put it here' or ''));
        end
    end
end

-- The game's own equipment menu order, four by four.
local GRID = {
    { 0, 1, 2, 3 },        -- Main  Sub    Range  Ammo
    { 4, 9, 11, 12 },      -- Head  Neck   Ear    Ear
    { 5, 6, 13, 14 },      -- Body  Hands  Ring   Ring
    { 15, 10, 7, 8 },      -- Back  Waist  Legs   Feet
};

-- Six small set boxes beside the big grid: TP sets on the left, WS sets on the right.
-- Top: best set of your gear. Middle: one of your saved sets (pick it in its header).
-- Bottom: best in slot. Click a box to show that set in the big grid.
ui.side = ui.side or {};
local side_cache, side_n = {}, 0;
local function side_score(mode, set)
    if best == nil or set == nil or next(set) == nil then return nil; end
    local r = best.states[mode].result;
    if r == nil then return nil; end
    local key = mode .. '|' .. set_sig(set) .. '|' .. tostring(r.time);
    local c_ = side_cache[key];
    if c_ ~= nil then return c_.v, c_.ws, c_.e; end
    local ok, e, wsn = pcall(best.score_set, mode, full_set(set));
    local v = nil;
    if ok and type(e) == 'table' then v = (mode == 'ws') and (e.ws_dmg or e.dps) or e.dps; end
    side_n = side_n + 1;
    if side_n > 200 then side_cache, side_n = {}, 0; end
    side_cache[key] = { v = v, ws = (ok and type(e) == 'table') and wsn or nil, e = (ok and type(e) == 'table') and e or nil };
    return v, side_cache[key].ws, side_cache[key].e;
end

-- The numbers beside a set box: TP sets - haste, accuracy, Store TP, Dual Wield and the
-- way to 1000 TP; WS sets - the weaponskill, its stat modifiers, fTP and hits.
local WS_STAT_ORDER = { 'str', 'dex', 'vit', 'agi', 'int', 'mnd', 'chr' };
local function ws_mods_text(ws)
    if ws == nil or ws.s == nil then return nil; end
    local parts = {};
    for _, k in ipairs(WS_STAT_ORDER) do
        local v = ws.s[k];
        if v and v > 0 then parts[#parts + 1] = ('%s %d%%'):format(k:upper(), math.floor(v * 100 + 0.5)); end
    end
    return #parts > 0 and table.concat(parts, '  ') or 'no stat modifier';
end
local function side_info(mode, set, x, y, w, h)
    local HUD = U.HUD;
    local lh = U.line_h();
    local _, wsn, e = side_score(mode, set);
    local lines = {};
    local function add(col, t, tip) lines[#lines + 1] = { col, t, tip }; end
    if e == nil then
        add(HUD.faint, (best and best.states[mode].result == nil) and 'Press Calculate' or '--');
    elseif mode == 'tp' then
        local hc = (e.total_haste or 0) >= 79.9 and HUD.good or HUD.text;
        local gh = math.floor((e.gear_haste or 0) + 0.5);
        add(hc, ('Haste %.1f%%  (gear %d%s)'):format(e.total_haste or 0, gh, gh > 25 and ' / 25%' or '%'),
            'Total haste (gear + magic + job abilities), cap 80%. Gear haste counts up to 25%;\n"gear 31 / 25%" = 31% worn, 6% of it wasted.');
        add(HUD.text, ('Acc %d  hit %d%%%s'):format(math.floor(e.acc or 0), math.floor((e.hit or 0) * 100 + 0.5),
            e.hit_sub and (' / %d%%'):format(math.floor(e.hit_sub * 100 + 0.5)) or ''), 'Accuracy, and the hit rate on the enemy you set (main / off hand).');
        local dwt = '';
        if (e.dw or 0) > 0 or (e.required_dw or 0) > 0 then
            dwt = ('  DW %d/%d'):format(math.floor(e.dw or 0), math.floor(e.required_dw or 0));
        end
        add(HUD.text, ('STP %d  %d TP/swing%s'):format(math.floor(e.stp or 0), math.floor(e.tp_hit or 0), dwt),
            'Store TP, TP per landed swing, and Dual Wield you have / need for the delay cap.');
        add(HUD.tp or HUD.text, ('1000 TP: %.1f rounds  %.1fs'):format(e.rounds_1k or 0, e.time_1k or 0),
            'Average rounds and time from 0 to 1000 TP (misses and Double / Triple / Quad Attack included).');
        add(HUD.tp or HUD.text, ('After WS: %.1f rounds  %.1fs'):format(e.rounds_1k_ws or 0, e.time_1k_ws or 0),
            ('From the TP the weaponskill gives back (%d) to 1000.'):format(math.floor(e.ws_return or 0)));
        add(HUD.muted, ('Swings %d (%d after WS)'):format(e.swings_1k or 0, e.swings_1k_ws or 0), 'Landed swings needed to 1000 TP (a miss gives no TP).');
    else
        local W = best and best.dpws or nil;
        local ws = (W and wsn) and W.LIST[wsn] or nil;
        add(HUD.text, tostring(wsn or '?'), 'The weaponskill this set is scored with (the WS row at the top).');
        local mods = ws_mods_text(ws);
        if mods then add(HUD.accent2 or HUD.text, mods, 'Its stat modifiers: this much of each stat is added to the base damage.'); end
        if ws then
            local cls = ({ P = 'physical', M = 'magical', H = 'hybrid', B = 'breath', N = 'other' })[ws.c or 'P'] or '';
            add(HUD.muted, ('%s  %d hit%s  fTP %.2f%s'):format(cls, e.hits or ws.h or 1, ((e.hits or ws.h or 1) == 1) and '' or 's',
                e.ftp or 0, ws.r and ' (all hits)' or ''), 'Kind of weaponskill, hits, and fTP at the TP you use it at.');
        end
        add(HUD.text, ('Acc %d  hit %d%%  WSD %d%%'):format(math.floor(e.acc or 0), math.floor((e.hit or 0) * 100 + 0.5), math.floor(e.wsd or 0)),
            'Accuracy and hit rate during the weaponskill, and Weapon Skill Damage from gear.');
        add(HUD.muted, ('Att %d  crit %d%%'):format(math.floor(e.atk or 0), math.floor((e.crit or 0) * 100 + 0.5)), 'Attack and critical hit chance during the weaponskill.');
    end
    local yy = y + 2;
    for _, l in ipairs(lines) do
        if yy + lh > y + h then break; end
        U.text(x, yy, l[1], trunc(l[2], w), 0.85);
        if l[3] and not ui.drag and U.mouse_over(x, yy, w, lh) then imgui.SetTooltip(l[3]); end
        yy = yy + lh * 0.95 + 2;
    end
end

local function side_test_key(mode)
    local us = user_set(ui.side[mode]);
    if us and us.kind == mode then return ui.side[mode]; end
    for _, st in ipairs(ui.sets) do
        if st.kind == mode then ui.side[mode] = 'u:' .. st.id; return ui.side[mode]; end
    end
    return nil;
end

local function mini_tile(e, s, x, y, sz, dl)
    local HUD, VC = U.HUD, U.VC;
    dl:AddRectFilled({ x, y }, { x + sz, y + sz }, U.col(VC.card), 5);
    dl:AddRectFilled({ x + 2, y + 2 }, { x + sz - 2, y + sz - 2 }, U.col(VC.bg, 0.65), 4);
    if e ~= nil then
        if e.id ~= nil and e.id > 0 then
            draw_icon(e.id, x + 3, y + 3, sz - 6, 1, dl);
        else
            local ini = (e.name or '?'):sub(1, 2);
            dl:AddText({ x + sz * 0.5 - U.text_w(ini) * 0.5, y + sz * 0.5 - U.line_h() * 0.5 }, U.col(HUD.subtext), ini);
        end
        if e.db ~= nil and e.db.owned == nil then
            dl:AddTriangleFilled({ x + sz - 10, y + 2 }, { x + sz - 2, y + 2 }, { x + sz - 2, y + 10 }, U.col(HUD.warn, 0.9));
        end
    end
    dl:AddRect({ x + 0.5, y + 0.5 }, { x + sz - 0.5, y + sz - 0.5 }, U.col(VC.border), 5, CORNERS_ALL, 1);
    if not ui.drag and U.mouse_over(x, y, sz, sz) then
        if e ~= nil then
            if e.desc == nil and e.id ~= nil and e.id > 0 then e.desc = item_desc(res_item(e.id)); end
            local extra = SLOT[s].label;
            if e.db ~= nil and best ~= nil then extra = extra .. '\n' .. best.upgrade_where(e.db); end
            item_tooltip(e, extra .. '\nClick: show this set in the middle');
        else
            imgui.SetTooltip(SLOT[s].label .. ' (empty)');
        end
    end
end

-- height of one box for tile size t, gap g
local function side_box_h(t, g) return U.line_h() + 8 + 4 + 4 * t + 3 * g + 6; end

local function side_box(mode, which, x, y, bw, t, g)
    local dl = DL();
    local HUD, VC = U.HUD, U.VC;
    local lh = U.line_h();
    local key = (which == 'test') and side_test_key(mode) or (which .. '_' .. mode);
    local set = key and view_set(key) or nil;
    local hh = lh + 8;
    local bh = side_box_h(t, g);
    local on = key ~= nil and ui.view == key;
    dl:AddRectFilled({ x, y }, { x + bw, y + bh }, U.col(VC.card, 0.55), 8);
    dl:AddRect({ x + 0.5, y + 0.5 }, { x + bw - 0.5, y + bh - 0.5 }, U.col(on and VC.accent or VC.border, on and 0.9 or 0.7), 8, CORNERS_ALL, on and 2 or 1);

    -- score (right of the header), coloured against your current gear
    local v, wsn = side_score(mode, set);
    local cur = side_score(mode, ui.equipped);
    local vt = v and ((mode == 'ws') and ('%.0f dmg'):format(v) or ('%.0f DPS'):format(v)) or '--';
    local vc = HUD.faint;
    if v and cur and cur > 0 then
        local d = v / cur - 1;
        vc = (d > 0.0005) and HUD.good or ((d < -0.0005) and HUD.bad or HUD.text);
    elseif v then
        vc = HUD.text;
    end
    local vw = U.text_w(vt) * 0.85;
    local vx = x + bw - 8 - vw;
    U.text(vx, y + 6, vc, vt, 0.85);
    if not ui.drag and U.mouse_over(vx - 4, y, vw + 12, hh) then
        if v == nil then
            imgui.SetTooltip((best and best.states[mode].result == nil) and 'Press Calculate to score it.' or 'Nothing to score yet.');
        else
            local unit = (mode == 'ws') and 'damage' or 'DPS';
            local t_ = ('%.1f %s'):format(v, unit);
            if mode == 'ws' and wsn then t_ = t_ .. ' (' .. wsn .. ')'; end
            if cur and cur > 0 then t_ = t_ .. ('\n%+.1f%% vs your current gear (%.1f)'):format((v / cur - 1) * 100, cur); end
            imgui.SetTooltip(t_);
        end
    end

    -- header: name of the set (your saved sets: a dropdown)
    if which == 'test' then
        local us = key and user_set(key) or nil;
        styled_combo('##dpside_pick_' .. mode, x + 4, y + 3, math.max(40, vx - x - 12), hh - 4,
            us and us.name or ('No ' .. mode:upper() .. ' set yet'), function()
            local any = false;
            for _, st in ipairs(ui.sets) do
                if st.kind == mode then
                    any = true;
                    if imgui.Selectable(st.name .. '##dpside_' .. mode .. st.id, key == ('u:' .. st.id)) then ui.side[mode] = 'u:' .. st.id; end
                end
            end
            if not any then imgui.TextDisabled('(none saved yet)'); end
            imgui.Separator();
            if imgui.Selectable('New ' .. mode:upper() .. ' set from current gear##dpside_new_' .. mode, false) then
                local st = new_set(mode, ('%s set %d'):format(mode:upper(), count_kind(mode) + 1), copy_items(ui.equipped));
                ui.side[mode] = 'u:' .. st.id;
            end
        end);
    else
        local title = ((which == 'mine') and 'BEST ' or 'BIS ') .. mode:upper();
        local clk, hov = U.hit('##dpside_h_' .. mode .. which, x + 4, y + 2, math.max(10, vx - x - 10), hh - 2);
        U.text(x + 10, y + 6, (on or hov) and HUD.text or HUD.muted, title, 0.85);
        if hov and not ui.drag then imgui.SetTooltip(CALC_LABEL[key] .. '\nClick: show it in the middle.'); end
        if clk then ui.view = key; ui.del_armed = nil; end
    end

    -- the 16 slots, in the game's order
    local tx0, ty0 = x + 6, y + hh + 4;
    local gs = 4 * t + 3 * g;
    local clk = U.hit('##dpside_t_' .. mode .. which, tx0, ty0, gs, gs);
    if clk and key then ui.view = key; ui.del_armed = nil; end
    for r, row in ipairs(GRID) do
        for k, s in ipairs(row) do
            mini_tile(set and set[s] or nil, s, tx0 + (k - 1) * (t + g), ty0 + (r - 1) * (t + g), t, dl);
        end
    end
    return bh;
end

-- Base stats and the bonus on top (gear, buffs, prestige), straight from the game.
local STAT_NAMES = { 'STR', 'DEX', 'VIT', 'AGI', 'INT', 'MND', 'CHR' };
local function read_stats()
    local out = {};
    local ok, p = pcall(function() return AshitaCore:GetMemoryManager():GetPlayer(); end);
    if not ok or p == nil then return out; end
    for i, name in ipairs(STAT_NAMES) do
        local b, m = nil, nil;
        pcall(function() b = p:GetStat(i - 1); end);
        pcall(function() m = p:GetStatModifier(i - 1); end);
        if type(b) == 'number' then
            if m ~= nil and m > 32767 then m = m - 65536; end   -- signed 16-bit
            out[#out + 1] = { name = name, base = b, mod = type(m) == 'number' and m or 0 };
        end
    end
    return out;
end

-- Buffs (dpbuffs.lua): what is on you now, and the list you plan with.
local buff_ui = { loaded_for = nil, vbuf = {} };
local function buff_counts()
    local counts, order = {}, {};
    pcall(function()
        local buffs = AshitaCore:GetMemoryManager():GetPlayer():GetBuffs();
        for _, id in pairs(buffs or {}) do
            id = tonumber(id) or -1;
            if id > 0 and id ~= 255 then
                if counts[id] == nil then order[#order + 1] = id; end
                counts[id] = (counts[id] or 0) + 1;
            end
        end
    end);
    return counts, order;
end
local function buff_name(id)
    local n = nil;
    pcall(function() n = AshitaCore:GetResourceManager():GetString('buffs.names', id); end);
    if n == nil or n == '' then n = '#' .. id; end
    return n;
end
local function buffs_file() return addon_dir() .. 'dpstp_buffs_' .. char_key() .. '.txt'; end
local function buffs_load()
    if best == nil or best.dpbuffs == nil then return; end
    local who = char_key();
    if buff_ui.loaded_for == who then return; end
    buff_ui.loaded_for = who;
    pcall(best.dpbuffs.load, buffs_file(), best.params);
end
local function buffs_changed()
    if best == nil then return; end
    pcall(best.dpbuffs.save, buffs_file(), best.params);
    for _, o in pairs(best.states) do o.result = nil; end
    score_cache.key = nil;
end

-- Enemy level box + enemy type picker (shared by the Best tabs and the Equipment tab:
-- the same setting). Returns the x after them.
local function enemy_lv_kind(ex, cy, bh, id)
    local P = best.params;
    local lh = U.line_h();
    local my_lv = 75;
    pcall(function() my_lv = AshitaCore:GetMemoryManager():GetPlayer():GetMainJobLevel() or 75; end);
    if P.plan_level then my_lv = P.plan_level; end
    local function changed()
        for _, o in pairs(best.states) do o.result = nil; end
        score_cache.key = nil;
    end
    U.text(ex, cy + 6, U.HUD.subtext, 'Lv');
    ex = ex + U.text_w('Lv') + 6;
    local lv_now = P.enemy_lv or my_lv;
    ui.enemy_lv_buf = ui.enemy_lv_buf or { tostring(lv_now) };
    if not ui.enemy_lv_edit and tonumber(ui.enemy_lv_buf[1]) ~= lv_now then ui.enemy_lv_buf[1] = tostring(lv_now); end
    local ox, oy = imgui.GetCursorScreenPos();
    imgui.SetCursorScreenPos({ ex, cy });
    imgui.PushStyleColor(ImGuiCol_FrameBg, U.VC.bg);
    imgui.PushStyleVar(ImGuiStyleVar_FramePadding, { 10, math.floor((bh - lh) * 0.5) });
    imgui.PushStyleVar(ImGuiStyleVar_FrameRounding, 6);
    imgui.PushItemWidth(Z(50));
    imgui.InputText('##dp' .. id .. '_enemy_lv', ui.enemy_lv_buf, 4);
    ui.enemy_lv_edit = imgui.IsItemActive();
    imgui.PopItemWidth();
    imgui.PopStyleVar(2);
    imgui.PopStyleColor(1);
    imgui.SetCursorScreenPos({ ox, oy });
    if U.mouse_over(ex, cy, Z(50), bh) then
        imgui.SetTooltip(('Enemy level, 1-150 (blank or your level = same as you, %d).'):format(my_lv));
    end
    if not ui.enemy_lv_edit then
        local v = tonumber(ui.enemy_lv_buf[1]);
        if v ~= nil then
            v = math.max(1, math.min(150, math.floor(v)));
            local want = (v ~= my_lv) and v or nil;
            if want ~= P.enemy_lv then P.enemy_lv = want; changed(); end
        elseif ui.enemy_lv_buf[1] == '' and P.enemy_lv ~= nil then
            P.enemy_lv = nil; changed();
        end
    end
    ex = ex + Z(50) + 8;
    local kind_name = 'Normal';
    for _, k in ipairs(best.ENEMY_KINDS or {}) do if k.k == (P.enemy_kind or 'normal') then kind_name = k.n; end end
    styled_combo('##dp' .. id .. '_enemy_kind', ex, cy, Z(210), bh, kind_name, function()
        for _, k in ipairs(best.ENEMY_KINDS or {}) do
            if imgui.Selectable(k.n .. '##ek' .. id .. k.k, (P.enemy_kind or 'normal') == k.k) then P.enemy_kind = k.k; changed(); end
        end
    end);
    return ex + Z(210) + 14;
end

-- seconds as m:ss
local function fmt_mmss(s)
    s = math.floor((s or 0) + 0.5);
    return ('%d:%02d'):format(math.floor(s / 60), s % 60);
end

-- the Buffs row: summary + a popup to plan with
local function draw_buffs_row(x, y, w, bh)
    local HUD, VC = U.HUD, U.VC;
    local B = best and best.dpbuffs or nil;
    U.text(x, y + 5, HUD.muted, 'Buffs');
    local bx = x + U.text_w('Buffs') + 8;
    local bw = w - (bx - x);
    if B == nil then
        U.text(bx, y + 5, HUD.faint, 'dpbuffs.lua is missing from the addon folder.');
        return;
    end
    buffs_load();
    local P = best.params;
    local counts, order = buff_counts();
    local active = B.active(counts);
    local shown = P.plan_buffs and (P.buffs or {}) or active;
    local names = B.names(shown);
    for _, n in ipairs(B.enemy_names(P)) do
        local dup = false;
        for _, m in ipairs(names) do if m == n then dup = true; end end
        if not dup then names[#names + 1] = n; end
    end
    local pre = P.plan_buffs and P.buff_preset and B.PRESET_BY_KEY and B.PRESET_BY_KEY[P.buff_preset] or nil;
    local label = (P.plan_buffs and (pre and ('Plan (' .. pre.n .. '): ') or 'Plan: ') or 'On you: ')
        .. (#names > 0 and table.concat(names, ', ') or 'none counted');
    local clicked, hov = U.hit('##dpbuffs_btn', bx, y, bw, bh);
    input_frame(bx, y, bw, bh, hov);
    U.text(bx + 10, y + (bh - U.line_h()) * 0.5, P.plan_buffs and HUD.warn or HUD.text, trunc(label, bw - 30));
    local ax, ay = bx + bw - 14, y + bh * 0.5;
    DL():AddTriangleFilled({ ax - 4, ay - 2 }, { ax + 4, ay - 2 }, { ax, ay + 3 }, U.col(HUD.muted));
    if hov then
        local all = {};
        for _, id in ipairs(order) do all[#all + 1] = buff_name(id) .. (counts[id] > 1 and (' x' .. counts[id]) or ''); end
        imgui.SetTooltip('On you now (every buff and job ability): ' .. (#all > 0 and table.concat(all, ', ') or 'nothing') .. '\n'
            .. (P.plan_buffs and 'Calculating with your planned list.' or 'Calculating with what is on you now.')
            .. '\nClick to plan with party buffs, songs, rolls and job abilities.');
    end
    if clicked then imgui.OpenPopup('##dpbuffpop'); end

    imgui.SetNextWindowPos({ bx, y + bh + 2 });
    imgui.SetNextWindowSize({ 640, 560 });
    imgui.PushStyleColor(ImGuiCol_PopupBg, U.rgba(VC.bg, 0.98));
    imgui.PushStyleColor(ImGuiCol_FrameBg, VC.card);
    if imgui.BeginPopup('##dpbuffpop') then
        P.buffs, P.buff_vals = P.buffs or {}, P.buff_vals or {};
        local t = { P.plan_buffs == true };
        if imgui.Checkbox('Plan with the buffs ticked below##dpbplan', t) then P.plan_buffs = t[1]; buffs_changed(); end
        if imgui.IsItemHovered() then
            imgui.SetTooltip('On: the Best calculations use the ticked buffs (what is on you now is taken out first).\n'
                .. 'Off: they use what is on you now.');
        end
        imgui.SameLine();
        if imgui.SmallButton('Tick what is on me##dpbcopy') then
            local keep = {};
            for k, on in pairs(P.buffs) do if on and B.BY_KEY[k] and B.BY_KEY[k].enemy then keep[k] = true; end end
            P.buffs = keep;
            for k in pairs(active) do P.buffs[k] = true; end
            P.buff_preset = nil;
            buffs_changed();
        end
        imgui.SameLine();
        local jt = { P.ja_timing ~= false };
        if imgui.Checkbox('Abilities on cooldown##dpbjat', jt) then P.ja_timing = jt[1]; buffs_changed(); end
        if imgui.IsItemHovered() then
            imgui.SetTooltip('On: job abilities like Berserk, Aggressor, Warcry or Focus count only for the share of the fight they are up\n'
                .. '(how long they last vs. their recast, LSB numbers). The simulation uses them on cooldown.\n'
                .. 'Off: they count as up the whole fight.');
        end
        imgui.SameLine();
        if imgui.SmallButton('Clear##dpbclear') then P.buffs = {}; P.buff_preset = nil; buffs_changed(); end
        imgui.SameLine();
        if imgui.SmallButton('Reset values##dpbreset') then P.buff_vals = {}; buff_ui.vbuf = {}; buffs_changed(); end

        -- presets: tick a typical set in one click (then edit as you like)
        if B.PRESETS then
            imgui.TextDisabled('Presets:');
            for _, pr in ipairs(B.PRESETS) do
                imgui.SameLine();
                local cur = P.plan_buffs and P.buff_preset == pr.k;
                if cur then imgui.PushStyleColor(ImGuiCol_Button, U.rgba(VC.accent, 0.45)); end
                if imgui.SmallButton(pr.n .. '##dbpre' .. pr.k) then
                    local me, pj = {}, {};
                    pcall(function()
                        local mm = AshitaCore:GetMemoryManager();
                        local pl = mm:GetPlayer();
                        me.mj, me.ml, me.sj, me.sl = pl:GetMainJob(), pl:GetMainJobLevel(), pl:GetSubJob(), pl:GetSubJobLevel();
                        if P.plan_job then me.mj = P.plan_job; end
                        if P.plan_sub then me.sj = P.plan_sub; end
                        if P.plan_level then me.ml, me.sl = P.plan_level, math.max(1, math.floor(P.plan_level / 2)); end
                        local party = mm:GetParty();
                        for i = 1, 5 do
                            if party:GetMemberIsActive(i) == 1 then
                                local j = party:GetMemberMainJob(i);
                                if j and j > 0 then pj[j] = true; end
                            end
                        end
                    end);
                    P.buffs = B.preset_buffs(pr.k, me, pj);
                    P.plan_buffs = true;
                    P.buff_preset = pr.k;
                    buffs_changed();
                end
                if cur then imgui.PopStyleColor(1); end
                if imgui.IsItemHovered() then imgui.SetTooltip(pr.d .. '\nTicks the boxes below and turns planning on; change anything after.'); end
            end
        end

        -- everything on you now
        local all = {};
        for _, id in ipairs(order) do all[#all + 1] = buff_name(id) .. (counts[id] > 1 and (' x' .. counts[id]) or ''); end
        imgui.TextWrapped('On you now: ' .. (#all > 0 and table.concat(all, ', ') or 'nothing'));
        imgui.TextDisabled('Counted by the calculator: ' .. (#B.names(active) > 0 and table.concat(B.names(active), ', ') or 'none'));
        imgui.Separator();

        imgui.BeginChild('##dpbufflist', { 0, 0 }, false);
        child_font();
        local bjob = best and best.last_job or nil;   -- support-job abilities show their sub numbers
        if buff_ui.vjob ~= bjob then buff_ui.vbuf = {}; buff_ui.vjob = bjob; end
        for _, g in ipairs(B.GROUPS) do
            imgui.TextColored(U.rgba(VC.accent, 1), g);
            for _, e in ipairs(B.LIST) do
                if e.g == g then
                    local on = { P.buffs[e.k] == true };
                    if imgui.Checkbox(e.n .. '##dpb' .. e.k, on) then
                        P.buffs[e.k] = on[1] or nil;
                        P.buff_preset = nil;   -- edited by hand
                        buffs_changed();
                    end
                    if active[e.k] then
                        imgui.SameLine();
                        imgui.TextColored(U.rgba(HUD.good, 1), '(on you)');
                    elseif e.enemy then
                        imgui.SameLine();
                        imgui.TextDisabled('(enemy)');
                    end
                    if imgui.IsItemHovered() and e.enemy then
                        imgui.SetTooltip('A debuff on the enemy: it counts whenever ticked (planning or not).');
                    end
                    imgui.SameLine(260);
                    -- its main value (edit for your bard / corsair / gear)
                    local vb = buff_ui.vbuf[e.k];
                    if vb == nil then vb = { tostring(B.value(e, P.buff_vals, bjob)) }; buff_ui.vbuf[e.k] = vb; end
                    imgui.PushItemWidth(60);
                    imgui.InputText('##dpbv' .. e.k, vb, 8);
                    imgui.PopItemWidth();
                    if not imgui.IsItemActive() then
                        local v = tonumber(vb[1]);
                        local def = B.value(e, nil, bjob);
                        local cur = P.buff_vals[e.k];
                        if v ~= nil and v ~= (cur or def) then
                            P.buff_vals[e.k] = (v ~= def) and v or nil;
                            buffs_changed();
                        elseif v == nil then
                            vb[1] = tostring(B.value(e, P.buff_vals, bjob));
                        end
                    end
                    imgui.SameLine();
                    local unit = ({ mh = '% magic haste', ja = '% JA haste', attp = '% attack', da = '% double attack',
                        crit = '% crit rate', ta = '% triple attack', addhit = ' damage per hit', addround = ' damage per round',
                        regain = ' TP per 3 s', acc = ' accuracy', atk = ' attack', str = ' STR', dex = ' DEX', store_tp = ' Store TP',
                        evadown = ' enemy evasion down', defdown = '% enemy defense down' })[e.v] or '';
                    imgui.TextDisabled(unit .. '  -  ' .. (e.note or ''));
                    -- used on cooldown: up part of the time
                    local up = B.uptime and B.uptime(e) or nil;
                    if up ~= nil then
                        imgui.SameLine();
                        local timed = P.ja_timing ~= false;
                        local txt = timed and ('(up %.0f%%)'):format(up * 100) or '(always up)';
                        if timed then imgui.TextColored(U.rgba(HUD.warn or VC.accent, 1), txt); else imgui.TextDisabled(txt); end
                        if imgui.IsItemHovered() then
                            imgui.SetTooltip(('Lasts %s, can be used again every %s (LSB): used on cooldown it is up %.0f%% of the time.\n'
                                .. (e.enemy and 'On the enemy: it counts at that share of its full effect (the simulation too).'
                                    or 'Best sets count it at that share; the simulation switches it on and off as the fight goes on.')):format(
                                fmt_mmss(e.dur), fmt_mmss(e.recast), up * 100));
                        end
                    end
                end
            end
            imgui.Spacing();
        end
        imgui.TextDisabled('Typical level-75 values; songs and rolls vary with the bard / corsair, so set your own numbers.');
        imgui.TextDisabled('Press Calculate after changing buffs.');
        imgui.EndChild();
        imgui.EndPopup();
    end
    imgui.PopStyleColor(2);
end

local function draw_equipment(c, x, y, w, h)
    local dl = DL();
    local HUD, VC = U.HUD, U.VC;
    local lh = U.line_h();

    load_sets();
    local set = view_set(ui.view);
    if set == nil then set = {}; end
    ui.shown = set;
    local us = user_set(ui.view);

    local function pill(id, label, px, py, on, enabled)
        local pw = U.text_w(label) + 20;
        local clicked, hov = U.hit(id, px, py, pw, lh + 10);
        dl:AddRectFilled({ px, py }, { px + pw, py + lh + 10 }, U.col(VC.accent, on and 0.38 or (enabled == false and 0.05 or (hov and 0.22 or 0.1))), 6);
        U.text(px + 10, py + 5, (enabled == false) and HUD.faint or (on and HUD.text or HUD.subtext), label);
        return clicked and enabled ~= false, pw, hov;
    end
    -- Layout: the choices (job, WS, buffs, enemy, food, set, buttons) in a column on the
    -- left, the big equipment grid at the top right, then the six set boxes, each with
    -- its numbers beside it (TP sets left, WS sets right).
    local fx, fw = x, w;                         -- the whole area
    local right_w = math.floor(math.max(Z(250), math.min(Z(330), fw * 0.4)));
    w = fw - right_w;                            -- the choices column (the code below centres in it)
    local bh = lh + 10;
    local cw_ = math.min(w - 24, Z(340));
    local px = x + (w - cw_) * 0.5;
    local py = y + 12;
    -- plan as: main job, sub job, main level (the gear list and the Best calculations
    -- use them; your stats still come from your character as it is now)
    do
        local P = best and best.params or {};
        local names = (best and best.dpws and best.dpws.JOB_ABBR) or {};
        local lj, ll, ls = 0, 75, 0;
        pcall(function()
            local p_ = AshitaCore:GetMemoryManager():GetPlayer();
            lj, ll, ls = p_:GetMainJob() or 0, p_:GetMainJobLevel() or 75, p_:GetSubJob() or 0;
        end);
        local function changed()
            if best then for _, o in pairs(best.states) do o.result = nil; end end
            ui.inv_time = -10;
            score_cache.key = nil;
        end
        local function jname(id) return (id and id > 0 and names[id]) or 'none'; end
        local planned = P.plan_job ~= nil or P.plan_sub ~= nil or P.plan_level ~= nil;
        local jw, lw = Z(100), Z(46);
        local total = U.text_w('Job') + 8 + jw + 6 + jw + 10 + U.text_w('Lv') + 6 + lw + 8 + U.text_w('Now') + 20;
        local jx = x + math.max(12, (w - total) * 0.5);
        U.text(jx, py + 5, planned and HUD.warn or HUD.muted, 'Job');
        if U.mouse_over(jx, py, U.text_w('Job'), bh) then
            imgui.SetTooltip('Plan for another main job, sub job or level.\n'
                .. 'The gear list (what you can wear), the Best calculations, the weaponskill lists,\n'
                .. 'and job traits (Dual Wield, Store TP, Martial Arts) use these.\n'
                .. 'Your stats (STR, ACC, ATK...) still come from your character as it is now,\n'
                .. 'so numbers for a very different job are rough. Your live HUD is not changed.');
        end
        jx = jx + U.text_w('Job') + 8;
        styled_combo('##dpplan_main', jx, py, jw, bh, P.plan_job and jname(P.plan_job) or (jname(lj) .. ' (now)'), function()
            if imgui.Selectable(jname(lj) .. ' (your job now)##pm0', P.plan_job == nil) then P.plan_job = nil; changed(); end
            imgui.Separator();
            for id, n in ipairs(names) do
                if imgui.Selectable(n .. '##pm' .. id, P.plan_job == id) then P.plan_job = id; changed(); end
            end
        end);
        jx = jx + jw + 6;
        local sub_label = (P.plan_sub == nil) and (jname(ls) .. ' (now)') or ('/' .. jname(P.plan_sub));
        styled_combo('##dpplan_sub', jx, py, jw, bh, sub_label, function()
            if imgui.Selectable(jname(ls) .. ' (sub job now)##ps0', P.plan_sub == nil) then P.plan_sub = nil; changed(); end
            if imgui.Selectable('No sub job##psx', P.plan_sub == 0) then P.plan_sub = 0; changed(); end
            imgui.Separator();
            for id, n in ipairs(names) do
                if imgui.Selectable(n .. '##ps' .. id, P.plan_sub == id) then P.plan_sub = id; changed(); end
            end
        end);
        jx = jx + jw + 10;
        U.text(jx, py + 5, HUD.muted, 'Lv');
        jx = jx + U.text_w('Lv') + 6;
        -- main level box (sub job level is half of it)
        local eff = P.plan_level or ll;
        ui.lv_buf = ui.lv_buf or { tostring(eff) };
        if not ui.lv_editing and tonumber(ui.lv_buf[1]) ~= eff then ui.lv_buf[1] = tostring(eff); end
        local ox, oy = imgui.GetCursorScreenPos();
        imgui.SetCursorScreenPos({ jx, py });
        imgui.PushStyleColor(ImGuiCol_FrameBg, U.VC.bg);
        imgui.PushStyleVar(ImGuiStyleVar_FramePadding, { 10, math.floor((bh - lh) * 0.5) });
        imgui.PushStyleVar(ImGuiStyleVar_FrameRounding, 6);
        imgui.PushItemWidth(lw);
        imgui.InputText('##dpplan_lv', ui.lv_buf, 3);
        ui.lv_editing = imgui.IsItemActive();
        imgui.PopItemWidth();
        imgui.PopStyleVar(2);
        imgui.PopStyleColor(1);
        imgui.SetCursorScreenPos({ ox, oy });
        dl:AddRect({ jx + 0.5, py + 0.5 }, { jx + lw - 0.5, py + bh - 0.5 }, U.col(P.plan_level and HUD.warn or VC.accent, 0.3), 6, CORNERS_ALL, 1);
        local v = tonumber(ui.lv_buf[1]);
        if v ~= nil then
            v = math.max(1, math.min(99, math.floor(v)));
            local want = (v ~= ll) and v or nil;
            if want ~= P.plan_level and (want ~= nil or P.plan_level ~= nil) then P.plan_level = want; changed(); end
        end
        if U.mouse_over(jx, py, lw, bh) then
            imgui.SetTooltip(('Main job level (now %d). Sub job level is half of it.'):format(ll));
        end
        jx = jx + lw + 8;
        local clk = pill('##dpplan_now', 'Now', jx, py, false, planned);
        if clk then P.plan_job, P.plan_sub, P.plan_level = nil, nil, nil; ui.lv_buf[1] = tostring(ll); changed(); end
        py = py + bh + 6;
    end

    -- the weaponskill (shared with the Best tabs)
    do
        local ctx_ = best and ((best.states.ws.result and best.states.ws.result.ctx)
            or (best.states.tp.result and best.states.tp.result.ctx)) or nil;
        local tw_, ww_ = Z(120), Z(230);
        local total = U.text_w('WS') + 8 + tw_ + 6 + ww_;
        local wx_ = x + math.max(12, (w - total) * 0.5);
        U.text(wx_, py + 5, HUD.muted, 'WS');
        if U.mouse_over(wx_, py, U.text_w('WS'), bh) then
            imgui.SetTooltip('Weaponskill the sets are scored with (the same choice as on the Best tabs).\n'
                .. 'Pick a weapon type, then a weaponskill. Auto: the last one you used, else the hardest-hitting.\n'
                .. 'Press Calculate after changing it.');
        end
        wx_ = wx_ + U.text_w('WS') + 8;
        if best ~= nil then
            ws_type_combo(wx_, py, tw_, bh, ctx_);
            ws_combo(wx_ + tw_ + 6, py, ww_, bh, ctx_);
        end
        py = py + bh + 6;
    end

    -- buffs: on you now / planned (party buffs, songs, rolls, job abilities)
    do
        local rw = math.min(w - 24, Z(560));
        draw_buffs_row(x + (w - rw) * 0.5, py, rw, bh);
        py = py + bh + 6;
    end

    -- enemy (level + type) and food: the same settings as the Best tabs
    if best ~= nil then
        local rw = math.min(w - 24, Z(560));
        local rx = x + (w - rw) * 0.5;
        local lab_w = U.text_w('Enemy') + 8;
        U.text(rx, py + 5, HUD.muted, 'Enemy');
        if U.mouse_over(rx, py, U.text_w('Enemy'), bh) then
            imgui.SetTooltip('What you fight (the same setting as on the Best tabs).\nThe Best tabs show its estimated Evasion / Defense and more options.');
        end
        local ex = enemy_lv_kind(rx + lab_w, py, bh, 'eq');
        local my_lv = best.params.plan_level or 75;
        if best.params.plan_level == nil then pcall(function() my_lv = AshitaCore:GetMemoryManager():GetPlayer():GetMainJobLevel() or 75; end); end
        local est = best.enemy_estimate and best.enemy_estimate(best.params.enemy_lv or my_lv, best.params.enemy_kind) or nil;
        if est and ex < rx + rw then
            U.text(ex, py + 5, HUD.faint, trunc(('EVA ~%d  DEF ~%d'):format(est.eva or 0, est.def or 0), rx + rw - ex));
        end
        py = py + bh + 6;
        U.text(rx, py + 5, HUD.muted, 'Food');
        food_combo(rx + lab_w, py, rw - lab_w, bh);
        py = py + bh + 6;
    end

    -- which set
    styled_combo('##dpset_pick', px, py, cw_, bh, view_label(ui.view), function()
        set_menu(ui.view, function(k) ui.view = k; ui.del_armed = nil; end);
    end);
    py = py + bh + 6;
    -- its name (your own sets)
    if us then
        if ui.name_for ~= us.id then ui.name_for = us.id; ui.name_buf = { us.name }; end
        local ox, oy = imgui.GetCursorScreenPos();
        imgui.SetCursorScreenPos({ px, py });
        imgui.PushStyleColor(ImGuiCol_FrameBg, U.VC.bg);
        imgui.PushStyleVar(ImGuiStyleVar_FramePadding, { 10, math.floor((bh - lh) * 0.5) });
        imgui.PushStyleVar(ImGuiStyleVar_FrameRounding, 6);
        imgui.PushItemWidth(cw_);
        imgui.InputText('##dpset_name', ui.name_buf, 40);
        imgui.PopItemWidth();
        imgui.PopStyleVar(2);
        imgui.PopStyleColor(1);
        imgui.SetCursorScreenPos({ ox, oy });
        dl:AddRect({ px + 0.5, py + 0.5 }, { px + cw_ - 0.5, py + bh - 0.5 }, U.col(VC.accent, 0.18), 6, CORNERS_ALL, 1);
        local nn = ui.name_buf[1] or '';
        if nn ~= '' and nn ~= us.name then us.name = nn; save_sets(); end
        if U.mouse_over(px, py, cw_, bh) then imgui.SetTooltip('Name of this set (type to rename)'); end
        py = py + bh + 6;
    end

    -- buttons, wrapped to the column
    local row = {};
    local function add(id, label, fn, opt)
        opt = opt or {};
        row[#row + 1] = { id = id, label = label, fn = fn, on = opt.on, enabled = opt.enabled, tip = opt.tip };
    end
    local function make(kind)
        local st = new_set(kind, ('%s set %d'):format(kind:upper(), count_kind(kind) + 1), copy_items(ui.equipped));
        ui.view = 'u:' .. st.id;
    end
    add('new_tp', '+ TP set', function() make('tp'); end, { tip = 'New TP set (starts as a copy of what you wear)' });
    add('new_ws', '+ WS set', function() make('ws'); end, { tip = 'New WS set (starts as a copy of what you wear)' });
    if us then
        add('kind', us.kind == 'tp' and 'Type: TP' or 'Type: WS', function() us.kind = (us.kind == 'tp') and 'ws' or 'tp'; save_sets(); end,
            { tip = 'Click to make it a ' .. (us.kind == 'tp' and 'WS' or 'TP') .. ' set' });
        add('cp_cur', 'Copy current', function() us.items = copy_items(ui.equipped); save_sets(); end,
            { tip = 'Replace this set with what you wear now' });
        local bk = 'mine_' .. us.kind;
        add('cp_best', 'Copy best', function() us.items = copy_items(view_set(bk)); save_sets(); end,
            { enabled = view_set(bk) ~= nil, tip = 'Replace this set with the ' .. CALC_LABEL[bk] .. ' (press Calculate first)' });
        add('clear', 'Clear', function() us.items = {}; save_sets(); end);
        local armed = ui.del_armed and ui.del_armed.id == us.id and os.clock() - ui.del_armed.t < 3;
        add('del', armed and 'Sure? Delete' or 'Delete', function()
            if armed then delete_set(us.id); ui.view = 'current'; ui.del_armed = nil;
            else ui.del_armed = { id = us.id, t = os.clock() }; end
        end, { on = armed, tip = 'Delete this set (click twice)' });
    else
        local kind = (is_calc(ui.view) and ui.view:match('_(%a+)$')) or 'tp';
        if kind == 'am' then kind = 'ws'; end
        add('save', 'Save as new ' .. kind:upper() .. ' set', function()
            local st = new_set(kind, (is_calc(ui.view) and CALC_LABEL[ui.view] or ('My ' .. kind:upper() .. ' set')) .. ' ' .. os.date('%m-%d'),
                copy_items(set));
            ui.view = 'u:' .. st.id;
        end, { enabled = next(set) ~= nil, tip = 'Save this gear as one of your sets' });
    end
    add('calc', 'Calculate', function()
        run_calc(c, 'tp', 'Calculating the best WS and TP sets');
    end, { tip = 'Runs the Best WS and Best TP calculations (same as their Calculate buttons),\nso every set here can be scored and the calculated sets are filled in.' });
    -- lay the buttons out in lines
    local lines_, cur_l, cur_w = {}, {}, 0;
    for _, b_ in ipairs(row) do
        local bw_ = U.text_w(b_.label) + 26;
        if #cur_l > 0 and cur_w + bw_ > w - 24 then lines_[#lines_ + 1] = { items = cur_l, w = cur_w }; cur_l, cur_w = {}, 0; end
        cur_l[#cur_l + 1] = b_;
        cur_w = cur_w + bw_;
    end
    if #cur_l > 0 then lines_[#lines_ + 1] = { items = cur_l, w = cur_w }; end
    for li, l in ipairs(lines_) do
        local bx_ = x + math.max(12, (w - l.w) * 0.5);
        for _, b_ in ipairs(l.items) do
            local clk, pw, hov = pill('##dpset_b_' .. b_.id, b_.label, bx_, py, b_.on, b_.enabled);
            if clk then b_.fn(); end
            if hov and b_.tip then imgui.SetTooltip(b_.tip); end
            bx_ = bx_ + pw + 6;
        end
        if li < #lines_ then py = py + lh + 16; end
    end
    local top = py + lh + 6;

    -- the big grid, top right
    local rx, rw = fx + w, right_w;
    local gap, lab_h = 6, lh * 0.8 + 5;
    local sz = math.floor(math.min((rw - 24 - gap * 3) / 4, Z(50)));
    local gw = sz * 4 + gap * 3;
    local gh = 4 * (sz + lab_h) + gap * 3;
    local gx = rx + (rw - gw) * 0.5;
    -- name and jobs sit just above the grid
    local name = ui.who or '';
    local ny = y + 10;
    if name ~= '' then U.text(rx + rw * 0.5 - U.text_w(name) * 0.6, ny, HUD.text, name, 1.2); end
    if ui.jobs then U.text(rx + rw * 0.5 - U.text_w(ui.jobs) * 0.5, ny + lh * 1.2 + 4, HUD.muted, ui.jobs); end
    local gy = ny + lh * 2.4 + 12;
    for r, row in ipairs(GRID) do
        for k, s in ipairs(row) do
            local tx = gx + (k - 1) * (sz + gap);
            local ty = gy + (r - 1) * (sz + lab_h + gap);
            slot_tile(s, tx, ty, sz);
            local lab = SLOT[s].label;
            U.text(tx + sz * 0.5 - U.text_w(lab) * 0.5 * 0.8, ty + sz + 5, HUD.muted, lab, 0.8);
        end
    end

    -- TP bar under the grid (your live TP)
    local current = U.current_tp or 0;
    local by = gy + gh + 8;
    local ready = current >= 1000;
    U.bar(gx, by, gw, 5, math.min(current, 1000) / 1000, ready and HUD.good or HUD.tp);
    if c.ws_return ~= nil then
        local mx = gx + gw * math.min(c.ws_return, 1000) / 1000;
        dl:AddRectFilled({ mx - 1, by - 3 }, { mx + 1, by + 8 }, U.col(HUD.warn, 0.9), 1);
    end
    local right_bottom = by + 14;

    -- (character stats are in the Attributes panel)
    -- how the shown set scores
    local sy = top + 2;
    local lines = {};
    local v = score_view(set);
    if v == nil or (v.tp == nil and v.ws == nil) then
        lines[1] = { HUD.faint, 'Press Calculate to score this set (and fill in the BiS sets).' };
    else
        local function vs(a, b)
            if b == nil or b <= 0 or ui.view == 'current' then return ''; end
            return (' (%+.1f%% vs current)'):format((a / b - 1) * 100);
        end
        if v.tp then
            if v.tp.err then lines[#lines + 1] = { HUD.warn, 'TP set: ' .. v.tp.err };
            else
                local e = v.tp.e;
                lines[#lines + 1] = { HUD.text, ('TP: %.1f DPS%s  \194\183  hit %.0f%%  \194\183  haste %.0f%%  \194\183  STP %d  \194\183  WS every %d rounds'):format(
                    e.dps, vs(e.dps, v.tp.cur and v.tp.cur.dps), (e.hit or 0) * 100, e.total_haste or 0, e.stp or 0, e.rounds or 0) };
            end
        end
        if v.ws then
            if v.ws.err then lines[#lines + 1] = { HUD.warn, 'WS: ' .. v.ws.err };
            else
                local e = v.ws.e;
                lines[#lines + 1] = { HUD.text, ('WS %s: %.0f damage%s'):format(v.ws.ws or '?', e.ws_dmg or e.dps or 0,
                    vs(e.ws_dmg or e.dps or 0, v.ws.cur and (v.ws.cur.ws_dmg or v.ws.cur.dps))) };
            end
        end
        if is_calc(ui.view) and next(set) == nil then
            lines = { { HUD.faint, 'Press Calculate to find this set.' } };
        end
    end
    local sy0 = sy;
    for _, l in ipairs(lines) do
        local t_ = trunc(l[2], w - 20);
        U.text(x + math.max(10, w * 0.5 - U.text_w(t_) * 0.5), sy, l[1], t_);
        sy = sy + lh + 4;
    end
    if U.mouse_over(x, sy0 - 4, w, sy - sy0 + 4) and v ~= nil then
        local full = {};
        for _, l in ipairs(lines) do full[#full + 1] = l[2]; end
        imgui.SetTooltip(table.concat(full, '\n') .. '\n\nScored with the Best tabs\' model, your current food, and the weaponskill chosen there.\n'
            .. 'Stats above are your live ones (what you wear now), not this set\'s.');
    end

    -- the six set boxes, each with its numbers beside it: TP sets left, WS sets right
    local band_top = math.max(sy, right_bottom) + 6;
    local band_bot = y + h - 8;
    local sg, sgap = 2, 8;
    local half = fw * 0.5;
    local per = (band_bot - band_top - sgap * 2) / 3;
    local st_ = math.floor(math.min(Z(36), (per - (lh + 18) - 3 * sg) / 4, (half * 0.5 - 12 - 3 * sg) / 4));
    if st_ >= 12 then
        local sbw = 4 * st_ + 3 * sg + 12;
        local bh_ = side_box_h(st_, sg);
        dl:AddRectFilled({ fx + half - 0.5, band_top + 4 }, { fx + half + 0.5, band_top + 3 * bh_ + 2 * sgap - 4 }, U.col(VC.line, 0.5));
        for i, which in ipairs({ 'mine', 'test', 'all' }) do
            local yy = band_top + (i - 1) * (bh_ + sgap);
            for k, mode in ipairs({ 'tp', 'ws' }) do
                local bx = fx + 10 + (k - 1) * half;
                side_box(mode, which, bx, yy, sbw, st_, sg);
                local key = (which == 'test') and side_test_key(mode) or (which .. '_' .. mode);
                local sset = key and view_set(key) or nil;
                side_info(mode, sset, bx + sbw + 10, yy + 6, half - sbw - 32, bh_ - 8);
            end
        end
    else
        U.text(fx + 12, band_top + 4, HUD.faint, 'Make the window taller to see the set boxes.');
    end
end

---------------------------------------------------------------------------- damage taken
-- bg-wiki (Damage Taken / PDT / MDT):
--   physical = 100% - min(50%, PDT + DT) - PDT II        (PDT II goes past the 50% cap)
--   magic    = 100% - min(50%, MDT + DT) - MDT II
--   and never below 12.5% of the hit (overall -87.5% cap).
-- Gear is read from each item's own text; conditional lines (latent effects,
-- set bonuses, pet lines, area/Unity/Dynamis bonuses) are skipped.
local SKIP_LINE = { 'latent', 'set:', 'set bonus', 'unity', 'dynamis', 'campaign', 'assault', 'besieged',
    'salvage', 'in areas', 'pet:', 'avatar:', 'wyvern:', 'automaton:', 'luopan:', 'enchantment:', 'during',
    'when ', 'while ', 'vs. ', 'nighttime', 'daytime', 'weather', 'reives', 'ambuscade', 'odyssey' };

-- the item text up to a latent effect's header (its stats follow on the next lines)
local function before_latent(desc)
    local at = (desc or ''):lower():find('latent', 1, true);
    return at and desc:sub(1, at - 1) or (desc or '');
end

local function dt_from_text(desc, out)
    desc = before_latent(desc);
    for line in (desc .. '\n'):gmatch('([^\n]*)\n') do
        local l = line:lower():gsub('"', ''):gsub('dmg%.', 'damage'):gsub('phys%.', 'physical'):gsub('mag%.', 'magic')
            :gsub('magical', 'magic'):gsub('%s+', ' ');
        local skip = false;
        for _, k in ipairs(SKIP_LINE) do if l:find(k, 1, true) then skip = true; break; end end
        if not skip then
            -- "<kind> damage taken [II] -N%"; kind empty = all damage
            for kind, two, sign, n in l:gmatch('(%a*)%s?damage taken%s?(i*)%s?([+-])%s?(%d+)%%') do
                local v = tonumber(n) * (sign == '-' and 1 or -1);   -- reduction is positive
                local key;
                if kind == 'physical' then key = (two == 'ii') and 'pdt2' or 'pdt';
                elseif kind == 'magic' then key = (two == 'ii') and 'mdt2' or 'mdt';
                elseif kind == 'breath' then key = 'bdt';
                else key = (two == 'ii') and 'dt2' or 'dt'; end
                out[key] = (out[key] or 0) + v;
            end
        end
    end
end

-- Magic stats from item text: Magic Accuracy, Magic Atk. Bonus, Magic Damage,
-- Magic Burst Damage (I) and Magic Burst Damage II.
local function magic_from_text(desc, out)
    desc = before_latent(desc);
    for line in (desc .. '\n'):gmatch('([^\n]*)\n') do
        local l = line:lower():gsub('"', ''):gsub('dmg%.', 'damage'):gsub('mag%.', 'magic'):gsub('atk%.', 'attack')
            :gsub('acc%.', 'accuracy'):gsub('%s+', ' ');
        local skip = false;
        for _, k in ipairs(SKIP_LINE) do if l:find(k, 1, true) then skip = true; break; end end
        if not skip then
            for sign, n in l:gmatch('magic accuracy%s?([+-])%s?(%d+)') do out.macc = (out.macc or 0) + tonumber(n) * (sign == '-' and -1 or 1); end
            for sign, n in l:gmatch('magic attack bonus%s?([+-])%s?(%d+)') do out.mab = (out.mab or 0) + tonumber(n) * (sign == '-' and -1 or 1); end
            -- burst II first, so the plain burst pattern doesn't also take it
            for sign, n in l:gmatch('magic burst damage ii%s?([+-])%s?(%d+)') do out.mbd2 = (out.mbd2 or 0) + tonumber(n) * (sign == '-' and -1 or 1); end
            for sign, n in l:gmatch('magic burst damage%s?([+-])%s?(%d+)') do out.mbd = (out.mbd or 0) + tonumber(n) * (sign == '-' and -1 or 1); end
            for sign, n in l:gmatch('magic damage%s?([+-])%s?(%d+)') do out.mdmg = (out.mdmg or 0) + tonumber(n) * (sign == '-' and -1 or 1); end
        end
    end
end

local mag_cache = { t = -10 };
local function magic_stats()
    if os.clock() - mag_cache.t < 0.5 then return mag_cache; end
    local g = { macc = 0, mab = 0, mbd = 0, mbd2 = 0, mdmg = 0 };
    local pieces = {};
    for s = 0, 15 do
        local e = ui.equipped[s];
        if e and e.desc and e.desc ~= '' then
            local one = {};
            magic_from_text(e.desc, one);
            local bits = {};
            for _, k in ipairs({ 'macc', 'mab', 'mdmg', 'mbd', 'mbd2' }) do
                if one[k] then
                    g[k] = g[k] + one[k];
                    bits[#bits + 1] = ('%s %+d'):format(({ macc = 'MAcc', mab = 'MAB', mdmg = 'Magic Dmg', mbd = 'MBD', mbd2 = 'MBD II' })[k], one[k]);
                end
            end
            if #bits > 0 then pieces[#pieces + 1] = ('  %s: %s'):format(e.name, table.concat(bits, ', ')); end
        end
    end
    local pr_mab = prestige and prestige.total('mab') or 0;
    local pr_macc = prestige and prestige.total('macc') or 0;
    mag_cache = {
        t = os.clock(), g = g, pieces = pieces, pr_mab = pr_mab, pr_macc = pr_macc,
        macc = g.macc + pr_macc, mab = g.mab + pr_mab,
        mbd_capped = math.min(40, g.mbd), mbd_wasted = math.max(0, g.mbd - 40),
    };
    return mag_cache;
end

local def_cache = { t = -10 };
local function defense()
    if os.clock() - def_cache.t < 0.5 then return def_cache; end
    local g = { dt = 0, pdt = 0, mdt = 0, bdt = 0, pdt2 = 0, mdt2 = 0, dt2 = 0 };
    local pieces = {};
    for s = 0, 15 do
        local e = ui.equipped[s];
        if e and e.desc and e.desc ~= '' then
            local one = {};
            dt_from_text(e.desc, one);
            local any = false;
            for k, v in pairs(one) do g[k] = (g[k] or 0) + v; any = true; end
            if any then
                local bits = {};
                for _, k in ipairs({ 'dt', 'pdt', 'mdt', 'bdt', 'dt2', 'pdt2', 'mdt2' }) do
                    if one[k] then bits[#bits + 1] = ('%s %+d%%'):format((k:upper():gsub('2$', ' II')), -one[k]); end
                end
                pieces[#pieces + 1] = ('  %s: %s'):format(e.name, table.concat(bits, ', '));
            end
        end
    end
    local pr_pdt2 = prestige and prestige.total('pdt2') or 0;
    local pr_mdt2 = prestige and prestige.total('mdt2') or 0;

    local function final(kind_val, two)
        local capped = math.min(50, g.dt + kind_val);
        local total = math.min(87.5, capped + two + g.dt2);
        return capped, total;
    end
    local p_capped, p_total = final(g.pdt, g.pdt2 + pr_pdt2);
    local m_capped, m_total = final(g.mdt, g.mdt2 + pr_mdt2);
    def_cache = {
        t = os.clock(), g = g, pieces = pieces, pr_pdt2 = pr_pdt2, pr_mdt2 = pr_mdt2,
        p_capped = p_capped, p_total = p_total, m_capped = m_capped, m_total = m_total,
        p_over = math.max(0, g.dt + g.pdt - 50), m_over = math.max(0, g.dt + g.mdt - 50),
    };
    return def_cache;
end

local function pct(n) if n == 0 then return '0%'; end return ('-%s%%'):format((n % 1 == 0) and ('%d'):format(n) or ('%.1f'):format(n)); end

---------------------------------------------------------------------------- attributes
local function draw_attributes(c, x, y, w, h)
    local dl = DL();
    local HUD, VC = U.HUD, U.VC;
    local lh = U.line_h();
    dl:AddRectFilled({ x, y }, { x + w, y + h }, U.col(VC.bg, 1), 0);
    dl:AddRectFilled({ x, y }, { x + 1, y + h }, U.col(VC.line));
    -- scrolls if the window is too short for everything
    imgui.SetCursorScreenPos({ x + 1, y });
    imgui.PushStyleColor(ImGuiCol_ChildBg, { 0, 0, 0, 0 });
    imgui.PushStyleColor(ImGuiCol_ScrollbarBg, { 0, 0, 0, 0 });
    imgui.PushStyleColor(ImGuiCol_ScrollbarGrab, U.rgba(VC.accent, 0.25));
    imgui.PushStyleVar(ImGuiStyleVar_ScrollbarSize, 8);
    imgui.BeginChild('##dpattr', { w - 1, h }, false);
    child_font();
    local ox, oy = imgui.GetCursorScreenPos();
    dl = DL();
    y = oy;
    local pad = 16;
    local iw = w - pad * 2 - 6;
    local cy = y + 12;
    U.text(x + pad, cy, HUD.muted, 'ATTRIBUTES');
    U.text(x + pad + U.text_w('ATTRIBUTES') + 8, cy + lh * 0.1, HUD.faint, 'gear you wear now', 0.85);
    if U.mouse_over(x + pad, cy, iw, lh) and not ui.drag then
        imgui.SetTooltip('Everything here is from the gear on your character now (the doll in the middle),\nnot the TP / WS sets below. Equip a set in game to see its numbers.');
    end
    cy = cy + lh + 10;

    -- next weaponskill card
    local current = U.current_tp or 0;
    local ready = current >= 1000;
    local ch = lh * 5.4 + 30;
    U.card_bg(x + pad, cy, iw, ch, ready and HUD.good or HUD.tp, ready and (0.6 + U.pulse(3) * 0.4) or 0.6);
    U.text(x + pad + 12, cy + 8, HUD.muted, 'NEXT WS', 0.85);
    local by_ = cy + 8 + lh;
    local tpr = c.tp_per_round or 0;
    local rounds_now = (tpr > 0) and math.ceil(math.max(0, 1000 - current) / tpr) or nil;
    if c.main == nil then
        U.text(x + pad + 12, by_, HUD.faint, 'Equip a weapon', 1.15);
    elseif ready then
        U.text(x + pad + 12, by_, HUD.good, 'READY', 1.5);
    else
        local r = tostring(rounds_now or c.rounds_to_1000 or 0);
        U.text(x + pad + 12, by_, HUD.text, r, 1.5);
        local ax = x + pad + 12 + U.text_w(r) * 1.5 + 6;
        U.text(ax, by_ + lh * 0.45, HUD.subtext, (rounds_now == 1) and 'round' or 'rounds');
        if rounds_now and c.seconds_per_round then
            local tx = ax + U.text_w('rounds') + 8;
            U.text(tx, by_ + lh * 0.45, HUD.muted, ('(%s)'):format(fmt_mmss(rounds_now * c.seconds_per_round)));
        end
    end
    local tpt = tostring(current);
    U.text(x + pad + iw - 12 - U.text_w(tpt) * 1.5 - U.text_w(' TP'), by_, ready and HUD.good or HUD.tp, tpt, 1.5);
    U.text(x + pad + iw - 12 - U.text_w(' TP'), by_ + lh * 0.45, HUD.muted, ' TP');
    U.bar(x + pad + 12, by_ + lh * 1.6, iw - 24, 4, math.min(current, 1000) / 1000, ready and HUD.good or HUD.tp);
    -- to 1000 TP: from 0, and from what your last weaponskill left you
    local function tline(ly, label, rounds, secs, tip)
        U.text(x + pad + 12, ly, HUD.subtext, label, 0.9);
        local v = rounds and ('%d rounds  %s'):format(rounds, fmt_mmss(secs or 0)) or '--';
        U.text(x + pad + iw - 12 - U.text_w(v) * 0.9, ly, rounds and HUD.text or HUD.faint, v, 0.9);
        if tip and U.mouse_over(x + pad, ly - 2, iw, lh + 4) and not ui.drag then imgui.SetTooltip(tip); end
    end
    local l1 = by_ + lh * 1.6 + 12;
    tline(l1, '0 > 1000 TP', c.rounds_from_zero, c.seconds_from_zero,
        ('Rounds and time from 0 TP to 1000 TP with this gear (%s TP a round, %.2f s a round).'):format(
            tpr > 0 and ('%.0f'):format(tpr) or '--', c.seconds_per_round or 0));
    local ret = c.ws_return or c.ws_return_est;
    tline(l1 + lh + 4, ret and ('After WS (%s%d TP)'):format(c.ws_return and '' or '~', ret) or 'After WS', c.rounds_after_ws, c.seconds_after_ws,
        c.ws_return and ('Your last weaponskill left %d TP: rounds and time from there back to 1000.'):format(c.ws_return)
            or ('Estimated: %s gives back about %d TP with this gear if every hit lands (LSB: first hit and off hand /\nsecond fist a full hit\'s TP, other hits 10 x Store TP). Use a weaponskill and the real TP it leaves is used.'):format(
                c.ws_return_est_name or 'a 1-hit weaponskill', c.ws_return_est or 0));
    cy = cy + ch + 12;

    -- attack speed
    local rh0 = lh + 7;
    local function speed_cell(px, pw, label, value, tip)
        diamond(dl, px + 6, cy + lh * 0.5, 5, U.col(HUD.accent2));
        U.text(px + 20, cy, HUD.subtext, label);
        U.text(px + pw - U.text_w(value), cy, HUD.text, value);
        if tip and U.mouse_over(px - 4, cy - 3, pw + 8, rh0) and not ui.drag then imgui.SetTooltip(tip); end
    end
    local hw0 = (iw - 14) * 0.5;
    speed_cell(x + pad, hw0, 'Delay', c.attack_round_delay and ('%.0f'):format(c.attack_round_delay) or '--', 'Attack round delay (after haste, Dual Wield / Martial Arts)');
    speed_cell(x + pad + hw0 + 14, hw0, 'Round', c.seconds_per_round and ('%.2fs'):format(c.seconds_per_round) or '--', 'Seconds per attack round');
    cy = cy + rh0 + 6;

    -- rows
    local rh = lh + 7;
    local function section(title, cc)
        U.text(x + pad, cy, cc, title, 0.85);
        cy = cy + lh * 0.85 + 6;
    end
    -- one stat in a cell (px, pw): diamond, label, value on the right (sub: small, before it)
    local function cell(px, pw, label, value, ic, vcol, tip, sub, subcol)
        local hov = U.mouse_over(px - 4, cy - 3, pw + 8, rh);
        if hov then dl:AddRectFilled({ px - 6, cy - 3 }, { px + pw + 6, cy + rh - 4 }, U.col({ 1, 1, 1, 0.04 }), 4); end
        diamond(dl, px + 6, cy + lh * 0.5, 5, U.col(ic));
        local vw = U.text_w(value);
        U.text(px + pw - vw, cy, vcol or HUD.text, value);
        local lx_end = px + pw - vw - 4;
        if sub then
            local sw_ = U.text_w(sub) * 0.85;
            lx_end = lx_end - sw_ - 2;
            U.text(lx_end + 2, cy + lh * 0.1, subcol or HUD.faint, sub, 0.85);
        end
        -- a long label in a narrow cell gets smaller rather than run into the value
        local lw = U.text_w(label);
        local room = lx_end - (px + 20) - 4;
        U.text(px + 20, cy + ((lw > room) and lh * 0.1 or 0), HUD.subtext, label, (lw > room) and math.max(0.7, room / lw) or nil);
        if hov and tip and not ui.drag then imgui.SetTooltip(tip); end
    end
    local function row(label, value, ic, vcol, tip)
        cell(x + pad, iw, label, value, ic, vcol, tip);
        cy = cy + rh;
    end
    -- two stats side by side: a / b = { label, value, icon colour, value colour, tip, sub, sub colour }
    local gap = 14;
    local hw = (iw - gap) * 0.5;
    local function pair(a, b2)
        cell(x + pad, hw, a[1], a[2], a[3], a[4], a[5], a[6], a[7]);
        if b2 then cell(x + pad + hw + gap, hw, b2[1], b2[2], b2[3], b2[4], b2[5], b2[6], b2[7]); end
        cy = cy + rh;
    end
    -- a list of cells, two per row
    local function pairs_of(list)
        for i = 1, #list, 2 do pair(list[i], list[i + 1]); end
    end
    local function rule() dl:AddRectFilled({ x + pad, cy + 2 }, { x + pad + iw, cy + 3 }, U.col(VC.line)); cy = cy + 12; end

    local stp_tip = ('Store TP sources\n  Gear  +%d\n  Job trait  +%d\n  BLU spells  +%d\n  Prestige  +%d\n  Samurai Roll  +%d%s'):format(
        c.detected_gear_store_tp or 0, c.detected_job_store_tp or 0, c.detected_blu_store_tp or 0,
        c.detected_prestige_store_tp or 0, c.roll_store_tp or 0, c.auto_store_tp and '' or '\n(* manual override active)');
    section('TP', HUD.tp);
    local tier;
    if c.stp_to_next_tier and c.next_round_tier then
        tier = { ('%d-rnd WS'):format(c.next_round_tier), ('+%d'):format(c.stp_to_next_tier), HUD.tp, HUD.warn,
            ('+%d Store TP reaches the weaponskill in %d rounds (one fewer)'):format(c.stp_to_next_tier, c.next_round_tier) };
    else
        tier = { 'Next tier', '--', HUD.tp, HUD.faint };
    end
    pairs_of({
        { 'Store TP', ('+%d%s'):format(c.store_tp or 0, c.auto_store_tp and '' or '*'), HUD.tp, HUD.tp, stp_tip },
        { 'TP/hit', c.tp_per_hit and tostring(c.tp_per_hit) or '--', HUD.tp, nil, 'TP per hit' },
        { 'Hits/rnd', c.expected_hits_per_round and ('%.2f'):format(c.expected_hits_per_round):gsub('%.?0+$', '') or '--', HUD.tp, nil,
            'Swings per attack round, with Double / Triple / Quad Attack (each hand rolls its own)' },
        tier,
    });
    rule();

    local raw_gear = c.raw_gear_haste or c.gear_haste or 0;
    local over = raw_gear > 25;
    local srcs = c.magic_haste_sources or {};
    section('HASTE', HUD.haste);
    local hcells = {
        { 'Gear', ('%g/25%%%s'):format(raw_gear, c.auto_gear_haste and '' or '*'), HUD.haste, over and HUD.bad or nil,
            over and ('Gear haste %g%%: %g%% over the 25%% cap (wasted)'):format(raw_gear, raw_gear - 25) or 'Gear haste (cap 25%)' },
        { 'Magic', ('%s%.1f%%%s'):format(c.haste_estimated and '~' or '', c.magic_haste or 0, c.auto_magic_haste and '' or '*'), HUD.haste, nil,
            #srcs > 0 and table.concat(srcs, '\n') or 'No haste buffs' },
        { 'Ability', ('%.0f%%%s'):format(c.ja_haste or 0, c.auto_ja_haste and '' or '*'), HUD.haste, nil, 'Job ability haste (cap 30% on CatsEyeXI)' },
        { 'Total', ('%.1f%%'):format(c.total_haste or 0), HUD.haste, over and HUD.bad or HUD.haste },
    };
    if (c.delayp or 0) ~= 0 then
        local dp = {};
        for _, p in ipairs(c.delayp_pieces or {}) do dp[#dp + 1] = p .. '%'; end
        if (c.delayp or 0) ~= (c.gear_delayp or 0) then dp[#dp + 1] = ("Blitzer's Roll %+d%%"):format(c.delayp - (c.gear_delayp or 0)); end
        table.insert(hcells, 4, { 'Delay', ('%+d%%'):format(c.delayp), HUD.haste, (c.delayp < 0) and HUD.good or HUD.bad,
            'Multiplies attack delay AND the delay used for TP per hit\n  ' .. table.concat(dp, '\n  ') });
    end
    pairs_of(hcells);
    rule();

    section('COMBAT', HUD.accent2);
    pairs_of({
        { 'Accuracy', c.total_accuracy and tostring(c.total_accuracy) or '--', HUD.accent2, c.total_accuracy and HUD.text or HUD.faint,
            c.total_accuracy and 'From /checkparam  (/dpstp acc to refresh)' or 'Run /checkparam or /dpstp acc' },
        { 'Attack', c.total_attack and tostring(c.total_attack) or '--', HUD.accent2 },
    });
    -- Double / Triple / Quad Attack (gear + traits + merits + buffs on you)
    local function ma_cell(label, k, name)
        local v = c[k];
        local parts = c.multi_parts and c.multi_parts[k] or {};
        return { label, v and ('%g%%'):format(v) or '--', HUD.accent2, (v or 0) > 0 and HUD.text or HUD.faint,
            name .. ' rate' .. (#parts > 0 and ('\n  ' .. table.concat(parts, '\n  ')) or '\nNone') };
    end
    local mcells_ = { ma_cell('Double Atk', 'da', 'Double Attack'), ma_cell('Triple Atk', 'ta', 'Triple Attack') };
    if (c.qa or 0) > 0 then mcells_[#mcells_ + 1] = ma_cell('Quad Atk', 'qa', 'Quadruple Attack'); end
    pairs_of(mcells_);
    rule();

    -- base stats (live: what you wear now) and the bonus from gear, buffs and prestige
    local st = read_stats();
    section('STATS', HUD.accent2);
    if #st == 0 then
        row('Stats', 'unavailable', HUD.accent2, HUD.faint);
    else
        local cells = {};
        for _, e in ipairs(st) do
            local total = e.base + e.mod;
            local sub = ('%s%d'):format(e.mod < 0 and '-' or '+', math.abs(e.mod));
            cells[#cells + 1] = { e.name, tostring(total), HUD.accent2, HUD.text,
                ('%s  %d\nBase %d (job and level)\n%s %d from gear, buffs and prestige'):format(e.name, total, e.base, e.mod < 0 and '-' or '+', math.abs(e.mod)),
                sub, e.mod ~= 0 and HUD.accent2 or HUD.faint };
        end
        pairs_of(cells);
    end
    rule();

    if c.hand_to_hand then
        -- Hand-to-hand has no Dual Wield; Martial Arts takes its place.
        local mi = c.martial_arts_info or {};
        section('MARTIAL ARTS', HUD.dw);
        pairs_of({
            { 'MA', ('-%d%s'):format(c.martial_arts or 0, c.auto_martial_arts and '' or '*'), HUD.dw, HUD.dw,
                ('Martial Arts: -%d delay\nTrait %d  +  gear %d%s\n/dpstp ma auto|<n> to override'):format(c.martial_arts or 0, mi.trait or 0, mi.gear or 0,
                    #(mi.pieces or {}) > 0 and ('\n  ' .. table.concat(mi.pieces, '\n  ')) or '') },
            { 'Wpn delay', c.main and tostring(c.main.delay) or '--', HUD.dw, nil, 'Weapon delay' },
            { 'TP delay/fist', c.modified_delay_per_hand and tostring(c.modified_delay_per_hand) or '--', HUD.dw, nil,
                'Hand-to-hand TP per hit uses half of (delay - Martial Arts)' },
        });
        rule();
    else
        local dw_col, dw_state = U.dw_state(c);
        section('DUAL WIELD', HUD.dw);
        local ti = c.trait_info or {};
        pair({ 'Total', ('%.0f%%'):format(c.total_dw or 0), HUD.dw, HUD.dw,
                ('Trait %d%% (%s)  +  gear %d'):format(c.trait_dw or 0, ti.source or 'none', c.gear_dw or 0) },
            { 'Needed', ('%.0f%%'):format(c.required_dw or 0), HUD.dw, nil,
                ('Needed = 1 - 0.20 / ((1 - haste %.2f%%) x (1 + delay %+d%%))\nthe DW that brings your delay to the 80%% cap'):format(c.total_haste or 0, c.delayp or 0) });
        row('Status', dw_state, HUD.dw, dw_col);
        rule();
    end

    -- damage taken (gear + prestige II), bg-wiki rules
    local d = defense();
    local g = d.g;
    local shield = HUD.good;
    section('DAMAGE TAKEN', shield);
    local gear_list = #d.pieces > 0 and ('\n\nFrom gear:\n' .. table.concat(d.pieces, '\n')) or '\n\nNo damage taken gear on.';
    local dcells = {};
    dcells[#dcells + 1] = { 'DT', pct(g.dt), shield, g.dt > 0 and HUD.text or HUD.faint,
        'Damage taken -% from gear. Counts toward both PDT and MDT.' .. gear_list };
    dcells[#dcells + 1] = { 'PDT', pct(d.p_total), shield, d.p_capped >= 50 and HUD.good or nil,
        ('Physical damage taken\n  DT %s + PDT %s = %s%s  (cap -50%%)\n  + PDT II %s  (gear %s, PLD prestige %s)\n  = %s  (overall cap -87.5%%)%s'):format(
            pct(g.dt), pct(g.pdt), pct(d.p_capped), d.p_over > 0 and (' - %s%% wasted'):format(d.p_over) or '',
            pct(g.pdt2 + d.pr_pdt2), pct(g.pdt2), pct(d.pr_pdt2), pct(d.p_total), gear_list) };
    dcells[#dcells + 1] = { 'MDT', pct(d.m_total), shield, d.m_capped >= 50 and HUD.good or nil,
        ('Magic damage taken\n  DT %s + MDT %s = %s%s  (cap -50%%)\n  + MDT II %s  (gear %s, RUN prestige %s)\n  = %s  (overall cap -87.5%%)\nShell is not included (its tier can\'t be read); MDB lowers magic damage further.%s'):format(
            pct(g.dt), pct(g.mdt), pct(d.m_capped), d.m_over > 0 and (' - %s%% wasted'):format(d.m_over) or '',
            pct(g.mdt2 + d.pr_mdt2), pct(g.mdt2), pct(d.pr_mdt2), pct(d.m_total), gear_list) };
    if g.bdt ~= 0 then dcells[#dcells + 1] = { 'Breath', pct(math.min(50, g.dt + g.bdt)), shield, nil, 'Breath damage taken: DT + BDT, cap -50%' }; end
    pairs_of(dcells);

    rule();

    -- magic (gear text + BLM / BLU prestige), bg-wiki "Calculating Magic Damage"
    local m = magic_stats();
    local mg = m.g;
    local mc = HUD.accent2;
    local mlist = #m.pieces > 0 and ('\n\nFrom gear:\n' .. table.concat(m.pieces, '\n')) or '\n\nNo magic gear on.';
    section('MAGIC', mc);
    local mcells = {};
    mcells[#mcells + 1] = { 'M.Acc', ('%+d'):format(m.macc), mc, m.macc ~= 0 and HUD.text or HUD.faint,
        ('Magic Accuracy from gear %+d, BLU prestige %+d\n+1 skill = +1 MAcc; INT/MND vs the target adds up to +/-30.\nHit rate rises 1%% per MAcc above 50%% (half below), cap 95%%.\nYour skill and stat are not included here.%s'):format(
            mg.macc, m.pr_macc, mlist) };
    mcells[#mcells + 1] = { 'MAB', ('%+d'):format(m.mab), mc, m.mab ~= 0 and HUD.text or HUD.faint,
        ('MAB from gear %+d, BLM prestige %+d\nDamage x (100 + MAB) / (100 + target MDB)  - no cap\nFor example MAB %d on a MDB 0 target = x%.2f%s'):format(
            mg.mab, m.pr_mab, m.mab, (100 + m.mab) / 100, mlist) };
    mcells[#mcells + 1] = { 'M.Dmg', ('%+d'):format(mg.mdmg), mc, mg.mdmg ~= 0 and HUD.text or HUD.faint,
        'Magic Damage+ (the "Magic Dmg." stat) is added straight to the spell\'s base damage,\nbefore any multiplier - so it is worth more on cheap spells, and it is not MAB.' .. mlist };
    mcells[#mcells + 1] = { 'MB Dmg', ('+%d%%'):format(m.mbd_capped), mc, m.mbd_capped > 0 and HUD.text or HUD.faint,
        ('Magic Burst Damage (gear, Atma, merits) caps at +40%%.\nYou have +%d%%%s.\nThe BLM burst trait (+5%% to +13%%) is added on top of the cap and is not read here.\nSeparate from the burst step bonus: 2-step x1.35, 3-step x1.45, +0.10 per extra step.%s'):format(
            mg.mbd, m.mbd_wasted > 0 and (' - %d%% over the cap is wasted'):format(m.mbd_wasted) or '', mlist) };
    mcells[#mcells + 1] = { 'MB Dmg II', ('+%d%%'):format(mg.mbd2), mc, mg.mbd2 > 0 and HUD.text or HUD.faint,
        'Magic Burst Damage II has no known cap and is not limited by the +40% above.' .. mlist };
    pairs_of(mcells);

    imgui.SetCursorScreenPos({ ox, oy });
    imgui.Dummy({ w - 14, cy - oy + 10 });
    imgui.EndChild();
    imgui.PopStyleVar(1);
    imgui.PopStyleColor(3);
end

---------------------------------------------------------------------------- log tab
local function draw_log(x, y, w, h)
    local dl = DL();
    local HUD, VC = U.HUD, U.VC;
    local lh = U.line_h();
    local d = U.dps;
    local pad = 24;
    local cx, cy = x + pad, y + 20;
    local iw = math.min(w - pad * 2, Z(720));
    cx = x + (w - iw) * 0.5;
    U.text(cx, cy, HUD.muted, 'DPS LOG');
    local btxt = d.enabled and 'Stop logging' or 'Start logging';
    local bw = U.text_w(btxt) + 28;
    local bx = cx + iw - bw;
    local clicked, hov = U.hit('##dplog_btn', bx, cy - 6, bw, lh + 12);
    if clicked then if d.enabled then U.log_stop(); else U.log_start(); end end
    dl:AddRectFilled({ bx, cy - 6 }, { bx + bw, cy + lh + 6 }, U.col(d.enabled and HUD.bad or VC.accent, hov and 0.35 or 0.22), 7);
    U.text(bx + 14, cy, HUD.text, btxt);
    cy = cy + lh + 22;

    local elapsed = U.dps_elapsed();
    local avg_ws = d.ws_count > 0 and (d.ws_damage / d.ws_count) or nil;
    local tiles = {
        { 'DPS', d.enabled and ('%.1f'):format(d.total_damage / elapsed) or '--', HUD.bad },
        { 'DAMAGE', tostring(d.total_damage), HUD.text },
        { 'TIME', U.fmt_sec(d.enabled and elapsed or nil), HUD.text },
        { 'HITS', tostring(d.melee_hits), HUD.text },
        { 'CRITS', tostring(d.crit_hits), d.crit_hits > 0 and HUD.warn or HUD.text },
        { 'WEAPONSKILLS', ('%d'):format(d.ws_count), HUD.tp },
        { 'AVG WS', avg_ws and ('%.0f'):format(avg_ws) or '--', HUD.tp },
        { 'LAST WS', d.last_ws and ('%s %d'):format(d.last_ws.name or '?', d.last_ws.damage or 0) or '--', HUD.subtext },
    };
    local cols, gap = 4, 10;
    local tw = (iw - gap * (cols - 1)) / cols;
    local th = lh * 2.6 + 20;
    for i, t in ipairs(tiles) do
        local tx = cx + ((i - 1) % cols) * (tw + gap);
        local ty = cy + math.floor((i - 1) / cols) * (th + gap);
        U.card_bg(tx, ty, tw, th, nil);
        U.text(tx + 12, ty + 10, HUD.muted, t[1], 0.85);
        local big = (#t[2] > 10) and 1.0 or 1.5;
        U.text(tx + 12, ty + 14 + lh, t[3], t[2], big);
    end
    cy = cy + 2 * (th + gap) + 8;
    local note = d.enabled and 'Recording your hits and weaponskills to dpslog.csv and dpslog.txt in the addon folder.'
        or 'Logging is off. Start it to record your hits, crits and weaponskills (/dpstp log on).';
    U.text(cx, cy, HUD.faint, note);
end

---------------------------------------------------------------------------- best tab

local BEST_ORDER = { 4, 9, 11, 12, 5, 6, 13, 14, 15, 10, 7, 8, 3 };

local STAT_KEYS = { 'dual_wield', 'haste', 'store_tp', 'acc', 'atk', 'attp', 'str', 'dex', 'vit', 'agi', 'int',
    'mnd', 'chr', 'da', 'ta', 'qa', 'crit', 'critdmg', 'wsd' };
local WS_TP_STEPS = { 1000, 1250, 1500, 1750, 2000, 2500, 3000 };

local function clear_results() for _, o in pairs(best.states) do o.result = nil; end end

-- Weapon types that have weaponskills (game skill id order).
local ws_types = nil;
local function weapon_types()
    local W = best.dpws;
    if W == nil then return {}; end
    if ws_types == nil then
        ws_types = {};
        local ids, seen = {}, {};
        for id in pairs(W.SKILL_TO_WEAPON or {}) do ids[#ids + 1] = id; end
        table.sort(ids);
        for _, id in ipairs(ids) do
            local t = W.SKILL_TO_WEAPON[id];
            if t and not seen[t] then seen[t] = true; ws_types[#ws_types + 1] = t; end
        end
    end
    return ws_types;
end

-- the weapon type your equipped weapon uses
local function own_type(ctx)
    return (ctx and ctx.weapon_type) or best.last_weapon_type;
end

-- Weapon type picker: which weapon's weaponskills the next list shows.
ws_type_combo = function(x, y, w, h, ctx)
    local P = best.params;
    local own = own_type(ctx);
    local label = P.ws_type or ('Your weapon' .. (own and (' (' .. own .. ')') or ''));
    styled_combo('##dpbest_wstype', x, y, w, h, label, function()
        if imgui.Selectable('Your weapon' .. (own and (' (' .. own .. ')') or '') .. '##own', P.ws_type == nil) then
            if P.ws_type ~= nil then P.ws_type = nil; P.ws_name = nil; clear_results(); end
        end
        imgui.Separator();
        for _, t in ipairs(weapon_types()) do
            if imgui.Selectable(t .. '##wt', P.ws_type == t) and P.ws_type ~= t then
                P.ws_type = (t == own) and nil or t;
                P.ws_name = nil;
                clear_results();
            end
        end
    end);
end

-- Weaponskills of the chosen weapon type (your weapon's by default).
ws_combo = function(x, y, w, h, ctx)
    local P = best.params;
    local W = best.dpws;
    local own = own_type(ctx);
    local wtype = P.ws_type or own;
    local job = (ctx and ctx.job) or best.last_job;
    local level = (ctx and ctx.level) or best.last_level;
    local label;
    if P.ws_name then
        label = P.ws_name;
        if P.ws_type and P.ws_type ~= own then label = label .. '  (' .. P.ws_type .. ' weapons)'; end
    else
        label = 'Auto: ' .. ((ctx and P.ws_type == nil and ctx.ws_name) or 'last used / best');
    end
    styled_combo('##dpbest_wspick', x, y, w, h, label, function()
        if imgui.Selectable('Auto (last used, else best for the weapon)', P.ws_name == nil) then P.ws_name = nil; clear_results(); end
        imgui.Separator();
        local opts;
        if ctx and wtype == ctx.weapon_type then opts = ctx.ws_options or {};
        else opts = (wtype and best.ws_options(wtype, job, level)) or {}; end
        for _, n in ipairs(opts) do
            local d = W and W.LIST[n];
            local lv = d and W.job_level(d, job);
            local cls = d and ({ P = '', H = '  (hybrid)', M = '  (magical)', N = '  (no damage)', B = '  (special)' })[d.c] or '';
            local txt = ('%s%s%s'):format(n, lv and ('  Lv' .. lv) or (job and '  (no job list)' or ''), cls);
            if imgui.Selectable(txt, P.ws_name == n) then P.ws_name = n; clear_results(); end
        end
        if #opts == 0 then imgui.TextDisabled(wtype and ('No weaponskills listed for ' .. wtype .. '.') or 'Press Calculate once to list your weaponskills.'); end
    end);
    if P.ws_name and P.ws_type and P.ws_type ~= own and U.mouse_over(x, y, w, h) then
        imgui.SetTooltip(('Your %s can\'t use %s: your own sets use Auto.\nThe WEAPONS search uses %s for every %s weapon it tries.'):format(
            own or 'weapon', P.ws_name, P.ws_name, P.ws_type));
    end
end

-- Food picker (Best TP / Best WS tabs): a popup with search, type / stat filters,
-- starred favourites and ticked foods to compare.
local food_sorted = nil;
local food_ui = { q = { '' }, type = nil, stat = nil, favs = false, bags = false };
local function count_keys(t) local n = 0; for _ in pairs(t or {}) do n = n + 1; end return n; end
local function food_label(v)
    local P = best.params;
    if v == 'best' then return 'Best food I carry'; end
    if v == 'none' then return 'No food'; end
    if v == 'compare' then return ('Compare ticked foods (%d)'):format(count_keys(P.food_compare)); end
    if v == 'favs' then return ('Compare starred foods (%d)'):format(count_keys(P.food_favs)); end
    if type(v) == 'number' then return best.food_name(v) or ('Food #' .. v); end
    local cur = best.last_food_current;
    return 'Keep current' .. (cur and (' (' .. (best.food_name(cur) or '?') .. ')') or ' food');
end

-- small on/off chip for the filters
local function chip(label, on)
    if on then
        imgui.PushStyleColor(ImGuiCol_Button, U.rgba(U.VC.accent, 0.45));
        imgui.PushStyleColor(ImGuiCol_ButtonHovered, U.rgba(U.VC.accent, 0.55));
    else
        imgui.PushStyleColor(ImGuiCol_Button, U.rgba(U.VC.card, 0.9));
        imgui.PushStyleColor(ImGuiCol_ButtonHovered, U.rgba(U.VC.accent, 0.25));
    end
    local c = imgui.SmallButton(label);
    imgui.PopStyleColor(2);
    return c;
end

-- How long a simulation runs: a popup with presets and a typed number.
-- Call every frame after imgui.OpenPopup(id). Returns the picked number (clamped) or nil.
local SIM_MINUTES = { 1, 5, 10, 30, 60, 120, 300, 600, 1200 };
local SIM_WS_COUNTS = { 500, 1000, 2000, 4000, 10000, 20000 };
local SIM_MAX_MIN = 1200;   -- Simulate tab cap (CPU)
local sim_len_buf = {};
local function sim_len_popup(id, cur, presets, unit, lo, hi, x, y)
    local pick = nil;
    if x and y then imgui.SetNextWindowPos({ x, y }, ImGuiCond_Appearing); end
    imgui.PushStyleColor(ImGuiCol_PopupBg, U.rgba(U.VC.bg, 0.98));
    imgui.PushStyleColor(ImGuiCol_FrameBg, U.VC.card);
    if imgui.BeginPopup(id) then
        imgui.TextDisabled('Longer = steadier numbers, but it takes longer to run.');
        for _, v in ipairs(presets) do
            if imgui.Selectable(('%d %s##%s%d'):format(v, unit, id, v), v == cur) then pick = v; end
        end
        imgui.Separator();
        local b = sim_len_buf[id];
        if b == nil then b = { tostring(cur or '') }; sim_len_buf[id] = b; end
        imgui.PushItemWidth(110);
        imgui.InputText(id .. '_in', b, 8);
        imgui.PopItemWidth();
        imgui.SameLine();
        if chip('Set' .. id .. '_set', false) then pick = tonumber(b[1]); end
        imgui.SameLine();
        imgui.TextDisabled(('%s (%d-%d)'):format(unit, lo, hi));
        if pick ~= nil then
            pick = math.max(lo, math.min(hi, math.floor(pick)));
            sim_len_buf[id] = nil;
            imgui.CloseCurrentPopup();
        end
        imgui.EndPopup();
    else
        sim_len_buf[id] = nil;
    end
    imgui.PopStyleColor(2);
    return pick;
end

-- Aftermath option: auto / off / always level 1-3
local AM_OPTS = { { 'auto', 'Auto (if it helps)' }, { 'off', 'Off' }, { 1000, 'Lv1 (1000 TP)' }, { 2000, 'Lv2 (2000 TP)' }, { 3000, 'Lv3 (3000 TP)' } };
local function aftermath_combo(x, y, w, h)
    local P = best.params;
    local label = 'Auto (if it helps)';
    for _, o in ipairs(AM_OPTS) do if o[1] == (P.aftermath or 'auto') then label = o[2]; end end
    styled_combo('##dpbest_am', x, y, w, h, label, function()
        for _, o in ipairs(AM_OPTS) do
            if imgui.Selectable(o[2] .. '##dpam' .. tostring(o[1]), (P.aftermath or 'auto') == o[1]) then
                P.aftermath = o[1]; clear_results();
            end
        end
    end);
    if U.mouse_over(x, y, w, h) and not imgui.IsPopupOpen('##dpbest_am') then
        imgui.SetTooltip('Relic, mythic and empyrean weapons give Aftermath after their own weaponskill.\n'
            .. 'Auto: Calculate finds a second WS set for that weaponskill, works out which level\n'
            .. '(how much TP to store for it) and how many of your damage weaponskill to use while it\n'
            .. 'lasts, and counts it only if it raises your DPS. Lv1-3: always use that level.\n'
            .. 'Effects and durations are from LSB (the server CatsEyeXI is built on), not confirmed for CatsEyeXI.');
    end
end

-- one line: what the TP result says about Aftermath (tooltip: every level)
local function aftermath_summary(x, y, w)
    local HUD = U.HUD;
    local P = best.params;
    local r = best.states.tp.result;
    local am = best.dpam;
    if am == nil then U.text(x, y, HUD.warn, 'dpam.lua is missing from the addon folder.'); return; end
    if P.aftermath == 'off' then U.text(x, y, HUD.faint, 'Not counted.'); return; end
    local env = r and r.env or nil;
    local e0 = env and env.equipped and env.equipped[0] or nil;
    local a = e0 and am.for_weapon(e0.id) or nil;
    if r == nil then
        U.text(x, y, HUD.faint, 'Press Calculate.');
        return;
    end
    if a == nil then U.text(x, y, HUD.faint, 'Your main weapon has no Aftermath.'); return; end
    local ctx = r.ctx;
    local sets = best.am_sets;
    if sets == nil or sets.weapon ~= e0.id or next(sets.levels) == nil then
        local why = best.am_error or ((best.dpws and best.dpws.LIST[a.ws] == nil) and (a.ws .. ' is not in the WS list yet') or ('no ' .. a.ws .. ' set found'));
        U.text(x, y, HUD.warn, trunc('Aftermath (' .. a.ws .. '): not counted - ' .. why, w));
        return;
    end
    local plan, ea = ctx.am_plan, r.best.am;
    local txt, col;
    if plan == nil or ea == nil then
        txt = ('Not worth it: %s for Aftermath costs more than it gives.'):format(a.ws);
        col = HUD.subtext;
    elseif ea.k == 0 then
        txt = ('Use only %s at %d TP (Aftermath Lv%d up %.0f%%): %+.1f%% DPS vs %s.'):format(plan.ws, plan.tp, plan.tp / 1000,
            ea.uptime * 100, (ea.gain - 1) * 100, ctx.ws_name or 'your WS');
        col = (ea.gain >= 1) and HUD.good or HUD.warn;
    else
        txt = ('Store %d TP for %s (Lv%d), then %s x%d at %d TP. Up %.0f%%, %+.1f%% DPS vs no Aftermath.'):format(plan.tp, plan.ws,
            plan.tp / 1000, ctx.ws_name or 'your WS', ea.k, ctx.ws_tp or 1000, ea.uptime * 100, (ea.gain - 1) * 100);
        col = (ea.gain >= 1) and HUD.good or HUD.warn;
    end
    U.text(x, y, col or HUD.text, trunc(txt, w));
    if U.mouse_over(x, y - 6, w, U.line_h() + 12) then
        local L = { a.ws .. ' (' .. a.kind .. ' Aftermath). Each level, the best way to use it:' };
        for _, p_ in ipairs(ctx.am_plans or {}) do
            local lv = sets.levels[p_.plan.tp];
            L[#L + 1] = ('  Lv%d  %d TP: %s, %ds.  WS %.0f dmg.  %s  ->  %+.1f%% DPS'):format(p_.plan.tp / 1000, p_.plan.tp,
                p_.plan.txt, p_.plan.dur, lv and lv.dmg or 0,
                p_.k == 0 and ('only ' .. a.ws) or (('then %s x%d'):format(ctx.ws_name or 'WS', p_.k)), (p_.gain - 1) * 100);
        end
        L[#L + 1] = '';
        L[#L + 1] = 'Its WS set: "' .. CALC_LABEL.mine_am .. '" in the Compare / Equipment set lists.';
        L[#L + 1] = 'Mythic / empyrean Lv2-3 can\'t be renewed while up (LSB), so the next one waits for it to end.';
        L[#L + 1] = 'Not counted: Aftermath on your weaponskill damage, relic 5% triple-damage hits,';
        L[#L + 1] = 'the simulation (it runs without Aftermath), and Aftermath of other weapons in WEAPONS.';
        imgui.SetTooltip(table.concat(L, '\n'));
    end
end

food_combo = function(x, y, w, h)
    local HUD = U.HUD;
    local P = best.params;
    local F = best.dpfood;
    local label = food_label(P.food);
    local function pick(v) P.food = v; clear_results(); imgui.CloseCurrentPopup(); end

    local clicked, hov = U.hit('##dpbest_food_btn', x, y, w, h);
    input_frame(x, y, w, h, hov);
    U.text(x + 10, y + (h - U.line_h()) * 0.5, HUD.text, trunc(label, w - 30));
    local ax, ay = x + w - 14, y + h * 0.5;
    DL():AddTriangleFilled({ ax - 4, ay - 2 }, { ax + 4, ay - 2 }, { ax, ay + 3 }, U.col(HUD.muted));
    if clicked then imgui.OpenPopup('##dpbest_foodpop'); end

    imgui.SetNextWindowPos({ x, y + h + 2 });
    imgui.SetNextWindowSize({ 700, 500 });
    imgui.PushStyleColor(ImGuiCol_PopupBg, U.rgba(U.VC.bg, 0.98));
    imgui.PushStyleColor(ImGuiCol_Header, U.rgba(U.VC.accent, 0.25));
    imgui.PushStyleColor(ImGuiCol_HeaderHovered, U.rgba(U.VC.accent, 0.18));
    imgui.PushStyleColor(ImGuiCol_FrameBg, U.VC.card);
    if imgui.BeginPopup('##dpbest_foodpop') then
        local favs, cmp = P.food_favs or {}, P.food_compare or {};
        -- what the calculator uses
        if imgui.Selectable(food_label('current'), P.food == 'current' or P.food == nil) then pick('current'); end
        if imgui.Selectable('Best food I carry (tries each one)', P.food == 'best') then pick('best'); end
        if imgui.Selectable(food_label('compare') .. '  - tick foods below', P.food == 'compare') then pick('compare'); end
        if imgui.Selectable(food_label('favs') .. '  - star foods below', P.food == 'favs') then pick('favs'); end
        if imgui.Selectable('No food', P.food == 'none') then pick('none'); end
        imgui.Separator();
        if F == nil then
            imgui.TextDisabled('dpfood.lua is missing from the addon folder.');
        else
            -- search + filters
            imgui.PushItemWidth(260);
            imgui.InputText('##dpbest_food_q', food_ui.q, 48);
            imgui.PopItemWidth();
            imgui.SameLine();
            if (food_ui.q[1] or '') == '' then imgui.TextDisabled('<- type to search'); else
                if chip('clear##fq', false) then food_ui.q[1] = ''; end
            end
            imgui.SameLine();
            if chip((food_ui.favs and '[x]' or '[ ]') .. ' starred only##ff', food_ui.favs) then food_ui.favs = not food_ui.favs; end
            imgui.SameLine();
            if chip((food_ui.bags and '[x]' or '[ ]') .. ' in my bags##fb', food_ui.bags) then food_ui.bags = not food_ui.bags; end

            imgui.TextDisabled('Type ');
            imgui.SameLine();
            if chip('All##ft', food_ui.type == nil) then food_ui.type = nil; end
            for _, t in ipairs(F.TYPES or {}) do
                imgui.SameLine();
                if chip(t .. '##ft', food_ui.type == t) then food_ui.type = (food_ui.type == t) and nil or t; end
            end
            imgui.TextDisabled('Stat ');
            imgui.SameLine();
            if chip('All##fs', food_ui.stat == nil) then food_ui.stat = nil; end
            for i, sf in ipairs(F.STAT_FILTERS or {}) do
                imgui.SameLine();
                if chip(sf[1] .. '##fs', food_ui.stat == i) then food_ui.stat = (food_ui.stat == i) and nil or i; end
            end

            if food_sorted == nil then
                food_sorted = {};
                for id in pairs(F.LIST) do food_sorted[#food_sorted + 1] = id; end
                table.sort(food_sorted, function(p_, q_) return F.LIST[p_].n < F.LIST[q_].n; end);
            end
            -- what you carry, read straight from your bags (inventory, satchel, sack, case)
            local now = os.clock();
            if food_ui.bag_time == nil or now - food_ui.bag_time > 1 then
                food_ui.bag_time = now;
                local found = {};
                pcall(function()
                    local inv = AshitaCore:GetMemoryManager():GetInventory();
                    for _, bag in ipairs({ 0, 5, 6, 7 }) do
                        local max = 80;
                        pcall(function() local m = inv:GetContainerCountMax(bag); if m ~= nil and m > 0 then max = m; end end);
                        for i = 1, max do
                            local it = inv:GetContainerItem(bag, i);
                            local id = it and it.Id or 0;
                            if id ~= 0 and id ~= 65535 and F.LIST[id] then
                                found[id] = (found[id] or 0) + (tonumber(it.Count) or 1);
                            end
                        end
                    end
                end);
                for _, id in ipairs(best.last_food_owned or {}) do found[id] = found[id] or 1; end
                food_ui.bag = found;
            end
            local owned = food_ui.bag or {};
            -- starred first, then what you carry, then the rest (by name)
            local q = (food_ui.q[1] or ''):lower();
            local sf = food_ui.stat and F.STAT_FILTERS[food_ui.stat] or nil;
            local rows = {};
            for pass = 1, 3 do
                for _, id in ipairs(food_sorted) do
                    local f = F.LIST[id];
                    local grp = favs[id] and 1 or (owned[id] and 2 or 3);
                    if grp == pass
                        and (q == '' or f.n:lower():find(q, 1, true))
                        and (not food_ui.favs or favs[id])
                        and (not food_ui.bags or owned[id])
                        and (food_ui.type == nil or F.type_of(id) == food_ui.type)
                        and (sf == nil or sf[2](f)) then
                        rows[#rows + 1] = id;
                    end
                end
            end
            imgui.TextDisabled(('%d foods  -  * = favourite, box = compare (%d ticked)  -  click a name to use only that food'):format(#rows, count_keys(cmp)));
            imgui.BeginChild('##dpbest_foodlist', { 0, 0 }, true);
            child_font();
            for _, id in ipairs(rows) do
                local f = F.LIST[id];
                if favs[id] then imgui.PushStyleColor(ImGuiCol_Text, U.rgba(HUD.tp or U.VC.accent, 1)); end
                if imgui.SmallButton((favs[id] and '*' or '.') .. '##fav' .. id) then best.toggle_food_fav(id); end
                if favs[id] then imgui.PopStyleColor(1); end
                if imgui.IsItemHovered() then imgui.SetTooltip(favs[id] and 'Unstar' or 'Star (favourite)'); end
                imgui.SameLine();
                local t = { cmp[id] == true };
                if imgui.Checkbox('##cmp' .. id, t) then best.toggle_food_compare(id); end
                if imgui.IsItemHovered() then imgui.SetTooltip('Compare this food (Compare ticked foods)'); end
                imgui.SameLine();
                local name = (best.food_name(id) or f.n) .. (owned[id] and ('  (x' .. owned[id] .. ' in bags)') or '');
                if imgui.Selectable(('%-34s %s##sel%d'):format(name, F.short and F.short(f) or '', id), P.food == id) then pick(id); end
                if imgui.IsItemHovered() then
                    imgui.SetTooltip(('%s  -  %s, %d min\n%s'):format(f.n, F.type_of and F.type_of(id) or '?', math.floor((f.t or 0) / 60),
                        F.short and F.short(f) or ''));
                end
            end
            imgui.EndChild();
        end
        imgui.EndPopup();
    end
    imgui.PopStyleColor(4);
end

-- one-line food summary for a set: name + the stats the model uses
local function food_text(F, id, race)
    if id == nil then return 'none'; end
    local f = F and F.stats(id, race);
    if f == nil then return best.food_name(id) or '?'; end
    local p = {};
    for _, k in ipairs({ 'str', 'dex', 'vit', 'agi', 'int', 'mnd', 'chr', 'acc', 'atk', 'store_tp', 'da', 'ta', 'wsd' }) do
        if (f[k] or 0) ~= 0 then p[#p + 1] = ('%s%+d'):format(k == 'store_tp' and 'STP' or k:upper(), f[k]); end
    end
    if (f.accp or 0) > 0 then p[#p + 1] = ('ACC+%d%%(%d)'):format(f.accp, f.acc_cap or 0); end
    if (f.attp or 0) > 0 then p[#p + 1] = ('ATK+%d%%(%d)'):format(f.attp, f.atk_cap or 0); end
    return (best.food_name(id) or f.n or '?') .. '  ' .. table.concat(p, ' ');
end

-- Best tabs: which two sets to compare (left column vs right column), per tab.
local cmp_cache = { key = nil, v = nil };
-- { a = eval, b = eval, ws_a, ws_b, sa, sb (sets), err } for the chosen pair
local function compare_sets(mode)
    local a, b = ui.cmp[mode].a, ui.cmp[mode].b;
    local sa, sb = view_set(a), view_set(b);
    local r = best.states[mode].result;
    local key = mode .. a .. b .. (sa and set_sig(sa) or 'nil') .. (sb and set_sig(sb) or 'nil') .. tostring(r and r.time);
    if cmp_cache.key == key then return cmp_cache.v; end
    local v = { sa = sa, sb = sb };
    if sa == nil or sb == nil then
        local k = (sa == nil) and a or b;
        v.err = is_calc(k) and (view_label(k) .. ' is not calculated yet.') or (view_label(k) .. ' no longer exists.');
    else
        local fa, fb = full_set(sa), full_set(sb);
        local ok1, ea, wa = pcall(best.score_set, mode, fa);
        local ok2, eb, wb = pcall(best.score_set, mode, fb);
        if not ok1 or ea == nil then v.err = view_label(a) .. ': ' .. tostring(ok1 and wa or ea);
        elseif not ok2 or eb == nil then v.err = view_label(b) .. ': ' .. tostring(ok2 and wb or eb);
        else v.a, v.b, v.ws_a, v.ws_b, v.fa, v.fb = ea, eb, wa, wb, fa, fb; end
    end
    cmp_cache.key, cmp_cache.v = key, v;
    return v;
end

-- TP build chart (Best TP tab): time and landed swings to 1000 TP as one stat moves,
-- with the swing tiers shaded. Returns the y below it.
local TPC_STATS = { 'stp', 'haste', 'magic', 'dw' };
local TPC_SHORT = { stp = 'Store TP', haste = 'Gear haste', magic = 'Buff haste', dw = 'Dual Wield' };
local function draw_tp_chart(r, cx, cy, iw)
    local dl = DL();
    local HUD, VC = U.HUD, U.VC;
    local lh = U.line_h();
    ui.tpc = ui.tpc or { stat = 'stp', which = 'best', from_ws = true, open = true };
    local T = ui.tpc;
    -- header (click to fold)
    local hh = lh + 12;
    local hclick, hhov = U.hit('##dptpc_head', cx, cy, iw, hh);
    if hclick then T.open = not T.open; end
    U.card_bg(cx, cy, iw, hh, nil);
    U.text(cx + 12, cy + 6, hhov and HUD.text or HUD.muted, (T.open and 'v  ' or '>  ') .. 'TP BUILD CHART', 0.9);
    U.text(cx + 12 + U.text_w('>  TP BUILD CHART') * 0.9 + 14, cy + 6, HUD.faint,
        'Time and swings to 1000 TP as one stat moves (the rest of the set held). Shaded bands = swing tiers.', 0.85);
    cy = cy + hh + 6;
    if not T.open then return cy + 6; end

    -- pills: stat | set | start
    local function pills(list, cur, x0, y0, id)
        local px = x0;
        for _, it in ipairs(list) do
            local pw = U.text_w(it[2]) + 18;
            local clicked, hov = U.hit('##dptpc_' .. id .. tostring(it[1]), px, y0, pw, lh + 8);
            local on = cur == it[1];
            dl:AddRectFilled({ px, y0 }, { px + pw, y0 + lh + 8 }, U.col(VC.accent, on and 0.34 or (hov and 0.16 or 0.06)), 6);
            U.text(px + 9, y0 + 4, on and HUD.text or HUD.muted, it[2]);
            if clicked then return it[1], px + pw; end
            px = px + pw + 6;
        end
        return nil, px;
    end
    local sl = {};
    for _, k in ipairs(TPC_STATS) do sl[#sl + 1] = { k, TPC_SHORT[k] }; end
    local pick, px = pills(sl, T.stat, cx, cy, 's');
    if pick then T.stat = pick; end
    pick, px = pills({ { 'current', 'Wearing' }, { 'best', 'Best set' } }, T.which, px + 18, cy, 'w');
    if pick then T.which = pick; end
    pick = pills({ { true, 'After WS' }, { false, 'From 0 TP' } }, T.from_ws, px + 18, cy, 'f');
    if pick ~= nil then T.from_ws = pick; end
    cy = cy + lh + 16;

    -- the sweep (cached per result and choice)
    local key = table.concat({ tostring(r.time), T.stat, T.which, tostring(T.from_ws) }, '|');
    if T.key ~= key then
        local ok, sw, err = pcall(best.tp_sweep, r, T.which, T.stat, T.from_ws);
        T.key, T.sw, T.err = key, ok and sw or nil, ok and err or tostring(sw);
    end
    local sw = T.sw;
    if sw == nil then
        U.text(cx + 4, cy, HUD.faint, tostring(T.err or 'No data.'));
        return cy + lh + 14;
    end

    -- layout: two plots sharing the x axis
    local ax = cx + 54;                    -- left axis
    local aw = iw - 54 - 14;
    local ph = Z(120);
    local y1, y2 = cy + 4, cy + 4 + ph + 22;
    local pts = sw.pts;
    local function X(v) return ax + (v - sw.lo) / math.max(1e-6, sw.hi - sw.lo) * aw; end
    local tmin, tmax, smin, smax = math.huge, -math.huge, math.huge, -math.huge;
    for _, p in ipairs(pts) do
        tmin, tmax = math.min(tmin, p.time), math.max(tmax, p.time);
        smin, smax = math.min(smin, p.swings), math.max(smax, p.swings);
    end
    if tmax - tmin < 0.2 then tmin, tmax = tmin - 0.1, tmax + 0.1; end
    tmin = math.max(0, tmin - (tmax - tmin) * 0.08); tmax = tmax + (tmax - tmin) * 0.08;
    local sl0, sh0 = smin - 0.5, smax + 0.5;
    local function YT(v) return y1 + ph - (v - tmin) / (tmax - tmin) * ph; end
    local function YS(v) return y2 + ph - (v - sl0) / (sh0 - sl0) * ph; end

    -- shaded swing tiers (alternate), across both plots
    for i, t in ipairs(sw.tiers) do
        local xa = X(t.from - sw.step * 0.5);
        local xb = X(t.to + sw.step * 0.5);
        xa, xb = math.max(ax, xa), math.min(ax + aw, xb);
        local mine = sw.now.swings == t.swings;
        local a = mine and 0.13 or ((i % 2 == 0) and 0.05 or 0.0);
        if a > 0 then
            dl:AddRectFilled({ xa, y1 }, { xb, y1 + ph }, U.col(VC.accent, a), 0);
            dl:AddRectFilled({ xa, y2 }, { xb, y2 + ph }, U.col(VC.accent, a), 0);
        end
        if i > 1 then dl:AddLine({ xa, y2 }, { xa, y2 + ph }, U.col(VC.line, 0.6), 1); end
    end
    -- frames + y labels
    for _, yy in ipairs({ y1, y2 }) do
        dl:AddLine({ ax, yy + ph }, { ax + aw, yy + ph }, U.col(VC.line), 1);
        dl:AddLine({ ax, yy }, { ax, yy + ph }, U.col(VC.line), 1);
    end
    U.text(ax + 6, y1 - 2, HUD.muted, 'Seconds to 1000 TP' .. (T.from_ws and ' after WS' or ''), 0.8);
    U.text(ax + 6, y2 - 2, HUD.muted, 'Landed swings to 1000 TP' .. (T.from_ws and ' after WS' or ''), 0.8);
    for k = 0, 2 do
        local v = tmin + (tmax - tmin) * k / 2;
        local s_ = ('%.1fs'):format(v);
        U.text(ax - 6 - U.text_w(s_) * 0.8, YT(v) - lh * 0.4, HUD.faint, s_, 0.8);
    end
    local sstep = math.max(1, math.ceil((smax - smin + 1) / 6));
    for v = smin, smax, sstep do
        local s_ = tostring(v);
        U.text(ax - 6 - U.text_w(s_) * 0.8, YS(v) - lh * 0.4, HUD.faint, s_, 0.8);
        dl:AddLine({ ax, YS(v) }, { ax + aw, YS(v) }, U.col(VC.line, 0.25), 1);
    end
    -- x labels
    local span = sw.hi - sw.lo;
    local xstep = span <= 30 and 5 or (span <= 60 and 10 or 20);
    for v = sw.lo, sw.hi, xstep do
        local s_ = tostring(v);
        U.text(X(v) - U.text_w(s_) * 0.4, y2 + ph + 4, HUD.faint, s_, 0.8);
    end
    U.text(ax + aw - U.text_w(sw.label) * 0.8, y2 + ph + 4 + lh, HUD.muted, sw.label, 0.8);

    -- cap / required DW markers
    local function vline(v, col, lab)
        if v == nil or v < sw.lo or v > sw.hi then return; end
        local xx = X(v);
        for yy = y1, y2 + ph, 6 do dl:AddLine({ xx, yy }, { xx, math.min(yy + 3, y2 + ph) }, U.col(col, 0.8), 1); end
        U.text(xx + 3, y1 + 2, col, lab, 0.75);
    end
    if sw.cap then vline(sw.cap, HUD.warn, 'cap ' .. tostring(sw.cap)); end
    if sw.required_dw then vline(sw.required_dw, HUD.warn, 'DW for delay cap ' .. sw.required_dw); end
    if sw.fastest and sw.fastest > sw.lo and not sw.cap and not sw.required_dw then
        vline(sw.fastest, HUD.warn, 'fastest from ' .. sw.fastest);
    end

    -- the lines
    local ct, cs = U.col(HUD.tp or VC.accent), U.col(VC.accent);
    for i = 2, #pts do
        local a, b = pts[i - 1], pts[i];
        dl:AddLine({ X(a.x), YT(a.time) }, { X(b.x), YT(b.time) }, ct, 2);
        dl:AddLine({ X(a.x), YS(a.swings) }, { X(b.x), YS(a.swings) }, cs, 2);
        if b.swings ~= a.swings then dl:AddLine({ X(b.x), YS(a.swings) }, { X(b.x), YS(b.swings) }, cs, 2); end
    end
    -- you
    local nx = X(math.min(sw.hi, math.max(sw.lo, sw.x0)));
    dl:AddLine({ nx, y1 }, { nx, y2 + ph }, U.col(HUD.good, 0.9), 1.5);
    dl:AddCircleFilled({ nx, YT(sw.now.time) }, 4, U.col(HUD.good), 12);
    dl:AddCircleFilled({ nx, YS(sw.now.swings) }, 4, U.col(HUD.good), 12);
    local youl = ('%s %s'):format(T.which == 'best' and 'best set' or 'you', (sw.x0 % 1 == 0) and tostring(sw.x0) or ('%.2f'):format(sw.x0));
    U.text(nx + 4, y2 + ph - lh - 2, HUD.good, youl, 0.8);

    -- hover: the values at that point
    local okm, mx, my = pcall(imgui.GetMousePos);
    if okm and type(mx) == 'number' and U.mouse_over(ax, y1, aw, y2 + ph - y1) then
        local v = sw.lo + (mx - ax) / aw * (sw.hi - sw.lo);
        local best_p, bd = nil, math.huge;
        for _, p in ipairs(pts) do local d = math.abs(p.x - v); if d < bd then best_p, bd = p, d; end end
        if best_p then
            local hx = X(best_p.x);
            dl:AddLine({ hx, y1 }, { hx, y2 + ph }, U.col(HUD.text, 0.35), 1);
            imgui.SetTooltip(('%s %s\n%.1f s to 1000 TP (%.1f rounds of %.2f s)\n%d landed swings  (%d TP a swing)'):format(
                sw.label, (best_p.x % 1 == 0) and tostring(best_p.x) or ('%.2f'):format(best_p.x),
                best_p.time, best_p.rounds, best_p.seconds, best_p.swings, best_p.tp_hit));
        end
    end
    cy = y2 + ph + 4 + lh * 2 + 6;

    -- the tier you are in: what is wasted, what the next tier costs
    local cur_t, nxt, prv;
    for i, t in ipairs(sw.tiers) do
        if sw.x0 >= t.from - 1e-9 and sw.x0 <= t.to + sw.step - 1e-9 then cur_t, nxt, prv = t, sw.tiers[i + 1], sw.tiers[i - 1]; end
    end
    local function fmt(v) return (v % 1 == 0) and tostring(v) or ('%.2f'):format(v); end
    local lines = {};
    if cur_t then
        local over = sw.x0 - cur_t.from;
        lines[#lines + 1] = { HUD.text, ('Now: %d swings (this tier is %s %s-%s).'):format(cur_t.swings, sw.label, fmt(cur_t.from), fmt(cur_t.to)) };
        if prv and over > 1e-9 and prv.swings > cur_t.swings then
            lines[#lines + 1] = { HUD.warn, ('%s above the tier start: you could drop %s %s and keep %d swings.'):format(fmt(over), fmt(over), sw.label, cur_t.swings) };
        end
        if nxt and nxt.swings < cur_t.swings then
            lines[#lines + 1] = { HUD.good, ('Next tier: %d swings at %s (+%s).'):format(nxt.swings, fmt(nxt.from), fmt(nxt.from - sw.x0)) };
        elseif nxt and nxt.swings > cur_t.swings then
            lines[#lines + 1] = { HUD.warn, ('At %s (+%s) it costs a swing: %d swings (lower TP a swing).'):format(fmt(nxt.from), fmt(nxt.from - sw.x0), nxt.swings) };
        end
    end
    if T.stat == 'haste' or T.stat == 'magic' then
        lines[#lines + 1] = { HUD.muted, 'Haste does not change TP a swing, only how often you swing: no swing tiers, the time falls until the cap.' };
    end
    if sw.required_dw then
        lines[#lines + 1] = { HUD.muted, ('Dual Wield past %d no longer speeds you up, but still lowers TP a swing.'):format(sw.required_dw) };
    end
    for _, l in ipairs(lines) do
        U.text(cx + 4, cy, l[1], l[2], 0.9);
        cy = cy + lh + 2;
    end
    return cy + 10;
end

local function draw_best(c, x, y, w, h, mode)
    local dl = DL();
    local HUD, VC = U.HUD, U.VC;
    local lh = U.line_h();
    local pad = 24;
    local iw = math.min(w - pad * 2, Z(880));
    local cx = x + (w - iw) * 0.5;
    local cy = y + 18;
    if best == nil then
        U.text(cx, cy, HUD.warn, 'dpbest.lua is missing from the addon folder.');
        return;
    end
    local is_ws = mode == 'ws';
    local st = best.states[mode];
    local r = st.result;
    local P = best.params;

    local title = is_ws and 'BEST WEAPONSKILL SET' or 'BEST TP SET';
    U.text(cx, cy, HUD.muted, title);
    U.text(cx + U.text_w(title) + 14, cy, HUD.faint, is_ws
        and 'Most damage for one weaponskill (CatsEyeXI numbers).'
        or 'Fastest TP + melee damage between weaponskills.');
    do
        local P = best.params;
        if P.plan_job ~= nil or P.plan_sub ~= nil or P.plan_level ~= nil then
            local names = best.dpws and best.dpws.JOB_ABBR or {};
            local lj, ll, ls = 0, 75, 0;
            pcall(function()
                local p_ = AshitaCore:GetMemoryManager():GetPlayer();
                lj, ll, ls = p_:GetMainJob() or 0, p_:GetMainJobLevel() or 75, p_:GetSubJob() or 0;
            end);
            local mj, lv, sj = P.plan_job or lj, P.plan_level or ll, P.plan_sub or ls;
            local t = ('Planning as %s%d%s  (Equipment tab)'):format(names[mj] or '?', lv,
                (sj and sj > 0) and ('/' .. (names[sj] or '?') .. math.max(1, math.floor(lv / 2))) or '');
            local ty = cy + lh + 4;
            U.text(cx, ty, HUD.warn, t, 0.85);
        end
    end

    -- buttons (right aligned)
    local function button(id, label, bx, enabled, accent)
        local bw = U.text_w(label) + 28;
        local clicked, hov = U.hit(id, bx - bw, cy - 8, bw, lh + 14);
        dl:AddRectFilled({ bx - bw, cy - 8 }, { bx, cy + lh + 6 }, U.col(accent or VC.accent, enabled and (hov and 0.38 or 0.24) or 0.08), 7);
        U.text(bx - bw + 14, cy - 1, enabled and HUD.text or HUD.faint, label);
        return clicked and enabled, bw, hov;
    end
    -- only Calculate: the result is advice, you change gear yourself
    local bx = cx + iw;
    local clicked = button('##dpbest_calc_' .. mode, r and 'Recalculate' or 'Calculate', bx, true);
    if clicked then run_calc(c, mode, is_ws and 'Calculating the best WS set' or 'Calculating the best TP set'); end
    cy = cy + lh + 22;

    -- weaponskill row (both tabs: the TP set needs to know which WS you use too)
    do
        local ctx = r and r.ctx or (best.states.ws.result and best.states.ws.result.ctx) or (best.states.tp.result and best.states.tp.result.ctx);
        local bh = lh + 12;
        U.text(cx, cy + 6, HUD.muted, 'Weaponskill');
        local wx = cx + U.text_w('Weaponskill') + 14;
        ws_type_combo(wx, cy, Z(170), bh, ctx);
        ws_combo(wx + Z(178), cy, Z(270), bh, ctx);
        local tx = wx + Z(178) + Z(270) + 14;
        -- TP step pill: click to cycle
        local tptxt = ('at %d TP'):format(P.ws_tp or 1000) .. (P.ws_tp_at and (' (lands ~%d)'):format(P.ws_tp_at) or '');
        local tw = U.text_w(tptxt) + 24;
        local tclk, thov = U.hit('##dpbest_wstp_' .. mode, tx, cy, tw, bh);
        input_frame(tx, cy, tw, bh, thov);
        U.text(tx + 12, cy + 6, HUD.tp or HUD.text, tptxt);
        if thov then
            imgui.SetTooltip('Click: next TP value. Right-click: previous.\n'
                .. 'The TP you use the weaponskill at. Your last round overshoots it, so the WS really lands a\n'
                .. 'little higher: Calculate works the TP set out first, reads the average TP at WS from its\n'
                .. 'simulation, and then finds the WS set for that TP (both sets together).');
        end
        local dir = tclk and 1 or ((thov and imgui.IsMouseClicked(1)) and -1 or 0);
        if dir ~= 0 then
            local idx = 1;
            for i, v in ipairs(WS_TP_STEPS) do if v == P.ws_tp then idx = i; end end
            idx = ((idx - 1 + dir) % #WS_TP_STEPS) + 1;
            P.ws_tp = WS_TP_STEPS[idx];
            P.ws_tp_at = nil;
            best.states.ws.result = nil;
        end
        -- granting weapon toggle
        local gx = tx + tw + 14;
        -- relic / mythic / empyrean WS: worked out from the weapon (dpam); other WS: your toggle
        local kind = ctx and ctx.ws_kind or nil;
        local gtxt, gcol;
        if kind == 'relic' then
            if ctx.ws_blocked then gtxt, gcol = 'Relic WS: needs its relic weapon equipped', HUD.warn;
            else gtxt, gcol = 'Relic WS with its relic: +10%', HUD.subtext; end
        elseif kind ~= nil then
            local k = kind:sub(1, 1):upper() .. kind:sub(2);
            if ctx.ws_granted then gtxt = k .. ' WS with its weapon: +10%';
            else gtxt = k .. ' WS (quest): +10% only with its weapon'; end
            gcol = HUD.subtext;
        else
            gtxt = (P.ws_granted and '[x] ' or '[ ] ') .. 'Weapon grants it (+10%)';
        end
        local gw = U.text_w(gtxt) + 12;
        local gclk, ghov = U.hit('##dpbest_wsgrant_' .. mode, gx, cy, gw, bh);
        U.text(gx + 6, cy + 6, gcol or (ghov and HUD.text or HUD.subtext), gtxt);
        if ghov then imgui.SetTooltip('CatsEyeXI:\n'
            .. '- Relic weaponskills need the relic weapon equipped (the weapon search only offers it).\n'
            .. '- Mythic / empyrean weaponskills can be learned by quest and used with any weapon of the\n'
            .. '  type; with the mythic / empyrean weapon itself they do +10% damage.\n'
            .. 'These are worked out from the weapon. For any other WS a weapon grants, tick the box.'); end
        if gclk and kind == nil then P.ws_granted = not P.ws_granted; best.states.ws.result = nil; end
        cy = cy + bh + 8;

        -- food row
        U.text(cx, cy + 6, HUD.muted, 'Food');
        food_combo(wx, cy, Z(448), bh);
        local fx = wx + Z(448) + 14;
        if best.dpfood == nil then
            U.text(fx, cy + 6, HUD.warn, 'dpfood.lua is missing from the addon folder.');
        elseif ctx and ctx.food_unknown then
            U.text(fx, cy + 6, HUD.warn, 'Food buff on but unknown - /dpstp food <name>');
        else
            U.text(fx, cy + 6, HUD.faint, 'Shared by both sets.');
        end
        cy = cy + bh + 8;

        -- Aftermath row (relic / mythic / empyrean): its own WS, then your damage WS
        U.text(cx, cy + 6, HUD.muted, 'Aftermath');
        aftermath_combo(wx, cy, Z(170), bh);
        aftermath_summary(wx + Z(178), cy + 6, iw - (wx + Z(178) - cx));
        cy = cy + bh + 8;

        -- which two sets to compare
        U.text(cx, cy + 6, HUD.muted, 'Compare');
        local function pick_combo(id, px, which)
            local CM = ui.cmp[mode];
            styled_combo(id, px, cy, Z(210), bh, view_label(CM[which]), function()
                set_menu(CM[which], function(k) CM[which] = k; end);
            end);
        end
        pick_combo('##dpbest_cmp_a', wx, 'a');
        U.text(wx + Z(220), cy + 6, HUD.muted, 'with');
        pick_combo('##dpbest_cmp_b', wx + Z(220) + U.text_w('with') + 10, 'b');
        local hx = wx + Z(220) + U.text_w('with') + 10 + Z(224);
        local default = ui.cmp[mode].a == 'current' and ui.cmp[mode].b == 'mine_' .. mode;
        U.text(hx, cy + 6, HUD.faint, default and 'Calculate finds the best set.' or 'Save and edit sets on the Equipment tab.');
        if not default and U.mouse_over(hx, cy, Z(260), bh) then
            imgui.SetTooltip('Both sets are scored with the same model, your current food and the WS chosen above.\n'
                .. 'Your sets are saved and edited on the Equipment tab (+ TP set / + WS set, then click items).\n'
                .. 'The calculated sets come from the last Calculate.');
        end
        cy = cy + bh + 8;

        -- the enemy: level + kind -> estimated Evasion / Defense (or your own numbers)
        do
            local P = best.params;
            U.text(cx, cy + 6, HUD.muted, 'Enemy');
            local my_lv = 75;
            pcall(function() my_lv = AshitaCore:GetMemoryManager():GetPlayer():GetMainJobLevel() or 75; end);
            if P.plan_level then my_lv = P.plan_level; end
            local ex = enemy_lv_kind(wx, cy, bh, 'best');
            local est = best.enemy_estimate and best.enemy_estimate(P.enemy_lv or my_lv, P.enemy_kind) or nil;
            local manual = P.eva ~= nil or P.def ~= nil or P.vit ~= nil;
            if est then
                local SRC = { fight = ' (fight)', check = ' (/check)' };
                local t = ('EVA %s  DEF %s  VIT %s'):format(
                    P.eva and (P.eva .. '*') or (est.eva_from and (est.eva .. SRC[est.eva_from]) or ('~' .. est.eva)),
                    P.def and (P.def .. '*') or (est.def_from and (est.def .. SRC[est.def_from]) or ('~' .. est.def)),
                    P.vit and (P.vit .. '*') or ('~' .. est.vit));
                if est.lv > my_lv then
                    local dl = math.min(est.lv - my_lv, 38);
                    t = t .. ('   %d lv above: ACC -%d, pDIF -%.2f'):format(est.lv - my_lv, (est.lv - my_lv) * 4, dl * 3 / 64);
                end
                local r_ = best.states[mode].result;
                if r_ and r_.current and r_.current.hit then t = t .. ('   ->  hit %d%%%s'):format(math.floor(r_.current.hit * 100 + 0.5), (r_.ctx and r_.ctx.acc_estimated) and ' (ACC estimated from skill: /dpstp acc)' or ''); end
                U.text(ex, cy + 6, manual and HUD.warn or HUD.subtext, t);
                if U.mouse_over(ex, cy, U.text_w(t), bh) then
                    imgui.SetTooltip('Estimated from the enemy level (LandSandBoat monster formulas, mobutils.cpp):\n'
                        .. '  Evasion = level / evasion-rank base + AGI/2;  Defense = level / defense-rank base + 8 + VIT/2.\n'
                        .. '  VIT / AGI = family rank + main job grade + half the sub job grade (pick them on the next row).\n'
                        .. 'Normal = the family / job ranks (rank C when not picked). High defense / evasion = rank A for that side.\n'
                        .. '(/check) = clamped into what your /check of it said; (fight) = measured from your swings on it.\n'
                        .. 'Hit rate = 75% + 0.5% per point of your Accuracy over its Evasion (20-95%).\n'
                        .. 'Level correction (enemy above you): -4 Accuracy and -3/64 pDIF per level (pDIF max 38 levels).\n'
                        .. '* = your own number (/dpstp best eva|def|vit <n>); "auto" goes back to the estimate.\n'
                        .. 'Press Calculate after changing the enemy.');
                end
                if manual then
                    local bx_ = ex + U.text_w(t) + 12;
                    local clk = U.hit('##dpbest_enemy_auto', bx_, cy, U.text_w('Use estimate') + 16, bh);
                    U.text(bx_ + 8, cy + 6, HUD.accent2 or HUD.text, 'Use estimate');
                    if clk then P.eva, P.def, P.vit = nil, nil, nil; clear_results(); end
                end
            end
            cy = cy + bh + 4;

            -- the monster: which one (its /check and fight data), its family and jobs
            local E = best.dpenemy;
            if E ~= nil then
                local nm = P.enemy_name;
                local ex2 = wx;
                local function save_enemy() if best.enemy_save then pcall(best.enemy_save); end end
                styled_combo('##dpbest_enemy_mob', ex2, cy, Z(210), bh, nm or 'Generic monster', function()
                    if imgui.Selectable('Generic monster##em_0', nm == nil) then P.enemy_name = nil; clear_results(); end
                    local names, seen = {}, {};
                    for n in pairs(E.checked) do if not seen[n] then seen[n] = true; names[#names + 1] = n; end end
                    for n in pairs(E.fights) do if not seen[n] then seen[n] = true; names[#names + 1] = n; end end
                    table.sort(names);
                    if #names == 0 then imgui.TextDisabled('/check a monster or fight one: it shows up here.'); end
                    for _, n in ipairs(names) do
                        local rec, f = E.checked[n], E.fights[n];
                        local ex = {};
                        if rec and rec.lv then ex[#ex + 1] = 'Lv' .. rec.lv; end
                        if rec and rec.eva_v then ex[#ex + 1] = rec.eva_v .. ' eva / ' .. rec.def_v .. ' def'; end
                        if rec and rec.nm then ex[#ex + 1] = 'NM'; end
                        if f then ex[#ex + 1] = f.main.n .. ' swings'; end
                        if best.enemy_cal[n] then ex[#ex + 1] = 'calibrated'; end
                        local lbl = n .. (#ex > 0 and ('   (' .. table.concat(ex, ', ') .. ')') or '');
                        if imgui.Selectable(lbl .. '##em_' .. n, nm == n) then
                            P.enemy_name = n;
                            if rec and rec.lv then P.enemy_lv = (rec.lv ~= my_lv) and rec.lv or nil; end
                            clear_results();
                        end
                    end
                end);
                if U.mouse_over(ex2, cy, Z(210), bh) then
                    imgui.SetTooltip('Which monster. Monsters you /check (the reply is read, nothing is sent) or fight show up here,\n'
                        .. 'with what the /check said about its Evasion / Defense and the swings recorded on it.\n'
                        .. 'Family and jobs picked while a monster is chosen are remembered for that monster.');
                end
                ex2 = ex2 + Z(210) + 8;

                local fam, mj, sj = best.enemy_setup(nm);
                local function set_setup(f2, m2, s2)
                    if nm then
                        E.mob_settings[nm] = (f2 or m2 or s2) and { family = f2, mjob = m2, sjob = s2 } or nil;
                        save_enemy();
                    else
                        P.enemy_family, P.enemy_mjob, P.enemy_sjob = f2, m2, s2;
                    end
                    clear_results();
                end
                local fam_name = (fam and E.FAMILIES[fam] and E.FAMILIES[fam].server_name) or 'Any family';
                ui.fam_q = ui.fam_q or { '' };
                styled_combo('##dpbest_enemy_fam', ex2, cy, Z(170), bh, fam_name, function()
                    imgui.PushItemWidth(Z(150));
                    imgui.InputText('##dpbest_fam_q', ui.fam_q, 32);
                    imgui.PopItemWidth();
                    imgui.SameLine();
                    imgui.TextDisabled('search');
                    if imgui.Selectable('Any family (rank C)##ef_0', fam == nil) then set_setup(nil, mj, sj); end
                    local q = (ui.fam_q[1] or ''):lower();
                    local shown = 0;
                    for _, e in ipairs(E.FAMILY_LIST or {}) do
                        if q == '' or e.name:lower():find(q, 1, true) or e.eco:lower():find(q, 1, true) then
                            shown = shown + 1;
                            if shown > 80 then imgui.TextDisabled('... type to narrow the list'); break; end
                            local fd = E.FAMILIES[e.id];
                            local R = 'ABCDEFG';
                            local rk = function(v) return v and R:sub(v, v) or '?'; end
                            if imgui.Selectable(('%s  (%s)  def %s vit %s agi %s##ef_%d'):format(e.label, e.eco,
                                rk(fd.defense), rk(fd.stats and fd.stats.vit), rk(fd.stats and fd.stats.agi), e.id), fam == e.id) then
                                set_setup(e.id, mj, sj);
                            end
                        end
                    end
                end);
                if U.mouse_over(ex2, cy, Z(170), bh) then
                    imgui.SetTooltip('Monster family (CatsEyeXI sql/mob_family_system via VanaCore): its Defense rank and VIT / AGI ranks.');
                end
                ex2 = ex2 + Z(170) + 8;

                local JA = E.JOB_ABBR;
                styled_combo('##dpbest_enemy_mj', ex2, cy, Z(80), bh, mj and JA[mj] or 'Job ?', function()
                    if imgui.Selectable('Unknown##emj_0', mj == nil) then set_setup(fam, nil, nil); end
                    for j = 1, #JA do
                        if imgui.Selectable(JA[j] .. '##emj_' .. j, mj == j) then set_setup(fam, j, sj); end
                    end
                end);
                if U.mouse_over(ex2, cy, Z(80), bh) then
                    imgui.SetTooltip('The monster\'s main job: its VIT / AGI grades, and its Evasion rank (the better of\nits jobs\' evasion skill ranks).');
                end
                ex2 = ex2 + Z(80) + 4;
                styled_combo('##dpbest_enemy_sj', ex2, cy, Z(80), bh, sj and ('/' .. JA[sj]) or '/same', function()
                    if imgui.Selectable('Same as main##esj_0', sj == nil) then set_setup(fam, mj, nil); end
                    for j = 1, #JA do
                        if imgui.Selectable(JA[j] .. '##esj_' .. j, sj == j) then set_setup(fam, mj, j); end
                    end
                end);
                ex2 = ex2 + Z(80) + 12;

                -- calibrate from your last fight
                local lf = E.last_fight;
                local fr = lf and E.fights[lf] or nil;
                local btxt = fr and ('Calibrate from fight (%d swings)'):format(fr.main.n) or 'Calibrate (fight first)';
                local bw = U.text_w(btxt) + 20;
                local clk = U.hit('##dpbest_enemy_cal', ex2, cy, bw, bh);
                U.text(ex2 + 10, cy + 6, fr and (HUD.accent2 or HUD.text) or HUD.faint, btxt);
                if clk and fr then
                    local cal, why = best.calibrate_enemy(lf);
                    if cal then
                        local parts = { lf .. ':' };
                        if cal.hit then parts[#parts + 1] = ('hit %d%% of %d -> EVA %d +/- %d%s'):format(math.floor(cal.hit * 100 + 0.5), cal.n_main,
                            math.floor(cal.eva + 0.5), math.floor(cal.eva_se + 0.5), cal.eva_note and (' (' .. cal.eva_note .. ')') or ''); end
                        if cal.def then parts[#parts + 1] = (', avg hit %d -> DEF %d%s'):format(math.floor(cal.dmg_avg + 0.5), math.floor(cal.def + 0.5), cal.def_note or ''); end
                        if (cal.n_main or 0) < 30 then parts[#parts + 1] = '  (fewer than 30 swings: not used yet)'; end
                        if cal.warn then parts[#parts + 1] = '  ! ' .. cal.warn; end
                        parts[#parts + 1] = '  Press Calculate.';
                        ui.enemy_cal_msg = table.concat(parts, ' ');
                        P.enemy_name = lf;
                    else
                        ui.enemy_cal_msg = why;
                    end
                    clear_results();
                end
                if U.mouse_over(ex2, cy, bw, bh) then
                    imgui.SetTooltip('Measures the monster from your own melee swings on it (read from the combat packets, nothing sent):\n'
                        .. '  Evasion from your hit rate:  EVA = your ACC - level penalty - (hit% - 75%) x 200  (needs 30+ swings;\n'
                        .. '    at the 95% cap it is only an upper bound).\n'
                        .. '  Defense from your average non-critical main-hand hit (the pDIF model solved for DEF; needs 20+ hits).\n'
                        .. 'Uses the numbers Calculate found for the gear you wear now and the buffs ticked: fight in that\n'
                        .. 'gear, with those buffs. Parries, shadows, blocks and kicks are left out.'
                        .. (fr and ('\n\nLast fight: %s - main %d swings / %d hits / %d crits, off hand %d swings.'):format(
                            lf, fr.main.n, fr.main.hit, fr.main.crit, fr.off.n) or ''));
                end
                cy = cy + bh + 4;
                local notes = {};
                if est and est.family_name then notes[#notes + 1] = est.family_name; end
                local rec = nm and E.checked[nm] or nil;
                if rec and rec.eva_v then
                    notes[#notes + 1] = ('/check: Lv%s, %s evasion, %s defense (vs your ACC %s%s / ATT %s)'):format(tostring(rec.lv),
                        rec.eva_v, rec.def_v, tostring(rec.acc or '?'), rec.acc_est and ' est.' or '', tostring(rec.att or '?'));
                elseif rec and rec.nm then
                    notes[#notes + 1] = '/check: impossible to gauge (NM / battlefield): no hints';
                end
                for _, n in ipairs(est and est.notes or {}) do notes[#notes + 1] = n; end
                if ui.enemy_cal_msg then notes[#notes + 1] = ui.enemy_cal_msg; end
                if #notes > 0 then
                    local nt = table.concat(notes, '   |   ');
                    U.text(wx, cy + 2, HUD.faint, trunc(nt, math.max(200, cx + iw - wx)));
                    if U.mouse_over(wx, cy, U.text_w(nt), lh + 4) then imgui.SetTooltip(table.concat(notes, '\n')); end
                    cy = cy + lh + 8;
                end
            end

            -- you: where your Accuracy comes from, traits and merits the sets count
            local r_ = best.states[mode].result;
            local cx_ = r_ and r_.ctx or nil;
            U.text(cx, cy + 6, HUD.muted, 'You');
            local t = 'Press Calculate to read your character.';
            local tip = nil;
            if cx_ ~= nil then
                local ch = cx_.char or {};
                local ap = cx_.acc_parts or {};
                local JA = best.dpws and best.dpws.JOB_ABBR or {};
                local job = ('%s%s/%s%s'):format(JA[ch.mj or 0] or '?', ch.ml or '?', JA[ch.sj or 0] or '-', ch.sj and ch.sj > 0 and (ch.sl or '') or '');
                local acc_txt;
                if cx_.acc_estimated then
                    acc_txt = ('base ACC ~%d (skill %s -> %d, traits +%d, merits +%d%s; DEX & gear per set)'):format(
                        math.floor(cx_.bare.acc), tostring(ap.skill or '?'), ap.skill_acc or 0, ap.trait or 0, ap.merit or 0,
                        (ap.blu or 0) ~= 0 and (', blue spells +' .. ap.blu) or '');
                else
                    acc_txt = ('base ACC %d from /checkparam'):format(math.floor(cx_.bare.acc));
                end
                local extra = {};
                for _, k in ipairs({ 'da', 'ta', 'crit', 'store_tp' }) do
                    local v = cx_.always and cx_.always[k];
                    if v and v ~= 0 then
                        extra[#extra + 1] = ({ da = 'DA', ta = 'TA', crit = 'Crit', store_tp = 'STP' })[k] .. ' +' .. v .. (k == 'store_tp' and '' or '%');
                    end
                end
                t = ('%s   %s%s'):format(job, acc_txt, #extra > 0 and ('   traits/merits: ' .. table.concat(extra, ' ')) or '');

                local L = {};
                L[#L + 1] = ('%s  (traits and merits from CatsEyeXI\'s server data%s)'):format(job, ch.gamedata and '' or ': NOT FOUND - addons/vanacore/libs/gamedata');
                L[#L + 1] = '';
                L[#L + 1] = 'Accuracy (main hand), as the server builds it:';
                L[#L + 1] = ('  skill %s -> %d   (skill curve; skill merits are already in your skill)'):format(tostring(ap.skill or '?'), ap.skill_acc or 0);
                L[#L + 1] = ('  + traits %d   + merits %d   + blue spell Accuracy %d'):format(ap.trait or 0, ap.merit or 0, ap.blu or 0);
                if ap.other then L[#L + 1] = ('  + other %d   (what /checkparam shows beyond those: BLU spells, etc.)'):format(math.floor(ap.other)); end
                L[#L + 1] = '  + DEX x 0.75 + gear Accuracy, worked out for each set';
                if cx_.dual then
                    L[#L + 1] = ('Off hand: %s skill -> Accuracy %+d vs the main hand%s; Attack uses the off-hand skill and STR x 0.5.'):format(
                        (best.dpchar_names or {})[cx_.sub_skill or 0] or '?', cx_.sub_acc_delta or 0,
                        cx_.sub_from == 'checkparam' and ' (from /checkparam)' or ' (from your skills)');
                end
                L[#L + 1] = cx_.acc_estimated and '  (estimated - /dpstp acc reads the real number from the server)' or '  (base taken from /checkparam, so it matches the server)';
                L[#L + 1] = '';
                L[#L + 1] = 'Base stats (no gear, food or buffs):';
                local bs = {};
                for _, k in ipairs({ 'str', 'dex', 'vit', 'agi', 'int', 'mnd', 'chr' }) do
                    bs[#bs + 1] = ('%s %s'):format(k:upper(), tostring((ch.base or {})[k] or math.floor(cx_.bare[k] or 0)));
                end
                L[#L + 1] = '  ' .. table.concat(bs, '  ');
                local bst = {};
                for _, k in ipairs({ 'str', 'dex', 'vit', 'agi', 'int', 'mnd', 'chr', 'acc', 'atk' }) do
                    local v = (ch.blu_stats or {})[k];
                    if v and v ~= 0 then bst[#bst + 1] = ('%s%+d'):format(k:upper(), v); end
                end
                if #bst > 0 then L[#L + 1] = '  + from your set blue spells: ' .. table.concat(bst, ' '); end
                L[#L + 1] = '';
                L[#L + 1] = 'Traits counted:';
                if #(ch.trait_list or {}) == 0 then L[#L + 1] = '  none'; end
                for _, x in ipairs(ch.trait_list or {}) do
                    local src = (x.from == 'main' and 'main job') or (x.from == 'sub' and 'support job')
                        or ('blue magic, %d trait points'):format(x.points or 0);
                    L[#L + 1] = ('  %s +%d (%s)%s'):format(x.name, x.value, src,
                        (x.key == 'acc' or x.key == 'atk') and (cx_.acc_estimated and x.key == 'acc' and '' or '  - already in your ACC/ATT') or '');
                end
                if ch.blu_data == false then
                    L[#L + 1] = '  (BLU spell traits: the bludex addon\'s data folder was not found)';
                elseif ch.blu_spells then
                    L[#L + 1] = ('  (BLU: %d set spells read; Dual Wield / Store TP from them are counted elsewhere)'):format(ch.blu_spells);
                end
                L[#L + 1] = '';
                L[#L + 1] = ('Merits (%s):'):format(ch.merits_from and ('read from ' .. ch.merits_from) or 'not read yet - zone once');
                local ml = ch.all_merits or {};
                if #ml == 0 then L[#L + 1] = '  none known'; end
                local row = {};
                for _, m in ipairs(ml) do
                    row[#row + 1] = ('%s %d'):format(m.name, m.count);
                    if #row == 4 then L[#L + 1] = '  ' .. table.concat(row, ', '); row = {}; end
                end
                if #row > 0 then L[#L + 1] = '  ' .. table.concat(row, ', '); end
                if #(ch.merit_list or {}) > 0 then
                    local u = {};
                    for _, m in ipairs(ch.merit_list) do u[#u + 1] = ('%s +%d'):format(m.name, m.value); end
                    L[#L + 1] = '  counted: ' .. table.concat(u, ', ');
                end
                L[#L + 1] = '';
                L[#L + 1] = 'Skills:';
                local C = best.dpchar_names or {};
                local function skill_rows(ids)
                    local row2 = {};
                    for _, id in ipairs(ids) do
                        local v = (ch.skills or {})[id];
                        if v and v > 0 then
                            row2[#row2 + 1] = ('%s %d'):format(C[id] or ('#' .. id), v);
                            if #row2 == 5 then L[#L + 1] = '  ' .. table.concat(row2, ', '); row2 = {}; end
                        end
                    end
                    if #row2 > 0 then L[#L + 1] = '  ' .. table.concat(row2, ', '); end
                end
                skill_rows({ 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 25, 26, 27, 28, 29, 30, 31 });
                skill_rows({ 32, 33, 34, 35, 36, 37, 38, 39, 40, 41, 42, 43, 44, 45 });
                tip = table.concat(L, '\n');
            end
            U.text(wx, cy + 6, (cx_ and cx_.acc_estimated) and HUD.warn or HUD.subtext, t);
            if tip and U.mouse_over(wx, cy, U.text_w(t), bh) then imgui.SetTooltip(tip); end
            cy = cy + bh + 14;
        end
    end

    if st.error then
        U.text(cx, cy, HUD.bad, st.error);
        cy = cy + lh + 10;
    end
    if r == nil then
        local msg = 'Press Calculate to find the best set.';
        U.text(cx, cy, HUD.subtext, msg);
        cy = cy + lh + 6;
        U.text(cx, cy, HUD.faint, 'Tip: run /dpstp acc first so hit chance uses your real ACC.');
        if not is_ws then
            cy = cy + lh + 4;
            U.text(cx, cy, HUD.faint, 'Calculate the WS set first: the TP set then counts that set\'s weaponskill damage.');
        end
        ui.best_bottom = cy + lh;
        return;
    end

    -- summary tiles
    local cur, bst = r.current, r.best;
    local ctx = r.ctx;
    local gain = r.gain;
    local CM = ui.cmp[mode];
    local default_cmp = CM.a == 'current' and CM.b == 'mine_' .. mode;
    local cmpv = nil;
    local lab_a, lab_b = 'CURRENT', 'BEST';
    if not default_cmp then
        cmpv = compare_sets(mode);
        if cmpv.err then
            U.text(cx, cy, HUD.warn, cmpv.err .. (cmpv.err:find('calculated') and '  Press Calculate.' or ''));
            cy = cy + lh + 10;
            cmpv = nil;
        else
            cur, bst = cmpv.a, cmpv.b;
            local va, vb = is_ws and (cur.ws_dmg or cur.dps) or cur.dps, is_ws and (bst.ws_dmg or bst.dps) or bst.dps;
            gain = va > 0 and (vb / va - 1) * 100 or 0;
            lab_a, lab_b = view_short(CM.a), view_short(CM.b);
        end
    end
    local tiles;
    if is_ws then
        local ws = ctx.ws;
        tiles = {
            { lab_a .. ' WS', ('%.0f'):format(cur.ws_dmg), HUD.text },
            { lab_b .. ' WS', ('%.0f'):format(bst.ws_dmg), gain >= 0 and HUD.good or HUD.bad },
            { 'GAIN', ('%+.1f%%'):format(gain), gain > 0.05 and HUD.good or (gain < -0.05 and HUD.bad or HUD.faint) },
            { 'fTP', ws.r and ('%.2f all hits'):format(bst.ftp) or ('%.2f'):format(bst.ftp), HUD.tp or HUD.text },
            { 'HITS', ('%.1f'):format(bst.hits), HUD.text },
        };
    else
        tiles = {
            { lab_a .. ' DPS', ('%.0f'):format(cur.dps), HUD.text },
            { lab_b .. ' DPS', ('%.0f'):format(bst.dps), gain >= 0 and HUD.good or HUD.bad },
            { 'GAIN', ('%+.1f%%'):format(gain), gain > 0.05 and HUD.good or (gain < -0.05 and HUD.bad or HUD.faint) },
            { 'ATTACK ROUND', ('%.2fs > %.2fs'):format(cur.seconds, bst.seconds), HUD.text },
            { 'TP / ROUND', ('%.0f > %.0f'):format(cur.tp_round, bst.tp_round), HUD.tp },
        };
    end
    local gap = 10;
    local tw = (iw - gap * (#tiles - 1)) / #tiles;
    local th = lh * 2.2 + 14;
    for i, t in ipairs(tiles) do
        local tx = cx + (i - 1) * (tw + gap);
        U.card_bg(tx, cy, tw, th, nil);
        U.text(tx + 12, cy + 9, HUD.muted, t[1], 0.85);
        U.text(tx + 12, cy + 12 + lh, t[3], t[2], (#t[2] > 9) and 1.0 or 1.45);
    end
    cy = cy + th + 12;
    -- TP build: swings and time to 1000 TP (landed swings; a miss gives no TP)
    if not is_ws and cur.swings_1k ~= nil and bst.swings_1k ~= nil and bst.swings_1k_avg ~= nil and cur.swings_1k_avg ~= nil then
        -- base: every swing lands, one swing a hand a round. average: misses, Double /
        -- Triple / Quad Attack and multi-hit weapons included.
        local function pair(f, a, b) return (f .. ' > ' .. f):format(a or 0, b or 0); end
        local rows2 = {
            { 'TP per round', pair('%.0f', cur.base_tp_round, bst.base_tp_round), pair('%.0f', cur.tp_round, bst.tp_round),
                ('TP a swing: %.0f > %.0f'):format(cur.tp_hit or 0, bst.tp_hit or 0) },
            { 'Swings to 1000 TP', pair('%d', cur.swings_1k, bst.swings_1k), pair('%.1f', cur.swings_1k_avg, bst.swings_1k_avg),
                'Base: landed swings needed (a miss gives no TP).\nAverage: the swings you make, misses and extra swings included.' },
            { 'Swings to 1000 after WS', pair('%d', cur.swings_1k_ws, bst.swings_1k_ws), pair('%.1f', cur.swings_1k_ws_avg, bst.swings_1k_ws_avg),
                ('Starting from the TP the weaponskill gives back: %.0f > %.0f TP'):format(cur.ws_return or 0, bst.ws_return or 0) },
            { 'Time to 1000 TP', pair('%.1fs', cur.base_time_1k, bst.base_time_1k), pair('%.1fs', cur.time_1k, bst.time_1k),
                ('Rounds - base: %d > %d   average: %.1f > %.1f   (a round: %.2fs > %.2fs)'):format(cur.base_rounds_1k or 0, bst.base_rounds_1k or 0,
                    cur.rounds_1k or 0, bst.rounds_1k or 0, cur.seconds or 0, bst.seconds or 0) },
            { 'Time to 1000 after WS', pair('%.1fs', cur.base_time_1k_ws, bst.base_time_1k_ws), pair('%.1fs', cur.time_1k_ws, bst.time_1k_ws),
                ('Rounds - base: %d > %d   average: %.1f > %.1f'):format(cur.base_rounds_1k_ws or 0, bst.base_rounds_1k_ws or 0,
                    cur.rounds_1k_ws or 0, bst.rounds_1k_ws or 0) },
        };
        local rh2 = lh + 6;
        local ch = rh2 * (#rows2 + 1) + lh + 22;
        U.card_bg(cx, cy, iw, ch, nil);
        local c1, c2, c3 = cx + 14, cx + iw * 0.34, cx + iw * 0.64;
        local yy = cy + 8;
        U.text(c1, yy, HUD.muted, ('TP BUILD  (%s > %s)'):format(lab_a:lower(), lab_b:lower()), 0.85);
        U.text(c2, yy, HUD.muted, 'BASE', 0.85);
        U.text(c3, yy, HUD.muted, 'AVERAGE', 0.85);
        if U.mouse_over(c2, yy, c3 - c2, lh) then imgui.SetTooltip('Every swing lands, one swing per hand a round, no extra swings.'); end
        if U.mouse_over(c3, yy, cx + iw - c3, lh) then imgui.SetTooltip('Your hit rate, and any Double / Triple / Quad Attack and multi-hit weapon swings.'); end
        yy = yy + rh2;
        for _, rw in ipairs(rows2) do
            U.text(c1, yy, HUD.subtext, rw[1]);
            U.text(c2, yy, HUD.text, rw[2]);
            U.text(c3, yy, HUD.tp or HUD.text, rw[3]);
            if U.mouse_over(cx, yy - 2, iw, rh2) then imgui.SetTooltip(rw[4]); end
            yy = yy + rh2;
        end
        U.text(c1, yy + 2, HUD.faint, 'Average includes misses and any Double / Triple / Quad Attack and multi-hit swings. Base: every swing lands, one swing per hand.', 0.8);
        cy = cy + ch + 12;
        cy = draw_tp_chart(r, cx, cy, iw);
    end

    -- slot table
    local rh = lh + 5;
    local colw = (iw - 60) / 2;
    local x_from, x_to = cx + 70, cx + 70 + colw + 44;
    U.text(cx + 10, cy, HUD.muted, 'SLOT', 0.85);
    U.text(x_from, cy, HUD.muted, cmpv and trunc(view_label(CM.a):upper(), colw) or 'WEARING', 0.85);
    U.text(x_to, cy, HUD.muted, cmpv and trunc(view_label(CM.b):upper(), colw) or 'BEST', 0.85);
    cy = cy + lh + 6;
    local by = {};
    local order = BEST_ORDER;
    if cmpv then
        order = {};
        local fa, fb = cmpv.fa, cmpv.fb;
        -- weapons first when the two sets hold different ones
        for _, s_ in ipairs({ 0, 1, 2 }) do
            local ia, ib = fa[s_] and fa[s_].id, fb[s_] and fb[s_].id;
            if ia ~= ib then order[#order + 1] = s_; end
        end
        for _, s_ in ipairs(BEST_ORDER) do order[#order + 1] = s_; end
        for _, s_ in ipairs(order) do
            local A, B = fa[s_], fb[s_];
            local idA, idB = A and A.id, B and B.id;
            by[s_] = { slot = s_, from = A and A.st and A or (A and { name = A.name, st = {} }) or nil,
                to = B and B.st and B or (B and { name = B.name, st = {} }) or nil, changed = idA ~= idB };
        end
    else
        for _, ch in ipairs(r.changes) do by[ch.slot] = ch; end
    end
    for i, slot in ipairs(order) do
        local ch = by[slot];
        if ch ~= nil then
            local ry = cy + (i - 1) * rh;
            if ch.changed then
                dl:AddRectFilled({ cx, ry - 2 }, { cx + iw, ry + rh - 4 }, U.col(HUD.good, 0.07), 4);
            end
            U.text(cx + 10, ry, HUD.muted, SLOT[slot].label);
            U.text(x_from, ry, ch.changed and HUD.subtext or HUD.text, trunc(ch.from and ch.from.name or '(empty)', colw));
            if ch.changed then
                U.text(x_from + colw + 14, ry, HUD.good, '>');
                U.text(x_to, ry, HUD.good, trunc(ch.to and ch.to.name or '(empty)', colw));
            else
                U.text(x_to, ry, HUD.faint, 'keep');
            end
            if U.mouse_over(cx, ry - 2, iw, rh - 2) then
                local tip = {};
                local function stats_line(label, it)
                    if it == nil then return; end
                    local p = {};
                    for _, k in ipairs(STAT_KEYS) do
                        if (it.st[k] or 0) ~= 0 then p[#p + 1] = ('%s %+d'):format((k:gsub('_', ' ')), it.st[k]); end
                    end
                    tip[#tip + 1] = ('%s: %s\n    %s'):format(label, it.name, #p > 0 and table.concat(p, ', ') or 'no relevant stats');
                end
                stats_line(cmpv and view_label(CM.a) or 'Wearing', ch.from);
                if ch.changed then stats_line(cmpv and view_label(CM.b) or 'Best', ch.to); end
                if #tip > 0 then imgui.SetTooltip(table.concat(tip, '\n')); end
            end
        end
    end
    cy = cy + #order * rh + 8;

    -- the numbers behind the best set. Values start after the widest label.
    local rows = {};
    if is_ws then
        local ws = ctx.ws;
        local mods = {};
        for k, v in pairs(ws.s or {}) do mods[#mods + 1] = ('%d%% %s'):format(math.floor(v * 100 + 0.5), k:upper()); end
        table.sort(mods);
        local function wsc_txt(e)
            local parts = {};
            for k in pairs(ws.s or {}) do parts[#parts + 1] = ('%s %d'):format(k:upper(), e.stats[k] or 0); end
            table.sort(parts);
            return ('%.0f  (%s)'):format(e.wsc, table.concat(parts, ', '));
        end
        rows[#rows + 1] = { 'Stat bonus (WSC)', wsc_txt(cur), wsc_txt(bst) };
        if bst.physical then
            rows[#rows + 1] = { 'WS attack', ('%.0f'):format(cur.atk), ('%.0f'):format(bst.atk) };
            rows[#rows + 1] = { 'Hit chance', ('%.0f%%'):format(cur.hit * 100), ('%.0f%%'):format(bst.hit * 100) };
            if cur.hit_sub and bst.hit_sub then rows[#rows + 1] = { 'Hit chance (off hand)', ('%.0f%%'):format(cur.hit_sub * 100), ('%.0f%%'):format(bst.hit_sub * 100) }; end
            if ws.crit then rows[#rows + 1] = { 'Crit chance', ('%.0f%%'):format(cur.crit * 100), ('%.0f%%'):format(bst.crit * 100) }; end
        end
        rows[#rows + 1] = { 'WS damage %', ('%+d%%'):format(cur.wsd), ('%+d%%'):format(bst.wsd) };
        local notes = { ('%s: %s, %s%s'):format(ctx.ws_name, ctx.weapon_type or '?', table.concat(mods, ' / '),
            ws.a and ws.a ~= 1 and (', attack x' .. ws.a) or '') };
        if ws.ae then notes[#notes + 1] = ('Aeonic: x%.2f at %d TP'):format(bst.aeonic, ctx.ws_tp); end
        if ws.r then notes[#notes + 1] = 'fTP carries to every hit'; end
        if ws.c == 'H' then notes[#notes + 1] = 'hybrid: only the physical part is modelled'; end
        if ws.c == 'M' then notes[#notes + 1] = 'magical: stats + WSD only (Magic Attack not modelled)'; end
        if ws.c == 'N' or ws.c == 'B' then notes[#notes + 1] = 'this WS does no stat-based damage'; end
        rows.note = table.concat(notes, '  \194\183  ');
    else
        local function dwtxt(e) return ctx.dual and ('%d%% (needs %d%%)'):format(e.dw, e.required_dw) or 'single wield'; end
        rows[#rows + 1] = { 'Dual Wield', dwtxt(cur), dwtxt(bst) };
        rows[#rows + 1] = { 'Haste', ('%.1f%%'):format(cur.total_haste), ('%.1f%%'):format(bst.total_haste) };
        rows[#rows + 1] = { 'Store TP', tostring(cur.stp), tostring(bst.stp) };
        rows[#rows + 1] = { 'Hit chance', ('%.0f%%'):format(cur.hit * 100), ('%.0f%%'):format(bst.hit * 100) };
        if cur.hit_sub and bst.hit_sub then
            rows[#rows + 1] = { 'Hit chance (off hand)', ('%.0f%%  (ACC %d)'):format(cur.hit_sub * 100, cur.acc_sub or 0), ('%.0f%%  (ACC %d)'):format(bst.hit_sub * 100, bst.acc_sub or 0) };
        end
        rows[#rows + 1] = { 'Weaponskill every', ('%d rounds'):format(cur.rounds), ('%d rounds'):format(bst.rounds) };
        -- where the damage comes from: one WS cycle = the rounds of white damage + the WS
        local function split(e)
            local wsd = (e.cycle or 0) > 0 and (e.ws_dmg or 0) / e.cycle or 0;
            local sh = (e.dps or 0) > 0 and wsd / e.dps or 0;
            return ('WS %.0f%% (%.1f)  melee %.0f%% (%.1f)'):format(sh * 100, wsd, (1 - sh) * 100, (e.dps or 0) - wsd);
        end
        rows[#rows + 1] = { 'Damage from', split(cur), split(bst) };
        if ctx.ws_fixed then
            rows.note = ('WS: %s at %d TP, %.0f damage (from your %s).'):format(ctx.ws_name, ctx.ws_tp, ctx.ws_fixed, ctx.ws_fixed_from or 'gear');
        else
            rows.note = ('WS: generic %g hits at fTP %g (no CatsEyeXI data for this weapon).'):format(P.ws_hits, P.ws_ftp);
        end
    end
    if best.dpfood then
        local F = best.dpfood;
        table.insert(rows, 1, { 'Food', food_text(F, ctx.cur_food_id, ctx.race), food_text(F, ctx.food_id, ctx.race) });
    end
    local label_w = 0;
    for _, rw in ipairs(rows) do label_w = math.max(label_w, U.text_w(rw[1])); end
    local x_val = math.max(x_from, cx + 10 + label_w + 18);
    for _, rw in ipairs(rows) do
        U.text(cx + 10, cy, HUD.muted, rw[1]);
        U.text(x_val, cy, HUD.text, trunc(rw[2], x_to - x_val - 10));
        U.text(x_to, cy, HUD.text, trunc(rw[3], cx + iw - x_to));
        cy = cy + lh + 4;
    end
    -- Monte Carlo check (dpsim.lua): the same two sets, simulated swing by swing
    local sim = (cmpv == nil) and r.sim or nil;   -- the simulation is current vs best only
    if sim ~= nil then
        cy = cy + 6;
        dl:AddRectFilled({ cx, cy - 3 }, { cx + iw, cy - 2 }, U.col(VC.line, 0.5));
        U.text(cx + 10, cy + 2, HUD.accent or VC.accent, 'SIMULATED', 0.85);
        local sx = cx + 10 + U.text_w('SIMULATED') * 0.85 + 12;
        -- how long it runs: click to change (re-runs the simulation)
        do
            local kind = is_ws and 'ws' or 'tp';
            local cur_n = is_ws and best.params.sim_ws or best.params.sim_minutes;
            local lbl = is_ws and (cur_n .. ' WS') or (cur_n .. ' min');
            local bw_ = U.text_w(lbl) * 0.85 + 16;
            local pid = '##dpbest_simlen_' .. kind;
            local clk_, hov_ = U.hit(pid .. '_btn', sx - 4, cy - 1, bw_, lh + 4);
            dl:AddRectFilled({ sx - 4, cy - 1 }, { sx - 4 + bw_, cy + lh + 3 }, U.col(VC.accent, hov_ and 0.28 or 0.12), 6);
            U.text(sx + 4, cy + 2, hov_ and HUD.text or HUD.subtext, lbl, 0.85);
            if hov_ then
                imgui.SetTooltip(is_ws and 'How many weaponskills each set rolls (click: change, re-runs the simulation).'
                    or 'How many minutes of fighting each set is simulated for (click: change, re-runs the simulation).');
            end
            if clk_ then imgui.OpenPopup(pid); end
            local picked = is_ws and sim_len_popup(pid, cur_n, SIM_WS_COUNTS, 'WS', best.SIM_LIMITS.ws[1], best.SIM_LIMITS.ws[2], sx - 4, cy + lh + 6)
                or sim_len_popup(pid, cur_n, SIM_MINUTES, 'min', best.SIM_LIMITS.tp[1], best.SIM_LIMITS.tp[2], sx - 4, cy + lh + 6);
            if picked ~= nil and picked ~= cur_n then best.set_sim_length(kind, picked); end
            sx = sx + bw_ + 8;
        end
        local l1, l2, tip;
        if sim.error then
            l1 = 'Simulation failed: ' .. sim.error;
        elseif is_ws then
            l1 = ('Now %.0f (10-90%%: %.0f-%.0f)  >  best %.0f (%.0f-%.0f)  \194\183  best wins %.0f%%'):format(
                sim.cur.mean, sim.cur.p10, sim.cur.p90, sim.best.mean, sim.best.p10, sim.best.p90, sim.win * 100);
            l2 = ('Median %.0f > %.0f  \194\183  no damage at all: %.1f%% > %.1f%%'):format(
                sim.cur.p50, sim.best.p50, sim.cur.zero_pct, sim.best.zero_pct);
            tip = 'Each weaponskill rolled hit by hit: hit chance, crits, Double/Triple/Quad Attack,\n'
                .. 'and LandSandBoat\'s pDIF (random range, the 1.00 "spike", the 1.00-1.05 melee factor).\n'
                .. '10-90%: 8 in 10 weaponskills land between these numbers.\n'
                .. 'Best wins: how often the best set\'s weaponskill beats the current one (same rolls for both).';
        else
            l1 = ('Now %.1f DPS (10-90%%: %.1f-%.1f)  >  best %.1f (%.1f-%.1f)  \194\183  best wins %.0f%% of minutes'):format(
                sim.cur.mean, sim.cur.p10, sim.cur.p90, sim.best.mean, sim.best.p10, sim.best.p90, sim.win * 100);
            -- the most common rounds-per-weaponskill counts for the best set
            local top = {};
            for _, x in ipairs(sim.best.rounds) do top[#top + 1] = x; end
            table.sort(top, function(a, b) return a.pct > b.pct; end);
            local keep = {};
            for i = 1, math.min(5, #top) do keep[i] = top[i]; end
            table.sort(keep, function(a, b) return a.rounds < b.rounds; end);
            local parts = {};
            for _, x in ipairs(keep) do parts[#parts + 1] = ('%d: %.0f%%'):format(x.rounds, x.pct); end
            l2 = ('Rounds per WS (best set) %s  (averages say %d)  \194\183  TP at WS %.0f  \194\183  TP after WS %.0f  \194\183  %.2f WS/min'):format(
                table.concat(parts, '  '), bst.rounds, sim.best.avg_ws_tp, sim.best.avg_ws_return or 0, sim.best.ws_per_min);
            if sim.cur.ws_share and sim.best.ws_share then
                l1 = l1 .. ('  \194\183  damage from WS: now %.0f%% > best %.0f%% (rest melee)'):format(sim.cur.ws_share * 100, sim.best.ws_share * 100);
            end
            tip = 'One long fight, cut into one-minute windows. Every round is rolled: hits, crits,\n'
                .. 'Double/Triple/Quad Attack, TP per landed hit, and a weaponskill as soon as you reach\n'
                .. ('%d TP (rolled the same way). pDIF follows LandSandBoat (random range, 1.00 spike, 1.00-1.05).\n'):format(ctx.ws_tp or 1000)
                .. 'TP after WS: the WS uses all your TP, then gives some back for its landed hits\n'
                .. '(first hit and off-hand: a full hit of TP; other hits: 10 TP x Store TP; all missed: 0).\n'
                .. '10-90%: 8 in 10 minutes fall between these numbers.\n'
                .. 'Best wins: share of minutes where the best set out-damaged the current one (same rolls).';
        end
        -- job abilities used on cooldown: which ones the simulation switches on and off
        local jag = r.best and r.best.sim and r.best.sim.ja and r.best.sim.ja.groups or nil;
        if tip and jag then
            local parts = {};
            for _, g in ipairs(jag) do
                parts[#parts + 1] = ('%s (%d:%02d every %d:%02d, up %.0f%%)'):format(table.concat(g.names or {}, ' + '),
                    math.floor(g.dur / 60), g.dur % 60, math.floor(g.recast / 60), g.recast % 60, (g.u or 0) * 100);
            end
            tip = tip .. '\nUsed on cooldown from the start of the fight: ' .. table.concat(parts, ', ') .. ' (LSB timings).';
        end
        U.text(sx, cy + 2, sim.error and HUD.warn or HUD.text, trunc(l1, cx + iw - sx));
        cy = cy + lh + 4;
        if l2 then
            U.text(sx, cy, HUD.subtext, trunc(l2, cx + iw - sx));
            cy = cy + lh + 4;
        end
        if tip and U.mouse_over(cx, cy - (lh + 4) * 2 - 2, iw, (lh + 4) * 2) then imgui.SetTooltip(tip); end
    end
    -- enemy uncertainty: does the best set hold up if the enemy is not what you set?
    local rb = r.robust;
    if rb ~= nil and rb.scen ~= nil then
        cy = cy + 6;
        dl:AddRectFilled({ cx, cy - 3 }, { cx + iw, cy - 2 }, U.col(VC.line, 0.5));
        U.text(cx + 10, cy + 2, HUD.accent or VC.accent, 'ENEMY CHECK', 0.85);
        local rx = cx + 10 + U.text_w('ENEMY CHECK') * 0.85 + 12;
        local bs = rb.sets[1];
        local wi = 1;
        for i = 2, #rb.scen do if bs.rel[i] < bs.rel[wi] then wi = i; end end
        local line, col;
        if rb.safe == 1 then
            line = ('Holds up: within %.0f%% of the best possible set in every case tried (closest call: %s).'):format(
                bs.worst * 100, rb.scen[wi].n);
            col = HUD.good or HUD.text;
        else
            local sp = rb.sets[rb.safe];
            local sw = {};
            for _, d in ipairs(rb.diff) do
                sw[#sw + 1] = (best.SLOT_NAME[d.slot] or '?') .. ' ' .. (d.to and d.to.name or 'nothing');
            end
            line = ('Safe pick: %s  (%+.1f%% if the enemy is as set; worst case %.0f%% of the best vs %.0f%% for the set above)'):format(
                table.concat(sw, ', '), (sp.rel[1] - 1) * 100, sp.worst * 100, bs.worst * 100);
            col = HUD.warn;
        end
        U.text(rx, cy + 2, col, trunc(line, cx + iw - rx));
        if U.mouse_over(cx, cy, iw, lh + 4) then
            local unit = is_ws and 'dmg' or 'DPS';
            local t = { 'The enemy is an estimate. Each case below gets its own best set; every set is scored in',
                'every case (% of that case\'s best). The safe pick has the least bad worst case.', '' };
            local hdr = ('%-26s'):format('');
            for _, sc in ipairs(rb.scen) do hdr = hdr .. ('%-17s'):format(sc.n); end
            t[#t + 1] = hdr;
            local row = ('%-26s'):format('best possible (' .. unit .. ')');
            for _, sc in ipairs(rb.scen) do row = row .. ('%-17s'):format(('%.0f'):format(sc.top)); end
            t[#t + 1] = row;
            for j, st in ipairs(rb.sets) do
                row = ('%-26s'):format((j == rb.safe and '* ' or '  ') .. st.n);
                for i = 1, #rb.scen do row = row .. ('%-17s'):format(('%.1f%%'):format(st.rel[i] * 100)); end
                t[#t + 1] = row;
            end
            t[#t + 1] = '';
            t[#t + 1] = '/check bounds and fight calibration carry over to every case. Turn off: /dpstp best robust off';
            imgui.SetTooltip(table.concat(t, NL));
        end
        cy = cy + lh + 4;
    elseif rb ~= nil and rb.error then
        cy = cy + 6;
        U.text(cx + 10, cy + 2, HUD.warn, 'Enemy check failed: ' .. tostring(rb.error));
        cy = cy + lh + 4;
    end
    -- gear you don't have, other weapons and every slot's alternatives: the Upgrades tab
    if r.upgrades ~= nil or r.weapons ~= nil then
        cy = cy + 6;
        dl:AddRectFilled({ cx, cy - 3 }, { cx + iw, cy - 2 }, U.col(VC.line, 0.5));
        U.text(cx + 10, cy + 2, HUD.accent or VC.accent, 'UPGRADES', 0.85);
        local ux = cx + 10 + U.text_w('UPGRADES') * 0.85 + 12;
        local up = r.upgrades;
        local t = 'Upgrades, other weapons and 5 picks for every slot are on the Upgrades tab (click).';
        if up ~= nil and up.error == nil and up.bis ~= nil and #(up.singles or {}) > 0 then
            t = ('Best in slot with everything: %+.1f%%  \194\183  upgrades, weapons and 5 picks per slot on the Upgrades tab (click).'):format(up.bis.pct);
        end
        local clk, hov = U.hit('##dpbest_to_up_' .. mode, ux, cy, iw - (ux - cx), lh + 4);
        U.text(ux, cy + 2, hov and HUD.text or HUD.subtext, trunc(t, cx + iw - ux));
        if clk then ui.tab = 'upgrades'; ui.up_mode = mode; end
        cy = cy + lh + 4;
    end
    cy = cy + 4;
    U.text(cx + 10, cy, HUD.faint, trunc(rows.note, iw - 10));
    cy = cy + lh + 2;
    local en = ctx.enemy;
    U.text(cx + 10, cy, HUD.faint, ('Enemy%s: EVA %d / DEF %d (Enemy row above).%s'):format(
        en and (' Lv%d'):format(en.lv) or '', ctx.eva, ctx.def, ctx.acc_known and '' or '  ACC estimated from your skill - run /dpstp acc for the real number.'));
    ui.best_bottom = cy + lh;
end

-- The Best tabs draw at fixed screen positions, so they scroll by hand: a child
-- window clips them and owns the mouse wheel, the body is drawn shifted up by its
-- scroll, and a Dummy as tall as the body tells ImGui how far it can scroll.
local function draw_best_scrolled(c, x, y, w, h, mode, fn)
    imgui.SetCursorScreenPos({ x, y });
    imgui.BeginChild('##dpbest_scroll_' .. mode, { w, h }, false);
    child_font();
    local sy = tonumber(imgui.GetScrollY()) or 0;
    local over = U.mouse_over;
    -- rows scrolled out of view must not show tooltips over the header
    U.mouse_over = function(mx, my, mw, mh)
        local ok, px, py = pcall(imgui.GetMousePos);
        if not ok or type(py) ~= 'number' or py < y or py > y + h then return false; end
        return over(mx, my, mw, mh);
    end
    ui.best_bottom = nil;
    local ok, err = pcall(fn or draw_best, c, x, y - sy, w - 14, h, mode);
    U.mouse_over = over;
    if not ok then U.text(x + 24, y + 18, U.HUD.bad, 'Tab error: ' .. tostring(err)); end
    local body = math.max(1, (ui.best_bottom or (y - sy)) - (y - sy) + 24);
    imgui.SetCursorScreenPos({ x, y - sy });
    imgui.Dummy({ 1, body });
    imgui.EndChild();
end

-- UPGRADES / WEAPONS sections (gear you don't have, the upgrade path, other weapons).
local function draw_upgrade_sections(r, is_ws, cx, cy, iw)
    local dl = DL();
    local HUD, VC = U.HUD, U.VC;
    local lh = U.line_h();
    -- gear you don't have (dpgeardb.lua): best single swaps, and the best-in-slot set
    local up = r.upgrades;
    if up ~= nil then
        cy = cy + 6;
        dl:AddRectFilled({ cx, cy - 3 }, { cx + iw, cy - 2 }, U.col(VC.line, 0.5));
        U.text(cx + 10, cy + 2, HUD.accent or VC.accent, 'UPGRADES', 0.85);
        local ux = cx + 10 + U.text_w('UPGRADES') * 0.85 + 12;
        local unit = is_ws and 'dmg' or 'DPS';
        local head;
        if up.error then
            head = 'Upgrade search failed: ' .. up.error;
        elseif #up.singles == 0 then
            head = ('Nothing in the gear list (%d items) beats this set.'):format(up.db_count or 0);
        else
            head = ('Best in slot with everything: %.0f %s (%+.1f%%), %d piece%s you don\'t have  \194\183  mode %s'):format(
                up.bis.dps, unit, up.bis.pct, #up.bis.missing, #up.bis.missing == 1 and '' or 's', best.params.gear_mode);
        end
        U.text(ux, cy + 2, up.error and HUD.warn or HUD.text, trunc(head, cx + iw - ux));
        if not up.error and U.mouse_over(cx, cy, iw, lh + 4) and #up.bis.missing > 0 then
            local t = { 'Best-in-slot set, pieces you don\'t have:' };
            for _, m in ipairs(up.bis.missing) do
                t[#t + 1] = ('  %s: %s - %s'):format(best.SLOT_NAME[m.slot] or '?', m.item.name, best.upgrade_where(m.item.db));
            end
            t[#t + 1] = '';
            t[#t + 1] = 'Gear list: CatsEyeXI custom / modified gear from the bg-wiki CatsEyeXI pages (fully augmented),';
            t[#t + 1] = 'plus every item your game client knows that you can wear (retail stats).';
            t[#t + 1] = '/dpstp best mode ace|cw|wew|any  limits it to what your game mode can get.';
            imgui.SetTooltip(table.concat(t, '\n'));
        end
        cy = cy + lh + 4;
        for _, u in ipairs(up.singles or {}) do
            local line = best.describe_upgrade(u);
            U.text(ux, cy, HUD.subtext, trunc(line, cx + iw - ux));
            if U.mouse_over(ux, cy - 1, iw - (ux - cx), lh + 2) then
                local d = u.item.db;
                local parts = {};
                for _, k in ipairs(best.KEYS) do
                    local v = d.st[k] or 0;
                    if v ~= 0 then parts[#parts + 1] = ('%s %+d'):format(k, v); end
                end
                imgui.SetTooltip(('%s (Lv.%d)\n%s\n\n%s'):format(u.item.name, d.level or 0,
                    table.concat(parts, '  '), best.upgrade_where(d)));
            end
            cy = cy + lh + 2;
        end
        -- the upgrade path: in order, each on top of the ones before, with the running total
        if up.plan and #up.plan > 0 then
            cy = cy + 4;
            U.text(ux, cy, HUD.muted, 'Upgrade path (each on top of the ones before):');
            if U.mouse_over(ux, cy - 1, iw - (ux - cx), lh + 2) then
                imgui.SetTooltip('Get these in this order: each step is the biggest gain on top of the steps before it,'
                    .. NL .. 'with the rest of the set re-picked around it (so two pieces that work together, or a piece'
                    .. NL .. 'that frees another slot, show their real worth). Total = the whole path so far.'
                    .. NL .. 'Difficulty is a guess from where the item comes from (bg-wiki CatsEyeXI pages).'
                    .. NL .. '"yours, once fully augmented" = you have it; augmenting it is the upgrade.');
            end
            cy = cy + lh + 2;
            local DC = { [0] = HUD.good, [1] = HUD.good, [2] = HUD.text, [3] = HUD.warn, [4] = HUD.bad or HUD.warn };
            for i, st in ipairs(up.plan) do
                local sl = (best.SLOT_NAME[st.slot] or '?'):gsub(' %d$', '');
                local also = '';
                if st.also and #st.also > 0 then
                    local n = {};
                    for _, s2 in ipairs(st.also) do n[#n + 1] = best.SLOT_NAME[s2] or '?'; end
                    also = '  (re-pick ' .. table.concat(n, ', ') .. ')';
                end
                local line = ('%d. %s: %s  %+.1f%%  -> total %+.1f%%  [%s]%s'):format(i, sl, st.item.name, st.pct, st.total_pct,
                    st.diff_word or '?', also);
                U.text(ux, cy, DC[st.diff or 2] or HUD.subtext, trunc(line, cx + iw - ux));
                if U.mouse_over(ux, cy - 1, iw - (ux - cx), lh + 2) then
                    local d = st.item.db or {};
                    local parts = {};
                    for _, k in ipairs(best.KEYS) do
                        local v = (d.st or {})[k] or 0;
                        if v ~= 0 then parts[#parts + 1] = ('%s %+d'):format(k, v); end
                    end
                    imgui.SetTooltip(('%s (Lv.%d)'):format(st.item.name, d.level or 0) .. NL .. table.concat(parts, '  ')
                        .. NL .. NL .. best.upgrade_where(d)
                        .. NL .. ('%.1f %s after this step (%+.1f).'):format(st.total, unit, st.gain));
                end
                cy = cy + lh + 2;
            end
        end
    end
    -- other weapons (yours and the gear list's), each with its own WS
    local wp = r.weapons;
    if wp ~= nil then
        cy = cy + 6;
        dl:AddRectFilled({ cx, cy - 3 }, { cx + iw, cy - 2 }, U.col(VC.line, 0.5));
        U.text(cx + 10, cy + 2, HUD.accent or VC.accent, 'WEAPONS', 0.85);
        local wx = cx + 10 + math.max(U.text_w('WEAPONS'), U.text_w('UPGRADES')) * 0.85 + 12;
        local unit = is_ws and 'dmg' or 'DPS';
        local head;
        if wp.error then
            head = 'Weapon search failed: ' .. wp.error;
        else
            head = ('Now: %s (%s) %.0f %s, %d other weapon%s tried'):format(wp.cur.name, wp.cur.ws or 'no WS', wp.base, unit,
                wp.count, wp.count == 1 and '' or 's');
            if wp.bis then
                head = head .. ('  \194\183  best in slot with weapon: %s %+.1f%%, %d piece%s you don\'t have'):format(
                    wp.bis.item and wp.bis.item.name or 'yours', wp.bis.pct, #wp.bis.missing, #wp.bis.missing == 1 and '' or 's');
            elseif #wp.list == 0 then
                head = head .. ' - none beats it.';
            end
        end
        U.text(wx, cy + 2, wp.error and HUD.warn or HUD.text, trunc(head, cx + iw - wx));
        if not wp.error and U.mouse_over(cx, cy, iw, lh + 4) then
            local t = {
                'Each weapon is scored with its own damage, delay, your combat skill for that weapon type',
                'and its weaponskill (your chosen WS if it can use it, else its hardest-hitting one),',
                'wearing the best armour set above. Two-handed / hand-to-hand weapons take no off hand;',
                'a one-handed weapon keeps your current off hand. Not counted for other weapons:',
                '"occasionally attacks N times", WS bonuses from the weapon, its Martial Arts / delay %.',
            };
            if wp.bis then
                t[#t + 1] = '';
                t[#t + 1] = ('Best in slot with weapons (%s, %s):'):format(wp.bis.item and wp.bis.item.name or 'your weapon', wp.bis.ws or 'no WS');
                if wp.bis.item and wp.bis.item.db then t[#t + 1] = '  Main: ' .. wp.bis.item.name .. ' - ' .. best.weapon_where(wp.bis.item); end
                for _, m in ipairs(wp.bis.missing) do
                    t[#t + 1] = ('  %s: %s - %s'):format(best.SLOT_NAME[m.slot] or '?', m.item.name, best.upgrade_where(m.item.db));
                end
            end
            imgui.SetTooltip(table.concat(t, '\n'));
        end
        cy = cy + lh + 4;
        local lines = {};
        for i = 1, math.min(#(wp.list or {}), 3) do lines[#lines + 1] = { s = wp.list[i], hand = 'Main' }; end
        if wp.owned_best and wp.owned_best.item.db == nil then
            local shown = false;
            for _, l in ipairs(lines) do if l.s == wp.owned_best then shown = true; end end
            if not shown then lines[#lines + 1] = { s = wp.owned_best, hand = 'Yours' }; end
        end
        for i = 1, math.min(#(wp.subs or {}), 2) do lines[#lines + 1] = { s = wp.subs[i], hand = 'Off hand' }; end
        for _, l in ipairs(lines) do
            U.text(wx, cy, HUD.subtext, trunc(best.describe_weapon(l.s, l.hand), cx + iw - wx));
            if U.mouse_over(wx, cy - 1, iw - (wx - cx), lh + 2) then
                local it = l.s.item;
                local parts = {};
                for _, k in ipairs(best.KEYS) do
                    local v = it.st and it.st[k] or 0;
                    if v ~= 0 then parts[#parts + 1] = ('%s %+d'):format(k, v); end
                end
                imgui.SetTooltip(('%s  DMG %d  Delay %d  (%s)\n%s\n\n%s'):format(it.name, it.w.damage or 0, it.w.delay or 0,
                    best.SKILL_NAME[it.w.skill] or '?', table.concat(parts, '  '), best.weapon_where(it)));
            end
            cy = cy + lh + 2;
        end
    end
    return cy;
end

---------------------------------------------------------------------------- upgrades tab
-- For each slot: the best set's item and the top 5 others (yours and the gear
-- list's), each swapped alone into the best set; plus the sections above.
local UP_DC = nil;
---------------------------------------------------------------------------- Simulate tab
-- Up to 5 configurations side by side, each with its own buffs, food, weaponskill,
-- TP set, WS set and enemy (content preset or a level), simulated against each other
-- with the same random numbers. Advice only: nothing is equipped. Saved per character
-- in dpstp_simcfg_<name>.txt.
local SIM_MAX = 5;
-- content presets: enemy level from yours (d), and the enemy kind for defense / evasion
local SIM_CONTENT = {
    { k = 'trash', n = 'Trash mobs', d = -5, kind = 'normal', tip = 'Easy prey / decent challenge: accuracy is rarely a problem.' },
    { k = 'exp', n = 'EXP mobs', d = 3, kind = 'normal', tip = 'Even match to tough: some accuracy needed.' },
    { k = 'nm', n = 'Mid-game NM', d = 8, kind = 'normal', tip = 'Notorious monsters well above you: accuracy matters.' },
    { k = 'boss', n = 'Endgame boss', d = 15, kind = 'both', tip = 'Far above you, with high defense and evasion: accuracy first.' },
    { k = 'fixed', n = 'Set level', tip = 'The level you type (normal defense / evasion).' },
};
local SIM_CONTENT_BY = {};
for _, ct in ipairs(SIM_CONTENT) do SIM_CONTENT_BY[ct.k] = ct; end
ui.sim = ui.sim or { cfgs = nil, res = nil, ver = 0, res_ver = -1, minutes = 120, loaded_for = nil, fq = { '' } };

local function sim_file() return addon_dir() .. 'dpstp_simcfg_' .. char_key() .. '.txt'; end
local function sim_new(i)
    local defaults = {
        { name = 'Current gear', tp = 'current', wss = 'current' },
        { name = 'Best sets', tp = 'mine_tp', wss = 'mine_ws' },
    };
    local d = defaults[i] or { name = 'Config ' .. i, tp = 'current', wss = 'current' };
    return { name = d.name, tp = d.tp, wss = d.wss, food = 'cur', ws = nil, ws_tp = 1000, content = 'exp', lv = nil, buffs = nil };
end
local function sim_save()
    local SM = ui.sim;
    if SM.cfgs == nil then return; end
    pcall(function()
        local f = io.open(sim_file(), 'w');
        if f == nil then return; end
        f:write(('minutes\t%d\n'):format(SM.minutes or 120));
        for _, cf in ipairs(SM.cfgs) do
            local bl = 'live';
            if cf.buffs ~= nil then
                local t = {};
                for k, on in pairs(cf.buffs) do if on then t[#t + 1] = k; end end
                table.sort(t);
                bl = 'plan:' .. table.concat(t, ',') .. (cf.preset and (':' .. cf.preset) or '');
            end
            f:write(table.concat({ 'cfg', (cf.name:gsub('[\t\r\n]', ' ')), cf.tp, cf.wss, tostring(cf.food), cf.ws or '',
                tostring(cf.ws_tp or 1000), cf.content or 'exp', tostring(cf.lv or ''), bl }, '\t') .. '\n');
        end
        f:close();
    end);
end
local function sim_load()
    local SM = ui.sim;
    local who = char_key();
    if SM.loaded_for == who and SM.cfgs ~= nil then return; end
    SM.loaded_for = who;
    SM.cfgs = {};
    pcall(function()
        local f = io.open(sim_file(), 'r');
        if f == nil then return; end
        for line in f:lines() do
            local t = {};
            for part in (line .. '\t'):gmatch('([^\t]*)\t') do t[#t + 1] = part; end
            if t[1] == 'minutes' then SM.minutes = math.max(1, math.min(SIM_MAX_MIN, tonumber(t[2]) or 120));
            elseif t[1] == 'cfg' and #t >= 10 and #SM.cfgs < SIM_MAX then
                local cf = { name = t[2], tp = t[3], wss = t[4], ws = (t[6] ~= '') and t[6] or nil,
                    ws_tp = tonumber(t[7]) or 1000, content = SIM_CONTENT_BY[t[8]] and t[8] or 'exp', lv = tonumber(t[9]) };
                cf.food = (t[5] == 'cur' or t[5] == 'none') and t[5] or (tonumber(t[5]) or 'cur');
                if t[10] ~= 'live' then
                    local keys, pre = t[10]:match('^plan:([^:]*):?(.*)$');
                    cf.buffs = {};
                    for k in (keys or ''):gmatch('[^,]+') do cf.buffs[k] = true; end
                    if pre ~= nil and pre ~= '' then cf.preset = pre; end
                end
                SM.cfgs[#SM.cfgs + 1] = cf;
            end
        end
        f:close();
    end);
    if #SM.cfgs == 0 then SM.cfgs = { sim_new(1), sim_new(2) }; end
end
local function sim_changed() ui.sim.ver = ui.sim.ver + 1; sim_save(); end

-- the enemy level / kind a configuration fights
local function sim_enemy(cf)
    local _, plv = player_job();
    local ct = SIM_CONTENT_BY[cf.content or 'exp'] or SIM_CONTENT_BY.exp;
    local lv;
    if ct.k == 'fixed' then lv = cf.lv or plv; else lv = (plv or 75) + ct.d; end
    lv = math.max(1, math.min(150, math.floor(lv)));
    return lv, ct.kind, ct;
end

-- the gear of a set picker key (with stats), or nil + why
local SIM_FOUND_LABEL = { cfg_mine = 'Best for this setup (my gear)', cfg_all = 'BiS for this setup (all gear)' };
local function sim_set_label(key) return SIM_FOUND_LABEL[key] or view_label(key); end
local function sim_set(key)
    if SIM_FOUND_LABEL[key] then return nil, 'found when you press Simulate'; end
    if key == 'current' then refresh_equipped(); end
    local set = view_set(key);
    if set == nil then
        if is_calc(key) then return nil, view_label(key) .. ' is not calculated yet: press Calculate on the Best tab.'; end
        return nil, view_label(key) .. ' no longer exists.';
    end
    return full_set(set);
end

-- me / party jobs for the buff presets
local function sim_me_party()
    local P = best.params;
    local me, pj = {}, {};
    pcall(function()
        local mm = AshitaCore:GetMemoryManager();
        local pl = mm:GetPlayer();
        me.mj, me.ml, me.sj, me.sl = pl:GetMainJob(), pl:GetMainJobLevel(), pl:GetSubJob(), pl:GetSubJobLevel();
        if P.plan_job then me.mj = P.plan_job; end
        if P.plan_sub then me.sj = P.plan_sub; end
        if P.plan_level then me.ml, me.sl = P.plan_level, math.max(1, math.floor(P.plan_level / 2)); end
        local party = mm:GetParty();
        for i = 1, 5 do
            if party:GetMemberIsActive(i) == 1 then
                local j = party:GetMemberMainJob(i);
                if j and j > 0 then pj[j] = true; end
            end
        end
    end);
    return me, pj;
end

local sim_foods = nil;
local function sim_food_list()
    if sim_foods ~= nil then return sim_foods; end
    sim_foods = {};
    local F = best.dpfood;
    if F == nil then return sim_foods; end
    for id in pairs(F.LIST) do sim_foods[#sim_foods + 1] = id; end
    table.sort(sim_foods, function(a, b) return F.LIST[a].n < F.LIST[b].n; end);
    return sim_foods;
end
local function sim_food_label(v)
    if v == 'cur' or v == nil then return 'Food I eat now'; end
    if v == 'none' then return 'No food'; end
    return best.food_name(v) or ('Food #' .. tostring(v));
end
local function sim_buff_label(cf)
    local B = best.dpbuffs;
    if cf.buffs == nil then return 'On me now'; end
    local pre = cf.preset and B and B.PRESET_BY_KEY and B.PRESET_BY_KEY[cf.preset] or nil;
    if pre then return pre.n; end
    local n = 0;
    for _, on in pairs(cf.buffs) do if on then n = n + 1; end end
    return n == 0 and 'No buffs' or (n .. ' buffs');
end

local function sim_run(c)
    local SM = ui.sim;
    local cfgs, errs = {}, {};
    SM.found = {};
    local stage = best.stage or function() end;
    local nsearch = 0;
    for _, cf in ipairs(SM.cfgs) do
        if SIM_FOUND_LABEL[cf.tp] ~= nil or SIM_FOUND_LABEL[cf.wss] ~= nil then nsearch = nsearch + 1; end
    end
    local search_part = nsearch > 0 and 0.85 or 0;   -- the set searches are most of the work
    local done_search = 0;
    for i, cf in ipairs(SM.cfgs) do
        local lv, kind = sim_enemy(cf);
        local tp, e1, ws, e2;
        local want_tp, want_ws = SIM_FOUND_LABEL[cf.tp] ~= nil, SIM_FOUND_LABEL[cf.wss] ~= nil;
        if want_tp or want_ws then
            stage(search_part * done_search / nsearch, search_part * (done_search + 1) / nsearch,
                ('Setup %d (%s): finding its best sets'):format(i, tostring(cf.name or i)));
            done_search = done_search + 1;
            -- the Best tabs' search, under this configuration's conditions
            local full = cf.tp == 'cfg_all' or cf.wss == 'cfg_all';
            local fr, ferr = best.calc_config_sets(c, { buffs = cf.buffs, food = cf.food, ws = cf.ws, ws_tp = cf.ws_tp, lv = lv, kind = kind }, full);
            if fr == nil then
                e1 = 'Search: ' .. tostring(ferr);
            else
                local function pick(key, mine, all)
                    if key == 'cfg_all' then return all or mine, all == nil; end
                    return mine, false;
                end
                local f = { note = nil };
                local fb1, fb2;
                f.tp, fb1 = pick(cf.tp, fr.tp_mine, fr.tp_all);
                f.ws, fb2 = pick(cf.wss, fr.ws_mine, fr.ws_all);
                f.show_tp, f.show_ws = want_tp, want_ws;
                if (want_tp and fb1) or (want_ws and fb2) then f.note = 'No all-gear result (no gear list for this job?): used your gear.'; end
                SM.found[i] = f;
                if want_tp then tp = f.tp; end
                if want_ws then ws = f.ws; end
            end
        end
        if e1 == nil then
            if tp == nil then tp, e1 = sim_set(cf.tp); end
            if ws == nil then ws, e2 = sim_set(cf.wss); end
        end
        if tp == nil or ws == nil then
            errs[i] = e1 or e2;
            cfgs[i] = { tp_set = {}, ws_set = {}, lv = lv, skip = true };
        else
            cfgs[i] = { tp_set = tp, ws_set = ws, buffs = cf.buffs, food = cf.food, ws = cf.ws, ws_tp = cf.ws_tp,
                lv = lv, kind = kind, minutes = SM.minutes, seed = 7 };
        end
    end
    local t0 = os.clock();
    stage(search_part, 1, 'Simulating the fights');
    local res = best.sim_configs(c, cfgs);
    for i, e in pairs(errs) do res[i] = { error = e }; end
    for i, f in pairs(SM.found) do
        if f.note and res[i] and not res[i].error then res[i].note = res[i].note and (f.note .. ' ' .. res[i].note) or f.note; end
    end
    SM.res, SM.res_ver, SM.ms = res, SM.ver, (os.clock() - t0) * 1000;
end

draw_simulate = function(c, x, y, w, h)
    local dl = DL();
    local HUD, VC = U.HUD, U.VC;
    local lh = U.line_h();
    local pad = 24;
    local iw = math.min(w - pad * 2, Z(1240));
    local cx = x + (w - iw) * 0.5;
    local cy = y + 18;
    if best == nil or best.sim_configs == nil then
        U.text(cx, cy, HUD.warn, 'dpbest.lua is missing from the addon folder (or is out of date).');
        ui.best_bottom = cy + lh;
        return;
    end
    sim_load();
    local SM = ui.sim;
    local P = best.params;

    U.text(cx, cy, HUD.muted, 'SIMULATE');
    U.text(cx + U.text_w('SIMULATE') + 14, cy, HUD.faint, 'Up to 5 setups, each simulated minute by minute with the same luck.');
    local function button(id, label, bx, on, tip)
        local bw = U.text_w(label) + 28;
        local clicked, hov = U.hit(id, bx - bw, cy - 8, bw, lh + 14);
        dl:AddRectFilled({ bx - bw, cy - 8 }, { bx, cy + lh + 6 }, U.col(VC.accent, on and 0.38 or (hov and 0.24 or 0.10)), 7);
        U.text(bx - bw + 14, cy - 1, (on or hov) and HUD.text or HUD.subtext, label);
        if hov and tip then imgui.SetTooltip(tip); end
        return clicked, bw;
    end
    local bx = cx + iw;
    local clk, bw = button('##dpsim_run', SM.res and 'Simulate again' or 'Simulate', bx, SM.res == nil or SM.res_ver ~= SM.ver,
        'Run every configuration (' .. SM.minutes .. ' minutes of fighting each).');
    if clk and not (best.busy and best.busy()) then
        local cc = U.get_calc and U.get_calc() or c;
        local function work()
            local ok, err = pcall(sim_run, cc);
            if not ok then SM.res, SM.err = nil, tostring(err); else SM.err = nil; end
        end
        if best.start_job then best.start_job('Simulating ' .. #SM.cfgs .. ' setups', work); else work(); end
    end
    bx = bx - bw - 10;
    local mk, mw = button('##dpsim_min', SM.minutes .. ' min', bx, false, 'How long each setup fights (click: change). Longer = steadier numbers.');
    if mk then imgui.OpenPopup('##dpsim_minpop'); end
    local picked = sim_len_popup('##dpsim_minpop', SM.minutes, SIM_MINUTES, 'min', 1, SIM_MAX_MIN, bx - mw, cy + lh + 8);
    if picked ~= nil and picked ~= SM.minutes then
        SM.minutes = picked;
        sim_changed();
    end
    bx = bx - mw - 10;
    if #SM.cfgs < SIM_MAX then
        local ak = button('##dpsim_add', '+ Add', bx, false, 'Add a configuration (a copy of the last one).');
        if ak then
            local last = SM.cfgs[#SM.cfgs];
            local cp = {};
            for k, v in pairs(last) do cp[k] = v; end
            if last.buffs then cp.buffs = {}; for k, v in pairs(last.buffs) do cp.buffs[k] = v; end end
            cp.name = 'Config ' .. (#SM.cfgs + 1);
            cp._nb = nil;
            SM.cfgs[#SM.cfgs + 1] = cp;
            SM.res = nil;
            sim_changed();
        end
    end
    cy = cy + lh + 22;
    if SM.err then U.text(cx, cy, HUD.bad, trunc(SM.err, iw)); cy = cy + lh + 8; end

    -- grid: a label column, then one column per configuration
    local n = #SM.cfgs;
    local lab_w = Z(130);
    local gap = Z(8);
    local col_w = math.floor((iw - lab_w - gap * n) / n);
    local bh = lh + 12;
    local function colx(i) return cx + lab_w + (i - 1) * (col_w + gap) + gap; end
    local function row_label(t, tip)
        U.text(cx, cy + 6, HUD.muted, t);
        if tip and U.mouse_over(cx, cy, lab_w, bh) then imgui.SetTooltip(tip); end
    end
    local function pos(i) return colx(i), cy; end
    local remove = nil;

    -- names (+ remove)
    row_label('Name');
    for i, cf in ipairs(SM.cfgs) do
        local px, py = pos(i);
        cf._nb = cf._nb or { cf.name };
        local ox, oy = imgui.GetCursorScreenPos();
        imgui.SetCursorScreenPos({ px, py + 2 });
        imgui.PushItemWidth(col_w - (n > 1 and Z(26) or 0));
        imgui.InputText('##dpsim_name' .. i, cf._nb, 32);
        imgui.PopItemWidth();
        if not imgui.IsItemActive() and cf._nb[1] ~= cf.name then
            cf.name = (cf._nb[1] ~= '' and cf._nb[1]) or ('Config ' .. i);
            cf._nb[1] = cf.name;
            sim_save();
        end
        imgui.SetCursorScreenPos({ ox, oy });
        if n > 1 then
            local rx = px + col_w - Z(20);
            local rk, rh = U.hit('##dpsim_rm' .. i, rx, py + 2, Z(20), bh - 4);
            local cc_ = U.col(rh and HUD.bad or HUD.muted);
            local mx, my = rx + Z(10), py + bh * 0.5;
            dl:AddLine({ mx - 4, my - 4 }, { mx + 4, my + 4 }, cc_, 1.6);
            dl:AddLine({ mx + 4, my - 4 }, { mx - 4, my + 4 }, cc_, 1.6);
            if rh then imgui.SetTooltip('Remove this configuration'); end
            if rk then remove = i; end
        end
    end
    cy = cy + bh + 8;

    -- enemy / content
    row_label('Enemy', 'What you fight. Presets set the enemy level from yours:\n'
        .. 'Trash -5, EXP +3, Mid-game NM +8, Endgame boss +15 (high defense and evasion).');
    for i, cf in ipairs(SM.cfgs) do
        local px, py = pos(i);
        local lv, _, ct = sim_enemy(cf);
        styled_combo('##dpsim_enemy' .. i, px, py, col_w, bh, ('%s  (Lv%d)'):format(ct.n, lv), function()
            for _, o in ipairs(SIM_CONTENT) do
                if imgui.Selectable(o.n .. '##dpsimct' .. i .. o.k, cf.content == o.k) then
                    if o.k == 'fixed' and cf.lv == nil then cf.lv = lv; end
                    cf.content = o.k; sim_changed();
                end
                if imgui.IsItemHovered() then imgui.SetTooltip(o.tip); end
            end
            if cf.content == 'fixed' then
                imgui.Separator();
                cf._lb = cf._lb or { tostring(cf.lv or lv) };
                imgui.PushItemWidth(80);
                imgui.InputText('Level##dpsimlv' .. i, cf._lb, 4);
                imgui.PopItemWidth();
                local v = tonumber(cf._lb[1]);
                if v ~= nil and not imgui.IsItemActive() then
                    v = math.max(1, math.min(150, math.floor(v)));
                    if v ~= cf.lv then cf.lv = v; sim_changed(); end
                end
            end
        end);
        if U.mouse_over(px, py, col_w, bh) and not imgui.IsPopupOpen('##dpsim_enemy' .. i) then imgui.SetTooltip(ct.tip); end
    end
    cy = cy + bh + 8;

    -- buffs
    row_label('Buffs', 'Party / personal buffs for this setup. "On me now" uses what is on you.\nBuff values (songs, rolls) are the ones set on the Best tabs.');
    local B = best.dpbuffs;
    for i, cf in ipairs(SM.cfgs) do
        local px, py = pos(i);
        styled_combo('##dpsim_buffs' .. i, px, py, col_w, bh, sim_buff_label(cf), function()
            if B == nil then imgui.TextDisabled('dpbuffs.lua is missing.'); return; end
            if imgui.Selectable('On me now##dpsimbl' .. i, cf.buffs == nil) then cf.buffs, cf.preset = nil, nil; sim_changed(); end
            for _, pr in ipairs(B.PRESETS or {}) do
                if imgui.Selectable(pr.n .. '##dpsimbp' .. i .. pr.k, cf.buffs ~= nil and cf.preset == pr.k) then
                    local me, pj = sim_me_party();
                    cf.buffs, cf.preset = B.preset_buffs(pr.k, me, pj), pr.k;
                    sim_changed();
                end
                if imgui.IsItemHovered() then imgui.SetTooltip(pr.d); end
            end
            imgui.Separator();
            for _, g in ipairs(B.GROUPS) do
                imgui.TextColored(U.rgba(VC.accent, 1), g);
                for _, e in ipairs(B.LIST) do
                    if e.g == g then
                        local on = { cf.buffs ~= nil and cf.buffs[e.k] == true };
                        if imgui.Checkbox(e.n .. '##dpsimb' .. i .. e.k, on) then
                            cf.buffs = cf.buffs or {};
                            cf.buffs[e.k] = on[1] or nil;
                            cf.preset = nil;
                            sim_changed();
                        end
                    end
                end
            end
        end);
        if U.mouse_over(px, py, col_w, bh) and cf.buffs ~= nil and B ~= nil and not imgui.IsPopupOpen('##dpsim_buffs' .. i) then
            local names = B.names(cf.buffs);
            imgui.SetTooltip(#names > 0 and table.concat(names, ', ') or 'No buffs');
        end
    end
    cy = cy + bh + 8;

    -- food
    row_label('Food');
    for i, cf in ipairs(SM.cfgs) do
        local px, py = pos(i);
        styled_combo('##dpsim_food' .. i, px, py, col_w, bh, sim_food_label(cf.food), function()
            if imgui.Selectable('Food I eat now##dpsimfc' .. i, cf.food == 'cur') then cf.food = 'cur'; sim_changed(); end
            if imgui.Selectable('No food##dpsimfn' .. i, cf.food == 'none') then cf.food = 'none'; sim_changed(); end
            imgui.Separator();
            imgui.PushItemWidth(-1);
            imgui.InputText('##dpsim_fq' .. i, SM.fq, 40);
            imgui.PopItemWidth();
            local q = (SM.fq[1] or ''):lower();
            local F = best.dpfood;
            local shown = 0;
            for _, id in ipairs(sim_food_list()) do
                local nm = F.LIST[id].n;
                if q == '' or nm:lower():find(q, 1, true) then
                    shown = shown + 1;
                    if shown <= 200 and imgui.Selectable(nm .. '##dpsimf' .. i .. '_' .. id, cf.food == id) then cf.food = id; sim_changed(); end
                end
            end
            if shown > 200 then imgui.TextDisabled(('... %d more: type to search'):format(shown - 200)); end
        end);
    end
    cy = cy + bh + 8;

    -- weaponskill + TP
    row_label('Weaponskill', 'The weaponskill this setup uses, and the TP it uses it at.\nAuto: the best one for the TP set\'s weapon.');
    local W = best.dpws;
    local jid, jlv = player_job();
    local jab = W and W.JOB_ABBR and W.JOB_ABBR[jid] or best.last_job;
    for i, cf in ipairs(SM.cfgs) do
        local px, py = pos(i);
        local tpw = math.floor(col_w * 0.34);
        local wsw = col_w - tpw - 4;
        styled_combo('##dpsim_ws' .. i, px, py, wsw, bh, cf.ws or 'Auto', function()
            if imgui.Selectable('Auto (best for the weapon)##dpsimwa' .. i, cf.ws == nil) then cf.ws = nil; sim_changed(); end
            imgui.Separator();
            local set = sim_set(cf.tp);
            local wpn = set and set[0] and set[0].w or nil;
            if wpn == nil then refresh_equipped(); local fe = full_set(ui.equipped); wpn = fe[0] and fe[0].w or nil; end
            local wtype = wpn and best.weapon_type(wpn) or best.last_weapon_type;
            local opts = wtype and best.ws_options(wtype, jab, jlv) or {};
            for _, nm in ipairs(opts) do
                if imgui.Selectable(nm .. '##dpsimw' .. i, cf.ws == nm) then cf.ws = nm; sim_changed(); end
            end
            if #opts == 0 then imgui.TextDisabled('No weaponskills found for this weapon.'); end
        end);
        local tx = px + wsw + 4;
        local tclk, thov = U.hit('##dpsim_wstp' .. i, tx, py, tpw, bh);
        input_frame(tx, py, tpw, bh, thov);
        local tt = ('%d TP'):format(cf.ws_tp or 1000);
        U.text(tx + (tpw - U.text_w(tt)) * 0.5, py + 6, HUD.tp or HUD.text, tt);
        if thov then imgui.SetTooltip('Click: next TP value. Right-click: previous.'); end
        local dir = tclk and 1 or ((thov and imgui.IsMouseClicked(1)) and -1 or 0);
        if dir ~= 0 then
            local idx = 1;
            for k, v in ipairs(WS_TP_STEPS) do if v == cf.ws_tp then idx = k; end end
            cf.ws_tp = WS_TP_STEPS[((idx - 1 + dir) % #WS_TP_STEPS) + 1];
            sim_changed();
        end
    end
    cy = cy + bh + 8;

    -- sets
    for _, which in ipairs({ { 'tp', 'TP set', 'The gear you melee in (and its weapons).' }, { 'wss', 'WS set', 'The gear you weaponskill in.' } }) do
        row_label(which[2], which[3] .. '\nYour saved sets, current gear, or the Best tabs\' results.');
        for i, cf in ipairs(SM.cfgs) do
            local px, py = pos(i);
            styled_combo('##dpsim_' .. which[1] .. i, px, py, col_w, bh, sim_set_label(cf[which[1]]), function()
                imgui.TextDisabled('Found for this setup (enemy, buffs, food, WS) when you press Simulate');
                for _, k in ipairs({ 'cfg_mine', 'cfg_all' }) do
                    if imgui.Selectable('  ' .. SIM_FOUND_LABEL[k] .. '##dpsimfs' .. which[1] .. i .. k, cf[which[1]] == k) then
                        cf[which[1]] = k; sim_changed();
                    end
                    if imgui.IsItemHovered() then
                        imgui.SetTooltip(k == 'cfg_mine' and 'The Best tab search over your own gear, under this column\'s conditions.'
                            or 'The best-in-slot search over every CatsEyeXI item (weapons too), under this column\'s conditions.\nSlower.');
                    end
                end
                imgui.Separator();
                set_menu(cf[which[1]], function(k) cf[which[1]] = k; sim_changed(); end);
            end);
        end
        cy = cy + bh + 8;
    end

    if remove ~= nil then
        table.remove(SM.cfgs, remove);
        SM.res = nil;
        sim_changed();
        ui.best_bottom = cy + lh;
        return;
    end

    -- results
    cy = cy + 10;
    dl:AddLine({ cx, cy }, { cx + iw, cy }, U.col(VC.line), 1);
    cy = cy + 14;
    local res = SM.res;
    if res == nil then
        U.text(cx, cy, HUD.subtext, 'Press Simulate to race these setups against each other.');
        cy = cy + lh + 6;
        U.text(cx, cy, HUD.faint, 'Tip: the same sets against Trash, EXP, NM and boss enemies show where accuracy starts to matter.');
        ui.best_bottom = cy + lh;
        return;
    end
    if SM.res_ver ~= SM.ver then
        U.text(cx, cy, HUD.warn, 'Settings changed since this run: press Simulate again.');
        cy = cy + lh + 10;
    end
    local top, top_i = -1, nil;
    for i = 1, n do
        local r = res[i];
        if r and r.sim and r.sim.mean > top then top, top_i = r.sim.mean, i; end
    end
    local rows = {
        { 'Simulated DPS', 'Average damage per second over the whole fight (melee + weaponskills).', function(r) return ('%.1f'):format(r.sim.mean), r.sim.mean; end },
        { 'Range', 'The middle 80% of one-minute windows (10% were lower, 10% higher).', function(r) return ('%.1f - %.1f'):format(r.sim.p10, r.sim.p90); end },
        { 'Formula DPS', 'The Best tabs\' formula for the same setup.', function(r) return ('%.1f'):format(r.tp.dps); end },
        { 'Beats #1', 'How often this setup did more damage than configuration 1, minute by minute.', function(r, i)
            if i == 1 then return '-'; end
            return r.win_vs_first and ('%.0f%% of minutes'):format(r.win_vs_first * 100) or '-'; end },
        { 'Weaponskill', nil, function(r) return ('%s @ %d'):format(tostring(r.ws_name or '?'), r.ws_tp or 1000); end },
        { 'WS damage', 'Average damage of one weaponskill in the WS set.', function(r) return ('%.0f'):format(r.ws.ws_dmg or 0); end },
        { 'WS per minute', nil, function(r) return ('%.2f'):format(r.sim.ws_per_min or 0); end },
        { 'Damage from WS', 'Share of all your damage that came from weaponskills, and its DPS.', function(r)
            local sh = r.sim.ws_share or 0;
            return ('%.0f%%  (%.1f dps)'):format(sh * 100, (r.sim.mean or 0) * sh); end },
        { 'Damage from melee', 'Share of all your damage from white damage (your auto-attack swings,\nDouble / Triple / Quad Attack included), and its DPS.', function(r)
            local sh = 1 - (r.sim.ws_share or 0);
            return ('%.0f%%  (%.1f dps)'):format(sh * 100, (r.sim.mean or 0) * sh); end },
        { 'TP at WS', 'Average TP when the weaponskill goes off (the last round overshoots).', function(r) return ('%.0f'):format(r.sim.avg_ws_tp or 0); end },
        { 'TP per round', 'Base: every swing lands, one swing per hand.\nAverage: misses, Double / Triple / Quad Attack and multi-hit swings included.', function(r)
            return ('%.0f base  %.0f avg'):format(r.tp.base_tp_round or 0, r.tp.tp_round or 0); end },
        { 'Swings to 1000 TP', 'Base: landed swings needed (a miss gives no TP).\nAverage: the swings you make, misses and Double / Triple / Quad Attack and multi-hit swings included.', function(r)
            return ('%d base  %.1f avg'):format(r.tp.swings_1k or 0, r.tp.swings_1k_avg or 0); end },
        { 'Swings after WS', 'To 1000 TP again after a weaponskill, starting from the TP the WS gives back.\nBase: landed swings needed. Average: misses and extra swings included.', function(r)
            return ('%d base  %.1f avg'):format(r.tp.swings_1k_ws or 0, r.tp.swings_1k_ws_avg or 0); end },
        { 'Time to 1000 TP', 'Base: every swing lands, one swing per hand.\nAverage: misses, Double / Triple / Quad Attack and multi-hit swings included.', function(r)
            return ('%.1fs base  %.1fs avg'):format(r.tp.base_time_1k or 0, r.tp.time_1k or 0); end },
        { 'Time after WS', 'To 1000 TP again after a weaponskill (from the TP it gives back).\nBase: every swing lands. Average: misses and extra swings included.', function(r)
            return ('%.1fs base  %.1fs avg'):format(r.tp.base_time_1k_ws or 0, r.tp.time_1k_ws or 0); end },
        { 'Hit rate', 'Melee hit chance (main hand / off hand).', function(r)
            local t = ('%.0f%%'):format((r.tp.hit or 0) * 100);
            if r.tp.hit_sub then t = t .. (' / %.0f%%'):format(r.tp.hit_sub * 100); end
            return t; end },
        { 'Enemy', 'The enemy level, and its evasion / defense as estimated.', function(r)
            return ('Lv%s  EVA %d  DEF %d'):format(tostring(r.enemy_lv), math.floor(r.eva or 0), math.floor(r.def or 0)); end },
    };
    for ri, row in ipairs(rows) do
        row_label(row[1], row[2]);
        for i = 1, n do
            local px = colx(i);
            local r = res[i];
            if r == nil then
                U.text(px + 6, cy + 6, HUD.faint, '-');
            elseif r.error then
                if ri == 1 then
                    U.text(px + 6, cy + 6, HUD.bad, trunc(r.error, col_w - 8));
                    if U.mouse_over(px, cy, col_w, bh) then imgui.SetTooltip(r.error); end
                end
            elseif r.sim then
                local t, v = row[3](r, i);
                local col = HUD.text;
                if ri == 1 then
                    col = (i == top_i) and HUD.good or HUD.text;
                    -- bar under the main number
                    local frac_ = (top > 0) and (v / top) or 0;
                    dl:AddRectFilled({ px, cy + bh - 4 }, { px + col_w * frac_, cy + bh - 1 }, U.col((i == top_i) and HUD.good or VC.accent, 0.7), 1);
                    t = t .. ((i == top_i) and '  best' or ('  ' .. ('%+.1f%%'):format((v / math.max(1e-6, top) - 1) * 100)));
                end
                U.text(px + 6, cy + 6, col, trunc(t, col_w - 8));
            end
        end
        cy = cy + bh;
    end
    -- the sets a configuration found: view, save as one of your sets
    local any_found = false;
    for i = 1, n do if SM.found and SM.found[i] then any_found = true; end end
    if any_found then
        row_label('Found sets', 'The sets the search found for these conditions.\nOpen to see them, or save one as your own set (then it shows on the Equipment tab).');
        for i = 1, n do
            local f = SM.found and SM.found[i] or nil;
            if f ~= nil then
                local px = colx(i);
                styled_combo('##dpsim_found' .. i, px, cy + 2, col_w, bh - 4, 'View / save', function()
                    local SLN = { [0] = 'Main', 'Sub', 'Range', 'Ammo', 'Head', 'Body', 'Hands', 'Legs', 'Feet', 'Neck', 'Waist',
                        'Ear 1', 'Ear 2', 'Ring 1', 'Ring 2', 'Back' };
                    for _, part in ipairs({ { 'tp', 'TP set', f.show_tp }, { 'ws', 'WS set', f.show_ws } }) do
                        local set = f[part[1]];
                        if part[3] and set ~= nil then
                            imgui.TextColored(U.rgba(VC.accent, 1), part[2]);
                            for sl = 0, 15 do
                                local e = set[sl];
                                if e ~= nil then imgui.Text(('  %-6s %s'):format(SLN[sl], tostring(e.name))); end
                            end
                            if imgui.Selectable('  Save as a new ' .. part[2] .. '##dpsimsave' .. part[1] .. i) then
                                local cf = SM.cfgs[i];
                                new_set(part[1], ('%s %s %s'):format(cf and cf.name or 'Sim', part[1]:upper(), os.date('%m-%d')), copy_items(set));
                                SM.saved_msg = { i = i, t = os.clock(), txt = 'Saved: ' .. part[2] };
                            end
                            imgui.Separator();
                        end
                    end
                end);
            end
        end
        cy = cy + bh;
        if SM.saved_msg and os.clock() - SM.saved_msg.t < 4 then
            U.text(colx(SM.saved_msg.i) + 6, cy + 4, HUD.good, SM.saved_msg.txt);
            cy = cy + lh + 6;
        end
    end
    -- notes (different weapons, WS not available ...)
    for i = 1, n do
        local r = res[i];
        if r and r.note then
            local px = colx(i);
            U.text(px + 6, cy + 6, HUD.warn, trunc(r.note, col_w - 8));
            if U.mouse_over(px, cy, col_w, bh) then imgui.SetTooltip(r.note); end
        end
    end
    cy = cy + bh + 8;
    U.text(cx, cy, HUD.faint, 'Swings / time / TP per round: average includes misses and any Double / Triple / Quad Attack and multi-hit swings. Base: every swing lands, one swing per hand.');
    cy = cy + lh + 4;
    U.text(cx, cy, HUD.faint, ('%d minutes each, %.1f s.  Aftermath is not counted here.  LSB formulas; numbers are estimates.'):format(SM.minutes, (SM.ms or 0) / 1000));
    ui.best_bottom = cy + lh;
end

local function draw_upgrades(c, x, y, w, h)
    local dl = DL();
    local HUD, VC = U.HUD, U.VC;
    local lh = U.line_h();
    local pad = 24;
    local iw = math.min(w - pad * 2, Z(1000));
    local cx = x + (w - iw) * 0.5;
    local cy = y + 18;
    if best == nil then
        U.text(cx, cy, HUD.warn, 'dpbest.lua is missing from the addon folder.');
        ui.best_bottom = cy + lh;
        return;
    end
    local mode = (ui.up_mode == 'ws') and 'ws' or 'tp';
    local is_ws = mode == 'ws';
    local unit = is_ws and 'dmg' or 'DPS';
    UP_DC = UP_DC or { [0] = HUD.good, [1] = HUD.good, [2] = HUD.text, [3] = HUD.warn, [4] = HUD.bad or HUD.warn };

    U.text(cx, cy, HUD.muted, 'UPGRADES');
    U.text(cx + U.text_w('UPGRADES') + 14, cy, HUD.faint, 'Every slot: the best set\'s item and 5 others, each swapped in on its own.');
    -- right: TP set / WS set, Calculate
    local function button(id, label, bx, on)
        local bw = U.text_w(label) + 28;
        local clicked, hov = U.hit(id, bx - bw, cy - 8, bw, lh + 14);
        dl:AddRectFilled({ bx - bw, cy - 8 }, { bx, cy + lh + 6 }, U.col(VC.accent, on and 0.38 or (hov and 0.24 or 0.10)), 7);
        U.text(bx - bw + 14, cy - 1, (on or hov) and HUD.text or HUD.subtext, label);
        return clicked, bw;
    end
    local r = best.states[mode].result;
    local bx = cx + iw;
    local clk, bw = button('##dpup_calc', r and 'Recalculate' or 'Calculate', bx, false);
    if clk then run_calc(c, mode, 'Calculating upgrades'); end
    bx = bx - bw - 16;
    local k2, w2 = button('##dpup_ws', 'WS set', bx, is_ws);
    if k2 then ui.up_mode = 'ws'; end
    bx = bx - w2 - 6;
    local k1 = button('##dpup_tp', 'TP set', bx, not is_ws);
    if k1 then ui.up_mode = 'tp'; end
    cy = cy + lh + 22;

    if best.states[mode].error then
        U.text(cx, cy, HUD.bad, best.states[mode].error);
        cy = cy + lh + 10;
    end
    if r == nil then
        U.text(cx, cy, HUD.subtext, 'Press Calculate to find the best set and the upgrades for it.');
        ui.best_bottom = cy + lh;
        return;
    end
    local opts = best.slot_options(mode, 5);
    local bval = is_ws and (r.best.ws_dmg or r.best.dps) or r.best.dps;
    local cval = is_ws and (r.current.ws_dmg or r.current.dps) or r.current.dps;
    U.text(cx, cy, HUD.text, ('Best %s set: %.1f %s   \194\183   your current gear: %.1f %s'):format(is_ws and 'WS' or 'TP', bval or 0, unit, cval or 0, unit));
    cy = cy + lh + 6;
    -- gear left out of the calculations
    local nx_out = best.excluded_count();
    if nx_out > 0 or (r.excl_version or 0) ~= best.excl_version then
        local stale = (r.excl_version or 0) ~= best.excl_version;
        local t = ('%d item%s left out of the calculations'):format(nx_out, nx_out == 1 and '' or 's');
        if stale then t = t .. '  \194\183  changed since the last Calculate: press Recalculate'; end
        U.text(cx, cy, stale and HUD.warn or HUD.subtext, t);
        local tw = U.text_w(t);
        local lbl = 'Show / count again';
        styled_combo('##dpup_excl', cx + tw + 14, cy - 4, U.text_w(lbl) + 40, lh + 8, lbl, function()
            local names = {};
            for _, n in pairs(best.excluded) do names[#names + 1] = n; end
            table.sort(names);
            if #names == 0 then imgui.TextDisabled('(nothing left out)'); end
            for _, n in ipairs(names) do
                if imgui.Selectable('[ ]  ' .. n .. '##dpup_ex_' .. n, false) then best.set_excluded(n, false); end
            end
            if #names > 1 then
                imgui.Separator();
                if imgui.Selectable('Count them all again##dpup_ex_all', false) then best.clear_excluded(); end
            end
        end);
        cy = cy + lh + 10;
    end
    cy = draw_upgrade_sections(r, is_ws, cx, cy, iw);
    cy = cy + 12;

    -- every slot, in cards (two columns when there is room)
    dl:AddRectFilled({ cx, cy - 3 }, { cx + iw, cy - 2 }, U.col(VC.line, 0.5));
    U.text(cx + 10, cy + 2, HUD.accent or VC.accent, 'BY SLOT', 0.85);
    local note = 'Each item swapped alone into the best set (the rest kept).  % = vs the best set\'s item.  Hover for stats and where to get it.';
    U.text(cx + 10 + U.text_w('BY SLOT') * 0.85 + 12, cy + 2, HUD.faint, trunc(note, iw - U.text_w('BY SLOT') - 30));
    cy = cy + lh + 10;
    if opts == nil then
        U.text(cx + 10, cy, HUD.faint, 'Nothing to list yet.');
        ui.best_bottom = cy + lh;
        return;
    end
    local cols = (iw >= Z(760)) and 2 or 1;
    local gap = Z(14);
    local cw = (iw - gap * (cols - 1)) / cols;
    local row_h = lh + 3;
    local card_h = 10 + (lh + 6) + 5 * row_h + 8;
    for i, so in ipairs(opts.slots) do
        local col_i = (i - 1) % cols;
        local x0 = cx + col_i * (cw + gap);
        local y0 = cy + math.floor((i - 1) / cols) * (card_h + gap);
        dl:AddRectFilled({ x0, y0 }, { x0 + cw, y0 + card_h }, U.col(VC.card, 0.55), 8);
        dl:AddRect({ x0 + 0.5, y0 + 0.5 }, { x0 + cw - 0.5, y0 + card_h - 0.5 }, U.col(VC.border, 0.6), 8, CORNERS_ALL, 1);
        -- header: slot, the best set's item, its value
        local sname = (so.slot == 0) and 'Main' or ((best.SLOT_NAME[so.slot] or '?'));
        local hy = y0 + 8;
        U.text(x0 + 12, hy, HUD.muted, sname, 0.9);
        local nx = x0 + 12 + Z(62);
        local now = so.now and so.now.name or '(empty)';
        local vtxt = so.now and so.now.value and ('%.0f %s'):format(so.now.value, unit) or '';
        if so.weapon and so.now and so.now.ws then vtxt = so.now.ws .. '  ' .. vtxt; end
        local vw = U.text_w(vtxt);
        U.text(x0 + cw - 12 - vw, hy, HUD.subtext, vtxt);
        local hoff = so.now ~= nil and best.is_excluded(so.now.name);
        local hchov = false;
        if so.now and not so.weapon then
            local cb = math.floor(lh * 0.75);
            local cbx, cby = nx - cb - 6, hy + (lh - cb) * 0.5;
            local cclk, chov = U.hit('##dpup_cbh_' .. so.slot, cbx - 2, hy - 1, cb + 4, lh + 2);
            hchov = chov;
            dl:AddRect({ cbx + 0.5, cby + 0.5 }, { cbx + cb - 0.5, cby + cb - 0.5 }, U.col(chov and VC.accent or HUD.muted, 0.9), 3, CORNERS_ALL, 1);
            if not hoff then
                dl:AddLine({ cbx + cb * 0.2, cby + cb * 0.55 }, { cbx + cb * 0.42, cby + cb * 0.78 }, U.col(HUD.good), 2);
                dl:AddLine({ cbx + cb * 0.42, cby + cb * 0.78 }, { cbx + cb * 0.82, cby + cb * 0.24 }, U.col(HUD.good), 2);
            end
            if chov then imgui.SetTooltip(hoff and 'Left out: click to count it again' or 'Counted: click to leave it out of the calculations'); end
            if cclk then best.set_excluded(so.now.name, not hoff); hoff = not hoff; end
        end
        U.text(nx, hy, hoff and HUD.faint or HUD.text, trunc(now, x0 + cw - 24 - vw - nx));
        if so.now and not hchov and U.mouse_over(nx, hy - 1, x0 + cw - 12 - nx, lh + 2) then
            imgui.SetTooltip((so.weapon and 'Your weapon now (with the best armour).' or 'In the best set now.') .. NL .. now);
        end
        local ry = hy + lh + 6;
        dl:AddRectFilled({ x0 + 10, ry - 3 }, { x0 + cw - 10, ry - 2 }, U.col(VC.line, 0.4));
        if #so.list == 0 then
            U.text(x0 + 12, ry + 2, HUD.faint, so.weapon and 'No other weapon to try.' or 'Nothing else fits this slot.');
        end
        -- columns: name | % | difficulty
        local dw_ = Z(92);
        local pw_ = Z(62);
        for j, row in ipairs(so.list) do
            local yy = ry + (j - 1) * row_h;
            local pct = row.pct or 0;
            local pc = (pct > 0.05) and HUD.good or ((pct < -0.05) and (HUD.bad or HUD.warn) or HUD.subtext);
            local dword = row.owned and 'yours' or (row.diff_word or '?');
            if #dword > 12 then dword = dword:sub(1, 11) .. '.'; end
            local dc = row.owned and HUD.good or (UP_DC[row.diff or 2] or HUD.subtext);
            local px = x0 + cw - 12 - dw_ - pw_;
            -- ticked = counted; untick to leave it out of the calculations
            local off = best.is_excluded(row.item.name);
            local cb = math.floor(lh * 0.75);
            local cby = yy + (lh - cb) * 0.5;
            local cclk, chov = U.hit('##dpup_cb_' .. so.slot .. '_' .. j, x0 + 10, yy - 1, cb + 6, row_h);
            dl:AddRect({ x0 + 12.5, cby + 0.5 }, { x0 + 12 + cb - 0.5, cby + cb - 0.5 }, U.col(chov and VC.accent or HUD.muted, 0.9), 3, CORNERS_ALL, 1);
            if not off then
                dl:AddLine({ x0 + 12 + cb * 0.2, cby + cb * 0.55 }, { x0 + 12 + cb * 0.42, cby + cb * 0.78 }, U.col(HUD.good), 2);
                dl:AddLine({ x0 + 12 + cb * 0.42, cby + cb * 0.78 }, { x0 + 12 + cb * 0.82, cby + cb * 0.24 }, U.col(HUD.good), 2);
            end
            if chov then imgui.SetTooltip(off and 'Left out: click to count it again' or 'Counted: click to leave it out of the calculations'); end
            if cclk then best.set_excluded(row.item.name, not off); off = not off; end
            local name = tostring(row.item.name or '?') .. (row.item.db and row.item.db.aug and not row.owned and ' (aug)' or '');
            if row.ws then name = name .. ' (' .. row.ws .. ')'; end
            local nx_ = x0 + 12 + cb + 8;
            local nt_ = trunc(name, px - nx_ - 6);
            U.text(nx_, yy, off and HUD.faint or (row.owned and HUD.text or HUD.subtext), nt_);
            if off then dl:AddLine({ nx_, yy + lh * 0.55 }, { nx_ + U.text_w(nt_), yy + lh * 0.55 }, U.col(HUD.faint), 1); end
            local ptxt = ('%+.1f%%'):format(pct);
            U.text(px + pw_ - U.text_w(ptxt), yy, pc, ptxt);
            U.text(x0 + cw - 12 - dw_ + 10, yy, dc, dword, 0.9);
            if not chov and U.mouse_over(x0 + 6, yy - 1, cw - 12, row_h) then
                local it = row.item;
                local stt = (it.db and it.db.st) or it.st or {};
                local parts = {};
                for _, k in ipairs(best.KEYS) do
                    local v = stt[k] or 0;
                    if v ~= 0 then parts[#parts + 1] = ('%s %+d'):format(k, v); end
                end
                local lines = { ('%s%s'):format(tostring(it.name), (it.db and it.db.level) and (' (Lv.%d)'):format(it.db.level) or '') };
                if it.w then lines[#lines + 1] = ('DMG %d  Delay %d'):format(it.w.damage or 0, it.w.delay or 0); end
                if #parts > 0 then lines[#lines + 1] = table.concat(parts, '  '); end
                lines[#lines + 1] = '';
                lines[#lines + 1] = ('%.1f %s with it (%+.1f, %+.1f%%)'):format(row.value or 0, unit, row.delta or 0, pct);
                lines[#lines + 1] = row.where or '';
                if not row.owned then lines[#lines + 1] = 'Difficulty (a guess from where it comes from): ' .. tostring(row.diff_word or '?'); end
                imgui.SetTooltip(table.concat(lines, NL));
            end
        end
    end
    local nrows = math.ceil(#opts.slots / cols);
    cy = cy + nrows * (card_h + gap);
    if r.upgrades == nil then
        U.text(cx + 10, cy, HUD.faint, 'Only your own gear is listed: the gear list (dpgeardb.lua) is off or missing.');
        cy = cy + lh + 2;
    end
    ui.best_bottom = cy + lh;
end

---------------------------------------------------------------------------- prestige tab
local function draw_prestige(c, x, y, w, h)
    local dl = DL();
    local HUD, VC = U.HUD, U.VC;
    local lh = U.line_h();
    if prestige == nil then
        U.text(x + 24, y + 24, HUD.warn, 'dpprestige.lua is missing from the addon folder.');
        return;
    end
    local side_w = 300;
    local lw = w - side_w;
    local pad = 18;

    U.text(x + pad, y + 14, HUD.muted, 'PRESTIGE');
    U.text(x + pad + U.text_w('PRESTIGE') + 14, y + 14, HUD.faint,
        'Press Sync from server to read your tiers from !prestige.');

    -- sync: send !prestige only when you press the button; the reply is read from
    -- chat (dpprestige.capture_line).
    local now = os.clock();
    do
        local waiting = ui.prestige_sent ~= nil and (now - ui.prestige_sent) < 5
            and not (prestige.last_read and os.time() - prestige.last_read.time < 5);
        local label = waiting and 'Reading...' or 'Sync from server';
        local bw = U.text_w(label) + 28;
        local bx, by = x + lw - pad - bw, y + 6;
        local clicked, hov = U.hit('##dpprestige_sync', bx, by, bw, lh + 12);
        dl:AddRectFilled({ bx, by }, { bx + bw, by + lh + 12 }, U.col(VC.accent, waiting and 0.08 or (hov and 0.38 or 0.24)), 7);
        U.text(bx + 14, by + 6, waiting and HUD.faint or HUD.text, label);
        if hov then imgui.SetTooltip('Sends !prestige and reads the reply into the cards below.'); end
        if clicked and not waiting then ui.prestige_sent = now; queue_cmd('/say !prestige'); end
        local st;
        if prestige.synced then
            st = 'Synced ' .. os.date('%b %d %H:%M', prestige.synced);
        else
            st = 'Not synced yet';
        end
        U.text(bx - 14 - U.text_w(st), by + 6, HUD.faint, st);
    end

    -- job cards, 4 across
    local cols, gap = 4, 8;
    local cw = math.floor((lw - pad * 2 - gap * (cols - 1)) / cols);
    local ch = math.floor(lh * 3 + 26);
    local gy = y + 24 + lh + 8;
    for i, j in ipairs(prestige.JOBS) do
        local cx = x + pad + ((i - 1) % cols) * (cw + gap);
        local cy = gy + math.floor((i - 1) / cols) * (ch + gap);
        local t = prestige.tier(j.job);
        local used = false;
        for _, b in ipairs(j.bonus) do if b.used then used = true; end end
        U.card_bg(cx, cy, cw, ch, t > 0 and (used and HUD.tp or VC.accent) or nil, t > 0 and 0.45 or nil);

        -- row 1: job + tier
        U.text(cx + 10, cy + 8, t > 0 and HUD.text or HUD.subtext, j.job, 1.05);
        local tl = t > 0 and prestige.ROMAN[t] or '--';
        U.text(cx + cw - 10 - U.text_w(tl), cy + 8, t > 0 and (t >= 5 and HUD.haste or VC.accent) or HUD.faint, tl);

        -- row 2: bonus and what it gives now
        local labs, vals = {}, {};
        for _, b in ipairs(j.bonus) do
            labs[#labs + 1] = (#j.bonus > 1) and (b.key == 'th' and 'TH' or 'Evasion') or (b.short or b.label);
            vals[#vals + 1] = prestige.fmt(b, prestige.bonus_at(b, t));
        end
        local lab, val = table.concat(labs, ' / '), table.concat(vals, ' / ');
        local ry = cy + 12 + lh;
        local vw = U.text_w(val);
        local maxl = cw - 20 - vw - 8;
        local shown = lab;
        while U.text_w(shown) > maxl and #shown > 4 do shown = shown:sub(1, -2); end
        if shown ~= lab then shown = shown:gsub('[%s/%.]+$', '') .. '..'; end
        U.text(cx + 10, ry, HUD.muted, shown);
        U.text(cx + cw - 10 - vw, ry, t > 0 and (used and HUD.tp or HUD.text) or HUD.faint, val);

        -- row 3: tier pips I-V (click to set, click the same one again to step down)
        local py = cy + ch - lh - 8;
        local pw = (cw - 20 - 4 * 4) / 5;
        for k = 1, 5 do
            local px = cx + 10 + (k - 1) * (pw + 4);
            local clicked, hov = U.hit(('##dppr_%s_%d'):format(j.job, k), px, py, pw, lh + 2);
            if clicked then prestige.set_tier(j.job, (t == k) and (k - 1) or k); t = prestige.tier(j.job); end
            local on = k <= t;
            dl:AddRectFilled({ px, py }, { px + pw, py + lh + 2 }, U.col(on and (used and HUD.tp or VC.accent) or VC.bg, on and 0.85 or 1), 4);
            if hov then dl:AddRect({ px + 0.5, py + 0.5 }, { px + pw - 0.5, py + lh + 1.5 }, U.col(VC.accent, 0.7), 4, CORNERS_ALL, 1); end
            local r = prestige.ROMAN[k];
            U.text(px + pw * 0.5 - U.text_w(r) * 0.5 * 0.8, py + 2, on and HUD.text or HUD.faint, r, 0.8);
            if hov then
                local parts = {};
                for _, b in ipairs(j.bonus) do parts[#parts + 1] = ('%s %s'):format(b.label, prestige.fmt(b, prestige.bonus_at(b, k))); end
                imgui.SetTooltip(('%s Prestige %s:  %s\nNeeds %d different jobs at Lv75\nClick again to step down'):format(
                    j.job, r, table.concat(parts, ',  '), prestige.TIER_NEED[k]));
            end
        end
        if U.mouse_over(cx, cy, cw, py - cy) and imgui.IsMouseClicked(1) then prestige.set_tier(j.job, 0); end
    end

    -- totals panel
    local sx = x + lw;
    dl:AddRectFilled({ sx, y }, { sx + side_w, y + h }, U.col(VC.bg, 1), 0);
    dl:AddRectFilled({ sx, y }, { sx + 1, y + h }, U.col(VC.line));
    local iw = side_w - pad * 2;
    local cy = y + 14;
    U.text(sx + pad, cy, HUD.muted, 'YOUR BONUSES');
    local count, stars = prestige.summary();
    local st = ('%d / 22 jobs'):format(count);
    U.text(sx + pad + iw - U.text_w(st), cy, HUD.faint, st);
    cy = cy + lh + 12;

    -- Store TP first: it is the one dpstp adds into the TP maths
    local stp = prestige.total('stp');
    local bh = lh * 2 + 20;
    U.card_bg(sx + pad, cy, iw, bh, HUD.tp, stp > 0 and 0.7 or 0.3);
    U.text(sx + pad + 12, cy + 8, HUD.muted, 'STORE TP (SAM)', 0.85);
    U.text(sx + pad + 12, cy + 10 + lh * 0.85, stp > 0 and HUD.tp or HUD.faint, ('+%d'):format(stp), 1.3);
    local note = 'added to TP per hit';
    U.text(sx + pad + iw - 12 - U.text_w(note) * 0.85, cy + 14 + lh * 0.85, HUD.faint, note, 0.85);
    cy = cy + bh + 14;

    local rh = lh + 8;
    local any = false;
    for _, j in ipairs(prestige.JOBS) do
        for _, b in ipairs(j.bonus) do
            local n = prestige.total(b.key);
            if b.key ~= 'stp' and n > 0 then
                any = true;
                if cy + rh < y + h - lh * 4 then
                    U.text(sx + pad, cy, HUD.subtext, b.label);
                    local v = prestige.fmt(b, n);
                    U.text(sx + pad + iw - U.text_w(v), cy, HUD.text, v);
                    U.text(sx + pad + iw - U.text_w(v) - U.text_w(j.job) * 0.8 - 10, cy + 2, HUD.faint, j.job, 0.8);
                    cy = cy + rh;
                end
            end
        end
    end
    if not any then
        U.text(sx + pad, cy, HUD.faint, 'Nothing else set yet.');
        cy = cy + rh;
    end

    -- notes at the bottom
    local notes = {
        'Accuracy and Attack in dpstp come from the',
        'game itself, so they already include prestige.',
        'THF prestige TH works on other jobs (cap 4).',
    };
    if stars > 0 then table.insert(notes, 1, ('Master stars on %d job%s'):format(stars, stars == 1 and '' or 's')); end
    local ny = y + h - 14 - #notes * (lh * 0.85 + 3);
    for _, n in ipairs(notes) do U.text(sx + pad, ny, HUD.faint, n, 0.85); ny = ny + lh * 0.85 + 3; end
end


---------------------------------------------------------------------------- entry
function M.setup(helpers) U = helpers; end

function M.default_size() return 1080 * M.scale(), 1040 * M.scale(); end
function M.min_size() return 960 * M.scale(), 960 * M.scale(); end

function M.render(c, current_tp)
    U.current_tp = current_tp;
    local wx, wy = imgui.GetWindowPos();
    local ww, wh = imgui.GetWindowSize();
    S = M.scale();
    local hdr = Z(46);
    local rail = Z(56);
    draw_header(wx, wy, ww, hdr);
    draw_rail(wx, wy + hdr, rail, wh - hdr);
    local x0, y0, h0 = wx + rail, wy + hdr, wh - hdr;
    local w0 = ww - rail;

    if ui.tab == 'equip' then
        refresh_equipped();
        refresh_inventory(false);
        for k in pairs(ui.slot_rects) do ui.slot_rects[k] = nil; end
        local inv_w = Z(300);
        local attr_w = Z(300);
        draw_inventory(x0, y0, inv_w, h0);
        draw_equipment(c, x0 + inv_w, y0, w0 - inv_w - attr_w, h0);
        draw_attributes(c, x0 + w0 - attr_w, y0, attr_w, h0);
    elseif ui.tab == 'best_tp' or ui.tab == 'best_ws' then
        ui.drag = nil;
        draw_best_scrolled(c, x0, y0, w0, h0, ui.tab == 'best_ws' and 'ws' or 'tp');
    elseif ui.tab == 'upgrades' then
        ui.drag = nil;
        draw_best_scrolled(c, x0, y0, w0, h0, 'up', draw_upgrades);
    elseif ui.tab == 'simulate' then
        ui.drag = nil;
        draw_best_scrolled(c, x0, y0, w0, h0, 'sim', draw_simulate);
    elseif ui.tab == 'prestige' then
        ui.drag = nil;
        draw_prestige(c, x0, y0, w0, h0);
    else
        ui.drag = nil;
        draw_log(x0, y0, w0, h0);
    end
    -- resize grip in the bottom-right corner, as the other Vanacore windows
    do
        local g = Z(16);
        local gx, gy = wx + ww - 3, wy + wh - 3;
        local hov = U.mouse_over(wx + ww - g - 6, wy + wh - g - 6, g + 6, g + 6);
        local a = hov and (imgui.IsMouseDown(0) and 0.90 or 0.70) or 0.30;
        DL():AddTriangleFilled({ gx, gy - g }, { gx, gy }, { gx - g, gy }, U.col({ 0.85, 0.85, 0.85, 1 }, a));
    end
    -- keep the window's content size in step with the window
    imgui.SetCursorScreenPos({ wx, wy });
    imgui.Dummy({ ww - 1, wh - 1 });
end

-- /dpstp equip  -> open on the equipment tab
function M.set_tab(t)
    if t == 'best' then t = 'best_tp'; end
    for _, r in ipairs(RAIL) do if r.tab == t then ui.tab = t; end end
end

-- Used by the Best tab: every item incl. worn ones.
function M.scan_all() return scan_items(true); end
M._scan_storage = function() return scan_storage(); end   -- (tests)
function M.attach_best(b) best = b; end

return M;
