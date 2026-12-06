-- dpstp: CatsEyeXI Prestige.
--
-- Each job can be prestiged up to five times (I-V) after reaching 75. Every
-- prestiged job gives a permanent bonus that counts on all of your jobs, so
-- the bonuses add up across jobs. Values from bg-wiki
-- (CatsEyeXI_Content/Prestige_System). In game, !prestige shows your tiers.
--
-- Tiers are saved per character in dpstp_prestige_<name>.txt.
local M = {};

-- key: what the bonus is; used: dpstp adds it into its maths.
M.JOBS = {
    { id = 1,  job = 'WAR', bonus = { { key = 'str',   label = 'STR',                         v = { 1, 2, 4, 6, 8 } } } },
    { id = 2,  job = 'MNK', bonus = { { key = 'hp',    label = 'HP',  pct = true,             v = { 3, 5, 8, 10, 12 } } } },
    { id = 3,  job = 'WHM', bonus = { { key = 'cure',  label = 'Cure Pot. II / Waltz', short = 'Cure / Waltz', pct = true, v = { 1, 2, 4, 6, 8 } } } },
    { id = 4,  job = 'BLM', bonus = { { key = 'mab',   label = 'Magic Atk. Bonus',            v = { 1, 2, 4, 6, 8 } } } },
    { id = 5,  job = 'RDM', bonus = { { key = 'fc',    label = 'Fast Cast', pct = true,       v = { 1, 2, 3, 4, 5 } } } },
    { id = 6,  job = 'THF', bonus = { { key = 'th',    label = 'Treasure Hunter',             v = { 0, 1, 2, 3, 4 } },
                                      { key = 'eva',   label = 'Evasion',                     v = { 3, 5, 8, 10, 12 } } } },
    { id = 7,  job = 'PLD', bonus = { { key = 'pdt2',  label = 'Phys. dmg taken II', short = 'PDT II', pct = true, neg = true, used = true, v = { 1, 2, 3, 4, 5 } } } },
    { id = 8,  job = 'DRK', bonus = { { key = 'att',   label = 'Attack',                      v = { 5, 10, 15, 20, 25 } } } },
    { id = 9,  job = 'BST', bonus = { { key = 'killer', label = 'Killer effects (all)', short = 'Killer effects',       v = { 3, 5, 8, 10, 12 } } } },
    { id = 10, job = 'BRD', bonus = { { key = 'dur',   label = 'Enh. / Song duration', short = 'Song / Enh. dur.', pct = true, v = { 3, 5, 8, 10, 12 } } } },
    { id = 11, job = 'RNG', bonus = { { key = 'ratt',  label = 'Ranged Attack',               v = { 5, 10, 15, 20, 25 } } } },
    { id = 12, job = 'SAM', bonus = { { key = 'stp',   label = 'Store TP', used = true,       v = { 1, 2, 3, 4, 5 } } } },
    { id = 13, job = 'NIN', bonus = { { key = 'racc',  label = 'Ranged Accuracy',             v = { 5, 8, 10, 12, 15 } } } },
    { id = 14, job = 'DRG', bonus = { { key = 'acc',   label = 'Accuracy',                    v = { 5, 8, 10, 12, 15 } } } },
    { id = 15, job = 'SMN', bonus = { { key = 'mp',    label = 'MP',  pct = true,             v = { 3, 5, 8, 10, 12 } } } },
    { id = 16, job = 'BLU', bonus = { { key = 'macc',  label = 'Magic Accuracy',              v = { 5, 8, 10, 12, 15 } } } },
    { id = 17, job = 'COR', bonus = { { key = 'gil',   label = 'EXP to Gil', pct = true,      v = { 5, 10, 15, 20, 25 } } } },
    { id = 18, job = 'PUP', bonus = { { key = 'dex',   label = 'DEX',                         v = { 1, 2, 4, 6, 8 } } } },
    { id = 19, job = 'DNC', bonus = { { key = 'agi',   label = 'AGI',                         v = { 1, 2, 4, 6, 8 } } } },
    { id = 20, job = 'SCH', bonus = { { key = 'int',   label = 'INT',                         v = { 1, 2, 4, 6, 8 } } } },
    { id = 21, job = 'GEO', bonus = { { key = 'hmp',   label = 'MP while healing',            v = { 3, 5, 8, 10, 12 } } } },
    { id = 22, job = 'RUN', bonus = { { key = 'mdt2',  label = 'Magic dmg taken II', short = 'MDT II', pct = true, neg = true, used = true, v = { 1, 2, 3, 4, 5 } } } },
};
M.BY_JOB = {};
for _, j in ipairs(M.JOBS) do M.BY_JOB[j.job] = j; end

-- How many different Lv75 jobs each tier needs.
M.TIER_NEED = { 3, 5, 10, 15, 22 };
M.ROMAN = { 'I', 'II', 'III', 'IV', 'V' };

local tiers = {};       -- 'SAM' -> 0..5
local loaded_for = nil; -- character name the tiers belong to
M.synced = nil;         -- os.time() of the last !prestige read (saved)

local function char_name()
    local ok, n = pcall(function() return AshitaCore:GetMemoryManager():GetParty():GetMemberName(0); end);
    if ok and type(n) == 'string' and n ~= '' then return n; end
    return nil;
end

local function file_for(name)
    return (addon.path or '') .. 'dpstp_prestige_' .. name:gsub('[^%w]', '') .. '.txt';
end

local function load()
    local name = char_name();
    if name == nil or name == loaded_for then return; end
    loaded_for = name;
    for k in pairs(tiers) do tiers[k] = nil; end
    M.synced = nil;
    local f = io.open(file_for(name), 'r');
    if f == nil then return; end
    for line in f:lines() do
        local job, t = line:match('^%s*(%a+)%s*=%s*(%d)');
        if job and M.BY_JOB[job:upper()] then tiers[job:upper()] = math.max(0, math.min(5, tonumber(t))); end
        local sy = line:match('^%s*synced%s*=%s*(%d+)');
        if sy then M.synced = tonumber(sy); end
    end
    f:close();
end

local function save()
    if loaded_for == nil then return; end
    local f = io.open(file_for(loaded_for), 'w');
    if f == nil then return; end
    f:write('-- dpstp prestige tiers for ', loaded_for, ' (0-5)\n');
    for _, j in ipairs(M.JOBS) do f:write(j.job, '=', tostring(tiers[j.job] or 0), '\n'); end
    if M.synced then f:write('synced=', tostring(M.synced), '\n'); end
    f:close();
end

function M.tier(job)
    load();
    return tiers[job] or 0;
end

function M.set_tier(job, t)
    load();
    job = tostring(job or ''):upper();
    if M.BY_JOB[job] == nil then return false; end
    tiers[job] = math.max(0, math.min(5, math.floor(tonumber(t) or 0)));
    save();
    return true;
end

-- Value a bonus gives at a tier (0 = nothing).
function M.bonus_at(b, t)
    if t == nil or t < 1 then return 0; end
    return b.v[math.min(5, t)] or 0;
end

-- Total of one bonus across every job (e.g. M.total('stp')).
function M.total(key)
    load();
    local sum = 0;
    for _, j in ipairs(M.JOBS) do
        for _, b in ipairs(j.bonus) do
            if b.key == key then sum = sum + M.bonus_at(b, tiers[j.job] or 0); end
        end
    end
    return sum;
end

---------------------------------------------------------------------------- !prestige
-- The server answers !prestige with system lines like:
--   === Prestige Bonuses ===
--   Warrior: ***** (STR+8)
--   Samurai: *** (Store TP +3)
--   === Pet Jobs ===
-- One star per tier. (The server spells Puppetmaster "Puppermaster".)
M.NAME_TO_JOB = {
    ['warrior'] = 'WAR', ['monk'] = 'MNK', ['white mage'] = 'WHM', ['black mage'] = 'BLM', ['red mage'] = 'RDM',
    ['thief'] = 'THF', ['paladin'] = 'PLD', ['dark knight'] = 'DRK', ['beastmaster'] = 'BST', ['bard'] = 'BRD',
    ['ranger'] = 'RNG', ['samurai'] = 'SAM', ['ninja'] = 'NIN', ['dragoon'] = 'DRG', ['summoner'] = 'SMN',
    ['blue mage'] = 'BLU', ['corsair'] = 'COR', ['puppetmaster'] = 'PUP', ['puppermaster'] = 'PUP',
    ['dancer'] = 'DNC', ['scholar'] = 'SCH', ['geomancer'] = 'GEO', ['rune fencer'] = 'RUN',
};
local reading = nil;    -- { until_, seen = { JOB = tier } } while a reply is coming in
M.last_read = nil;      -- { count, missing = { 'BST', ... }, time } for the UI / chat

local function clean(line)
    -- drop colour / auto-translate control bytes, keep printable text
    line = (line or ''):gsub('[%z\1-\31\127]', '');
    line = line:gsub('^%s+', ''):gsub('%s+$', '');
    -- timestamp addons put "[16:25:53] " (or "[2026-11-15 16:25:53] ") in front
    for _ = 1, 3 do
        local t = line:gsub('^%[[%d%-: ]+%]%s*', '');
        if t == line then break; end
        line = t;
    end
    return line;
end

local function finish()
    if reading == nil then return; end
    local seen = reading.seen;
    reading = nil;
    local n, missing = 0, {};
    for _, j in ipairs(M.JOBS) do
        if seen[j.job] ~= nil then tiers[j.job] = seen[j.job]; n = n + 1; else missing[#missing + 1] = j.job; end
    end
    -- Jobs the reply leaves out are not prestiged: set them to 0 - but only when
    -- the reply listed something, so a cut-off reply can't wipe the saved tiers.
    if n > 0 then for _, job in ipairs(missing) do tiers[job] = 0; end end
    M.synced = os.time();
    save();
    M.last_read = { count = n, missing = missing, time = os.time() };
    if M.on_read then pcall(M.on_read, M.last_read); end
end

-- Feed every incoming chat line here. Returns true when the line was part of a reply.
function M.capture_line(raw)
    -- the server can send the whole reply as one message with line breaks in it
    raw = raw or '';
    if raw:find('[\r\n\7]') then
        local any = false;
        for part in (raw .. '\n'):gmatch('([^\r\n\7]*)[\r\n\7]') do
            if M.capture_one(part) then any = true; end
        end
        return any;
    end
    return M.capture_one(raw);
end

function M.capture_one(raw)
    local line = clean(raw);
    if line == '' then return false; end
    local now = os.clock();
    if reading ~= nil and now > reading.until_ then finish(); end
    if line:find('=== Prestige Bonuses ===', 1, true) then
        load();
        reading = { until_ = now + 3, seen = {} };
        return true;
    end
    if reading == nil then return false; end
    if line:find('=== Pet Jobs ===', 1, true) then finish(); return true; end
    local name, rest = line:match('^([%a ]+):%s*(.*)$');
    local job = name and M.NAME_TO_JOB[(name:lower():gsub('%s+$', ''))];
    if job then
        -- filled stars: "*" (chat logs), Shift-JIS \129\154, UTF-8 \226\152\133
        local stars = select(2, rest:gsub('%*', '')) + select(2, rest:gsub('\129\154', ''))
            + select(2, rest:gsub('\226\152\133', ''));
        reading.seen[job] = math.max(0, math.min(5, stars));
        reading.until_ = now + 3;
        return true;
    end
    return false;
end

-- call once a frame: closes a reply that had no "=== Pet Jobs ===" line
function M.tick()
    if reading ~= nil and os.clock() > reading.until_ then finish(); end
end

-- true when this character has never been read from the server
function M.needs_sync()
    load();
    return loaded_for ~= nil and M.synced == nil;
end

-- "+3" / "+8%" / "-2%"
function M.fmt(b, n)
    if n == 0 then return '--'; end
    return ('%s%d%s'):format(b.neg and '-' or '+', n, b.pct and '%' or '');
end

-- Highest tier set on any job and how many jobs are prestiged.
function M.summary()
    load();
    local count, stars = 0, 0;
    for _, j in ipairs(M.JOBS) do
        local t = tiers[j.job] or 0;
        if t > 0 then count = count + 1; end
        if t >= 5 then stars = stars + 1; end
    end
    return count, stars;
end

return M;
