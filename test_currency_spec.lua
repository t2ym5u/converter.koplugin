local DIR = debug.getinfo(1, "S").source:sub(2):match("(.*[/\\])") or "./"
package.path = DIR .. "?.lua;" .. package.path

describe("currency", function()
    local C = require("currency")
    local function read(name)
        local f = assert(io.open(DIR .. name)); local s = f:read("*a"); f:close(); return s
    end

    it("parses the ECB daily feed", function()
        local t = assert(C.parse(read("test_ecb_sample.xml")))
        assert.equal("2026-11-03", t.date)
        assert.equal(1.1179, t.rates.USD)
        assert.equal(20275.02, t.rates.IDR)
        local n = 0; for _ in pairs(t.rates) do n = n + 1 end
        assert.equal(29, n)
        assert.is_true(C.valid(t))
    end)

    it("matches the bundled snapshot", function()
        local t = C.parse(read("test_ecb_sample.xml"))
        assert.same(t.rates, C.SNAPSHOT.rates)
        assert.equal(t.date, C.SNAPSHOT.date)
    end)

    it("accepts double quotes and attributes in any order", function()
        local xml = [[<Cube><Cube time="2027-01-04">
            <Cube rate="1.05" currency="USD"/><Cube currency="GBP" rate="0.85" />
            <Cube currency="JPY" rate="160"/><Cube currency="CHF" rate="0.95"/>
            <Cube currency="SEK" rate="11.2"/></Cube></Cube>]]
        local t = assert(C.parse(xml))
        assert.equal("2027-01-04", t.date)
        assert.equal(1.05, t.rates.USD)
        assert.equal(0.85, t.rates.GBP)
    end)

    it("rejects what is not a rate feed", function()
        assert.same({ nil, "empty" }, { C.parse("") })
        assert.same({ nil, "empty" }, { C.parse(nil) })
        assert.same({ nil, "no date" }, { C.parse("<html><body>Service unavailable</body></html>") })
        assert.same({ nil, "no rates" }, { C.parse("<Cube time='2026-01-01'><Cube currency='USD' rate='x'/></Cube>") })
    end)

    it("converts through the euro", function()
        local r = C.SNAPSHOT.rates
        assert.equal(1.1179, C.convert(1, "EUR", "USD", r))
        assert.is_true(math.abs(C.convert(1.1179, "USD", "EUR", r) - 1) < 1e-12)
        assert.is_true(math.abs(C.convert(1, "GBP", "USD", r) - 1.1179 / 0.83358) < 1e-12)
        assert.equal(5, C.convert(5, "CHF", "CHF", r))
        assert.is_nil(C.convert(1, "EUR", "XXX", r))
    end)

    it("prefers stored rates unless they are invalid or older than the snapshot", function()
        local newer = { date = "2027-02-01", rates = { USD = 1, GBP = 1, JPY = 1, CHF = 1, SEK = 1 } }
        assert.equal(newer, C.pick(newer))
        assert.equal(C.SNAPSHOT, C.pick({ date = "2025-01-01", rates = newer.rates }))
        assert.equal(C.SNAPSHOT, C.pick({ date = "2027-01-01", rates = { USD = -1 } }))
        assert.equal(C.SNAPSHOT, C.pick(nil))
        assert.equal(C.SNAPSHOT, C.pick("garbage"))
    end)

    it("lists the major currencies first", function()
        local codes = C.codes(C.SNAPSHOT.rates)
        assert.same({ "EUR", "USD", "GBP", "CHF", "JPY" }, { codes[1], codes[2], codes[3], codes[4], codes[5] })
        assert.equal(30, #codes)
        for _, c in ipairs(codes) do assert.is_string(C.NAMES[c], c) end
    end)
end)

-- Up to 1.0.9 screen.lua fetched the rates with verify = "none": anyone on
-- the same Wi-Fi could answer in the ECB's place (audit 2026-12-08). The
-- request now goes through tls.lua.
describe("currency.fetch", function()
    local C = require("currency")
    local TLS = dofile(DIR .. "tls.lua")
    local ltn12 = { sink = { table = function(t)
        return function(chunk) if chunk then t[#t + 1] = chunk end; return 1 end
    end } }
    -- LuaSec checks host names itself in this stand-in (no hook needed).
    local function https(reply)
        local h = { calls = {} }
        h.request = function(req)
            h.calls[#h.calls + 1] = req
            return reply(req)
        end
        return h
    end
    local function fetch(h)
        local ssl_mod = package.loaded.ssl
        package.loaded.ssl = { checkhostname = function() end }
        local r = { C.fetch{ https = h, ltn12 = ltn12, tls = TLS } }
        package.loaded.ssl = ssl_mod
        return r[1], r[2], r[3]
    end

    it("asks the ECB with certificate checks, never verify = none", function()
        local h = https(function(req) req.sink("<xml/>"); return 1, 200 end)
        local body = fetch(h)
        assert.equal("<xml/>", body)
        assert.equal(1, #h.calls)
        assert.equal(C.URL, h.calls[1].url)
        assert.are_not.equal("none", h.calls[1].verify)
        if TLS.caFile() then assert.equal("peer", h.calls[1].verify) end
    end)

    it("turns a refused certificate into a message with a date and time hint", function()
        local h = https(function() return nil, "certificate verify failed" end)
        local body, err, secure = fetch(h)
        assert.is_nil(body)
        assert.is_true(secure)
        assert.truthy(err:find("date and time", 1, true))
        h = https(function() error("hostname does not match certificate", 0) end)
        body, err, secure = fetch(h)
        assert.is_true(secure)
        assert.truthy(err:find("not the one expected", 1, true))
    end)

    it("keeps other errors as they are", function()
        local body, err, secure = fetch(https(function() return nil, "timeout" end))
        assert.is_nil(body); assert.equal("timeout", err); assert.is_nil(secure)
        body, err = fetch(https(function() return 1, 503 end))
        assert.is_nil(body); assert.equal("HTTP 503", err)
    end)

    it("is the only way screen.lua downloads: no verify = none left", function()
        local f = assert(io.open(DIR .. "screen.lua")); local s = f:read("*a"); f:close()
        assert.is_nil(s:find('verify%s*=%s*"none"'))
        assert.truthy(s:find("Currency.fetch", 1, true))
    end)

    it("only allows the host Currency.URL points at", function()
        assert.is_true(TLS.allowedUrl(C.URL))
    end)
end)
