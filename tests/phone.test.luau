-- The app on the phone, by its keys: the server browser, the mod check and
-- the saved looks. The plugin's side is played here.
local T = require("vise_test")

-- The last of each thing the app said (T.events holds more than one answer may).
local screen, said = nil, {}
vise.events.on("vibe_together:phone", function(m)
    if m.op == "show" then
        screen = m.screen
    end
end)
-- The plugin has answered (without VIbe, so the app opens on the screen).
vise.events.emit("vibe_together:phone_state", { available = false })
vise.events.on("vibe_together:servers", function(m)
    said[m.op] = m
    said.last = m
end)

local function shown(): any
    T.truthy(screen ~= nil, "nothing on the screen")
    return screen
end
local function chosen(): any
    local s = shown()
    return if s.selected ~= nil then s.rows[s.selected + 1] else nil
end
local function press(key: string)
    T.press(key)
    T.wait(60)
end
local function labels(): string
    local out = {}
    for _, r in ipairs(shown().rows) do
        table.insert(out, r.label .. (if r.detail then " = " .. tostring(r.detail) else ""))
    end
    return table.concat(out, "\n")
end
local function has(text: string)
    if not string.find(labels(), text, 1, true) then
        T.fail("not on the screen: " .. text .. "\n" .. labels())
    end
end
local function hasnt(text: string)
    if string.find(labels(), text, 1, true) then
        T.fail("on the screen: " .. text)
    end
end
local function to_row(label: string)
    for _ = 1, 60 do
        local r = chosen()
        if r ~= nil and string.sub(r.label, 1, #label) == label then
            return
        end
        press("DOWN")
    end
    T.fail("no row " .. label .. " in:\n" .. labels())
end
local function choose(label: string)
    -- From the top: the chosen row may be below it.
    for _ = 1, 60 do
        if chosen() == nil then
            break
        end
        press("UP")
    end
    to_row(label)
    press("ENTER")
end
local function asked(op: string): any
    return said[op]
end
local function answer(m)
    vise.events.emit("vibe_together:servers_state", m)
    T.wait(60)
end
local function list(rows, more)
    local m = {
        kind = "list", view = "browse", page = 0, pages = 3, total = 25, playing = 140, loading = false, loaded = true,
        error = "", mods_off = 0, rows = rows,
    }
    for k, v in pairs(more or {}) do
        m[k] = v
    end
    answer(m)
end
local RACE = { id = "vi-2", name = "Drift Club", p = "vimp", platform = "VI:MP", mode = "racing", players = 30, max = 64, access = "" }
local CITY = { id = "fm-1", name = "RP City", p = "fastermp", platform = "FasterMP", mode = "roleplay", players = 72, max = 1000, access = "whitelist" }
local function details(of, more)
    local m = {
        kind = "details", desc = "Drift and drag racing every night, with a garage for each player and a scoreboard.", langs = "EN DE",
        version = "", addr = "203.0.113.5:7788", official = false, how = "game", favourite = false, mine = false,
    }
    for _, t in ipairs({ of, more or {} }) do
        for k, v in pairs(t) do
            m[k] = v
        end
    end
    answer(m)
end
local function check(more)
    local m = { kind = "check", id = "vi-2", way = "game", have = "0.4.0", need = "0.3.9", said = true, resources = 12, restart = false, count = 0, mods = {} }
    for k, v in pairs(more) do
        m[k] = v
    end
    m.count = #m.mods
    answer(m)
end

T.test("opens on Servers and asks for the list", function()
    T.wait(200)
    press("F8")
    T.equal(table.concat(shown().tabs, " "), "Servers Lobby Character")
    T.equal(shown().tab, 0)
    T.equal(asked("browse").view, "browse")
    has("Asking PortWatch")
    list({ CITY, RACE })
    has("RP City = FasterMP · 72/1000")
    has("25 servers · 140 playing")
    has("Page")
end)

T.test("the views have PortWatch's names, and pages turn", function()
    to_row("View")
    T.equal(table.concat(chosen().choices, "|"), "Browse|Favourites|My servers")
    to_row("Page")
    press("RIGHT")
    T.equal(asked("browse").page, 1)
    list({ RACE }, { page = 1 })
    T.equal(chosen().label, "Page")
end)

T.test("filters go to the plugin and start at the first page", function()
    choose("Filters")
    to_row("Platform")
    press("RIGHT")
    press("RIGHT")
    to_row("Mode")
    press("RIGHT")
    press("RIGHT")
    press("RIGHT")
    to_row("Open to all")
    press("ENTER")
    local q = asked("browse")
    T.equal(q.platform, "vimp")
    T.equal(q.mode, "racing")
    T.equal(q.open, true)
    T.equal(q.page, 0)
    list({ RACE }, { total = 1, pages = 1, playing = 30 })
    choose("Show 1 server")
    has("Filters = VI:MP · Racing · Open")
end)

T.test("a server's page, and a clean join goes straight in", function()
    choose("Drift Club")
    T.equal(asked("details").id, "vi-2")
    details(RACE)
    has("Drift Club")
    has("Mode = Racing")
    has("Players = 30/64")
    has("Language = EN DE")
    has("Drift and drag racing every night, with a")
    choose("Favourite")
    T.equal(asked("favourite").on, true)
    said = {}
    choose("Join now")
    T.equal(asked("join").checked, nil)
    answer({ kind = "looking", id = "vi-2" })
    has("Asking the server which mods it takes")
    check({})
    T.equal(asked("join").checked, true)
end)

T.test("mods the server refuses are chosen to go off, others are not", function()
    details(RACE)
    choose("Join now")
    answer({ kind = "looking", id = "vi-2" })
    said = {}
    local menu = { file = "mods/menu.asi", name = "menu.asi", refused = true }
    local map = { file = "plugins/map.asi", name = "map.asi", refused = false }
    check({ mods = { menu, map } })
    T.equal(asked("join"), nil)
    has("Not on this server's list")
    has("Your other mods")
    has("Turn off 1 mod")
    choose("map.asi")
    has("Turn off 2 mods")
    choose("map.asi")
    choose("Turn off 1 mod")
    T.equal(asked("mods_off").files, { "mods/menu.asi" })
    answer({ kind = "note", text = "1 mod off", ok = true })
    check({ mods = { map } })
    choose("Join now")
    T.equal(asked("join").checked, true)
end)

T.test("a mod that is still loaded asks for a restart", function()
    details(RACE)
    choose("Join now")
    answer({ kind = "looking", id = "vi-2" })
    check({ restart = true })
    has("Restart the game, then join this server.")
    hasnt("Join now")
    choose("Back")
end)

T.test("a server that needs a newer VI:MP goes to its launcher or its page", function()
    details(RACE)
    choose("Join now")
    answer({ kind = "looking", id = "vi-2" })
    check({ way = "link", have = "0.3.1", need = "0.4.0" })
    has("This server needs VI:MP 0.4.0 or newer.")
    has("The one in this game is 0.3.1.")
    has("Join with VI:MP's launcher")
    check({ way = "get", have = "" })
    has("VI:MP is not in this game.")
    choose("Get VI:MP")
    T.equal(asked("get").id, "vi-2")
    choose("Back")
end)

T.test("on a VI:MP server the tab is that server, and leaving is there", function()
    answer({ kind = "client", client = "ready", status = { state = "joined", server = "203.0.113.5:7788", players = 4, version = "0.4.0" } })
    has("On a VI:MP server")
    has("Players = 4")
    choose("Leave server")
    T.truthy(asked("leave") ~= nil)
    answer({ kind = "client", client = "ready", status = { state = "idle", server = "", players = 0 } })
    hasnt("On a VI:MP server")
end)

T.test("mods still off can be put back from the list", function()
    press("BACKSPACE")
    press("BACKSPACE")
    T.wait(100)
    if not string.find(labels(), "Filters", 1, true) then
        press("F8")
        press("F8")
    end
    list({ RACE }, { mods_off = 2 })
    choose("Turn my mods back on")
    T.truthy(asked("mods_on") ~= nil)
end)

T.test("Lobby is still there", function()
    for _ = 1, 40 do
        if chosen() == nil then
            break
        end
        press("UP")
    end
    press("RIGHT")
    T.equal(shown().tab, 1)
    has("Create")
    hasnt("VI:MP servers")
end)
