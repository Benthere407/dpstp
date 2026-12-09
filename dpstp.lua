addon.name      = 'dpstp';
addon.author    = 'OpenAI / Dan';
addon.version   = '0.8.0';
addon.desc      = 'TP / Dual Wield / Haste / Store TP optimizer.';
addon.link      = '';

require 'common';

local bit   = require 'bit';
local ffi   = require 'ffi';
local chat  = require 'chat';
local imgui = require 'imgui';

local get_current_tp;
local get_calculation;
local dpbest;   -- best-set optimizer (dpbest.lua), assigned further down

-- The addon's own folder, with a trailing separator (addon.path may or may not
-- end in one depending on the Ashita build).
local function addon_dir()
    local p = tostring(addon.path or '');
    if p == '' then
        local install = tostring(AshitaCore:GetInstallPath() or ''):gsub('/', '\\');
        if install ~= '' and install:sub(-1) ~= '\\' then install = install .. '\\'; end
        return install .. 'addons\\dpstp\\';
    end
    if p:sub(-1) ~= '\\' and p:sub(-1) ~= '/' then p = p .. '\\'; end
    return p;
end

local function load_dpslogger()
    package.path = addon_dir() .. '?.lua;' .. package.path;

    local ok, mod = pcall(require, 'dpslogger');
    if ok then
        if mod.set_dir ~= nil then mod.set_dir(addon_dir()); end
        return mod;
    end
    print(chat.header(addon.name):append(chat.error('Could not load dpslogger.lua: ' .. tostring(mod))));
    return nil;
end

local dpslogger = load_dpslogger();

-- CatsEyeXI prestige tiers (dpprestige.lua); nil if the file is missing.
local dpprestige = (function()
    local ok, m = pcall(require, 'dpprestige');
    if ok and type(m) == 'table' then return m; end
    return nil;
end)();
if dpprestige ~= nil then
    dpprestige.on_read = function(r)
        local n = 0;
        for _, j in ipairs(dpprestige.JOBS) do if dpprestige.tier(j.job) > 0 then n = n + 1; end end
        print(chat.header(addon.name):append(chat.success(('Prestige read from the server: %d job%s prestiged.'):format(n, n == 1 and '' or 's'))));
        if calc_cache_reset ~= nil then calc_cache_reset(); end
    end;
end

local dps_elapsed;   -- defined below
local dps_state = {
    enabled = false,
    started = os.clock(),
    total_damage = 0,
    melee_damage = 0,
    melee_hits = 0,
    crit_hits = 0,
    ws_count = 0,
    ws_damage = 0,
    last_ws = nil,          -- { name, damage }
    pending = nil,          -- { kind, action, t } waiting for its damage line
};

local function dps_player_name()
    local party = AshitaCore:GetMemoryManager():GetParty();
    if party == nil then return nil; end
    local ok, name = pcall(function() return party:GetMemberName(0); end);
    if not ok or name == nil or tostring(name) == '' then return nil; end
    return tostring(name);
end

local function dps_strip(line)
    line = tostring(line or '');
    if line.strip_colors then line = line:strip_colors(); end
    if line.strip_translate then line = line:strip_translate(); end
    return line;
end

-- DPS time runs from your first hit after /dpstp log on (not from the command),
-- so the time spent walking to the first mob doesn't drag the number down.
-- Never less than 1 second, so the very first hits don't show absurd DPS.
dps_elapsed = function()
    if dps_state.first_hit == nil then return 1; end
    return math.max(1, os.clock() - dps_state.first_hit);
end

local function dps_record(kind, target, action, damage)
    if dpslogger == nil then return; end
    damage = tonumber(damage) or 0;
    if damage <= 0 then return; end
    if dps_state.first_hit == nil then dps_state.first_hit = os.clock(); end

    dps_state.total_damage = dps_state.total_damage + damage;
    if kind == 'Weaponskill' then
        dps_state.ws_count = dps_state.ws_count + 1;
        dps_state.ws_damage = dps_state.ws_damage + damage;
        dps_state.last_ws = { name = action, damage = damage };
    elseif kind == 'Ability' then
        -- damaging job ability (Jump etc.): counts toward total damage only
    else
        dps_state.melee_hits = dps_state.melee_hits + 1;
        dps_state.melee_damage = dps_state.melee_damage + damage;
        if kind == 'Critical' then dps_state.crit_hits = dps_state.crit_hits + 1; end
    end

    local elapsed = dps_elapsed();
    local calc = get_calculation();
    local dps = dps_state.total_damage / elapsed;

    dpslogger.write({
        elapsed = ('%.3f'):format(elapsed),
        target = target or '',
        kind = kind or '',
        action = action or '',
        damage = damage,
        tp = get_current_tp(),
        store_tp = calc.store_tp or 0,
        total_damage = dps_state.total_damage,
        dps = ('%.2f'):format(dps),
    });
end

local function dps_log_start()
    if dpslogger == nil then
        print(chat.header(addon.name):append(chat.error('dpslogger.lua is not available.')));
        return;
    end
    if dps_state.enabled then
        print(chat.header(addon.name):append(chat.message('DPS logging is already ON.')));
        return;
    end

    dps_state.enabled = true;
    dps_state.started = os.clock();
    dps_state.first_hit = nil;
    dps_state.total_damage = 0;
    dps_state.melee_damage = 0;
    dps_state.melee_hits = 0;
    dps_state.crit_hits = 0;
    dps_state.ws_count = 0;
    dps_state.ws_damage = 0;
    dps_state.last_ws = nil;
    dps_state.pending = nil;

    if dpslogger.start_session ~= nil then
        dpslogger.start_session();
    end

    print(chat.header(addon.name):append(chat.success('DPS logging: ON')));
end

local function dps_log_stop()
    if not dps_state.enabled then
        print(chat.header(addon.name):append(chat.message('DPS logging is already OFF.')));
        return;
    end

    dps_state.enabled = false;
    if dpslogger ~= nil and dpslogger.close ~= nil then
        dpslogger.close();
    end
    print(chat.header(addon.name):append(chat.warning('DPS logging: OFF')));
end

local function dps_log_status()
    local status = dps_state.enabled and 'ON' or 'OFF';
    print(chat.header(addon.name):append(chat.message('DPS logging: ' .. status)));
end

-- The game often sends an action and its damage as ONE message, e.g.
--   "Laudout uses Expiacion.The Orichalcumshell takes 3044 points of damage."
--   "Laudout scores a critical hit!The Orichalcumshell takes 87 points of damage."
-- (the line break is a control byte that disappears when colours are stripped).
-- Split on line-break bytes first, and also accept the joined forms.
local function dps_split(raw)
    local parts = {};
    for seg in tostring(raw or ''):gmatch('[^\r\n\7]+') do
        local line = dps_strip(seg);
        if line ~= '' then parts[#parts + 1] = line; end
    end
    return parts;
end

local DMG = ' takes (%d+) points? of damage';

-- Weaponskills are abilities 1-255 in the client's ability resources. If the
-- lookup is unavailable the name is accepted (old behaviour).
local ws_name_cache = {};
local function dps_is_weaponskill(name)
    name = tostring(name or '');
    if ws_name_cache[name] ~= nil then return ws_name_cache[name]; end
    local ok, res = pcall(function()
        return AshitaCore:GetResourceManager():GetAbilityByName(name, 0);
    end);
    local is_ws = true;
    if ok and res ~= nil then
        local id = tonumber(res.Id) or 0;
        is_ws = id > 0 and id < 256;
    end
    ws_name_cache[name] = is_ws;
    return is_ws;
end

local function dps_process_one(line, esc)
    local now = os.clock();

    -- Weaponskill + damage in one line.
    local ws, target, damage = line:match('^' .. esc .. ' uses ([^%.]+)%.%s*(.-)' .. DMG);
    if ws then
        -- (a damaging job ability like Jump is logged as one too: it is your damage)
        dps_record(dps_is_weaponskill(ws) and 'Weaponskill' or 'Ability', target, ws, damage);
        dps_state.pending = nil;
        return;
    end

    -- Critical hit + damage in one line.
    target, damage = line:match('^' .. esc .. ' scores a critical hit!%s*(.-)' .. DMG);
    if target then
        dps_record('Critical', target, 'Critical Hit', damage);
        dps_state.pending = nil;
        return;
    end

    -- Normal melee hit.
    target, damage = line:match('^' .. esc .. ' hits (.-) for (%d+) points? of damage');
    if target then
        dps_record('Melee', target, 'Attack', damage);
        return;
    end

    -- Split forms: remember the header, attribute the next damage line to it.
    if line:match('^' .. esc .. ' scores a critical hit!%s*$') then
        dps_state.pending = { kind = 'Critical', action = 'Critical Hit', t = now };
        return;
    end
    ws = line:match('^' .. esc .. ' uses ([^%.]+)%.?%s*$');
    if ws then
        -- "uses X, but misses the Y." is a missed weaponskill: no damage follows.
        -- Job abilities (Provoke, Berserk...) are not weaponskills either.
        if ws:find(', but ', 1, true) or not dps_is_weaponskill(ws) then
            dps_state.pending = nil;
            return;
        end
        dps_state.pending = { kind = 'Weaponskill', action = ws, t = now };
        return;
    end

    -- A missed weaponskill written on one line.
    if line:match('^' .. esc .. ' uses .-, but misses') then
        dps_state.pending = nil;
        return;
    end

    local p = dps_state.pending;
    if p ~= nil and (now - p.t) <= 1.5 then
        target, damage = line:match('^(.-)' .. DMG);
        if target then
            dps_record(p.kind, target, p.action, damage);
            dps_state.pending = nil;
        end
    end
end

local function dps_process_line(raw)
    if dpslogger == nil or not dps_state.enabled then return; end
    local me = dps_player_name();
    if me == nil then return; end
    local esc = me:gsub('([^%w])', '%%%1');
    for _, line in ipairs(dps_split(raw)) do
        dps_process_one(line, esc);
    end
end


--[[
    DPSTP - TP / Dual Wield / Haste / Store TP computer (CatsEyeXI, Ashita v4).

    Reference mechanics: BG-Wiki Tactical Points, Dual Wield, Attack Speed;
    LandSandBoat item mods and TP formulas.

    Weapon delay, gear Haste, magic / JA Haste, gear and trait Dual Wield and
    Store TP are all read automatically; each can be overridden by hand.
    /dpstp help lists the commands.
--]]

local state = {
    visible          = { true },
    trait_dw         = 0.0,
    auto_trait_dw    = true,
    gear_dw          = 0.0,
    auto_gear_dw     = true,
    store_tp         = 0.0,
    auto_store_tp    = true,
    prestige_sam_stp = 0,
    gear_haste       = 25.0,
    auto_gear_haste  = true,
    magic_haste      = 0.0,
    auto_magic_haste = true,
    auto_ja_haste = true,
    ja_haste = 0,
    march_pct = nil,

    -- Martial Arts (hand-to-hand delay reduction, in delay units). nil = auto
    -- (MNK / PUP trait + gear); a number is a manual total.
    martial_arts = nil,
    -- Desperate Blows merits (0-5): Last Resort gives +2% two-handed JA haste
    -- per merit on LSB. The client cannot read merits, so this is set by hand.
    desperate_blows = 0,

    -- Automatically captured TP remaining immediately after a weaponskill.
    -- nil means no WS has been observed since the addon loaded.
    ws_return         = nil,
    last_tp           = nil,
    ws_capture_pending = nil,

    -- Live /checkparam cache. Accuracy is not exposed by Ashita v4 IPlayer,
    -- so this is the authoritative fallback for true character ACC.
    checkparam_accuracy = nil,
    checkparam_attack = nil,
    checkparam_last_request = 0,

    -- 'auto' learns the server's TP formula from real TP gains.
    tp_formula = 'auto',
};

local colors = {
    blue        = { 0.18, 0.62, 1.00, 1.00 },
    blue_bright = { 0.35, 0.76, 1.00, 1.00 },
    blue_dim    = { 0.08, 0.28, 0.48, 1.00 },
    white       = { 0.94, 0.97, 1.00, 1.00 },
    gray        = { 0.58, 0.66, 0.76, 1.00 },
    darkgray    = { 0.35, 0.42, 0.50, 1.00 },
    green       = { 0.30, 0.95, 0.55, 1.00 },
    yellow      = { 1.00, 0.80, 0.25, 1.00 },
    red         = { 1.00, 0.34, 0.38, 1.00 },
    panel       = { 0.035, 0.055, 0.080, 0.96 },
    panel2      = { 0.055, 0.085, 0.120, 0.96 },
    border      = { 0.10, 0.42, 0.72, 1.00 },
};

local function clamp(v, lo, hi)
    if v < lo then return lo; end
    if v > hi then return hi; end
    return v;
end

local function get_equipped_item(slot)
    local inv = AshitaCore:GetMemoryManager():GetInventory();
    if inv == nil then return nil, nil; end

    local eq = inv:GetEquippedItem(slot);
    if eq == nil or eq.Index == 0 then
        return nil, nil;
    end

    local container = bit.band(eq.Index, 0xFF00) / 0x0100;
    local index     = eq.Index % 0x0100;
    local item      = inv:GetContainerItem(container, index);

    if item == nil or item.Id == nil or item.Id == 0 or item.Id == 65535 then
        return nil, nil;
    end

    local res = AshitaCore:GetResourceManager():GetItemById(item.Id);
    return item, res;
end


local function get_resource_text(res, field)
    if res == nil then return ''; end

    local ok, v = pcall(function() return res[field]; end);
    if not ok or v == nil then return ''; end

    -- Ashita's localized resource strings can be exposed as userdata rather
    -- than normal Lua tables.  They are still indexable, e.g. res.Name[1].
    local function try_index(obj, idx)
        local ok2, value = pcall(function() return obj[idx]; end);
        if ok2 and value ~= nil then
            local s = tostring(value);
            if s ~= '' and not s:find('^userdata:') then
                return s;
            end
        end
        return nil;
    end

    local t = type(v);

    if t == 'table' or t == 'userdata' then
        local s = try_index(v, 1);
        if s ~= nil then return s; end

        s = try_index(v, 0);
        if s ~= nil then return s; end

        -- Some resource wrappers expose a Get method.
        local ok3, getter = pcall(function() return v.Get; end);
        if ok3 and type(getter) == 'function' then
            local ok4, value = pcall(function() return v:Get(1); end);
            if ok4 and value ~= nil then
                local s2 = tostring(value);
                if s2 ~= '' and not s2:find('^userdata:') then
                    return s2;
                end
            end
        end

        return '';
    end

    local s = tostring(v);
    if s:find('^userdata:') then return ''; end
    return s;
end

local function extract_haste_from_text(s)
    if s == nil or s == '' then return 0; end

    local t = s:lower();
    local best = 0;

    -- Only the item's own haste: stop at a latent / set bonus header ("Set Bonus: Haste+5%"
    -- is the whole set's, counted once from the server's set table), and skip pet /
    -- conditional lines.
    for _, cut in ipairs({ 'latent', 'set bonus', 'set:' }) do
        local at = t:find(cut, 1, true);
        if at then t = t:sub(1, at - 1); end
    end
    local kept = {};
    for line in (t .. '\n'):gmatch('([^\r\n]*)[\r\n]') do
        local skip = false;
        for _, w in ipairs({ 'pet:', 'avatar:', 'wyvern:', 'automaton:', 'luopan:', 'during', 'when ', 'while ', 'if ', 'enchantment:', 'magic haste' }) do
            if line:find(w, 1, true) then skip = true; break; end
        end
        if not skip then kept[#kept + 1] = line; end
    end
    t = table.concat(kept, '\n');

    -- Common FFXI forms:
    --   Haste+5%
    --   Haste +5%
    --   "Haste"+5%
    --   Haste + 5%
    --
    -- Avoid matching "Magic Haste" or ability text by requiring Haste to be
    -- either at the start or preceded by a non-letter.
    local patterns = {
        '^haste%s*%+%s*(%d+)%s*%%',
        '[^%a]haste%s*%+%s*(%d+)%s*%%',
        '"haste"%s*%+%s*(%d+)%s*%%',
    };

    for _, pattern in ipairs(patterns) do
        for n in t:gmatch(pattern) do
            local v = tonumber(n) or 0;
            if v > best then best = v; end
        end
    end

    return best;
end


local function extra_byte(extra, zero_index)
    if extra == nil then return nil; end

    -- Ashita commonly exposes item.Extra as a 24-byte Lua string.
    if type(extra) == 'string' then
        return extra:byte(zero_index + 1);
    end

    -- Fallback for userdata/cdata-style wrappers.
    local ok, v = pcall(function() return extra[zero_index]; end);
    if ok and v ~= nil then
        return tonumber(v);
    end

    ok, v = pcall(function() return extra[zero_index + 1]; end);
    if ok and v ~= nil then
        return tonumber(v);
    end

    return nil;
end

local EX = {};   -- extras (kept in one table: the main chunk is near Lua's 200-local limit)

-- Augment ids (the 11-bit id in the item's extdata) come from dpaug.lua: the game
-- client's augment list, the same ids LandSandBoat uses (STR = 512, Accuracy = 23,
-- Attack = 25, Haste = 49, Store TP = 142, Dual Wield = 146 ...). Value = (stored
-- value + offset) * multiplier. The labels are shown in the item tooltips; the ones
-- below are also summed into the stats DPSTP / the Best tab use.
-- (The old table here used the client's augment *text* ids, which only matched for
-- Store TP, Dual Wield, Double / Triple / Quad Attack, WSD and crit damage.)
EX.AUG = (function()
    local ok, t = pcall(require, 'dpaug');
    return (ok and type(t) == 'table') and t or {};
end)();
local AUG_LABEL_STAT = {
    ['STR'] = 'str', ['DEX'] = 'dex', ['VIT'] = 'vit', ['AGI'] = 'agi', ['INT'] = 'int', ['MND'] = 'mnd', ['CHR'] = 'chr',
    ['Accuracy'] = 'acc', ['Attack'] = 'atk', ['Crit.hit rate'] = 'crit', ['Haste'] = 'haste',
    ['"Store TP"'] = 'store_tp', ['"Dbl.Atk."'] = 'da', ['"Double Atk."'] = 'da', ['"Triple Atk."'] = 'ta',
    ['"Dual Wield"'] = 'dual_wield', ['Quadruple Attack'] = 'qa', ['Weapon skill damage'] = 'wsd',
    ['Crit. hit damage'] = 'critdmg', ['"Martial Arts"'] = 'martial_arts',
};
-- one augment as text ("STR+5", "Haste+3%") and its { stat = value } for the model
function EX.aug_text(aug_id, raw)
    local def = EX.AUG[aug_id];
    if def == nil then return nil, nil; end
    local parts, stats = {}, {};
    for _, d in ipairs(def) do
        local label, off, mul, pct = d[1], d[2] or 0, d[3] or 1, d[4];
        local v = (raw + off) * mul;
        if v == math.floor(v) then v = math.floor(v); end
        local lt = label:gsub('%s+$', '');
        if lt == 'Haste' or lt == 'Pet: Haste' then pct = true; end
        if off == 0 and mul == 1 and (lt:sub(-1) == ':' or lt == 'Pet' or lt == 'Avatar') then
            parts[#parts + 1] = lt;                    -- "Pet:" style marker
        elseif lt:sub(-1) == ':' then
            parts[#parts + 1] = ('%s%s'):format(lt, tostring(v));      -- "DMG:+5" style
        else
            parts[#parts + 1] = ('%s%s%s%s'):format(lt, v >= 0 and '+' or '', tostring(v), pct and '%' or '');
        end
        local k = AUG_LABEL_STAT[lt];
        if k ~= nil then stats[k] = (stats[k] or 0) + v; end
    end
    return table.concat(parts, ' '), stats;
end

-- Augments that only apply to a pet / a specific condition: the augment slot
-- AFTER one of these markers belongs to the pet or the condition, not to you.
local AUG_PREFIX = {
    [128] = 'pet', [135] = 'pet', [641] = 'cond', [696] = 'cond',
    [2042] = 'pet', [2043] = 'pet', [2044] = 'pet', [2045] = 'pet',
};

local function new_aug_result()
    return {
        haste = 0, store_tp = 0, dual_wield = 0,
        stats = {},      -- every decoded stat: acc, atk, str, dex, da, ta, qa, crit, critdmg, wsd, ...
        decoded = {},    -- raw list { table_id, id, raw, [stat], [value], [skipped] }
        unknown = {},    -- augment IDs we have no mapping for (diagnostics only)
    };
end

local function add_aug_stat(result, stat, value)
    result.stats[stat] = (result.stats[stat] or 0) + value;
    if stat == 'haste' or stat == 'store_tp' or stat == 'dual_wield' then
        result[stat] = result[stat] + value;
    end
end

local function decode_gear_augments(item)
    local result = new_aug_result();

    if item == nil or item.Extra == nil then
        return result;
    end

    local extra = item.Extra;
    local kind = extra_byte(extra, 0);
    local flags = extra_byte(extra, 1);

    if kind == nil or flags == nil then
        return result;
    end

    if kind ~= 2 and kind ~= 3 then
        return result;
    end

    if bit.band(flags, 0x08) ~= 0 then
        return result;
    end

    -- 8-bit augment format (Unity / Dynamis-D style). Mapping unverified, kept
    -- from the previous version; /dpstp augscan prints the raw bytes.
    if bit.band(flags, 0x20) ~= 0 then
        for x = 0, 3 do
            local aug_id = extra_byte(extra, 6 + (x * 2)) or 0;
            local aug_val = extra_byte(extra, 7 + (x * 2)) or 0;

            if aug_id ~= 0 then
                local d = { table_id = 1, id = aug_id, raw = aug_val };
                table.insert(result.decoded, d);
                if aug_id == 0x77 then
                    d.stat, d.value = 'haste', aug_val + 1;
                    add_aug_stat(result, 'haste', aug_val + 1);
                elseif aug_id == 0xB9 then
                    d.stat, d.value = 'store_tp', aug_val + 1;
                    add_aug_stat(result, 'store_tp', aug_val + 1);
                elseif aug_id == 0xC5 then
                    d.stat, d.value = 'dual_wield', aug_val + 1;
                    add_aug_stat(result, 'dual_wield', aug_val + 1);
                else
                    table.insert(result.unknown, aug_id);
                end
            end
        end

        return result;
    end

    if flags == 131 then
        return result;
    end

    if bit.band(flags, 0x80) ~= 0 then
        return result;
    end

    local max_augments = 5;
    if bit.band(flags, 0x40) ~= 0 then
        max_augments = 4;
    end

    local skip_next = nil;
    for x = 0, max_augments - 1 do
        local lo = extra_byte(extra, 2 + (x * 2)) or 0;
        local hi = extra_byte(extra, 3 + (x * 2)) or 0;
        local word = lo + (hi * 256);

        local aug_id = bit.band(word, 0x07FF);
        local aug_val = bit.rshift(word, 11);

        if aug_id ~= 0 then
            local d = { table_id = 0, id = aug_id, raw = aug_val };
            table.insert(result.decoded, d);

            if AUG_PREFIX[aug_id] ~= nil then
                skip_next = AUG_PREFIX[aug_id];
                d.skipped = 'prefix';
            elseif skip_next ~= nil then
                d.skipped = skip_next;      -- belongs to the pet / a condition
                local t = EX.aug_text(aug_id, aug_val);
                if t then d.text = ((skip_next == 'pet' and not t:match('^Pet')) and 'Pet: ' or (skip_next ~= 'pet' and '(conditional) ' or '')) .. t; end
                skip_next = nil;
            else
                local text, stats = EX.aug_text(aug_id, aug_val);
                if text ~= nil then
                    d.text = text;
                    local is_pet = text:match('^Pet') or text:match('^Avatar') or text:match('^Automaton');
                    if not is_pet then
                        for stat, v in pairs(stats) do
                            d.stat, d.value = d.stat or stat, d.value or v;
                            add_aug_stat(result, stat, v);
                        end
                    end
                else
                    table.insert(result.unknown, aug_id);
                end
            end
        end
    end

    return result;
end

local function decode_haste_augment(item)
    local r = decode_gear_augments(item);
    return r.haste, r.decoded;
end

local function decode_store_tp_augment(item)
    local r = decode_gear_augments(item);
    return r.store_tp, r.decoded;
end

local function decode_dual_wield_augment(item)
    local r = decode_gear_augments(item);
    return r.dual_wield, r.decoded;
end



local function extract_dual_wield_from_text(s)
    if s == nil or s == '' then return 0; end

    local t = s:lower();
    local best = 0;

    -- Only parse explicit numeric Dual Wield bonuses.
    -- Do NOT treat text such as Enhances "Dual Wield" effect as a numeric stat.
    local patterns = {
        'dual%s+wield%s*%+%s*(%d+)',
        '"dual%s+wield"%s*%+%s*(%d+)',
    };

    for _, pattern in ipairs(patterns) do
        for n in t:gmatch(pattern) do
            local v = tonumber(n) or 0;
            if v > best then best = v; end
        end
    end

    return best;
end


-- Some level-75 items describe their DW effect without printing a number in the
-- resource description.  Keep explicit, source-verified overrides here.
local dual_wield_item_overrides = {
    [14485] = 5, -- Nin. Chainmail +1: Enhances "Dual Wield" effect = DW+5
    [14739] = 5, -- Suppanomimi: Enhances "Dual Wield" effect = DW+5
    [26161] = 3, -- Shukuyu Ring (CatsEyeXI custom): Dual Wield +3
};

-- Dual Wield on gear, from LandSandBoat sql/item_mods.sql (mod 259).
local lsb_dual_wield_items = {
    [10682] = 3, -- kog._chainmail_+2
    [10722] = 7, -- kog._hakama_+2
    [10838] = 5, -- patentia_sash
    [11076] = 5, -- iga_zukin_+2
    [11102] = 10, -- charis_casaque_+2
    [11202] = 5, -- charis_casaque_+1
    [11603] = 3, -- charis_necklace
    [11715] = 1, -- iga_mimikazari
    [11732] = 5, -- nuskus_sash
    [11855] = 3, -- mextli_harness
    [13782] = 5, -- ninja_chainmail
    [14485] = 5, -- nin._chainmail_+1
    [14739] = 5, -- suppanomimi
    [15129] = 5, -- koga_hakama
    [15592] = 5, -- kog._hakama_+1
    [17626] = 5, -- auric_dagger
    [19260] = 3, -- raiders_bmrng.
    [19302] = 3, -- uguisu
    [23058] = 4, -- maxixi_tiara_+2
    [23059] = 4, -- maxixi_tiara_+2
    [23097] = 7, -- hattori_zukin_+2
    [23119] = 9, -- hachiya_chain._+2
    [23142] = 8, -- mochi._chainmail_+2
    [23170] = 11, -- maculele_casaque_+2
    [23179] = 3, -- pill._armlets_+2
    [23253] = 4, -- hachiya_hakama_+2
    [23276] = 9, -- mochi._hakama_+2
    [23393] = 8, -- maxixi_tiara_+3
    [23394] = 8, -- maxixi_tiara_+3
    [23454] = 10, -- hachiya_chain._+3
    [23514] = 5, -- pill._armlets_+3
    [23588] = 5, -- hachiya_hakama_+3
    [23611] = 10, -- mochi._hakama_+3
    [25611] = 8, -- ryuo_somen
    [25612] = 9, -- ryuo_somen_+1
    [25686] = 5, -- adhemar_jacket
    [25687] = 6, -- adhemar_jacket_+1
    [25948] = 8, -- hiza._sune-ate_+2
    [26198] = 6, -- haverton_ring_+1
    [26321] = 7, -- reiki_yotai
    [26361] = 4, -- gerdr_belt_+1
    [26764] = 6, -- hattori_zukin
    [26765] = 7, -- hattori_zukin_+1
    [26824] = 6, -- mochi._chainmail
    [26825] = 7, -- mochi._chainmail_+1
    [26922] = 6, -- hattori_ningi
    [26923] = 10, -- hattori_ningi_+1
    [26934] = 10, -- maculele_casaque
    [26935] = 11, -- macu._casaque_+1
    [27176] = 7, -- mochizuki_hakama
    [27177] = 8, -- mochi._hakama_+1
    [27227] = 4, -- sombra_tights_+1
    [27399] = 5, -- sombra_leg._+1
    [27404] = 7, -- taeon_boots
    [27540] = 4, -- eabani_earring
    [27586] = 5, -- haverton_ring
    [27709] = 5, -- ptica_headgear
    [27753] = 5, -- thur._chapeau_+1
    [27784] = 5, -- thurandaut_chapeau
    [27789] = 7, -- skadis_cuirie_+1
    [27819] = 7, -- hachi._chainmail
    [27840] = 8, -- hachi._chain._+1
    [28102] = 5, -- hachiya_hakama
    [28123] = 3, -- hachi._hakama_+1
    [28445] = 6, -- shetal_stone
    [28594] = 2, -- vell._mantle_+1
};

local function get_item_dual_wield(res)
    if res == nil then return 0; end

    local id = tonumber(res.Id) or 0;
    -- CatsEyeXI server stats first (every listed item: a missing stat is 0)
    local sv = dpbest and dpbest.server_stats and dpbest.server_stats[id] or nil;
    if sv ~= nil then return tonumber(sv.dual_wield) or 0; end
    if lsb_dual_wield_items[id] ~= nil then
        return lsb_dual_wield_items[id];
    end
    local dw = dual_wield_item_overrides[id] or 0;
    local fields = {
        'Description',
        'Description1',
        'Description2',
        'LogName',
    };

    for _, field in ipairs(fields) do
        local v = extract_dual_wield_from_text(get_resource_text(res, field));
        if v > dw then dw = v; end
    end

    return dw;
end

local function extract_store_tp_from_text(s)
    if s == nil or s == '' then return 0; end

    local t = s:lower();
    local best = 0;

    -- Handles forms such as:
    -- Store TP+5
    -- Store TP +5
    -- "Store TP"+5
    local patterns = {
        'store%s+tp%s*%+%s*(%d+)',
        '"store%s+tp"%s*%+%s*(%d+)',
    };

    for _, pattern in ipairs(patterns) do
        for n in t:gmatch(pattern) do
            local v = tonumber(n) or 0;
            if v > best then best = v; end
        end
    end

    return best;
end

-- Gear haste from LandSandBoat sql/item_mods.sql (mod 384, 100 = 1%).
local lsb_gear_haste_items = {
    [10255]=300, [10276]=300, [10277]=400, [10278]=400, [10279]=400, [10280]=-200, [10284]=300, [10285]=500,
    [10290]=300, [10291]=400, [10315]=400, [10320]=400, [10321]=200, [10322]=400, [10325]=200, [10326]=500,
    [10327]=300, [10352]=300, [10367]=400, [10368]=300, [10369]=300, [10371]=200, [10438]=500, [10439]=300,
    [10440]=500, [10441]=500, [10442]=-200, [10443]=600, [10445]=600, [10450]=400, [10462]=400, [10463]=400,
    [10475]=200, [10476]=200, [10477]=300, [10478]=300, [10479]=400, [10485]=300, [10486]=500, [10487]=500,
    [10493]=400, [10503]=400, [10504]=500, [10505]=300, [10512]=200, [10515]=400, [10516]=300, [10526]=200,
    [10527]=200, [10528]=300, [10535]=300, [10540]=400, [10552]=400, [10553]=500, [10554]=600, [10555]=400,
    [10556]=400, [10557]=400, [10558]=500, [10559]=600, [10582]=400, [10598]=500, [10601]=300, [10610]=200,
    [10611]=200, [10614]=300, [10615]=300, [10631]=400, [10636]=500, [10683]=300, [10702]=400, [10707]=400,
    [10728]=400, [10799]=-200, [10804]=200, [10805]=-200, [10815]=600, [10817]=500, [10826]=300, [10831]=400,
    [10836]=700, [10837]=800, [10841]=500, [10846]=600, [10864]=600, [10867]=700, [10870]=-900, [10874]=400,
    [10877]=500, [10881]=500, [10890]=400, [10891]=500, [10899]=500, [10900]=600, [10901]=700, [10934]=-500,
    [11065]=700, [11069]=600, [11071]=600, [11072]=600, [11075]=600, [11076]=600, [11077]=600, [11079]=600,
    [11081]=600, [11082]=600, [11089]=500, [11091]=300, [11092]=200, [11099]=300, [11101]=300, [11105]=300,
    [11110]=400, [11111]=500, [11121]=400, [11124]=700, [11125]=600, [11129]=500, [11130]=400, [11132]=700,
    [11135]=400, [11136]=700, [11139]=400, [11141]=400, [11142]=500, [11144]=500, [11150]=400, [11156]=400,
    [11157]=500, [11162]=400, [11165]=600, [11169]=500, [11171]=500, [11172]=500, [11175]=500, [11176]=500,
    [11177]=500, [11179]=500, [11181]=500, [11182]=500, [11189]=400, [11191]=200, [11199]=200, [11201]=200,
    [11205]=200, [11210]=300, [11211]=400, [11221]=300, [11224]=600, [11225]=500, [11229]=400, [11230]=300,
    [11232]=600, [11235]=400, [11236]=600, [11239]=300, [11241]=300, [11242]=400, [11244]=400, [11250]=300,
    [11256]=300, [11257]=400, [11262]=300, [11359]=200, [11376]=200, [11378]=200, [11404]=200, [11410]=200,
    [11413]=200, [11414]=200, [11431]=400, [11432]=300, [11456]=300, [11457]=400, [11459]=200, [11495]=100,
    [11497]=300, [11498]=200, [11502]=600, [11503]=300, [11504]=400, [11523]=400, [11578]=100, [11728]=700,
    [11729]=500, [11751]=600, [11770]=700, [11785]=600, [11799]=800, [11808]=500, [11814]=400, [11820]=400,
    [11824]=600, [11857]=200, [11872]=400, [11877]=300, [11896]=400, [11924]=400, [11936]=700, [11958]=300,
    [11960]=300, [11970]=400, [11971]=300, [11973]=200, [11980]=300, [11986]=300, [12100]=100, [12701]=300,
    [12745]=200, [12746]=200, [12818]=500, [12921]=400, [12957]=200, [13054]=300, [13186]=1200, [13189]=600,
    [13201]=400, [13202]=800, [13249]=600, [13250]=600, [13553]=100, [13791]=200, [13927]=-900, [13928]=-1100,
    [13942]=200, [13943]=300, [14060]=400, [14076]=-500, [14077]=-700, [14162]=-400, [14180]=-400,
    [14181]=-600, [14188]=300, [14210]=200, [14257]=300, [14308]=-1200, [14309]=-1400, [14378]=-1300,
    [14379]=-1500, [14403]=400, [14414]=200, [14415]=300, [14489]=300, [14513]=200, [14570]=400, [14577]=-500,
    [14825]=400, [14875]=500, [14877]=600, [14886]=-300, [14887]=300, [14905]=300, [14906]=100, [14944]=-500,
    [14983]=200, [15018]=-400, [15031]=300, [15032]=300, [15153]=100, [15154]=200, [15221]=200, [15223]=400,
    [15240]=300, [15241]=200, [15270]=500, [15303]=100, [15304]=200, [15327]=300, [15329]=200, [15331]=300,
    [15349]=-200, [15373]=200, [15391]=300, [15393]=400, [15426]=600, [15428]=400, [15432]=200, [15457]=400,
    [15458]=600, [15576]=300, [15577]=200, [15617]=300, [15629]=200, [15633]=300, [15661]=300, [15662]=100,
    [15719]=200, [15737]=300, [15745]=100, [15759]=-500, [15877]=400, [15894]=-500, [15899]=600, [15941]=300,
    [15959]=700, [16072]=100, [16088]=300, [16092]=300, [16106]=400, [16107]=400, [16117]=-500, [16125]=100,
    [16155]=200, [16158]=-500, [16168]=100, [16179]=100, [16208]=100, [16360]=300, [16361]=300, [16375]=-800,
    [16376]=-1000, [17110]=200, [17577]=500, [17840]=200, [18500]=100, [18541]=200, [18626]=300, [18628]=200,
    [18629]=300, [18815]=100, [18883]=300, [18904]=300, [18905]=200, [19129]=100, [19763]=100, [19778]=100,
    [20642]=200, [20644]=100, [20743]=200, [21527]=4, [21567]=200, [21569]=1000, [21570]=1000, [21812]=300,
    [21813]=400, [22206]=400, [22207]=500, [22218]=400, [23040]=800, [23041]=800, [23042]=600, [23043]=600,
    [23044]=600, [23045]=800, [23046]=700, [23047]=700, [23048]=800, [23049]=600, [23050]=800, [23051]=700,
    [23052]=800, [23053]=700, [23054]=600, [23055]=800, [23056]=800, [23057]=800, [23058]=800, [23059]=800,
    [23060]=600, [23061]=600, [23062]=800, [23063]=800, [23064]=800, [23065]=600, [23066]=600, [23067]=600,
    [23068]=800, [23069]=700, [23070]=700, [23071]=800, [23072]=600, [23073]=800, [23074]=700, [23075]=800,
    [23076]=700, [23077]=600, [23078]=800, [23079]=800, [23080]=800, [23081]=800, [23082]=600, [23083]=600,
    [23084]=800, [23085]=700, [23086]=900, [23087]=600, [23088]=600, [23089]=600, [23090]=800, [23091]=700,
    [23092]=700, [23093]=800, [23094]=600, [23095]=800, [23096]=700, [23097]=1000, [23098]=700, [23099]=600,
    [23100]=800, [23101]=800, [23102]=800, [23103]=800, [23104]=600, [23105]=600, [23106]=800, [23107]=400,
    [23108]=400, [23109]=300, [23110]=300, [23111]=300, [23112]=400, [23113]=300, [23114]=300, [23115]=400,
    [23116]=300, [23117]=400, [23118]=300, [23119]=400, [23120]=300, [23121]=300, [23122]=400, [23123]=400,
    [23124]=400, [23125]=400, [23126]=400, [23127]=300, [23128]=300, [23129]=400, [23130]=400, [23131]=400,
    [23132]=300, [23134]=300, [23135]=400, [23136]=300, [23137]=300, [23138]=400, [23139]=300, [23140]=400,
    [23141]=300, [23142]=400, [23143]=300, [23144]=300, [23145]=400, [23146]=400, [23147]=400, [23148]=400,
    [23149]=300, [23150]=300, [23151]=400, [23152]=300, [23153]=400, [23154]=300, [23155]=300, [23156]=300,
    [23157]=600, [23158]=300, [23159]=400, [23160]=300, [23161]=300, [23162]=400, [23163]=300, [23164]=400,
    [23165]=300, [23166]=300, [23167]=400, [23168]=400, [23169]=400, [23170]=400, [23171]=300, [23172]=300,
    [23173]=400, [23174]=500, [23175]=500, [23176]=300, [23177]=300, [23178]=300, [23179]=500, [23180]=400,
    [23181]=400, [23182]=500, [23183]=300, [23184]=500, [23185]=400, [23186]=500, [23187]=400, [23188]=300,
    [23189]=500, [23190]=500, [23191]=500, [23192]=500, [23193]=500, [23194]=300, [23195]=300, [23196]=500,
    [23197]=500, [23198]=400, [23199]=300, [23200]=300, [23201]=300, [23202]=500, [23203]=400, [23204]=400,
    [23205]=500, [23206]=300, [23207]=500, [23208]=400, [23209]=500, [23210]=400, [23211]=300, [23212]=500,
    [23213]=500, [23214]=500, [23215]=500, [23216]=300, [23217]=300, [23218]=500, [23219]=400, [23220]=500,
    [23221]=300, [23222]=300, [23223]=300, [23224]=500, [23225]=500, [23226]=600, [23227]=400, [23228]=300,
    [23229]=500, [23230]=400, [23231]=500, [23232]=400, [23233]=300, [23234]=300, [23235]=500, [23236]=500,
    [23237]=500, [23238]=300, [23239]=300, [23240]=500, [23241]=600, [23242]=600, [23243]=500, [23244]=500,
    [23245]=500, [23246]=600, [23247]=500, [23248]=500, [23249]=600, [23250]=500, [23251]=600, [23252]=500,
    [23253]=600, [23254]=500, [23255]=500, [23256]=600, [23257]=600, [23258]=600, [23259]=600, [23260]=600,
    [23261]=500, [23262]=500, [23263]=600, [23264]=600, [23265]=600, [23266]=500, [23267]=500, [23268]=500,
    [23269]=600, [23270]=500, [23271]=500, [23272]=600, [23273]=500, [23274]=600, [23275]=500, [23276]=600,
    [23277]=500, [23278]=500, [23279]=600, [23280]=600, [23281]=600, [23282]=600, [23283]=500, [23284]=500,
    [23285]=600, [23286]=800, [23287]=700, [23288]=500, [23289]=500, [23290]=500, [23291]=600, [23292]=500,
    [23293]=500, [23294]=800, [23295]=500, [23296]=600, [23297]=500, [23298]=800, [23299]=500, [23300]=500,
    [23301]=500, [23302]=600, [23303]=600, [23304]=600, [23305]=500, [23306]=500, [23307]=600, [23308]=400,
    [23309]=400, [23310]=300, [23311]=300, [23312]=400, [23313]=400, [23314]=300, [23315]=300, [23316]=400,
    [23317]=300, [23318]=400, [23319]=300, [23320]=400, [23321]=300, [23322]=300, [23323]=400, [23324]=400,
    [23325]=400, [23326]=400, [23327]=400, [23328]=300, [23329]=300, [23330]=400, [23331]=400, [23332]=400,
    [23333]=300, [23334]=300, [23335]=300, [23336]=400, [23337]=300, [23338]=300, [23339]=400, [23340]=300,
    [23341]=400, [23342]=300, [23343]=400, [23344]=300, [23345]=300, [23346]=400, [23347]=400, [23348]=400,
    [23349]=400, [23350]=300, [23351]=300, [23352]=400, [23353]=600, [23354]=400, [23355]=300, [23356]=300,
    [23357]=300, [23358]=400, [23359]=500, [23360]=300, [23361]=300, [23362]=300, [23363]=400, [23364]=300,
    [23365]=500, [23366]=600, [23367]=300, [23368]=300, [23369]=400, [23370]=400, [23371]=500, [23372]=300,
    [23373]=300, [23374]=400, [23375]=800, [23376]=800, [23377]=600, [23378]=600, [23379]=600, [23380]=800,
    [23381]=700, [23382]=700, [23383]=800, [23384]=600, [23385]=800, [23386]=700, [23387]=800, [23388]=700,
    [23389]=600, [23390]=800, [23391]=800, [23392]=800, [23393]=800, [23394]=800, [23395]=600, [23396]=600,
    [23397]=800, [23398]=800, [23399]=800, [23400]=600, [23401]=600, [23402]=600, [23411]=700, [23418]=600,
    [23442]=400, [23443]=400, [23444]=300, [23445]=300, [23446]=300, [23447]=400, [23448]=300, [23449]=300,
    [23450]=400, [23451]=300, [23452]=400, [23453]=300, [23454]=400, [23455]=300, [23456]=300, [23457]=400,
    [23458]=400, [23459]=400, [23460]=400, [23461]=400, [23462]=300, [23463]=300, [23464]=400, [23485]=300,
    [23509]=500, [23510]=500, [23511]=300, [23512]=300, [23513]=300, [23514]=500, [23515]=400, [23516]=400,
    [23517]=500, [23518]=300, [23519]=500, [23520]=400, [23521]=500, [23522]=400, [23523]=300, [23524]=500,
    [23525]=500, [23526]=500, [23527]=500, [23528]=500, [23529]=300, [23530]=300, [23531]=500, [23537]=500,
    [23552]=300, [23576]=600, [23577]=600, [23578]=500, [23579]=500, [23580]=500, [23581]=600, [23582]=500,
    [23583]=500, [23584]=600, [23585]=500, [23586]=600, [23587]=500, [23588]=600, [23589]=500, [23590]=500,
    [23591]=600, [23592]=600, [23593]=600, [23594]=600, [23595]=600, [23596]=500, [23597]=500, [23598]=600,
    [23599]=600, [23611]=600, [23619]=500, [23643]=400, [23644]=400, [23645]=300, [23646]=300, [23647]=400,
    [23648]=400, [23649]=300, [23650]=300, [23651]=400, [23652]=300, [23653]=400, [23654]=300, [23655]=400,
    [23656]=300, [23657]=300, [23658]=400, [23659]=400, [23660]=400, [23661]=400, [23662]=400, [23663]=300,
    [23664]=300, [23665]=400, [23666]=400, [23667]=400, [23668]=300, [23669]=300, [23670]=300, [23671]=400,
    [23672]=300, [23673]=300, [23674]=400, [23675]=300, [23676]=400, [23677]=300, [23678]=400, [23679]=300,
    [23680]=300, [23681]=400, [23682]=400, [23683]=400, [23684]=400, [23685]=300, [23686]=300, [23687]=400,
    [23710]=600, [23711]=600, [23712]=600, [23713]=500, [23714]=400, [23715]=400, [23716]=400, [23717]=500,
    [23718]=400, [23719]=400, [23720]=400, [23721]=500, [23722]=900, [23723]=900, [23724]=900, [23725]=500,
    [23726]=300, [23727]=300, [23728]=300, [23729]=500, [23732]=600, [23733]=400, [23734]=400, [23735]=900,
    [23736]=300, [23742]=400, [23757]=400, [23758]=600, [23759]=600, [23760]=600, [23761]=600, [23764]=200,
    [23765]=400, [23766]=300, [23767]=300, [23768]=300, [23771]=400, [23772]=400, [23773]=300, [23774]=300,
    [23775]=300, [23778]=400, [23779]=900, [23780]=500, [23781]=500, [23782]=500, [23784]=300, [23785]=200,
    [23786]=300, [23787]=300, [23788]=300, [23789]=300, [25551]=600, [25552]=600, [25553]=600, [25554]=600,
    [25555]=700, [25556]=700, [25557]=700, [25558]=700, [25561]=600, [25562]=600, [25563]=600, [25564]=600,
    [25565]=600, [25566]=600, [25567]=600, [25568]=600, [25569]=400, [25570]=800, [25571]=400, [25572]=600,
    [25574]=300, [25575]=400, [25576]=600, [25577]=400, [25578]=300, [25579]=400, [25580]=400, [25581]=800,
    [25582]=800, [25583]=400, [25584]=400, [25588]=600, [25589]=600, [25590]=800, [25591]=800, [25593]=600,
    [25600]=700, [25609]=700, [25610]=700, [25611]=700, [25612]=700, [25613]=800, [25614]=800, [25615]=600,
    [25616]=600, [25617]=600, [25618]=600, [25629]=700, [25634]=700, [25642]=800, [25643]=600, [25661]=400,
    [25662]=400, [25665]=400, [25666]=400, [25667]=300, [25668]=300, [25682]=300, [25683]=300, [25684]=300,
    [25685]=300, [25686]=400, [25687]=400, [25688]=300, [25689]=300, [25690]=300, [25691]=300, [25702]=400,
    [25704]=400, [25707]=300, [25708]=300, [25718]=400, [25747]=200, [25748]=200, [25751]=200, [25752]=200,
    [25753]=100, [25754]=100, [25762]=400, [25763]=400, [25764]=400, [25765]=400, [25779]=200, [25780]=200,
    [25781]=400, [25782]=400, [25783]=200, [25784]=200, [25785]=100, [25786]=400, [25787]=300, [25788]=400,
    [25789]=400, [25794]=600, [25802]=400, [25803]=400, [25806]=400, [25807]=400, [25810]=400, [25811]=400,
    [25812]=500, [25813]=500, [25818]=400, [25819]=400, [25820]=500, [25821]=500, [25822]=400, [25823]=400,
    [25842]=600, [25844]=500, [25849]=600, [25853]=500, [25860]=400, [25861]=400, [25865]=400, [25866]=400,
    [25867]=200, [25868]=200, [25869]=900, [25870]=900, [25871]=600, [25872]=600, [25873]=400, [25874]=400,
    [25875]=600, [25876]=600, [25877]=400, [25878]=400, [25880]=400, [25895]=500, [25896]=500, [25927]=200,
    [25928]=200, [25931]=200, [25932]=200, [25935]=300, [25936]=300, [25937]=400, [25938]=400, [25940]=200,
    [25941]=200, [25942]=400, [25943]=400, [25944]=200, [25945]=200, [25948]=300, [25951]=300, [25962]=300,
    [25963]=300, [25983]=400, [26333]=700, [26334]=800, [26335]=800, [26336]=900, [26528]=400, [26531]=300,
    [26532]=300, [26624]=700, [26625]=800, [26626]=700, [26627]=800, [26628]=500, [26629]=600, [26630]=500,
    [26631]=600, [26632]=500, [26633]=600, [26634]=700, [26635]=800, [26636]=600, [26637]=700, [26638]=600,
    [26639]=700, [26640]=700, [26641]=800, [26642]=500, [26643]=600, [26644]=700, [26645]=800, [26646]=600,
    [26647]=700, [26648]=700, [26649]=800, [26650]=600, [26651]=700, [26652]=500, [26653]=600, [26654]=700,
    [26655]=800, [26656]=700, [26657]=800, [26658]=700, [26659]=800, [26660]=700, [26661]=800, [26662]=500,
    [26663]=600, [26664]=500, [26665]=600, [26668]=-1000, [26669]=-1200, [26670]=700, [26671]=700,
    [26672]=700, [26673]=700, [26674]=800, [26675]=800, [26676]=600, [26677]=600, [26678]=800, [26679]=800,
    [26698]=800, [26700]=700, [26702]=800, [26714]=1000, [26715]=1100, [26721]=800, [26725]=700, [26732]=1000,
    [26733]=700, [26734]=700, [26735]=800, [26736]=600, [26737]=600, [26740]=600, [26741]=700, [26742]=800,
    [26743]=900, [26744]=500, [26745]=600, [26746]=500, [26747]=600, [26748]=500, [26749]=600, [26750]=700,
    [26751]=800, [26752]=600, [26753]=700, [26754]=600, [26755]=700, [26756]=700, [26757]=800, [26758]=500,
    [26759]=600, [26760]=700, [26761]=800, [26762]=600, [26763]=700, [26764]=800, [26765]=1000, [26766]=600,
    [26767]=700, [26768]=500, [26769]=600, [26770]=700, [26771]=800, [26772]=700, [26773]=800, [26774]=700,
    [26775]=800, [26776]=700, [26777]=800, [26778]=500, [26779]=600, [26783]=800, [26785]=600, [26800]=400,
    [26801]=400, [26802]=400, [26803]=400, [26804]=200, [26805]=300, [26806]=200, [26807]=300, [26808]=200,
    [26809]=300, [26810]=400, [26811]=400, [26812]=300, [26813]=300, [26814]=300, [26815]=300, [26816]=400,
    [26817]=400, [26818]=500, [26819]=300, [26820]=400, [26821]=400, [26822]=300, [26823]=300, [26824]=400,
    [26825]=400, [26826]=300, [26827]=300, [26828]=200, [26829]=300, [26830]=400, [26831]=400, [26832]=400,
    [26833]=400, [26834]=400, [26835]=400, [26836]=400, [26837]=400, [26838]=200, [26839]=300, [26840]=200,
    [26841]=300, [26845]=-1600, [26846]=300, [26847]=300, [26848]=300, [26849]=300, [26850]=400, [26851]=400,
    [26852]=300, [26853]=300, [26854]=400, [26855]=400, [26868]=300, [26869]=300, [26871]=400, [26873]=300,
    [26874]=300, [26877]=400, [26878]=400, [26879]=300, [26880]=300, [26881]=300, [26882]=300, [26883]=300,
    [26884]=300, [26885]=300, [26886]=300, [26888]=300, [26891]=300, [26892]=300, [26893]=400, [26894]=300,
    [26895]=300, [26896]=900, [26897]=900, [26898]=300, [26899]=300, [26900]=400, [26901]=400, [26902]=200,
    [26903]=300, [26904]=200, [26905]=300, [26906]=200, [26907]=300, [26908]=500, [26909]=600, [26910]=300,
    [26911]=300, [26912]=300, [26913]=400, [26914]=300, [26915]=300, [26916]=200, [26917]=300, [26918]=400,
    [26919]=400, [26920]=300, [26921]=300, [26922]=400, [26923]=400, [26924]=300, [26925]=300, [26926]=200,
    [26927]=300, [26928]=300, [26929]=400, [26932]=400, [26933]=400, [26934]=400, [26935]=400, [26936]=200,
    [26937]=300, [26941]=400, [26943]=400, [26944]=300, [26945]=700, [26963]=1600, [26969]=300, [26970]=600,
    [26971]=400, [26976]=400, [26977]=500, [26978]=400, [26979]=400, [26980]=300, [26981]=300, [26982]=300,
    [26983]=300, [26984]=300, [26985]=300, [26986]=400, [26987]=500, [26988]=300, [26989]=400, [26990]=300,
    [26991]=400, [26992]=400, [26993]=500, [26994]=300, [26995]=300, [26996]=400, [26997]=500, [26998]=300,
    [26999]=400, [27000]=400, [27001]=500, [27002]=300, [27003]=400, [27004]=300, [27005]=300, [27006]=400,
    [27008]=400, [27009]=500, [27010]=400, [27011]=500, [27012]=400, [27013]=500, [27014]=300, [27015]=500,
    [27016]=300, [27017]=300, [27020]=-600, [27021]=-800, [27022]=400, [27023]=400, [27024]=400, [27025]=400,
    [27026]=500, [27027]=500, [27028]=300, [27029]=300, [27030]=500, [27031]=500, [27044]=400, [27045]=400,
    [27046]=400, [27047]=500, [27048]=300, [27049]=300, [27051]=500, [27052]=300, [27053]=400, [27054]=400,
    [27055]=500, [27056]=300, [27057]=300, [27058]=300, [27059]=300, [27060]=200, [27061]=300, [27062]=400,
    [27063]=500, [27064]=400, [27065]=500, [27066]=500, [27067]=600, [27068]=300, [27069]=400, [27070]=300,
    [27071]=300, [27072]=400, [27073]=500, [27074]=300, [27075]=400, [27076]=400, [27077]=500, [27078]=300,
    [27079]=400, [27080]=300, [27081]=300, [27082]=300, [27083]=300, [27084]=400, [27085]=500, [27086]=400,
    [27087]=500, [27088]=400, [27089]=500, [27090]=300, [27091]=300, [27095]=500, [27096]=300, [27105]=300,
    [27106]=300, [27107]=300, [27108]=300, [27109]=300, [27113]=400, [27114]=400, [27115]=400, [27116]=400,
    [27117]=500, [27118]=500, [27119]=300, [27120]=300, [27121]=300, [27122]=300, [27133]=400, [27136]=300,
    [27140]=500, [27152]=600, [27153]=600, [27154]=600, [27155]=600, [27156]=400, [27157]=500, [27158]=400,
    [27159]=500, [27160]=400, [27161]=500, [27162]=600, [27163]=600, [27164]=500, [27165]=500, [27166]=500,
    [27167]=500, [27168]=600, [27169]=600, [27170]=400, [27171]=400, [27172]=600, [27173]=600, [27174]=500,
    [27175]=500, [27176]=600, [27177]=600, [27178]=500, [27179]=500, [27180]=400, [27181]=500, [27182]=600,
    [27183]=600, [27184]=600, [27185]=600, [27186]=600, [27187]=600, [27188]=600, [27189]=600, [27190]=400,
    [27191]=500, [27192]=400, [27193]=500, [27196]=-1300, [27197]=-1500, [27198]=500, [27199]=500,
    [27200]=500, [27201]=500, [27202]=600, [27203]=600, [27204]=500, [27205]=500, [27206]=600, [27207]=600,
    [27220]=500, [27221]=500, [27222]=600, [27223]=500, [27227]=500, [27228]=500, [27229]=500, [27230]=600,
    [27231]=600, [27232]=500, [27233]=500, [27234]=600, [27235]=500, [27236]=500, [27237]=700, [27238]=800,
    [27239]=600, [27240]=700, [27241]=400, [27242]=500, [27243]=400, [27244]=500, [27245]=400, [27246]=500,
    [27247]=600, [27248]=600, [27249]=500, [27250]=500, [27251]=500, [27252]=500, [27253]=700, [27254]=800,
    [27255]=400, [27256]=500, [27257]=400, [27258]=600, [27259]=600, [27260]=600, [27261]=700, [27262]=800,
    [27263]=500, [27264]=500, [27265]=400, [27266]=500, [27267]=400, [27268]=500, [27269]=600, [27270]=600,
    [27271]=400, [27272]=600, [27273]=600, [27274]=600, [27275]=400, [27276]=500, [27280]=600, [27289]=500,
    [27295]=600, [27298]=500, [27299]=500, [27300]=500, [27301]=500, [27302]=600, [27303]=600, [27304]=500,
    [27305]=500, [27306]=500, [27307]=500, [27318]=2000, [27324]=500, [27328]=400, [27329]=400, [27330]=400,
    [27331]=400, [27332]=300, [27333]=300, [27334]=300, [27335]=300, [27336]=300, [27337]=300, [27338]=400,
    [27339]=400, [27340]=300, [27341]=300, [27342]=300, [27343]=300, [27344]=400, [27345]=400, [27346]=300,
    [27347]=300, [27348]=400, [27349]=400, [27350]=300, [27351]=300, [27352]=300, [27353]=500, [27354]=300,
    [27355]=300, [27356]=300, [27357]=300, [27358]=400, [27359]=400, [27360]=400, [27361]=400, [27362]=400,
    [27363]=400, [27364]=400, [27365]=400, [27366]=300, [27367]=300, [27368]=300, [27369]=300, [27372]=-500,
    [27373]=-700, [27374]=300, [27375]=300, [27376]=300, [27377]=300, [27378]=400, [27379]=400, [27380]=300,
    [27381]=300, [27382]=400, [27383]=400, [27396]=300, [27397]=300, [27398]=300, [27399]=300, [27400]=300,
    [27401]=300, [27402]=300, [27404]=400, [27405]=300, [27406]=300, [27407]=300, [27408]=300, [27410]=500,
    [27411]=500, [27412]=600, [27413]=400, [27414]=400, [27415]=300, [27416]=300, [27417]=300, [27418]=400,
    [27419]=400, [27420]=300, [27421]=400, [27422]=400, [27423]=400, [27424]=500, [27425]=300, [27426]=300,
    [27427]=300, [27428]=300, [27429]=300, [27430]=300, [27431]=400, [27432]=400, [27433]=300, [27434]=300,
    [27435]=400, [27436]=500, [27437]=500, [27438]=600, [27439]=300, [27440]=300, [27441]=300, [27442]=300,
    [27443]=400, [27444]=400, [27445]=400, [27446]=400, [27447]=400, [27448]=500, [27449]=300, [27450]=300,
    [27453]=400, [27454]=400, [27463]=300, [27466]=300, [27469]=300, [27470]=300, [27471]=300, [27472]=300,
    [27473]=400, [27474]=400, [27475]=300, [27476]=300, [27477]=300, [27478]=300, [27489]=300, [27490]=300,
    [27496]=400, [27497]=300, [27648]=600, [27649]=700, [27650]=500, [27663]=700, [27664]=700, [27665]=500,
    [27666]=500, [27667]=500, [27668]=700, [27669]=600, [27670]=600, [27671]=700, [27672]=500, [27673]=700,
    [27674]=600, [27675]=700, [27676]=600, [27677]=500, [27678]=700, [27679]=700, [27680]=700, [27681]=700,
    [27682]=700, [27683]=500, [27684]=800, [27685]=800, [27686]=600, [27687]=600, [27688]=600, [27689]=800,
    [27690]=700, [27691]=700, [27692]=800, [27693]=600, [27694]=800, [27695]=700, [27696]=800, [27697]=600,
    [27698]=600, [27699]=800, [27700]=800, [27701]=800, [27702]=800, [27703]=800, [27704]=600, [27705]=600,
    [27708]=700, [27709]=800, [27710]=800, [27711]=700, [27712]=800, [27713]=600, [27720]=800, [27722]=700,
    [27723]=700, [27724]=800, [27725]=600, [27728]=800, [27729]=800, [27730]=800, [27731]=600, [27732]=600,
    [27735]=500, [27736]=700, [27739]=800, [27740]=700, [27741]=700, [27742]=600, [27743]=500, [27744]=800,
    [27745]=800, [27746]=700, [27747]=700, [27748]=600, [27749]=600, [27750]=500, [27751]=500, [27752]=700,
    [27761]=600, [27762]=700, [27763]=500, [27764]=700, [27766]=700, [27768]=700, [27769]=700, [27770]=700,
    [27771]=500, [27772]=500, [27773]=700, [27774]=700, [27775]=500, [27776]=700, [27777]=600, [27779]=700,
    [27780]=700, [27781]=500, [27783]=800, [27785]=600, [27786]=500, [27801]=100, [27807]=400, [27808]=400,
    [27809]=200, [27810]=200, [27811]=200, [27812]=400, [27813]=300, [27814]=300, [27815]=400, [27816]=200,
    [27817]=400, [27818]=300, [27819]=400, [27820]=300, [27821]=200, [27822]=400, [27823]=400, [27824]=400,
    [27825]=400, [27826]=400, [27827]=200, [27828]=400, [27829]=400, [27830]=300, [27831]=300, [27832]=300,
    [27833]=400, [27834]=300, [27835]=300, [27836]=400, [27837]=300, [27838]=400, [27839]=300, [27840]=400,
    [27841]=300, [27842]=300, [27843]=400, [27844]=400, [27845]=400, [27846]=400, [27847]=400, [27848]=300,
    [27849]=300, [27850]=400, [27856]=400, [27858]=400, [27861]=600, [27862]=300, [27863]=300, [27864]=600,
    [27865]=300, [27868]=300, [27869]=300, [27870]=400, [27871]=300, [27874]=300, [27875]=400, [27876]=400,
    [27878]=300, [27881]=300, [27882]=300, [27883]=300, [27884]=200, [27886]=300, [27887]=300, [27888]=400,
    [27889]=400, [27890]=400, [27891]=300, [27892]=300, [27893]=200, [27894]=200, [27895]=300, [27896]=600,
    [27907]=300, [27908]=500, [27909]=200, [27910]=300, [27912]=300, [27913]=400, [27914]=400, [27916]=300,
    [27918]=400, [27920]=300, [27921]=300, [27924]=500, [27925]=200, [27926]=200, [27927]=300, [27928]=400,
    [27929]=400, [27930]=100, [27937]=300, [27943]=400, [27944]=400, [27945]=300, [27946]=300, [27947]=300,
    [27948]=400, [27949]=300, [27950]=300, [27951]=400, [27952]=300, [27953]=400, [27954]=300, [27955]=400,
    [27956]=300, [27957]=300, [27958]=400, [27959]=400, [27960]=400, [27961]=400, [27962]=400, [27963]=300,
    [27964]=500, [27965]=500, [27966]=300, [27967]=300, [27968]=300, [27969]=500, [27970]=400, [27971]=400,
    [27972]=500, [27973]=300, [27974]=500, [27975]=400, [27976]=500, [27977]=400, [27978]=300, [27979]=500,
    [27980]=500, [27981]=500, [27982]=500, [27983]=500, [27984]=300, [27985]=300, [27987]=400, [27988]=400,
    [27990]=400, [27991]=300, [27992]=300, [27994]=400, [27996]=500, [28005]=500, [28008]=500, [28009]=500,
    [28010]=500, [28011]=500, [28012]=300, [28013]=500, [28014]=500, [28015]=400, [28016]=500, [28017]=300,
    [28018]=400, [28019]=500, [28020]=500, [28021]=100, [28022]=300, [28025]=500, [28029]=400, [28030]=400,
    [28031]=300, [28032]=300, [28034]=300, [28035]=300, [28036]=400, [28037]=400, [28038]=300, [28039]=300,
    [28040]=300, [28041]=300, [28042]=400, [28043]=400, [28044]=300, [28046]=400, [28047]=400, [28048]=300,
    [28049]=400, [28050]=300, [28051]=300, [28052]=400, [28053]=400, [28055]=300, [28057]=400, [28058]=400,
    [28059]=300, [28061]=200, [28062]=200, [28064]=300, [28065]=400, [28066]=300, [28068]=500, [28071]=600,
    [28072]=600, [28073]=600, [28090]=600, [28091]=600, [28092]=400, [28093]=400, [28094]=400, [28095]=600,
    [28096]=500, [28097]=500, [28098]=600, [28099]=400, [28100]=600, [28101]=500, [28102]=600, [28103]=500,
    [28104]=400, [28105]=600, [28106]=600, [28107]=600, [28108]=600, [28109]=600, [28110]=400, [28111]=600,
    [28112]=600, [28113]=500, [28114]=500, [28115]=500, [28116]=600, [28117]=500, [28118]=500, [28119]=600,
    [28120]=500, [28121]=600, [28122]=500, [28123]=600, [28124]=500, [28125]=500, [28126]=600, [28127]=600,
    [28128]=600, [28129]=600, [28130]=600, [28131]=500, [28132]=500, [28135]=500, [28137]=400, [28138]=300,
    [28139]=400, [28141]=600, [28142]=500, [28144]=500, [28148]=500, [28151]=500, [28152]=500, [28153]=100,
    [28154]=500, [28155]=500, [28156]=600, [28157]=500, [28158]=600, [28159]=500, [28160]=500, [28161]=600,
    [28162]=600, [28163]=500, [28164]=500, [28165]=600, [28166]=600, [28168]=500, [28169]=500, [28170]=500,
    [28171]=400, [28172]=500, [28173]=600, [28174]=500, [28176]=600, [28177]=600, [28178]=500, [28179]=500,
    [28180]=400, [28181]=400, [28182]=500, [28184]=100, [28188]=400, [28190]=300, [28191]=500, [28192]=500,
    [28193]=600, [28194]=600, [28195]=400, [28196]=400, [28199]=600, [28200]=400, [28201]=700, [28205]=400,
    [28206]=400, [28207]=600, [28210]=300, [28214]=400, [28223]=400, [28224]=400, [28225]=300, [28226]=300,
    [28227]=400, [28228]=400, [28229]=300, [28230]=300, [28231]=400, [28232]=300, [28233]=400, [28234]=300,
    [28235]=400, [28236]=300, [28237]=300, [28238]=400, [28239]=400, [28240]=400, [28241]=400, [28242]=400,
    [28243]=300, [28244]=400, [28245]=400, [28246]=300, [28247]=300, [28248]=400, [28249]=400, [28250]=300,
    [28251]=300, [28252]=400, [28253]=300, [28254]=400, [28255]=300, [28256]=400, [28257]=300, [28258]=300,
    [28259]=400, [28260]=400, [28261]=400, [28262]=400, [28263]=400, [28264]=300, [28265]=300, [28266]=400,
    [28272]=100, [28273]=300, [28274]=300, [28275]=300, [28276]=300, [28277]=300, [28278]=300, [28279]=300,
    [28280]=400, [28281]=400, [28282]=300, [28284]=400, [28285]=300, [28286]=400, [28287]=400, [28288]=300,
    [28289]=300, [28290]=400, [28291]=300, [28292]=400, [28293]=300, [28294]=300, [28295]=400, [28296]=300,
    [28297]=500, [28298]=500, [28299]=500, [28300]=400, [28301]=400, [28304]=300, [28305]=500, [28306]=300,
    [28307]=300, [28308]=300, [28309]=300, [28310]=400, [28311]=300, [28312]=300, [28313]=600, [28314]=400,
    [28315]=400, [28316]=300, [28317]=300, [28318]=300, [28319]=300, [28320]=300, [28321]=400, [28322]=100,
    [28323]=400, [28327]=300, [28328]=400, [28329]=300, [28330]=300, [28332]=400, [28333]=400, [28334]=400,
    [28335]=300, [28336]=300, [28337]=500, [28338]=400, [28339]=400, [28340]=300, [28343]=400, [28344]=300,
    [28345]=200, [28346]=300, [28347]=400, [28427]=800, [28428]=900, [28446]=300, [28447]=400, [28456]=400,
    [28457]=600, [28459]=500, [28460]=500, [28462]=700, [28463]=700, [28464]=900, [28465]=1000, [28466]=500,
    [28467]=600,
};

-- Store TP from LandSandBoat sql/item_mods.sql (mod 73).
local lsb_store_tp_items = {
    [10278]=6, [10283]=5, [10285]=5, [10295]=1, [10416]=5, [10454]=4, [10455]=8, [10488]=5, [10490]=8,
    [10500]=10, [10552]=2, [10553]=4, [10554]=6, [10566]=3, [10571]=6, [10614]=4, [10681]=7, [10741]=5,
    [10750]=4, [10763]=-4, [10767]=4, [10772]=5, [10838]=5, [10846]=3, [10879]=7, [10899]=1, [10900]=3,
    [10901]=5, [10938]=3, [10978]=3, [11075]=8, [11082]=7, [11084]=8, [11095]=10, [11097]=10, [11114]=7,
    [11121]=6, [11125]=6, [11134]=9, [11135]=7, [11140]=8, [11162]=8, [11175]=5, [11182]=4, [11184]=5,
    [11195]=7, [11197]=7, [11214]=4, [11221]=4, [11234]=6, [11235]=5, [11240]=6, [11262]=4, [11282]=7,
    [11360]=5, [11416]=-7, [11424]=3, [11425]=4, [11432]=5, [11457]=-3, [11510]=5, [11523]=4, [11545]=2,
    [11548]=6, [11550]=2, [11597]=3, [11642]=4, [11695]=2, [11714]=1, [11729]=5, [11774]=3, [11775]=2,
    [11778]=1, [11779]=2, [11820]=4, [11828]=6, [11829]=7, [11874]=5, [11878]=2, [11879]=3, [11896]=-4,
    [11928]=2, [11929]=3, [11981]=5, [12019]=2, [12026]=2, [12028]=2, [12111]=2, [12112]=2, [12113]=2,
    [12147]=3, [12148]=3, [12149]=3, [12920]=-10, [14334]=6, [14337]=7, [14404]=9, [14437]=6, [14439]=7,
    [14511]=5, [14554]=6, [14557]=1, [14568]=5, [14590]=6, [14762]=1, [14813]=1, [14876]=8, [14878]=9,
    [15011]=3, [15098]=3, [15330]=5, [15332]=6, [15378]=1, [15392]=3, [15394]=4, [15493]=1, [15523]=1,
    [15543]=5, [15572]=4, [15629]=7, [15719]=7, [15722]=1, [15757]=4, [15817]=1, [15948]=-6, [16148]=2,
    [16179]=2, [16205]=5, [16207]=5, [16274]=2, [16280]=1, [16317]=3, [16343]=5, [16854]=5, [17801]=6,
    [17810]=8, [17822]=2, [17960]=-5, [17963]=1, [18114]=3, [18115]=1, [18121]=3, [18199]=1, [18446]=2,
    [18459]=5, [18460]=5, [18519]=-15, [18535]=4, [18595]=5, [18761]=1, [18793]=6, [18794]=7, [19041]=4,
    [19213]=2, [19739]=4, [19773]=3, [19778]=-5, [19799]=5, [20505]=5, [20506]=10, [20515]=10, [20518]=6,
    [20521]=4, [20522]=5, [20524]=4, [20543]=5, [20554]=5, [20594]=10, [20695]=10, [20805]=4, [20843]=10,
    [20851]=3, [20852]=4, [20858]=5, [20890]=10, [20935]=10, [20945]=3, [20977]=10, [20986]=5, [21025]=10,
    [21028]=8, [21041]=5, [21042]=6, [21049]=5, [21147]=10, [21170]=7, [21239]=4, [21240]=5, [21371]=3,
    [21391]=2, [21412]=2, [21421]=3, [21427]=6, [21431]=3, [21485]=10, [21527]=10, [21568]=3, [21654]=3,
    [21655]=5, [21694]=10, [21753]=10, [21960]=3, [21961]=5, [22117]=10, [22131]=10, [22134]=5, [22143]=10,
    [22204]=5, [22205]=7, [22280]=3, [22298]=5, [23074]=7, [23096]=11, [23103]=9, [23117]=4, [23118]=8,
    [23120]=4, [23141]=9, [23152]=10, [23163]=13, [23165]=13, [23185]=6, [23198]=5, [23229]=10, [23236]=10,
    [23252]=8, [23253]=7, [23277]=7, [23287]=9, [23296]=11, [23297]=10, [23302]=11, [23308]=2, [23342]=9,
    [23349]=6, [23371]=11, [23452]=8, [23453]=7, [23455]=8, [23520]=7, [23587]=9, [23588]=6, [23643]=4,
    [23677]=10, [23684]=7, [23711]=6, [23715]=10, [23719]=6, [23723]=8, [23727]=6, [23732]=8, [23733]=11,
    [23734]=12, [23735]=10, [23736]=10, [23755]=8, [23762]=11, [23769]=9, [23776]=10, [23783]=7, [25483]=3,
    [25484]=5, [25485]=7, [25489]=3, [25490]=5, [25491]=7, [25569]=6, [25572]=6, [25573]=7, [25574]=10,
    [25579]=3, [25580]=5, [25588]=3, [25589]=5, [25611]=6, [25612]=7, [25718]=3, [25779]=5, [25780]=8,
    [25781]=3, [25782]=5, [25786]=10, [25789]=7, [25818]=3, [25819]=5, [25842]=4, [25867]=5, [25868]=7,
    [25873]=5, [25874]=7, [25895]=7, [25896]=10, [25940]=3, [25941]=5, [26004]=4, [26027]=8, [26029]=7,
    [26035]=10, [26084]=5, [26115]=3, [26181]=5, [26182]=6, [26186]=5, [26190]=5, [26214]=-10, [26216]=5,
    [26321]=4, [26362]=4, [26421]=3, [26646]=5, [26647]=6, [26672]=6, [26673]=7, [26733]=4, [26734]=3,
    [26762]=9, [26763]=10, [26776]=7, [26777]=8, [26822]=7, [26823]=8, [26873]=10, [26898]=8, [26899]=9,
    [26920]=10, [26921]=12, [26924]=11, [26925]=12, [27024]=5, [27025]=6, [27046]=4, [27072]=8, [27073]=9,
    [27086]=8, [27087]=9, [27113]=6, [27114]=7, [27117]=6, [27118]=7, [27202]=7, [27203]=8, [27223]=4,
    [27230]=-4, [27231]=-5, [27233]=4, [27239]=6, [27240]=8, [27257]=9, [27258]=10, [27259]=8, [27260]=9,
    [27269]=9, [27270]=10, [27295]=7, [27300]=7, [27301]=8, [27302]=7, [27303]=8, [27350]=7, [27351]=8,
    [27364]=4, [27365]=5, [27376]=4, [27377]=5, [27382]=7, [27383]=8, [27433]=8, [27434]=8, [27447]=9,
    [27448]=10, [27541]=3, [27547]=3, [27608]=4, [27618]=2, [27649]=4, [27660]=1, [27729]=5, [27769]=5,
    [27773]=4, [27790]=7, [27818]=6, [27839]=7, [27888]=5, [27921]=4, [27954]=5, [27975]=7, [28009]=4,
    [28018]=5, [28019]=7, [28036]=3, [28037]=4, [28051]=5, [28052]=7, [28072]=8, [28081]=2, [28082]=1,
    [28101]=6, [28122]=7, [28161]=6, [28162]=5, [28176]=4, [28177]=5, [28193]=6, [28194]=5, [28210]=9,
    [28280]=5, [28292]=5, [28295]=3, [28298]=7, [28320]=5, [28323]=5, [28333]=7, [28338]=5, [28345]=5,
    [28366]=4, [28374]=5, [28375]=6, [28400]=5, [28402]=3, [28411]=4, [28442]=3, [28446]=4, [28447]=6,
    [28479]=4, [28493]=4, [28519]=5, [28520]=1, [28521]=1, [28530]=2, [28533]=2, [28579]=5, [28592]=5,
    [28628]=10,
};

local function get_item_store_tp(res)
    if res == nil then return 0; end

    -- Rose Strap has Store TP+4 normally and Campaign: Store TP+20.
    -- Resource descriptions contain both values, so generic max-value parsing
    -- incorrectly reads +20 everywhere. DPSTP intentionally uses the normal
    -- always-active value only.
    local sid = tonumber(res.Id) or 0;
    -- CatsEyeXI server stats first (every listed item: a missing stat is 0)
    local sv = dpbest and dpbest.server_stats and dpbest.server_stats[sid] or nil;
    if sv ~= nil then return tonumber(sv.store_tp) or 0; end
    local item_name = get_resource_text(res, 'Name'):lower();
    if item_name == 'rose strap' then
        return 4;
    end
    if lsb_store_tp_items[sid] ~= nil then
        return lsb_store_tp_items[sid];
    end

    local stp = 0;
    local fields = {
        'Description',
        'Description1',
        'Description2',
        'LogName',
    };

    for _, field in ipairs(fields) do
        local v = extract_store_tp_from_text(get_resource_text(res, field));
        if v > stp then stp = v; end
    end

    return stp;
end

local function get_item_haste(res)
    if res == nil then return 0; end

    -- CatsEyeXI server stats first (every listed item: a missing stat is 0), then the
    -- item's own text (what the CatsEyeXI client shows), then LSB item data only for
    -- negative haste (heavy armour; its text has no "Haste+"). LSB's positive values
    -- are retail numbers: CatsEyeXI changed many (Jokushu Haidate 5%, not LSB's 20%).
    local hid = tonumber(res.Id) or 0;
    local sv = dpbest and dpbest.server_stats and dpbest.server_stats[hid] or nil;
    if sv ~= nil then return tonumber(sv.haste) or 0; end

    local haste = 0;

    -- Description is the main source.  Extra fields are checked safely because
    -- resource layouts can differ slightly between Ashita builds.
    local fields = {
        'Description',
        'Description1',
        'Description2',
        'LogName',
    };

    for _, field in ipairs(fields) do
        local v = extract_haste_from_text(get_resource_text(res, field));
        if v > haste then haste = v; end
    end
    if haste == 0 and (lsb_gear_haste_items[hid] or 0) < 0 then
        haste = lsb_gear_haste_items[hid] / 100;
    end

    return haste;
end

local function detect_gear_haste()
    local total = 0;
    local pieces = {};

    -- FFXI equipment slots used by Ashita inventory:
    -- 0 Main, 1 Sub, 2 Range, 3 Ammo, 4 Head, 5 Body, 6 Hands,
    -- 7 Legs, 8 Feet, 9 Neck, 10 Waist, 11 Ear1, 12 Ear2,
    -- 13 Ring1, 14 Ring2, 15 Back.
    for slot = 0, 15 do
        local item, res = get_equipped_item(slot);
        if res ~= nil then
            local base_haste = get_item_haste(res);
            local augdata = decode_gear_augments(item);
            local aug_haste = augdata.haste;
            local aug_stp = augdata.store_tp;
            local aug_dw = augdata.dual_wield;
            local augments = augdata.decoded;
            local h = base_haste + aug_haste;

            if h ~= 0 then
                total = total + h;

                local item_name = get_resource_text(res, 'Name');
                if item_name == '' then
                    item_name = ('Item #%d'):format(res.Id or 0);
                end

                table.insert(pieces, {
                    id = res.Id or 0,
                    name = item_name,
                    haste = h,
                    base_haste = base_haste,
                    aug_haste = aug_haste,
                    augments = augments,
                });
            end
        end
    end

    -- set bonuses (server set table): once per set, by how many pieces are worn
    local SV = dpbest and dpbest.server_stats or nil;
    if SV ~= nil and SV.SETS ~= nil then
        local count = {};
        for slot = 0, 15 do
            local _, res = get_equipped_item(slot);
            local sv = res and SV[tonumber(res.Id) or 0] or nil;
            if sv and sv.set then count[sv.set] = (count[sv.set] or 0) + 1; end
        end
        for set, n in pairs(count) do
            local d = SV.SETS[set];
            local hb = d and d.b and d.b.haste or nil;
            if hb and n >= d.min then
                local h = hb[math.min(n - d.min + 1, #hb)] or 0;
                if h ~= 0 then
                    total = total + h;
                    table.insert(pieces, { id = 0, name = ('Set bonus (%d pieces)'):format(n), haste = h, base_haste = h, aug_haste = 0, augments = {} });
                end
            end
        end
    end

    -- Equipment haste caps at 25% for delay reduction, but retain raw total so
    -- we can show when the currently-equipped set exceeds the useful cap.
    return total, pieces;
end



local function detect_gear_dual_wield()
    local total = 0;
    local pieces = {};

    for slot = 0, 15 do
        local item, res = get_equipped_item(slot);
        if res ~= nil then
            local base_dw = get_item_dual_wield(res);
            local aug_dw, augments = decode_dual_wield_augment(item);
            local dw = base_dw + aug_dw;

            if dw > 0 then
                total = total + dw;

                local item_name = get_resource_text(res, 'Name');
                if item_name == '' then
                    item_name = ('Item #%d'):format(res.Id or 0);
                end

                table.insert(pieces, {
                    id = res.Id or 0,
                    name = item_name,
                    dual_wield = dw,
                    base_dw = base_dw,
                    aug_dw = aug_dw,
                    augments = augments,
                });
            end
        end
    end

    return total, pieces;
end

local function detect_gear_store_tp()
    local total = 0;
    local pieces = {};

    for slot = 0, 15 do
        local item, res = get_equipped_item(slot);
        if res ~= nil then
            local base_stp = get_item_store_tp(res);
            local aug_stp, augments = decode_store_tp_augment(item);
            local stp = base_stp + aug_stp;

            if stp > 0 then
                total = total + stp;

                local item_name = get_resource_text(res, 'Name');
                if item_name == '' then
                    item_name = ('Item #%d'):format(res.Id or 0);
                end

                table.insert(pieces, {
                    id = res.Id or 0,
                    name = item_name,
                    store_tp = stp,
                    base_stp = base_stp,
                    aug_stp = aug_stp,
                    augments = augments,
                });
            end
        end
    end

    return total, pieces;
end


-- "Occasionally attacks X times" weapons (Kraken Club and the like): LSB's swing
-- chances, from dpgeardb (item id table, else the item's own text).
local function get_oax_profile(item_id, name, desc)
    local G = EX.geardb;
    if G == nil or G.oax_max == nil then return nil; end
    local m = G.oax_max(item_id, name, desc);
    if m == nil then return nil; end
    local dist = {};
    for k, p in ipairs(G.OAX_DIST[m] or {}) do dist[k] = p / 100; end
    return { max = m, distribution = dist, label = ('attacks 1-%d times'):format(m) };
end

-- dpstp extras (Martial Arts, delay %, rolls, ...) live in one table: this
-- file is close to Lua's 200-local limit for the main chunk.

-- "Plan as" another job / sub job / level (Equipment tab; dpbest.params.plan_*).
-- Only the Best calculations use it (EX.use_plan is on while they run): your live
-- HUD numbers always use your real job.
EX.use_plan = false;
function EX.player()
    local p = AshitaCore:GetMemoryManager():GetPlayer();
    local P = dpbest and dpbest.params or nil;
    if not EX.use_plan or p == nil or P == nil or (P.plan_job == nil and P.plan_sub == nil and P.plan_level == nil) then return p; end
    local mj = P.plan_job or p:GetMainJob();
    local lv = P.plan_level or p:GetMainJobLevel();
    local sj = P.plan_sub;
    if sj == nil then sj = p:GetSubJob(); end
    local sl = (sj or 0) > 0 and math.max(1, math.floor(lv / 2)) or 0;
    local over = {
        GetMainJob = function() return mj; end,
        GetMainJobLevel = function() return lv; end,
        GetSubJob = function() return sj; end,
        GetSubJobLevel = function() return sl; end,
    };
    return setmetatable({}, { __index = function(_, k)
        if over[k] then return over[k]; end
        local v = p[k];
        if type(v) == 'function' then return function(_, ...) return v(p, ...); end end
        return v;
    end });
end

-- Food (dpfood.lua: CatsEyeXI server values). The Food buff doesn't say which food,
-- so the item-use action packet records it; /dpstp food <name> sets it by hand.
do
    local ok, m = pcall(require, 'dpfood');
    EX.dpfood = (ok and type(m) == 'table') and m or nil;
    -- TP after a weaponskill: in-game check of the model's rule
    local okr, r = pcall(require, 'dpwsret');
    EX.wsret = (okr and type(r) == 'table') and r or nil;
end
EX.BUFF_FOOD = 251;
EX.food = { id = nil, expires = 0 };

-- Weapon skill ids (Ashita item resource .Skill).
EX.SKILL_H2H = 1;
EX.TWO_HANDED_SKILLS = { [4] = true, [6] = true, [7] = true, [8] = true, [10] = true, [12] = true }; -- GS, Scythe, Polearm, GA, GKT, Staff

-- Gear that changes delay by a percentage (LSB mod DELAYP, item_mods.sql).
-- Applies to both attack speed and TP per hit.
EX.DELAYP_ITEMS = {
    [19024] = -3,   -- Sword Strap
    [21425] =  5,   -- Lentus Grip
};

-- Gear with Martial Arts (LSB mod MARTIAL_ARTS, in delay units).
EX.MARTIAL_ARTS_ITEMS = {
    [11085] = 5,  [11602] = 10, [11734] = 10, [19008] = 20, [19077] = 30, [19097] = 40,
    [19629] = 50, [19727] = 50, [19836] = 55, [19965] = 55, [20484] = 55, [20485] = 55,
    [20511] = 55, [20517] = 3,  [20519] = 5,  [20526] = 20, [23153] = 7,  [23303] = 11,
    [25576] = 13, [26080] = 10, [26081] = 13, [26900] = 5,  [26901] = 6,  [27096] = 5,
    [27271] = 10, [27272] = 11,
};

local function get_equipped_slot_info(slot)
    local _, res = get_equipped_item(slot);
    if res == nil then return nil; end
    local name = get_resource_text(res, 'Name');
    if name == '' then name = ('Item #%d'):format(res.Id or 0); end
    return { id = res.Id or 0, name = name, delay = tonumber(res.Delay or 0) or 0 };
end

local function get_weapon_info(slot)
    local _, res = get_equipped_item(slot);
    if res == nil then
        return nil;
    end

    -- Ashita item resources expose Delay for weapons.
    local delay = tonumber(res.Delay or 0) or 0;
    if delay <= 0 then
        return nil;
    end

    local name = res.Name and res.Name[1] or nil;
    if name == nil or name == '' then
        name = ('Item #%d'):format(res.Id or 0);
    end

    local skill = tonumber(res.Skill or 0) or 0;
    local h2h = (skill == EX.SKILL_H2H);
    -- Prefer the server's delay; the client lists hand-to-hand delay as (real - 240).
    local sv = dpbest and dpbest.server_stats and dpbest.server_stats[res.Id or 0] or nil;
    local client_h2h = h2h and (sv == nil or tonumber(sv.y) == nil) and delay < 480;
    if sv and tonumber(sv.y) then delay = tonumber(sv.y);
    elseif client_h2h then delay = delay + 240; end
    -- damage: the server's; the client lists hand-to-hand damage +3 (the fists' own +3,
    -- which LSB adds per hit - see dpbest main_dmg)
    local damage = tonumber(res.Damage or 0) or 0;
    if sv and tonumber(sv.d) then damage = tonumber(sv.d);
    elseif h2h then damage = math.max(0, damage - 3); end

    return {
        id    = res.Id or 0,
        name  = name,
        delay = delay,
        damage = damage,
        skill = skill,
        h2h   = h2h,
        two_handed = EX.TWO_HANDED_SKILLS[skill] == true,
        oax   = get_oax_profile(res.Id or 0, name, get_resource_text(res, 'Description')),
    };
end

-- Bare fists: LSB's default delay for an empty main hand.
function EX.unarmed_weapon_info()
    return { id = 0, name = 'Unarmed', delay = 480, damage = 0, skill = EX.SKILL_H2H, h2h = true, two_handed = false };
end

-- TP per hit, matching LandSandBoat scripts/combat/basic/tp.lua.
-- Retail (post-2014) player formula:
local function base_tp_retail(delay)
    delay = math.max(0, math.floor(delay));
    local tp;
    if delay > 900 then     tp = 173 + (delay - 900) * 28 / 360;
    elseif delay > 720 then tp = 161 + (delay - 720) * 24 / 360;
    elseif delay > 630 then tp = 154 + (delay - 630) * 28 / 360;
    elseif delay > 540 then tp = 149 + (delay - 540) * 20 / 360;
    elseif delay > 180 then tp = 61 + (delay - 180) * 88 / 360;
    else                    tp = 61 + (delay - 180) * 63 / 360; end
    return math.floor(tp);
end

-- Original / era formula (LSB modules/era "soa_tp_gain", used by 75-era servers):
local function base_tp_era(delay)
    delay = math.max(0, math.floor(delay));
    local tp;
    if delay > 530 then     tp = 145 + (delay - 530) * 35 / 470;
    elseif delay > 480 then tp = 130 + (delay - 480) * 15 / 50;
    elseif delay > 450 then tp = 115 + (delay - 450) * 15 / 30;
    elseif delay > 180 then tp = 50 + (delay - 180) * 65 / 270;
    else                    tp = 50 + (delay - 180) * 15 / 180; end
    return math.floor(tp);
end

-- Which formula the server uses is learned from real TP gains (see
-- tp_calibrate); /dpstp formula retail|era|auto overrides it.
local tp_calib = { retail = 0, era = 0 };

local function active_tp_formula()
    if state.tp_formula == 'retail' or state.tp_formula == 'era' then
        return state.tp_formula, 'manual';
    end
    if tp_calib.era >= tp_calib.retail + 3 then return 'era', 'auto'; end
    if tp_calib.retail >= tp_calib.era + 3 then return 'retail', 'auto'; end
    return 'retail', 'guess';
end

local function base_tp_from_delay(delay)
    if active_tp_formula() == 'era' then return base_tp_era(delay); end
    return base_tp_retail(delay);
end

-- LSB: floor(baseTP * (1 + StoreTP / 100)) - one floor, not two.
local function tp_with_stp(base_tp, stp)
    return math.floor(base_tp * (1 + (stp / 100)));
end


local JOB_SAM = 12;
local JOB_NIN = 13;
local JOB_BLU = 16;
local JOB_DNC = 19;
local JOB_THF = 6;

-- Blue Mage Dual Wield trait spells. Values are BLU job-trait points.
-- 8 / 16 / 24 / 32 points grant DW I / II / III / IV.
local calc_cache_reset; -- set once the calculation cache exists
local blu_slot_change_hook; -- set once the saved BLU set helpers exist

local blu_dw_trait_spells = {
    ['animating wail']      = 4,
    ['blazing bound']       = 4,
    ['quad. continuum']     = 4,
    ['quadratic continuum'] = 4, -- alternate/full-name safety
    ['delta thrust']        = 4,
    ['mortal ray']          = 4,
    ['barbed crescent']     = 4,
    ['molting plumage']     = 8,
};

-- Resource IDs are used as the primary check so BLU Dual Wield still works if
-- a client/resource pack spells or abbreviates a spell name differently.
local blu_dw_trait_spell_ids = {
    [657] = 4, -- Blazing Bound
    [661] = 4, -- Animating Wail
    [673] = 4, -- Quad. Continuum
    [682] = 4, -- Delta Thrust
    [686] = 4, -- Mortal Ray
    [699] = 4, -- Barbed Crescent
    [715] = 8, -- Molting Plumage
};

-- Blue Mage Store TP trait spells. Uses the same equipped-spell reader as
-- BLU Dual Wield, so the packet/reset method can detect both traits together.
-- Each spell contributes trait points; every 8 points advances one Store TP tier.
local blu_stp_trait_spells = {
    ['sickle slash']   = 4,
    ['tail slap']      = 4,
    ['fantod']         = 4,
    ['sudden lunge']   = 4,
    ['diffusion ray']  = 8,
};

-- Uses the same client buffer/signature approach as Ashita v4's official
-- BluSets addon. This is read-only: DPSTP never sends BLU equip packets.
local blu_spell_reader = {
    initialized = false,
    offset_ptr = nil,
    error = nil,
    last_source = nil,
    packet_cache = nil,
    packet_102_count = 0,
    packet_102_last_size = 0,
    packet_102_last_job = nil,
    packet_102_last_sub = nil,
    packet_102_last_spellid = nil,
    packet_102_last_raw = nil,
    scan_offset = nil,
    scan_last_matches = nil,
    auto_scan_last_try = 0,
    last_good_spells = nil,
};

-- Converts the 20 raw BLU spell-slot bytes into resource-backed spell entries.
local function decode_blu_spell_slots(raw)
    local result = {};
    if raw == nil then return result; end

    for i = 1, 20 do
        local raw_id = tonumber(raw[i]) or 0;
        if raw_id ~= 0 then
            local spell = AshitaCore:GetResourceManager():GetSpellById(raw_id + 512);
            local name = '';
            if spell ~= nil and spell.Name ~= nil then
                name = spell.Name[1] or '';
            end
            result[#result + 1] = {
                slot = i,
                raw_id = raw_id,
                id = raw_id + 512,
                name = name,
            };
        end
    end

    return result;
end

-- CatsEyeXI / older client fallback:
-- Packet 0x102 (Extended Equip) contains the complete 20-slot BLU spell set.
-- If the current client executable does not match Ashita's BluSets memory
-- signature, DPSTP can learn the exact spell set from the next BLU spell
-- change and then keep it updated from later 0x102 packets.
local function packet_u8(data, offset)
    if data == nil then return nil; end
    local ok, value = pcall(function()
        -- Ashita v4 packet data is a Lua string. struct.unpack offsets are
        -- 1-based, so packet byte offset 0x08 is read at position 0x09.
        return struct.unpack('B', data, offset + 1);
    end);
    if not ok then return nil; end
    return tonumber(value);
end

local function cache_blu_spells_from_packet(e)
    if e == nil or e.id ~= 0x0102 or e.data == nil then return; end

    blu_spell_reader.packet_102_count = blu_spell_reader.packet_102_count + 1;
    blu_spell_reader.packet_102_last_size = tonumber(e.size) or #e.data;

    -- 0x102 Extended Equip layout used by the game / Ashita BluSets:
    -- 0x04 SpellId, 0x08 JobId, 0x09 IsSubJob, 0x0C..0x1F Spells[20].
    local job_id = packet_u8(e.data, 0x08);
    local is_sub = packet_u8(e.data, 0x09);
    local spell_id = packet_u8(e.data, 0x04);

    blu_spell_reader.packet_102_last_job = job_id;
    blu_spell_reader.packet_102_last_sub = is_sub;
    blu_spell_reader.packet_102_last_spellid = spell_id;

    local raw = {};
    for i = 1, 20 do
        raw[i] = packet_u8(e.data, 0x0B + i) or 0;
    end
    blu_spell_reader.packet_102_last_raw = raw;

    -- JobId 0x10 / 16 is BLU. Ignore PUP and other extended-equip packets.
    if job_id ~= JOB_BLU then return; end

    -- A normal 0x102 spell change only carries the manipulated slot; the
    -- other 19 entries are usually zero. Preserve previously learned slots
    -- instead of replacing the whole cache on every packet.
    local cache = blu_spell_reader.packet_cache;
    local is_subjob = (is_sub or 0) ~= 0;
    if cache == nil or cache.is_subjob ~= is_subjob then
        cache = {
            raw = {},
            known = {},
            is_subjob = is_subjob,
            captured_at = os.clock(),
        };
        for i = 1, 20 do
            cache.raw[i] = 0;
            cache.known[i] = false;
        end
        blu_spell_reader.packet_cache = cache;
    end

    -- The slot being manipulated is the one non-zero entry in Spells[20].
    -- When setting, SpellId is the new spell id. When unsetting, SpellId is
    -- zero and the non-zero Spells entry identifies the slot being cleared.
    local changed_slot = nil;
    for i = 1, 20 do
        if (raw[i] or 0) ~= 0 then
            changed_slot = i;
            break;
        end
    end

    if changed_slot ~= nil then
        if blu_slot_change_hook ~= nil then blu_slot_change_hook(is_subjob, changed_slot, spell_id); end
        cache.raw[changed_slot] = tonumber(spell_id) or 0;
        cache.known[changed_slot] = true;
        cache.last_changed_slot = changed_slot;
        cache.last_changed_spell = tonumber(spell_id) or 0;
    end

    cache.captured_at = os.clock();
    blu_spell_reader.last_source = 'packet';
end

-- CatsEyeXI diagnostic / fallback scanner.
-- Uses packet-learned slot values as fingerprints and searches a bounded
-- region following the inventory state pointer for the complete 20-byte BLU
-- spell array. This is read-only and runs only when /dpstp bluscan is used.
local function get_blu_inventory_base_ptr()
    local ok, ptr = pcall(function()
        local invptr = AshitaCore:GetPointerManager():Get('inventory');
        if invptr == nil or invptr == 0 then return 0; end
        local p = ashita.memory.read_uint32(invptr);
        if p == nil or p == 0 then return 0; end
        p = ashita.memory.read_uint32(p);
        return tonumber(p) or 0;
    end);
    if not ok then return 0; end
    return tonumber(ptr) or 0;
end

local function raw_slots_score(raw)
    if raw == nil then return -999, 0, 0; end
    local valid = 0;
    local nonzero = 0;
    for i = 1, 20 do
        local id = tonumber(raw[i]) or 0;
        if id ~= 0 then
            nonzero = nonzero + 1;
            local spell = AshitaCore:GetResourceManager():GetSpellById(id + 512);
            if spell ~= nil and spell.Name ~= nil and (spell.Name[1] or '') ~= '' then
                valid = valid + 1;
            end
        end
    end
    -- Real set arrays should resolve nearly every nonzero byte to a spell.
    local score = (valid * 10) - ((nonzero - valid) * 20);
    return score, valid, nonzero;
end

local function scan_blu_spell_memory()
    local cache = blu_spell_reader.packet_cache;
    if cache == nil or cache.raw == nil or cache.known == nil then
        return false, 'No learned BLU slots yet. Change 2-3 BLU spell slots first.';
    end

    local fingerprints = {};
    for i = 1, 20 do
        if cache.known[i] and (tonumber(cache.raw[i]) or 0) ~= 0 then
            fingerprints[#fingerprints + 1] = { slot = i, value = tonumber(cache.raw[i]) or 0 };
        end
    end
    if #fingerprints < 2 then
        return false, 'Need at least 2 learned nonzero BLU slots before scanning.';
    end

    local base = get_blu_inventory_base_ptr();
    if base == 0 then
        return false, 'Inventory base pointer unavailable.';
    end

    -- Bounded search chosen to be large enough for the inventory state block
    -- without doing an unrestricted process-memory scan.
    local SEARCH_SIZE = 0x40000; -- 256 KiB
    local CHUNK = 0x4000;        -- 16 KiB
    local matches = {};

    local offset = 0;
    while offset < SEARCH_SIZE do
        local want = math.min(CHUNK + 19, SEARCH_SIZE - offset);
        local ok, bytes = pcall(function()
            return ashita.memory.read_array(base + offset, want);
        end);
        if ok and bytes ~= nil then
            local max_start = want - 19;
            for local_idx = 0, max_start - 1 do
                local good = true;
                for _, fp in ipairs(fingerprints) do
                    -- read_array tables are 1-based; slot 1 lives at +0.
                    local b = tonumber(bytes[local_idx + fp.slot]) or -1;
                    if b ~= fp.value then
                        good = false;
                        break;
                    end
                end
                if good then
                    local raw = {};
                    for i = 1, 20 do
                        raw[i] = tonumber(bytes[local_idx + i]) or 0;
                    end
                    local score, valid, nonzero = raw_slots_score(raw);
                    matches[#matches + 1] = {
                        offset = offset + local_idx,
                        raw = raw,
                        score = score,
                        valid = valid,
                        nonzero = nonzero,
                    };
                end
            end
        end
        offset = offset + CHUNK;
    end

    table.sort(matches, function(a, b)
        if a.score == b.score then return a.offset < b.offset; end
        return a.score > b.score;
    end);
    blu_spell_reader.scan_last_matches = matches;

    if #matches == 0 then
        return false, ('No fingerprint match in +0x00000..+0x%05X from inventory base.'):format(SEARCH_SIZE - 1);
    end

    local best = matches[1];
    -- Require a convincing candidate: all nonzero values valid, at least the
    -- learned fingerprint count, and preferably several spells in the array.
    if best.valid == best.nonzero and best.valid >= #fingerprints and best.valid >= 3 then
        blu_spell_reader.scan_offset = best.offset;
        return true, best;
    end

    return false, best;
end

local function read_blu_spells_from_scan_offset()
    if blu_spell_reader.scan_offset == nil then return nil; end
    local base = get_blu_inventory_base_ptr();
    if base == 0 then return nil; end
    local ok, raw = pcall(function()
        return ashita.memory.read_array(base + blu_spell_reader.scan_offset, 0x14);
    end);
    if not ok or raw == nil then return nil; end
    return decode_blu_spell_slots(raw);
end

local function print_blu_memory_scan()
    print(chat.header(addon.name):append(chat.message('CatsEyeXI BLU memory fingerprint scan:')));

    local cache = blu_spell_reader.packet_cache;
    if cache ~= nil and cache.known ~= nil then
        local fps = {};
        for i = 1, 20 do
            if cache.known[i] and (tonumber(cache.raw[i]) or 0) ~= 0 then
                fps[#fps + 1] = ('%d=%d'):format(i, tonumber(cache.raw[i]) or 0);
            end
        end
        print(chat.message('  Fingerprints: ' .. (#fps > 0 and table.concat(fps, ', ') or 'none')));
    end

    print(chat.message('  Scanning 256 KiB from the inventory state pointer...'));
    local ok, result = scan_blu_spell_memory();
    if ok then
        print(chat.success(('  Candidate FOUND at offset +0x%X | valid spells: %d/%d'):format(
            result.offset or 0, result.valid or 0, result.nonzero or 0)));
        local spells = decode_blu_spell_slots(result.raw);
        for _, spell in ipairs(spells) do
            print(chat.message(('    %02d: %s  (raw %d)'):format(spell.slot, spell.name, spell.raw_id)));
        end
        print(chat.success('  DPSTP will use this memory offset for immediate BLU spell reads this session.'));
    else
        if type(result) == 'table' then
            print(chat.warning(('  Best candidate +0x%X | valid spells: %d/%d | score %d'):format(
                result.offset or 0, result.valid or 0, result.nonzero or 0, result.score or 0)));
            local spells = decode_blu_spell_slots(result.raw);
            for _, spell in ipairs(spells) do
                print(chat.message(('    %02d: %s  (raw %d)'):format(spell.slot, spell.name, spell.raw_id)));
            end
        else
            print(chat.error('  ' .. tostring(result)));
        end
    end
end

local function init_blu_spell_reader()
    if blu_spell_reader.initialized then
        return blu_spell_reader.offset_ptr ~= nil;
    end

    blu_spell_reader.initialized = true;

    local ok, result = pcall(function()
        local addr = ashita.memory.find(
            0, 0,
            'C1E1032BC8B0018D????????????B9????????F3A55F5E5B',
            10, 0
        );
        if addr == nil or addr == 0 then
            return nil;
        end
        return ffi.cast('uint32_t*', addr);
    end);

    if ok and result ~= nil then
        blu_spell_reader.offset_ptr = result;
        return true;
    end

    blu_spell_reader.error = ok and 'BLU spell memory signature not found.' or tostring(result);
    return false;
end

-- Most reliable source: the server sends the full 20-slot BLU set in packet
-- 0x044 (Job=16, IsSubJob, SetSpells[20] at 0x08) on every zone-in, job change
-- and after every spell you set or remove. Stored separately for main and sub BLU.
blu_spell_reader.server_sets = { main = nil, sub = nil };
blu_spell_reader.saved_owner = nil;

-- The set is saved per character, so reloading the addon (or logging in with it
-- loaded late) still knows your spells without having to re-set them.
local function blu_owner()
    local ok, name = pcall(function() return AshitaCore:GetMemoryManager():GetParty():GetMemberName(0); end);
    if not ok or name == nil or name == '' then return nil; end
    return name;
end

local function blu_sets_file(name)
    return ('%s/blu_set_%s.lua'):format(addon.path, name);
end

local function save_blu_sets()
    local name = blu_owner();
    if name == nil then return; end
    pcall(function()
        local f = io.open(blu_sets_file(name), 'w');
        if f == nil then return; end
        local function ser(set)
            if set == nil then return 'nil'; end
            local parts = {};
            for i = 1, 20 do parts[i] = tostring(tonumber(set.raw[i]) or 0); end
            return ('{ raw = { %s }, t = %d }'):format(table.concat(parts, ', '), tonumber(set.t) or 0);
        end
        f:write(('return { main = %s, sub = %s }\n'):format(ser(blu_spell_reader.server_sets.main), ser(blu_spell_reader.server_sets.sub)));
        f:close();
    end);
end

local function load_blu_sets()
    local name = blu_owner();
    if name == nil or name == blu_spell_reader.saved_owner then return; end
    blu_spell_reader.saved_owner = name;
    local ok, data = pcall(dofile, blu_sets_file(name));
    if not ok or type(data) ~= 'table' then return; end
    for _, role in ipairs({ 'main', 'sub' }) do
        local set = data[role];
        -- Never let an old saved copy replace a set the server already sent this session.
        if blu_spell_reader.server_sets[role] == nil and type(set) == 'table' and type(set.raw) == 'table' then
            blu_spell_reader.server_sets[role] = { raw = set.raw, t = set.t, saved = true };
        end
    end
end

-- Keep the saved set in step with spell changes you make (0x102 out), in case
-- the server does not echo the full set back.
local function apply_blu_slot_change(is_subjob, slot, spell_raw)
    local role = is_subjob and 'sub' or 'main';
    local set = blu_spell_reader.server_sets[role];
    if set == nil or slot == nil or slot < 1 or slot > 20 then return; end
    set.raw[slot] = tonumber(spell_raw) or 0;
    save_blu_sets();
    if calc_cache_reset ~= nil then calc_cache_reset(); end
end

blu_slot_change_hook = apply_blu_slot_change;

local function capture_blu_set_packet(e)
    if e == nil or e.id ~= 0x044 or e.data == nil then return; end
    local job_id = packet_u8(e.data, 0x04);
    if job_id ~= JOB_BLU then return; end
    local is_sub = (packet_u8(e.data, 0x05) or 0) ~= 0;
    local raw = {};
    for i = 1, 20 do
        raw[i] = packet_u8(e.data, 0x07 + i) or 0;
    end
    blu_spell_reader.saved_owner = blu_owner() or blu_spell_reader.saved_owner;
    blu_spell_reader.server_sets[is_sub and 'sub' or 'main'] = { raw = raw, t = os.time() };
    save_blu_sets();
    if calc_cache_reset ~= nil then calc_cache_reset(); end
end

local function get_set_blu_spells()
    local player = AshitaCore:GetMemoryManager():GetPlayer();
    if player == nil then
        return {}, 'Player memory unavailable.';
    end

    local main_job = player:GetMainJob() or 0;
    local sub_job = player:GetSubJob() or 0;
    if main_job ~= JOB_BLU and sub_job ~= JOB_BLU then
        return {}, 'BLU is not main job or support job.';
    end

    load_blu_sets();
    local server_set = blu_spell_reader.server_sets[(main_job == JOB_BLU) and 'main' or 'sub'];
    if server_set ~= nil then
        blu_spell_reader.last_source = server_set.saved and 'saved (from your last session)' or 'server';
        return decode_blu_spell_slots(server_set.raw), nil;
    end

    -- If a CatsEye-specific offset has been discovered this session, use it
    -- before the retail signature path.
    local scanned = read_blu_spells_from_scan_offset();
    if scanned ~= nil then
        blu_spell_reader.last_source = 'memory-scan';
        blu_spell_reader.last_good_spells = scanned;
        return scanned, nil;
    end

    -- Preferred path: direct read using Ashita BluSets' current signature.
    if init_blu_spell_reader() then
        local ok, spells_or_err = pcall(function()
            local ptr = ashita.memory.read_uint32(AshitaCore:GetPointerManager():Get('inventory'));
            if ptr == nil or ptr == 0 then return {}; end

            ptr = ashita.memory.read_uint32(ptr);
            if ptr == nil or ptr == 0 then return {}; end

            local offset = tonumber(blu_spell_reader.offset_ptr[0]) or 0;
            local spell_offset = (main_job == JOB_BLU) and 0x04 or 0xA0;
            local raw = T(ashita.memory.read_array(ptr + offset + spell_offset, 0x14));
            return decode_blu_spell_slots(raw);
        end);

        if ok and spells_or_err ~= nil then
            -- Do not accept an obviously empty/stale buffer as a successful
            -- read while BLU is active. Private-server clients can leave this
            -- buffer stale until the BLU/equipment UI has initialized it.
            -- If it contains real spell entries, use it immediately; this is
            -- the same buffer read used by Ashita v4 BluSets.
            if #spells_or_err > 0 then
                blu_spell_reader.last_source = 'memory';
                blu_spell_reader.last_good_spells = spells_or_err;
                return spells_or_err, nil;
            end
            blu_spell_reader.error = 'BLU spell buffer is currently empty/stale.';
        else
            blu_spell_reader.error = tostring(spells_or_err);
        end
    end

    -- CatsEyeXI fallback: once we have learned at least two non-zero BLU
    -- slots from normal spell-set changes, automatically fingerprint-scan the
    -- client spell array. This removes the need to run /dpstp bluscan manually.
    -- The scan is throttled because it is only a recovery path for clients
    -- where the normal BluSets signature cannot read the current set.
    local cache_for_scan = blu_spell_reader.packet_cache;
    if cache_for_scan ~= nil and cache_for_scan.known ~= nil then
        local learned = 0;
        for i = 1, 20 do
            if cache_for_scan.known[i] and (tonumber(cache_for_scan.raw[i]) or 0) ~= 0 then
                learned = learned + 1;
            end
        end
        if learned >= 2 and (os.clock() - (blu_spell_reader.auto_scan_last_try or 0)) >= 2.0 then
            blu_spell_reader.auto_scan_last_try = os.clock();
            local found = scan_blu_spell_memory();
            if found then
                local auto_scanned = read_blu_spells_from_scan_offset();
                if auto_scanned ~= nil then
                    blu_spell_reader.last_source = 'memory-scan-auto';
                    blu_spell_reader.last_good_spells = auto_scanned;
                    return auto_scanned, nil;
                end
            end
        end
    end

    -- Keep using the last complete spell list we successfully read during
    -- this addon session if the client buffer briefly becomes unavailable.
    if blu_spell_reader.last_good_spells ~= nil and #blu_spell_reader.last_good_spells > 0 then
        blu_spell_reader.last_source = 'memory-cache';
        return blu_spell_reader.last_good_spells, nil;
    end

    -- Fallback path: use the BLU spell slots learned from observed
    -- 0x102 Extended Equip packets. Make sure the packet was for BLU in the
    -- same main/sub role as the character is using now so stale caches from
    -- a job change are not applied.
    local cache = blu_spell_reader.packet_cache;
    local blu_is_sub = (main_job ~= JOB_BLU and sub_job == JOB_BLU);
    if cache ~= nil and cache.raw ~= nil and cache.is_subjob == blu_is_sub then
        blu_spell_reader.last_source = 'packet';
        return decode_blu_spell_slots(cache.raw), nil;
    end

    blu_spell_reader.last_source = nil;
    return {}, (blu_spell_reader.error or 'BLU spell memory reader unavailable.')
        .. ' Open the Blue Magic spell-set menu once, then change two BLU spell slots while DPSTP is loaded; DPSTP will automatically locate the full set.';
end

local function detect_blu_spell_dual_wield()
    local spells, err = get_set_blu_spells();
    local points = 0;
    local matched = {};

    for _, spell in ipairs(spells) do
        local key = (spell.name or ''):lower();
        -- Prefer the stable resource ID; fall back to the name for custom or
        -- older CatsEyeXI resource packs. Never add both.
        local pts = blu_dw_trait_spell_ids[tonumber(spell.id) or 0]
            or blu_dw_trait_spells[key];
        if pts ~= nil then
            points = points + pts;
            matched[#matched + 1] = {
                id = spell.id,
                name = spell.name,
                points = pts,
            };
        end
    end

    local value = 0;
    local tier = 0;
    if points >= 32 then
        value, tier = 30, 4;
    elseif points >= 24 then
        value, tier = 25, 3;
    elseif points >= 16 then
        value, tier = 15, 2;
    elseif points >= 8 then
        value, tier = 10, 1;
    end

    return value, {
        points = points,
        tier = tier,
        matched = matched,
        spells = spells,
        error = err,
    };
end

local function detect_blu_spell_store_tp()
    local spells, err = get_set_blu_spells();
    local points = 0;
    local matched = {};

    for _, spell in ipairs(spells) do
        local key = (spell.name or ''):lower();
        local pts = blu_stp_trait_spells[key];
        if pts ~= nil then
            points = points + pts;
            matched[#matched + 1] = {
                id = spell.id,
                name = spell.name,
                points = pts,
            };
        end
    end

    -- BLU Store TP tiers: I +10, II +15, III +20, IV +25, V +30.
    local value = 0;
    local tier = 0;
    if points >= 40 then
        value, tier = 30, 5;
    elseif points >= 32 then
        value, tier = 25, 4;
    elseif points >= 24 then
        value, tier = 20, 3;
    elseif points >= 16 then
        value, tier = 15, 2;
    elseif points >= 8 then
        value, tier = 10, 1;
    end

    return value, {
        points = points,
        tier = tier,
        matched = matched,
        spells = spells,
        error = err,
    };
end

-- Samurai Store TP job trait.
-- Level-75 era tiers: I at 10, II at 30, III at 50, IV at 70.
-- This works for SAM main and /SAM using the actual main/sub job level.
local function fixed_job_store_tp(job_id, level)
    level = tonumber(level) or 0;

    if job_id == JOB_SAM then
        if level >= 70 then return 25, 'SAM Store TP IV'; end
        if level >= 50 then return 20, 'SAM Store TP III'; end
        if level >= 30 then return 15, 'SAM Store TP II'; end
        if level >= 10 then return 10, 'SAM Store TP I'; end
    end

    return 0, nil;
end

local function detect_job_store_tp()
    local player = EX.player();
    if player == nil then
        return 0, {
            main_stp = 0,
            sub_stp = 0,
            source = 'None',
        };
    end

    local main_job = player:GetMainJob() or 0;
    local main_level = player:GetMainJobLevel() or 0;
    local sub_job = player:GetSubJob() or 0;
    local sub_level = player:GetSubJobLevel() or 0;

    local main_stp, main_source = fixed_job_store_tp(main_job, main_level);
    local sub_stp, sub_source = fixed_job_store_tp(sub_job, sub_level);

    -- A character cannot be SAM main and SAM support at the same time, but
    -- max() keeps this safe and mirrors the trait handling elsewhere.
    local value = math.max(main_stp, sub_stp);
    local source = 'None';
    if main_stp >= sub_stp and main_stp > 0 then
        source = main_source;
    elseif sub_stp > 0 then
        source = sub_source;
    end

    return value, {
        main_job = main_job,
        main_level = main_level,
        sub_job = sub_job,
        sub_level = sub_level,
        main_stp = main_stp,
        sub_stp = sub_stp,
        source = source,
    };
end


local function fixed_job_dual_wield(job_id, level)
    level = tonumber(level) or 0;

    -- Matches LandSandBoat sql/traits.sql (trait 18, mod 259).
    if job_id == JOB_NIN then
        if level >= 85 then return 35, 'NIN Dual Wield V'; end
        if level >= 65 then return 30, 'NIN Dual Wield IV'; end
        if level >= 45 then return 25, 'NIN Dual Wield III'; end
        if level >= 25 then return 15, 'NIN Dual Wield II'; end
        if level >= 10 then return 10, 'NIN Dual Wield I'; end
    elseif job_id == JOB_DNC then
        if level >= 80 then return 30, 'DNC Dual Wield IV'; end
        if level >= 60 then return 25, 'DNC Dual Wield III'; end
        if level >= 40 then return 15, 'DNC Dual Wield II'; end
        if level >= 20 then return 10, 'DNC Dual Wield I'; end
    elseif job_id == JOB_THF then
        if level >= 98 then return 25, 'THF Dual Wield III'; end
        if level >= 90 then return 15, 'THF Dual Wield II'; end
        if level >= 83 then return 10, 'THF Dual Wield I'; end
    end

    return 0, nil;
end

local function detect_trait_dual_wield()
    local player = EX.player();
    if player == nil then
        return 0, {
            main_job = 0, main_level = 0,
            sub_job = 0, sub_level = 0,
            main_dw = 0, sub_dw = 0,
            source = 'None',
        };
    end

    local main_job = player:GetMainJob() or 0;
    local main_level = player:GetMainJobLevel() or 0;
    local sub_job = player:GetSubJob() or 0;
    local sub_level = player:GetSubJobLevel() or 0;

    local main_dw, main_source = fixed_job_dual_wield(main_job, main_level);
    local sub_dw, sub_source = fixed_job_dual_wield(sub_job, sub_level);
    local blu_dw, blu_info = 0, { points = 0, tier = 0, matched = {}, spells = {} };

    if main_job == JOB_BLU or sub_job == JOB_BLU then
        blu_dw, blu_info = detect_blu_spell_dual_wield();
    end

    -- Job-trait tiers do not add together; BLU spell traits and support-job
    -- traits compete, and the strongest active tier wins.
    local value = math.max(main_dw, sub_dw, blu_dw);
    local source = 'None';

    if blu_dw >= main_dw and blu_dw >= sub_dw and blu_dw > 0 then
        source = ('BLU Spell DW %d'):format(blu_info.tier or 0);
    elseif main_dw >= sub_dw and main_dw > 0 then
        source = main_source;
    elseif sub_dw > 0 then
        source = sub_source;
    end

    return value, {
        main_job = main_job,
        main_level = main_level,
        sub_job = sub_job,
        sub_level = sub_level,
        main_dw = main_dw,
        sub_dw = sub_dw,
        blu_dw = blu_dw,
        blu_info = blu_info,
        source = source,
    };
end


-- Martial Arts job trait (LSB sql/traits.sql, trait 23, mod 173). Values are
-- delay units taken straight off hand-to-hand delay.
EX.JOB_MNK, EX.JOB_PUP = 2, 18;
EX.MARTIAL_ARTS_TIERS = {
    [EX.JOB_MNK] = { { 82, 200 }, { 75, 180 }, { 61, 160 }, { 46, 140 }, { 31, 120 }, { 16, 100 }, { 1, 80 } },
    [EX.JOB_PUP] = { { 97, 160 }, { 87, 140 }, { 75, 120 }, { 50, 100 }, { 25, 80 } },
};

function EX.fixed_job_martial_arts(job_id, level)
    local tiers = EX.MARTIAL_ARTS_TIERS[job_id];
    if tiers == nil then return 0; end
    level = tonumber(level) or 0;
    for _, t in ipairs(tiers) do
        if level >= t[1] then return t[2]; end
    end
    return 0;
end

-- Sum of a per-item table over everything worn.
function EX.sum_worn(tbl, srv_key)
    local total, pieces = 0, {};
    local SV = srv_key and dpbest and dpbest.server_stats or nil;
    for slot = 0, 15 do
        local _, res = get_equipped_item(slot);
        local v = res and tbl[res.Id or 0] or nil;
        -- CatsEyeXI server stats win when the item is listed there (a missing stat is 0)
        local sv = (SV and res) and SV[tonumber(res.Id) or 0] or nil;
        if sv ~= nil then v = tonumber(sv[srv_key]); if v == 0 then v = nil; end end
        if v ~= nil then
            total = total + v;
            pieces[#pieces + 1] = ('%s %+d'):format(get_resource_text(res, 'Name'), v);
        end
    end
    return total, pieces;
end

-- Returns total Martial Arts, info { trait, gear, pieces, source }.
function EX.detect_martial_arts()
    local player = EX.player();
    local trait = 0;
    if player ~= nil then
        trait = math.max(EX.fixed_job_martial_arts(player:GetMainJob() or 0, player:GetMainJobLevel() or 0),
                         EX.fixed_job_martial_arts(player:GetSubJob() or 0, player:GetSubJobLevel() or 0));
    end
    local gear, pieces = EX.sum_worn(EX.MARTIAL_ARTS_ITEMS, 'martial_arts');
    return trait + gear, { trait = trait, gear = gear, pieces = pieces };
end

-- Gear delay % (negative = faster). Returns total, pieces.
function EX.detect_gear_delayp()
    return EX.sum_worn(EX.DELAYP_ITEMS);
end

-- Automatic haste detection (LandSandBoat values).
--
-- The buff list only says WHICH status you have (Haste = 33 is shared by Haste,
-- Haste II, Animating Wail, Refueling...), not how strong it is. So DPSTP also
-- watches spells landing on you (action packet 0x028) and remembers which one
-- gave the buff. Anything it did not see land is estimated and marked with ~.
local BUFF_HASTE, BUFF_MARCH, BUFF_SLOW, BUFF_ELEGY = 33, 214, 13, 194;
local BUFF_HASTE_SAMBA, BUFF_HASTE_SAMBA_HASTE, BUFF_SPIRIT_SURGE = 370, 796, 126;
local BUFF_GEO_HASTE, BUFF_GEO_SLOW, BUFF_EMBRAVA = 580, 565, 228;

-- spell id -> { name, magic haste % } from LSB scripts
local HASTE_SPELLS = {
    [57]  = { 'Haste',          14.65 },
    [511] = { 'Haste II',       29.98 },
    [358] = { 'Hastega',        14.94 },
    [661] = { 'Animating Wail', 15.00 },
    [530] = { 'Refueling',      10.00 },
};
-- Marches scale with the bard's singing + instrument skill. Defaults are a
-- level-75 bard with a wind instrument; /dpstp march <n> sets your own value.
local MARCH_SPELLS = {
    [419] = { 'Advancing March', 6.4 },
    [420] = { 'Victory March',   5.7 },
};

-- Bard boosts (LSB enhancing_song.lua): Soul Voice doubles March power for its
-- duration; Marcato multiplies the bard's NEXT song by 1 + power/100 (50%).
EX.ABILITY_SOUL_VOICE, EX.ABILITY_MARCATO = 25, 284;
EX.SOUL_VOICE_SECONDS, EX.MARCATO_MULT = 180, 1.5;

-- Corsair rolls (LSB job_utils/corsair.lua corsairRollMods). Power by roll
-- total 1-11; +bonus when a party member has the roll's job (Samurai Roll:
-- SAM), or randomly for job-less rolls. Phantom Roll+ gear on the COR is not
-- visible to us, so these can be a little low.
EX.BUFF_SAMURAI_ROLL, EX.BUFF_BLITZERS_ROLL = 321, 333;
EX.ABILITY_SAMURAI_ROLL, EX.ABILITY_BLITZERS_ROLL, EX.ABILITY_DOUBLE_UP = 109, 121, 123;
EX.ROLLS = {
    [EX.ABILITY_SAMURAI_ROLL]  = { name = 'Samurai Roll',  buff = EX.BUFF_SAMURAI_ROLL,
                                power = { 8, 32, 10, 12, 14, 4, 16, 20, 22, 24, 40 }, bonus = 10, bonus_job = JOB_SAM, guess = 16 },
    [EX.ABILITY_BLITZERS_ROLL] = { name = "Blitzer's Roll", buff = EX.BUFF_BLITZERS_ROLL,
                                power = { -2, -3, -4, -11, -5, -6, -7, -8, -1, -10, -12 }, bonus = -3, guess = -5 },
};

-- Hasso: +10% two-handed JA haste. Last Resort: +2% per Desperate Blows merit.
EX.BUFF_HASSO, EX.BUFF_LAST_RESORT = 353, 64;

local haste_track = { haste = nil, marches = {}, rolls = {}, sv = {}, marcato = {}, last_roll = {} };

local function read_bits(data, bit_offset, count)
    local value = 0;
    for i = 0, count - 1 do
        local pos = bit_offset + i;
        local byte = data:byte(math.floor(pos / 8) + 1) or 0;
        if bit.band(bit.rshift(byte, pos % 8), 1) == 1 then
            value = value + 2 ^ i;
        end
    end
    return value;
end

local function my_server_id()
    local ok, id = pcall(function() return AshitaCore:GetMemoryManager():GetParty():GetMemberServerId(0); end);
    return ok and tonumber(id) or 0;
end

-- 0x028 category 4 (spell finished): remember haste-family spells that land on you.
-- 0x028 category 6 (job ability): bard boosts and Corsair rolls.
function EX.capture_job_ability(data)
    local actor = read_bits(data, 40, 32);
    local ability = read_bits(data, 86, 32);
    local now = os.clock();

    if ability == EX.ABILITY_SOUL_VOICE then haste_track.sv[actor] = now + EX.SOUL_VOICE_SECONDS; return; end
    if ability == EX.ABILITY_MARCATO then haste_track.marcato[actor] = true; return; end

    local roll_id = ability;
    if ability == EX.ABILITY_DOUBLE_UP then roll_id = haste_track.last_roll[actor]; end
    local roll = roll_id and EX.ROLLS[roll_id] or nil;
    if roll == nil then return; end
    haste_track.last_roll[actor] = roll_id;

    local me = my_server_id();
    local targets = read_bits(data, 72, 6);
    local pos = 150;
    for _ = 1, targets do
        local tid = read_bits(data, pos, 32); pos = pos + 32;
        local results = read_bits(data, pos, 4); pos = pos + 4;
        for _ = 1, results do
            local param = read_bits(data, pos + 27, 17);  -- roll total
            pos = pos + 85;
            if read_bits(data, pos, 1) == 1 then pos = pos + 1 + 37; else pos = pos + 1; end
            if read_bits(data, pos, 1) == 1 then pos = pos + 1 + 34; else pos = pos + 1; end
            if tid == me and me ~= 0 and param >= 1 and param <= 11 then
                haste_track.rolls[roll_id] = { total = param };
                if calc_cache_reset ~= nil then calc_cache_reset(); end
            end
        end
    end
end

local function capture_haste_spell(e)
    if e == nil or e.id ~= 0x028 or e.data == nil then return; end
    local data = e.data;
    local category = read_bits(data, 82, 4);
    if category == 1 then
        if EX.capture_melee then pcall(EX.capture_melee, data, read_bits); end
        return;
    end
    if category == 6 then EX.capture_job_ability(data); return; end
    if category == 5 then EX.capture_item(data); return; end
    if category ~= 4 then return; end
    local spell = read_bits(data, 86, 32);
    local hs, ms = HASTE_SPELLS[spell], MARCH_SPELLS[spell];
    if hs == nil and ms == nil then return; end

    -- March boosts from the singer's Soul Voice / Marcato.
    local actor = read_bits(data, 40, 32);
    local boost = 1.0;
    if ms ~= nil then
        if (haste_track.sv[actor] or 0) > os.clock() then
            boost = 2.0;
        elseif haste_track.marcato[actor] then
            boost = EX.MARCATO_MULT;
        end
        haste_track.marcato[actor] = nil;   -- Marcato is used up by one song
    end

    local me = my_server_id();
    local targets = read_bits(data, 72, 6);
    local pos = 150;
    for _ = 1, targets do
        local tid = read_bits(data, pos, 32); pos = pos + 32;
        local results = read_bits(data, pos, 4); pos = pos + 4;
        for _ = 1, results do
            local param = read_bits(data, pos + 27, 17);
            pos = pos + 85;
            if read_bits(data, pos, 1) == 1 then pos = pos + 1 + 37; else pos = pos + 1; end
            if read_bits(data, pos, 1) == 1 then pos = pos + 1 + 34; else pos = pos + 1; end
            if tid == me and me ~= 0 then
                if hs ~= nil and param == BUFF_HASTE then
                    -- The server keeps the stronger Haste; mirror that.
                    if haste_track.haste == nil or hs[2] >= haste_track.haste[2] then
                        haste_track.haste = { hs[1], hs[2] };
                    end
                elseif ms ~= nil and param == BUFF_MARCH then
                    table.insert(haste_track.marches, 1, { ms[1], ms[2], boost });
                    while #haste_track.marches > 2 do table.remove(haste_track.marches); end
                end
                if calc_cache_reset ~= nil then calc_cache_reset(); end
            end
        end
    end
end

local function player_buff_counts()
    local counts = {};
    local player = AshitaCore:GetMemoryManager():GetPlayer();
    if player == nil then return counts; end
    local ok, buffs = pcall(function() return player:GetBuffs(); end);
    if not ok or buffs == nil then return counts; end
    for _, id in pairs(buffs) do
        id = tonumber(id) or -1;
        if id > 0 and id ~= 255 then counts[id] = (counts[id] or 0) + 1; end
    end
    return counts;
end

local function player_has_buff(buff_id)
    return (player_buff_counts()[buff_id] or 0) > 0;
end

function EX.player_race_key()
    local ok, r = pcall(function()
        local mm = AshitaCore:GetMemoryManager();
        return mm:GetEntity():GetRace(mm:GetParty():GetMemberTargetIndex(0));
    end);
    return (ok and EX.dpfood) and EX.dpfood.RACE[r or 0] or nil;
end

-- The food you are eating right now: id, stats (nil, nil when none / unknown).
-- Third value: true when the Food buff is on but we don't know which food.
function EX.current_food()
    if EX.dpfood == nil then return nil, nil, false; end
    if not player_has_buff(EX.BUFF_FOOD) then return nil, nil, false; end
    local id = EX.food.id;
    if id == nil or (EX.food.expires > 0 and os.time() > EX.food.expires + 60) then return nil, nil, true; end
    return id, EX.dpfood.stats(id, EX.player_race_key()), false;
end

-- Action category 5 (item finished) by me: remember the food.
function EX.capture_item(data)
    if EX.dpfood == nil then return; end
    local actor = read_bits(data, 40, 32);
    if actor ~= my_server_id() then return; end
    local item = read_bits(data, 86, 32);
    local f = EX.dpfood.LIST[item];
    if f == nil then return; end
    EX.food.id, EX.food.expires = item, os.time() + (f.t or 1800);
    if calc_cache_reset ~= nil then calc_cache_reset(); end
end

function EX.party_has_main_job(job_id)
    local party = AshitaCore:GetMemoryManager():GetParty();
    if party == nil then return false; end
    for i = 0, 5 do
        local ok, active, job = pcall(function() return party:GetMemberIsActive(i), party:GetMemberMainJob(i); end);
        if ok and active ~= 0 and active ~= false and job == job_id then return true; end
    end
    return false;
end

-- Corsair rolls on you. Returns Store TP, delay %, list of source strings, estimated?
function EX.detect_rolls()
    local b = player_buff_counts();
    local stp, delayp, sources, est = 0, 0, {}, false;
    for id, roll in pairs(EX.ROLLS) do
        if (b[roll.buff] or 0) > 0 then
            local seen = haste_track.rolls[id];
            local v, guessed;
            if seen ~= nil then
                v = roll.power[seen.total] or 0;
                if roll.bonus_job ~= nil and EX.party_has_main_job(roll.bonus_job) then v = v + roll.bonus; end
                guessed = false;
            else
                v, guessed = roll.guess, true;
            end
            if guessed then est = true; end
            if roll.buff == EX.BUFF_SAMURAI_ROLL then
                stp = stp + v;
                sources[#sources + 1] = ('%s %s%s: Store TP %+d'):format(roll.name, guessed and '~' or '', seen and ('(' .. seen.total .. ')') or '', v);
            else
                delayp = delayp + v;
                sources[#sources + 1] = ('%s %s%s: delay %+d%%'):format(roll.name, guessed and '~' or '', seen and ('(' .. seen.total .. ')') or '', v);
            end
        else
            haste_track.rolls[id] = nil;
        end
    end
    return stp, delayp, sources, est;
end

-- Returns magic haste %, JA haste %, list of source strings, estimated?
-- main = main-hand weapon info (two-handed JA haste needs it).
local function detect_haste_buffs(main)
    local b = player_buff_counts();
    local magic, ja, est = 0.0, 0.0, false;
    local sources = {};
    local function add(list_val, name, pct, guessed)
        if guessed then est = true; end
        sources[#sources + 1] = ('%s %s%+.2f%%'):format(name, guessed and '~' or '', pct);
        return list_val + pct;
    end

    if (b[BUFF_HASTE] or 0) > 0 then
        local h = haste_track.haste;
        if h ~= nil then magic = add(magic, h[1], h[2], false);
        else magic = add(magic, 'Haste (spell not seen)', 15.0, true); end
    else
        haste_track.haste = nil;
    end

    local marches = b[BUFF_MARCH] or 0;
    if marches == 0 then haste_track.marches = {}; end
    for i = 1, marches do
        local m = haste_track.marches[i];
        local boost = (m and m[3]) or 1.0;
        local pct = (state.march_pct or (m and m[2]) or 6.0) * boost;
        local label = m and m[1] or 'March';
        if boost >= 2.0 then label = label .. ' (Soul Voice)';
        elseif boost > 1.0 then label = label .. ' (Marcato)'; end
        magic = add(magic, label, pct, state.march_pct == nil);
    end

    if (b[BUFF_GEO_HASTE] or 0) > 0 then magic = add(magic, 'Geo-Haste', 29.9, true); end
    if (b[BUFF_EMBRAVA] or 0) > 0 then magic = add(magic, 'Embrava', 25.0, true); end
    if (b[BUFF_SLOW] or 0) > 0 then magic = add(magic, 'Slow', -15.0, true); end
    if (b[BUFF_ELEGY] or 0) > 0 then magic = add(magic, 'Elegy', -20.0, true); end
    if (b[BUFF_GEO_SLOW] or 0) > 0 then magic = add(magic, 'Geo-Slow', -20.0, true); end

    if (b[BUFF_SPIRIT_SURGE] or 0) > 0 then ja = add(ja, 'Spirit Surge', 25.0, false); end
    if (b[BUFF_HASTE_SAMBA] or 0) > 0 or (b[BUFF_HASTE_SAMBA_HASTE] or 0) > 0 then
        ja = add(ja, 'Haste Samba', 5.0, true);
    end

    -- Two-handed-only job ability haste (LSB TWOHAND_HASTE_ABILITY).
    local two_handed = main ~= nil and main.two_handed;
    if two_handed and (b[EX.BUFF_HASSO] or 0) > 0 then ja = add(ja, 'Hasso', 10.0, false); end
    if two_handed and (b[EX.BUFF_LAST_RESORT] or 0) > 0 and (state.desperate_blows or 0) > 0 then
        ja = add(ja, ('Last Resort (Desperate Blows x%d)'):format(state.desperate_blows), 2.0 * state.desperate_blows, false);
    end

    return clamp(magic, -100, 43.75), clamp(ja, -30, 30), sources, est;
end

local function detect_magic_haste()
    local magic, _, sources = detect_haste_buffs();
    return magic, sources;
end

local function expected_round_hits(main, sub)
    local main_oax = main and main.oax or nil;
    local sub_oax = sub and sub.oax or nil;

    -- No modeled OAX weapon: ordinary 1 hit per equipped hand.
    if main_oax == nil and sub_oax == nil then
        return (sub ~= nil) and 2.0 or 1.0, nil;
    end

    -- One Kraken-style OAX weapon plus a normal second hand.
    -- FFXI caps attack rounds at 8 swings, so an 8-swing OAX proc with an
    -- off-hand equipped contributes only 7 swings from the OAX hand.
    if main_oax ~= nil and sub_oax == nil then
        local avg = 0;
        for hits, chance in pairs(main_oax.distribution) do
            local total = hits + ((sub ~= nil) and 1 or 0);
            avg = avg + (math.min(total, 8) * chance);
        end
        return avg, main_oax.label;
    end

    if sub_oax ~= nil and main_oax == nil then
        local avg = 0;
        for hits, chance in pairs(sub_oax.distribution) do
            local total = hits + 1; -- main hand always contributes one swing
            avg = avg + (math.min(total, 8) * chance);
        end
        return avg, sub_oax.label;
    end

    -- Two modeled OAX weapons: combine both distributions and cap at 8.
    local avg = 0;
    for mh, mchance in pairs(main_oax.distribution) do
        for sh, schance in pairs(sub_oax.distribution) do
            avg = avg + (math.min(mh + sh, 8) * mchance * schance);
        end
    end

    return avg, (main_oax.label .. ' + ' .. sub_oax.label);
end

-- Tracks the player's TP and captures the post-WS TP value automatically.
-- A WS is identified by TP dropping from 1000+ to below 1000. The value after
-- that drop is the real TP left by the server, so misses / multi-hit WS results
-- and the WS gear's Store TP are naturally reflected without predicting them.
-- Current player TP lives on Ashita's party memory interface (member 0).
-- IPlayer does not expose GetTP in Ashita v4, which is why the previous HUD
-- stayed at 0 / 1000 even while TP was changing in game.
get_current_tp = function()
    local party = AshitaCore:GetMemoryManager():GetParty();
    if party == nil then return 0; end

    local ok, tp = pcall(function() return party:GetMemberTP(0); end);
    if not ok or tp == nil then return 0; end
    return math.max(0, tonumber(tp) or 0);
end

-- Compare a TP gain against both formulas' per-hit values. A gain that is an
-- exact multiple (1-8 hits) of one formula but not the other is evidence.
local calc_cache = { t = -1, value = nil };
calc_cache_reset = function() calc_cache.t = -1; end

local function tp_calibrate(delta)
    local c = calc_cache.value;
    if c == nil or c.modified_delay_per_hand == nil or delta <= 0 then return; end
    local stp = c.store_tp or 0;
    local r = tp_with_stp(base_tp_retail(c.modified_delay_per_hand), stp);
    local e = tp_with_stp(base_tp_era(c.modified_delay_per_hand), stp);
    if r == e or r <= 0 or e <= 0 then return; end
    local fits_r = (delta % r == 0) and (delta / r) <= 8;
    local fits_e = (delta % e == 0) and (delta / e) <= 8;
    if fits_r and not fits_e then tp_calib.retail = tp_calib.retail + 1; end
    if fits_e and not fits_r then tp_calib.era = tp_calib.era + 1; end
end

local function update_ws_return()
    local current_tp = get_current_tp();
    local previous_tp = state.last_tp;
    local now = os.clock();

    if previous_tp ~= nil and current_tp > previous_tp and current_tp < 3000 then
        tp_calibrate(current_tp - previous_tp);
    end

    -- Spending 1000+ TP starts a short capture window. Do not record the first
    -- frame immediately: on some clients TP briefly reports zero before the
    -- weaponskill return has been applied.
    if previous_tp ~= nil and previous_tp >= 1000 and current_tp < 1000 then
        state.ws_capture_pending = now;
    end

    -- while you hold 1000+ TP, remember the worn gear's TP numbers: that is the
    -- gear the weaponskill goes off in (checked against the return below)
    if EX.wsret ~= nil and current_tp >= 1000 and state.ws_capture_pending == nil then
        local c = get_calculation();
        if c ~= nil and c.base_tp_per_hit ~= nil then
            EX.wsret.arm(c.base_tp_per_hit, c.store_tp or 0, c.dual_wielding or c.h2h);
        end
    end

    if state.ws_capture_pending ~= nil then
        if (now - state.ws_capture_pending) >= 0.20 then
            state.ws_return = current_tp;
            state.ws_capture_pending = nil;
            if EX.wsret ~= nil then
                local e = EX.wsret.record(current_tp, dps_state.last_ws and dps_state.last_ws.name or nil);
                if e ~= nil and state.wsret_echo then
                    print(chat.header(addon.name):append(chat.message('TP after WS: ' .. EX.wsret.describe(e))));
                end
            end
        end
    end

    state.last_tp = current_tp;
end

-- Double / Triple / Quad Attack on you now: worn gear (dpbest item stats, augments
-- included) + job traits and merits (dpchar) + the buffs on you (dpbuffs). Traits are
-- re-read every 5 s or when your jobs change.
local ma_trait_cache = { key = nil, t = -100, v = nil };
EX.live_multi = function()
    local out = { da = 0, ta = 0, qa = 0, parts = { da = {}, ta = {}, qa = {} } };
    local function add(k, v, from)
        if v == nil or v == 0 then return; end
        out[k] = out[k] + v;
        table.insert(out.parts[k], ('%s %+g'):format(from, v));
    end
    -- gear
    if dpbest ~= nil and dpbest.item_stats ~= nil then
        local g = { da = 0, ta = 0, qa = 0 };
        for slot = 0, 15 do
            local item, res = get_equipped_item(slot);
            if res ~= nil then
                local ok, st = pcall(dpbest.item_stats, item, res, tonumber(res.Id) or 0);
                if ok and type(st) == 'table' then
                    for k in pairs(g) do g[k] = g[k] + (tonumber(st[k]) or 0); end
                end
            end
        end
        for k, v in pairs(g) do add(k, v, 'Gear'); end
    end
    -- job traits + merits
    local C = EX.dpchar;
    local mj, ml, sj, sl;
    pcall(function()
        local p = AshitaCore:GetMemoryManager():GetPlayer();
        mj, ml, sj, sl = p:GetMainJob(), p:GetMainJobLevel(), p:GetSubJob(), p:GetSubJobLevel();
    end);
    if C ~= nil and mj ~= nil then
        local key = ('%s/%s/%s/%s'):format(mj, ml, sj, sl);
        local now = os.clock();
        if ma_trait_cache.key ~= key or now - ma_trait_cache.t > 5 then
            local blu = nil;
            if mj == JOB_BLU or sj == JOB_BLU then
                local okb, spells = pcall(get_set_blu_spells);
                if okb and type(spells) == 'table' then blu = C.blu_traits(spells); end
            end
            local okt, tr = pcall(C.traits, mj, ml, sj, sl, blu);
            local okm, me = pcall(C.merit_bonus, mj);
            ma_trait_cache.v = { tr = okt and tr or {}, me = okm and me or {} };
            ma_trait_cache.key, ma_trait_cache.t = key, now;
        end
        for _, k in ipairs({ 'da', 'ta', 'qa' }) do
            add(k, tonumber(ma_trait_cache.v.tr[k]) or 0, 'Job trait');
            add(k, tonumber(ma_trait_cache.v.me[k]) or 0, 'Merits');
        end
    end
    -- buffs on you (Fighter's Roll, Saber Dance ...)
    local B = dpbest and dpbest.dpbuffs or nil;
    if B ~= nil then
        local okc, counts = pcall(player_buff_counts);
        local active = (okc and B.active) and B.active(counts or {}) or {};
        local JA = { [1] = 'WAR', [2] = 'MNK', [3] = 'WHM', [4] = 'BLM', [5] = 'RDM', [6] = 'THF', [7] = 'PLD', [8] = 'DRK', [9] = 'BST',
            [10] = 'BRD', [11] = 'RNG', [12] = 'SAM', [13] = 'NIN', [14] = 'DRG', [15] = 'SMN', [16] = 'BLU', [17] = 'COR', [18] = 'PUP',
            [19] = 'DNC', [20] = 'SCH', [21] = 'GEO', [22] = 'RUN' };
        for k in pairs(active) do
            local e = B.BY_KEY[k];
            if e and not e.enemy and not e.ws then
                local ef = B.effect(e, dpbest.params and dpbest.params.buff_vals or nil, JA[mj or 0]);
                for _, s in ipairs({ 'da', 'ta', 'qa' }) do add(s, ef[s] or 0, e.n); end
            end
        end
    end
    return out;
end

-- extra swings a hand gets from Quad / Triple / Double Attack (LSB rolls QA, then TA, then DA)
local function multi_extra(m)
    local q = clamp((m.qa or 0) / 100, 0, 1);
    local t = clamp((m.ta or 0) / 100, 0, 1);
    local d = clamp((m.da or 0) / 100, 0, 1);
    return q * 3 + (1 - q) * t * 2 + (1 - q) * (1 - t) * d;
end

local function compute_calculation()
    local main = get_weapon_info(0);
    local sub  = get_weapon_info(1);
    local sub_slot = get_equipped_slot_info(1);
    -- Nothing in the main hand means bare fists (hand-to-hand, delay 480).
    if main == nil and get_equipped_slot_info(0) == nil then main = EX.unarmed_weapon_info(); end
    if main ~= nil and main.h2h then sub = nil; end

    -- Martial Arts (hand-to-hand only) and delay-% effects (Sword Strap, Blitzer's Roll).
    local detected_ma, ma_info = EX.detect_martial_arts();
    local martial_arts = (main ~= nil and main.h2h) and (state.martial_arts or detected_ma) or 0;
    local roll_stp, roll_delayp, roll_sources, roll_estimated = EX.detect_rolls();
    local gear_delayp, delayp_pieces = EX.detect_gear_delayp();
    local delayp = gear_delayp + roll_delayp;
    local delay_mult = 1 + delayp / 100;

    local detected_trait_dw, trait_info = detect_trait_dual_wield();
    local detected_gear_haste, haste_pieces = detect_gear_haste();
    local detected_gear_dw, dw_pieces = detect_gear_dual_wield();
    local detected_gear_store_tp, stp_pieces = detect_gear_store_tp();
    local detected_job_store_tp, job_stp_info = detect_job_store_tp();
    local detected_blu_store_tp, blu_stp_info = 0, { points = 0, tier = 0, matched = {}, spells = {} };
    local player = AshitaCore:GetMemoryManager():GetPlayer();
    local live_attack = nil;
    if player ~= nil then
        local ok_attack, v_attack = pcall(function() return player:GetAttack(); end);
        if ok_attack and tonumber(v_attack) and tonumber(v_attack) > 0 then
            live_attack = tonumber(v_attack);
        end
    end

    if player ~= nil and ((player:GetMainJob() or 0) == JOB_BLU or (player:GetSubJob() or 0) == JOB_BLU) then
        detected_blu_store_tp, blu_stp_info = detect_blu_spell_store_tp();
    end
    local detected_prestige_store_tp = dpprestige and dpprestige.total('stp') or math.max(0, math.min(5, tonumber(state.prestige_sam_stp) or 0));
    local food_id, food_stats, food_unknown = EX.current_food();
    local food_stp = food_stats and (food_stats.store_tp or 0) or 0;
    local detected_store_tp = detected_gear_store_tp + detected_job_store_tp + detected_blu_store_tp + detected_prestige_store_tp + roll_stp + food_stp;
    local detected_magic_haste, detected_ja_haste, magic_haste_sources, haste_estimated = detect_haste_buffs(main);
    for _, s in ipairs(roll_sources) do magic_haste_sources[#magic_haste_sources + 1] = s; end
    haste_estimated = haste_estimated or roll_estimated;

    local current_trait_dw = state.auto_trait_dw and detected_trait_dw or state.trait_dw;
    local current_gear_dw = state.auto_gear_dw and detected_gear_dw or state.gear_dw;
    local current_store_tp = state.auto_store_tp and detected_store_tp or state.store_tp;

    local trait_dw = clamp(current_trait_dw, 0, 95);
    local gear_dw  = clamp(current_gear_dw, 0, 95);
    local total_dw = clamp(trait_dw + gear_dw, 0, 95);
    local raw_gear_haste = state.auto_gear_haste and detected_gear_haste or state.gear_haste;
    -- LandSandBoat: gear 25% cap (no floor), magic -100..43.75%; job abilities -30..30% (CatsEyeXI; LSB 25%).
    local gear_haste  = clamp(raw_gear_haste, -100, 25);
    local raw_magic_haste = state.auto_magic_haste and detected_magic_haste or state.magic_haste;
    local magic_haste = clamp(raw_magic_haste, -100, 43.75);
    local ja_haste = clamp(state.auto_ja_haste and detected_ja_haste or (state.ja_haste or 0), -30, 30);
    local total_haste = clamp(gear_haste + magic_haste + ja_haste, -100, 80);

    -- Delay = (main + sub) x (1 - DW) x max(0.20, 1 - haste), never below 20% of
    -- the weapons' delay. So the DW that just reaches the floor is:
    --   (1 - DW) x (1 - haste) = 0.20   ->   DW = 1 - 0.20 / (1 - haste)
    -- Delay-% effects multiply in too: (1 - DW) x (1 - haste) x (1 + delay%) = 0.20.
    local haste_fraction = total_haste / 100;
    local speed = (1 - haste_fraction) * delay_mult;
    local required_dw = 0;
    if speed > 0.20 then
        required_dw = (1 - (0.20 / speed)) * 100;
    end
    -- DW is applied in whole percent on the server, so round the target up.
    required_dw = clamp(math.ceil(required_dw - 0.0001), 0, 95);

    local effective_dw = math.min(total_dw, required_dw);
    local excess_dw = math.max(0, total_dw - required_dw);
    local missing_dw = math.max(0, required_dw - total_dw);

    local result = {
        main          = main,
        sub           = sub,
        sub_slot      = sub_slot,
        trait_dw      = trait_dw,
        detected_trait_dw = detected_trait_dw,
        trait_info    = trait_info,
        auto_trait_dw = state.auto_trait_dw,
        gear_dw       = gear_dw,
        detected_gear_dw = detected_gear_dw,
        dw_pieces     = dw_pieces,
        auto_gear_dw  = state.auto_gear_dw,
        total_dw      = total_dw,
        required_dw   = required_dw,
        additional_dw_needed = missing_dw,
        effective_dw  = effective_dw,
        excess_dw     = excess_dw,
        missing_dw    = missing_dw,
        gear_haste    = gear_haste,
        raw_gear_haste = raw_gear_haste,
        haste_pieces  = haste_pieces,
        auto_gear_haste = state.auto_gear_haste,
        magic_haste   = magic_haste,
        detected_magic_haste = detected_magic_haste,
        magic_haste_sources = magic_haste_sources,
        auto_magic_haste = state.auto_magic_haste,
        ja_haste      = ja_haste,
        detected_ja_haste = detected_ja_haste,
        auto_ja_haste = state.auto_ja_haste,
        haste_estimated = haste_estimated,
        total_haste   = total_haste,
        store_tp      = math.max(0, current_store_tp),
        detected_store_tp = detected_store_tp,
        detected_prestige_store_tp = detected_prestige_store_tp,
        detected_gear_store_tp = detected_gear_store_tp,
        detected_job_store_tp = detected_job_store_tp,
        job_stp_info    = job_stp_info,
        detected_blu_store_tp = detected_blu_store_tp,
        blu_stp_info   = blu_stp_info,
        stp_pieces     = stp_pieces,
        auto_store_tp  = state.auto_store_tp,
        total_accuracy = state.checkparam_accuracy,
        total_attack = live_attack or state.checkparam_attack,
        dual_wielding = (main ~= nil and sub ~= nil),
        expected_hits_per_round = nil,
        multiattack_model = nil,
        ws_return      = state.ws_return,
        tp_needed      = math.max(0, 1000 - (state.ws_return or 0)),
        hand_to_hand   = (main ~= nil and main.h2h) or false,
        martial_arts   = martial_arts,
        detected_martial_arts = detected_ma,
        martial_arts_info = ma_info,
        auto_martial_arts = state.martial_arts == nil,
        delayp         = delayp,
        gear_delayp    = gear_delayp,
        delayp_pieces  = delayp_pieces,
        roll_store_tp  = roll_stp,
        roll_sources   = roll_sources,
        food_id        = food_id,
        food_store_tp  = food_stp,
        food_unknown   = food_unknown,
    };

    if main == nil then
        return result;
    end

    -- Double / Triple / Quad Attack (each hand rolls its own, LSB)
    do
        local okm, m = pcall(EX.live_multi);
        if okm and m then
            result.da, result.ta, result.qa, result.multi_parts = m.da, m.ta, m.qa, m.parts;
            result.multi_extra = multi_extra(m);
        end
    end
    local mx = result.multi_extra or 0;

    if result.dual_wielding then
        -- BG-Wiki Dual Wield:
        -- ((Delay1 + Delay2) * (1-DW)) / 2 gives modified delay per hand.
        --
        -- TP/hit is based on the full DW-reduced delay, including DW that is
        -- excessive for attack speed. This is why excess DW can be harmful.
        -- LSB GetWeaponDelay(tp): (main + sub) x (1 - DW) x (1 + delay%),
        -- clamped to 20%..200% of the weapons' delay, then halved per hand.
        local both = main.delay + sub.delay;
        local avg_modified_delay = math.floor(clamp(
            both * (100 - total_dw) / 100 * delay_mult, both * 0.20, both * 2) / 2);

        local base_tp = base_tp_from_delay(avg_modified_delay);
        local tp_hit  = tp_with_stp(base_tp, result.store_tp);
        local expected_hits, multiattack_model = expected_round_hits(main, sub);
        if multiattack_model == nil then expected_hits = 2 * (1 + mx); end   -- (OaX weapons: their own model)
        local tp_round = tp_hit * expected_hits;

        result.expected_hits_per_round = expected_hits;
        result.multiattack_model = multiattack_model;
        result.modified_delay_per_hand = avg_modified_delay;
        result.base_tp_per_hit = base_tp;
        result.tp_per_hit = tp_hit;
        result.tp_per_round = tp_round;
        result.rounds_to_1000 = math.ceil(result.tp_needed / math.max(1, tp_round));

        local attack_delay =
            (main.delay + sub.delay) *
            (1 - effective_dw / 100) *
            (1 - total_haste / 100) *
            delay_mult;

        attack_delay = clamp(attack_delay, both * 0.20, both * 2);

        result.attack_round_delay = attack_delay;
        result.seconds_per_round = attack_delay / 60;
        result.seconds_to_1000 =
            result.rounds_to_1000 * result.seconds_per_round;
    elseif main.h2h then
        -- LSB hand-to-hand: Martial Arts comes straight off the delay, there
        -- is no Dual Wield, and TP per hit uses HALF the delay (ratio 2.0 in
        -- battleutils) because each round swings both fists.
        local d = main.delay;
        local tp_delay = clamp((d - martial_arts) * delay_mult, d * 0.20, d * 2);
        local avg_modified_delay = math.floor(tp_delay / 2);

        local base_tp = base_tp_from_delay(avg_modified_delay);
        local tp_hit  = tp_with_stp(base_tp, result.store_tp);
        local expected_hits = 2 * (1 + mx);   -- both fists, each with its own multi-attack roll
        result.h2h = true;

        result.expected_hits_per_round = expected_hits;
        result.multiattack_model = nil;
        result.modified_delay_per_hand = avg_modified_delay;
        result.base_tp_per_hit = base_tp;
        result.tp_per_hit = tp_hit;
        result.tp_per_round = tp_hit * expected_hits;
        result.rounds_to_1000 = math.ceil(result.tp_needed / math.max(1, result.tp_per_round));

        local attack_delay = clamp((d - martial_arts) * (1 - total_haste / 100) * delay_mult, d * 0.20, d * 2);

        result.attack_round_delay = attack_delay;
        result.seconds_per_round = attack_delay / 60;
        result.seconds_to_1000 =
            result.rounds_to_1000 * result.seconds_per_round;
    else
        local d = main.delay;
        local tp_delay = math.floor(clamp(d * delay_mult, d * 0.20, d * 2));
        local base_tp = base_tp_from_delay(tp_delay);
        local tp_hit  = tp_with_stp(base_tp, result.store_tp);
        local expected_hits, multiattack_model = expected_round_hits(main, nil);
        if multiattack_model == nil then expected_hits = 1 + mx; end

        result.expected_hits_per_round = expected_hits;
        result.multiattack_model = multiattack_model;
        result.modified_delay_per_hand = tp_delay;
        result.base_tp_per_hit = base_tp;
        result.tp_per_hit = tp_hit;
        result.tp_per_round = tp_hit * expected_hits;
        result.rounds_to_1000 = math.ceil(result.tp_needed / math.max(1, result.tp_per_round));

        local attack_delay = clamp(d * (1 - total_haste / 100) * delay_mult, d * 0.20, d * 2);

        result.attack_round_delay = attack_delay;
        result.seconds_per_round = attack_delay / 60;
        result.seconds_to_1000 =
            result.rounds_to_1000 * result.seconds_per_round;
    end

    -- to 1000 TP from 0 TP and from what your last weaponskill left you. Until a WS has
    -- been seen, the TP a WS gives back is estimated (LSB): the first hit (and the off
    -- hand / second fist) gives a full melee hit's TP, every other hit 10 x Store TP;
    -- every hit assumed to land.
    if (result.tp_per_round or 0) > 0 and result.seconds_per_round then
        local tpr = math.max(1, result.tp_per_round);
        result.rounds_from_zero = math.ceil(1000 / tpr);
        result.seconds_from_zero = result.rounds_from_zero * result.seconds_per_round;
        local ret = result.ws_return;
        if ret == nil then
            local W = dpbest and dpbest.dpws or nil;
            local wname = dps_state.last_ws and dps_state.last_ws.name or nil;
            if W == nil or wname == nil or W.LIST[wname] == nil then
                wname = (dpbest and dpbest.params and dpbest.params.ws_name) or (dpbest and dpbest.last_ws_name) or nil;
            end
            if W ~= nil and (wname == nil or W.LIST[wname] == nil) and dpbest.ws_options then
                -- not known yet (no WS used, no Calculate): the highest-level physical WS
                -- your job has for this weapon
                pcall(function()
                    local p = AshitaCore:GetMemoryManager():GetPlayer();
                    local job = W.JOB_ABBR[p:GetMainJob()];
                    local best_lv = -1;
                    for _, n in ipairs(dpbest.ws_options(dpbest.weapon_type(main), job, p:GetMainJobLevel())) do
                        local e = W.LIST[n];
                        local lv = (e and (e.c == 'P' or e.c == 'H')) and (tonumber(W.job_level(e, job)) or 0) or -1;
                        if lv > best_lv then best_lv, wname = lv, n; end
                    end
                end);
            end
            local ws = (W and wname) and W.LIST[wname] or nil;
            local tph = result.tp_per_hit or 0;
            if ws ~= nil and (ws.c == nil or ws.c == 'P' or ws.c == 'H') then
                local off = (result.dual_wielding or result.h2h) and 1 or 0;
                local extra = math.max(0, math.min(result.multi_extra or 0, 8 - (ws.h or 1) - off));
                ret = tph * (1 + off) + ((ws.h or 1) - 1 + extra) * 10 * (1 + (result.store_tp or 0) / 100);
            else
                ret = tph;
            end
            ret = math.floor(ret);
            result.ws_return_est, result.ws_return_est_name = ret, ws and wname or nil;
        end
        result.rounds_after_ws = math.ceil(math.max(0, 1000 - ret) / tpr);
        result.seconds_after_ws = result.rounds_after_ws * result.seconds_per_round;
    end

    -- Find the next lower attack-round tier and the minimum extra STP
    -- required to reach it, using this addon's exact TP calculation.
    local current_rounds = tonumber(result.rounds_to_1000) or 0;
    result.next_round_tier = nil;
    result.stp_to_next_tier = nil;

    if current_rounds > 1 and result.base_tp_per_hit and result.expected_hits_per_round then
        local target_rounds = current_rounds - 1;
        local max_search = 500;
        for extra_stp = 1, max_search do
            local test_tp_hit = tp_with_stp(result.base_tp_per_hit, result.store_tp + extra_stp);
            local test_tp_round = test_tp_hit * result.expected_hits_per_round;
            local test_rounds = math.ceil(result.tp_needed / math.max(1, test_tp_round));
            if test_rounds <= target_rounds then
                result.next_round_tier = test_rounds;
                result.stp_to_next_tier = extra_stp;
                break;
            end
        end
    end

    result.tp_formula, result.tp_formula_mode = active_tp_formula();
    result.tp_calib = { retail = tp_calib.retail, era = tp_calib.era };
    return result;
end

-- Gear / BLU spell / trait detection is comparatively expensive, so the full
-- calculation is refreshed a few times per second rather than every frame.
get_calculation = function(force)
    local now = os.clock();
    if force or calc_cache.value == nil or (now - calc_cache.t) >= 0.25 then
        calc_cache.value = compute_calculation();
        calc_cache.t = now;
    end
    return calc_cache.value;
end


local function push_premium_style()
    imgui.PushStyleColor(ImGuiCol_WindowBg, colors.panel);
    imgui.PushStyleColor(ImGuiCol_Border, colors.border);
    imgui.PushStyleColor(ImGuiCol_Separator, colors.blue_dim);
    imgui.PushStyleColor(ImGuiCol_Text, colors.white);
    imgui.PushStyleColor(ImGuiCol_FrameBg, colors.panel2);
    imgui.PushStyleColor(ImGuiCol_PlotHistogram, colors.blue);
    imgui.PushStyleColor(ImGuiCol_Header, colors.blue_dim);
    imgui.PushStyleColor(ImGuiCol_HeaderHovered, colors.blue);
    imgui.PushStyleColor(ImGuiCol_HeaderActive, colors.blue_bright);

    imgui.PushStyleVar(ImGuiStyleVar_WindowPadding, { 12, 10 });
    imgui.PushStyleVar(ImGuiStyleVar_WindowRounding, 8.0);
    imgui.PushStyleVar(ImGuiStyleVar_WindowBorderSize, 1.0);
    imgui.PushStyleVar(ImGuiStyleVar_FrameRounding, 4.0);
    imgui.PushStyleVar(ImGuiStyleVar_ItemSpacing, { 7, 5 });
end

local function pop_premium_style()
    imgui.PopStyleVar(5);
    imgui.PopStyleColor(9);
end

local function section_header(title)
    imgui.Spacing();
    imgui.TextColored(colors.blue_bright, title);
    imgui.Separator();
end

local function premium_rule()
    imgui.Spacing();
    imgui.Separator();
    imgui.Spacing();
end

local function text_pair(label, value, value_color)
    imgui.TextColored(colors.gray, label);
    imgui.SameLine();
    imgui.TextColored(value_color or colors.white, value);
end

local function render_bar(label, value, cap, suffix)
    local frac = clamp(value / math.max(cap, 0.001), 0, 1);
    imgui.TextColored(colors.gray, label);
    imgui.ProgressBar(frac, { 240, 14 }, ('%.2f%s'):format(value, suffix or ''));
end


local function safe_tostring(v)
    if v == nil then return 'nil'; end
    if type(v) == 'table' then
        local parts = {};
        for k, x in pairs(v) do
            if type(x) ~= 'table' and type(x) ~= 'userdata' and type(x) ~= 'function' then
                table.insert(parts, tostring(k) .. '=' .. tostring(x));
            end
        end
        return '{' .. table.concat(parts, ', ') .. '}';
    end
    return tostring(v);
end


local function print_haste_check()
    local c = get_calculation(true);
    local _, pieces = detect_gear_haste();

    print(chat.header(addon.name):append(chat.message('Haste and Dual Wield check:')));
    for _, piece in ipairs(pieces) do
        print(chat.message(('  Gear: %s  %+g%%%s'):format(piece.name, piece.haste or 0,
            (piece.aug_haste or 0) ~= 0 and (' (augment %+g%%)'):format(piece.aug_haste) or '')));
    end
    print(chat.message(('  Gear haste:  %g%%  (cap 25%%)%s'):format(c.gear_haste or 0,
        (c.raw_gear_haste or 0) > 25 and (' - you have %g%%, %g%% is wasted'):format(c.raw_gear_haste, c.raw_gear_haste - 25) or '')));
    for _, src in ipairs(c.magic_haste_sources or {}) do
        print(chat.message('  Buff: ' .. src));
    end
    print(chat.message(('  Magic haste: %g%%  (cap 43.75%%)%s'):format(c.magic_haste or 0, c.auto_magic_haste and '' or '  [manual]')));
    print(chat.message(('  Job ability haste: %g%%  (cap 30%%)%s'):format(c.ja_haste or 0, c.auto_ja_haste and '' or '  [manual]')));
    if (c.delayp or 0) ~= 0 then
        print(chat.message(('  Delay %%: %+d%%  (gear %+d%%: %s)  - also changes TP per hit'):format(
            c.delayp, c.gear_delayp or 0, table.concat(c.delayp_pieces or {}, ', '))));
    end
    if c.hand_to_hand then
        local mi = c.martial_arts_info or {};
        print(chat.message(('  Hand-to-hand: delay %d - Martial Arts %d (trait %d + gear %d)%s'):format(
            c.main and c.main.delay or 0, c.martial_arts or 0, mi.trait or 0, mi.gear or 0, c.auto_martial_arts and '' or '  [manual]')));
    end
    print(chat.header(addon.name):append(chat.message('Total haste: '))
        :append(chat.success(('%g%%'):format(c.total_haste or 0)))
        :append(chat.message(c.haste_estimated and '  (~ = estimated, see /dpstp help)' or '')));
    if c.dual_wielding then
        local msg;
        if (c.missing_dw or 0) > 0 then
            msg = ('Dual Wield %g%% / %g%% needed -> need %g%% more'):format(c.total_dw or 0, c.required_dw or 0, c.missing_dw);
        elseif (c.excess_dw or 0) > 0 then
            msg = ('Dual Wield %g%% / %g%% needed -> %g%% over (lowers TP per hit for no speed)'):format(c.total_dw or 0, c.required_dw or 0, c.excess_dw);
        else
            msg = ('Dual Wield %g%% / %g%% needed -> exactly capped'):format(c.total_dw or 0, c.required_dw or 0);
        end
        print(chat.header(addon.name):append(chat.message(msg)));
    end
end

local function print_weapon_check()
    local main = get_weapon_info(0);
    local sub = get_weapon_info(1);

    print(chat.header(addon.name):append(chat.message('Weapon / multi-attack check:')));

    if main ~= nil then
        print(chat.message(
            ('  Main: %s (ID:%d) Delay:%d OAX:%s'):format(
                main.name or 'Unknown',
                main.id or 0,
                main.delay or 0,
                (main.oax and main.oax.label) or 'None'
            )
        ));
    else
        print(chat.message('  Main: none'));
    end

    if sub ~= nil then
        print(chat.message(
            ('  Sub : %s (ID:%d) Delay:%d OAX:%s'):format(
                sub.name or 'Unknown',
                sub.id or 0,
                sub.delay or 0,
                (sub.oax and sub.oax.label) or 'None'
            )
        ));
    else
        print(chat.message('  Sub : none'));
    end
end

local function print_trait_check()
    local value, info = detect_trait_dual_wield();

    print(chat.header(addon.name):append(chat.message('Automatic Trait Dual Wield check:')));
    print(chat.message(
        ('  Main job ID:%d Lv.%d -> %d%%'):format(
            info.main_job or 0,
            info.main_level or 0,
            info.main_dw or 0
        )
    ));
    print(chat.message(
        ('  Sub job  ID:%d Lv.%d -> %d%%'):format(
            info.sub_job or 0,
            info.sub_level or 0,
            info.sub_dw or 0
        )
    ));

    local blu = info.blu_info;
    if blu ~= nil and ((info.main_job or 0) == JOB_BLU or (info.sub_job or 0) == JOB_BLU) then
        print(chat.message(
            ('  BLU set spells read: %d | DW trait points: %d | BLU DW: %d%%'):format(
                #(blu.spells or {}),
                blu.points or 0,
                info.blu_dw or 0
            )
        ));
        if blu.error ~= nil then
            print(chat.error('  BLU spell reader: ' .. tostring(blu.error)));
        end
        for _, m in ipairs(blu.matched or {}) do
            print(chat.message(('    + %s (%d trait pts)'):format(m.name or 'Unknown', m.points or 0)));
        end
    end

    if value > 0 then
        print(chat.header(addon.name)
            :append(chat.message('Detected Trait DW: '))
            :append(chat.success(('%d%% (%s)'):format(value, info.source or ''))));
    else
        print(chat.header(addon.name)
            :append(chat.message('Detected Trait DW: '))
            :append(chat.message('0%')));
    end
end

local function print_blu_spells()
    local spells, err = get_set_blu_spells();
    print(chat.header(addon.name):append(chat.message('Current BLU spell-set memory check:')));
    if err ~= nil then
        print(chat.error('  ' .. tostring(err)));
        return;
    end
    print(chat.message(('  Detected %d set spell(s) via %s:'):format(#spells, blu_spell_reader.last_source or 'unknown')));
    for _, spell in ipairs(spells) do
        local pts = blu_dw_trait_spell_ids[tonumber(spell.id) or 0] or blu_dw_trait_spells[(spell.name or ''):lower()] or 0;
        local suffix = pts > 0 and ('  [DW +%d pts]'):format(pts) or '';
        print(chat.message(('  %02d: %s%s'):format(spell.slot or 0, spell.name ~= '' and spell.name or ('Spell ID ' .. tostring(spell.id)), suffix)));
    end
end

local function print_dw_check()
    local trait, ti = detect_trait_dual_wield();
    local gear, pieces = detect_gear_dual_wield();

    print(chat.header(addon.name):append(chat.message('Dual Wield check:')));
    print(chat.message(('  Main job %d (Lv%d): +%d%%   Support job %d (Lv%d): +%d%%'):format(
        ti.main_job or 0, ti.main_level or 0, ti.main_dw or 0, ti.sub_job or 0, ti.sub_level or 0, ti.sub_dw or 0)));

    if (ti.main_job == JOB_BLU or ti.sub_job == JOB_BLU) then
        local bi = ti.blu_info or {};
        local names = {};
        for _, m in ipairs(bi.matched or {}) do names[#names + 1] = m.name ~= '' and m.name or ('#' .. tostring(m.id)); end
        print(chat.message(('  Blue Magic: %d DW spell%s set -> +%d%%  (%s)  [spell list from: %s]'):format(
            #(bi.matched or {}), #(bi.matched or {}) == 1 and '' or 's', ti.blu_dw or 0,
            #names > 0 and table.concat(names, ', ') or 'none',
            blu_spell_reader.last_source or 'not read yet')));
        if (bi.error ~= nil and bi.error ~= '') then
            print(chat.warning('  ' .. bi.error));
        end
        print(chat.message('  (2 / 4 / 6 of Animating Wail, Blazing Bound, Quad. Continuum, Delta Thrust, Mortal Ray, Barbed Crescent = 10 / 15 / 25%)'));
    end

    print(chat.message(('  Trait used: +%d%%  (%s)  - traits do not stack, the best one counts'):format(trait or 0, ti.source or 'None')));

    if #pieces == 0 then
        print(chat.message('  Gear: none equipped with Dual Wield.'));
    else
        for _, piece in ipairs(pieces) do
            print(chat.message(('  Gear: %s  +%d%s'):format(piece.name, piece.dual_wield or 0,
                (piece.aug_dw or 0) > 0 and (' (augment +%d)'):format(piece.aug_dw) or '')));
        end
    end

    print(chat.header(addon.name):append(chat.message('Total Dual Wield: '))
        :append(chat.success(('%d%%'):format((trait or 0) + (gear or 0))))
        :append(chat.message(('  (trait %d + gear %d)'):format(trait or 0, gear or 0))));
    if not state.auto_trait_dw or not state.auto_gear_dw then
        print(chat.warning('  A manual /dpstp dw or geardw override is active - /dpstp dw auto and /dpstp geardw auto to use detection.'));
    end
end

local function print_stp_check()
    local total, pieces = detect_gear_store_tp();

    print(chat.header(addon.name):append(chat.message('Automatic Store TP check:')));

    if #pieces == 0 then
        print(chat.message('  No base or augmented Store TP equipment was detected.'));
        print(chat.message('  If you are wearing Store TP gear, send me this result.'));
    else
        for _, piece in ipairs(pieces) do
            print(chat.message(
                ('  %s (ID:%d)  Base:+%d  Aug:+%d  Total:+%d'):format(
                    piece.name,
                    piece.id or 0,
                    piece.base_stp or 0,
                    piece.aug_stp or 0,
                    piece.store_tp or 0
                )
            ));
        end

        print(chat.header(addon.name)
            :append(chat.message('Detected Store TP: '))
            :append(chat.success(('+%d'):format(total))));
    end
end

local function print_augment_check()
    print(chat.header(addon.name):append(chat.message('Equipped augment decode:')));

    local found = false;

    for slot = 0, 15 do
        local item, res = get_equipped_item(slot);
        if item ~= nil and res ~= nil then
            local augdata = decode_gear_augments(item);
            local aug_haste = augdata.haste;
            local aug_stp = augdata.store_tp;
            local aug_dw = augdata.dual_wield;
            local augments = augdata.decoded;

            if #augments > 0 then
                found = true;

                local name = get_resource_text(res, 'Name');
                if name == '' then
                    name = ('Item #%d'):format(res.Id or 0);
                end

                print(chat.message(
                    ('  %s (ID:%d)  AugHaste:%d%%'):format(
                        name,
                        res.Id or 0,
                        aug_haste
                    )
                ));

                for _, aug in ipairs(augments) do
                    print(chat.message(
                        ('    table:%d  id:0x%03X  raw:%d'):format(
                            aug.table_id or 0,
                            aug.id or 0,
                            aug.raw or 0
                        )
                    ));
                end
            end
        end
    end

    if not found then
        print(chat.message('  No standard augment blocks detected on equipped gear.'));
    end
end

local function scan_equipped_gear()
    print(chat.header(addon.name):append(chat.message('Equipped gear scan:')));

    local slot_names = {
        [0]='Main', [1]='Sub', [2]='Range', [3]='Ammo',
        [4]='Head', [5]='Body', [6]='Hands', [7]='Legs',
        [8]='Feet', [9]='Neck', [10]='Waist', [11]='Ear1',
        [12]='Ear2', [13]='Ring1', [14]='Ring2', [15]='Back'
    };

    for slot = 0, 15 do
        local item, res = get_equipped_item(slot);

        if res ~= nil then
            local name = get_resource_text(res, 'Name');
            if name == '' then name = ('Item #%d'):format(res.Id or 0); end

            print(chat.message(
                ('[%s] %s (ID:%d)'):format(
                    slot_names[slot] or tostring(slot),
                    name,
                    res.Id or (item and item.Id) or 0
                )
            ));

            local fields = {
                'Description',
                'Description1',
                'Description2',
                'LogName',
                'Name',
                'Flags',
                'Slots',
                'Level',
                'Jobs',
                'Type',
                'Skill',
                'Delay',
                'Damage',
            };

            for _, field in ipairs(fields) do
                local ok, value = pcall(function() return res[field]; end);
                if ok and value ~= nil then
                    local s = safe_tostring(value);
                    if s ~= '' and s ~= 'nil' then
                        print(chat.message(('  %s = %s'):format(field, s)));
                    end
                end
            end

            -- Inventory item data can contain augment / extdata information.
            if item ~= nil then
                local inv_fields = { 'Id', 'Count', 'Flags', 'Price', 'Extra' };
                for _, field in ipairs(inv_fields) do
                    local ok, value = pcall(function() return item[field]; end);
                    if ok and value ~= nil then
                        local s = safe_tostring(value);
                        if s ~= '' and s ~= 'nil' then
                            print(chat.message(('  item.%s = %s'):format(field, s)));
                        end
                    end
                end
            end
        end
    end

    print(chat.header(addon.name):append(chat.success(
        'Scan complete. Screenshot/copy this output for me.'
    )));
end

local function print_blu_packet_check()
    print(chat.header(addon.name):append(chat.message('BLU 0x102 packet diagnostic:')));
    print(chat.message(('  0x102 packets seen: %d'):format(blu_spell_reader.packet_102_count or 0)));

    if (blu_spell_reader.packet_102_count or 0) == 0 then
        print(chat.error('  No 0x102 packet has been observed yet.'));
        print(chat.message('  Open Blue Magic > Set Spells and change one spell, then run this again.'));
        return;
    end

    print(chat.message(('  Last size: %s | JobId: %s | IsSubJob: %s | SpellId: %s'):format(
        tostring(blu_spell_reader.packet_102_last_size),
        tostring(blu_spell_reader.packet_102_last_job),
        tostring(blu_spell_reader.packet_102_last_sub),
        tostring(blu_spell_reader.packet_102_last_spellid)
    )));

    local raw = blu_spell_reader.packet_102_last_raw or {};
    local parts = {};
    for i = 1, 20 do
        parts[#parts + 1] = tostring(raw[i] or 0);
    end
    print(chat.message('  Raw spell slots: ' .. table.concat(parts, ', ')));

    local cache = blu_spell_reader.packet_cache;
    if cache ~= nil then
        local known = 0;
        local learned = {};
        for i = 1, 20 do
            if cache.known ~= nil and cache.known[i] then
                known = known + 1;
                learned[#learned + 1] = ('%d=%d'):format(i, cache.raw[i] or 0);
            end
        end
        print(chat.success(('  BLU packet cache: ACTIVE | learned slots: %d/20'):format(known)));
        if cache.last_changed_slot ~= nil then
            print(chat.message(('  Last learned slot: %d -> raw spell id %d'):format(
                cache.last_changed_slot, cache.last_changed_spell or 0)));
        end
        if #learned > 0 then
            print(chat.message('  Cached slots: ' .. table.concat(learned, ', ')));
        end
    else
        print(chat.error('  BLU packet cache: NOT ACTIVE'));
    end
end


-- ============================================================================
-- Local DPS logger
-- Writes only to the player's own Ashita addon folder; no network traffic.
-- The parser intentionally keys off the local player's combat log lines.
-- ============================================================================
local dpstp_open_tab;  -- assigned in the UI section (hero window tabs)

local print_augment_scan, print_gear_audit;   -- defined once the best-set module is wired up

local function print_help()
    local h = function(t) print(chat.message('  ' .. t)); end
    print(chat.header(addon.name):append(chat.message('Commands:')));
    h('/dpstp                  Toggle window   (show | hide)');
    h('/dpstp dw auto|<n>      Job-trait Dual Wield');
    h('/dpstp geardw auto|<n>  Gear Dual Wield');
    h('/dpstp stp auto|<n>     Total Store TP');
    h('/dpstp haste auto|<n>   Gear Haste');
    h('/dpstp magic auto|<n>   Magic Haste');
    h('/dpstp jahaste auto|<n> Job ability haste (Haste Samba etc.)');
    h('/dpstp march auto|<n>   Haste % per March from your bard (Soul Voice / Marcato seen automatically)');
    h('/dpstp ma auto|<n>      Martial Arts (hand-to-hand delay reduction)');
    h('/dpstp desperate 0-5    Desperate Blows merits (Last Resort haste)');
    h('/dpstp formula retail|era|auto   TP-per-hit formula');
    h('/dpstp prestige [JOB] 0-5  CatsEyeXI prestige tier (no job = SAM)');
    h('/dpstp acc              Refresh ACC / ATT from /checkparam');
    h('/dpstp equip | prestigetab | dpslog   Open a tab');
    h('/dpstp best             Best TP set from your bags (Best TP tab; advice only, never equips)');
    h('/dpstp bestws           Best weaponskill set (Best WS tab; advice only)');
    h('/dpstp best ws <name>|auto     Weaponskill to optimise for (CatsEyeXI data)');
    h('/dpstp best upgrades on|off    Also look for gear you don\'t have (CatsEyeXI wiki + client data)');
    h('/dpstp best mode ace|cw|wew|any  Only gear your game mode can get (upgrades)');
    h('/dpstp best weapons on|off     Also try other weapons (yours, and the gear list\'s with upgrades on)');
    h('/dpstp best tp <1000-3000>     TP you weaponskill at');
    h('/dpstp best eva|def|vit <n>|auto  Set the enemy by hand (auto = estimate from the Enemy row)');
    h('/dpstp food [name|none] The food you are eating (auto-detected when you eat)');
    h('/dpstp wsret [on|off|reset] TP after WS: seen in game vs the model (on = print each WS)');
    h('/dpstp log on|off       Local DPS log');
    h('/dpstp reset            Everything back to auto');
    h('Checks: hastecheck weaponcheck traitcheck dwcheck stpcheck augcheck');
    h('        gearaudit (every worn item + where each number came from)');
    h('        augscan   (every augmented item in your bags, with unknown IDs)');
    h('        bluspells packetcheck bluscan scan');
end

local function set_numeric(field, args, label)
    if #args < 3 then
        print(chat.header(addon.name)
            :append(chat.error(('Usage: /dpstp %s <number>'):format(args[2] or ''))));
        return;
    end

    local v = tonumber(args[3]);
    if v == nil then
        print(chat.header(addon.name):append(chat.error('Value must be a number.')));
        return;
    end

    state[field] = v;
    print(chat.header(addon.name)
        :append(chat.message(label .. ': '))
        :append(chat.success(('%g'):format(v))));
end



-- True character Accuracy is not exposed by Ashita v4's IPlayer interface.
-- /checkparam is the game's own authoritative total and includes gear, augments,
-- skill, traits, buffs and food. We only request it manually to avoid polling.
local function request_checkparam()
    state.checkparam_last_request = os.clock();
    AshitaCore:GetChatManager():QueueCommand(1, '/checkparam <me>');
    print(chat.header(addon.name):append(chat.message('Refreshing total ACC from /checkparam...')));
end

local function parse_checkparam_line(raw)
    local line = tostring(raw or '');
    if line.strip_colors then line = line:strip_colors(); end
    if line.strip_translate then line = line:strip_translate(); end

    -- English client forms seen across retail/private-server checkparam output.
    local acc = line:match('[Aa]ccuracy%s*[:=]?%s*(%d+)')
        or line:match('[Aa]cc%.?%s*[:=]?%s*(%d+)');
    local att = line:match('[Aa]ttack%s*[:=]?%s*(%d+)')
        or line:match('[Aa]tk%.?%s*[:=]?%s*(%d+)');

    if acc then state.checkparam_accuracy = tonumber(acc); end
    if att then state.checkparam_attack = tonumber(att); end
end

ashita.events.register('command', 'command_cb', function (e)
    local args = e.command:args();

    if (#args == 0 or not args[1]:any('/dpstp')) then
        return;
    end

    e.blocked = true;

    -- Refresh true character Accuracy using the game's /checkparam result.
    if (#args >= 2 and args[2]:any('acc', 'accuracy', 'checkparam')) then
        request_checkparam();
        return;
    end

    -- CatsEyeXI Prestige tiers.
    -- Usage: /dpstp prestige            list your tiers
    --        /dpstp prestige 0-5        Samurai (Store TP)
    --        /dpstp prestige DRK 3      any job
    if (#args >= 2 and args[2]:any('prestige')) then
        if dpprestige == nil then
            print(chat.header(addon.name):append(chat.error('dpprestige.lua is missing from the addon folder.')));
            return;
        end
        local job, value = 'SAM', nil;
        if #args >= 4 then job, value = args[3]:upper(), tonumber(args[4]);
        elseif #args == 3 then value = tonumber(args[3]); if value == nil then job = args[3]:upper(); end end
        if value == nil then
            local parts = {};
            for _, j in ipairs(dpprestige.JOBS) do
                local t = dpprestige.tier(j.job);
                if t > 0 then parts[#parts + 1] = ('%s %s'):format(j.job, dpprestige.ROMAN[t]); end
            end
            print(chat.header(addon.name):append(chat.message('Prestige: '))
                :append(chat.success(#parts > 0 and table.concat(parts, ', ') or 'none set'))
                :append(chat.message(('  (Store TP +%d)  Usage: /dpstp prestige [JOB] 0-5'):format(dpprestige.total('stp')))));
            return;
        end
        if not dpprestige.set_tier(job, value) then
            print(chat.header(addon.name):append(chat.error('Unknown job: ' .. job)));
            return;
        end
        local t = dpprestige.tier(job);
        print(chat.header(addon.name):append(chat.message(job .. ' prestige set to '))
            :append(chat.success(t > 0 and dpprestige.ROMAN[t] or 'none')));
        return;
    end

    -- Optional local DPS logger. Logging defaults OFF on every addon load.
    if (#args >= 2 and args[2]:any('log')) then
        if (#args == 2) then
            dps_log_status();
            return;
        end
        if (#args == 3 and args[3]:any('on')) then
            dps_log_start();
            return;
        end
        if (#args == 3 and args[3]:any('off')) then
            dps_log_stop();
            return;
        end
        print(chat.header(addon.name):append(chat.message('Usage: /dpstp log [on|off]')));
        return;
    end


    if (#args == 1) then
        state.visible[1] = not state.visible[1];
        return;
    end

    local cmd = args[2]:lower();

    -- Values that can be auto-detected or set by hand: /dpstp <name> auto|<number>
    local overrides = {
        dw     = { 'trait_dw',    'auto_trait_dw',    'Trait Dual Wield', 0, 95 },
        geardw = { 'gear_dw',     'auto_gear_dw',     'Gear Dual Wield',  0, 95 },
        stp    = { 'store_tp',    'auto_store_tp',    'Store TP',         0, 999 },
        haste  = { 'gear_haste',  'auto_gear_haste',  'Gear Haste',       0, 100 },
        magic  = { 'magic_haste', 'auto_magic_haste', 'Magic Haste',    -100, 43.75 },
        jahaste = { 'ja_haste',   'auto_ja_haste',    'Job Ability Haste', -30, 30 },
    };

    local o = overrides[cmd];
    if o ~= nil then
        local arg = args[3] and args[3]:lower() or nil;
        if arg == nil then
            print(chat.header(addon.name):append(chat.message(('%s: %s'):format(o[3],
                state[o[2]] and 'auto' or ('%g (manual)'):format(state[o[1]] or 0)))));
        elseif arg == 'auto' then
            state[o[2]] = true;
            print(chat.header(addon.name):append(chat.message(o[3] .. ': ')):append(chat.success('auto')));
        else
            local v = tonumber(arg);
            if v == nil then
                print(chat.header(addon.name):append(chat.error(('Usage: /dpstp %s auto|<number>'):format(cmd))));
            else
                state[o[1]] = math.max(o[4], math.min(o[5], v));
                state[o[2]] = false;
                print(chat.header(addon.name):append(chat.message(o[3] .. ': ')):append(chat.success(('%g (manual)'):format(state[o[1]]))));
            end
        end
        get_calculation(true);
        return;
    end

    if cmd == 'ma' or cmd == 'martialarts' then
        local arg = args[3] and args[3]:lower() or nil;
        if arg == 'auto' then state.martial_arts = nil;
        elseif tonumber(arg) then state.martial_arts = math.max(0, math.min(400, tonumber(arg))); end
        local c = get_calculation(true);
        local info = c.martial_arts_info or {};
        print(chat.header(addon.name):append(chat.message(('Martial Arts: %s  (detected: trait %d + gear %d)'):format(
            state.martial_arts and ('%g (manual)'):format(state.martial_arts) or 'auto', info.trait or 0, info.gear or 0))));
        return;
    end

    if cmd == 'desperate' or cmd == 'desperateblows' then
        local v = tonumber(args[3] or '');
        if v ~= nil then state.desperate_blows = math.max(0, math.min(5, math.floor(v))); get_calculation(true); end
        print(chat.header(addon.name):append(chat.message(('Desperate Blows merits: %d  (Last Resort +%d%% haste with a two-handed weapon)'):format(
            state.desperate_blows, state.desperate_blows * 2))));
        return;
    end

    if cmd == 'march' then
        local arg = args[3] and args[3]:lower() or nil;
        if arg == 'auto' then state.march_pct = nil;
        elseif tonumber(arg) then state.march_pct = math.max(0, math.min(30, tonumber(arg))); end
        print(chat.header(addon.name):append(chat.message(('March haste: %s'):format(
            state.march_pct and ('%g%% each (manual)'):format(state.march_pct) or 'auto (Advancing 6.4% / Victory 5.7%, lv75 bard estimate)'))));
        get_calculation(true);
        return;
    end

    -- /dpstp checkdata: the client's item data vs the CatsEyeXI server stats (dpsrvstats),
    -- for every item the server list has. Reads local data only; writes checkdata.log.
    if cmd == 'checkdata' then
        local SV = dpbest and dpbest.server_stats or nil;
        if SV == nil then
            print(chat.header(addon.name):append(chat.error('Server stats (dpsrvstats.lua) are not loaded.')));
            return;
        end
        local rm = AshitaCore:GetResourceManager();
        local lines, n, nw = {}, 0, 0;
        local wbad, hbad, sbad = 0, 0, 0;
        local h2h_off = {};   -- server delay - client delay, hand-to-hand
        for id, sv in pairs(SV) do
            if type(id) == 'number' and type(sv) == 'table' then
                local res = rm:GetItemById(id);
                if res ~= nil then
                    n = n + 1;
                    local name = get_resource_text(res, 'Name');
                    local cd, cy = tonumber(res.Damage) or 0, tonumber(res.Delay) or 0;
                    local skill = tonumber(res.Skill) or 0;
                    if sv.y ~= nil and cy > 0 then
                        nw = nw + 1;
                        local conv, convd = cy, cd;
                        if skill == EX.SKILL_H2H then
                            local k = ('delay %+d, damage %+d'):format(sv.y - cy, (sv.d or cd) - cd);
                            h2h_off[k] = (h2h_off[k] or 0) + 1;
                            if conv < 480 then conv, convd = conv + 240, math.max(0, cd - 3); end
                        end
                        if conv ~= sv.y or (sv.d ~= nil and convd ~= sv.d) then
                            wbad = wbad + 1;
                            lines[#lines + 1] = ('WEAPON %d %s (skill %d): client %d/%d (as read %d/%d), server %s/%s'):format(
                                id, name, skill, cd, cy, convd, conv, tostring(sv.d), tostring(sv.y));
                        end
                    end
                    local desc = get_resource_text(res, 'Description');
                    local th = extract_haste_from_text(desc);
                    if th ~= (tonumber(sv.haste) or 0) then
                        hbad = hbad + 1;
                        lines[#lines + 1] = ('HASTE %d %s: text %d%%, server %d%%'):format(id, name, th, tonumber(sv.haste) or 0);
                    end
                    local ts = 0;
                    for v in desc:lower():gmatch('store%s*tp"?%s*([%+%-]%d+)') do ts = ts + tonumber(v); end
                    if ts ~= (tonumber(sv.store_tp) or 0) then
                        sbad = sbad + 1;
                        lines[#lines + 1] = ('STORE TP %d %s: text %d, server %d'):format(id, name, ts, tonumber(sv.store_tp) or 0);
                    end
                end
            end
        end
        table.sort(lines);
        local offs = {};
        for k, c in pairs(h2h_off) do offs[#offs + 1] = ('%s: %d'):format(k, c); end
        table.sort(offs);
        table.insert(lines, 1, ('%d items checked (%d weapons). Weapon damage/delay differ: %d. Haste text differs: %d. Store TP text differs: %d.'):format(n, nw, wbad, hbad, sbad));
        table.insert(lines, 2, 'Hand-to-hand, server minus client (count): ' .. table.concat(offs, ', '));
        table.insert(lines, 3, 'The calculations use the server numbers wherever they exist; text only for items the server list lacks.');
        local path = addon_dir() .. 'checkdata.log';
        local f = io.open(path, 'w');
        if f then f:write(table.concat(lines, '\n'), '\n'); f:close(); end
        for i = 1, 2 do print(chat.header(addon.name):append(chat.message(lines[i]))); end
        print(chat.header(addon.name):append(chat.message('Full list: ' .. path)));
        return;
    end

    if cmd == 'formula' then
        local arg = args[3] and args[3]:lower() or nil;
        if arg == 'retail' or arg == 'era' or arg == 'auto' then
            state.tp_formula = arg;
            get_calculation(true);
        end
        local f, mode = active_tp_formula();
        print(chat.header(addon.name):append(chat.message(('TP formula: %s (%s)  |  evidence retail %d / era %d'):format(
            f, mode, tp_calib.retail, tp_calib.era))));
        if arg ~= nil and arg ~= 'retail' and arg ~= 'era' and arg ~= 'auto' then
            print(chat.header(addon.name):append(chat.message('Usage: /dpstp formula retail|era|auto')));
        end
        return;
    end

    if cmd == 'wsret' then
        local R = EX.wsret;
        local sub = (args[3] or ''):lower();
        if R == nil then
            print(chat.header(addon.name):append(chat.error('dpwsret.lua is not available.')));
        elseif sub == 'on' or sub == 'off' then
            state.wsret_echo = (sub == 'on');
            print(chat.header(addon.name):append(chat.message('TP after WS in chat: ' .. sub)));
        elseif sub == 'reset' then
            R.reset();
            print(chat.header(addon.name):append(chat.message('TP after WS check cleared.')));
        else
            local hdr = chat.header(addon.name);
            if R.n == 0 then
                print(hdr:append(chat.message('TP after WS: no weaponskill seen yet. Use one, then /dpstp wsret again.')));
            else
                print(hdr:append(chat.message(('TP after WS: the rule explains %d of %d weaponskills. Average seen %.0f%s.'):format(
                    R.fits, R.n, R.avg_seen() or 0,
                    R.model_avg and (', model average %.0f'):format(R.model_avg) or ''))));
                for i = math.max(1, #R.log - 4), #R.log do
                    print(chat.header(addon.name):append(chat.message('  ' .. (R.log[i].ws and (R.log[i].ws .. ': ') or '') .. R.describe(R.log[i]))));
                end
            end
        end
        return;
    end

    if cmd == 'food' then
        local F = EX.dpfood;
        local name = table.concat(args, ' ', 3);
        if F == nil then
            print(chat.header(addon.name):append(chat.error('dpfood.lua is missing from the addon folder.')));
        elseif name == '' then
            local id, _, unknown = EX.current_food();
            print(chat.header(addon.name):append(chat.message(id and ('Eating: ' .. F.LIST[id].n) or (unknown and 'Food buff on, food unknown - /dpstp food <name>' or 'No food.'))));
        elseif name:lower() == 'none' then
            EX.food.id, EX.food.expires = nil, 0;
            print(chat.header(addon.name):append(chat.message('Food cleared.')));
        else
            local found = tonumber(name);
            if found == nil or F.LIST[found] == nil then
                found = nil;
                for id, f in pairs(F.LIST) do
                    if f.n:lower() == name:lower() then found = id; end
                    pcall(function()
                        local res = AshitaCore:GetResourceManager():GetItemById(id);
                        if res and get_resource_text(res, 'Name'):lower() == name:lower() then found = id; end
                    end);
                end
            end
            if found then
                EX.food.id, EX.food.expires = found, 0;
                print(chat.header(addon.name):append(chat.success('Eating: ' .. F.LIST[found].n)));
            else
                print(chat.header(addon.name):append(chat.error('Unknown food: ' .. name)));
            end
        end
        if calc_cache_reset ~= nil then calc_cache_reset(); end
        return;
    end

    if cmd == 'best' or cmd == 'bestset' or cmd == 'besttp' or cmd == 'bestws' then
        if dpbest == nil then
            print(chat.header(addon.name):append(chat.error('dpbest.lua is missing from the addon folder.')));
            return;
        end
        local mode = (cmd == 'bestws') and 'ws' or 'tp';
        local sub_cmd = args[3] and args[3]:lower() or nil;
        local P = dpbest.params;
        if sub_cmd == 'eva' or sub_cmd == 'def' or sub_cmd == 'vit' then
            local v = tonumber(args[4] or '');
            if args[4] == 'auto' then v = nil; end
            if args[4] ~= nil and (args[4] == 'auto' or v ~= nil) then
                P[sub_cmd] = v;
                print(chat.header(addon.name):append(chat.message(('Best set: enemy %s = %s'):format(sub_cmd, v and tostring(v) or 'auto'))));
            else
                print(chat.header(addon.name):append(chat.error(('Usage: /dpstp best %s <number>|auto'):format(sub_cmd))));
            end
            return;
        elseif sub_cmd == 'ws' and mode == 'tp' then
            local name = table.concat(args, ' ', 4);
            local W = dpbest.dpws;
            if name == '' then
                print(chat.header(addon.name):append(chat.error('Usage: /dpstp best ws <weaponskill name>|auto')));
            elseif name:lower() == 'auto' then
                P.ws_name = nil;
                print(chat.header(addon.name):append(chat.message('Best set: weaponskill = auto (last used, else best for your weapon)')));
            else
                local found = nil;
                if W then for n in pairs(W.LIST) do if n:lower() == name:lower() then found = n; end end end
                if found then
                    P.ws_name = found;
                    print(chat.header(addon.name):append(chat.message('Best set: weaponskill = ' .. found)));
                else
                    print(chat.header(addon.name):append(chat.error('Unknown weaponskill: ' .. name)));
                end
            end
            return;
        elseif sub_cmd == 'upgrades' then
            local v = (args[4] or ''):lower();
            if v == 'on' or v == 'off' then P.upgrades = (v == 'on'); end
            print(chat.header(addon.name):append(chat.message('Best set upgrades (gear you don\'t have): ' .. (P.upgrades and 'on' or 'off'))));
            return;
        elseif sub_cmd == 'simlength' then
            -- /dpstp best simlength [minutes] [weaponskills]
            local m, n = tonumber(args[4] or ''), tonumber(args[5] or '');
            if m and dpbest.set_sim_length then dpbest.set_sim_length('tp', m); end
            if n and dpbest.set_sim_length then dpbest.set_sim_length('ws', n); end
            print(chat.header(addon.name):append(chat.message(('Best set simulation: %d minutes (TP), %d weaponskills (WS)'):format(
                P.sim_minutes or 120, P.sim_ws or 2000))));
            return;
        elseif sub_cmd == 'pause' then
            local v = (args[4] or ''):lower();
            if v == 'on' or v == 'off' then P.pause_busy = (v == 'on'); end
            print(chat.header(addon.name):append(chat.message('Calculations pause while you fight or the window is hidden: ' .. ((P.pause_busy ~= false) and 'on' or 'off'))));
            return;
        elseif sub_cmd == 'robust' then
            local v = (args[4] or ''):lower();
            if v == 'on' or v == 'off' then P.robust = (v == 'on'); end
            print(chat.header(addon.name):append(chat.message('Best set: enemy check (other levels / high evasion / high defense): ' .. ((P.robust ~= false) and 'on' or 'off'))));
            return;
        elseif sub_cmd == 'joint' then
            local v = (args[4] or ''):lower();
            if v == 'on' or v == 'off' then P.joint = (v == 'on'); if v == 'off' then P.ws_tp_at = nil; end end
            print(chat.header(addon.name):append(chat.message('Best set: TP and WS sets worked out together: ' .. ((P.joint ~= false) and 'on' or 'off'))));
            return;
        elseif sub_cmd == 'weapons' then
            local v = (args[4] or ''):lower();
            if v == 'on' or v == 'off' then P.weapons = (v == 'on'); end
            print(chat.header(addon.name):append(chat.message('Best set: also try other weapons: ' .. ((P.weapons ~= false) and 'on' or 'off'))));
            return;
        elseif sub_cmd == 'mode' then
            local v = (args[4] or ''):upper();
            if v == 'ACE' or v == 'CW' or v == 'WEW' or v == 'ANY' then
                P.gear_mode = (v == 'ANY') and 'any' or v;
                print(chat.header(addon.name):append(chat.message('Upgrades: gear your game mode can get = ' .. P.gear_mode)));
            else
                print(chat.header(addon.name):append(chat.error('Usage: /dpstp best mode ace|cw|wew|any')));
            end
            return;
        elseif sub_cmd == 'tp' and mode == 'tp' then
            local v = tonumber(args[4] or '');
            if v and v >= 1000 and v <= 3000 then
                P.ws_tp = math.floor(v);
                print(chat.header(addon.name):append(chat.message(('Best set: weaponskill at %d TP'):format(P.ws_tp))));
            else
                print(chat.header(addon.name):append(chat.error('Usage: /dpstp best tp <1000-3000>')));
            end
            return;
        end
        dpstp_open_tab(mode == 'ws' and 'best_ws' or 'best_tp');
        if dpbest.busy and dpbest.busy() then
            print(chat.header(addon.name):append(chat.error('A calculation is already running: wait for it (or press Cancel).')));
            return;
        end
        -- the search runs in the background (a slice per frame) and prints when it is done
        local calc_in = get_calculation(true);
        local function report(r)
            if mode == 'ws' then
                print(chat.header(addon.name):append(chat.message(('Best WS set (%s @ %d TP): %.0f -> %.0f damage (%+.1f%%)'):format(
                    r.ctx.ws_name or '?', r.ctx.ws_tp, r.current.ws_dmg, r.best.ws_dmg, r.gain))));
            else
                print(chat.header(addon.name):append(chat.message(('Best TP set: %.0f -> %.0f DPS (%+.1f%%)'):format(r.current.dps, r.best.dps, r.gain))));
            end
            local sim = r.sim;
            if sim ~= nil and sim.error == nil then
                print(chat.header(addon.name):append(chat.message(('Simulated: %.0f -> %.0f (10-90%%: %.0f-%.0f), best set wins %.0f%% of %s'):format(
                    sim.cur.mean, sim.best.mean, sim.best.p10, sim.best.p90, sim.win * 100, mode == 'ws' and 'weaponskills' or 'minutes'))));
            end
            local up = r.upgrades;
            if up ~= nil and up.error ~= nil then
                print(chat.header(addon.name):append(chat.error('Upgrades: ' .. up.error)));
            elseif up ~= nil then
                local unit = mode == 'ws' and 'damage' or 'DPS';
                if #up.singles == 0 then
                    print(chat.header(addon.name):append(chat.message('Upgrades: nothing in the gear list beats your best set.')));
                else
                    print(chat.header(addon.name):append(chat.message(('Upgrades (gear you don\'t have, %s, mode %s):'):format(
                        unit, P.gear_mode))));
                    for _, u in ipairs(up.singles) do
                        print(chat.header(addon.name):append(chat.message('  ' .. dpbest.describe_upgrade(u))));
                    end
                    print(chat.header(addon.name):append(chat.message(('  Best in slot with everything: %.0f %s (%+.1f%%), %d piece%s you don\'t have.'):format(
                        up.bis.dps, unit, up.bis.pct, #up.bis.missing, #up.bis.missing == 1 and '' or 's'))));
                    if up.plan and #up.plan > 0 then
                        print(chat.header(addon.name):append(chat.message('  Upgrade path (in order, each on top of the ones before):')));
                        for i, st in ipairs(up.plan) do
                            print(chat.header(addon.name):append(chat.message(('    %d. %s: %s %+.1f%% -> total %+.1f%% [%s]'):format(
                                i, (dpbest.SLOT_NAME[st.slot] or '?'):gsub(' %d$', ''), st.item.name, st.pct, st.total_pct, st.diff_word or '?'))));
                        end
                    end
                end
            end
            local wp = r.weapons;
            if wp ~= nil and wp.error ~= nil then
                print(chat.header(addon.name):append(chat.error('Weapons: ' .. wp.error)));
            elseif wp ~= nil then
                if #wp.list == 0 and #(wp.subs or {}) == 0 then
                    print(chat.header(addon.name):append(chat.message(('Weapons: none of %d beats %s.'):format(wp.count, wp.cur.name))));
                else
                    print(chat.header(addon.name):append(chat.message(('Weapons (vs %s, %s):'):format(wp.cur.name, wp.cur.ws or 'no WS'))));
                    for _, s in ipairs(wp.list) do
                        print(chat.header(addon.name):append(chat.message('  ' .. dpbest.describe_weapon(s, 'Main'))));
                    end
                    if wp.owned_best and wp.owned_best.item.db == nil then
                        print(chat.header(addon.name):append(chat.message('  Best of yours: ' .. dpbest.describe_weapon(wp.owned_best, 'Main'))));
                    end
                    for _, s in ipairs(wp.subs or {}) do
                        print(chat.header(addon.name):append(chat.message('  ' .. dpbest.describe_weapon(s, 'Off hand'))));
                    end
                end
                if wp.bis then
                    print(chat.header(addon.name):append(chat.message(('  Best in slot with weapons: %s (%s) %+.1f%%, %d armour piece%s you don\'t have.'):format(
                        wp.bis.item and wp.bis.item.name or wp.cur.name, wp.bis.ws or 'no WS', wp.bis.pct, #wp.bis.missing, #wp.bis.missing == 1 and '' or 's'))));
                end
            end
        end
        if sub_cmd == 'equip' or sub_cmd == 'apply' then
            print(chat.header(addon.name):append(chat.message('dpstp only shows the best set - change your gear yourself.')));
        end
        local function work() (dpbest.calculate_all or dpbest.calculate)(calc_in, mode); end
        local function done(ok, err)
            local r = ok and dpbest.states[mode].result or nil;
            if r == nil then
                local msg = (not ok and tostring(err):gsub('^[^:]*:%d+: ', '')) or dpbest.states[mode].error or 'Could not calculate.';
                if not ok and dpbest.states[mode] then dpbest.states[mode].error = msg; end
                print(chat.header(addon.name):append(chat.error(msg)));
                return;
            end
            report(r);
        end
        if dpbest.start_job and dpbest.start_job(mode == 'ws' and 'Calculating the best WS set' or 'Calculating the best TP set', work, done) then
            print(chat.header(addon.name):append(chat.message('Calculating in the background: the result will be printed here when it is done.')));
        else
            local ok, err = pcall(work);
            done(ok, err);
        end
        return;
    end

    if cmd == 'equip' or cmd == 'gear' or cmd == 'dpslog' or cmd == 'prestigetab' then
        dpstp_open_tab(cmd == 'gear' and 'equip' or (cmd == 'dpslog' and 'log' or (cmd == 'prestigetab' and 'prestige' or cmd)));
        return;
    end
    if cmd == 'show' then state.visible[1] = true; return; end
    if cmd == 'hide' then state.visible[1] = false; return; end

    if cmd == 'reset' then
        state.auto_trait_dw, state.auto_gear_dw, state.auto_store_tp = true, true, true;
        state.auto_gear_haste, state.auto_magic_haste = true, true;
        state.auto_ja_haste, state.march_pct = true, nil;
        state.martial_arts = nil;
        state.tp_formula = 'auto';
        tp_calib.retail, tp_calib.era = 0, 0;
        state.ws_return = nil;
        get_calculation(true);
        print(chat.header(addon.name):append(chat.success('All values reset to auto-detect.')));
        return;
    end

    local checks = {
        hastecheck = print_haste_check,
        weaponcheck = print_weapon_check,
        traitcheck = print_trait_check,
        bluspells = print_blu_spells,
        packetcheck = print_blu_packet_check,
        bluscan = print_blu_memory_scan,
        dwcheck = print_dw_check,
        stpcheck = print_stp_check,
        augcheck = print_augment_check,
        augscan = print_augment_scan,
        gearaudit = print_gear_audit,
        scan = scan_equipped_gear,
    };
    if checks[cmd] ~= nil then
        checks[cmd]();
        return;
    end

    print_help();
end);

ashita.events.register('text_in', 'dps_logger_text_cb', function (e)
    if e ~= nil then
        local raw = e.message or e.modified or '';
        dps_process_line(raw);
        if dpprestige ~= nil and dpprestige.capture_line then dpprestige.capture_line(raw); end
    end
end);

-- /checkparam results. LSB sends these as battle messages (0x029), one per
-- line, all of which contain the word "Accuracy" in the client's text:
--   712 main hand  (param = ACC, value = ATT)
--   713 sub hand   (0 / 0 when not dual wielding)
--   714 ranged     (0 / 0 without a ranged weapon or throwing ammo)
--   715 evasion / defense
-- Reading the packet keeps main-hand ACC separate from the sub/ranged lines
-- (the old text parser kept whichever "Accuracy" line arrived last).
local CHECKPARAM_MSG = { [712] = 'main', [713] = 'sub', [714] = 'range', [715] = 'def' };

ashita.events.register('packet_in', 'dpstp_blu_set_cb', function (e)
    capture_blu_set_packet(e);
    capture_haste_spell(e);
end);

ashita.events.register('packet_in', 'dpstp_checkparam_cb', function (e)
    if e.id == 0x08C and EX.dpchar ~= nil then
        -- merit allocations (CatsEyeXI sends the full list at every zone-in)
        pcall(function()
            if EX.dpchar.on_packet(e.data) then
                local f = EX.merits_file();
                if f then EX.dpchar.save(f); end
            end
        end);
        return;
    end
    if e.id ~= 0x029 then return; end
    local ok, target, param, value, msg = pcall(function ()
        return struct.unpack('I4', e.data, 0x08 + 1),
               struct.unpack('I4', e.data, 0x0C + 1),
               struct.unpack('I4', e.data, 0x10 + 1),
               struct.unpack('H',  e.data, 0x18 + 1);
    end);
    if not ok then return; end
    local me = AshitaCore:GetMemoryManager():GetParty():GetMemberServerId(0);
    local mid = bit.band(msg or 0, 0x7FFF);
    -- your /check of a monster: actor = you, target = the monster, param = its level
    if EX.dpenemy and EX.dpenemy.is_check_msg(mid) then
        local okc, actor, tindex = pcall(function()
            return struct.unpack('I4', e.data, 0x04 + 1), struct.unpack('H', e.data, 0x16 + 1);
        end);
        if okc and actor == me and target ~= me then pcall(EX.on_check_reply, target, tindex, param, mid); end
        return;
    end
    local kind = CHECKPARAM_MSG[mid];
    if kind == nil then return; end

    if target ~= me then return; end -- ignore /checkparam on your pet

    if kind == 'main' then
        state.checkparam_accuracy = param;
        state.checkparam_attack   = value;
        state.checkparam_sub_acc, state.checkparam_sub_att = nil, nil;
        state.checkparam_range_acc, state.checkparam_range_att = nil, nil;
        state.checkparam_time = os.clock();
        state.checkparam_gear = EX.gear_key and EX.gear_key() or nil;
    elseif kind == 'sub' and param > 0 then
        state.checkparam_sub_acc, state.checkparam_sub_att = param, value;
    elseif kind == 'range' and param > 0 then
        state.checkparam_range_acc, state.checkparam_range_att = param, value;
    elseif kind == 'def' then
        state.checkparam_evasion, state.checkparam_defense = param, value;
    end
    calc_cache.t = -1;
end);

ashita.events.register('unload', 'dps_logger_unload_cb', function ()
    if dps_state.enabled and dpslogger ~= nil and dpslogger.close ~= nil then
        dpslogger.close();
    end
end);

ashita.events.register('packet_out', 'blu_spell_packet_cb', function (e)
    cache_blu_spells_from_packet(e);
end);

-- ============================================================================
-- UI
-- ============================================================================

-- VanaCore look (as YunaGearOpt / abyhub / Sidekick): flat navy, a periwinkle
-- accent, thin borders, rounded corners and Segoe UI. Three layouts share it:
--   vanacore  full window: next-WS card, TP / Dual Wield / Haste tiles, stats   (default)
--   gauge     compact ring gauge + stat column
--   mini      one-line strip for while you fight
local VC = {
    bg       = { 0.086, 0.098, 0.145, 0.97 },
    side     = { 0.067, 0.078, 0.118, 1.00 },
    card     = { 0.125, 0.145, 0.222, 1.00 },
    frame    = { 0.176, 0.196, 0.271, 1.00 },
    border   = { 0.560, 0.620, 1.000, 0.12 },
    line     = { 0.700, 0.750, 1.000, 0.08 },
    accent   = { 0.490, 0.557, 1.000, 1.00 },
};
local BASE = {
    text      = { 0.910, 0.922, 0.957, 1.00 },
    subtext   = { 0.72, 0.75, 0.84, 1.00 },
    muted     = { 0.545, 0.576, 0.667, 1.00 },
    faint     = { 0.36, 0.39, 0.48, 1.00 },
    good      = { 0.45, 0.90, 0.60, 1.00 },
    warn      = { 1.00, 0.68, 0.30, 1.00 },
    bad       = { 1.00, 0.45, 0.45, 1.00 },
    track     = { 1.00, 1.00, 1.00, 0.06 },
    card_line = VC.border,
    accent    = VC.accent,
    accent2   = { 0.66, 0.71, 1.00, 1.00 },
    tp        = { 0.49, 0.557, 1.00, 1.00 },
    dw        = { 0.72, 0.56, 1.00, 1.00 },
    haste     = { 0.94, 0.77, 0.42, 1.00 },
    window_bg = VC.bg,
    header_bg = VC.side,
    card      = VC.card,
    border    = VC.border,
    win_round = 8, card_round = 7, pad = { 12, 10 },
};
-- One layout: the Hero equipment window (dpequip.lua).
local HUD = {};
for k, v in pairs(BASE) do HUD[k] = v; end
HUD.pad, HUD.win_round = { 0, 0 }, 10;

local CORNERS_ALL = ImDrawFlags_RoundCornersAll or ImDrawCornerFlags_All or 15;

local function rgba(c, a) return { c[1], c[2], c[3], a or c[4] }; end
local function col(c, a) return imgui.GetColorU32(rgba(c, a)); end
local function pulse(speed) return (math.sin(os.clock() * (speed or 3.0)) + 1.0) * 0.5; end
local function line_h() return tonumber(imgui.GetTextLineHeight()) or 13; end
local function text_w(s) return tonumber((imgui.CalcTextSize(s))) or 0; end
local function DL() return imgui.GetWindowDrawList(); end

local function text(x, y, c, s, scale)
    local dl = DL();
    if scale and scale ~= 1 and type(imgui.GetFont) == 'function' and type(imgui.GetFontSize) == 'function' then
        local ok = pcall(function() dl:AddText(imgui.GetFont(), imgui.GetFontSize() * scale, { x, y }, col(c), s); end);
        if ok then return; end
    end
    dl:AddText({ x, y }, col(c), s);
end

local function dot(cx, cy, r, c, glow)
    local dl = DL();
    if glow and glow > 0 then
        dl:AddCircleFilled({ cx, cy }, r * 2.4, col(c, 0.10 * glow), 20);
        dl:AddCircleFilled({ cx, cy }, r * 1.6, col(c, 0.22 * glow), 20);
    end
    dl:AddCircleFilled({ cx, cy }, r, col(c), 16);
end

local function pill_w(s) return text_w(s) + 14; end

local function pill(x, y, s, c, fill)
    local dl = DL();
    local w, h = pill_w(s), line_h() + 4;
    local top = y - 2;
    dl:AddRectFilled({ x, top }, { x + w, top + h }, col(c, (fill or 0.10) + 0.04), h * 0.5);
    dl:AddRect({ x + 0.5, top + 0.5 }, { x + w - 0.5, top + h - 0.5 }, col(c, 0.30), h * 0.5, CORNERS_ALL, 1.0);
    dl:AddText({ x + 7, y }, col(c), s);
    return w;
end

local function bar(x, y, w, h, frac, c)
    local dl = DL();
    frac = math.max(0, math.min(1, frac));
    dl:AddRectFilled({ x, y }, { x + w, y + h }, col(HUD.track), h * 0.5);
    if frac > 0 then
        dl:AddRectFilled({ x, y }, { x + math.max(h, w * frac), y + h }, col(c, 0.9), h * 0.5);
    end
end

-- VanaCore card: flat fill and a thin border; an accent tints the border.
local function card_bg(x, y, w, h, accent, strength)
    local dl = DL();
    dl:AddRectFilled({ x, y }, { x + w, y + h }, col(HUD.card), HUD.card_round);
    if accent then
        dl:AddRect({ x + 0.5, y + 0.5 }, { x + w - 0.5, y + h - 0.5 }, col(accent, 0.20 + 0.25 * (strength or 1)), HUD.card_round, CORNERS_ALL, 1.0);
    else
        dl:AddRect({ x + 0.5, y + 0.5 }, { x + w - 0.5, y + h - 0.5 }, col(HUD.card_line), HUD.card_round, CORNERS_ALL, 1.0);
    end
end

local function mouse_over(x, y, w, h)
    local ok, mx, my = pcall(imgui.GetMousePos);
    if not ok or type(mx) ~= 'number' then return false; end
    return mx >= x and mx <= x + w and my >= y and my <= y + h;
end

local function hit(id, x, y, w, h)
    local cx, cy = imgui.GetCursorScreenPos();
    imgui.SetCursorScreenPos({ x, y });
    local clicked = imgui.InvisibleButton(id, { w, h });
    local hov = imgui.IsItemHovered();
    if hov then imgui.SetMouseCursor(ImGuiMouseCursor_Hand); end
    imgui.SetCursorScreenPos({ cx, cy });
    return clicked, hov;
end

-- Label left, value right, on one row inside a tile.
local function kv(x, y, w, label, value, vcol)
    text(x, y, HUD.muted, label);
    text(x + w - text_w(value), y, vcol or HUD.text, value);
end

local function fmt_sec(s)
    if s == nil then return '--'; end
    if s >= 60 then return ('%dm %02ds'):format(math.floor(s / 60), math.floor(s % 60)); end
    return ('%.1fs'):format(s);
end

-- Segoe UI 17, as VanaCore uses. Windows ships it; if it can't be loaded the
-- game's ImGui font is kept.
local ui_font = nil;
local function load_font()
    if type(imgui.AddFontFromFileTTF) ~= 'function' then return; end
    local dir = (os.getenv('WINDIR') or 'C:\\Windows') .. '\\Fonts\\';
    for _, name in ipairs({ 'segoeui.ttf', 'SegUIVar.ttf' }) do
        local f = io.open(dir .. name, 'rb');
        if f then
            f:close();
            local ok, fnt = pcall(imgui.AddFontFromFileTTF, dir .. name, 17);
            if ok and fnt then ui_font = fnt; return; end
        end
    end
end

local font_pushed = false;
local font_scale = 1;      -- the window scale (dpequip's < 100% > box)
local function push_style()
    imgui.PushStyleColor(ImGuiCol_WindowBg, HUD.window_bg);
    imgui.PushStyleColor(ImGuiCol_Border, HUD.border);
    imgui.PushStyleColor(ImGuiCol_Text, HUD.text);
    imgui.PushStyleColor(ImGuiCol_PopupBg, { 0.075, 0.079, 0.092, 0.99 });
    imgui.PushStyleVar(ImGuiStyleVar_WindowRounding, HUD.win_round);
    imgui.PushStyleVar(ImGuiStyleVar_WindowBorderSize, 1.0);
    imgui.PushStyleVar(ImGuiStyleVar_WindowPadding, HUD.pad);
    imgui.PushStyleVar(ImGuiStyleVar_ItemSpacing, { 6, 6 });
    font_pushed = false;
    if ui_font ~= nil then
        if ui_font.LegacySize ~= nil then font_pushed = pcall(imgui.PushFont, ui_font, 17 * font_scale);
        else font_pushed = pcall(imgui.PushFont, ui_font); end
    end
end

local function pop_style()
    if font_pushed then imgui.PopFont(); font_pushed = false; end
    imgui.PopStyleVar(4);
    imgui.PopStyleColor(4);
end

ashita.events.register('load', 'dpstp_load_cb', function ()
    load_font();
    if EX.merits_init then pcall(EX.merits_init); end
    if EX.enemy_init then pcall(EX.enemy_init); end
end);


local function render_dpstp(c, current_tp, embed_w)
    embed_w = embed_w or 480;
    local dl = DL();
    local lh = line_h();
    local u = text_w('0');
    local W = embed_w or math.max(60 * u, 480);
    local x, y = imgui.GetCursorScreenPos();
    local wx, wy = imgui.GetWindowPos();
    local ww = imgui.GetWindowSize();

    ---------------------------------------------------------------- weapons line
    x, y = imgui.GetCursorScreenPos();
    local main_txt = c.main and ('%s  %d'):format(c.main.name, c.main.delay) or 'No weapon';
    local sub_name = (c.sub and c.sub.name) or (c.sub_slot and c.sub_slot.name) or nil;
    local sub_txt = c.sub and ('%s  %d'):format(c.sub.name, c.sub.delay) or (sub_name or 'Single wield');
    text(x + 2, y, HUD.faint, 'MAIN');
    text(x + 2 + text_w('MAIN') + 8, y, HUD.subtext, main_txt);
    local sx = x + 2 + text_w('MAIN') + 8 + text_w(main_txt) + 18;
    text(sx, y, HUD.faint, c.sub and 'SUB' or 'GRIP');
    text(sx + text_w('GRIP') + 8, y, HUD.subtext, sub_txt);

    local f = c.tp_formula or 'retail';
    local fmode = c.tp_formula_mode or 'guess';
    local flabel = (f == 'era') and 'ERA TP' or 'RETAIL TP';
    if fmode == 'guess' then flabel = flabel .. ' ?'; end
    local fx = x + W - pill_w(flabel);
    pill(fx, y, flabel, fmode == 'guess' and HUD.faint or HUD.accent, 0.08);
    if mouse_over(fx, y - 2, pill_w(flabel), lh + 4) then
        local cal = c.tp_calib or { retail = 0, era = 0 };
        imgui.SetTooltip(('TP-per-hit formula: %s (%s)\nLearned from your TP gains: retail %d / era %d\n/dpstp formula retail|era|auto'):format(
            f, fmode == 'guess' and 'not confirmed yet' or fmode, cal.retail, cal.era));
    end
    imgui.Dummy({ W, lh });

    ---------------------------------------------------------------- hero: next WS
    x, y = imgui.GetCursorScreenPos();
    local ready = current_tp >= 1000;
    local hh = lh * 4.4 + 22;
    card_bg(x, y, W, hh, ready and HUD.good or HUD.tp, ready and (0.6 + pulse(3) * 0.4) or 0.7);
    text(x + 12, y + 9, HUD.muted, 'NEXT WEAPONSKILL');

    local big_y = y + 11 + lh;
    if c.main == nil then
        text(x + 12, big_y, HUD.faint, 'Equip a weapon', 1.4);
    elseif ready then
        text(x + 12, big_y, HUD.good, 'READY', 1.7);
    else
        local rounds = c.rounds_to_1000 or 0;
        local rtxt = ('%d'):format(rounds);
        text(x + 12, big_y, HUD.text, rtxt, 1.7);
        local after = x + 12 + text_w(rtxt) * 1.7 + 8;
        text(after, big_y + lh * 0.6, HUD.subtext, rounds == 1 and 'round' or 'rounds');
        text(after + text_w('rounds') + 14, big_y + lh * 0.6, HUD.faint, '~' .. fmt_sec(c.seconds_to_1000));
    end

    -- TP counter on the right
    local tptxt = ('%d'):format(current_tp);
    text(x + W - 12 - text_w(tptxt) * 1.7 - text_w(' TP') - 4, big_y, ready and HUD.good or HUD.tp, tptxt, 1.7);
    text(x + W - 12 - text_w(' TP'), big_y + lh * 0.6, HUD.muted, ' TP');

    -- TP bar with WS-return marker
    local bx2, by2, bw2 = x + 12, y + hh - lh - 18, W - 24;
    bar(bx2, by2, bw2, 6, math.min(current_tp, 1000) / 1000, ready and HUD.good or HUD.tp);
    if current_tp > 1000 then
        local over = math.min(current_tp - 1000, 2000) / 2000;
        dl:AddRectFilled({ bx2 + bw2 - 3, by2 - 3 }, { bx2 + bw2, by2 + 9 }, col(HUD.good, 0.4 + over * 0.6), 1.5);
    end
    if c.ws_return ~= nil then
        local mx = bx2 + bw2 * math.min(c.ws_return, 1000) / 1000;
        dl:AddRectFilled({ mx - 1, by2 - 4 }, { mx + 1, by2 + 10 }, col(HUD.warn, 0.9), 1);
    end
    local foot;
    local R = EX.wsret;
    if c.ws_return ~= nil then
        foot = ('WS return %d   -   need %d   -   %s TP/round'):format(c.ws_return, c.tp_needed or 0,
            c.tp_per_round and ('%.0f'):format(c.tp_per_round) or '--');
        -- in-game check of the model's TP-after-WS rule (dpwsret.lua)
        if R ~= nil and R.n > 0 then
            foot = foot .. ('   -   rule fits %d/%d'):format(R.fits, R.n);
        end
    else
        foot = ('Use a weaponskill to measure your WS return   -   %s TP/round'):format(
            c.tp_per_round and ('%.0f'):format(c.tp_per_round) or '--');
    end
    local fits_ok = (R == nil or R.n == 0 or R.fits == R.n);
    text(x + 12, y + hh - lh - 6, fits_ok and HUD.faint or HUD.warn, foot);
    if R ~= nil and R.n > 0 and mouse_over(x, y + hh - lh - 8, W, lh + 8) then
        local lines = { 'TP after a weaponskill: seen in game vs the model\'s rule (LandSandBoat):',
            'the WS uses all your TP, then its landed hits give some back, with your WS gear\'s Store TP:',
            '  first hit and off-hand / second fist: a full hit of TP; other hits: 10 x Store TP; all missed: 0.', '' };
        for i = math.max(1, #R.log - 5), #R.log do
            local e = R.log[i];
            lines[#lines + 1] = (e.ws and (e.ws .. ': ') or '') .. R.describe(e);
        end
        lines[#lines + 1] = '';
        lines[#lines + 1] = ('Average seen %.0f%s'):format(R.avg_seen() or 0,
            R.model_avg and (('   -   model average for this gear %.0f (Best TP tab)'):format(R.model_avg)) or '');
        lines[#lines + 1] = 'A miss is possible: a melee hit in the 0.2 s after the WS, or Conserve TP, adds TP.';
        lines[#lines + 1] = '/dpstp wsret on prints every weaponskill in chat.';
        imgui.SetTooltip(table.concat(lines, '\n'));
    end
    imgui.Dummy({ W, hh });

    ---------------------------------------------------------------- three tiles
    x, y = imgui.GetCursorScreenPos();
    local gap = 8;
    local tw = (W - gap * 2) / 3;
    local th = lh * 5 + 34;   -- title + four rows + padding (was 8px short)
    local rh = lh + 5;

    -- TP ENGINE
    local t1 = x;
    card_bg(t1, y, tw, th, HUD.tp, 0.5);
    text(t1 + 10, y + 8, HUD.tp, 'TP ENGINE');
    local iw = tw - 20;
    local ry = y + 12 + lh;
    kv(t1 + 10, ry, iw, 'Store TP', ('+%d%s'):format(c.store_tp or 0, c.auto_store_tp and '' or '*'), HUD.tp); ry = ry + rh;
    kv(t1 + 10, ry, iw, 'TP / hit', c.tp_per_hit and tostring(c.tp_per_hit) or '--'); ry = ry + rh;
    kv(t1 + 10, ry, iw, 'Hits / round', c.expected_hits_per_round and ('%g'):format(c.expected_hits_per_round) or '--'); ry = ry + rh;
    if c.stp_to_next_tier and c.next_round_tier then
        kv(t1 + 10, ry, iw, ('%d-round'):format(c.next_round_tier), ('+%d STP'):format(c.stp_to_next_tier), HUD.warn);
    else
        kv(t1 + 10, ry, iw, 'Next tier', '--', HUD.faint);
    end
    if mouse_over(t1, y, tw, th) then
        imgui.SetTooltip(('Store TP sources\n  Gear  +%d\n  Job trait  +%d\n  BLU spells  +%d\n  Prestige  +%d%s'):format(
            c.detected_gear_store_tp or 0, c.detected_job_store_tp or 0, c.detected_blu_store_tp or 0,
            c.detected_prestige_store_tp or 0, c.auto_store_tp and '' or '\n(* manual override active)'));
    end

    -- DUAL WIELD
    local t2 = x + tw + gap;
    local need = c.required_dw or 0;
    local have = c.total_dw or 0;
    local dw_col, dw_state;
    if not c.dual_wielding then
        dw_col, dw_state = HUD.faint, 'Not dual wielding';
    elseif (c.missing_dw or 0) > 0.5 then
        dw_col, dw_state = HUD.warn, ('Need +%.0f%% more'):format(c.missing_dw);
    elseif (c.excess_dw or 0) > 0.5 then
        dw_col, dw_state = HUD.bad, ('Over %.0f%% (costs TP)'):format(c.excess_dw);
    else
        dw_col, dw_state = HUD.good, 'Capped';
    end
    local ti_ = c.trait_info or {};
    if (ti_.main_job == JOB_BLU or ti_.sub_job == JOB_BLU) and blu_spell_reader.last_source == nil then
        -- No BLU spell list yet (first ever load mid-session): zoning makes the server send it.
        dw_col, dw_state = HUD.warn, 'Zone once (BLU)';
    end
    card_bg(t2, y, tw, th, c.dual_wielding and dw_col or nil, 0.5);
    text(t2 + 10, y + 8, HUD.dw, 'DUAL WIELD');
    ry = y + 12 + lh;
    kv(t2 + 10, ry, iw, 'Total', ('%.0f%%'):format(have), HUD.dw); ry = ry + rh;
    kv(t2 + 10, ry, iw, 'Needed', ('%.0f%%'):format(need)); ry = ry + rh;
    bar(t2 + 10, ry + lh * 0.5 - 2, iw, 4, need > 0 and (have / need) or 0, dw_col); ry = ry + rh;
    text(t2 + 10, ry, dw_col, dw_state);
    if mouse_over(t2, y, tw, th) then
        local ti = c.trait_info or {};
        imgui.SetTooltip(('Dual Wield sources\n  Trait  %d%%  (%s)%s\n  Gear  +%d%s\n\nNeeded = 1 - 0.20 / (1 - haste %.2f%%) = %d%%\n(the DW that brings your delay to the 80%% cap)\nStore TP does not change this - it only adds TP per hit.'):format(
            c.trait_dw or 0, ti.source or 'none', c.auto_trait_dw and '' or ' *', c.gear_dw or 0, c.auto_gear_dw and '' or ' *',
            c.total_haste or 0, c.required_dw or 0));
    end

    -- HASTE
    local t3 = x + (tw + gap) * 2;
    local raw_gear = c.raw_gear_haste or c.gear_haste or 0;
    local over = raw_gear > 25;
    card_bg(t3, y, tw, th, over and HUD.bad or HUD.haste, 0.5);
    text(t3 + 10, y + 8, HUD.haste, 'HASTE');
    ry = y + 12 + lh;
    kv(t3 + 10, ry, iw, 'Gear', ('%g / 25%%%s'):format(raw_gear, c.auto_gear_haste and '' or '*'), over and HUD.bad or HUD.text); ry = ry + rh;
    kv(t3 + 10, ry, iw, 'Magic', ('%s%.1f%%%s'):format(c.haste_estimated and '~' or '', c.magic_haste or 0, c.auto_magic_haste and '' or '*')); ry = ry + rh;
    kv(t3 + 10, ry, iw, 'Ability', ('%.0f%%%s'):format(c.ja_haste or 0, c.auto_ja_haste and '' or '*')); ry = ry + rh;
    kv(t3 + 10, ry, iw, 'Total', ('%.1f%%'):format(c.total_haste or 0), over and HUD.bad or HUD.haste);
    if mouse_over(t3, y, tw, th) then
        local srcs = c.magic_haste_sources or {};
        imgui.SetTooltip(('Haste (caps: gear 25%%, magic 43.75%%, ability 30%%)\n  Gear %g%%%s\n  Magic %.2f%%\n  Ability %g%%%s\n%s\n/dpstp hastecheck for the full list'):format(
            raw_gear, over and (' (%g%% over cap, wasted)'):format(raw_gear - 25) or '', c.magic_haste or 0, c.ja_haste or 0,
            #srcs > 0 and ('\n  ' .. table.concat(srcs, '\n  ')) or '\n  no haste buffs',
            c.haste_estimated and '~ = estimated (spell not seen landing, or bard March)' or ''));
    end
    imgui.Dummy({ W, th });

    ---------------------------------------------------------------- stats strip
    x, y = imgui.GetCursorScreenPos();
    local sh = lh + 16;
    card_bg(x, y, W, sh, nil);
    local cx = x + 12;
    local function stat(label, value, vcol)
        text(cx, y + 8, HUD.muted, label);
        cx = cx + text_w(label) + 8;
        text(cx, y + 8, vcol or HUD.text, value);
        cx = cx + text_w(value) + 22;
    end
    local acc_x = cx;
    stat('ACC', c.total_accuracy and tostring(c.total_accuracy) or '--', c.total_accuracy and HUD.text or HUD.faint);
    stat('ATT', c.total_attack and tostring(c.total_attack) or '--');
    local _, acc_hov = hit('##dpstp_acc', acc_x, y, cx - acc_x, sh);
    if acc_hov then
        if state.checkparam_accuracy then
            local lines = { ('From /checkparam (%ds ago)'):format(math.floor(os.clock() - (state.checkparam_time or os.clock()))),
                ('  Main   ACC %d / ATT %d'):format(state.checkparam_accuracy, state.checkparam_attack or 0) };
            if state.checkparam_sub_acc then lines[#lines + 1] = ('  Sub    ACC %d / ATT %d'):format(state.checkparam_sub_acc, state.checkparam_sub_att or 0); end
            if state.checkparam_range_acc then lines[#lines + 1] = ('  Ranged ACC %d / ATT %d'):format(state.checkparam_range_acc, state.checkparam_range_att or 0); end
            if state.checkparam_evasion then lines[#lines + 1] = ('  EVA %d / DEF %d'):format(state.checkparam_evasion, state.checkparam_defense or 0); end
            lines[#lines + 1] = 'ATT shown is live main-hand. /dpstp acc to refresh.';
            imgui.SetTooltip(table.concat(lines, '\n'));
        else
            imgui.SetTooltip('Run /checkparam or /dpstp acc to read ACC.');
        end
    end
    stat('DELAY', c.attack_round_delay and ('%.0f'):format(c.attack_round_delay) or '--');
    stat('ROUND', c.seconds_per_round and ('%.2fs'):format(c.seconds_per_round) or '--');
    if not c.total_accuracy then
        local hint = '/dpstp acc';
        text(x + W - 12 - text_w(hint), y + 8, HUD.faint, hint);
    end
    imgui.Dummy({ W, sh });

    ---------------------------------------------------------------- DPS strip (logging)
    if dps_state.enabled then
        x, y = imgui.GetCursorScreenPos();
        local elapsed = dps_elapsed();
        card_bg(x, y, W, sh, HUD.bad, 0.5);
        cx = x + 12;
        stat('DPS', ('%.1f'):format(dps_state.total_damage / elapsed), HUD.bad);
        stat('DMG', tostring(dps_state.total_damage));
        stat('HITS', tostring(dps_state.melee_hits));
        stat('CRIT', tostring(dps_state.crit_hits), dps_state.crit_hits > 0 and HUD.warn or HUD.text);
        local avg_ws = dps_state.ws_count > 0 and (dps_state.ws_damage / dps_state.ws_count) or nil;
        stat('WS', ('%d%s'):format(dps_state.ws_count, avg_ws and (' / avg %.0f'):format(avg_ws) or ''));
        imgui.Dummy({ W, sh });
    end
end

---------------------------------------------------------------------------- hero window
-- The equipment layout lives in dpequip.lua (icons in dpicons.lua).
local dpequip = nil;
do
    local ok, m = pcall(require, 'dpequip');
    if ok and type(m) == 'table' then
        dpequip = m;
        dpequip.setup({
            HUD = HUD, VC = VC, text = text, col = col, rgba = rgba, card_bg = card_bg, hit = hit,
            mouse_over = mouse_over, line_h = line_h, text_w = text_w, pill = pill, pill_w = pill_w,
            bar = bar, dot = dot, pulse = pulse, fmt_sec = fmt_sec, dps = dps_state,
            dps_elapsed = function() return dps_elapsed(); end,
            log_start = function() dps_log_start(); end, log_stop = function() dps_log_stop(); end,
            close = function() state.visible[1] = false; end,
            -- the gear list (every item your job can wear on CatsEyeXI), for the Equipment tab
            gear_db = function()
                local env = {};
                pcall(function()
                    local p = EX.player();
                    local P = dpbest and dpbest.params or {};
                    env.level = P.plan_level or p:GetMainJobLevel();
                    env.job = dpbest and dpbest.dpws and dpbest.dpws.JOB_ABBR[P.plan_job or p:GetMainJob()] or nil;
                end);
                return EX.gear_db(env);
            end,
            dw_state = function(c)
                if not c.dual_wielding then return HUD.faint, 'Single wield'; end
                local ti_ = c.trait_info or {};
                if (ti_.main_job == JOB_BLU or ti_.sub_job == JOB_BLU) and blu_spell_reader.last_source == nil then
                    return HUD.warn, 'Zone once (BLU)';
                end
                if (c.missing_dw or 0) > 0.5 then return HUD.warn, ('Need +%.0f%%'):format(c.missing_dw); end
                if (c.excess_dw or 0) > 0.5 then return HUD.bad, ('Over %.0f%%'):format(c.excess_dw); end
                return HUD.good, 'Capped';
            end,
        });
    else
        print(chat.header(addon.name):append(chat.error('Hero window not loaded: ' .. tostring(m))));
    end
end



---------------------------------------------------------------------------- best-set optimizer
-- dpbest.lua scores every usable item in the bags and searches for the highest-DPS
-- set. It gets its item data from the same functions the TP computer uses, so what
-- the Best tab assumes is exactly what the rest of DPSTP detects.
dpbest = nil;
do
    local ok, m = pcall(require, 'dpbest');
    if ok and type(m) == 'table' then
        dpbest = m;
    else
        print(chat.header(addon.name):append(chat.error('Best tab not loaded: ' .. tostring(m))));
    end
end

local function equipped_location(slot)
    local inv = AshitaCore:GetMemoryManager():GetInventory();
    local eq = inv:GetEquippedItem(slot);
    if eq == nil or eq.Index == 0 then return nil, nil; end
    return math.floor(eq.Index / 0x100), eq.Index % 0x100;
end

local function player_attr(i)
    local p = AshitaCore:GetMemoryManager():GetPlayer();
    local ok, b = pcall(function() return p:GetStat(i); end);
    local ok2, m = pcall(function() return p:GetStatModifier(i); end);
    if not ok or type(b) ~= 'number' then return nil; end
    if ok2 and type(m) == 'number' then
        if m > 32767 then m = m - 65536; end
    else
        m = 0;
    end
    return b + m;
end

-- base stat (no gear / food / buffs), as the status window shows it before the +N
EX.player_base_attr = function(i)
    local ok, b = pcall(function() return AshitaCore:GetMemoryManager():GetPlayer():GetStat(i); end);
    if ok and type(b) == 'number' and b > 0 then return b; end
    return nil;
end

-- character model (dpchar.lua): traits, merits, skills
do
    local okc, m = pcall(require, 'dpchar');
    EX.dpchar = (okc and type(m) == 'table') and m or nil;
end
EX.merits_file = function()
    local ok, n = pcall(function() return AshitaCore:GetMemoryManager():GetParty():GetMemberName(0); end);
    n = (ok and n and n ~= '') and n:gsub('[^%w]', '') or nil;
    if n == nil then return nil; end
    return (addon.path or '') .. '/dpstp_merits_' .. n .. '.txt';
end
EX.merits_init = function()
    local C = EX.dpchar;
    if C == nil then return; end
    local f = EX.merits_file();
    if f then C.load(f); end
    if C.read_memory() and f then C.save(f); end
end
-- everything about the character the calculator uses (see dpbest build_context)
EX.char_info = function(env)
    local C = EX.dpchar;
    if C ~= nil and C.merits_from == nil then pcall(EX.merits_init); end   -- not logged in at load
    local p = AshitaCore:GetMemoryManager():GetPlayer();
    local ch = { skills = {}, base = {} };
    pcall(function()
        ch.mj, ch.ml = p:GetMainJob(), p:GetMainJobLevel();
        ch.sj, ch.sl = p:GetSubJob(), p:GetSubJobLevel();
    end);
    local names = C and C.SKILL_NAMES or {};
    for id in pairs(names) do
        pcall(function()
            local sk = p:GetCombatSkill(id);
            local v = sk and tonumber(sk:GetSkill()) or nil;
            if v ~= nil then ch.skills[id] = v; end
        end);
    end
    local KEYS7 = { 'str', 'dex', 'vit', 'agi', 'int', 'mnd', 'chr' };
    for i, k in ipairs(KEYS7) do ch.base[k] = EX.player_base_attr(i - 1); end
    if C then
        -- BLU (main or support): the traits your set blue spells give
        local blu = nil;
        if ch.mj == JOB_BLU or ch.sj == JOB_BLU then
            local okb, spells = pcall(get_set_blu_spells);
            if okb and type(spells) == 'table' then
                blu = C.blu_traits(spells);
                ch.blu_spells = #spells;
                ch.blu_stats = C.blu_stats(spells);
            end
            ch.blu_data = C.blu_data();
        end
        ch.traits, ch.trait_list = C.traits(ch.mj, ch.ml, ch.sj, ch.sl, blu);
        ch.merit, ch.merit_list = C.merit_bonus(ch.mj);
        ch.all_merits = C.merit_list();
        ch.merits_from = C.merits_from;
        ch.gamedata = C.gamedata_dir() ~= nil;
    end
    return ch;
end

-- the enemy (dpenemy.lua): /check replies and your melee swings, read passively
EX.dpenemy = dpbest and dpbest.dpenemy or nil;
EX.enemy_file = function() return (addon.path or '') .. '/dpstp_enemies.txt'; end
EX.enemy_init = function()
    if EX.dpenemy then pcall(EX.dpenemy.load, EX.enemy_file()); end
end
EX.enemy_save = function()
    if EX.dpenemy then pcall(EX.dpenemy.save, EX.enemy_file()); end
end
-- monsters' target index is the low 12 bits of their server id
EX.mob_name = function(id, idx)
    local name = nil;
    pcall(function()
        local ent = AshitaCore:GetMemoryManager():GetEntity();
        idx = idx or bit.band(id, 0xFFF);
        if idx ~= nil and idx > 0 and ent:GetServerId(idx) == id then name = ent:GetName(idx); end
    end);
    if name == '' then name = nil; end
    return name;
end
-- what you are wearing (16 slots) + job: a fight's numbers only belong to this
EX.gear_key = function()
    local parts = {};
    pcall(function()
        local inv = AshitaCore:GetMemoryManager():GetInventory();
        for slot = 0, 15 do
            local bag, index = equipped_location(slot);
            local id = 0;
            if bag ~= nil then
                local it = inv:GetContainerItem(bag, index);
                id = it and it.Id or 0;
            end
            parts[#parts + 1] = tostring(id);
        end
        parts[#parts + 1] = tostring(EX.player():GetMainJob()) .. '/' .. tostring(EX.player():GetSubJob());
    end);
    return table.concat(parts, ',');
end
-- /check reply (0x029, msg 170-178 / 249) about a monster you checked
EX.on_check_reply = function(target, tindex, lv, msg)
    local E = EX.dpenemy;
    if E == nil then return; end
    local name = EX.mob_name(target, tindex);
    if name == nil then return; end
    -- your main-hand ACC / ATT at that moment: /checkparam when it was taken in this
    -- gear, else the calculator's estimate; ATT from the status window
    local acc, acc_est = nil, false;
    if state.checkparam_accuracy and state.checkparam_gear == EX.gear_key() then
        acc = state.checkparam_accuracy;
    elseif dpbest and dpbest.states.tp.result and dpbest.states.tp.result.current then
        acc = math.floor(dpbest.states.tp.result.current.acc or 0);
        acc_est = true;
        if acc <= 0 then acc = nil; end
    end
    local att = nil;
    pcall(function() att = tonumber(AshitaCore:GetMemoryManager():GetPlayer():GetAttack()); end);
    if att ~= nil and att <= 0 then att = nil; end
    local rec = E.on_check(name, lv, msg, acc, att, acc_est);
    if rec and dpbest then
        local P = dpbest.params;
        P.enemy_name = name;
        if rec.lv then
            local my = nil;
            pcall(function() my = EX.player():GetMainJobLevel(); end);
            P.enemy_lv = (rec.lv ~= my) and rec.lv or nil;
        end
        if dpequip and dpequip.enemy_changed then pcall(dpequip.enemy_changed); end
    end
    EX.enemy_save();
end
-- 0x028 category 1 (melee round) by you: every swing's result, per monster
EX.capture_melee = function(data, read)
    local E = EX.dpenemy;
    if E == nil then return; end
    local actor = read(data, 40, 32);
    local ok_me, me = pcall(function() return AshitaCore:GetMemoryManager():GetParty():GetMemberServerId(0); end);
    if not ok_me or actor ~= me then return; end
    local targets = read(data, 72, 6);
    local pos = 150;
    local key = nil;
    for _ = 1, targets do
        local tid = read(data, pos, 32); pos = pos + 32;
        local results = read(data, pos, 4); pos = pos + 4;
        local name = EX.mob_name(tid);
        for _ = 1, results do
            local anim = read(data, pos + 5, 12);
            local param = read(data, pos + 27, 17);
            local msg = read(data, pos + 44, 10);
            pos = pos + 85;
            if read(data, pos, 1) == 1 then pos = pos + 1 + 37; else pos = pos + 1; end
            if read(data, pos, 1) == 1 then pos = pos + 1 + 34; else pos = pos + 1; end
            local res = E.HIT_MSG[msg];
            if name and res then
                key = key or EX.gear_key();
                -- animation: 0 main hand, 1 off hand, 2 / 3 kicks (hit only, no damage)
                local hand = (anim == 1) and 'off' or 'main';
                local dmg = (anim <= 1) and param or nil;
                E.record_swing(name, hand, res, dmg, { key = key, t = os.time() });
            end
        end
    end
end

-- Gear you don't have, for the Upgrades part of the Best tabs (dpgeardb.lua).
-- The client scan (every armour / accessory / ammo item your game client knows
-- that this job and level can wear) is slow-ish, so it is kept per job/level/race.
do
    local okd, m = pcall(require, 'dpgeardb');
    EX.geardb = (okd and type(m) == 'table') and m or nil;
end
EX.client_gear_cache = { key = nil, list = nil };

function EX.client_gear(job_id, level, race_id)
    local key = ('%d:%d:%d'):format(job_id or 0, level or 0, race_id or 0);
    local cache = EX.client_gear_cache;
    if cache.key == key then return cache.list; end
    local rm = AshitaCore:GetResourceManager();
    local list = {};
    local job_bit = 2 ^ (job_id or 0);
    for id = 10240, 28671 do
        local r = rm:GetItemById(id);
        if r ~= nil then
            local slots = tonumber(r.Slots) or 0;
            -- ammo, armour / accessories, and melee weapons (main / off hand)
            local w = nil;
            if bit.band(slots, 0x3) ~= 0 and EX.geardb then
                -- damage / delay as the server has them, when known
                local sv = dpbest and dpbest.server_stats and dpbest.server_stats[id] or nil;
                w = EX.geardb.weapon(tonumber(r.Skill) or 0, (sv and sv.d) or tonumber(r.Damage) or 0, (sv and sv.y) or tonumber(r.Delay) or 0,
                    id, get_resource_text(r, 'Name'), get_resource_text(r, 'Description'));
            end
            if w ~= nil or (bit.band(slots, 0xFFF8) ~= 0 and bit.band(slots, 0x7) == 0) then
                local jobs = tonumber(r.Jobs) or 0;
                local need = tonumber(r.Level) or 0;
                local races = tonumber(r.Races) or 0;
                if need <= (level or 99) and (jobs == 0 or bit.band(jobs, job_bit) ~= 0) then
                    local log = get_resource_text(r, 'LogNameSingular');
                    if w ~= nil then w.id, w.name = id, get_resource_text(r, 'Name'); end
                    list[#list + 1] = {
                        w = w,
                        id = id, name = get_resource_text(r, 'Name'), lname = log ~= '' and log:lower() or nil,
                        slots = slots, level = need, rare = bit.band(tonumber(r.Flags) or 0, 0x8000) ~= 0,
                        race_ok = (race_id == nil or race_id == 0 or races == 0 or bit.band(races, 2 ^ race_id) ~= 0),
                        st = (dpbest.item_stats(nil, r, id)),
                    };
                end
            end
        end
    end
    cache.key, cache.list = key, list;
    return list;
end

-- env.db_items: candidates you don't have (or only have in storage).
function EX.gear_db(env)
    if EX.geardb == nil or dpbest == nil then return nil; end
    local job_id, level, race_id = 0, env.level or 75, 0;
    pcall(function()
        local mm = AshitaCore:GetMemoryManager();
        job_id = EX.player():GetMainJob();
        race_id = mm:GetEntity():GetRace(mm:GetParty():GetMemberTargetIndex(0)) or 0;
    end);
    local client = EX.client_gear(job_id, level, race_id);
    -- what you already have: carried / wardrobes, and storage (Mog Safe, slips, Vault...)
    local owned = {};
    if dpequip ~= nil then
        pcall(function()
            for _, e in ipairs(dpequip.scan_all() or {}) do owned[e.id] = 'carried'; end
            if dpequip._scan_storage then
                for _, e in ipairs(dpequip._scan_storage() or {}) do
                    if owned[e.id] == nil then owned[e.id] = e.loc or 'storage'; end
                end
            end
        end);
    end
    return EX.geardb.build({
        job = env.job, level = level, mode = dpbest.params.gear_mode, keys = dpbest.KEYS,
        parse = dpbest.parse_description, client = client, owned = owned, weapons = true, server = dpbest.server_stats,
    });
end

local function best_gather()
    local main = get_weapon_info(0);
    local sub  = get_weapon_info(1);
    if main == nil and get_equipped_slot_info(0) == nil then main = EX.unarmed_weapon_info(); end
    if main ~= nil and main.h2h then sub = nil; end
    local inv  = AshitaCore:GetMemoryManager():GetInventory();

    local env = {
        main = main, sub = sub,
        equipped = {}, items = {},
        live_acc = state.checkparam_accuracy,
        live_main_att = state.checkparam_attack,
        live_sub_acc = state.checkparam_sub_acc, live_sub_att = state.checkparam_sub_att,
        live_str = player_attr(0), live_dex = player_attr(1), live_vit = player_attr(2),
        live_agi = player_attr(3), live_int = player_attr(4), live_mnd = player_attr(5),
        live_chr = player_attr(6),
        last_ws = dps_state.last_ws and dps_state.last_ws.name or nil,
    };
    pcall(function()
        local p = EX.player();
        local ws = dpbest.dpws;
        env.level = p:GetMainJobLevel();
        env.job = ws and ws.JOB_ABBR[p:GetMainJob()] or nil;
    end);
    -- combat skill levels (1 hand-to-hand .. 12 staff), for weapons of another type
    env.skills = {};
    pcall(function()
        local p = AshitaCore:GetMemoryManager():GetPlayer();
        for i = 1, 12 do
            local sk = p:GetCombatSkill(i);
            local v = sk and tonumber(sk:GetSkill()) or nil;
            if v ~= nil then env.skills[i] = v; end
        end
    end);

    -- food: what you're eating, and every food you carry (inventory, satchel, sack, case)
    env.food_id, env.food_stats, env.food_unknown = EX.current_food();
    env.buff_counts = player_buff_counts();
    do
        local okc, ch = pcall(EX.char_info, env);
        if okc then
            env.char = ch;
            for k, v in pairs(ch.skills or {}) do env.skills[k] = env.skills[k] or v; end
        end
        -- your party (for party latents): members present, their main jobs
        env.party_size, env.party_jobs = 1, {};
        pcall(function()
            local party = AshitaCore:GetMemoryManager():GetParty();
            local n = 0;
            for i = 0, 5 do
                if party:GetMemberIsActive(i) == 1 then
                    n = n + 1;
                    if i > 0 then
                        local j = party:GetMemberMainJob(i);
                        if j and j > 0 then env.party_jobs[j] = true; end
                    end
                end
            end
            if n > 0 then env.party_size = n; end
        end);
    end
    env.race = EX.player_race_key();
    env.food_owned = {};
    if EX.dpfood then
        local seen = {};
        for _, bag in ipairs({ 0, 5, 6, 7 }) do
            local max = 80;
            pcall(function() local m = inv:GetContainerCountMax(bag); if m ~= nil then max = m; end end);
            for i = 1, max do
                local it = inv:GetContainerItem(bag, i);
                local id = it and it.Id or 0;
                if id ~= 0 and id ~= 65535 and EX.dpfood.LIST[id] and not seen[id] then
                    seen[id] = true;
                    env.food_owned[#env.food_owned + 1] = id;
                end
            end
        end
    end
    local ok_a, atk = pcall(function() return AshitaCore:GetMemoryManager():GetPlayer():GetAttack(); end);
    if ok_a and tonumber(atk) and tonumber(atk) > 0 then env.live_atk = tonumber(atk); end

    local worn_key = {};
    for slot = 0, 15 do
        local bag, index = equipped_location(slot);
        if bag ~= nil then
            local item = inv:GetContainerItem(bag, index);
            if item ~= nil and item.Id ~= nil and item.Id ~= 0 and item.Id ~= 65535 then
                local res = AshitaCore:GetResourceManager():GetItemById(item.Id);
                if res ~= nil then
                    local st = dpbest.item_stats(item, res, item.Id);
                    local name = get_resource_text(res, 'Name');
                    env.equipped[slot] = {
                        id = item.Id, bag = bag, index = index, name = name,
                        st = st, rare = bit.band(tonumber(res.Flags) or 0, 0x8000) ~= 0,
                    };
                    worn_key[bag * 256 + index] = slot;
                end
            end
        end
    end

    local list = dpequip and dpequip.scan_all and dpequip.scan_all() or {};
    for _, e in ipairs(list) do
        if e.usable then
            local item = inv:GetContainerItem(e.bag, e.index);
            local res = AshitaCore:GetResourceManager():GetItemById(e.id);
            if item ~= nil and res ~= nil then
                local w = nil;
                if EX.geardb and bit.band(tonumber(e.slots) or 0, 0x3) ~= 0 then
                    local sv = dpbest and dpbest.server_stats and dpbest.server_stats[e.id] or nil;
                    w = EX.geardb.weapon(tonumber(res.Skill) or 0, (sv and sv.d) or tonumber(res.Damage) or 0, (sv and sv.y) or tonumber(res.Delay) or 0,
                        e.id, e.name, get_resource_text(res, 'Description'));
                    if w ~= nil then w.id, w.name = e.id, e.name; end
                end
                env.items[#env.items + 1] = {
                    w = w,
                    id = e.id, bag = e.bag, index = e.index, name = e.name, slots = e.slots,
                    usable = true, rare = e.rare, st = (dpbest.item_stats(item, res, e.id)),
                    equipped_slot = worn_key[e.bag * 256 + e.index],
                };
            end
        end
    end
    if dpbest.params.upgrades then
        local okg, db = pcall(EX.gear_db, env);
        if okg then env.db_items = db; end
    end
    return env;
end

if dpbest ~= nil then
    dpbest.setup({
        description = function(res) return get_resource_text(res, 'Description'); end,
        item_haste = get_item_haste,
        item_dual_wield = get_item_dual_wield,
        item_store_tp = get_item_store_tp,
        item_martial_arts = function(res) return res and EX.MARTIAL_ARTS_ITEMS[res.Id or 0] or 0; end,
        decode_augments = decode_gear_augments,
        tp_with_stp = tp_with_stp,
        base_tp_from_delay = base_tp_from_delay,
        gather = best_gather,
        item_name = function(id)
            local res = AshitaCore:GetResourceManager():GetItemById(id);
            return res and get_resource_text(res, 'Name') or nil;
        end,
        get_calculation = function() return get_calculation(); end,
        checkparam_known = function() return state.checkparam_accuracy ~= nil; end,
        gear_key = function() return EX.gear_key(); end,
    });
    dpbest.enemy_save = function() EX.enemy_save(); end
    if dpequip and dpequip.attach_best then dpequip.attach_best(dpbest); end
    if dpbest and not dpbest._plan_wrapped then
        dpbest._plan_wrapped = true;
        local calc_orig = dpbest.calculate;
        dpbest.calculate = function(c, mode)
            local P = dpbest.params;
            local planned = P.plan_job ~= nil or P.plan_sub ~= nil or P.plan_level ~= nil;
            EX.use_plan = true;
            if planned then
                local okc, c2 = pcall(compute_calculation);
                if okc and c2 ~= nil then c = c2; end
            end
            local ok, r = pcall(calc_orig, c, mode);
            EX.use_plan = false;
            if planned then pcall(get_calculation, true); end
            if not ok then error(r, 0); end
            return r;
        end
    end
end

local function extra_hex(item)
    local out = {};
    for i = 0, 23 do
        local b = extra_byte(item.Extra, i);
        out[#out + 1] = ('%02X'):format(b or 0);
    end
    return table.concat(out, ' ');
end

local function describe_aug(d)
    if d.skipped then
        return ('id %d (0x%03X) raw %d  [%s - not counted]'):format(d.id, d.id, d.raw, d.skipped == 'prefix' and 'pet/condition marker' or ('applies to ' .. d.skipped));
    end
    if d.stat then
        return ('id %d (0x%03X) raw %d  -> %s %+d'):format(d.id, d.id, d.raw, d.stat, d.value or 0);
    end
    return ('id %d (0x%03X) raw %d  -> UNKNOWN (not counted)'):format(d.id, d.id, d.raw);
end

-- Every worn item, and exactly where each DPS-relevant number on it came from.
print_gear_audit = function()
    print(chat.header(addon.name):append(chat.message('Worn gear audit:')));
    local names = { [0]='Main', 'Sub', 'Range', 'Ammo', 'Head', 'Body', 'Hands', 'Legs', 'Feet', 'Neck', 'Waist', 'Ear1', 'Ear2', 'Ring1', 'Ring2', 'Back' };
    local tot_h, tot_dw, tot_stp = 0, 0, 0;
    for slot = 0, 15 do
        local item, res = get_equipped_item(slot);
        if res ~= nil then
            local id = tonumber(res.Id) or 0;
            local name = get_resource_text(res, 'Name');
            local desc = get_resource_text(res, 'Description');
            local ah = decode_gear_augments(item);
            local bh, bdw, bstp = get_item_haste(res), get_item_dual_wield(res), get_item_store_tp(res);
            local src_h = (dpbest and dpbest.server_stats and dpbest.server_stats[id]) and 'server stats' or (bh < 0 and 'LSB table' or (bh ~= 0 and 'item text' or '-'));
            local src_dw = lsb_dual_wield_items[id] ~= nil and 'server table' or (dual_wield_item_overrides[id] and 'override' or (bdw ~= 0 and 'item text' or '-'));
            local src_stp = lsb_store_tp_items[id] ~= nil and 'server table' or (bstp ~= 0 and 'item text' or '-');
            tot_h = tot_h + bh + ah.haste; tot_dw = tot_dw + bdw + ah.dual_wield; tot_stp = tot_stp + bstp + ah.store_tp;
            print(chat.message(('[%s] %s (ID %d)'):format(names[slot], name, id)));
            print(chat.message(('    Haste %g%% (%s) +aug %d | Dual Wield %d (%s) +aug %d | Store TP %d (%s) +aug %d'):format(
                bh, src_h, ah.haste, bdw, src_dw, ah.dual_wield, bstp, src_stp, ah.store_tp)));
            -- text mentions a stat we read as zero: worth a look
            local low = desc:lower();
            if bh == 0 and ah.haste == 0 and low:find('haste', 1, true) and not low:find('magic haste', 1, true) then
                print(chat.message('    ?? description mentions Haste but none was detected: ' .. desc:gsub('[\r\n]+', ' | ')));
            end
            if bdw == 0 and ah.dual_wield == 0 and low:find('dual wield', 1, true) then
                print(chat.message('    ?? description mentions Dual Wield but none was detected: ' .. desc:gsub('[\r\n]+', ' | ')));
            end
            if bstp == 0 and ah.store_tp == 0 and low:find('store tp', 1, true) then
                print(chat.message('    ?? description mentions Store TP but none was detected: ' .. desc:gsub('[\r\n]+', ' | ')));
            end
            if dpbest ~= nil then
                local st = dpbest.item_stats(item, res, id);
                local parts = {};
                for _, k in ipairs({ 'acc', 'atk', 'attp', 'str', 'dex', 'da', 'ta', 'qa', 'crit', 'critdmg', 'wsd' }) do
                    if (st[k] or 0) ~= 0 then parts[#parts + 1] = ('%s %+d'):format(k, st[k]); end
                end
                if #parts > 0 then print(chat.message('    Best-set stats: ' .. table.concat(parts, ', '))); end
            end
            for _, d in ipairs(ah.decoded) do
                print(chat.message('    aug: ' .. describe_aug(d)));
            end
        end
    end
    print(chat.header(addon.name):append(chat.success(('Totals: Haste %g%% | Dual Wield %d | Store TP %d  (gear only)'):format(tot_h, tot_dw, tot_stp))));
end

-- Every augmented item in your bags, raw bytes included. Send this when a piece
-- decodes wrong or shows an UNKNOWN augment.
print_augment_scan = function()
    print(chat.header(addon.name):append(chat.message('Augmented items in your bags:')));
    local inv = AshitaCore:GetMemoryManager():GetInventory();
    local seen, unknown = 0, {};
    for _, bag in ipairs({ 0, 8, 10, 11, 12, 13, 14, 15, 16 }) do
        local max = 80;
        pcall(function() local m = inv:GetContainerCountMax(bag); if m ~= nil then max = m; end end);
        for i = 1, max do
            local item = inv:GetContainerItem(bag, i);
            if item ~= nil and item.Id ~= nil and item.Id ~= 0 and item.Id ~= 65535 then
                local ah = decode_gear_augments(item);
                if #ah.decoded > 0 then
                    local res = AshitaCore:GetResourceManager():GetItemById(item.Id);
                    seen = seen + 1;
                    print(chat.message(('[bag %d #%d] %s (ID %d)'):format(bag, i, res and get_resource_text(res, 'Name') or '?', item.Id)));
                    print(chat.message('    bytes: ' .. extra_hex(item)));
                    for _, d in ipairs(ah.decoded) do print(chat.message('    ' .. describe_aug(d))); end
                    for _, u in ipairs(ah.unknown) do unknown[u] = (unknown[u] or 0) + 1; end
                end
            end
        end
    end
    local list = {};
    for id, n in pairs(unknown) do list[#list + 1] = ('%d (0x%03X) x%d'):format(id, id, n); end
    table.sort(list);
    print(chat.header(addon.name):append(chat.success(('%d augmented items. Unknown augment IDs: %s'):format(seen, #list > 0 and table.concat(list, ', ') or 'none'))));
end


dpstp_open_tab = function(tab)
    state.visible[1] = true;
    if dpequip then dpequip.set_tab(tab); end
end

-- true while your character is engaged (entity status 1)
local function player_engaged()
    local ok, v = pcall(function()
        local mm = AshitaCore:GetMemoryManager();
        local idx = mm:GetParty():GetMemberTargetIndex(0);
        return idx ~= nil and idx ~= 0 and mm:GetEntity():GetStatus(idx) == 1;
    end);
    return ok and v == true;
end

-- Calculate / Simulate running in the background (dpbest.start_job): a progress bar
-- in place of the tabs until it is done (the tabs would show half-made results).
local function draw_busy()
    local J = dpbest.job();
    if J == nil then return; end
    local wx, wy = imgui.GetWindowPos();
    local ww, wh = imgui.GetWindowSize();
    local bw = math.min(520, ww - 60);
    imgui.SetCursorScreenPos({ wx + (ww - bw) * 0.5, wy + math.max(40, wh * 0.35) });
    imgui.BeginGroup();
    imgui.Text(('%s...'):format(J.label or 'Working'));
    imgui.TextDisabled(J.text ~= '' and J.text or ' ');
    imgui.ProgressBar(math.min(1, J.frac or 0), { bw, 18 }, ('%.0f%%'):format(math.min(1, J.frac or 0) * 100));
    local el = os.clock() - J.t0;
    imgui.TextDisabled(('%.1f s  (%.0f%% of that was this addon working; the game keeps running)'):format(el,
        el > 0 and math.min(100, (J.work or 0) / el * 100) or 0));
    if J.paused then imgui.TextDisabled(('Paused while %s: it carries on by itself afterwards.'):format(J.paused)); end
    if J.cancel then imgui.TextDisabled('Cancelling...');
    elseif imgui.Button('Cancel##dpstp_busy_cancel') then dpbest.cancel_job(); end
    imgui.EndGroup();
end

ashita.events.register('d3d_present', 'present_cb', function ()
    update_ws_return();
    if dpbest ~= nil then
        -- background work waits while you fight or the window is hidden (spares the CPU)
        local why = nil;
        if dpbest.busy() and dpbest.params.pause_busy ~= false then
            if not state.visible[1] then why = 'the window is hidden';
            elseif player_engaged() then why = 'you are fighting'; end
        end
        dpbest.paused = why;
        dpbest.tick();
    end
    if dpprestige ~= nil and dpprestige.tick then dpprestige.tick(); end
    if not state.visible[1] then return; end
    local player = AshitaCore:GetMemoryManager():GetPlayer();
    if player == nil or player:GetMainJob() == 0 then return; end

    local busy = dpbest ~= nil and dpbest.busy ~= nil and dpbest.busy();
    local c = (not busy) and get_calculation() or nil;
    local current_tp = get_current_tp();

    font_scale = (dpequip ~= nil and dpequip.scale) and dpequip.scale() or 1;
    push_style();
    local hero = dpequip ~= nil;
    local flags = bit.bor(ImGuiWindowFlags_NoTitleBar, ImGuiWindowFlags_NoCollapse,
        ImGuiWindowFlags_NoScrollbar, ImGuiWindowFlags_NoScrollWithMouse, hero and 0 or ImGuiWindowFlags_AlwaysAutoResize);
    if hero then
        local dw_, dh_ = dpequip.default_size();
        local mw_, mh_ = dpequip.min_size();
        imgui.SetNextWindowSize({ dw_, dh_ }, ImGuiCond_FirstUseEver);
        imgui.SetNextWindowSizeConstraints({ mw_, mh_ }, { 4000, 3000 });
        local rs = dpequip.take_resize and dpequip.take_resize();
        if rs then imgui.SetNextWindowSize(rs, ImGuiCond_Always); end
    end
    if imgui.Begin('DPSTP##dpstp_hero', state.visible, flags) then
        if hero then
            -- text: a resizable font follows the scale itself, else scale this window's text
            local dyn = ui_font ~= nil and ui_font.LegacySize ~= nil and font_pushed;
            dpequip.set_font_dynamic(dyn);
            if not dyn and font_scale ~= 1 then pcall(imgui.SetWindowFontScale, font_scale); end
            if busy then draw_busy(); else dpequip.render(c, current_tp); end
        else
            -- dpequip.lua missing: just the TP numbers
            local wx, wy = imgui.GetWindowPos();
            imgui.SetCursorScreenPos({ wx + 12, wy + 12 });
            imgui.Dummy({ 480, 1 });
            render_dpstp(c, current_tp, 480);
        end
    end
    imgui.End();
    pop_style();
end);
