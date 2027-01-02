-- MogMail: the settings window (//mm), built on LinkUI like Linktri's other addons.
-- Five tabs: Alerts, Replies, Watch words, Discord, Setup. Changes apply right away and are saved.
-- The gold "Mog" One-Touch Button opens and closes it.

local ui = require('linkui')

local Panel = {}

local W, PAD, GAP, ROW_H, TITLE_H = 500, 8, 3, 20, 22
local TAB_H, STATUS_H, HELP_H = 22, 54, 36
local CTRL_W = 150
local LABEL_W = W - 2 * PAD - CTRL_W - 6
local Y_TABS = TITLE_H + 6
local Y_STATUS = Y_TABS + TAB_H + 6
local Y_BODY = Y_STATUS + STATUS_H + 6
local ROWS_SHOWN = 14
local BODY_H = ROWS_SHOWN * (ROW_H + GAP)
local H = Y_BODY + BODY_H + 3 + HELP_H + PAD
local WORDS_SHOWN = 10

local C = ui.palette({on = {255, 52, 96, 64}, off = {255, 46, 50, 60}, section = {255, 24, 30, 42}})
local WHITE, DIM, GOLD, GREEN, RED = ui.WHITE, ui.DIM, ui.GOLD, ui.GREEN, ui.RED

local TABS = {'Alerts', 'Replies', 'Watch words', 'Discord', 'Setup'}
local PHONES = {iphone = 'iPhone', android = 'Android'}

local settings, save, act
local state = {open = false, tab = 'Alerts', reveal = false, msg_until = 0, confirm_until = 0}
Panel.state = state

local win, render, build, words_scroll, inputs

---------------------------------------------------------------------- rows
-- t = header | bool | num | choice | button | input | words | steps

local function alert_row(name, label, help)
    return {t = 'bool', label = label, help = help,
        get = function() return settings.alerts[name] end,
        set = function(v) settings.alerts[name] = v; save() end}
end

local function number_row(key, label, low, high, by, suffix, help)
    return {t = 'num', label = label, min = low, max = high, step = by, suffix = suffix, help = help,
        get = function() return settings[key] end,
        set = function(v) settings[key] = v; save() end}
end

local IPHONE_STEPS = {
    '1. In the Shortcuts app, tap + and name it exactly ' .. GOLD .. 'MogMail Reply',
    '2. Add ' .. GOLD .. 'Dictate Text' .. WHITE .. ' (or Ask for Input, to type instead).',
    '3. Below it, add ' .. GOLD .. 'Get Contents of URL' .. WHITE .. ' and enter ' .. GOLD .. 'https://ntfy.sh',
    '4. Open its options. Method: ' .. GOLD .. 'POST' .. WHITE .. '. Request Body: ' .. GOLD .. 'JSON' .. WHITE
        .. '. Delete any rows under Headers, even blank ones.',
    '5. Add two Text fields:',
    GOLD .. 'topic' .. WHITE .. '    your topic name',
    GOLD .. 'message' .. WHITE .. '  [Shortcut Input]: [Dictated Text]',
    'Then tap a tell alert and speak your answer.',
}

local ANDROID_STEPS = {
    '1. Open your topic in the ntfy app.',
    '2. Type in the message bar at the bottom, or use the keyboard\'s microphone, then send.',
    'No message bar? Update ntfy, or look in its settings under General for "Show message bar".',
    '',
    'Replies go to the last person who sent you a tell. To pick someone, start with their name:',
    GOLD .. 'Bob: on my way',
}

local PHONE_STEPS = {
    '1. Install the free ' .. GOLD .. 'ntfy' .. WHITE .. ' app and allow notifications.',
    '2. Make a topic name with the button above.',
    '3. In ntfy, tap + and subscribe to exactly that name.',
    '4. Click Send to test it.',
    DIM .. 'Your topic is like a password. Anyone who has it can read your alerts and answer your tells.',
}

local DISCORD_STEPS = {
    '1. On your PC, point at the channel in Discord and click its gear (' .. GOLD .. 'Edit Channel' .. WHITE .. ').',
    '2. Open ' .. GOLD .. 'Integrations' .. WHITE .. ', then ' .. GOLD .. 'Webhooks' .. WHITE .. ', and make a new one.',
    '3. Click ' .. GOLD .. 'Copy Webhook URL' .. WHITE .. ', then click Paste above.',
    '4. Send a test, then turn the log on.',
    'Only one person should run the log, or every line posts twice.',
    DIM .. 'The link is like a password. Anyone who has it can post in that channel.',
}

local function rows()
    if state.tab == 'Alerts' then
        return {
            {t = 'header', label = 'Send to my phone'},
            {t = 'bool', label = 'All alerts', get = function() return settings.enabled end,
             set = function(v) act.enable(v) end,
             help = 'The main switch. Off stops every alert and phone reply, handy while you are at the keyboard. The Discord log is separate.'},
            alert_row('tell', 'Tells', 'Someone sends you a tell. Phone replies need this on.'),
            alert_row('death', 'Death', 'You were knocked out.'),
            alert_row('invite', 'Party invites', 'Someone invites you to a party.'),
            alert_row('zone', 'Zoning', 'You changed zones.'),
            alert_row('moved', 'Moved from my spot', 'You ended up too far from the spot you marked below.'),
            alert_row('watch', 'Watch words', 'Chat contains text from your Watch words tab.'),
            number_row('cooldown', 'Combine repeats within', 5, 600, 5, ' sec',
                'Repeats of the same alert inside this time arrive as one, so your phone does not blow up.'),
            {t = 'header', label = 'My spot'},
            {t = 'button', label = 'Mark where I am standing',
             text = function() return act.info().spot and 'Marked (redo)' or 'Mark' end,
             set = function() Panel.message(act.mark_spot()) end,
             help = 'Get an alert if you end up away from here. Zoning or logging out forgets it.'},
            {t = 'button', label = 'Forget my spot', text = 'Forget', set = function() Panel.message(act.clear_spot()) end,
             help = 'Stop checking whether you have been moved.'},
            number_row('range', 'How far I can drift', 1, 50, 1, ' yalms', 'Going farther than this from your spot sends an alert.'),
        }
    elseif state.tab == 'Replies' then
        local list = {
            {t = 'bool', label = 'Answer tells from my phone', get = function() return settings.replies end,
             set = function(v) settings.replies = v; save() end,
             help = 'Your phone message goes out as a /tell. Only to people who sent you one in the last 30 minutes, and never as a command.'},
            {t = 'choice', label = 'My phone', opts = {'iphone', 'android'}, names = PHONES,
             get = function() return settings.phone end,
             set = function(v) settings.phone = v; save() end, rebuild = true,
             help = 'Shows the right steps below, and sets what tapping a tell alert does.'},
        }
        if settings.phone ~= 'android' then
            list[#list + 1] = {t = 'bool', label = 'Tapping a tell opens my shortcut',
                get = function() return settings.tap end, set = function(v) settings.tap = v; save() end,
                help = 'On: tapping a tell alert runs the MogMail Reply shortcut. Off: it just opens ntfy.'}
        end
        list[#list + 1] = {t = 'header', label = settings.phone == 'android' and 'How to reply on Android' or 'Set up the iPhone shortcut (once)'}
        list[#list + 1] = {t = 'steps', lines = settings.phone == 'android' and ANDROID_STEPS or IPHONE_STEPS}
        return list
    elseif state.tab == 'Watch words' then
        return {
            {t = 'bool', label = 'Watch words', get = function() return settings.alerts.watch end,
             set = function(v) settings.alerts.watch = v; save() end,
             help = 'Get an alert when chat contains any of the text below.'},
            {t = 'input', key = 'word', empty = 'Click here, type some text, then press Enter',
             help = 'At least 3 letters. Capital letters do not matter. Esc cancels.'},
            {t = 'header', label = 'Watching for'},
            {t = 'words'},
        }
    elseif state.tab == 'Discord' then
        return {
            {t = 'bool', label = 'Log linkshell chat to Discord', get = function() return act.log_info().on end,
             set = function(v) Panel.message(act.log_enable(v)) end,
             help = 'Copies linkshell 1 chat to your channel while you are logged in. Tells and alerts never go there.'},
            {t = 'button', label = 'Linkshell to log',
             text = function() local i = act.log_info(); return i.bound and ui.short(i.shell, 17) or 'Use current' end,
             set = function() Panel.message(act.log_bind()) end,
             help = 'Click to use the linkshell 1 and character you are on now. No other linkshell or character is ever logged.'},
            {t = 'button', label = 'Discord webhook link',
             text = function() return act.log_info().linked and 'Saved (replace)' or 'Paste' end,
             set = function() Panel.message(act.log_paste()) end,
             help = 'Copy the link in Discord first, then click here. It is never shown on screen.'},
            {t = 'button', label = 'Post a test message', text = 'Post', set = function() Panel.message(act.log_test()) end,
             help = 'Puts one short message in the channel. Everyone in the channel can see it.'},
            {t = 'button', label = 'Remove the link', text = 'Remove', set = function() Panel.message(act.log_forget()) end,
             help = 'Turns the log off and deletes the saved link from this PC.'},
            {t = 'header', label = 'Set up Discord (once)'},
            {t = 'steps', lines = DISCORD_STEPS},
        }
    end
    return {
        {t = 'header', label = 'My ntfy topic'},
        {t = 'input', key = 'topic', empty = 'Click here to type your topic, then press Enter',
         help = 'Must match the name in your ntfy app exactly. Letters, numbers, - and _ only. Esc cancels.'},
        {t = 'button', label = 'Show my topic', text = function() return state.reveal and 'Hide' or 'Show' end,
         set = function() state.reveal = not state.reveal end,
         help = 'It stays hidden so it does not show up in streams and screenshots. Closing the window hides it again.'},
        {t = 'button', label = 'Make a new random topic',
         text = function() return os.clock() < state.confirm_until and 'Sure? Click again' or 'Make one' end,
         set = function() Panel.new_topic() end,
         help = 'A long name nobody can guess. You will need to enter it in ntfy, and in your iPhone shortcut if you made one.'},
        {t = 'button', label = 'Send a test alert', text = 'Send', set = function() Panel.message(act.test()) end,
         help = 'Checks that your phone gets alerts.'},
        {t = 'bool', label = 'One-Touch Button (Mog)', get = function() return settings.panel.show_button end,
         set = function(v) settings.panel.show_button = v; save(); Panel.button:refresh() end,
         help = 'The gold button that opens this window. Drag it anywhere. Without it, //mm still works.'},
        {t = 'header', label = 'Set up my phone'},
        {t = 'steps', lines = PHONE_STEPS},
    }
end

------------------------------------------------------------------- actions

function Panel.message(text)
    state.msg, state.msg_until = text, os.clock() + 5
    render()
end

function Panel.new_topic()
    if act.info().topic ~= '' and os.clock() >= state.confirm_until then
        state.confirm_until = os.clock() + 5
        Panel.message('Your old topic will stop working. Click again within 5 seconds to replace it.')
        return
    end
    state.confirm_until = 0
    state.reveal = true
    Panel.message(act.new_topic())
end

local function change(row, dir)
    if row.t == 'bool' then
        row.set(not row.get())
    elseif row.t == 'button' then
        row.set()
    elseif row.t == 'num' then
        local now = tonumber(row.get()) or row.min
        local value = math.max(row.min, math.min(row.max, now + dir * row.step))
        if value ~= now then
            row.set(value)
        end
    elseif row.t == 'choice' then
        local at = 1
        for i, v in ipairs(row.opts) do
            if v == row.get() then at = i end
        end
        row.set(row.opts[(at - 1 + dir) % #row.opts + 1])
    end
    if row.rebuild then
        build()
    end
    render()
end

local function typing()
    for key, input in pairs(inputs) do
        if input:active() then
            return key, input
        end
    end
end

local function stop_typing()
    for _, input in pairs(inputs) do
        input:stop()
    end
end

inputs = {
    word = ui.text_input{max = 60, on_change = function() render() end,
        on_enter = function(text) Panel.message(act.add_word(text)); build(); render() end},
    topic = ui.text_input{max = 64, on_change = function() render() end,
        on_enter = function(text) if text ~= '' then Panel.message(act.set_topic(text)) end end},
}

------------------------------------------------------------------- drawing

win = ui.window{
    pos = function() return settings.panel.pos end,
    save = function() save() end,
    width = W, height = H, title_h = TITLE_H,
    font = function() return 'Consolas', 10 end,
    render = function() render() end,
    on_wheel = function(_, _, delta)
        if state.tab ~= 'Watch words' then
            return false
        end
        words_scroll:wheel(delta)
        render()
        return true
    end,
}
Panel.win = win

words_scroll = ui.scroller{count = function() return #act.info().words end, visible = WORDS_SHOWN, step = 1}

local function value_text(row)
    if row.t == 'bool' then
        return row.get() and GREEN .. 'ON' or DIM .. 'OFF'
    elseif row.t == 'button' then
        return GOLD .. (type(row.text) == 'function' and row.text() or row.text)
    elseif row.t == 'num' then
        return WHITE .. tostring(row.get()) .. row.suffix
    end
    return WHITE .. (row.names[row.get()] or tostring(row.get()))
end

local function topic_text(topic)
    if state.reveal then
        return GOLD .. ui.short(topic, 52)
    end
    return WHITE .. string.rep('*', 12) .. DIM .. '  (hidden, click to change)'
end

local MOODS = {good = GREEN, bad = RED, wait = GOLD, idle = DIM}

local function log_status()
    local info = act.log_info()
    return DIM .. 'Log:       ' .. MOODS[info.mood] .. ui.short(info.text, 48)
        .. '\n' .. DIM .. 'Linkshell: ' .. (info.bound and WHITE .. info.shell .. DIM .. ' on ' .. WHITE .. info.character or 'not picked yet')
        .. '\n' .. DIM .. 'Waiting:   ' .. WHITE .. info.waiting .. DIM .. (info.waiting == 1 and ' line' or ' lines')
end

local function status_text()
    if state.tab == 'Discord' then
        return log_status()
    end
    local info = act.info()
    local one = DIM .. 'Alerts:  ' .. (info.topic == '' and RED .. 'no topic yet, see the Setup tab'
        or settings.enabled and GREEN .. 'on' or GOLD .. 'off')
    local two
    if not settings.replies then
        two = DIM .. 'off'
    elseif info.topic == '' then
        two = DIM .. 'waiting for a topic'
    elseif not settings.enabled then
        two = GOLD .. 'paused while alerts are off'
    elseif not settings.alerts.tell then
        two = GOLD .. 'need the Tells alert turned on'
    elseif info.listening then
        two = GREEN .. 'listening'
    elseif info.problem then
        two = RED .. ui.short(info.problem, 42)
    else
        two = GOLD .. 'connecting...'
    end
    local three = (info.spot and WHITE .. 'marked' or DIM .. 'not marked') .. DIM .. '    Watch words: ' .. WHITE .. #info.words
    return one .. '\n' .. DIM .. 'Replies: ' .. two .. '\n' .. DIM .. 'My spot: ' .. three
end

local current = {} -- the rows on screen

build = function()
    win:clear()
    if not state.open then
        return
    end
    current = rows()
    win:add('bg', 0, 0, W, H, {color = C.window, label = false})
    win:add('title', 0, 0, W, TITLE_H, {color = C.bar, text = GOLD .. 'MogMail' .. DIM .. '   drag this bar to move'})
    win:add('close', W - 24, 2, 22, TITLE_H - 4, {text = 'X', text_dy = 1, on_click = function() Panel.close() end})

    local tab_w = math.floor((W - 2 * PAD - (#TABS - 1) * GAP) / #TABS)
    for i, name in ipairs(TABS) do
        win:add('tab:' .. name, PAD + (i - 1) * (tab_w + GAP), Y_TABS, i == #TABS and W - 2 * PAD - (i - 1) * (tab_w + GAP) or tab_w, TAB_H,
            {text = name, center = true, on_click = function() Panel.tab(name) end})
    end
    win:add('status', PAD, Y_STATUS, W - 2 * PAD, STATUS_H, {color = C.help})

    local full = W - 2 * PAD
    local y = Y_BODY
    for i, row in ipairs(current) do
        local data = {row = i}
        if row.t == 'header' then
            win:add('hdr:' .. i, PAD, y, full, ROW_H, {color = C.section, text = GOLD .. row.label})
        elseif row.t == 'steps' then
            local text = {}
            for _, line in ipairs(row.lines) do
                text[#text + 1] = ui.wrap(WHITE .. line, ui.chars(full, 10))
            end
            win:add_text('steps', PAD + 4, y + 3, {text = table.concat(text, '\n')})
        elseif row.t == 'input' then
            win:add('input:' .. row.key, PAD, y, full, ROW_H, {color = C.slot, data = data, on_click = function()
                stop_typing()
                inputs[row.key]:start('')
                render()
            end})
        elseif row.t == 'words' then
            for k = 1, WORDS_SHOWN do
                local wy = y + (k - 1) * (ROW_H + GAP)
                local function shown() return act.info().words[k + words_scroll:get()] ~= nil end
                win:add('word:' .. k, PAD, wy, full - 40, ROW_H, {color = C.entry, visible = shown})
                win:add('del:' .. k, W - PAD - 26 - 10, wy, 26, ROW_H, {text = ' X', visible = shown, data = {delete = true},
                    on_click = function()
                        local word = act.info().words[k + words_scroll:get()]
                        if word then
                            Panel.message(act.remove_word(word))
                        end
                    end})
            end
            win:add('track', W - PAD - 6, y, 6, WORDS_SHOWN * (ROW_H + GAP) - GAP, {color = C.track, label = false,
                visible = function() return words_scroll:max() > 0 end})
            win:add('thumb', W - PAD - 6, y, 6, 20, {color = C.thumb, label = false,
                visible = function() return words_scroll:max() > 0 end})
            win:add('none', PAD, y, full, ROW_H, {color = C.entry, text = DIM .. 'Nothing yet.',
                visible = function() return #act.info().words == 0 end})
        else
            local forward = function() change(row, 1) end
            local back = function() change(row, -1) end
            local cx = PAD + LABEL_W + 6
            win:add('lbl:' .. i, PAD, y, LABEL_W, ROW_H, {color = C.entry, text = row.label, data = data,
                on_click = row.t == 'num' and function() end or forward})
            if row.t == 'num' then
                win:add('minus:' .. i, cx, y, 26, ROW_H, {text = ' -', data = data, on_click = back})
                win:add('val:' .. i, cx + 29, y, CTRL_W - 58, ROW_H, {color = C.slot, data = data, center = true, on_click = function() end})
                win:add('plus:' .. i, cx + CTRL_W - 26, y, 26, ROW_H, {text = ' +', data = data, on_click = forward})
            else
                win:add('val:' .. i, cx, y, CTRL_W, ROW_H, {data = data, center = true, on_click = forward,
                    on_right = row.t == 'choice' and back or nil})
            end
        end
        y = y + ROW_H + GAP
    end
    win:add('help', PAD, H - PAD - HELP_H, full, HELP_H, {color = C.help})
    win:place()
end

local function set_text(id, text)
    local w = win:get(id)
    if w and w.text ~= text then
        win:set_text(id, text)
    end
end

render = function()
    if not state.open then
        return
    end
    for i, row in ipairs(current) do
        local val = win:get('val:' .. i)
        if val then
            set_text('val:' .. i, value_text(row))
            local base = row.t == 'bool' and (row.get() and C.on or C.off) or row.t == 'button' and C.button or C.slot
            ui.set_color(val, row.t == 'num' and base or win:hover_color(val, base))
        end
        for part, base in pairs({['minus:'] = C.button, ['plus:'] = C.button, ['lbl:'] = C.entry}) do
            local w = win:get(part .. i)
            if w then
                ui.set_color(w, win:hover_color(w, base))
            end
        end
        if row.t == 'input' then
            local id, input = 'input:' .. row.key, inputs[row.key]
            local text
            if input:active() then
                -- keep the end in view while typing
                local typed = input.text
                text = WHITE .. (#typed > 50 and '~' .. typed:sub(-49) or typed) .. GOLD .. '_'
            elseif row.key == 'topic' and act.info().topic ~= '' then
                text = topic_text(act.info().topic)
            else
                text = DIM .. row.empty
            end
            set_text(id, text)
            local w = win:get(id)
            ui.set_color(w, input:active() and C.focus or win:hover_color(w, C.slot))
        end
    end
    for _, name in ipairs(TABS) do
        local w = win:get('tab:' .. name)
        set_text('tab:' .. name, (name == state.tab and GOLD or WHITE) .. name)
        ui.set_color(w, name == state.tab and C.active or win:hover_color(w, C.button))
    end
    ui.set_color(win:get('close'), win:hover_color(win:get('close'), C.button))

    if state.tab == 'Watch words' then
        local words = act.info().words
        for k = 1, WORDS_SHOWN do
            local word = words[k + words_scroll:get()]
            if word then
                set_text('word:' .. k, WHITE .. ui.short(word, 46))
            end
            ui.set_color(win:get('del:' .. k), win:hover_color(win:get('del:' .. k), C.button))
        end
        local track, thumb = win:get('track'), win:get('thumb')
        local dy, h = words_scroll:thumb(track.h, 20)
        win:resize(thumb, thumb.w, h)
        win:move(thumb, thumb.x, track.y + dy)
    end

    set_text('status', status_text())

    local over = win.hovered and win:get(win.hovered)
    local row = over and over.data and over.data.row and current[over.data.row]
    local key = typing()
    local help
    if os.clock() < state.msg_until then
        help = GOLD .. state.msg
    elseif key then
        help = WHITE .. 'Type, then press Enter to save. Esc cancels.'
    elseif over and over.data and over.data.delete then
        help = WHITE .. 'Stop watching for this text.'
    elseif row and row.help then
        help = WHITE .. row.help
    else
        help = DIM .. 'Point at a setting to see what it does. Click to change it.'
    end
    set_text('help', ui.wrap(help, ui.chars(W - 2 * PAD, 10), 2))
    win:apply_visibility()
end

-------------------------------------------------------------------- public

function Panel.tab(name)
    stop_typing()
    state.tab, state.confirm_until, state.msg_until = name, 0, 0
    build()
    render()
end

function Panel.is_open()
    return state.open
end

function Panel.open(tab)
    -- keep it reachable if the resolution changed or it was dragged off screen
    local p, ws = settings.panel.pos, windower.get_windower_settings() or {}
    p.x = math.max(0, math.min(p.x, (ws.ui_x_res or 1920) - W))
    p.y = math.max(0, math.min(p.y, (ws.ui_y_res or 1080) - TITLE_H))
    state.open = true
    state.tab = tab or (act.info().topic == '' and 'Setup') or state.tab
    win:open()
    build()
    render()
end

function Panel.close()
    stop_typing()
    state.open, state.reveal, state.confirm_until = false, false, 0
    win:close()
    win:clear()
end

function Panel.toggle()
    if state.open then
        Panel.close()
    else
        Panel.open()
    end
end

function Panel.refresh()
    render()
end

-- After a setting changed from a typed command.
function Panel.rebuild()
    if state.open and not typing() then
        build()
        render()
    end
end

function Panel.mouse(kind, x, y, delta)
    if Panel.button:mouse(kind, x, y, delta) then
        return true
    end
    if not state.open then
        return false
    end
    if kind == 1 and typing() then
        local over = win:inside(x, y) and win:widget_at(x, y)
        if not over or not tostring(over.id):find('^input:') then
            stop_typing()
            render()
        end
    end
    return win:mouse(kind, x, y, delta) == true
end

function Panel.keyboard(dik, down)
    local used = false
    for _, input in pairs(inputs) do
        -- every box hears Shift, but only the one being typed in uses the key
        used = input:key(dik, down) or used
    end
    return used
end

-- ctx: settings, save(), act (info, enable, set_topic, new_topic, test, mark_spot, clear_spot, add_word, remove_word,
-- log_info, log_enable, log_bind, log_paste, log_test, log_forget)
function Panel.init(ctx)
    settings, save, act = ctx.settings, ctx.save, ctx.act
    Panel.button = ui.launcher{
        name = 'MogMail', label = 'Mog', default_x = 710,
        pos = function() return settings.panel.button end,
        set_pos = function(p) settings.panel.button = p end,
        enabled = function() return settings.panel.show_button end,
        on_click = Panel.toggle,
        save = function() save() end,
    }
    Panel.button:refresh()
end

return Panel
