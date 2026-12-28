-- MogMail: listens to the ntfy topic for replies sent from the phone.
-- Keeps one connection open and reads it a little each frame without waiting.

local net = require('net')

local stream = {}
stream.__index = stream

local CONNECT_TIMEOUT = 15
local QUIET_TIMEOUT = 150   -- ntfy sends keepalives, so longer silence means a dead line
local MAX_BUFFER = 65536

-- on_state(listening, problem) runs when a connection opens or fails.
function stream.new(link, on_message, on_state)
    return setmetatable({
        link = link, on_message = on_message, on_state = on_state or function() end,
        retry_at = 0, failures = 0,
    }, stream)
end

------------------------------------------------------------------ small JSON

local function utf8_char(code)
    if code < 0x80 then
        return string.char(code)
    elseif code < 0x800 then
        return string.char(0xC0 + math.floor(code / 0x40), 0x80 + code % 0x40)
    elseif code < 0x10000 then
        return string.char(0xE0 + math.floor(code / 0x1000),
            0x80 + math.floor(code / 0x40) % 0x40, 0x80 + code % 0x40)
    end
    return string.char(0xF0 + math.floor(code / 0x40000), 0x80 + math.floor(code / 0x1000) % 0x40,
        0x80 + math.floor(code / 0x40) % 0x40, 0x80 + code % 0x40)
end

local ESCAPES = {b = '\b', f = '\f', n = '\n', r = '\r', t = '\t'}
local value

local function skip(s, i)
    return s:match('^%s*()', i)
end

local function read_string(s, i)
    local out = {}
    i = i + 1
    while true do
        local plain, stop = s:match('^([^"\\]*)()', i)
        out[#out + 1] = plain
        local c = s:sub(stop, stop)
        if c == '"' then
            return table.concat(out), stop + 1
        elseif c ~= '\\' then
            error('unfinished string')
        end
        local e = s:sub(stop + 1, stop + 1)
        i = stop + 2
        if e == 'u' then
            local code = tonumber(s:match('^%x%x%x%x', i), 16)
            i = i + 4
            if code >= 0xD800 and code < 0xDC00 then
                local low = tonumber(s:match('^\\u(%x%x%x%x)', i) or '', 16)
                if low and low >= 0xDC00 and low < 0xE000 then
                    code = 0x10000 + (code - 0xD800) * 0x400 + (low - 0xDC00)
                    i = i + 6
                end
            end
            out[#out + 1] = utf8_char(code)
        else
            out[#out + 1] = ESCAPES[e] or e
        end
    end
end

local function read_group(s, i, close, keyed)
    local out = {}
    i = skip(s, i + 1)
    if s:sub(i, i) == close then
        return out, i + 1
    end
    while true do
        local key = #out + 1
        if keyed then
            key, i = read_string(s, skip(s, i))
            i = assert(s:match('^%s*:()', i))
        end
        out[key], i = value(s, i)
        i = skip(s, i)
        local c = s:sub(i, i)
        i = i + 1
        if c == close then
            return out, i
        elseif c ~= ',' then
            error('bad separator')
        end
    end
end

function value(s, i)
    i = skip(s, i)
    local c = s:sub(i, i)
    if c == '"' then
        return read_string(s, i)
    elseif c == '{' then
        return read_group(s, i, '}', true)
    elseif c == '[' then
        return read_group(s, i, ']', false)
    end
    local word, stop = s:match('^([%w%+%-%.]+)()', i)
    if word == 'true' then return true, stop end
    if word == 'false' or word == 'null' then return false, stop end
    return assert(tonumber(word)), stop
end

------------------------------------------------------------------ connection

function stream:close()
    if self.job then
        net.close_job(self.job)
        self.job = nil
    end
    self.listening = false
end

-- Forget everything, for a new topic or a new character.
function stream:reset()
    self:close()
    self.topic, self.since, self.last_time = nil, nil, nil
    self.retry_at, self.failures, self.problem = 0, 0, nil
end

function stream:fail(now, problem, wait)
    self:close()
    self.failures = self.failures + 1
    self.retry_at = now + (wait or math.min(60, 5 * 2 ^ math.min(self.failures - 1, 4)))
    self.problem = tostring(problem)
    self.on_state(false, self.problem, self.failures)
end

function stream:line(text)
    local ok, event = pcall(value, text, 1)
    if not ok or type(event) ~= 'table' then
        return
    end
    if event.event == 'open' then
        self.failures = 0
        self.offset = event.time - os.time() -- ntfy's clock compared to ours
        self.since = self.since or tostring(event.time)
        self.listening, self.problem = true, nil
        self.on_state(true)
    elseif event.event == 'message' and event.id ~= self.since then
        self.since = event.id
        event.age = os.time() + (self.offset or 0) - event.time
        self.on_message(event)
    end
end

local function take_lines(self, job, data)
    job.text = job.text .. data
    while true do
        local line, rest = job.text:match('^([^\n]*)\n(.*)$')
        if not line then
            break
        end
        job.text = rest
        self:line(line)
        if self.job ~= job then -- a message turned replies off
            return
        end
    end
end

-- Returns false if the reply is not something we can read.
local function parse(self, job)
    if not job.headers then
        local head, rest = job.raw:match('^(.-\r\n)\r\n(.*)$')
        if not head then
            return true
        end
        job.status = tonumber(head:match('^HTTP/%d%.%d (%d%d%d)'))
        job.headers, job.raw = true, rest
        job.chunked = head:lower():find('\r\ntransfer%-encoding:%s*chunked') ~= nil
        if job.status ~= 200 then
            return false
        end
    end
    if not job.chunked then
        local data = job.raw
        job.raw = ''
        take_lines(self, job, data)
        return true
    end
    while self.job == job do
        local size, start = job.raw:match('^(%x+)[^\r\n]*\r\n()')
        if not size then
            return true
        end
        size = tonumber(size, 16)
        if size == 0 then
            return false
        end
        if #job.raw < start + size + 1 then
            return true
        end
        local data = job.raw:sub(start, start + size - 1)
        job.raw = job.raw:sub(start + size + 2)
        take_lines(self, job, data)
    end
    return true
end

-- Call every frame while replies are on.
function stream:tick(now, topic)
    if topic ~= self.topic then
        self:reset()
        self.topic = topic
    end
    local job = self.job
    if not job then
        if now < self.retry_at then
            return
        end
        job = {
            step = 'start', raw = '', text = '', deadline = now + CONNECT_TIMEOUT,
            data = table.concat({
                'GET /' .. topic .. '/json' .. (self.since and ('?since=' .. self.since) or '') .. ' HTTP/1.1',
                'Host: ' .. self.link.host,
                'User-Agent: MogMail',
                'Connection: close',
                '', '',
            }, '\r\n'),
        }
        self.job = job
    end

    if job.step ~= 'receive' then
        local ok, err = net.step(self.link, job)
        if not ok or now > job.deadline then
            self:fail(now, err or 'timed out during ' .. job.step)
        elseif job.step == 'receive' then
            job.deadline = now + CONNECT_TIMEOUT -- until ntfy says the topic is open
        end
        return
    end

    local data, err, partial = job.conn:receive(4096)
    data = data or partial or ''
    if data ~= '' then
        job.raw = job.raw .. data
        local ok = parse(self, job)
        if self.job ~= job then
            return
        end
        if self.listening then
            job.deadline = now + QUIET_TIMEOUT
        end
        if not ok or #job.raw + #job.text > MAX_BUFFER then
            self:fail(now, job.status ~= 200 and 'ntfy answered with error ' .. tostring(job.status)
                or 'ntfy closed the connection', job.status ~= 200 and 60 or nil)
            return
        end
    end
    if err and not net.waiting(err) then
        self:fail(now, err)
    elseif now > job.deadline then
        self:fail(now, self.listening and 'ntfy went quiet'
            or 'connected, but ntfy never answered. Security software may be holding the connection')
    end
end

return stream
