_addon.name = 'MogMail'
_addon.author = 'Linktri'
_addon.version = '1.0.0'
_addon.commands = {'mogmail', 'mm'}

require('chat')
local config = require('config')
local res = require('resources')
local socket = require('socket')
local net = require('net')

local defaults = {
    enabled = true,
    cooldown = 15,  -- seconds; repeats inside this window arrive as one alert
    range = 10,     -- yalms you can drift from your spot
    alerts = {
        tell = true,
        death = true,
        invite = true,
        zone = true,
        moved = true,
        watch = true,
    },
    words = '',     -- watch words, separated by |
}
local settings = config.load(defaults)

local TELL_MODE = 3        -- 'chat message' event
local TELL_LOG_MODE = 12   -- 'incoming text' event
local MAX_LINES = 10
local MAX_LINE_BYTES = 300

local KINDS = {
    {name = 'tell',   label = 'Tells',         priority = 4, tags = 'speech_balloon'},
    {name = 'death',  label = 'Death',         priority = 5, tags = 'skull'},
    {name = 'invite', label = 'Party invites', priority = 4, tags = 'wave'},
    {name = 'zone',   label = 'Zoned',         priority = 3, tags = 'door'},
    {name = 'moved',  label = 'Moved',         priority = 4, tags = 'round_pushpin'},
    {name = 'watch',  label = 'Watch words',   priority = 4, tags = 'eyes'},
}
local kinds = {}
for _, kind in ipairs(KINDS) do
    kinds[kind.name] = kind
end

local pending = {}    -- alerts held by the cooldown, by key
local last_sent = {}  -- when each key last went out
local words = {}
local spot            -- {x, y, away}
local next_check = 0

local function say(text)
    windower.add_to_chat(207, 'MogMail: ' .. text)
end

local function save()
    settings:save('all') -- shared by all characters
end

-- The topic lives by itself in data/topic.txt, which git ignores, so nobody's
-- private topic ends up in the repo.
local TOPIC_FILE = windower.addon_path .. 'data/topic.txt'
local topic = ''

local function valid_topic(name)
    return #name > 0 and #name <= 64 and not name:find('[^%w_-]')
end

local function load_topic()
    local file = io.open(TOPIC_FILE, 'r')
    if not file then
        return
    end
    local name = file:read('*a'):gsub('^\239\187\191', ''):match('^%s*(.-)%s*$')
    file:close()
    if valid_topic(name) then
        topic = name
    elseif name ~= '' then
        say('data/topic.txt should hold only your topic name (letters, numbers, - and _).')
    end
end

local function save_topic(name)
    topic = name
    windower.create_dir(windower.addon_path .. 'data')
    local file = io.open(TOPIC_FILE, 'w')
    if not file then
        return false
    end
    file:write(name, '\n')
    file:close()
    return true
end

local sender = net.new({
    on_result = function(ok, message, alert)
        if not ok then
            say('Kupo... an alert did not go out (' .. message .. ').')
        elseif alert.test then
            say('Test sent, kupo! Check your phone.')
        end
    end,
})

---------------------------------------------------------------- text helpers

local function load_words()
    words = {}
    for word in tostring(settings.words):gmatch('[^|]+') do
        words[#words + 1] = word
    end
end

local function save_words()
    settings.words = table.concat(words, '|')
    save()
end

-- Game text to plain UTF-8: no colors, auto-translate marks or control codes.
local function clean(text)
    text = windower.convert_auto_trans(text):strip_format()
    text = windower.from_shift_jis(text)
    return (text:gsub('%c+', ' '):gsub('^%s+', ''):gsub('%s+$', ''))
end

-- Shortens text without cutting a UTF-8 character in half.
local function shorten(text, limit)
    if #text <= limit then
        return text
    end
    while limit > 0 and text:byte(limit + 1) >= 128 and text:byte(limit + 1) < 192 do
        limit = limit - 1
    end
    return text:sub(1, limit) .. '...'
end

-------------------------------------------------------------------- alerts

local function deliver(kind, lines, extra, test)
    local player = windower.ffxi.get_player()
    if extra > 0 then
        lines[#lines + 1] = '...and ' .. extra .. ' more.'
    end
    local queued = sender:push({
        topic = topic,
        title = 'MogMail' .. (player and (' - ' .. player.name) or ''),
        body = 'Kupo! ' .. table.concat(lines, '\n'),
        priority = kind.priority,
        tags = kind.tags,
        test = test,
    })
    if not queued then
        say('Kupo... too many alerts are waiting, so one was dropped.')
    end
end

-- Repeats with the same key are held until the cooldown ends, then combined.
local function alert(name, text, key)
    if not settings.enabled or not settings.alerts[name] or topic == '' then
        return
    end
    key = key or name
    local held = pending[key]
    if not held then
        held = {kind = kinds[name], lines = {}, extra = 0}
        pending[key] = held
    end
    if #held.lines < MAX_LINES then
        held.lines[#held.lines + 1] = shorten(text, MAX_LINE_BYTES)
    else
        held.extra = held.extra + 1
    end
end

local function flush(now)
    for key, held in pairs(pending) do
        if not last_sent[key] or now - last_sent[key] >= settings.cooldown then
            last_sent[key] = now
            pending[key] = nil
            deliver(held.kind, held.lines, held.extra)
        end
    end
end

local function position()
    local me = windower.ffxi.get_mob_by_target('me')
    if me and me.x and me.y then
        return me.x, me.y
    end
end

local function check_spot()
    if not spot then
        return
    end
    local x, y = position()
    if not x then
        return
    end
    local distance = math.sqrt((x - spot.x) ^ 2 + (y - spot.y) ^ 2)
    if distance <= settings.range then
        spot.away = false
    elseif not spot.away then
        spot.away = true
        alert('moved', ('You are %.0f yalms from your spot.'):format(distance))
    end
end

-------------------------------------------------------------------- events

windower.register_event('chat message', function(message, name, mode, is_gm)
    if mode == TELL_MODE then
        alert('tell', ('Tell from %s%s: %s'):format(is_gm and '[GM] ' or '', name, clean(message)))
    end
end)

windower.register_event('status change', function(new, old)
    local status, before = res.statuses[new], res.statuses[old]
    local function dead(s)
        return s ~= nil and s.en:lower():find('dead', 1, true) ~= nil
    end
    if dead(status) and not dead(before) then
        alert('death', 'You died.')
    end
end)

windower.register_event('party invite', function(name)
    alert('invite', tostring(name) .. ' invited you to a party.')
end)

windower.register_event('zone change', function(new, old)
    if new == old then
        return
    end
    spot = nil
    local zone = res.zones[new]
    alert('zone', 'You are now in ' .. (zone and zone.en or 'a new zone') .. '.')
end)

windower.register_event('incoming text', function(original, modified, mode)
    if #words == 0 or not settings.enabled or not settings.alerts.watch then
        return
    end
    if original:find('MogMail:', 1, true) then
        return
    end
    if mode == TELL_LOG_MODE and settings.alerts.tell then
        return -- the tell alert already covers it
    end
    local text = clean(original)
    local lower = text:lower()
    for _, word in ipairs(words) do
        if lower:find(word, 1, true) then
            alert('watch', text, 'watch:' .. word)
            return
        end
    end
end)

windower.register_event('prerender', function()
    local now = socket.gettime()
    if now >= next_check then
        next_check = now + 0.5
        check_spot()
        flush(now)
    end
    sender:tick(now)
end)

windower.register_event('logout', function()
    spot = nil
end)

windower.register_event('unload', function()
    sender:close()
end)

------------------------------------------------------------------ commands

local commands = {}

local function on_off(value)
    return value and 'on' or 'off'
end

function commands.help()
    say('Commands (//mm or //mogmail):')
    for _, line in ipairs({
        'topic <name> - set your ntfy topic (topic show displays it)',
        'test - send a test alert to your phone',
        'on | off - all alerts on or off',
        'tell | death | invite | zone | moved | watch on/off - one alert type',
        'spot - mark where you are standing (spot clear removes it)',
        'range <yalms> - how far you can drift from your spot',
        'watch <text> - alert when chat contains this text',
        'unwatch <text> | unwatch all - remove watch words',
        'cooldown <seconds> - combine repeats inside this window',
        'status - show your settings',
    }) do
        windower.add_to_chat(207, '  //mm ' .. line)
    end
end

function commands.status()
    say('Alerts are ' .. on_off(settings.enabled) .. '. Topic is '
        .. (topic == '' and 'NOT set.' or 'set.'))
    for _, kind in ipairs(KINDS) do
        windower.add_to_chat(207, ('  %s: %s'):format(kind.label, on_off(settings.alerts[kind.name])))
    end
    windower.add_to_chat(207, ('  Spot: %s, range %d yalms. Cooldown: %d seconds.'):format(
        spot and 'marked' or 'not marked', settings.range, settings.cooldown))
    windower.add_to_chat(207, '  Watching for: ' .. (#words > 0 and table.concat(words, ', ') or 'nothing'))
end

function commands.topic(name)
    if name == '' then
        say(topic == '' and 'No topic yet. Use //mm topic <name>.'
            or 'Topic is set. //mm topic show displays it.')
    elseif name:lower() == 'show' then
        say('Topic: ' .. (topic == '' and 'not set' or topic))
    elseif not valid_topic(name) then
        say('Topics can only use letters, numbers, - and _, up to 64 characters.')
    else
        if save_topic(name) then
            say('Topic saved, kupo! Try //mm test.')
        else
            say('Kupo... could not write data/topic.txt. The topic will work until you reload.')
        end
    end
end

function commands.test()
    if topic == '' then
        say('Set your topic first: //mm topic <name>')
        return
    end
    say('Sending a test...')
    deliver(kinds.zone, {'This is a test. Your mail is working!'}, 0, true)
end

function commands.on()
    settings.enabled = true
    save()
    say('Alerts are on, kupo!')
end

function commands.off()
    settings.enabled = false
    pending = {}
    save()
    say('Alerts are off.')
end

function commands.spot(arg)
    if arg:lower() == 'clear' then
        spot = nil
        say('Spot cleared.')
        return
    end
    local x, y = position()
    if not x then
        say('Could not read your position. Try again in a moment.')
        return
    end
    spot = {x = x, y = y, away = false}
    say(('Spot marked. You will get an alert if you end up more than %d yalms away.'):format(settings.range))
end

local function set_number(key, label, low, high)
    return function(arg)
        local value = tonumber(arg)
        if not value or not (value >= low and value <= high) then
            say(('%s must be a number from %d to %d.'):format(label, low, high))
            return
        end
        settings[key] = math.floor(value)
        save()
        say(('%s set to %d.'):format(label, settings[key]))
    end
end
commands.range = set_number('range', 'Range', 1, 50)
commands.cooldown = set_number('cooldown', 'Cooldown', 5, 600)

function commands.unwatch(arg)
    local text = clean(arg):lower()
    if text == 'all' then
        words = {}
        save_words()
        say('All watch words removed.')
        return
    end
    for i, word in ipairs(words) do
        if word == text then
            table.remove(words, i)
            save_words()
            say('No longer watching for "' .. text .. '".')
            return
        end
    end
    say('That is not on your watch list. See //mm status.')
end

local function add_word(arg)
    local text = clean(arg):lower():gsub('|', '')
    if #text < 3 then
        say('Watch text needs at least 3 characters.')
        return
    end
    for _, word in ipairs(words) do
        if word == text then
            say('Already watching for "' .. text .. '".')
            return
        end
    end
    words[#words + 1] = text
    save_words()
    say('Watching for "' .. text .. '".')
end

windower.register_event('addon command', function(command, ...)
    command = (command or 'help'):lower()
    local arg = table.concat({...}, ' ')
    local switch = arg:lower()
    if kinds[command] and (switch == 'on' or switch == 'off') then
        settings.alerts[command] = switch == 'on'
        save()
        say(kinds[command].label .. ': ' .. switch)
    elseif command == 'watch' and arg ~= '' then
        add_word(arg)
    elseif kinds[command] then
        say(kinds[command].label .. ': ' .. on_off(settings.alerts[command]))
    elseif commands[command] then
        commands[command](arg)
    else
        say('Unknown command. Try //mm help.')
    end
end)

load_words()
load_topic()
sender:resolve()
if topic == '' then
    say('Kupo! Set your ntfy topic with //mm topic <name>, then try //mm test.')
end
