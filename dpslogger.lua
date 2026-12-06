--[[
    dpstp/dpslogger.lua
    -------------------
    File writer used by DPSTP. This is NOT a separate Ashita addon.

    Outputs:
      Ashita\addons\dpstp\dpslog.csv  - raw data
      Ashita\addons\dpstp\dpslog.txt  - readable combat log
]]

local M = {};

local csv_handle = nil;
local txt_handle = nil;
local csv_path = nil;
local txt_path = nil;

local function new_summary()
    return {
        started = os.clock(),
        started_text = os.date('%d/%m/%Y %H:%M:%S'),
        total_damage = 0,
        melee_damage = 0,
        critical_damage = 0,
        ws_damage = 0,
        melee_hits = 0,
        critical_hits = 0,
        weaponskills = 0,
    };
end

local summary = new_summary();

local dir_override = nil;   -- set by dpstp.lua (the addon's own folder)

function M.set_dir(dir)
    dir_override = dir;
    csv_path, txt_path = nil, nil;
end

local function addon_dir()
    if dir_override ~= nil and dir_override ~= '' then return dir_override; end
    local install = '';
    local ok, value = pcall(function()
        return AshitaCore:GetInstallPath();
    end);
    if ok and value ~= nil then install = tostring(value); end
    install = install:gsub('/', '\\');
    if install ~= '' and install:sub(-1) ~= '\\' then install = install .. '\\'; end
    return install .. 'addons\\dpstp\\';
end

local function csv(v)
    local x = tostring(v == nil and '' or v);
    if x:find('[,"\n\r]') then
        x = '"' .. x:gsub('"', '""') .. '"';
    end
    return x;
end

local function open_files()
    csv_path = csv_path or (addon_dir() .. 'dpslog.csv');
    txt_path = txt_path or (addon_dir() .. 'dpslog.txt');

    if csv_handle == nil then
        local f = io.open(csv_path, 'a+');
        if f == nil then return false, csv_path; end
        local size = f:seek('end') or 0;
        if size == 0 then
            f:write('timestamp,elapsed,target,type,action,damage,tp,store_tp,total_damage,dps\n');
        end
        f:flush();
        csv_handle = f;
    end

    if txt_handle == nil then
        local f = io.open(txt_path, 'a+');
        if f == nil then return false, txt_path; end
        local size = f:seek('end') or 0;
        if size == 0 then
            f:write('==================================================\n');
            f:write('DPSTP COMBAT LOG\n');
            f:write('Started: ' .. summary.started_text .. '\n');
            f:write('==================================================\n\n');
        else
            f:write('\n==================================================\n');
            f:write('NEW DPSTP SESSION\n');
            f:write('Started: ' .. summary.started_text .. '\n');
            f:write('==================================================\n\n');
        end
        f:flush();
        txt_handle = f;
    end

    return true;
end

local function update_summary(row)
    local damage = tonumber(row.damage) or 0;
    -- fight time starts at the first logged hit, not when logging was switched on
    if not summary.first_hit then summary.first_hit = true; summary.started = os.clock(); end
    local kind = tostring(row.kind or row.type or '');

    summary.total_damage = summary.total_damage + damage;

    if kind == 'Weaponskill' then
        summary.ws_damage = summary.ws_damage + damage;
        summary.weaponskills = summary.weaponskills + 1;
    elseif kind == 'Critical' then
        summary.melee_damage = summary.melee_damage + damage;
        summary.critical_damage = summary.critical_damage + damage;
        summary.melee_hits = summary.melee_hits + 1;
        summary.critical_hits = summary.critical_hits + 1;
    elseif kind == 'Melee' then
        summary.melee_damage = summary.melee_damage + damage;
        summary.melee_hits = summary.melee_hits + 1;
    end
end

local function write_readable(row)
    local kind = tostring(row.kind or row.type or 'Damage');
    local action = tostring(row.action or '');
    local target = tostring(row.target or '');
    local damage = tonumber(row.damage) or 0;
    local tp = tonumber(row.tp) or 0;
    local stp = tonumber(row.store_tp) or 0;
    local elapsed = tonumber(row.elapsed) or 0;
    local dps = tonumber(row.dps) or 0;

    local title = kind;
    if kind == 'Weaponskill' and action ~= '' then
        title = 'WEAPONSKILL - ' .. action;
    elseif kind == 'Critical' then
        title = 'CRITICAL HIT';
    elseif kind == 'Melee' then
        title = 'Melee';
    elseif action ~= '' then
        title = kind .. ' - ' .. action;
    end

    txt_handle:write(('[%s] %s\n'):format(os.date('%H:%M:%S'), title));
    txt_handle:write(('Target: %s\n'):format(target));
    txt_handle:write(('Damage: %d\n'):format(damage));
    txt_handle:write(('TP: %d\n'):format(tp));
    txt_handle:write(('Store TP: %d\n'):format(stp));
    txt_handle:write(('Elapsed: %.2f sec | Running DPS: %.2f\n\n'):format(elapsed, dps));
    txt_handle:flush();
end

local function write_summary()
    if txt_handle == nil then return; end

    local elapsed = math.max(0, os.clock() - summary.started);
    local overall_dps = elapsed > 0 and (summary.total_damage / elapsed) or 0;
    local avg_hit = summary.melee_hits > 0 and (summary.melee_damage / summary.melee_hits) or 0;
    local avg_ws = summary.weaponskills > 0 and (summary.ws_damage / summary.weaponskills) or 0;

    txt_handle:write('--------------------------------------------------\n');
    txt_handle:write('SESSION SUMMARY\n');
    txt_handle:write('--------------------------------------------------\n');
    txt_handle:write(('Total Damage:     %d\n'):format(summary.total_damage));
    txt_handle:write(('Melee Damage:     %d\n'):format(summary.melee_damage));
    txt_handle:write(('Critical Damage:  %d\n'):format(summary.critical_damage));
    txt_handle:write(('WS Damage:        %d\n\n'):format(summary.ws_damage));
    txt_handle:write(('Melee Hits:       %d\n'):format(summary.melee_hits));
    txt_handle:write(('Critical Hits:    %d\n'):format(summary.critical_hits));
    txt_handle:write(('Average Hit:      %.1f\n\n'):format(avg_hit));
    txt_handle:write(('Weaponskills:     %d\n'):format(summary.weaponskills));
    txt_handle:write(('Average WS:       %.1f\n\n'):format(avg_ws));
    txt_handle:write(('Fight Duration:   %.2f sec\n'):format(elapsed));
    txt_handle:write(('Overall DPS:      %.2f\n'):format(overall_dps));
    txt_handle:write('--------------------------------------------------\n');
    txt_handle:flush();
end

function M.path()
    return csv_path or (addon_dir() .. 'dpslog.csv');
end

function M.text_path()
    return txt_path or (addon_dir() .. 'dpslog.txt');
end

function M.write(row)
    local ok, err = open_files();
    if not ok then return false, err; end

    update_summary(row);

    local values = {
        row.timestamp or os.date('%Y-%m-%d %H:%M:%S'),
        row.elapsed or 0,
        row.target or '',
        row.kind or row.type or '',
        row.action or '',
        row.damage or 0,
        row.tp or 0,
        row.store_tp or 0,
        row.total_damage or summary.total_damage,
        row.dps or 0,
    };

    for i = 1, #values do values[i] = csv(values[i]); end
    csv_handle:write(table.concat(values, ',') .. '\n');
    csv_handle:flush();

    write_readable(row);
    return true;
end

function M.start_session()
    -- Close any previous handles without carrying its counters into the new test.
    if csv_handle ~= nil then
        csv_handle:flush();
        csv_handle:close();
        csv_handle = nil;
    end
    if txt_handle ~= nil then
        txt_handle:flush();
        txt_handle:close();
        txt_handle = nil;
    end
    summary = new_summary();
    return true;
end

function M.close()
    if csv_handle ~= nil or txt_handle ~= nil then
        write_summary();
    end

    if csv_handle ~= nil then
        csv_handle:flush();
        csv_handle:close();
        csv_handle = nil;
    end

    if txt_handle ~= nil then
        txt_handle:flush();
        txt_handle:close();
        txt_handle = nil;
    end
end

return M;
