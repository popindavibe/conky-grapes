--[[
conky-grapes, fixed layout

Everything (rings and text) is drawn here with cairo at fixed positions on a
canvas of BASE_W x BASE_H, scaled as a whole. The scale (in percent) and the
position are set at the top of grapes.conkyrc; settings.scale is only used
when conky_main gets no scale argument. Nothing moves
when a value, the network or the number of disks changes.

Hardware is detected at runtime: CPU threads (and Intel P/E core groups),
temperature sensor by name, default route interface (wifi, ethernet or none),
mounted filesystems and battery. No need to regenerate anything.

Based on Ring Meters by londonali1010 (2009), La-Manoue (2016) and the
conky-grapes automation by popi (2017). GPLv3.
]]

require 'cairo'
-- conky >= 1.11 ships the xlib part of the cairo bindings as its own module
pcall(require, 'cairo_xlib')

local dir = debug.getinfo(1, 'S').source:match('^@(.*/)') or './'

-- Canvas of the design. PAD_L: margin on the left, so that a long time
-- (12-hour clock with seconds and AM/PM) still fits left of the clock rings.
PAD_L = 12
BASE_W, BASE_H = 512, 598

-- Defaults, overridden by settings.lua next to this file (written by hand)
settings = {
    scale = 1.3,
    -- colours of the original README picture (theme purple, for a light
    -- background); other themes: ./configure.py --theme NAME
    rings = 0xd70751,     -- ring colour
    title = 0xd70751,     -- section titles
    text = 0x323232,      -- text
    ring_bg = 0x3b3b3b,
    ring_bg_alpha = 1,    -- factor for the ring background transparency
    warn = 0xff7200,
    crit = 0xff000d,
    font_title = 'Michroma',
    font_text = 'Play',
    -- CPU display: 'rings' = one ring per thread like the original (at most
    -- rings_max, the rest is left out), 'segments' = arc with one segment per
    -- thread, 'auto' = rings up to rings_max threads, segments above.
    cpu_style = 'auto',
    rings_max = 6,
    -- network rings: full at the highest rate of the last while (it sinks
    -- with a half-life of net_half_life seconds, never below net_min_kib);
    -- net_max_kib = 12500 instead gives a fixed scale (100 Mbit/s)
    net_max_kib = nil,
    net_min_kib = 128,    -- 1 Mbit/s
    net_half_life = 900,
    net_peak_half_life = 20,  -- the peak mark
    public_ip = true,     -- asks checkip.dyndns.org once per hour
    intro = true,         -- fades in at the start
    updates = true,       -- apt simulation once per hour
    temp_sensors = {'coretemp', 'k10temp', 'zenpower', 'cpu_thermal', 'thinkpad', 'acpitz'},
    temp_warn = 70, temp_crit = 85,
    disk_warn = 93, disk_crit = 98,
    ram_warn = 80, ram_crit = 95,
    swap_warn = 50, swap_crit = 80,
    battery_warn = 30, battery_crit = 10,
    -- test = { threads = 16, groups = {8, 8}, net = 'wifi'|'ethernet'|'none', battery = 65,
    --          fs = {'/', '/home', '/boot', '/data'} }
}
do
    local f = loadfile(os.getenv('GRAPES_SETTINGS') or (dir .. 'settings.lua'))
    if f then
        local ok, user = pcall(f)
        if ok and type(user) == 'table' then
            for k, v in pairs(user) do settings[k] = v end
        end
    end
end
local S = settings

---------------------------------------------------------------- helpers ----

local function trim(s) return (s or ''):match('^%s*(.-)%s*$') end
-- Without bytes that are no UTF-8 (process names cut by the kernel, network
-- names in Latin-1): one bad string stops all further drawing of cairo
local function clean(s)
    s = tostring(s or '')
    if not utf8 then return s end
    local ok, pos = utf8.len(s)
    while not ok do
        s = s:sub(1, pos - 1) .. s:sub(pos + 1)
        ok, pos = utf8.len(s)
    end
    return s
end
-- conky writes numbers in the format of the language (12,3 in German)
local function num(s) return tonumber((trim(s):gsub(',', '.'))) or 0 end
-- While the widget is faded in, conky forgets the values nobody asks for:
-- held.record collects those of the picture, held.replay gives them once more
-- to the first drawing after it, which asks conky for them again
local held = {}
local function parse(s)
    local v = conky_parse(s) or ''
    if held.replay and held.replay[s] then return held.replay[s] end
    if held.record then held.record[s] = v end
    return v
end

local function read_line(path)
    local f = io.open(path)
    if not f then return nil end
    local l = f:read('*l')
    f:close()
    return l
end

local function exists(path)
    local f = io.open(path)
    if f then f:close() return true end
    return false
end

local function rgba(c, a)
    return ((c // 0x10000) % 0x100) / 255, ((c // 0x100) % 0x100) / 255, (c % 0x100) / 255, a
end

-- Arc in degrees, 0 = top, clockwise. frac 0..1 of the arc is filled.
local function ring(cr, x, y, r, th, a0, a1, frac, colour, bg_alpha)
    local s = math.rad(a0) - math.pi / 2
    local e = math.rad(a1) - math.pi / 2
    cairo_set_line_width(cr, th)
    cairo_new_path(cr)
    cairo_arc(cr, x, y, r, s, e)
    cairo_set_source_rgba(cr, rgba(S.ring_bg, (bg_alpha or 0.7) * S.ring_bg_alpha))
    cairo_stroke(cr)
    frac = math.max(0, math.min(1, frac or 0))
    if frac > 0 then
        cairo_new_path(cr)
        cairo_arc(cr, x, y, r, s, s + frac * (e - s))
        cairo_set_source_rgba(cr, rgba(colour or S.rings, 0.85))
        cairo_stroke(cr)
    end
end

local function level_colour(v, warn, crit, falling)
    if falling then
        if v <= crit then return S.crit elseif v <= warn then return S.warn end
    else
        if v >= crit then return S.crit elseif v >= warn then return S.warn end
    end
    return S.rings
end

local ext
-- align: 'l', 'r' or 'c' relative to x; y is the baseline
local function text(cr, x, y, s, size, colour, align, font, bold)
    s = clean(s)
    cairo_select_font_face(cr, font or S.font_text, CAIRO_FONT_SLANT_NORMAL,
        bold and CAIRO_FONT_WEIGHT_BOLD or CAIRO_FONT_WEIGHT_NORMAL)
    cairo_set_font_size(cr, size)
    if align == 'r' or align == 'c' then
        if not ext then ext = cairo_text_extents_t:create() end
        cairo_text_extents(cr, s, ext)
        x = x - (align == 'r' and ext.x_advance or ext.x_advance / 2)
    end
    cairo_move_to(cr, x, y)
    cairo_set_source_rgba(cr, rgba(colour or S.text, 1))
    cairo_show_text(cr, s)
end

-- Baseline that centres text of this size vertically on height y (digit height)
local function mid(cr, y, size, font)
    cairo_select_font_face(cr, font or S.font_text, CAIRO_FONT_SLANT_NORMAL, CAIRO_FONT_WEIGHT_NORMAL)
    cairo_set_font_size(cr, size or 10)
    if not ext then ext = cairo_text_extents_t:create() end
    cairo_text_extents(cr, '0', ext)
    return y - ext.y_bearing / 2
end

-- Text with digits of fixed width (tabular figures): every digit is centred
-- in a cell as wide as the widest digit, other characters keep their width.
-- Changing values (the seconds of the clock) then do not shift the line.
local function text_tabular(cr, x, y, s, size, colour, align, font)
    s = tostring(s or '')
    cairo_select_font_face(cr, font or S.font_text, CAIRO_FONT_SLANT_NORMAL, CAIRO_FONT_WEIGHT_NORMAL)
    cairo_set_font_size(cr, size)
    if not ext then ext = cairo_text_extents_t:create() end
    local cell = 0
    for d = 0, 9 do
        cairo_text_extents(cr, tostring(d), ext)
        cell = math.max(cell, ext.x_advance)
    end
    local parts, total = {}, 0
    for ch in s:gmatch('[%z\1-\127\194-\244][\128-\191]*') do
        cairo_text_extents(cr, ch, ext)
        local w = ch:match('%d') and cell or ext.x_advance
        parts[#parts + 1] = { ch, w, ext.x_advance }
        total = total + w
    end
    if align == 'r' then x = x - total elseif align == 'c' then x = x - total / 2 end
    cairo_set_source_rgba(cr, rgba(colour or S.text, 1))
    for _, p in ipairs(parts) do
        cairo_move_to(cr, x + (p[2] - p[3]) / 2, y)
        cairo_show_text(cr, p[1])
        x = x + p[2]
    end
end

-- Width of a string in the text font
local function width(cr, s, size, font)
    cairo_select_font_face(cr, font or S.font_text, CAIRO_FONT_SLANT_NORMAL, CAIRO_FONT_WEIGHT_NORMAL)
    cairo_set_font_size(cr, size or 10)
    if not ext then ext = cairo_text_extents_t:create() end
    cairo_text_extents(cr, clean(s), ext)
    return ext.x_advance
end

-- A number aligned on its decimal point: the whole digits end at x, the rest
-- ('.25%', '.0KiB', or just the unit as in '0B') starts at x.
local function text_dot(cr, x, y, s, size)
    local int, frac = s:match('^(%d*)(.*)$')
    text(cr, x, y, int, size or 10, S.text, 'r')
    if frac ~= '' then text(cr, x, y, frac, size or 10, S.text) end
end

-- Section title; the space of Michroma is narrow, so words are set 1.5
-- spaces apart (IO TOP, AC POWER)
local function title(cr, x, y, s, align)
    local size, font = 12.5, S.font_title
    local words = {}
    for w in s:gmatch('%S+') do words[#words + 1] = w end
    if #words < 2 then
        text(cr, x, y, s, size, S.title, align, font)
        return
    end
    local gap = 1.5 * width(cr, ' ', size, font)
    local total = gap * (#words - 1)
    for _, w in ipairs(words) do total = total + width(cr, w, size, font) end
    if align == 'r' then x = x - total elseif align == 'c' then x = x - total / 2 end
    for _, w in ipairs(words) do
        text(cr, x, y, w, size, S.title, 'l', font)
        x = x + width(cr, w, size, font) + gap
    end
end

-- Title right of the end of a ring (end angle a1, degrees, 0 = top,
-- clockwise), vertically centred on the end of the ring
local function title_at_end(cr, cx, cy, r, th, a1, s, gap)
    local a = math.rad(a1)
    local x = cx + (r + th / 2) * math.sin(a) + (gap or 4)
    title(cr, x, mid(cr, cy - r * math.cos(a), 12.5, S.font_title), s)
end

-- Fit a string into width w (font size 11), cutting with '…'
local function fit(cr, s, w)
    s = clean(trim(s))
    if not ext then ext = cairo_text_extents_t:create() end
    cairo_select_font_face(cr, S.font_text, CAIRO_FONT_SLANT_NORMAL, CAIRO_FONT_WEIGHT_NORMAL)
    cairo_set_font_size(cr, 10)
    cairo_text_extents(cr, s, ext)
    while ext.x_advance > w and #s > 1 do
        s = s:gsub('[%z\1-\127\194-\244][\128-\191]*$', '')
        cairo_text_extents(cr, s .. '…', ext)
        if ext.x_advance <= w then return s .. '…' end
    end
    return s
end

-- A path that is too wide keeps its first and last level and loses the
-- middle ones (/home/devel/projekte/conky-grapes -> /home/…/conky-grapes),
-- then only the last level stays (…/conky-grapes), only then it is cut
local function short_path(cr, s, w)
    if width(cr, s) <= w then return s end
    local parts = {}
    for p in s:gmatch('[^/]+') do parts[#parts + 1] = p end
    if #parts >= 3 then
        local lead = s:sub(1, 1) == '/' and '/' or ''
        local t = lead .. parts[1] .. '/…/' .. parts[#parts]
        if width(cr, t) <= w then return t end
    end
    if #parts >= 2 then
        local t = '…/' .. parts[#parts]
        if width(cr, t) <= w then return t end
    end
    return fit(cr, s, w)
end

-- Split s into at most two lines if it is wider than w: the first one leaves
-- room for a mark at its end, the second one, never shorter than the first,
-- may be w2 wide and is cut only beyond that
local function wrap2(cr, s, w, mark, w2)
    s = clean(trim(s))
    if width(cr, s) <= w then return { s } end
    -- the longest first part that is not longer than the rest and leaves
    -- room for the mark: after a space, _ or -, else anywhere
    local soft, hard, pos = nil, nil, 0
    for ch in s:gmatch('[%z\1-\127\194-\244][\128-\191]*') do
        pos = pos + #ch
        local a, b = trim(s:sub(1, pos)), trim(s:sub(pos + 1))
        local wa, wb = width(cr, a), width(cr, b)
        if wa > w - mark or wa > wb then break end
        hard = { a, b }
        if ch:match('[ _%-]') and wb <= w2 then soft = hard end
    end
    local l = soft or hard or { s, '' }
    return { l[1], fit(cr, l[2], w2) }
end

-- name ........ value, in a row from x1 to x2
local function row(cr, x1, x2, y, name, value, value_w)
    value_w = value_w or 60
    text(cr, x1, y, fit(cr, name, x2 - x1 - value_w - 6), 10)
    text(cr, x2, y, value, 10, S.text, 'r')
end

-- Same with the value aligned on its decimal point at xdot (default: '.00%'
-- before x2), so that the points of all rows of a block line up
local function row_dot(cr, x1, x2, y, name, value, value_w, xdot)
    text(cr, x1, y, fit(cr, name, x2 - x1 - value_w - 6), 10)
    text_dot(cr, xdot or (x2 - width(cr, '.00%')), y, value)
end

------------------------------------------------------- hardware detect ----

local hw = { next = 0 }

local function parse_cpulist(s)
    local n = 0
    for part in (s or ''):gmatch('[^,]+') do
        local a, b = part:match('(%d+)%-(%d+)')
        if a then n = n + (tonumber(b) - tonumber(a) + 1)
        elseif part:match('%d') then n = n + 1 end
    end
    return n
end

local function find_temp()
    for _, want in ipairs(S.temp_sensors) do
        for n = 0, 31 do
            local d = '/sys/class/hwmon/hwmon' .. n
            if read_line(d .. '/name') == want and exists(d .. '/temp1_input') then
                return d .. '/temp1_input'
            end
        end
    end
    return false
end

local function default_iface()
    local f = io.open('/proc/net/route')
    if not f then return nil end
    local best, metric
    for line in f:lines() do
        local iface, dest, _, _, _, _, m = line:match('^(%S+)%s+(%x+)%s+(%x+)%s+(%x+)%s+(%d+)%s+(%d+)%s+(%d+)')
        if iface and dest == '00000000' and (not metric or tonumber(m) < metric) then
            best, metric = iface, tonumber(m)
        end
    end
    f:close()
    return best
end

-- Real partitions, at most FS_MAX, most interesting first: /, /home, /boot,
-- other partitions (shorter paths first), /boot/efi only if a place is left
local FS_MAX = 4
local function fs_rank(mnt)
    if mnt == '/' then return 1 end
    if mnt == '/home' then return 2 end
    if mnt == '/boot' then return 3 end
    if mnt == '/boot/efi' then return 5 end
    return 4
end

local function filesystems()
    local list = {}
    local f = io.open(S.test and S.test.mounts or '/proc/mounts')
    if not f then return list end
    for line in f:lines() do
        local dev, mnt, fs = line:match('^(%S+)%s+(%S+)%s+(%S+)')
        -- block devices, and ZFS datasets (pool/dataset, no /dev/ name)
        if dev and (dev:match('^/dev/') or fs == 'zfs') and not fs:match('^fuse')
            and fs ~= 'squashfs' and not mnt:match('^/snap/') then
            local seen = false
            for _, m in ipairs(list) do if m.dev == dev then seen = true end end
            if not seen then list[#list + 1] = { dev = dev, mnt = mnt:gsub('\\040', ' ') } end
        end
    end
    f:close()
    table.sort(list, function(a, b)
        local ra, rb = fs_rank(a.mnt), fs_rank(b.mnt)
        if ra ~= rb then return ra < rb end
        return #a.mnt < #b.mnt or (#a.mnt == #b.mnt and a.mnt < b.mnt)
    end)
    while #list > FS_MAX do table.remove(list) end
    return list
end

local function power_dir()
    return S.test and S.test.power_supply or '/sys/class/power_supply'
end

-- All batteries (some ThinkPads have BAT0 and BAT1), nil without any
local function batteries()
    local list = {}
    for i = 0, 3 do
        if exists(power_dir() .. '/BAT' .. i .. '/capacity') then list[#list + 1] = 'BAT' .. i end
    end
    return #list > 0 and list or nil
end

-- Several batteries as one: percent of each and of the summed energy (or charge), the
-- state (charging wins over discharging over the rest) and the time left
-- from the summed power (or current); like conky's values for one battery
local function batteries_total(list)
    local now_sum, full_sum, rate_sum, states, each = 0, 0, 0, {}, {}
    for _, b in ipairs(list) do
        local d = power_dir() .. '/' .. b .. '/'
        local n = tonumber(read_line(d .. 'energy_now') or read_line(d .. 'charge_now') or '')
        local f = tonumber(read_line(d .. 'energy_full') or read_line(d .. 'charge_full') or '')
        local r = tonumber(read_line(d .. 'power_now') or read_line(d .. 'current_now') or '') or 0
        if not (n and f) then  -- only the capacity in percent
            f = 100
            n = tonumber(read_line(d .. 'capacity') or '') or 0
        end
        now_sum, full_sum, rate_sum = now_sum + n, full_sum + f, rate_sum + math.abs(r)
        each[#each + 1] = f > 0 and math.floor(n / f * 100 + 0.5) or 0
        states[(read_line(d .. 'status') or ''):lower()] = true
    end
    local pct = full_sum > 0 and math.floor(now_sum / full_sum * 100 + 0.5) or 0
    local status = states['charging'] and 'charging' or states['discharging'] and 'discharging'
        or states['full'] and 'full' or next(states) or ''
    local time = ''
    local hours = (rate_sum > 0) and ((status == 'discharging' and now_sum or
        status == 'charging' and (full_sum - now_sum) or 0) / rate_sum) or 0
    if hours > 0 then
        time = string.format('%dh %dm', math.floor(hours), math.floor(hours % 1 * 60))
    end
    return pct, status, time, each
end

-- The interface of the default route, looked up at every drawing, so that a
-- change of network or going offline shows at once
local function detect_net()
    local t = S.test or {}
    if t.net then
        hw.iface = t.net ~= 'none' and (t.iface or (t.net == 'wifi' and 'wlan0' or 'eth0')) or nil
        hw.wifi = t.net == 'wifi'
    else
        hw.iface = default_iface()
        hw.wifi = hw.iface and exists('/sys/class/net/' .. hw.iface .. '/wireless') or false
    end
    -- a VPN as default route: tun/tap (OpenVPN), WireGuard, PPP, Tailscale,
    -- ZeroTier; tunnel devices have no hardware type (65534) or PPP (512)
    hw.vpn = false
    if hw.iface then
        local typ = read_line('/sys/class/net/' .. hw.iface .. '/type')
        hw.vpn = typ == '65534' or typ == '512' or hw.iface:match('^tun') or hw.iface:match('^tap')
            or hw.iface:match('^wg') or hw.iface:match('^ppp') or hw.iface:match('^tailscale')
            or hw.iface:match('^zt') or false
        if hw.iface:match('^ww') then hw.vpn = false end   -- mobile modem, 65534 too
        if hw.vpn then hw.wifi = false end
    end
end

local function detect(now)
    if now < hw.next then return end
    hw.next = now + 10
    local t = S.test or {}
    -- threads and core groups (Intel hybrid: cpu_core = P, cpu_atom = E)
    local threads = t.threads
    if not threads then
        threads = 0
        local f = io.open('/proc/stat')
        if f then
            for line in f:lines() do if line:match('^cpu%d') then threads = threads + 1 end end
            f:close()
        end
    end
    hw.threads = math.max(1, threads)
    if t.groups then
        hw.groups = t.groups
    else
        local p = parse_cpulist(read_line('/sys/devices/cpu_core/cpus'))
        local e = parse_cpulist(read_line('/sys/devices/cpu_atom/cpus'))
        hw.groups = (p > 0 and e > 0 and p + e == hw.threads) and { p, e } or { hw.threads }
    end
    if hw.temp == nil or hw.temp == false and now % 60 < 10 then hw.temp = find_temp() end
    if t.fs then
        hw.fs = {}
        for i, m in ipairs(t.fs) do hw.fs[i] = { mnt = m } end
    else
        hw.fs = filesystems()
    end
    hw.bat = t.battery and 'TEST' or batteries()
end

------------------------------------------------- slow values in background ----

local runtime = os.getenv('XDG_RUNTIME_DIR') or '/tmp'
local slow = {}

-- Runs cmd in the background every `every` seconds, its output is read later
local function background(name, cmd, every, now, key)
    local s = slow[name]
    if not s then
        s = { next = 0, file = runtime .. '/conky-grapes-' .. name }
        slow[name] = s
    end
    -- when key changes (another network), the old answer is dropped and
    -- the command runs again at once
    if key ~= s.key then
        if s.key ~= nil then os.remove(s.file) end
        s.key, s.next = key, 0
    end
    if now >= s.next then
        s.next = now + every
        os.execute('(' .. cmd .. ') > ' .. s.file .. '.tmp 2>/dev/null && mv ' .. s.file .. '.tmp ' .. s.file .. ' &')
    end
    local f = io.open(s.file)
    if not f then return nil end
    local v = f:read('*a')
    f:close()
    return trim(v)
end

------------------------------------------------------------- sections ----

local function cpu_temp()
    if S.test and S.test.temp then return S.test.temp end
    if not hw.temp then return nil end
    local v = tonumber(read_line(hw.temp))
    if not v then hw.temp = nil return nil end
    return math.floor(v / 1000 + 0.5)
end

-- Layout: the grape of sample1.jpeg. Every position below is absolute on the
-- BASE_W x BASE_H canvas; rings open towards the texts that sit inside them.
local L = {
    cpu = { x = 165, y = 120 },
    mem = { x = 318, y = 249 },
    fs = { x = 182, y = 292 },
    net = { x = 288, y = 383 },
    io = { x = 330, y = 110 },
    bat = { x = 268, y = 508 },
    clock = { x = 198, y = 450 },
}

-- Original style: one ring per thread (at most rings_max), from outside in.
-- One text line per ring, so a ring is at most one line (11 px) wide.
local function cpu_ring_radius(k, count)
    local step = math.min(11, 66 / count)
    return 90 - (k - 0.5) * step, step
end

function draw_cpu_rings(cr, cx, cy, loads)
    local count = math.min(#loads, S.rings_max)
    local _, step = cpu_ring_radius(1, count)
    local th = step - 1.5
    local alpha = 0.8
    for k = 1, count do
        local r = cpu_ring_radius(k, count)
        ring(cr, cx, cy, r, th, 0, 240, loads[k] / 100, S.rings, alpha)
        alpha = alpha - 0.4 / count
    end
end

-- Many threads: one segment per thread on an arc, groups separated by a gap
function draw_cpu_segments(cr, cx, cy, loads)
    local n = #loads
    local a0, a1, gap_group, gap = 0, 240, 6, 1.2
    local groups = hw.groups
    local span = a1 - a0 - gap_group * (#groups - 1) - gap * (n - #groups)
    local seg = span / n
    local r_in, r_out = 70, 90
    local a, i = a0, 0
    for _, count in ipairs(groups) do
        for _ = 1, count do
            i = i + 1
            local load = loads[i]
            local s = math.rad(a) - math.pi / 2
            local e = math.rad(a + seg) - math.pi / 2
            cairo_set_line_width(cr, r_out - r_in)
            cairo_new_path(cr)
            cairo_arc(cr, cx, cy, (r_in + r_out) / 2, s, e)
            cairo_set_source_rgba(cr, rgba(S.ring_bg, 0.7 * S.ring_bg_alpha))
            cairo_stroke(cr)
            -- load grows outwards from the inner edge
            local h = (r_out - r_in) * math.min(1, load / 100)
            if h > 0.5 then
                cairo_set_line_width(cr, h)
                cairo_new_path(cr)
                cairo_arc(cr, cx, cy, r_in + h / 2, s, e)
                cairo_set_source_rgba(cr, rgba(S.rings, 0.9))
                cairo_stroke(cr)
            end
            a = a + seg + gap
        end
        a = a - gap + gap_group
        if i < n then
            -- a small plus in the gap between two groups (P+E), turned with
            -- the ring
            local m = math.rad(a - gap_group / 2)
            local px, py = cx + 80 * math.sin(m), cy - 80 * math.cos(m)
            local tx, ty = math.cos(m), math.sin(m)    -- along the ring
            local rx, ry = math.sin(m), -math.cos(m)   -- outwards
            local h = 2.6
            cairo_set_line_width(cr, 1.3)
            cairo_set_source_rgba(cr, rgba(S.text, 0.9))
            cairo_new_path(cr)
            cairo_move_to(cr, px - h * tx, py - h * ty)
            cairo_line_to(cr, px + h * tx, py + h * ty)
            cairo_move_to(cr, px - h * rx, py - h * ry)
            cairo_line_to(cr, px + h * rx, py + h * ry)
            cairo_stroke(cr)
        end
    end

end

-- CPU load in percent with decimals, from /proc/stat between two calls
-- (conky gives whole numbers only): [0] all threads, [1] the first thread
-- (conky's cpu1, the kernel's cpu0) and so on; empty on the first call
local cpu_prev, cpu_pct = {}, {}
local function cpu_busy()
    local f = io.open('/proc/stat')
    if not f then return cpu_pct end
    for line in f:lines() do
        local id, rest = line:match('^cpu(%d*)%s+(.*)$')
        if not id then break end
        local k = id == '' and 0 or tonumber(id) + 1
        local v = {}
        for x in rest:gmatch('%d+') do v[#v + 1] = tonumber(x) end
        -- user nice system idle iowait irq softirq steal (guest is in user)
        local idle = (v[4] or 0) + (v[5] or 0)
        local all = 0
        for j = 1, math.min(#v, 8) do all = all + v[j] end
        -- conky may draw more than once per update: keep the last value
        -- until at least a quarter second has passed
        local p = cpu_prev[k]
        local per = k == 0 and math.max(1, hw.threads or 1) or 1
        if not p then
            cpu_prev[k] = { all = all, idle = idle }
        elseif all - p.all >= 25 * per then
            cpu_pct[k] = 100 * (1 - (idle - p.idle) / (all - p.all))
            p.all, p.idle = all, idle
        end
    end
    f:close()
    return cpu_pct
end

local function draw_cpu(cr)
    local cx, cy = L.cpu.x, L.cpu.y
    local total = num(parse('${cpu cpu0}'))
    local pct = cpu_busy()
    local cpu_precise = pct[0]
    local temp = cpu_temp()
    local n = hw.threads
    local load1 = num(parse('${loadavg 1}'))

    -- temperature: thin outer ring
    ring(cr, cx, cy, 96, 3, 0, 240, temp and temp / 110 or 0,
        temp and level_colour(temp, S.temp_warn, S.temp_crit) or S.rings, 0.5)

    local rings_style = S.cpu_style == 'rings'
        or (S.cpu_style ~= 'segments' and n <= S.rings_max)
    local loads = {}
    for k = 1, n do
        if S.test and S.test.threads then
            loads[k] = ((k * 37 + os.time() * 7) % 100)
        else
            loads[k] = pct[k] or num(parse('${cpu cpu' .. k .. '}'))
        end
    end
    if rings_style then
        draw_cpu_rings(cr, cx, cy, loads)
    else
        draw_cpu_segments(cr, cx, cy, loads)
    end

    if not rings_style then
        -- total load and load average inside the segments
        ring(cr, cx, cy, 60, 13, 0, 240, total / 100, S.rings, 0.8)
        ring(cr, cx, cy, 48, 8, 0, 240, load1 / n, S.rings, 0.6)
    end

    -- texts in the open sector (upper left)
    local x2 = cx - 13
    -- each line centred on the top end of its ring
    local y = mid(cr, cy - 96, 10)
    text(cr, x2 - 48, y, string.format('%s GHz', trim(parse('${freq_g}'))), 10, S.text, 'r')
    text(cr, x2, y, temp and (temp .. ' °C') or '– °C', 10, S.text, 'r')
    if rings_style then
        -- like the original: one line per ring
        -- values with two decimals, the decimal signs in one column
        local count = math.min(n, S.rings_max)
        local xdot = x2 - width(cr, ',00 %')
        for k = 1, count do
            y = mid(cr, cy - cpu_ring_radius(k, count), 10)
            text(cr, x2 - 48, y, 'CPU ' .. k, 10, S.text, 'r')
            text_dot(cr, xdot, y, string.format('%.2f %%', loads[k]))
        end
    else
        local groups = hw.groups
        text(cr, x2, mid(cr, cy - 80, 10), #groups == 2
            and string.format('%d threads  %dP+%dE', n, groups[1], groups[2])
            or string.format('%d threads', n), 10, S.text, 'r')
        -- both values with two decimals, the decimal signs in one column,
        -- the labels right-aligned before room for three digits
        local xdot = x2 - width(cr, ',00 %')
        local xl = xdot - width(cr, '000') - width(cr, '  ')
        local yc, yl = mid(cr, cy - 60, 10), mid(cr, cy - 48, 10)
        text(cr, xl, yc, 'CPU', 10, S.text, 'r')
        text_dot(cr, xdot, yc, string.format('%.2f %%', cpu_precise or total))
        text(cr, xl, yl, 'load', 10, S.text, 'r')
        text_dot(cr, xdot, yl, string.format('%.2f', load1))
    end
    -- top processes: names on the left as before, values centred on the
    -- ring centre in both directions (middle line at cy, value centred at cx)
    for k = 1, 3 do
        local y = mid(cr, cy + (k - 2) * 11)
        text(cr, 12, y, fit(cr, parse('${top name ' .. k .. '}'), cx - 12 - 18 - 6), 10)
        -- decimal points in one column, placed so that a value like 0.00
        -- is centred on cx; the '%' hangs to the right
        local xdot = cx - width(cr, '0.00') / 2 + width(cr, '0')
        text_dot(cr, xdot, y, trim(parse('${top cpu ' .. k .. '}')) .. ' %')
    end
    title(cr, 42, cy + 37, 'CPU')
end

-- Bytes as 1,24GiB (always two decimals, the decimal sign of the language)
local function human_bytes(b)
    -- from KiB up (0,00 KiB, not 0,00 B), so all units are three letters
    local units = {'KiB', 'MiB', 'GiB', 'TiB', 'PiB'}
    local i = 1
    -- the next unit from 1000 on, so there are never more than three digits
    b = b / 1024
    while b >= 999.995 and i < #units do b, i = b / 1024, i + 1 end
    return string.format('%.2f %s', b, units[i])
end

-- Bytes sent (up) or received (down) on iface since boot
local function read_total(iface, d)
    local f = io.open('/sys/class/net/' .. iface .. '/statistics/' .. (d == 'up' and 'tx' or 'rx') .. '_bytes')
    if not f then return nil end
    local n = tonumber(f:read('*l'))
    f:close()
    return n
end

-- A total with two decimals: bytes as a number, or a string like '18.7GiB'
local function two_decimals(v)
    if type(v) == 'number' then return human_bytes(v) end
    if not v then return '–' end
    local n, unit = tostring(v):match('^%s*([%d.,]+)%s*(%a*)')
    local f = { B = 0, KiB = 1, MiB = 2, GiB = 3, TiB = 4, PiB = 5 }
    if not n or not f[unit] then return v end
    return human_bytes(num(n) * 1024 ^ f[unit])
end

-- Amounts like 84,30 GiB, right-aligned at x2 and separated by ' / ': the
-- decimal signs of each column in one line from row to row, the units in a
-- column of their own (GiB below MiB); every amount takes at least digits
-- (default 3) places before the decimal sign; returns the left edge
local function amounts(cr, x2, y, list, digits)
    local uw, fw, gap = 0, width(cr, ',00'), width(cr, ' ')
    for _, u in ipairs({'KiB', 'MiB', 'GiB', 'TiB'}) do uw = math.max(uw, width(cr, u)) end
    local reserve = width(cr, string.rep('0', digits or 3))
    local x = x2
    for i = #list, 1, -1 do
        local n, u = tostring(list[i]):match('^([%d.,]+)%s*(%a*)$')
        if n then
            local xu = x - uw
            local xd = xu - gap - fw
            text(cr, xu, y, u, 10)
            text_dot(cr, xd, y, n)
            x = xd - math.max(reserve, width(cr, n:match('^%d*')))
        else
            text(cr, x, y, list[i], 10, S.text, 'r')
            x = x - width(cr, list[i])
        end
        if i > 1 then
            text(cr, x, y, ' / ', 10, S.text, 'r')
            x = x - width(cr, ' / ')
        end
    end
    return x
end

-- Places before the decimal sign of the widest amount in a list of lists
local function int_digits(rows)
    local d = 1
    for _, r in ipairs(rows) do
        for _, v in ipairs(r) do d = math.max(d, #(tostring(v):match('^(%d*)') or '')) end
    end
    return d
end

local function draw_memory(cr)
    local cx, cy = L.mem.x, L.mem.y
    local t = S.test or {}
    local ram = t.ram or num(parse('${memperc}'))
    local swap = t.swap or num(parse('${swapperc}'))
    ring(cr, cx, cy, 62, 15, 180, 420, ram / 100, level_colour(ram, S.ram_warn, S.ram_crit), 0.8)
    ring(cr, cx, cy, 47, 12, 180, 420, swap / 100, level_colour(swap, S.swap_warn, S.swap_crit), 0.6)
    title_at_end(cr, cx, cy, 62, 15, 420, 'MEMORY')
    local x2 = cx + 155   -- own text area: names, SWAP / RAM values up to 000,00 MiB / 000,00 GiB
    for k = 1, 3 do
        row_dot(cr, cx - 14, x2, cy - 17 + k * 11, parse('${top_mem name ' .. k .. '}'),
            trim(parse('${top_mem mem ' .. k .. '}')) .. ' %', 44)
    end
    -- always two decimals, from /proc/meminfo (used = total - available, as conky)
    local mi = {}
    local f = io.open('/proc/meminfo')
    if f then
        for k, v in f:read('*a'):gmatch('(%w+):%s+(%d+)') do mi[k] = tonumber(v) * 1024 end
        f:close()
    end
    local function pair(used, total, a, b)
        if used and total then return { human_bytes(used), human_bytes(total) } end
        return { two_decimals(trim(parse('${' .. a .. '}'))), two_decimals(trim(parse('${' .. b .. '}'))) }
    end
    local swap_v = pair(mi.SwapTotal and mi.SwapFree and mi.SwapTotal - mi.SwapFree, mi.SwapTotal, 'swap', 'swapmax')
    local ram_v = pair(mi.MemTotal and mi.MemAvailable and mi.MemTotal - mi.MemAvailable, mi.MemTotal, 'mem', 'memmax')
    local dg = int_digits({ swap_v, ram_v })
    text(cr, cx + 10, mid(cr, cy + 47), 'SWAP', 10)
    amounts(cr, x2, mid(cr, cy + 47), swap_v, dg)
    text(cr, cx + 10, mid(cr, cy + 62), 'RAM', 10)
    amounts(cr, x2, mid(cr, cy + 62), ram_v, dg)
end

-- Used and total bytes of the shown mounts, from df every 10 s in the
-- background (only these mounts, so a hanging network mount elsewhere
-- does not matter); nil until the first answer
local function df_values(now)
    -- one df per mount, one line each in the order of hw.fs (df leaves out
    -- a second path on the same filesystem when asked for several at once)
    local cmds = {}
    for _, fs in ipairs(hw.fs) do
        local q = "'" .. fs.mnt:gsub("'", "'\\''") .. "'"
        cmds[#cmds + 1] = 'df -B1 --output=used,size -- ' .. q .. " | tail -n 1 | grep . || echo '- -'"
    end
    -- the file name depends on the mounts, so instances with other mounts
    -- do not share it
    local cmd, h = table.concat(cmds, '; '), 0
    for i = 1, #cmd do h = (h * 31 + cmd:byte(i)) % 1000003 end
    local out = background('df-' .. h, cmd, 10, now)
    if not out then return nil end
    local v, k = {}, 0
    for line in out:gmatch('[^\n]+') do
        k = k + 1
        local used, size = line:match('^%s*(%d+)%s+(%d+)')
        if hw.fs[k] and used then v[hw.fs[k].mnt] = { tonumber(used), tonumber(size) } end
    end
    return v
end

local function draw_filesystems(cr)
    -- one ring per partition from outside in, one text line (11 px) per ring,
    -- each line at the top end of its ring
    local cx, cy = L.fs.x, L.fs.y
    local rows = {}
    local df = df_values(os.time()) or {}
    for k, fs in ipairs(hw.fs) do
        local r = 64.5 - (k - 0.5) * 12.5
        local used = num(parse('${fs_used_perc ' .. fs.mnt .. '}'))
        ring(cr, cx, cy, r, 11, 0, 240, used / 100,
            level_colour(used, S.disk_warn, S.disk_crit), 0.8 - (k - 1) * 0.15)
        -- removable and extra drives by their name: /media/<user>/Data -> Data
        local name = fs.mnt:match('^/run/media/[^/]+/(.+)$') or fs.mnt:match('^/media/[^/]+/(.+)$')
            or fs.mnt:match('^/mnt/(.+)$') or fs.mnt
        -- always two decimals: exact bytes from df, conky's rounded values until then
        local d = df[fs.mnt]
        local value = d and { human_bytes(d[1]), human_bytes(d[2]) }
            or { two_decimals(trim(parse('${fs_used ' .. fs.mnt .. '}'))),
                 two_decimals(trim(parse('${fs_size ' .. fs.mnt .. '}'))) }
        rows[k] = { y = mid(cr, cy - r), name = name, value = value }
    end
    -- names right-aligned before the value column, long ones reach left
    -- into the margin of the widget, long paths lose their middle levels
    local x2 = cx - 9
    local xl = x2
    local vals = {}
    for k, rw in ipairs(rows) do vals[k] = rw.value end
    local dg = int_digits(vals)
    for _, rw in ipairs(rows) do xl = math.min(xl, amounts(cr, x2, rw.y, rw.value, dg)) end
    local xn = xl - 6   -- the gap of the other rows
    for _, rw in ipairs(rows) do
        text(cr, xn, rw.y, short_path(cr, rw.name, xn - (2 - PAD_L)), 10, S.text, 'r')
    end
    title(cr, cx - 147, cy + 7, 'FILESYSTEM')
end

-- Scale of a network ring (KiB/s for a full ring): fixed with net_max_kib,
-- else the highest rate seen, sinking with a half-life, at least net_min_kib;
-- each direction on its own, started anew when the interface changes
local peaks = {}
local function net_scale(dir, rate, iface, now, min_kib)
    if S.test and S.test.net_values and dir:match('^[ud]') then
        local tv = S.test.net_values
        if tv['max_' .. dir] or tv.max then return tv['max_' .. dir] or tv.max end
    end
    if S.test and S.test.io and dir == 'io' and S.test.io.max then return S.test.io.max end
    if S.net_max_kib and dir:match('^[ud]') then return S.net_max_kib end
    local p = peaks[dir]
    if not p or p.iface ~= iface then
        p = { iface = iface, value = 0, time = now }
        peaks[dir] = p
    end
    local dt = math.max(0, now - p.time)
    p.value = math.max(rate, p.value * 0.5 ^ (dt / S.net_half_life))
    p.time = now
    return math.max(p.value, min_kib or S.net_min_kib)
end

-- Short peak of a direction (half-life 20 s), for the peak mark
local short = {}
local function net_peak(dir, rate, now)
    if S.test and S.test.net_values and S.test.net_values['peak_' .. dir] then
        return S.test.net_values['peak_' .. dir]
    end
    if S.test and S.test.io and S.test.io['peak_' .. dir] then return S.test.io['peak_' .. dir] end
    local p = short[dir] or { value = 0, time = now }
    p.value = math.max(rate, p.value * 0.5 ^ (math.max(0, now - p.time) / S.net_peak_half_life))
    p.time = now
    short[dir] = p
    return p.value
end

-- KiB/s as a short number: 980K, 11.2M (decimal sign of the language)
local function short_rate(kib)
    -- at most four characters: 548K, 5.3M, 13M, 113M, 1.2G
    if kib >= 999.5 * 1024 then return string.format('%.1fG', kib / 1024 / 1024) end
    if kib >= 9.95 * 1024 then return string.format('%.0fM', kib / 1024) end
    if kib >= 999.5 then return string.format('%.1fM', kib / 1024) end
    return string.format('%.0fK', kib)
end

-- Radial line across a ring at fraction f of its arc
local function ring_tick(cr, cx, cy, r, th, a0, a1, f, colour, alpha, lw)
    local a = math.rad(a0 + f * (a1 - a0))
    local sx, sy = math.sin(a), -math.cos(a)
    cairo_set_line_width(cr, lw or 1.5)
    cairo_new_path(cr)
    cairo_move_to(cr, cx + (r - th / 2) * sx, cy + (r - th / 2) * sy)
    cairo_line_to(cr, cx + (r + th / 2) * sx, cy + (r + th / 2) * sy)
    cairo_set_source_rgba(cr, rgba(colour, alpha or 1))
    cairo_stroke(cr)
end

-- Text along a ring (centre line radius r), right after the angle a
-- (degrees, 0 = top, clockwise), past the end of the arc a0..a1 if need
-- be (there in the colour outside, as the ring no longer lies below the
-- letters); upright to read also on the lower half of the ring
local function arc_text(cr, cx, cy, r, a, a0, a1, s, size, colour, outside)
    cairo_select_font_face(cr, S.font_text, CAIRO_FONT_SLANT_NORMAL, CAIRO_FONT_WEIGHT_NORMAL)
    cairo_set_font_size(cr, size)
    if not ext then ext = cairo_text_extents_t:create() end
    local chars, widths, total = {}, {}, 0
    for ch in s:gmatch('[%z\1-\127\194-\244][\128-\191]*') do
        cairo_text_extents(cr, ch, ext)
        chars[#chars + 1], widths[#widths + 1] = ch, ext.x_advance
        total = total + ext.x_advance
    end
    local gap, span = math.deg(3 / r), math.deg(total / r)
    local from = a + gap   -- always after the mark, past the end if need be
    local m = (from + span / 2) % 360
    local flip = m > 90 and m < 270
    -- flipped: read left to right against the clock, baseline outside
    local rb = flip and r + size * 0.35 or r - size * 0.35
    local ang = flip and from + span or from
    for i, ch in ipairs(chars) do
        local da = math.deg(widths[i] / rb)
        local c = flip and ang - da / 2 or ang + da / 2
        cairo_set_source_rgba(cr, rgba((c > a1 and outside) or colour, 1))
        local rad = math.rad(c)
        cairo_save(cr)
        cairo_translate(cr, cx + rb * math.sin(rad), cy - rb * math.cos(rad))
        cairo_rotate(cr, rad + (flip and math.pi or 0))
        cairo_move_to(cr, -widths[i] / 2, 0)
        cairo_show_text(cr, ch)
        cairo_restore(cr)
        ang = flip and ang - da or ang + da
    end
end

-- First global IPv6 address of iface (not link-local, not fc00::/7), written
-- short (2001:db8:1f0a::1); nil if there is none
local function ipv6_global(iface)
    local f = io.open('/proc/net/if_inet6')
    if not f then return nil end
    local found
    for line in f:lines() do
        local hex, scope, name = line:match('^(%x+)%s+%x+%s+%x+%s+(%x+)%s+%x+%s+(%S+)')
        if name == iface and scope == '00' and not hex:match('^f[cd]') then
            found = hex
            break
        end
    end
    f:close()
    if not found then return nil end
    local g = {}
    for k = 0, 7 do g[#g + 1] = string.format('%x', tonumber(found:sub(k * 4 + 1, k * 4 + 4), 16)) end
    -- the longest run of zero groups becomes '::'
    local best, len, i = nil, 1, 1
    while i <= 8 do
        if g[i] == '0' then
            local j = i
            while j < 8 and g[j + 1] == '0' do j = j + 1 end
            if j - i + 1 > len then best, len = i, j - i + 1 end
            i = j + 1
        else
            i = i + 1
        end
    end
    if not best then return table.concat(g, ':') end
    return table.concat(g, ':', 1, best - 1) .. '::' .. table.concat(g, ':', best + len)
end

-- The IPv4 address NetworkManager could not set on iface because another
-- device has it, and the MAC address of that device, else nil. It repeats the warning in the journal every 30 s,
-- so only the last 45 s count. Without NetworkManager or without the right to
-- read the journal there is no answer
local function ip_conflict(iface, now)
    if not slow.conflict then os.remove(runtime .. '/conky-grapes-conflict') end
    local out = background('conflict',
        "journalctl -u NetworkManager --since=-45s -o cat --no-pager | sed -n '/already in use/p'", 5, now, iface)
    local ip, mac
    for line in (out or ''):gmatch('[^\n]+') do
        if line:find('(' .. iface .. ')', 1, true) then
            local a, m = line:match('IP address (%d+%.%d+%.%d+%.%d+) cannot be configured.- by host ([%x:]+)')
            if a then ip, mac = a, m end
        end
    end
    return ip, mac
end

-- An IPv6 address fitted into width w: groups from the middle left out
-- (2001:db8:1f0a:…:fe8a:14c7)
local function short_ipv6(cr, a, w)
    if width(cr, a) <= w then return a end
    local g = {}
    for x in a:gmatch('[^:]+') do g[#g + 1] = x end
    for keep = #g - 1, 2, -1 do
        local head = math.ceil(keep / 2)
        local t = table.concat(g, ':', 1, head) .. ':…:' .. table.concat(g, ':', #g - (keep - head) + 1)
        if width(cr, t) <= w then return t end
    end
    return fit(cr, a, w)
end

-- The way out from the hops of tracepath or traceroute (or a test value:
-- 'dslite', 'cgnat' or a number): 'DS-Lite' or 'CGNAT' if the public IPv4
-- address is shared by the provider, else nil and the number of NAT levels
-- (private hops before the first public one); nil, nil if unknown
local function nat_kind(out)
    if out == 'dslite' then return 'DS-Lite' end
    if out == 'cgnat' then return 'CGNAT' end
    if type(out) == 'number' then return nil, out end
    if not out or out == '' then return nil, nil end
    local hops, seen = {}, {}
    for line in out:gmatch('[^\n]+') do
        local n, a, b, c, d = line:match('^%s*(%d+)%??:?%s+(%d+)%.(%d+)%.(%d+)%.(%d+)')
        n = tonumber(n)
        if n and not seen[n] then
            seen[n] = true
            hops[#hops + 1] = { n, tonumber(a), tonumber(b), tonumber(c), tonumber(d) }
        end
    end
    table.sort(hops, function(x, y) return x[1] < y[1] end)
    local levels = 0
    for _, h in ipairs(hops) do
        local a, b, c = h[2], h[3], h[4]
        if a == 192 and b == 0 and c == 0 then return 'DS-Lite' end
        if a == 100 and b >= 64 and b <= 127 then return 'CGNAT' end
        if a == 10 or (a == 172 and b >= 16 and b <= 31) or (a == 192 and b == 168) then
            levels = levels + 1
        else
            return nil, levels   -- the first public hop
        end
    end
    return nil, nil
end

local function draw_network(cr, now)
    -- interface below the title, then the addresses, then Up and Down at the
    -- start of their rings
    local cx, cy = L.net.x, L.net.y
    local iface = hw.iface
    local down, up = 0, 0
    if iface then
        down = num(parse('${downspeedf ' .. iface .. '}'))
        up = num(parse('${upspeedf ' .. iface .. '}'))
    end
    -- test values for an interface this machine does not have
    local tv = S.test and S.test.net_values
    if iface and tv then
        down, up = tv.downf or 0, tv.upf or 0
    end
    local r_down, w_down, r_up, w_up = 51, 15, 36, 10
    local max_down, max_up = net_scale('down', down, iface, now), net_scale('up', up, iface, now)
    ring(cr, cx, cy, r_down, w_down, 180, 420, down / max_down, S.rings, 0.8)
    ring(cr, cx, cy, r_up, w_up, 180, 420, up / max_up, S.rings, 0.6)
    -- one pixel further out: the peak mark sits at the end of the ring
    title_at_end(cr, cx, cy, r_down, w_down, 420, 'NETWORK', 8)
    -- a white mark at the peak of the last seconds on each ring, its value
    -- along the ring right after it (past the end of the ring if need be)
    if iface then
        for _, d in ipairs({{down, max_down, r_down, w_down, 'down', 8}, {up, max_up, r_up, w_up, 'up', 7}}) do
            local pk = net_peak(d[5], d[1], now)
            local f = math.min(1, pk / d[2])
            ring_tick(cr, cx, cy, d[3], d[4], 180, 420, f, 0xffffff, 0.9, 2)
            if pk >= 1 then
                arc_text(cr, cx, cy, d[3], 180 + f * 240, 180, 420, short_rate(pk), d[6], 0xffffff, S.text)
            end
        end
    end
    local x1, x2 = cx + 7, cx + 163   -- own text area: Public IP + 112 px values
    -- below the title the kind of connection, the interface and the WiFi
    -- network name (on two lines if it is long), right of the peak values
    -- past the end of the rings; Up and Down at their rings; the addresses
    -- below them. Every line has its place, nothing moves when one is empty
    local y_line, y_line2 = mid(cr, cy + 11), mid(cr, cy + 22)
    local y_state, y_if = mid(cr, cy - 12.5), mid(cr, cy - 1)
    local xt = cx + (r_down + w_down / 2) * math.sin(math.rad(60)) + 8   -- left edge of NETWORK
    local y_ip = { mid(cr, cy + 66), mid(cr, cy + 77), mid(cr, cy + 88), mid(cr, cy + 99) }
    -- the same rows in every case, only the content changes
    local ip_local = '–'
    local rate = { up = '–', down = '–' }
    local total = { up = '', down = '' }
    if not iface then
        text(cr, xt, y_state, 'offline', 10)
    else
        local kind = hw.vpn and 'VPN' or hw.wifi and 'WiFi' or iface:match('^ww') and 'Mobile' or 'Ethernet'
        text(cr, xt, y_state, kind, 10)
        local xi = xt + 12
        -- three small boxes joined by lines: a network
        local x, y = xt, cy - 1
        cairo_set_source_rgba(cr, rgba(S.text, 1))
        cairo_rectangle(cr, x + 2.5, y - 4, 4, 3)
        cairo_rectangle(cr, x, y + 1, 4, 3)
        cairo_rectangle(cr, x + 5, y + 1, 4, 3)
        cairo_rectangle(cr, x + 4.1, y - 1, 0.8, 1.2)
        cairo_rectangle(cr, x + 1.6, y - 0.4, 5.8, 0.8)
        cairo_rectangle(cr, x + 1.6, y, 0.8, 1)
        cairo_rectangle(cr, x + 6.6, y, 0.8, 1)
        cairo_fill(cr)
        text(cr, xi, y_if, fit(cr, iface, x2 - xi), 10)
        if hw.wifi then
            local essid = S.test and S.test.essid or trim(parse('${wireless_essid ' .. iface .. '}'))
            if essid == 'off/any' then essid = 'not connected' end   -- conky's word for it
            if essid ~= '' then
                -- the WiFi fan before the network name
                local x, y = xt + 4.5, cy + 14
                cairo_set_source_rgba(cr, rgba(S.text, 1))
                cairo_new_path(cr)
                cairo_arc(cr, x, y, 1.1, 0, 2 * math.pi)
                cairo_fill(cr)
                cairo_set_line_width(cr, 1.1)
                for _, ra in ipairs({3.4, 6}) do
                    cairo_new_path(cr)
                    cairo_arc(cr, x, y, ra, math.rad(-135), math.rad(-45))
                    cairo_stroke(cr)
                end
            end
            local l = wrap2(cr, essid, x2 - xi, 11, x2 - x1)
            text(cr, xi, y_line, l[1], 10)
            if l[2] then
                -- a small return arrow after the first part: the name goes on
                local x, y = xi + width(cr, l[1]) + 4, cy + 12.5
                cairo_new_path(cr)
                cairo_move_to(cr, x + 6, y - 4.5)
                cairo_line_to(cr, x + 6, y)
                cairo_line_to(cr, x, y)
                cairo_move_to(cr, x + 2, y - 2)
                cairo_line_to(cr, x, y)
                cairo_line_to(cr, x + 2, y + 2)
                cairo_set_line_width(cr, 0.9)
                cairo_set_source_rgba(cr, rgba(S.text, 0.6))
                cairo_stroke(cr)
                -- the rest centred below the first part, further left only if
                -- it would pass the right edge
                local wr = width(cr, l[2])
                text(cr, math.max(x1, math.min(xi + (width(cr, l[1]) - wr) / 2, x2 - wr)), y_line2, l[2], 10)
            end
        end
        ip_local = tv and tv.addr or trim(parse('${addr ' .. iface .. '}'))
        -- conky says 'No Address' while the interface has no IPv4 address
        if not ip_local:match('^%d+%.%d+%.%d+%.%d+$') then ip_local = '–' end
        for _, d in ipairs({'up', 'down'}) do
            -- always two decimals (0,00KiB), from the rate in KiB/s
            local k = d == 'up' and up or down
            rate[d] = human_bytes(k * 1024)
            total[d] = two_decimals(tv and tv['total_' .. d] or read_total(iface, d))
        end
    end
    -- IPv4 and IPv6 start on the line of Up and Down, Local and Public
    -- stand out to the left of it, the addresses in one column after them
    local xl = x1
    local rows = {}   -- { y, prefix, label, value, small number, colour }
    rows[1] = { y_ip[1], 'Local', 'IPv4', ip_local }
    -- no address although there is a connection: another device may have it
    local used, mac
    if iface and ip_local == '–' then
        if tv then
            used, mac = (tv.conflict or {})[1], (tv.conflict or {})[2]
        else
            used, mac = ip_conflict(iface, now)
        end
    else
        slow.conflict = nil
    end
    if S.public_ip then
        -- nothing is asked before there is a local IPv4 address
        local ask = iface and ip_local ~= '–'
        -- asked again at once on another interface or local address; a
        -- failed query leaves an empty answer ('–'), never an old address
        local ip = ask and (tv and tv.public or background('ip',
            "wget -q -T 10 -t 2 -O - http://checkip.dyndns.org | sed -e 's/[^0-9.]//g'",
            3600, now, iface .. ' ' .. ip_local))
        -- the way out: DS-Lite or carrier NAT instead of an address that
        -- cannot be reached from outside, a small number for NAT levels
        local kind, levels
        if tv and tv.nat then
            kind, levels = nat_kind(tv.nat)
        elseif ask then
            kind, levels = nat_kind(background('nat',
                'timeout 25 tracepath -n -m 6 1.1.1.1 2>/dev/null'
                .. ' || timeout 25 traceroute -n -m 6 -q 1 -w 2 1.1.1.1 2>/dev/null',
                3600, now, iface .. ' ' .. ip_local))
        end
        local v = kind or ((ip and ip ~= '') and ip or '–')
        rows[#rows + 1] = { y_ip[2], 'Public', 'IPv4', v,
            not kind and v ~= '–' and levels and levels >= 2 and tostring(levels) or nil }
    end
    -- IPv6: on one line if it fits, else split after the network part (the
    -- first four groups) onto two lines, nothing left out
    local ip6 = iface and (tv and tv.addr6 or ipv6_global(iface)) or nil
    local xv = xl + width(cr, 'IPv4') + 2.5 * width(cr, ' ')
    if used then
        -- in place of the public address, which is unknown then; the last
        -- word goes to the second line if the first one is too long
        local l1, l2 = used .. ' already in use', mac and 'by ' .. mac or ''
        if width(cr, l1) > x2 - xv + 2 then
            l1, l2 = used .. ' already in', trim('use ' .. l2)
        end
        rows[1] = { y_ip[1], 'Fixed', 'IPv4', l1, nil, S.warn }
        rows[2] = { y_ip[2], nil, nil, l2, nil, S.warn }
    end
    if ip6 and width(cr, ip6) > x2 - xv then
        local pos = 0
        for _ = 1, 4 do pos = ip6:find(':', pos + 1, true) or pos end
        rows[#rows + 1] = { y_ip[3], nil, 'IPv6', ip6:sub(1, pos) }
        rows[#rows + 1] = { y_ip[4], nil, nil, ip6:sub(pos + 1) }
    else
        rows[#rows + 1] = { y_ip[3], nil, 'IPv6', ip6 or '–' }
    end
    for _, r in ipairs(rows) do
        if r[2] then text(cr, xl - width(cr, ' '), r[1], r[2], 10, r[6], 'r') end
        if r[3] then text(cr, xl, r[1], r[3], 10, r[6]) end
        -- what is still too wide loses middle groups
        local v = r[3] == 'IPv6' and short_ipv6(cr, r[4], x2 - xv) or r[4]
        text(cr, xv, r[1], v, 10, r[6])
        if r[5] then text(cr, xv + width(cr, v) + 1, r[1] - 3, r[5], 7) end
    end
    -- Up and Down: the current rate right after the label (decimal points
    -- in one column), the total since boot at the right edge with a sum sign
    local xdot = x1 + width(cr, 'Down') + 8 + width(cr, '000')
    for _, d in ipairs({{'up', 'Up', r_up}, {'down', 'Down', r_down}}) do
        local y = mid(cr, cy + d[3])
        text(cr, x1, y, d[2], 10)
        text_dot(cr, xdot, y, rate[d[1]])
        if total[d[1]] ~= '' then
            -- the sum sign a little larger, centred on the line, before the total
            -- the sum sign one space before the number
            local xs = amounts(cr, x2, y, { total[d[1]] }, 1) - width(cr, ' ')
            text(cr, xs, mid(cr, cy + d[3], 12), '∑', 12, S.text, 'r')
        end
    end
end

-- Bytes in a string of conky like '12.3KiB' or '0B'
local function bytes_of(v)
    local n, unit = tostring(v or ''):match('^%s*([%d.,]+)%s*(%a*)')
    local f = { B = 0, KiB = 1, MiB = 2, GiB = 3, TiB = 4 }
    if not n or not f[unit] then return 0 end
    return num(n) * 1024 ^ f[unit]
end

local function draw_io(cr, now)
    -- like the original: rings start at the bottom, one process at the start
    -- of each ring, disk read/write inside the rings; each process with its
    -- read + write rate, the rings full at the highest rate of the last while
    -- (as the network), a peak mark with its value on each ring
    local cx, cy = L.io.x, L.io.y
    local radii, widths = {55, 42, 30}, {12, 11, 10}
    local x2 = cx + 150   -- own text area: 16-char name and 000,00 MiB
    -- one decimal sign column for the whole block, wide enough for ',00 MiB'
    local xdot = x2 - width(cr, ',00 MiB')
    -- no process does more than the disks together: when a process reaps a
    -- child, the kernel adds the child's whole IO to it at once, which
    -- would show as a jump to many GiB/s
    local disk_kib = (bytes_of(trim(parse('${diskio_read}'))) + bytes_of(trim(parse('${diskio_write}')))) / 1024
    local procs = {}
    for k = 1, 3 do
        local t = S.test and S.test.io and S.test.io[k]
        if t then
            procs[k] = { name = t[1], kib = (t[2] or 0) + (t[3] or 0) }
        else
            procs[k] = { name = trim(parse('${top_io name ' .. k .. '}')),
                kib = math.min(disk_kib, (bytes_of(trim(parse('${top_io io_read ' .. k .. '}')))
                    + bytes_of(trim(parse('${top_io io_write ' .. k .. '}')))) / 1024) }
        end
    end
    local scale = net_scale('io', procs[1].kib, 'disk', now, 1024)
    for k = 1, 3 do
        local r, w, p = radii[k], widths[k], procs[k]
        ring(cr, cx, cy, r, w, 180, 420, p.kib / scale, S.rings, 0.8 - (k - 1) * 0.2)
        local pk = net_peak('io' .. k, p.kib, now)
        if pk >= 1 then
            local f = math.min(1, pk / scale)
            ring_tick(cr, cx, cy, r, w, 180, 420, f, 0xffffff, 0.9, 2)
            arc_text(cr, cx, cy, r, 180 + f * 240, 180, 420, short_rate(pk), w >= 11 and 8 or 7, 0xffffff, S.text)
        end
        row_dot(cr, cx + 8, x2, mid(cr, cy + r), p.name, human_bytes(p.kib * 1024), 50, xdot)
    end
    -- one pixel further out, as at NETWORK: the peak mark sits at the end of the ring
    title_at_end(cr, cx, cy, radii[1], widths[1], 420, 'IO TOP', 5)
    -- disk rates: two decimals, the decimal sign in the column of the
    -- processes and the unit in a column of its own, so nothing jumps
    local xunit = xdot + width(cr, ',00') + width(cr, ' ')
    for i, d in ipairs({{'disk writes', 'write', -4}, {'disk reads', 'read', 8}}) do
        local y = mid(cr, cy + d[3])
        local v = trim(parse('${diskio_' .. d[2] .. '}'))
        local n, unit = two_decimals(v):match('^([%d.,]+)%s*(%a*)$')
        text(cr, cx - 6, y, d[1], 10)
        text_dot(cr, xdot, y, string.format('%.2f', num(n or '0')))
        text(cr, xunit, y, unit or '', 10)
    end
end

local function draw_battery(cr)
    local cx, cy = L.bat.x, L.bat.y
    -- centre dot as in the original, drawn always (without a battery it is
    -- the last grape); the battery ring around it only with a battery
    cairo_new_path(cr)
    cairo_arc(cr, cx, cy, 11.5, 0, 2 * math.pi)
    cairo_set_source_rgba(cr, rgba(S.ring_bg, 0.6 * S.ring_bg_alpha))
    cairo_fill(cr)
    local bat = hw.bat
    if not bat then
        -- mains only: a lightning bolt in the dot and AC POWER as the title
        local k = 0.9
        local bolt = { {1.5, -8}, {-4.5, 1}, {-0.5, 1}, {-1.5, 8}, {4.5, -1}, {0.5, -1} }
        cairo_new_path(cr)
        for i, pnt in ipairs(bolt) do
            local f = i == 1 and cairo_move_to or cairo_line_to
            f(cr, cx + pnt[1] * k, cy + pnt[2] * k)
        end
        cairo_close_path(cr)
        cairo_set_source_rgba(cr, rgba(0xffffff, 1))
        cairo_fill(cr)
        title(cr, cx + 23, cy + 4, 'AC POWER')
        return
    end
    local pct, status, time, each
    if bat == 'TEST' then
        status = S.test.battery_status or 'discharging'
        pct, time = S.test.battery, status:match('charging') and '3h 12m' or ''
    elseif #bat == 1 then
        pct = num(parse('${battery_percent ' .. bat[1] .. '}'))
        status = trim(parse('${battery_status ' .. bat[1] .. '}'))
        time = trim(parse('${battery_time ' .. bat[1] .. '}'))
    else
        pct, status, time, each = batteries_total(bat)
    end
    if each and #each > 1 then
        -- one ring per battery (BAT0 outside), together as wide as the single ring
        local rs = { {22.5, 6}, {16.5, 4} }
        for k = 1, math.min(#each, 2) do
            ring(cr, cx, cy, rs[k][1], rs[k][2], 180, 420, each[k] / 100,
                level_colour(each[k], S.battery_warn, S.battery_crit, true), k == 1 and 0.8 or 0.6)
        end
    else
        ring(cr, cx, cy, 20, 11, 180, 420, pct / 100,
            level_colour(pct, S.battery_warn, S.battery_crit, true), 0.8)
    end
    title(cr, cx + 23, cy + 4, 'BATTERY')
    -- in the centre dot the first letter of the state, as in the original:
    -- F(ull), D(ischarging), C(harging), ... ("charged" is full, not C)
    local st = (status or ''):lower()
    local letter = (st:match('^full') or st:match('^charged')) and 'F' or st:match('%a')
    if letter then
        text(cr, cx, mid(cr, cy, 11), letter:upper(), 11, 0xffffff, 'c')
    end
    -- at the start of the ring (bottom), like memory and network
    local pcts = string.format('%d %%', pct)
    if each and #each > 1 then
        pcts = string.format('%d %% / %d %%', each[1], each[2])
    end
    text(cr, cx + 7, mid(cr, cy + 20), pcts .. '  ' .. status, 10)
    text(cr, cx + 7, mid(cr, cy + 32), time, 10)
end

-- Scale on a ring from a0 to a1 (degrees, 0 = top, clockwise): ticks from
-- the outer edge inwards, n divisions, every `major`-th tick longer (major
-- nil: all short). Ticks on the filled part (up to frac) in the ring
-- background colour, on the empty part in the ring colour.
local function ticks(cr, cx, cy, r, th, a0, a1, n, major, frac)
    local r_out = r + th / 2
    cairo_set_line_width(cr, 1)
    for i = 0, n do
        local a = math.rad(a0 + (a1 - a0) * i / n)
        local len = (major and i % major == 0) and th * 0.35 or th * 0.22
        local filled = i / n < (frac or 0)
        cairo_set_source_rgba(cr, rgba(filled and S.ring_bg or S.rings, 1))
        cairo_new_path(cr)
        cairo_move_to(cr, cx + r_out * math.sin(a), cy - r_out * math.cos(a))
        cairo_line_to(cr, cx + (r_out - len) * math.sin(a), cy - (r_out - len) * math.cos(a))
        cairo_stroke(cr)
    end
end

local function draw_clock(cr)
    -- rings of the original sizes (radii 10 / 19 / 31), 20 % larger, in the
    -- order of the original: seconds outside, minutes, hours inside; the
    -- texts lie in the open sector at the upper left
    local cx, cy, k = L.clock.x, L.clock.y, 1.2
    local t = os.date('*t')
    ring(cr, cx, cy, 31 * k, 12 * k, 0, 240, t.sec / 60, S.rings, 0.8)
    ring(cr, cx, cy, 19 * k, 9 * k, 0, 240, t.min / 60, S.rings, 0.6)
    ring(cr, cx, cy, 10 * k, 6 * k, 0, 240, t.hour / 24, S.rings, 0.4)
    -- scales: every second (longer every 5 s), every 5 min (longer every 15),
    -- every hour (longer every 6 h)
    ticks(cr, cx, cy, 31 * k, 12 * k, 0, 240, 60, 5, t.sec / 60)
    ticks(cr, cx, cy, 19 * k, 9 * k, 0, 240, 12, 3, t.min / 60)
    ticks(cr, cx, cy, 10 * k, 6 * k, 0, 240, 24, 6, t.hour / 24)
    -- date and time as the system language writes them (LC_TIME, conky's
    -- %x and %X with seconds), right-aligned just left of the ring starts
    -- (top); the top of the date level with the top of the outer ring
    local xr = cx - 17
    local top = cy - (31 + 6) * k
    local y_date = top + mid(cr, 0, 13, S.font_title)   -- centre of the date
    text(cr, xr, mid(cr, y_date, 13, S.font_title), trim(parse('${time %a %x}')),
        13, S.title, 'r', S.font_title)
    -- a 12-hour clock: AM/PM smaller, right-aligned in a line below the time,
    -- so the time line is not wider than with 24 hours
    local hms = trim(parse('${time %X}'))
    local digits, ampm = hms:match('^([%d:.]+)%s+(%a[%a.]*)$')
    text_tabular(cr, xr, mid(cr, y_date + 22, 22, S.font_title), digits or hms,
        22, S.text, 'r', S.font_title)
    if ampm then
        text(cr, xr, mid(cr, y_date + 39, 11, S.font_title), ampm, 11, S.text, 'r', S.font_title)
    end
end

local function draw_system(cr, now)
    local os_name = hw.os_name
    if not os_name then
        local f = io.open('/etc/os-release')
        if f then
            for line in f:lines() do
                local v = line:match('^PRETTY_NAME="?([^"]*)"?')
                if v then os_name = v end
            end
            f:close()
        end
        hw.os_name = os_name or 'Linux'
        os_name = hw.os_name
    end
    text(cr, BASE_W / 2 - PAD_L, 564, os_name .. '  ' .. trim(parse('${machine}')), 14, S.title, 'c', S.font_title)
    -- below it the uptime and, if there are any, the pending updates
    local line = 'up ' .. trim(parse('${uptime_short}'))
    if S.updates then
        local n = background('updates',
            "apt-get dist-upgrade -s --quiet=2 2>/dev/null | grep -c '^Inst'", 3600, now)
        n = tonumber(n)
        if n and n > 0 then
            line = line .. ' · ' .. n .. (n == 1 and ' update pending' or ' updates pending')
        end
    end
    text(cr, BASE_W / 2 - PAD_L, 581, line, 10, S.text, 'c')
end

----------------------------------------------------------------- main ----

-- everything but the clock, or only the clock
local function draw_widget(cr, now, part)
    cairo_save(cr)
    cairo_scale(cr, S.scale, S.scale)
    cairo_translate(cr, PAD_L, 0)
    if part ~= 'clock' then
        draw_cpu(cr)
        draw_io(cr, now)
        draw_memory(cr)
        draw_filesystems(cr)
        draw_network(cr, now)
        draw_battery(cr)
        draw_system(cr, now)
    end
    if part ~= 'rest' then draw_clock(cr) end
    cairo_restore(cr)
end

-- Seconds since boot, in steps of 0.01
local function uptime()
    local f = io.open('/proc/uptime')
    if not f then return os.time() end
    local t = f:read('n')
    f:close()
    return t or os.time()
end

-- The start. conky's cpu values are not valid during the first updates, so
-- these run faster and show nothing; then a picture of the widget, with the
-- clock running, is faded in. Returns true while it does the drawing
local INTRO_TIME, INTRO_STEP, WARMUP_STEP = 1.0, 0.03, 0.2   -- seconds
local intro = {}
local function draw_intro(cr, updates, now)
    if intro.done then return false end
    local speed = S.intro and conky_set_update_interval
    if speed and not intro.interval then
        intro.interval = conky_info and conky_info.update_interval or 1
        speed(math.min(WARMUP_STEP, intro.interval))
    end
    if updates <= 3 then return true end
    if not speed or intro.last then
        held.replay = intro.values
        intro = { done = true }
        return false
    end
    local w, h = conky_window.width, conky_window.height
    if not intro.picture then
        -- conky knows some values only after it was asked for them, so the
        -- first pictures are not shown
        local picture = cairo_image_surface_create(CAIRO_FORMAT_ARGB32, w, h)
        local pc = cairo_create(picture)
        held.record = {}
        draw_widget(pc, now, 'rest')
        cairo_destroy(pc)
        intro.values, held.record = held.record, nil
        if updates <= 6 then
            cairo_surface_destroy(picture)
            return true
        end
        intro.picture, intro.ready = picture, updates + 5
        speed(math.min(INTRO_STEP, intro.interval))
    end
    -- conky goes on measuring for a few updates (0.1 s each) after the last
    -- question for a value; the fading would stutter meanwhile
    if updates < intro.ready then return true end
    intro.start = intro.start or uptime()
    local p = math.min(1, (uptime() - intro.start) / INTRO_TIME)
    cairo_push_group(cr)
    cairo_set_source_surface(cr, intro.picture, 0, 0)
    cairo_paint(cr)
    draw_widget(cr, now, 'clock')
    cairo_pop_group_to_source(cr)
    cairo_paint_with_alpha(cr, p * p * (3 - 2 * p))   -- starts and ends gently
    -- back to the normal interval just after the start of a second, or the
    -- clock would skip a second now and then
    if p == 1 and now ~= intro.now then
        cairo_set_source_rgba(cr, 0, 0, 0, 0)
        cairo_surface_destroy(intro.picture)
        speed(intro.interval)
        intro.last = true
    end
    intro.now = now
    return true
end

function conky_main(scale_pct)
    if conky_window == nil then return end
    -- 'conky_main 130' in grapes.conkyrc: scale in percent
    local pct = tonumber(scale_pct)
    if pct and pct > 0 then S.scale = pct / 100 end
    local updates = tonumber(parse('${updates}')) or 0
    local now = os.time()
    detect(now)
    detect_net()
    local cs = cairo_xlib_surface_create(conky_window.display, conky_window.drawable,
        conky_window.visual, conky_window.width, conky_window.height)
    local cr = cairo_create(cs)
    if not draw_intro(cr, updates, now) then
        draw_widget(cr, now)
        held.replay = nil
    end
    cairo_destroy(cr)
    cairo_surface_destroy(cs)
end
