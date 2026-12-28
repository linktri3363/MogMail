-- MogMail: background HTTPS sender.
-- One request at a time, advanced a little each frame with non-blocking
-- sockets, so sending an alert never waits on the network.
-- The only blocking step is the address lookup, which runs when the addon loads
-- and, if a connection has failed since, on the next zone change.

local socket = require('socket')
local ssl = require('ssl')

local net = {}
net.__index = net

local TIMEOUT = 15      -- seconds allowed for one attempt
local MAX_ATTEMPTS = 2
local MAX_QUEUE = 20

function net.new(options)
    return setmetatable({
        host = options.host or 'ntfy.sh',
        port = options.port or 443,
        on_result = options.on_result or function() end,
        queue = {},
    }, net)
end

-- Looks up the server address. This can freeze the game for a moment, so call it
-- only on load and while zoning.
function net:resolve()
    self.ip = socket.dns.toip(self.host) or self.ip
    self.stale = self.ip == nil
    return self.ip
end

local function header(value)
    return (tostring(value):gsub('[^\32-\126]', ''))
end

-- alert: {topic, title, body, priority, tags, click}
function net:push(alert)
    if #self.queue >= MAX_QUEUE then
        return false
    end
    local body = alert.body
    self.queue[#self.queue + 1] = {
        attempts = 0,
        alert = alert,
        data = table.concat({
            'POST /' .. header(alert.topic) .. ' HTTP/1.1',
            'Host: ' .. self.host,
            'User-Agent: MogMail',
            'Title: ' .. header(alert.title),
            'Priority: ' .. header(alert.priority or 3),
            'Tags: ' .. header(alert.tags or 'incoming_envelope'),
            'Content-Type: text/plain; charset=utf-8',
            alert.click and ('Click: ' .. header(alert.click)) or 'Cache: yes',
            'Content-Length: ' .. #body,
            'Connection: close',
            '',
            body,
        }, '\r\n'),
    }
    return true
end

-- Older LuaSec builds only know the version-specific protocol names.
local context
local function get_context()
    if context then
        return context
    end
    local err
    for _, protocol in ipairs({'any', 'tlsv1_2', 'sslv23'}) do
        local ok, result, message = pcall(ssl.newcontext, {
            mode = 'client',
            protocol = protocol,
            verify = 'none',
            options = {'all', 'no_sslv2', 'no_sslv3'},
        })
        if ok and result then
            context = result
            return context
        end
        err = ok and message or result
    end
    return nil, err
end

local function waiting(err)
    return err == 'timeout' or err == 'wantread' or err == 'wantwrite'
end

local steps = {}

function steps.start(self, job)
    if not self.ip then
        self.stale = true
        return nil, 'could not find ' .. self.host
    end
    job.conn = socket.tcp()
    job.conn:settimeout(0)
    job.conn:connect(self.ip, self.port)
    job.step = 'connect'
    return true
end

function steps.connect(self, job)
    local _, writable = socket.select(nil, {job.conn}, 0)
    if not writable[job.conn] then
        return true
    end
    if not job.conn:getpeername() then
        return nil, 'connection refused'
    end
    local ctx, err = get_context()
    if not ctx then
        return nil, err
    end
    local secure
    secure, err = ssl.wrap(job.conn, ctx)
    if not secure then
        return nil, err
    end
    job.conn = secure
    if secure.sni then
        secure:sni(self.host)
    end
    secure:settimeout(0)
    job.step = 'handshake'
    return true
end

function steps.handshake(self, job)
    local ok, err = job.conn:dohandshake()
    if ok then
        job.step = 'send'
        job.sent = 0
    elseif not waiting(err) then
        return nil, err
    end
    return true
end

function steps.send(self, job)
    local last, err, partial = job.conn:send(job.data, job.sent + 1)
    job.sent = last or partial or job.sent
    if last then
        job.step = 'receive'
        job.reply = ''
    elseif not waiting(err) then
        return nil, err
    end
    return true
end

function steps.receive(self, job)
    local data, err, partial = job.conn:receive(256)
    job.reply = job.reply .. (data or partial or '')
    local status = job.reply:match('^HTTP/%d%.%d (%d%d%d)')
    if status then
        job.status = tonumber(status)
        job.step = 'done'
    elseif not data and not waiting(err) then
        return nil, err
    end
    return true
end

local function close(job)
    if job.conn then
        pcall(job.conn.close, job.conn)
        job.conn = nil
    end
end

-- Shared with stream.lua.
net.close_job = close
net.waiting = waiting

function net.step(self, job)
    local called, ok, err = pcall(steps[job.step], self, job)
    if not called then
        ok, err = nil, ok
    end
    if not ok then
        self.stale = true -- the address may have changed
    end
    return ok, err
end

function net:finish(ok, message)
    local job = table.remove(self.queue, 1)
    close(job)
    self.on_result(ok, message, job.alert)
end

-- Call every frame.
function net:tick(now)
    local job = self.queue[1]
    if not job then
        return
    end
    if not job.step then
        job.step = 'start'
        job.attempts = job.attempts + 1
        job.deadline = now + TIMEOUT
    end

    local ok, err = net.step(self, job)
    if ok and job.step ~= 'done' and now > job.deadline then
        ok, err = nil, 'timed out'
    end

    if not ok then
        close(job)
        job.step = nil
        self.stale = true
        if job.attempts >= MAX_ATTEMPTS then
            self:finish(false, tostring(err))
        end
    elseif job.step == 'done' then
        if job.status >= 200 and job.status < 300 then
            self:finish(true)
        elseif job.status == 429 then
            self:finish(false, 'ntfy says too many alerts, try again later')
        else
            self:finish(false, 'ntfy answered with error ' .. job.status)
        end
    end
end

function net:close()
    for _, job in ipairs(self.queue) do
        close(job)
    end
    self.queue = {}
end

return net
