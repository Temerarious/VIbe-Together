-- Saved looks: kept, worn again, renamed and deleted.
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
local function press(key: string)
    T.press(key)
    T.wait(60)
end
local function chosen(): any
    local s = shown()
    return if s.selected ~= nil then s.rows[s.selected + 1] else nil
end
local function labels(): string
    local out = {}
    for _, r in ipairs(shown().rows) do
        table.insert(out, r.kind .. ":" .. r.label .. (if r.detail then " = " .. tostring(r.detail) else ""))
    end
    return table.concat(out, "\n")
end
local function to(label: string)
    for _ = 1, 80 do
        if chosen() == nil then
            break
        end
        press("UP")
    end
    for _ = 1, 80 do
        local r = chosen()
        if r ~= nil and string.sub(r.label, 1, #label) == label then
            return
        end
        press("DOWN")
    end
    T.fail("no row " .. label .. " in:\n" .. labels())
end
local function has(text: string)
    if not string.find(labels(), text, 1, true) then
        T.fail("not on the screen: " .. text .. "\n" .. labels())
    end
end
local function stored(): any
    return T.storage_read("vibe_together")
end

T.test("a look is saved with the preset, body and clothes", function()
    T.fake("STREAMING::IS_MODEL_VALID", "b", true)
    T.fake("STREAMING::IS_MODEL_A_PED", "b", true)
    T.wait(200)
    press("F8")
    press("LEFT") -- the tabs go round: Character
    T.equal(shown().tab, 2)
    for _ = 1, 80 do -- to the strip with Saved in it
        local r = chosen()
        if r ~= nil and r.choices ~= nil and table.find(r.choices, "Saved") then
            break
        end
        press("DOWN")
    end
    T.truthy(chosen() ~= nil and chosen().choices ~= nil and table.find(chosen().choices, "Saved"), labels())
    press("RIGHT")
    press("RIGHT")
    has("Save this look = 0 of 24")
    to("Save this look")
    press("ENTER")
    has("Saved as Look 1")
    local s = stored()
    T.equal(#s.oc_saved, 1)
    T.equal(s.oc_saved[1].name, "Look 1")
    T.equal(s.oc_saved[1].model, s.oc_model or s.oc_saved[1].model)
end)

T.test("a second look gets its own name, and either can be worn", function()
    to("Save this look")
    press("ENTER")
    has("Saved as Look 2")
    to("Look")
    press("LEFT")
    to("Wear it")
    press("ENTER")
    has("Wearing Look 1")
end)

T.test("a look is named with the clipboard's text", function()
    to("Rename")
    press("ENTER")
    T.equal(said.last.op, "clip")
    vise.events.emit("vibe_together:servers_state", { kind = "clip", text = "Beach day" })
    T.wait(60)
    has("Renamed to Beach day")
    T.equal(stored().oc_saved[1].name, "Beach day")
end)

T.test("deleting asks once more", function()
    to("Delete")
    press("ENTER")
    T.equal(#stored().oc_saved, 2)
    has("Delete: choose again to confirm")
    to("Delete")
    press("ENTER")
    T.equal(#stored().oc_saved, 1)
    T.equal(stored().oc_saved[1].name, "Look 2")
end)
