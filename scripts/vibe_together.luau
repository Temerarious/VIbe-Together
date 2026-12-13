--!nonstrict
-- VIbe Together: lobbies from the phone, and the other players in your world.
--
-- The VIbe app on the phone (or F7) opens the app: Join a lobby (the lobbies on
-- your network, or a join code you copied), or Create one (player limit, shown
-- on your network or code only). In a lobby the host can copy the join code,
-- change the player limit, remove players and close the lobby; others leave.
--
-- The networking is the plugin's (plugins/vibe-together.asi). This script
-- talks to it over VISE's event bus, sends where you are 20 times a second,
-- and shows each other player as a copy that follows them.
--
-- Needs `enable_overlay = true` in vise.ini for the app's screens.

local GameUI = require("game_ui")
local PhoneApp = require("phone_app")
local NpcDirector = require("npc_director")

local CMD = "vibe_together:cmd"
local APP_KEY = "F7"
local SEND_EVERY = 0.05
local LOOK_EVERY = 3.0
-- In this game build GET_ENTITY_HEADING and SET_ENTITY_HEADING use radians;
-- the network carries degrees.
local HEADING_IN_RADIANS = true
local RAD = 180.0 / math.pi

local function log(text: string)
    vise.log("VIbe Together: " .. text)
end

local function send(cmd)
    vise.events.emit(CMD, cmd)
end

-- ---------------------------------------------------------------------------
-- State from the plugin
-- ---------------------------------------------------------------------------

local state = { mode = "off", players = {}, found = {}, message = "" }
local looks = {} -- id -> { model, items }
local poses = {} -- id -> pose
local name = vise.storage.get("name")
if type(name) ~= "string" or #name == 0 then
    name = "Player"
end
local max_choice = vise.storage.get("max_players")
if type(max_choice) ~= "number" then
    max_choice = 8
end
local visible = vise.storage.get("visible") ~= false

send({ op = "set_name", name = name })

-- ---------------------------------------------------------------------------
-- The copies of other players
-- ---------------------------------------------------------------------------

local director = NpcDirector.Director.new({ auto_cleanup_on_unload = true, default_cleanup_mode = "delete" })
local copies = {} -- id -> { ped = handle?, model = string, pending = bool }

local function delete_copy(id)
    local c = copies[id]
    if c ~= nil and c.ped ~= nil then
        director:delete(c.ped)
    end
    copies[id] = nil
end

local function delete_all()
    for id, _ in pairs(copies) do
        delete_copy(id)
    end
    poses = {}
    looks = {}
end

local function to_game_heading(deg: number): number
    if HEADING_IN_RADIANS then
        return deg / RAD
    end
    return deg
end

local function from_game_heading(h: number): number
    if HEADING_IN_RADIANS then
        return h * RAD
    end
    return h
end

local function ensure_copy(id, p)
    local look = looks[id]
    if look == nil or type(look.model) ~= "string" then
        return nil -- until we know what they look like
    end
    local c = copies[id]
    if c ~= nil and c.model ~= look.model then
        delete_copy(id) -- they changed character
        c = nil
    end
    if c == nil then
        c = { ped = nil, model = look.model, pending = true }
        copies[id] = c
        director:spawn_async({
            model = look.model,
            x = p.x,
            y = p.y,
            z = p.z,
            heading = to_game_heading(p.h),
            snap_ground = false,
            invincible = true,
            block_non_temp_events = true,
            mission_entity = true,
            tag = "vibe_together",
        }, function(ped, err)
            local now = copies[id]
            if now ~= c then
                if ped ~= nil then
                    director:delete(ped)
                end
                return
            end
            c.pending = false
            if ped == nil then
                log("could not show player " .. tostring(id) .. ": " .. tostring(err))
                copies[id] = nil
            else
                c.ped = ped
            end
        end)
    end
    return c
end

local function place(ped, p)
    pcall(vise.native.call, "ENTITY::SET_ENTITY_COORDS_NO_OFFSET", "h,v3,b,b,b,f32->", ped, p.x, p.y, p.z, false, false, false, -1.0)
    pcall(vise.native.call, "ENTITY::SET_ENTITY_HEADING", "h,f32->", ped, to_game_heading(p.h))
end

local function update_copies()
    for id, p in pairs(poses) do
        local c = ensure_copy(id, p)
        if c ~= nil and c.ped ~= nil then
            place(c.ped, p)
        end
    end
end

-- ---------------------------------------------------------------------------
-- The local player
-- ---------------------------------------------------------------------------

local function player_ped()
    local ok, ped = pcall(vise.native.call, "PLAYER::PLAYER_PED_ID", "->h")
    if ok and vise.native.handle_valid(ped) then
        return ped
    end
    return nil
end

local send_acc = 0.0
local look_acc = LOOK_EVERY
local last_model = nil

local function send_me(dt: number)
    send_acc += dt
    look_acc += dt
    if send_acc < SEND_EVERY then
        return
    end
    send_acc = 0.0
    local ped = player_ped()
    if ped == nil then
        return
    end
    local ok, x, y, z = pcall(vise.native.call, "ENTITY::GET_ENTITY_COORDS", "h,b->v3", ped, true)
    if not ok then
        return
    end
    local ok_h, h = pcall(vise.native.call, "ENTITY::GET_ENTITY_HEADING", "h->f32", ped)
    local ok_v, vx, vy, vz = pcall(vise.native.call, "ENTITY::GET_ENTITY_VELOCITY", "h,i32->v3", ped, 0)
    local ok_c, in_car = pcall(vise.native.call, "PED::IS_PED_IN_ANY_VEHICLE", "h,b->b", ped, false)
    local flags = 0
    if ok_c and in_car then
        flags = bit32.bor(flags, 32)
    end
    send({
        op = "me",
        x = x,
        y = y,
        z = z,
        h = if ok_h then from_game_heading(h) else 0.0,
        vx = if ok_v then vx else 0.0,
        vy = if ok_v then vy else 0.0,
        vz = if ok_v then vz else 0.0,
        flags = flags,
    })
    if look_acc >= LOOK_EVERY then
        look_acc = 0.0
        local ok_m, model = pcall(vise.native.call, "ENTITY::GET_ENTITY_MODEL", "h->u64", ped)
        if ok_m and type(model) == "string" and model ~= last_model then
            last_model = model
            send({ op = "look", model = model, items = {} })
        end
    end
end

-- ---------------------------------------------------------------------------
-- The phone app
-- ---------------------------------------------------------------------------

local page = "home"
local app

local function go(to: string)
    page = to
    if to == "join" then
        send({ op = "scan" })
    end
end

local MAX_CHOICES = {}
for n = 2, 16 do
    table.insert(MAX_CHOICES, tostring(n))
end

local function players_header()
    return string.format("Players %d / %d", #(state.players or {}), state.max or 0)
end

local function rows_for_page()
    local rows = {}
    local function add(row)
        table.insert(rows, row)
    end
    local function message()
        if type(state.message) == "string" and #state.message > 0 then
            add({ kind = "info", label = state.message })
        end
    end
    local mode = state.mode
    if mode == "hosting" or mode == "joined" or mode == "joining" then
        page = "lobby"
    elseif page == "lobby" then
        page = "home"
    end

    if page == "home" then
        message()
        add({ kind = "info", label = "Playing as " .. name })
        add({ kind = "action", label = "Join a lobby", on_select = function() go("join") end })
        add({ kind = "action", label = "Create a lobby", on_select = function() go("create") end })
    elseif page == "join" then
        message()
        add({ kind = "header", label = if state.scanning then "Looking on your network…" else "On your network" })
        for _, l in ipairs(state.found or {}) do
            local detail = string.format("%d/%d", l.players, l.max)
            if not l.ok then
                detail = "other version"
            end
            add({
                kind = "action",
                label = l.name,
                detail = detail,
                on_select = function()
                    send({ op = "join_found", index = l.index })
                end,
            })
        end
        if #(state.found or {}) == 0 and not state.scanning then
            add({ kind = "info", label = "No lobbies found" })
        end
        add({ kind = "action", label = "Scan again", on_select = function() send({ op = "scan" }) end })
        add({ kind = "header", label = "Have a code?" })
        add({
            kind = "action",
            label = "Join with copied code",
            detail = "Ctrl+C the code first",
            on_select = function()
                send({ op = "paste_join" })
            end,
        })
        add({ kind = "action", label = "Back", on_select = function() go("home") end })
    elseif page == "create" then
        message()
        add({
            kind = "choice",
            label = "Player limit",
            choices = MAX_CHOICES,
            value = math.clamp(max_choice - 1, 1, #MAX_CHOICES),
            on_change = function(v)
                max_choice = v + 1
                vise.storage.set("max_players", max_choice)
            end,
        })
        add({
            kind = "toggle",
            label = "Show on my network",
            value = visible,
            on_change = function(v)
                visible = v == true
                vise.storage.set("visible", visible)
            end,
        })
        add({
            kind = "action",
            label = "Start lobby",
            on_select = function()
                send({ op = "host", lobby = name .. "'s lobby", max = max_choice, visible = visible })
            end,
        })
        add({ kind = "action", label = "Back", on_select = function() go("home") end })
    elseif page == "lobby" then
        message()
        if mode == "joining" then
            add({ kind = "info", label = "Joining…" })
            add({ kind = "action", label = "Cancel", on_select = function() send({ op = "leave" }) end })
            return rows
        end
        add({ kind = "header", label = tostring(state.lobby or "Lobby") })
        local hosting = mode == "hosting"
        if hosting then
            add({ kind = "info", label = "Code " .. tostring(state.code or "(no network)") })
            add({ kind = "action", label = "Copy join code", on_select = function() send({ op = "copy_code" }) end })
            add({
                kind = "choice",
                label = "Player limit",
                choices = MAX_CHOICES,
                value = math.clamp((state.max or 8) - 1, 1, #MAX_CHOICES),
                on_change = function(v)
                    send({ op = "set_max", max = v + 1 })
                end,
            })
        end
        add({ kind = "header", label = players_header() })
        for _, pl in ipairs(state.players or {}) do
            local tag = ""
            if pl.me then
                tag = "you"
            elseif pl.id == 1 then
                tag = "host"
            elseif type(pl.ping) == "number" then
                tag = tostring(pl.ping) .. " ms"
            end
            if hosting and not pl.me then
                add({
                    kind = "action",
                    label = "Remove " .. tostring(pl.name),
                    detail = tag,
                    on_select = function()
                        send({ op = "kick", id = pl.id })
                    end,
                })
            else
                add({ kind = "info", label = tostring(pl.name), detail = tag })
            end
        end
        if hosting then
            add({ kind = "uninstall", label = "Close lobby", on_select = function() send({ op = "close" }) end })
        else
            add({ kind = "uninstall", label = "Leave lobby", on_select = function() send({ op = "leave" }) end })
        end
    end
    return rows
end

app = PhoneApp.create_app({
    id = "vibe_together",
    title = "VIbe Together",
    subtitle = "Play together",
    rows = {},
    on_back = function()
        if page == "join" or page == "create" then
            go("home")
            app:set_rows(rows_for_page())
        else
            app.visible = false
        end
    end,
})
app.visible = false

local function refresh_rows()
    app:set_rows(rows_for_page())
end
refresh_rows()

local function open_app()
    if not vise.ui.available() then
        log("the app needs enable_overlay = true in vise.ini")
    end
    refresh_rows()
    app.visible = true
end

-- The app's tile on the phone's home screen, with the VIbe logo.
local tile_id = nil
local tile_retry = 0.0
local function add_tile(dt: number)
    if tile_id ~= nil then
        return
    end
    tile_retry -= dt
    if tile_retry > 0.0 then
        return
    end
    tile_retry = 10.0
    local id, err = GameUI.phone.app({
        id = "vibe_together",
        label = "VIbe Together",
        icon_path = "vibe_together/icon.png",
        on_open = function()
            open_app()
        end,
    })
    if type(id) == "number" then
        tile_id = id
    elseif err ~= nil then
        log("phone tile not yet: " .. tostring(err))
    end
end

-- ---------------------------------------------------------------------------
-- Events from the plugin
-- ---------------------------------------------------------------------------

vise.events.on("vibe_together:state", function(s)
    if type(s) ~= "table" then
        return
    end
    local was = state.mode
    state = s
    if (was == "hosting" or was == "joined") and s.mode == "off" then
        delete_all()
    end
    refresh_rows()
end)

vise.events.on("vibe_together:look", function(l)
    if type(l) == "table" and type(l.id) == "number" then
        looks[l.id] = l
    end
end)

vise.events.on("vibe_together:left", function(l)
    if type(l) ~= "table" then
        return
    end
    if l.all then
        delete_all()
    elseif type(l.id) == "number" then
        delete_copy(l.id)
        poses[l.id] = nil
        looks[l.id] = nil
    end
end)

vise.events.on("vibe_together:poses", function(p)
    if type(p) ~= "table" or type(p.list) ~= "table" then
        return
    end
    local seen = {}
    for _, e in ipairs(p.list) do
        if type(e.id) == "number" then
            poses[e.id] = e
            seen[e.id] = true
        end
    end
    for id, _ in pairs(poses) do
        if not seen[id] then
            poses[id] = nil
        end
    end
end)

-- ---------------------------------------------------------------------------
-- Every frame
-- ---------------------------------------------------------------------------

vise.on_tick(function(dt: number)
    if type(vise.gameui) == "table" and vise.gameui.available() then
        add_tile(dt)
    end
    GameUI.update()
    director:tick(dt)

    if vise.input.just_pressed(APP_KEY) then
        if app.visible then
            app.visible = false
        else
            open_app()
        end
    end
    if app.visible then
        app:handle_input()
    end

    if state.mode == "hosting" or state.mode == "joined" then
        if vise.native.available() then
            send_me(dt)
            update_copies()
        end
    end
end)

vise.ui.on_hud(function()
    if app.visible then
        app:draw()
    end
end)

vise.on_unload(function()
    send({ op = "leave" })
    delete_all()
end)

log("ready: open VIbe Together from the phone, or press " .. APP_KEY)
