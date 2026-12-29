-- VIbe-Roster's slots: each keeps a character of its own, made of the preset and everything chosen on it.
local T = require("vise_test")
local MAN = "a_m_o_aa_golfer_sport_mixed_mid_00"

local function start(extra: { [string]: any }?)
    T.reset()
    T.fake("STREAMING::IS_MODEL_VALID", "b", true)
    T.fake("STREAMING::IS_MODEL_A_PED", "b", true)
    local seed: { [string]: any } = { oc_on = true, oc_model = MAN, oc_xchar_target = 2, oc_body_1 = { fat = 4 } }
    for k, v in pairs(extra or {}) do
        seed[k] = v
    end
    T.storage_seed("vibe_together", seed)
    T.reload("vibe_together")
    vise.events.emit("xchar:ready", { version = "0.8.0", max_slots = 2 })
    T.wait(200)
    T.clear_events()
end

-- The last character sent for a slot.
local function sent(slot: number): any
    local last = nil
    for _, e in ipairs(T.events("xchar:set_slot")) do
        if e.payload.slot == slot then
            last = e.payload
        end
    end
    return last
end

T.test("an empty slot gets nothing until something is chosen for it", function()
    start()
    T.wait(11000)
    T.equal(sent(3), nil)
    T.equal(sent(4), nil)
end)

T.test("a slot gets the preset itself with its body", function()
    start()
    vise.events.emit("xchar:open_creator", { slot = 4 })
    T.wait(5500)
    local s = sent(4)
    T.truthy(s, "slot 4 was sent")
    T.equal(s.model, MAN)
    T.equal(s.sex, "male")
    T.truthy(string.find(s.body, "fat", 1, true), "with the body chosen")
    T.equal(sent(3), nil)
end)

T.test("the two slots keep different characters", function()
    start()
    vise.events.emit("xchar:open_creator", { slot = 4 })
    T.wait(5500)
    vise.events.emit("xchar:open_creator", { slot = 3 })
    T.wait(5500)
    T.clear_events()
    T.wait(5500)
    T.equal(sent(3).body, "", "slot 3 starts with nothing changed")
    T.truthy(string.find(sent(4).body, "fat", 1, true), "slot 4 kept its own body")
    vise.events.emit("xchar:open_presets", { slot = 4 })
    T.wait(5500)
    T.clear_events()
    T.wait(5500)
    T.equal(sent(3).body, "", "slot 3 did not take slot 4's body")
end)

T.test("both characters are there after a restart", function()
    start({ oc_slots = {
        ["3"] = { name = "One", model = "a_f_y_beach_01", body = {}, dress = {}, text = "skin 10" },
        ["4"] = { name = "Test", model = MAN, body = { fat = 4 }, dress = {}, text = "fat 0.20" },
    } })
    T.wait(5500)
    T.equal(sent(3).name, "One")
    T.equal(sent(3).model, "a_f_y_beach_01")
    T.equal(sent(3).sex, "female")
    T.equal(sent(4).model, MAN)
end)

T.test("the story character never takes a slot's look", function()
    start()
    vise.events.emit("xchar:open_creator", { slot = 4 })
    T.wait(11000)
    local n = 0
    for _, e in ipairs(T.events("vibe_together:story")) do
        n += 1
        T.equal(e.payload.on, false)
    end
    T.truthy(n > 0)
end)

-- The editor itself: its tabs, its keys and the phone.
local screen: any = nil
vise.events.on("vibe_together:phone", function(m)
    if m.op == "show" then
        screen = m.screen
    end
end)
local function labels(): string
    local out = {}
    for _, r in ipairs(screen.rows) do
        table.insert(out, r.label)
    end
    return "\n" .. table.concat(out, "\n") .. "\n"
end
local function has(text: string, want: boolean)
    T.equal(string.find(labels(), "\n" .. text .. "\n", 1, true) ~= nil, want, text .. " in:" .. labels())
end
local function catalog()
    vise.events.emit("vibe_together:body_catalog", { version = 3, pairs = "Waist", face = "nose_b|Nose bridge|-1|1|0|mm", jiggle = "",
        fit = "top|Top fit|0|2|0|cm", kinds = "0|T-Shirts & Tops|1|0\n31|Hairstyles|1|1\n36|Makeup|1|1\n37|Nails|1|1\n39|Piercings & Earrings|1|1\n41|Chest Hair|1|1" })
    T.wait(200)
end
local function press(key: string)
    T.press(key)
    T.wait(60)
end
local function open_editor()
    start()
    vise.events.emit("vibe_together:phone_state", { available = false })
    catalog()
    vise.events.emit("xchar:open_creator", { slot = 4 })
    T.wait(300)
end

T.test("three tabs, each with its own options", function()
    open_editor()
    T.equal(screen.rows[1].choices, { "Character", "Body", "Clothing" })
    has("Character slot", true)
    has("Preset", true)
    has("Save this look", true)
    has("Body fat", false)
    press("DOWN")
    press("RIGHT")
    for _, l in ipairs({ "Body fat", "Nose bridge", "Hairstyles", "Makeup", "Nails", "Piercings & Earrings", "Chest Hair" }) do
        has(l, true)
    end
    for _, l in ipairs({ "T-Shirts & Tops", "Top fit", "Character slot" }) do
        has(l, false)
    end
    press("RIGHT")
    has("T-Shirts & Tops", true)
    has("Top fit", true)
    for _, l in ipairs({ "Hairstyles", "Makeup", "Nails", "Chest Hair", "Body fat" }) do
        has(l, false)
    end
end)

T.test("D-Pad Up never closes the editor", function()
    open_editor()
    T.clear_events()
    vise.events.emit("xchar:open_phone", {})
    T.pad_press("DPAD_UP")
    T.wait(300)
    for _, e in ipairs(T.events("xchar:editing")) do
        T.equal(e.payload.on, 1, "still open")
    end
    press("DOWN")
    T.truthy(screen.selected ~= nil, "still takes keys")
end)

T.test("Roster hears when the editor opens and closes", function()
    open_editor()
    T.clear_events()
    T.wait(5500)
    T.equal(T.events("xchar:editing")[1].payload.on, 1, "said again while open")
    T.clear_events()
    for _ = 1, 3 do
        press("BACKSPACE")
    end
    T.wait(200)
    local e = T.events("xchar:editing")
    T.equal(e[#e].payload.on, 0)
end)
