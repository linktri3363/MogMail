_addon.name = 'MogMail'
_addon.author = 'Linktri'
_addon.version = '1.3.0'
_addon.commands = {'mogmail', 'mm'}

require('chat')
local config = require('config')
local res = require('resources')
local socket = require('socket')
local net = require('net')
local stream = require('stream')
local lslog = require('lslog')
local panel = require('panel')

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
    replies = true,  -- answer tells from your phone
    tap = true,      -- tapping a tell alert opens the iPhone shortcut
    phone = 'iphone', -- or 'android'
    words = '|',    -- watch words, each after a | (an empty value would not load back as text)
    lslog = {        -- linkshell chat to a Discord channel
        enabled = false,
        character = '-',
        shell = '-',
    },
    panel = {
        pos = {x = 300, y = 150},
        show_button = true,
        button = {x = -9999, y = -9999}, -- -9999 = end of the LinkUI button row
    },
}
local settings = config.load(defaults)

local TELL_MODE = 3        -- 'chat message' event
local TELL_LOG_MODE = 12   -- 'incoming text' event
local MAX_LINES = 10
local MAX_LINE_BYTES = 300

-- Replies
local SHORTCUT = 'shortcuts://run-shortcut?name=MogMail%20Reply'
local RECENT = 30 * 60      -- seconds after a tell that you can still answer it
local MAX_AGE = 5 * 60      -- replies older than this are not sent
local UNCLEAR = 60          -- tells from two people this close together need a name
local TELL_BYTES = 110      -- longest piece sent as one tell
local MAX_PIECES = 3
local MAX_WAITING = 5
local TELL_GAP = 1.5        -- seconds between tells

local KINDS = {
    {name = 'tell',   label = 'Tells',         priority = 4, tags = 'speech_balloon'},
    {name = 'death',  label = 'Death',         priority = 5, tags = 'skull'},
    {name = 'invite', label = 'Party invites', priority = 4, tags = 'wave'},
    {name = 'zone',   label = 'Zoned',         priority = 3, tags = 'door'},
    {name = 'moved',  label = 'Moved',         priority = 4, tags = 'round_pushpin'},
    {name = 'watch',  label = 'Watch words',   priority = 4, tags = 'eyes'},
}
local REPLY_OK = {priority = 2, tags = 'outbox_tray'}
local REPLY_BAD = {priority = 4, tags = 'warning'}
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
        if alert.test and panel.is_open() then
            panel.message(ok and 'Test sent, kupo! Check your phone.' or 'The test did not go out: ' .. message)
        end
    end,
})

---------------------------------------------------------------- text helpers

local function load_words()
    words = {}
    if type(settings.words) ~= 'string' then
        settings.words = '|'
    end
    for word in settings.words:gmatch('[^|]+') do
        words[#words + 1] = word
    end
end

local function save_words()
    settings.words = '|' .. table.concat(words, '|')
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

------------------------------------------------------------- linkshell log

windower.create_dir(windower.addon_path .. 'data')
local log = lslog.new({
    settings = settings.lslog, save = save, say = say, clean = clean, shorten = shorten,
    path = windower.addon_path .. 'data/discord.txt', -- git ignores it, like the topic
    host = lslog.test_host, port = lslog.test_port,
    on_test = function(text)
        say(text)
        if panel.is_open() then
            panel.message(text)
        end
    end,
})

-------------------------------------------------------------------- alerts

local function deliver(kind, lines, extra, options)
    options = options or {}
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
        click = options.click,
        test = options.test,
    })
    if not queued then
        say('Kupo... too many alerts are waiting, so one was dropped.')
    end
end

-- Repeats with the same key are held until the cooldown ends, then combined.
local function alert(name, text, key, from)
    if not settings.enabled or not settings.alerts[name] or topic == '' then
        return
    end
    key = key or name
    local held = pending[key]
    if not held then
        held = {kind = kinds[name], lines = {}, extra = 0, from = from}
        pending[key] = held
    elseif held.from ~= from then
        held.from = nil -- more than one person, so a reply needs a name
        held.mixed = true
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
            local click
            if settings.replies and settings.tap and settings.phone ~= 'android' and held.kind == kinds.tell then
                click = SHORTCUT .. '&input=text&text=' .. (not held.mixed and held.from or '')
            end
            deliver(held.kind, held.lines, held.extra, {click = click})
        end
    end
end

------------------------------------------------------------------- replies
-- Every character running MogMail reads the same topic. MogMail's own tell
-- alerts show which character each person messaged, so only that one answers.
-- A reply can only ever become a /tell to someone who really sent this
-- character a tell. It is never run as a command.

local recent = {}    -- people who sent this character a tell: lower name -> {name, time}
local routes = {}    -- lower name -> character they messaged
local newest         -- {name, char, time, unclear}: the last tell alert on the topic
local outbox = {}
local next_tell = 0

local PLAIN = {
    ['\226\128\152'] = "'", ['\226\128\153'] = "'", ['\226\128\156'] = '"', ['\226\128\157'] = '"',
    ['\226\128\147'] = '-', ['\226\128\148'] = '-', ['\226\128\166'] = '...', ['\194\160'] = ' ',
}

-- Phone text to something FFXI chat can show: no emoji, line breaks or <t>-style tags.
local function tidy(text)
    text = text:gsub('\226\128[\128-\191]', PLAIN):gsub('\194\160', ' ')
    text = text:gsub('[\240-\247][\128-\191]*', ''):gsub('\239\184[\128-\143]', '')
    text = text:gsub('[%c\127]+', ' '):gsub('<([%w_]+)>', '(%1)')
    return (text:gsub('%s+', ' '):gsub('^ ', ''):gsub(' $', ''))
end

-- Splits at spaces, never inside a character.
local function pieces(text)
    local out = {}
    while #text > TELL_BYTES do
        local cut = text:sub(1, TELL_BYTES + 1):match('^.*() ')
        if not cut or cut < TELL_BYTES / 2 then
            cut = TELL_BYTES + 1
            while text:byte(cut) >= 128 and text:byte(cut) < 192 do
                cut = cut - 1
            end
        end
        out[#out + 1] = text:sub(1, cut - 1)
        text = text:sub(cut):gsub('^ ', '')
    end
    out[#out + 1] = text
    return out
end

local function refuse(text)
    say('Reply not sent. ' .. text)
    deliver(REPLY_BAD, {'Reply not sent. ' .. text}, 0)
end

local function note_tells(event, char)
    local names, last = {}, nil
    for line in (event.message:gsub('^Kupo! ', '') .. '\n'):gmatch('([^\n]*)\n') do
        local name = line:match('^Tell from (%a+): ')
        if name then
            routes[name:lower()] = char
            names[name:lower()] = true
            last = name
        end
    end
    if not last then
        return
    end
    names[last:lower()] = nil
    local other = newest and newest.name:lower() ~= last:lower()
    newest = {
        name = last,
        char = char,
        time = event.time,
        other_time = other and newest.time or (newest and newest.other_time),
        mixed = next(names) ~= nil,
    }
end

local function on_message(event)
    local title, message = event.title, event.message
    if type(message) ~= 'string' then
        return
    end
    if title then
        -- Only MogMail's own alerts have a title. Replies don't.
        local char = title:match('^MogMail %- (%a+)$')
        if char then
            note_tells(event, char)
        end
        return
    end

    local player = windower.ffxi.get_player()
    if not player or not newest then
        if player then
            say('Got a reply from your phone, but no tell alert to match it to.')
        end
        return
    end

    -- "Name: text" or "@Name text" picks the person. ": text" means no name.
    local name, text = message:match('^%s*@(%a+)[:,]?%s+(.+)$')
    if not name then
        name, text = message:match('^%s*(%a+):%s+(.+)$')
    end
    if not name then
        -- Forgive stray spacing around the colon, but only for someone we know.
        local who, rest = message:match('^%s*(%a+)%s*:%s*(.+)$')
        if who and (routes[who:lower()] or recent[who:lower()]) then
            name, text = who, rest
        end
    end
    if not name then
        text = message:gsub('^%s*:%s*', '')
    end
    local char = name and routes[name:lower()] or newest.char
    if char ~= player.name then
        return -- another character's MogMail handles this one
    end

    if event.age > MAX_AGE then
        refuse('It took too long to arrive.')
        return
    end
    if not name then
        if newest.mixed or (newest.other_time and event.time - newest.other_time < UNCLEAR) then
            refuse('More than one person messaged you. Start with a name, like "' .. newest.name .. ': hello".')
            return
        end
        name = newest.name
    end
    local person = recent[name:lower()]
    if not person or socket.gettime() - person.time > RECENT then
        refuse(name .. ' has not sent ' .. player.name .. ' a tell in the last 30 minutes.')
        return
    end
    text = tidy(text)
    if text == '' then
        refuse('There was no text FFXI can show.')
        return
    end
    local parts = pieces(text)
    if #parts > MAX_PIECES then
        refuse('It is too long. Keep it under about 300 letters.')
    elseif #outbox >= MAX_WAITING then
        refuse('Too many replies are waiting.')
    else
        outbox[#outbox + 1] = {
            name = person.name, text = text, parts = parts, sent = 0,
            expires = socket.gettime() + 60,
        }
    end
end

local announced -- last thing said about the connection, so it is said once

local replies = stream.new(sender, on_message, function(listening, problem, failures)
    if listening then
        if announced ~= 'on' then
            announced = 'on'
            say('Listening for replies from your phone, kupo!')
        end
    elseif failures >= 2 and announced ~= problem then
        announced = problem
        say('Kupo... not hearing replies from your phone (' .. problem .. '). Still trying.')
    end
end)

local function forget_replies()
    replies:reset()
    announced = nil
    recent, routes, newest, outbox = {}, {}, nil, {}
end

local function send_replies(now)
    local job = outbox[1]
    if not job or now < next_tell then
        return
    end
    if job.failed then
        table.remove(outbox, 1)
        refuse(job.name .. ' is offline or changing areas.')
    elseif job.sent == #job.parts then
        table.remove(outbox, 1)
        deliver(REPLY_OK, {'Sent to ' .. job.name .. ': ' .. shorten(job.text, MAX_LINE_BYTES)}, 0)
    elseif not windower.ffxi.get_mob_by_target('me') then -- zoning
        if now > job.expires then
            table.remove(outbox, 1)
            refuse('Your character was not ready.')
        end
    else
        job.sent = job.sent + 1
        if job.sent == 1 then
            say('Sending your phone reply to ' .. job.name .. '.')
        end
        windower.chat.input(windower.to_shift_jis('/tell ' .. job.name .. ' ' .. job.parts[job.sent]))
        -- After the last piece, wait a little longer to see if the game rejects it.
        next_tell = now + (job.sent == #job.parts and 3 or TELL_GAP)
    end
end

local function replies_on()
    return settings.replies and settings.enabled and topic ~= ''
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
        if not is_gm and name:match('^%a+$') then
            recent[name:lower()] = {name = name, time = socket.gettime()}
        end
        alert('tell', ('Tell from %s%s: %s'):format(is_gm and '[GM] ' or '', name, clean(message)), nil, name)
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
    if sender.stale then
        sender:resolve() -- hidden by the loading screen
    end
    log:zoned()
    local zone = res.zones[new]
    alert('zone', 'You are now in ' .. (zone and zone.en or 'a new zone') .. '.')
end)

windower.register_event('incoming text', function(original, modified, mode)
    log:incoming(original, mode)
    if outbox[1] and outbox[1].sent > 0 and original:lower():find('tell was not received', 1, true) then
        outbox[1].failed = true
    end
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
        send_replies(now)
        panel.refresh()
    end
    sender:tick(now)
    log:tick(now)
    if replies_on() then
        replies:tick(now, topic)
    elseif replies.topic then
        forget_replies()
    end
end)

windower.register_event('logout', function()
    spot = nil
    forget_replies()
    panel.close()
end)

windower.register_event('unload', function()
    sender:close()
    log:close()
    replies:close()
end)

------------------------------------------------------------------- actions
-- Shared by the window and the typed commands. Each returns a line to show.

local act = {}

function act.info()
    return {
        topic = topic,
        spot = spot,
        words = words,
        listening = replies.listening,
        problem = replies.problem,
    }
end

function act.log_info()
    local text, mood = log:state()
    return {
        on = settings.lslog.enabled,
        linked = log.target ~= nil,
        bound = log:is_bound(),
        character = settings.lslog.character,
        shell = settings.lslog.shell,
        waiting = #log.lines,
        text = text,
        mood = mood,
    }
end

function act.log_enable(on)
    return log:enable(on)
end

function act.log_bind()
    local _, message = log:bind()
    return message
end

function act.log_test()
    return log:test()
end

function act.log_forget()
    return log:forget_link()
end

-- The link is too long to type in game, so it comes from the clipboard.
function act.log_paste()
    local ok, text = pcall(windower.get_from_clipboard)
    if not ok or type(text) ~= 'string' then
        return 'There is no text on your clipboard. In Discord, click Copy Webhook URL first.'
    end
    return log:set_link(text)
end

function act.enable(on)
    settings.enabled = on
    if not on then
        pending = {}
    end
    save()
    return on and 'Alerts are on, kupo!' or 'Alerts are off.'
end

function act.set_topic(name)
    if not valid_topic(name) then
        return 'Topics can only use letters, numbers, - and _, up to 64 characters.'
    elseif save_topic(name) then
        return 'Topic saved, kupo! Now send a test.'
    end
    return 'Kupo... could not write data/topic.txt. The topic will work until you reload.'
end

-- A name nobody can guess. The clocks, a memory address and the way you moved the
-- mouse all feed it, so two people never get the same one.
local noise = {0, 0}

local function stir(text)
    for i = 1, #text do
        noise[1] = (noise[1] * 65599 + text:byte(i) + 1) % 4294967296
        noise[2] = (noise[2] * 69069 + text:byte(i) + 1) % 4294967291
    end
end

function act.new_topic()
    local letters = 'abcdefghjkmnpqrstuvwxyz23456789' -- no lookalikes
    local name = 'mogmail'
    for i = 0, 19 do
        stir(('%.6f %.6f %s'):format(socket.gettime(), os.clock(), tostring({})))
        local pick = (math.floor(noise[1] / 65536) + math.floor(noise[2] / 65536)) % #letters + 1
        name = name .. (i % 5 == 0 and '-' or '') .. letters:sub(pick, pick)
    end
    act.set_topic(name)
    return 'Here is your new topic. Subscribe to it in ntfy, then send a test.'
end

function act.test()
    if topic == '' then
        return 'Set your topic first.'
    end
    deliver(kinds.zone, {'This is a test. Your mail is working!'}, 0, {test = true})
    return 'Sending a test...'
end

function act.mark_spot()
    local x, y = position()
    if not x then
        return 'Could not read your position. Try again in a moment.'
    end
    spot = {x = x, y = y, away = false}
    return ('Spot marked. You will get an alert if you end up more than %d yalms away.'):format(settings.range)
end

function act.clear_spot()
    spot = nil
    return 'Spot cleared.'
end

function act.add_word(arg)
    local text = clean(arg):lower():gsub('|', '')
    if #text < 3 then
        return 'Watch text needs at least 3 characters.'
    end
    for _, word in ipairs(words) do
        if word == text then
            return 'Already watching for "' .. text .. '".'
        end
    end
    words[#words + 1] = text
    save_words()
    return 'Watching for "' .. text .. '".'
end

function act.remove_word(text)
    for i, word in ipairs(words) do
        if word == text then
            table.remove(words, i)
            save_words()
            return 'No longer watching for "' .. text .. '".'
        end
    end
    return 'That is not on your watch list.'
end

panel.init({settings = settings, save = save, act = act})

windower.register_event('mouse', function(kind, x, y, delta, blocked)
    if panel.is_open() then
        stir(x .. ',' .. y .. ',' .. socket.gettime())
    end
    if blocked then
        return
    end
    return panel.mouse(kind, x, y, delta)
end)

windower.register_event('keyboard', function(dik, down, flags, blocked)
    if blocked then
        return
    end
    return panel.keyboard(dik, down)
end)

windower.register_event('login', function()
    coroutine.schedule(function() panel.button:refresh() end, 3)
end)

------------------------------------------------------------------ commands

local commands = {}

local function on_off(value)
    return value and 'on' or 'off'
end

function commands.help()
    say('Commands (//mm or //mogmail):')
    for _, line in ipairs({
        '(nothing) - open or close the settings window',
        'topic <name> - set your ntfy topic (topic show displays it)',
        'test - send a test alert to your phone',
        'on | off - all alerts on or off',
        'tell | death | invite | zone | moved | watch on/off - one alert type',
        'spot - mark where you are standing (spot clear removes it)',
        'range <yalms> - how far you can drift from your spot',
        'watch <text> - alert when chat contains this text',
        'unwatch <text> | unwatch all - remove watch words',
        'replies on/off - answer tells from your phone (steps are in the window)',
        'phone iphone | android - which phone you use',
        'button | button reset - show or hide the One-Touch Button, or put it back in the row',
        'tap on/off - tapping a tell alert opens the iPhone shortcut',
        'log on/off - copy linkshell chat to a Discord channel (steps are in the window)',
        'log paste | test | here | forget - set the Discord link, try it, pick the linkshell, remove the link',
        'cooldown <seconds> - combine repeats inside this window',
        'status - show your settings',
    }) do
        windower.add_to_chat(207, '  //mm ' .. line)
    end
end

function commands.status()
    say('Version ' .. _addon.version .. '. Alerts are ' .. on_off(settings.enabled) .. '. Topic is '
        .. (topic == '' and 'NOT set.' or 'set.'))
    for _, kind in ipairs(KINDS) do
        windower.add_to_chat(207, ('  %s: %s'):format(kind.label, on_off(settings.alerts[kind.name])))
    end
    windower.add_to_chat(207, ('  Spot: %s, range %d yalms. Cooldown: %d seconds.'):format(
        spot and 'marked' or 'not marked', settings.range, settings.cooldown))
    windower.add_to_chat(207, ('  Phone replies: %s. Tap to reply: %s.'):format(
        on_off(settings.replies), on_off(settings.tap)))
    if settings.replies then
        windower.add_to_chat(207, '  Reply connection: ' .. (replies.listening and 'listening'
            or replies.problem or (replies.job and 'connecting...') or 'not started'))
    end
    local info = act.log_info()
    windower.add_to_chat(207, '  Linkshell log: ' .. info.text
        .. (info.bound and (' (' .. info.shell .. ' on ' .. info.character .. ')') or ''))
    windower.add_to_chat(207, '  Watching for: ' .. (#words > 0 and table.concat(words, ', ') or 'nothing'))
end

function commands.topic(name)
    if name == '' then
        say(topic == '' and 'No topic yet. Use //mm topic <name>.'
            or 'Topic is set. //mm topic show displays it.')
    elseif name:lower() == 'show' then
        say('Topic: ' .. (topic == '' and 'not set' or topic))
    else
        say(act.set_topic(name))
    end
end

function commands.test()
    say(act.test())
end

function commands.on()
    say(act.enable(true))
end

function commands.off()
    say(act.enable(false))
end

function commands.spot(arg)
    say(arg:lower() == 'clear' and act.clear_spot() or act.mark_spot())
end

function commands.ui()
    panel.toggle()
end
commands.config = commands.ui

function commands.button(arg)
    if arg:lower() == 'reset' then
        settings.panel.show_button = true
        panel.button:refresh()
        panel.button:reset()
    else
        settings.panel.show_button = not settings.panel.show_button
        save()
        panel.button:refresh()
    end
    say('One-Touch Button: ' .. on_off(settings.panel.show_button))
end

function commands.phone(arg)
    arg = arg:lower()
    if arg == 'iphone' or arg == 'android' then
        settings.phone = arg
        save()
    end
    say('Your phone: ' .. (settings.phone == 'android' and 'Android' or 'iPhone')
        .. '. Change it with //mm phone iphone or //mm phone android.')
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

function commands.replies(arg)
    arg = arg:lower()
    if arg == 'on' or arg == 'off' then
        settings.replies = arg == 'on'
        save()
    end
    say('Phone replies: ' .. on_off(settings.replies))
    if settings.replies then
        if topic == '' then
            say('Set your topic first: //mm topic <name>')
        elseif not settings.enabled or not settings.alerts.tell then
            say('Replies also need alerts on (//mm on) and tell alerts on (//mm tell on).')
        end
    end
end
commands.reply = commands.replies

function commands.log(arg)
    arg = arg:lower()
    if arg == 'on' or arg == 'off' then
        say(act.log_enable(arg == 'on'))
    elseif arg == 'paste' then
        say(act.log_paste())
    elseif arg == 'test' then
        say(act.log_test())
    elseif arg == 'here' then
        say(act.log_bind())
    elseif arg == 'forget' then
        say(act.log_forget())
    else
        say('Linkshell log: ' .. act.log_info().text .. '. Use //mm log on, off, paste, test, here or forget.')
    end
end

function commands.tap(arg)
    arg = arg:lower()
    if arg == 'on' or arg == 'off' then
        settings.tap = arg == 'on'
        save()
    end
    say('Tap to reply: ' .. on_off(settings.tap))
end

function commands.unwatch(arg)
    local text = clean(arg):lower()
    if text == 'all' then
        words = {}
        save_words()
        say('All watch words removed.')
        return
    end
    say(act.remove_word(text))
end

windower.register_event('addon command', function(command, ...)
    command = (command or 'ui'):lower()
    local arg = table.concat({...}, ' ')
    local switch = arg:lower()
    if kinds[command] and (switch == 'on' or switch == 'off') then
        settings.alerts[command] = switch == 'on'
        save()
        say(kinds[command].label .. ': ' .. switch)
    elseif command == 'watch' and arg ~= '' then
        say(act.add_word(arg))
    elseif kinds[command] then
        say(kinds[command].label .. ': ' .. on_off(settings.alerts[command]))
    elseif commands[command] then
        commands[command](arg)
    else
        say('Unknown command. Try //mm help.')
    end
    panel.rebuild()
end)

load_words()
load_topic()
sender:resolve()
if topic == '' then
    say('Kupo! Type //mm to set up your phone.')
end
