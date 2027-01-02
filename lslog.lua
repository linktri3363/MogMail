-- MogMail: keeps a running log of one linkshell's chat in a Discord channel,
-- through a Discord webhook (a private link that can only post to that channel).
-- It is tied to one character and one linkshell by name, so chat from a different
-- linkshell, or from your other characters, can't end up in a shared channel.
-- Only linkshell chat ever comes through here. Tells and alerts never do.

local net = require('net')

local lslog = {}
lslog.__index = lslog

local SELF_MODE, OTHER_MODE = 6, 14  -- main linkshell: lines you say, lines others say
local EVERY = 5               -- seconds between posts; Discord allows about 30 a minute
local MAX_POST = 1900         -- Discord's limit is 2000 characters
local MAX_LINE = 400
local MAX_HELD = 500          -- lines kept while Discord can't be reached
local RETRY = {5, 15, 30, 60} -- seconds to wait after each failure in a row
local QUIET = 4 + 4096        -- no link previews, no notification sound
local AGENT = 'DiscordBot (https://github.com/linktri3363/MogMail, 1)'

local NONE = '-' -- an empty setting would not load back as text

---------------------------------------------------------------------- text

-- Drops any byte that isn't part of a whole UTF-8 character. Discord refuses a
-- whole post over one bad byte.
local function valid_utf8(text)
    local out, i = {}, 1
    while i <= #text do
        local b = text:byte(i)
        local size = b < 128 and 1 or b >= 194 and b < 224 and 2 or b >= 224 and b < 240 and 3
            or b >= 240 and b < 245 and 4 or 0
        local char = text:sub(i, i + size - 1)
        if size > 0 and #char == size and not char:find('[^\128-\191]', 2) then
            out[#out + 1] = char
            i = i + size
        else
            i = i + 1
        end
    end
    return table.concat(out)
end

-- Shows chat exactly as typed: no accidental bold or spoilers, and links still work.
local function escape(text)
    return (text:gsub('%S+', function(word)
        if word:find('^https?://') then
            return word
        end
        return (word:gsub('[\\%*_~`|<>%[%]#@]', '\\%0'))
    end))
end

local function json(text)
    return '"' .. text:gsub('[%c"\\]', function(c)
        return ('\\u%04x'):format(c:byte())
    end) .. '"'
end

-- Returns the path to post to, or nil if this isn't a Discord webhook link.
function lslog.parse(link)
    link = tostring(link or ''):match('^%s*<?(.-)>?%s*$')
    local host, rest = link:match('^https://([%w%.]+)/api/(.+)$')
    if not host or not ({['discord.com'] = true, ['discordapp.com'] = true,
            ['ptb.discord.com'] = true, ['canary.discord.com'] = true})[host] then
        return
    end
    rest = rest:gsub('^v%d+/', '')
    local id, token, query = rest:match('^webhooks/(%d+)/([%w_-]+)/?(.*)$')
    if not id then
        return
    end
    local thread = query:match('^%?thread_id=(%d+)$')
    if query ~= '' and not thread then
        return
    end
    return '/api/webhooks/' .. id .. '/' .. token .. (thread and '?thread_id=' .. thread or '')
end

--------------------------------------------------------------------- object

-- ctx: settings {enabled, character, shell}, save(), say(text), clean(text),
--      shorten(text, limit), path (file holding the link), host, port (for testing)
function lslog.new(ctx)
    local self = setmetatable({
        ctx = ctx, settings = ctx.settings,
        lines = {}, missed = 0, next_post = 0, failures = 0, round = 0,
    }, lslog)
    self.sender = net.new({
        host = ctx.host or 'discord.com', port = ctx.port, attempts = 1,
        on_result = function(...) self:result(...) end,
    })
    local file = io.open(ctx.path, 'r')
    if file then
        local text = file:read('*a'):gsub('^\239\187\191', '')
        file:close()
        self.target = lslog.parse(text)
        if not self.target and text:find('%S') then
            ctx.say('data/discord.txt should hold only your Discord webhook link.')
        end
    end
    if self:running() then
        self.sender:resolve()
    end
    return self
end

function lslog:running()
    return self.settings.enabled and self.target ~= nil and self:is_bound()
end

function lslog:is_bound()
    return self.settings.shell ~= NONE and self.settings.character ~= NONE
end

-- The name of the main linkshell. The game can leave it blank while zoning, so
-- the last one seen on this character counts until then.
function lslog:current()
    local player = windower.ffxi.get_player()
    if not player then
        return
    end
    if self.seen_on ~= player.name then
        self.seen_on, self.seen = player.name, nil
    end
    if type(player.linkshell) == 'string' and player.linkshell ~= '' then
        self.seen = player.linkshell
    end
    return player.name, self.seen
end

function lslog:incoming(original, mode)
    if (mode ~= SELF_MODE and mode ~= OTHER_MODE) or not self:running() then
        return
    end
    local character, shell = self:current()
    if character ~= self.settings.character or shell ~= self.settings.shell then
        return
    end
    local text = self.ctx.clean(original)
    local name, message = text:match('^%[1%]%s*<(%a+)>%s*(.+)$')
    if not name then
        name, message = text:match('^<(%a+)>%s*(.+)$')
    end
    if not name then
        return
    end
    message = escape(valid_utf8(self.ctx.shorten(message, MAX_LINE)))
    -- <t:...:t> shows as the time in each reader's own time zone.
    self.lines[#self.lines + 1] = ('<t:%d:t> **%s:** %s'):format(os.time(), name, message)
    if #self.lines > MAX_HELD then
        table.remove(self.lines, 1)
        self.missed = self.missed + 1
    end
end

-- Throws away lines not posted yet.
function lslog:drop()
    self.lines, self.missed, self.round = {}, 0, self.round + 1
end

function lslog:post(content, info)
    local body = '{"content":' .. json(content) .. ',"flags":' .. QUIET .. ',"allowed_mentions":{"parse":[]}}'
    self.busy = true
    self.sender:request(self.target, {
        'User-Agent: ' .. AGENT,
        'Content-Type: application/json',
    }, body, info)
end

function lslog:tick(now)
    self:current()
    self.now = now
    self.sender:tick(now)
    if self.busy or now < self.next_post or not self.target then
        return
    end
    if self.testing then
        self.testing = nil
        self:post('Kupo! MogMail is connected to this channel.', {test = true})
        return
    end
    if #self.lines == 0 or not self:running() then
        return
    end
    local out, size, count = {}, 0, 0
    if self.missed > 0 then
        out[1] = '*(' .. self.missed .. ' earlier lines could not be saved)*'
        size = #out[1] + 1
    end
    for _, line in ipairs(self.lines) do
        if size + #line + 1 > MAX_POST then
            break
        end
        out[#out + 1] = line
        size, count = size + #line + 1, count + 1
    end
    local batch = {missed = self.missed, round = self.round}
    for i = 1, count do
        batch[i] = table.remove(self.lines, 1)
    end
    self.missed = 0
    self:post(table.concat(out, '\n'), batch)
end

function lslog:put_back(batch)
    if batch.test or batch.round ~= self.round then
        return -- turned off or moved to another linkshell since
    end
    for i = #batch, 1, -1 do
        table.insert(self.lines, 1, batch[i])
    end
    self.missed = self.missed + batch.missed
end

function lslog:result(ok, message, batch, status, retry_after)
    self.busy = false
    self.next_post = self.now + EVERY
    if ok then
        if self.failures >= 2 and not batch.test then
            self.ctx.say('The linkshell log is working again, kupo!')
        end
        self.failures, self.problem = 0, nil
    elseif status == 401 or status == 403 or status == 404 then
        self.problem = 'Discord says that link no longer works'
        self.settings.enabled = false
        self.ctx.save()
        self:drop()
        self.ctx.say('Linkshell log stopped. ' .. self.problem .. '. Make a new webhook and paste it in (//mm, Discord tab).')
    elseif status == 400 then
        self.problem = 'Discord refused a message'
        self.ctx.say('Kupo... Discord refused some linkshell lines, so they were skipped.')
    else
        self:put_back(batch)
        if status == 429 then
            self.next_post = self.now + math.max(EVERY, math.min(retry_after or 30, 600))
        else
            self.failures = self.failures + 1
            self.next_post = self.now + RETRY[math.min(self.failures, #RETRY)]
            self.problem = message
            if self.failures == 2 then
                self.ctx.say('Kupo... the linkshell log can\'t reach Discord (' .. message .. '). Still trying.')
            end
        end
    end
    if batch.test and self.ctx.on_test then
        self.ctx.on_test(ok and 'Test posted, kupo! Check your Discord channel.'
            or 'The test did not go out: ' .. (self.problem or message))
    end
end

-- The loading screen hides the address lookup.
function lslog:zoned()
    if self.sender.stale and self:running() then
        self.sender:resolve()
    end
end

------------------------------------------------------------------- actions
-- Each returns a line to show.

function lslog:set_link(link)
    local target = lslog.parse(link)
    if not target then
        return 'That is not a Discord webhook link. In Discord, click Copy Webhook URL, then try again.'
    end
    local file = io.open(self.ctx.path, 'w')
    if not file then
        return 'Kupo... could not write data/discord.txt.'
    end
    file:write('https://discord.com', target, '\n')
    file:close()
    self:clear()
    self.target = target
    return 'Link saved, kupo! Now send a test.'
end

function lslog:clear()
    self.sender:close()
    self:drop()
    self.failures = 0
    self.busy, self.testing, self.problem = false, nil, nil
    self.next_post = 0
end

function lslog:forget_link()
    self:clear()
    self.target = nil
    self.settings.enabled = false
    self.ctx.save()
    os.remove(self.ctx.path)
    return 'Discord link removed. The linkshell log is off.'
end

function lslog:test()
    if not self.target then
        return 'Paste your Discord webhook link first.'
    end
    if not self.sender.ip then
        self.sender:resolve()
    end
    self.testing = true
    return 'Posting a test to your Discord channel...'
end

function lslog:bind()
    local character, shell = self:current()
    if not shell then
        return nil, 'Equip the linkshell in your main slot (linkshell 1) first.'
    end
    self.settings.character, self.settings.shell = character, shell
    self:drop()
    self.ctx.save()
    return true, ('The log will follow %s on %s.'):format(shell, character)
end

function lslog:enable(on)
    if not on then
        self.settings.enabled = false
        self:drop()
        self.ctx.save()
        return 'Linkshell log is off.'
    end
    if not self.target then
        return 'Paste your Discord webhook link first.'
    end
    if not self:is_bound() then
        local ok, message = self:bind()
        if not ok then
            return message
        end
    end
    if not self.sender.ip then
        self.sender:resolve()
    end
    self.problem, self.failures = nil, 0
    self.settings.enabled = true
    self.ctx.save()
    return ('Now logging %s chat to Discord from %s.'):format(self.settings.shell, self.settings.character)
end

-- What the log is doing right now, and whether that is good, for the status line.
function lslog:state()
    if not self.target then
        return 'needs a Discord link', 'idle'
    elseif not self.settings.enabled then
        return self.problem or 'off', self.problem and 'bad' or 'idle'
    elseif self.problem then
        return self.problem, 'bad'
    end
    local character, shell = self:current()
    if character ~= self.settings.character then
        return 'waiting for ' .. self.settings.character, 'wait'
    elseif shell ~= self.settings.shell then
        return 'waiting for ' .. self.settings.shell .. ' to be linkshell 1', 'wait'
    end
    return 'logging', 'good'
end

function lslog:close()
    self.sender:close()
end

return lslog
