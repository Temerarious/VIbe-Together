--!nonstrict
-- VIbe Together: lobbies from the phone, and the other players in your world.
--
-- The VIbe app on the phone (or F8) opens the app, in three tabs:
--   Servers    every multiplayer server on PortWatch's public list, by platform
--              and mode, with your favourites and your own servers;
--   Lobby      your own small lobby: join one (on your network, or by a copied
--              code) or create one. The host can copy the join code, change the
--              player limit, remove players and close the lobby; others leave;
--   Character  how you look, and the looks you have saved.
--
-- The networking is the plugin's (vibe-together.asi). This script
-- talks to it over the loader's event bus, sends where you are 20 times a second,
-- and shows each other player as a copy that follows them.
--
-- Runs on VISE (with `enable_overlay = true` in vise.ini for the app's screens)
-- or on ViceHook, through its ViceLuau.asi.

local GameUI = require("game_ui")
local PhoneApp = require("phone_app")
local NpcDirector = require("npc_director")
local ViseHelpers = require("vise_helpers")

local CMD = "vibe_together:cmd"
local APP_KEY = "F8" -- not F7 (first person) or F10 (Windows: the window menu key, it swallows the next key)
local SEND_EVERY = 0.05
local LOOK_EVERY = 3.0
-- In this game build GET_ENTITY_HEADING and SET_ENTITY_HEADING use radians;
-- the network carries degrees.
local HEADING_IN_RADIANS = true
local RAD = 180.0 / math.pi

-- ViceHook runs this same script; ON_VICEHOOK marks the few things it does its own way.
local ON_VICEHOOK = (function(): boolean
    local ok, v = pcall(vise.version)
    return ok and type(v) == "table" and string.find(tostring(v.engine), "ViceHook", 1, true) ~= nil
end)()
if ON_VICEHOOK then
    -- It has no VISE::_CREATE_PED: the plugin makes the ped (plugin/src/vicehook.rs),
    -- and the director finds it by its place and model, as it does on VISE.
    NpcDirector.hooks.create_ped = function(model, x, y, z, h)
        vise.events.emit("vibe_together:spawn", { model = tostring(model), x = x, y = y, z = z, h = h })
        return true
    end
end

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
-- The server browser (plugin/src/servers.rs keeps the list, filters it and
-- joins; this script asks for a page and shows it) and the VI:MP client in this
-- game: missing, old (VI:MP's own build) or ready (VI:MP for VIbe Together).
local servers = {
    query = { op = "browse", view = "browse", platform = "", mode = "", sort = "players", open = false, page = 0 },
    page = "list", -- or "filters", "details", "check"
    list = nil :: any,
    details = nil :: any,
    check = nil :: any, -- the look at your mods before a server is joined
    off = {} :: { [string]: boolean }, -- the mods chosen to turn off for it
    note = "",
    came_from = 0, -- the row to go back to from a server's page
    asked = 0.0, -- since the list was last asked for
    client = "missing",
    status = nil :: any,
}
local function servers_send(cmd)
    vise.events.emit("vibe_together:servers", cmd)
end
local function vimp_on(): boolean
    local st = servers.status
    return servers.client == "ready" and type(st) == "table" and (st.state == "joined" or st.state == "joining")
end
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

-- ---------------------------------------------------------------------------
-- The online character
--
-- In a lobby you play as a character of your own, kept apart from the story:
-- the story character is left hidden and still where you were, and when the
-- lobby ends you are back in their place, as they were. The online
-- character's look is saved here (not in the game's save).
-- ---------------------------------------------------------------------------

local CHARACTER_MODELS = {
    "a_f_m_aa_corporate_formal_mixed_high_00", "a_f_m_aa_touristhigh_mixed_mixed_high_00",
    "a_f_o_aa_activewear_casual_mixed_mid_00", "a_f_o_aa_cyclist_sports_mixed_mid_00",
    "a_f_o_aa_genpopretireecasual_mixed_mixed_mid_00", "a_f_o_aa_genpopruralretiree_mixed_mixed_mid_00",
    "a_f_o_aa_golfer_sport_mixed_mid_00", "a_f_o_aa_local_swim_mixed_high_00",
    "a_f_o_aa_retiree_swim_mixed_mid_00", "a_f_o_aa_retireebeachlocal_casual_mixed_mid_00",
    "a_f_o_aa_retireebeachwearparty_mixed_mixed_mid_00", "a_f_o_aa_retireeparty_mixed_mixed_mid_00",
    "a_f_o_aa_retireeparty_swim_mixed_mid_00", "a_f_o_aa_tourist_mixed_mixed_high_00",
    "a_f_o_aa_tourist_swim_mixed_high_00", "a_f_o_aa_tourist_swim_mixed_mid_00",
    "a_f_o_aa_touristinternational_swim_mixed_mid_00", "a_f_o_beach_00",
    "a_f_x_aa_activewear_casual_mixed_low_00", "a_f_x_aa_activewear_casual_mixed_mid_00",
    "a_f_x_aa_activewear_sport_mixed_mid_00", "a_f_x_aa_activeweartennis_sport_mixed_mid_00",
    "a_f_x_aa_artbuyer_mixed_mixed_high_00", "a_f_x_aa_beachpop_swim_mixed_low_00",
    "a_f_x_aa_beachpop_swim_mixed_mid_00", "a_f_x_aa_camperrvpark_casual_mixed_mid_00",
    "a_f_x_aa_daywear_casual_mixed_mid_00", "a_f_x_aa_daywearcountryclubcasual_mixed_mixed_high_00",
    "a_f_x_aa_daywearcountryclubelegant_mixed_mixed_high_00", "a_f_x_aa_daywearelegant_mixed_mixed_high_00",
    "a_f_x_aa_entrepreneurbohemian_casual_mixed_mid_00",
    "a_f_x_aa_entrepreneurbohemianrefined_mixed_mixed_mid_00", "a_f_x_aa_genpop_casual_mixed_low_00",
    "a_f_x_aa_genpop_casual_mixed_mid_00", "a_f_x_aa_genpop_mixed_mixed_mid_02",
    "a_f_x_aa_genpopbasic_mixed_mixed_low_00", "a_f_x_aa_genpopcountryrural_casual_mixed_mid_00",
    "a_f_x_aa_genpopfishing_casual_mixed_high_00", "a_f_x_aa_genpopfishing_casual_mixed_mid_00",
    "a_f_x_aa_genpopfishingrural_casual_mixed_mid_00", "a_f_x_aa_genpopfitness_sport_mixed_mid_00",
    "a_f_x_aa_genpoprural_mixed_mixed_mid_00", "a_f_x_aa_golfer_sport_mixed_mid_00",
    "a_f_x_aa_hiker_casual_mixed_mid_00", "a_f_x_aa_hiphop_casual_mixed_mid_00",
    "a_f_x_aa_hiphop_nightlife_mixed_mid_00", "a_f_x_aa_local_swim_mixed_high_00",
    "a_f_x_aa_local_swim_mixed_mid_00", "a_f_x_aa_localbeachpop_mixed_mixed_high_00",
    "a_f_x_aa_localbeachpop_mixed_mixed_mid_00", "a_f_x_aa_localbeachpop_mixed_mixed_mid_01",
    "a_f_x_aa_localdaywear_casual_mixed_mid_00", "a_f_x_aa_localgeneral_swim_mixed_mid_00",
    "a_f_x_aa_localrefined_nightlife_mixed_high_00", "a_f_x_aa_motocrossrace_sport_mixed_mid_00",
    "a_f_x_aa_motorcycleclassic_casual_mixed_mid_00", "a_f_x_aa_motorcyclesport_casual_mixed_mid_00",
    "a_f_x_aa_mountainbiker_sport_mixed_mid_00", "a_f_x_aa_mudpark_mixed_mixed_mid_00",
    "a_f_x_aa_mudparkparty_mixed_mixed_mid_00", "a_f_x_aa_newager_mixed_mixed_mid_00",
    "a_f_x_aa_pilothobby_casual_mixed_mid_00", "a_f_x_aa_promotergirl_nightlife_mixed_mid_00",
    "a_f_x_aa_promotergirl_swim_athletic_mid_00", "a_f_x_aa_recreationalhunters_casual_mixed_mid_00",
    "a_f_x_aa_ruralhippie_casual_mixed_low_00", "a_f_x_aa_ruralsundrenched_swim_mixed_mid_00",
    "a_f_x_aa_rydemedriver_mixed_mixed_mid_00", "a_f_x_aa_rydemepremiumdriver_mixed_mixed_mid_00",
    "a_f_x_aa_scubaboat_mixed_mixed_mid_00", "a_f_x_aa_scubadiving_mixed_mixed_mid_00",
    "a_f_x_aa_shopping_mixed_mixed_high_00", "a_f_x_aa_speedwaycrowd_casual_mixed_mid_00",
    "a_f_x_aa_sportsfan_casual_mixed_mid_00", "a_f_x_aa_swampfolk_casual_mixed_low_00",
    "a_f_x_aa_tourist_casual_mixed_low_00", "a_f_x_aa_tourist_mixed_mixed_mid_00",
    "a_f_x_aa_tourist_nightlife_mixed_mid_00", "a_f_x_aa_tourist_swim_mixed_high_00",
    "a_f_x_aa_touristbeachpop_mixed_mixed_high_00", "a_f_x_aa_touristbeachpop_mixed_mixed_low_00",
    "a_f_x_aa_touristbeachpop_mixed_mixed_mid_00", "a_f_x_aa_touristbeachrefined_mixed_mixed_high_00",
    "a_f_x_aa_touristdaywear_casual_mixed_mid_00", "a_f_x_aa_touristdaywear_mixed_mixed_mid_00",
    "a_f_x_aa_touristgeneral_mixed_mixed_high_00", "a_f_x_aa_touristinternational_beach_mixed_mid_00",
    "a_f_x_aa_touristrevealingdaywear_mixed_mixed_mid_00",
    "a_f_x_aa_touristshootinglodge_casual_mixed_mid_00",
    "a_f_x_aa_touristvacationshopping_mixed_mixed_mid_00", "a_f_x_aa_trailerpark_mixed_mixed_low_00",
    "a_f_x_aa_trailerparkcity_mixed_mixed_low_00", "a_f_x_aa_tweaker_mixed_mixed_low_00",
    "a_f_x_aa_unstablecity_mixed_mixed_mid_00", "a_f_x_aa_unstablerural_mixed_mixed_mid_00",
    "a_f_x_aa_vagrant_mixed_mixed_low_00", "a_f_x_aa_vagrantshirtless_mixed_mixed_low_00",
    "a_f_x_aa_watersportslocals_swim_mixed_mid_00", "a_f_x_aa_watersportstourist_swim_mixed_mid_00",
    "a_f_x_aa_watersportstouristglam_swim_mixed_mid_00", "a_f_x_aa_wealthymansion_casual_mixed_mid_00",
    "a_f_x_aa_wealthyoldmoney_mixed_mixed_high_00", "a_f_x_aa_yachtwear_mixed_mixed_mid_00",
    "a_f_x_aa_yoga_sport_mixed_mid_00", "a_f_x_dodos_rising_00", "a_f_y_aa_basketball_casual_mixed_mid_00",
    "a_f_y_aa_basketball_sport_mixed_mid_00", "a_f_y_aa_cyclist_sport_mixed_mid_00",
    "a_f_y_aa_eccentricraver_nightlife_mixed_mid_00", "a_f_y_aa_genpop_casual_mixed_mid_00",
    "a_f_y_aa_hiphop_casual_mixed_mid_00", "a_f_y_aa_hiphopbeachparty_mixed_mixed_mid_00",
    "a_f_y_aa_hipsterarty_casual_mixed_mid_00", "a_f_y_aa_hypebeast_casual_mixed_high_00",
    "a_f_y_aa_localnightlife_casual_mixed_mid_00", "a_f_y_aa_motocrosscity_casual_mixed_mid_00",
    "a_f_y_aa_nightlife_casual_mixed_mid_00", "a_f_y_aa_raver_nightlife_mixed_mid_00",
    "a_f_y_aa_skatewear_casual_mixed_mid_00", "a_f_y_aa_streetartist_casual_mixed_mid_00",
    "a_f_y_aa_streetwear_casual_mixed_mid_00", "a_f_y_aa_sugarbaby_beachpop_mixed_high_00",
    "a_f_y_aa_sugarbaby_casual_mixed_mid_00", "a_f_y_aa_sugarbaby_nightlife_mixed_mid_00",
    "a_f_y_aa_sugarbaby_sports_mixed_mid_00", "a_f_y_aa_sugarbaby_swim_mixed_high_00",
    "a_f_y_aa_touristgeneral_mixed_mixed_mid_00", "a_f_y_aa_touristhipster_swim_mixed_mid_00",
    "a_f_y_aa_touriststreetglamrefined_mixed_mixed_mid_00", "a_m_m_aa_bigshot_beachpop_mixed_high_00",
    "a_m_m_aa_bigshot_nightlife_mixed_high_00", "a_m_m_aa_bigshot_swim_mixed_high_00",
    "a_m_m_aa_corporate_formal_mixed_high_00", "a_m_m_aa_sugardaddy_swim_mixed_high_00",
    "a_m_m_aa_sugardaddy_swim_mixed_high_01", "a_m_m_aa_touristhigh_mixed_mixed_high_00",
    "a_m_m_aa_touristhigh_mixed_mixed_high_01", "a_m_m_myways_00", "a_m_m_no_flushers_00",
    "a_m_o_aa_activewear_casual_mixed_mid_00", "a_m_o_aa_cyclist_sports_mixed_mid_00",
    "a_m_o_aa_genpopretireecasual_mixed_mixed_mid_00", "a_m_o_aa_genpopruralretiree_mixed_mixed_mid_00",
    "a_m_o_aa_golfer_sport_mixed_mid_00", "a_m_o_aa_local_swim_mixed_high_00",
    "a_m_o_aa_retiree_swim_mixed_mid_00", "a_m_o_aa_retireebeachlocal_casual_mixed_mid_00",
    "a_m_o_aa_retireebeachwearparty_mixed_mixed_mid_00", "a_m_o_aa_retireeparty_mixed_mixed_mid_00",
    "a_m_o_aa_retireeparty_swim_mixed_mid_00", "a_m_o_aa_sugardaddy_beachpop_mixed_high_00",
    "a_m_o_aa_sugardaddy_beachpop_mixed_high_01", "a_m_o_aa_sugardaddy_mixed_mixed_high_00",
    "a_m_o_aa_sugardaddy_mixed_mixed_high_01", "a_m_o_aa_tourist_mixed_mixed_high_00",
    "a_m_o_aa_tourist_swim_mixed_high_00", "a_m_o_aa_tourist_swim_mixed_mid_00",
    "a_m_o_aa_touristinternational_swim_mixed_mid_00", "a_m_x_aa_activewear_casual_mixed_low_00",
    "a_m_x_aa_activewear_casual_mixed_mid_00", "a_m_x_aa_activewear_sport_mixed_mid_00",
    "a_m_x_aa_activeweartennis_sport_mixed_mid_00", "a_m_x_aa_altfashion_nightlife_mixed_high_00",
    "a_m_x_aa_artbuyer_mixed_mixed_high_00", "a_m_x_aa_beachpop_swim_mixed_low_00",
    "a_m_x_aa_beachpop_swim_mixed_mid_00", "a_m_x_aa_camperrvpark_casual_mixed_mid_00",
    "a_m_x_aa_daywear_casual_mixed_mid_00", "a_m_x_aa_daywearcountryclubcasual_mixed_mixed_high_00",
    "a_m_x_aa_daywearcountryclubelegant_mixed_mixed_high_00", "a_m_x_aa_daywearelegant_mixed_mixed_high_00",
    "a_m_x_aa_entrepreneurbohemian_casual_mixed_mid_00",
    "a_m_x_aa_entrepreneurbohemianrefined_mixed_mixed_mid_00", "a_m_x_aa_gay_swim_mixed_mid_00",
    "a_m_x_aa_gaydaywear_casual_mixed_mid_00", "a_m_x_aa_genpop_casual_mixed_low_00",
    "a_m_x_aa_genpop_casual_mixed_mid_00", "a_m_x_aa_genpop_mixed_mixed_mid_02",
    "a_m_x_aa_genpopbasic_mixed_mixed_low_00", "a_m_x_aa_genpopbeachwearweird_mixed_mixed_mid_00",
    "a_m_x_aa_genpopcountryrural_casual_mixed_mid_00", "a_m_x_aa_genpopfishing_casual_mixed_high_00",
    "a_m_x_aa_genpopfishing_casual_mixed_mid_00", "a_m_x_aa_genpopfishingrural_casual_mixed_mid_00",
    "a_m_x_aa_genpopfitness_sport_mixed_mid_00", "a_m_x_aa_genpoprural_mixed_mixed_low_00",
    "a_m_x_aa_genpoprural_mixed_mixed_mid_00", "a_m_x_aa_genpopweird_mixed_mixed_mid_00",
    "a_m_x_aa_gladesmen_casual_mixed_low_00", "a_m_x_aa_golfer_sport_mixed_mid_00",
    "a_m_x_aa_griffithranch_mixed_mixed_mid_00", "a_m_x_aa_hiker_casual_mixed_mid_00",
    "a_m_x_aa_hiphop_casual_mixed_mid_00", "a_m_x_aa_hiphop_nightlife_mixed_mid_00",
    "a_m_x_aa_househusbands_casual_mixed_high_00", "a_m_x_aa_internationalbros_nightlife_mixed_mid_00",
    "a_m_x_aa_local_swim_mixed_high_00", "a_m_x_aa_local_swim_mixed_mid_00",
    "a_m_x_aa_localbeachpop_mixed_mixed_high_00", "a_m_x_aa_localbeachpop_mixed_mixed_mid_00",
    "a_m_x_aa_localbeachpop_mixed_mixed_mid_01", "a_m_x_aa_localdaywear_casual_mixed_mid_00",
    "a_m_x_aa_localgeneral_swim_mixed_mid_00", "a_m_x_aa_localrevealing_mixed_mixed_mid_00",
    "a_m_x_aa_motocrossrace_sport_mixed_mid_00", "a_m_x_aa_motorcycleclassic_casual_mixed_mid_00",
    "a_m_x_aa_motorcyclesport_casual_mixed_mid_00", "a_m_x_aa_mountainbiker_sport_mixed_mid_00",
    "a_m_x_aa_mudpark_mixed_mixed_mid_00", "a_m_x_aa_mudparkparty_mixed_mixed_mid_00",
    "a_m_x_aa_newager_mixed_mixed_mid_00", "a_m_x_aa_pilothobby_casual_mixed_mid_00",
    "a_m_x_aa_racewayambrosia_sport_mixed_mid_00", "a_m_x_aa_recreationalhunters_casual_mixed_mid_00",
    "a_m_x_aa_ruralhippie_casual_mixed_low_00", "a_m_x_aa_ruralsundrenched_swim_mixed_mid_00",
    "a_m_x_aa_rydemedriver_mixed_mixed_mid_00", "a_m_x_aa_rydemepremiumdriver_mixed_mixed_mid_00",
    "a_m_x_aa_scubaboat_mixed_mixed_mid_00", "a_m_x_aa_scubadiving_mixed_mixed_mid_00",
    "a_m_x_aa_shopping_mixed_mixed_high_00", "a_m_x_aa_speedwaycrowd_casual_mixed_mid_00",
    "a_m_x_aa_sportsfan_casual_mixed_mid_00", "a_m_x_aa_streetartist_casual_mixed_mid_00",
    "a_m_x_aa_swampfolk_casual_mixed_low_00", "a_m_x_aa_tourist_casual_mixed_low_00",
    "a_m_x_aa_tourist_mixed_mixed_mid_00", "a_m_x_aa_tourist_nightlife_mixed_mid_00",
    "a_m_x_aa_tourist_swim_mixed_high_00", "a_m_x_aa_tourist_swim_mixed_high_01",
    "a_m_x_aa_touristbeachpop_mixed_mixed_high_00", "a_m_x_aa_touristbeachpop_mixed_mixed_low_00",
    "a_m_x_aa_touristbeachpop_mixed_mixed_mid_00", "a_m_x_aa_touristbeachrefined_mixed_mixed_high_00",
    "a_m_x_aa_touristbeachrefined_mixed_mixed_high_01", "a_m_x_aa_touristdaywear_casual_mixed_mid_00",
    "a_m_x_aa_touristdaywear_mixed_mixed_mid_00", "a_m_x_aa_touristinternational_beach_mixed_mid_00",
    "a_m_x_aa_touristinternational_swim_mixed_mid_00", "a_m_x_aa_touristrevealing_mixed_mixed_mid_00",
    "a_m_x_aa_touristrevealingdaywear_mixed_mixed_mid_00",
    "a_m_x_aa_touristrevealingdayweargay_mixed_mixed_mid_00",
    "a_m_x_aa_touristshootinglodge_casual_mixed_mid_00",
    "a_m_x_aa_touristvacationshopping_mixed_mixed_mid_00", "a_m_x_aa_trailerpark_mixed_mixed_low_00",
    "a_m_x_aa_trailerparkcity_mixed_mixed_low_00", "a_m_x_aa_trucksurf_mixed_mixed_mid_00",
    "a_m_x_aa_tweaker_mixed_mixed_low_00", "a_m_x_aa_unstablecity_casual_mixed_mid_00",
    "a_m_x_aa_unstablerural_mixed_mixed_mid_00", "a_m_x_aa_vagrant_mixed_mixed_low_00",
    "a_m_x_aa_vagrantshirtless_mixed_mixed_low_00", "a_m_x_aa_vice" .. "cityphony_beachpop_mixed_high_00",
    "a_m_x_aa_vice" .. "cityphony_mixed_mixed_mid_00", "a_m_x_aa_vice" .. "cityphony_sports_mixed_mid_00",
    "a_m_x_aa_vice" .. "cityphony_swim_mixed_high_00", "a_m_x_aa_watersportslocals_swim_mixed_mid_00",
    "a_m_x_aa_watersportstourist_swim_mixed_mid_00", "a_m_x_aa_watersportstouristglam_swim_mixed_mid_00",
    "a_m_x_aa_wealthymansion_casual_mixed_mid_00", "a_m_x_aa_wealthyoldmoney_mixed_mixed_high_00",
    "a_m_x_aa_yachtwear_mixed_mixed_mid_00", "a_m_x_aa_yoga_sport_mixed_mid_00", "a_m_x_dodos_rising_00",
    "a_m_y_aa_basketball_casual_mixed_mid_00", "a_m_y_aa_basketball_sport_mixed_mid_00",
    "a_m_y_aa_clubgay_nightlife_mixed_mid_00", "a_m_y_aa_clubgaycasual_nightlife_mixed_mid_00",
    "a_m_y_aa_cyclist_sport_mixed_mid_00", "a_m_y_aa_eccentricraver_nightlife_mixed_mid_00",
    "a_m_y_aa_genpop_casual_mixed_mid_00", "a_m_y_aa_hiphop_casual_mixed_mid_00",
    "a_m_y_aa_hiphopbeachparty_mixed_mixed_mid_00", "a_m_y_aa_hipsterarty_casual_mixed_mid_00",
    "a_m_y_aa_hypebeast_casual_mixed_high_00", "a_m_y_aa_localnightlife_casual_mixed_mid_00",
    "a_m_y_aa_motocross_mixed_mixed_low_00", "a_m_y_aa_motocrosscity_casual_mixed_mid_00",
    "a_m_y_aa_nightclubpromoter_mixed_mixed_mid_00", "a_m_y_aa_nightlife_casual_mixed_mid_00",
    "a_m_y_aa_raver_nightlife_mixed_mid_00", "a_m_y_aa_skatewear_casual_mixed_mid_00",
    "a_m_y_aa_streetwear_casual_mixed_mid_00", "a_m_y_aa_tourist_casual_mixed_mid_00",
    "a_m_y_aa_touristeuro_nightlife_mixed_mid_00", "a_m_y_aa_touristgeneral_mixed_mixed_mid_00",
    "a_m_y_aa_touristglam_casual_mixed_mid_00", "a_m_y_aa_touristglamrefined_mixed_mixed_mid_00",
    "a_m_y_aa_touristhipster_swim_mixed_mid_00", "a_m_y_skater_01",
}

local BODIES = { "Man", "Woman" }
local BODY_CODE = { "m", "f" }
local AGES = { "Young", "Adult", "Older" }
local AGE_CODES = { { y = true }, { x = true, m = true }, { o = true } }

-- What a model is called on the phone: the words of its name, without the
-- prefix, the "mixed" fillers and the number.
-- Short names of the looks, for the phone (made by measuring each in the
-- phone's font: Inter 20 px, 196 px wide). $ $$ $$$: low, mid, high wealth.
local LOOK_NAMES: { [string]: string } = {
    a_f_m_aa_corporate_formal_mixed_high_00 = "Corporate · Formal",
    a_f_m_aa_touristhigh_mixed_mixed_high_00 = "Tourist High $$$",
    a_f_o_aa_activewear_casual_mixed_mid_00 = "Activewear · Casual",
    a_f_o_aa_cyclist_sports_mixed_mid_00 = "Cyclist · Sport $$",
    a_f_o_aa_genpopretireecasual_mixed_mixed_mid_00 = "Everyday Casual",
    a_f_o_aa_genpopruralretiree_mixed_mixed_mid_00 = "Everyday Retiree",
    a_f_o_aa_golfer_sport_mixed_mid_00 = "Golfer · Sport $$",
    a_f_o_aa_local_swim_mixed_high_00 = "Local · Swim $$$",
    a_f_o_aa_retiree_swim_mixed_mid_00 = "Retiree · Swim $$",
    a_f_o_aa_retireebeachlocal_casual_mixed_mid_00 = "Retiree Local Casual",
    a_f_o_aa_retireebeachwearparty_mixed_mixed_mid_00 = "Retiree Beach Party",
    a_f_o_aa_retireeparty_mixed_mixed_mid_00 = "Retiree Party $$",
    a_f_o_aa_retireeparty_swim_mixed_mid_00 = "Retiree Party · Swim",
    a_f_o_aa_tourist_mixed_mixed_high_00 = "Tourist $$$",
    a_f_o_aa_tourist_swim_mixed_high_00 = "Tourist · Swim $$$",
    a_f_o_aa_tourist_swim_mixed_mid_00 = "Tourist · Swim $$",
    a_f_o_aa_touristinternational_swim_mixed_mid_00 = "Tourist Intl · Swim",
    a_f_o_beach_00 = "Beach",
    a_f_x_aa_activewear_casual_mixed_low_00 = "Activewear · Casual",
    a_f_x_aa_activewear_casual_mixed_mid_00 = "Activewear · Casual",
    a_f_x_aa_activewear_sport_mixed_mid_00 = "Activewear · Sport",
    a_f_x_aa_activeweartennis_sport_mixed_mid_00 = "Active Tennis · Sport",
    a_f_x_aa_artbuyer_mixed_mixed_high_00 = "Art buyer $$$",
    a_f_x_aa_beachpop_swim_mixed_low_00 = "Beach · Swim $",
    a_f_x_aa_beachpop_swim_mixed_mid_00 = "Beach · Swim $$",
    a_f_x_aa_camperrvpark_casual_mixed_mid_00 = "Camper RV park",
    a_f_x_aa_daywear_casual_mixed_mid_00 = "Daywear · Casual $$",
    a_f_x_aa_daywearcountryclubcasual_mixed_mixed_high_00 = "Day C.club Casual",
    a_f_x_aa_daywearcountryclubelegant_mixed_mixed_high_00 = "Day C.club Elegant",
    a_f_x_aa_daywearelegant_mixed_mixed_high_00 = "Daywear Elegant",
    a_f_x_aa_entrepreneurbohemian_casual_mixed_mid_00 = "Entrep. Boho Casual",
    a_f_x_aa_entrepreneurbohemianrefined_mixed_mixed_mid_00 = "Entrep. Refined",
    a_f_x_aa_genpop_casual_mixed_low_00 = "Everyday · Casual $",
    a_f_x_aa_genpop_casual_mixed_mid_00 = "Everyday · Casual",
    a_f_x_aa_genpop_mixed_mixed_mid_02 = "Everyday $$",
    a_f_x_aa_genpopbasic_mixed_mixed_low_00 = "Everyday Basic $",
    a_f_x_aa_genpopcountryrural_casual_mixed_mid_00 = "Everyday Rural",
    a_f_x_aa_genpopfishing_casual_mixed_high_00 = "Everyday Fish",
    a_f_x_aa_genpopfishing_casual_mixed_mid_00 = "Everyday Fish",
    a_f_x_aa_genpopfishingrural_casual_mixed_mid_00 = "Everyday Rural",
    a_f_x_aa_genpopfitness_sport_mixed_mid_00 = "Everyday Fitness",
    a_f_x_aa_genpoprural_mixed_mixed_mid_00 = "Everyday Rural $$",
    a_f_x_aa_golfer_sport_mixed_mid_00 = "Golfer · Sport $$",
    a_f_x_aa_hiker_casual_mixed_mid_00 = "Hiker · Casual $$",
    a_f_x_aa_hiphop_casual_mixed_mid_00 = "Hip-hop · Casual $$",
    a_f_x_aa_hiphop_nightlife_mixed_mid_00 = "Hip-hop · Night $$",
    a_f_x_aa_local_swim_mixed_high_00 = "Local · Swim $$$",
    a_f_x_aa_local_swim_mixed_mid_00 = "Local · Swim $$",
    a_f_x_aa_localbeachpop_mixed_mixed_high_00 = "Local Beach $$$",
    a_f_x_aa_localbeachpop_mixed_mixed_mid_00 = "Local Beach $$",
    a_f_x_aa_localbeachpop_mixed_mixed_mid_01 = "Local Beach $$",
    a_f_x_aa_localdaywear_casual_mixed_mid_00 = "Local Day · Casual",
    a_f_x_aa_localgeneral_swim_mixed_mid_00 = "Local General Swim",
    a_f_x_aa_localrefined_nightlife_mixed_high_00 = "Local Refined Night",
    a_f_x_aa_motocrossrace_sport_mixed_mid_00 = "Moto Race · Sport",
    a_f_x_aa_motorcycleclassic_casual_mixed_mid_00 = "Biker Classic Casual",
    a_f_x_aa_motorcyclesport_casual_mixed_mid_00 = "Biker Sport · Casual",
    a_f_x_aa_mountainbiker_sport_mixed_mid_00 = "MTB · Sport $$",
    a_f_x_aa_mudpark_mixed_mixed_mid_00 = "Mud park $$",
    a_f_x_aa_mudparkparty_mixed_mixed_mid_00 = "Mud park Party $$",
    a_f_x_aa_newager_mixed_mixed_mid_00 = "New Age $$",
    a_f_x_aa_pilothobby_casual_mixed_mid_00 = "Pilot Hobby · Casual",
    a_f_x_aa_promotergirl_nightlife_mixed_mid_00 = "Promoter Girl · Night",
    a_f_x_aa_promotergirl_swim_athletic_mid_00 = "Promo Girl · Athletic",
    a_f_x_aa_recreationalhunters_casual_mixed_mid_00 = "Rec Hunter · Casual",
    a_f_x_aa_ruralhippie_casual_mixed_low_00 = "Rural Hippie · Casual",
    a_f_x_aa_ruralsundrenched_swim_mixed_mid_00 = "Rural Sun · Swim $$",
    a_f_x_aa_rydemedriver_mixed_mixed_mid_00 = "Rydeme Driver $$",
    a_f_x_aa_rydemepremiumdriver_mixed_mixed_mid_00 = "Rydeme Driver",
    a_f_x_aa_scubaboat_mixed_mixed_mid_00 = "Scuba Boat $$",
    a_f_x_aa_scubadiving_mixed_mixed_mid_00 = "Scuba Diving $$",
    a_f_x_aa_shopping_mixed_mixed_high_00 = "Shopping $$$",
    a_f_x_aa_speedwaycrowd_casual_mixed_mid_00 = "Speedway Crowd",
    a_f_x_aa_sportsfan_casual_mixed_mid_00 = "Sports fan · Casual",
    a_f_x_aa_swampfolk_casual_mixed_low_00 = "Swamp folk · Casual",
    a_f_x_aa_tourist_casual_mixed_low_00 = "Tourist · Casual $",
    a_f_x_aa_tourist_mixed_mixed_mid_00 = "Tourist $$",
    a_f_x_aa_tourist_nightlife_mixed_mid_00 = "Tourist · Night $$",
    a_f_x_aa_tourist_swim_mixed_high_00 = "Tourist · Swim $$$",
    a_f_x_aa_touristbeachpop_mixed_mixed_high_00 = "Tourist Beach $$$",
    a_f_x_aa_touristbeachpop_mixed_mixed_low_00 = "Tourist Beach $",
    a_f_x_aa_touristbeachpop_mixed_mixed_mid_00 = "Tourist Beach $$",
    a_f_x_aa_touristbeachrefined_mixed_mixed_high_00 = "Tourist Refined",
    a_f_x_aa_touristdaywear_casual_mixed_mid_00 = "Tourist Day · Casual",
    a_f_x_aa_touristdaywear_mixed_mixed_mid_00 = "Tourist Daywear $$",
    a_f_x_aa_touristgeneral_mixed_mixed_high_00 = "Tourist General $$$",
    a_f_x_aa_touristinternational_beach_mixed_mid_00 = "Tourist Intl · Beach",
    a_f_x_aa_touristrevealingdaywear_mixed_mixed_mid_00 = "Tourist Reveal Day",
    a_f_x_aa_touristshootinglodge_casual_mixed_mid_00 = "Tourist Lodge",
    a_f_x_aa_touristvacationshopping_mixed_mixed_mid_00 = "Tourist Vacay Shop",
    a_f_x_aa_trailerpark_mixed_mixed_low_00 = "Trailer park $",
    a_f_x_aa_trailerparkcity_mixed_mixed_low_00 = "Trailer park City $",
    a_f_x_aa_tweaker_mixed_mixed_low_00 = "Tweaker $",
    a_f_x_aa_unstablecity_mixed_mixed_mid_00 = "Unstable City $$",
    a_f_x_aa_unstablerural_mixed_mixed_mid_00 = "Unstable Rural $$",
    a_f_x_aa_vagrant_mixed_mixed_low_00 = "Vagrant $",
    a_f_x_aa_vagrantshirtless_mixed_mixed_low_00 = "Vagrant Shirtless $",
    a_f_x_aa_watersportslocals_swim_mixed_mid_00 = "Water Local · Swim",
    a_f_x_aa_watersportstourist_swim_mixed_mid_00 = "Water Tourist · Swim",
    a_f_x_aa_watersportstouristglam_swim_mixed_mid_00 = "Water Glam Swim",
    a_f_x_aa_wealthymansion_casual_mixed_mid_00 = "Wealthy Mansion",
    a_f_x_aa_wealthyoldmoney_mixed_mixed_high_00 = "Wealthy Old money",
    a_f_x_aa_yachtwear_mixed_mixed_mid_00 = "Yacht $$",
    a_f_x_aa_yoga_sport_mixed_mid_00 = "Yoga · Sport $$",
    a_f_x_dodos_rising_00 = "Rising",
    a_f_y_aa_basketball_casual_mixed_mid_00 = "Basketball · Casual",
    a_f_y_aa_basketball_sport_mixed_mid_00 = "Basketball · Sport",
    a_f_y_aa_cyclist_sport_mixed_mid_00 = "Cyclist · Sport $$",
    a_f_y_aa_eccentricraver_nightlife_mixed_mid_00 = "Eccentric Raver",
    a_f_y_aa_genpop_casual_mixed_mid_00 = "Everyday · Casual",
    a_f_y_aa_hiphop_casual_mixed_mid_00 = "Hip-hop · Casual $$",
    a_f_y_aa_hiphopbeachparty_mixed_mixed_mid_00 = "Hip-hop Party",
    a_f_y_aa_hipsterarty_casual_mixed_mid_00 = "Hipster Arty · Casual",
    a_f_y_aa_hypebeast_casual_mixed_high_00 = "Hypebeast · Casual",
    a_f_y_aa_localnightlife_casual_mixed_mid_00 = "Local Night · Casual",
    a_f_y_aa_motocrosscity_casual_mixed_mid_00 = "Moto City · Casual",
    a_f_y_aa_nightlife_casual_mixed_mid_00 = "Night · Casual $$",
    a_f_y_aa_raver_nightlife_mixed_mid_00 = "Raver · Night $$",
    a_f_y_aa_skatewear_casual_mixed_mid_00 = "Skater · Casual $$",
    a_f_y_aa_streetartist_casual_mixed_mid_00 = "Street Artist · Casual",
    a_f_y_aa_streetwear_casual_mixed_mid_00 = "Streetwear · Casual",
    a_f_y_aa_sugarbaby_beachpop_mixed_high_00 = "Sugar baby · Beach",
    a_f_y_aa_sugarbaby_casual_mixed_mid_00 = "Sugar baby · Casual",
    a_f_y_aa_sugarbaby_nightlife_mixed_mid_00 = "Sugar baby · Night",
    a_f_y_aa_sugarbaby_sports_mixed_mid_00 = "Sugar baby · Sport",
    a_f_y_aa_sugarbaby_swim_mixed_high_00 = "Sugar baby · Swim",
    a_f_y_aa_touristgeneral_mixed_mixed_mid_00 = "Tourist General $$",
    a_f_y_aa_touristhipster_swim_mixed_mid_00 = "Tourist Hipster Swim",
    a_f_y_aa_touriststreetglamrefined_mixed_mixed_mid_00 = "Tourist Refined",
    a_m_m_aa_bigshot_beachpop_mixed_high_00 = "Big shot · Beach",
    a_m_m_aa_bigshot_nightlife_mixed_high_00 = "Big shot · Night $$$",
    a_m_m_aa_bigshot_swim_mixed_high_00 = "Big shot · Swim $$$",
    a_m_m_aa_corporate_formal_mixed_high_00 = "Corporate · Formal",
    a_m_m_aa_sugardaddy_swim_mixed_high_00 = "Sugar daddy · Swim",
    a_m_m_aa_sugardaddy_swim_mixed_high_01 = "Sugar daddy · Swim",
    a_m_m_aa_touristhigh_mixed_mixed_high_00 = "Tourist High $$$",
    a_m_m_aa_touristhigh_mixed_mixed_high_01 = "Tourist High $$$",
    a_m_m_myways_00 = "Myways",
    a_m_m_no_flushers_00 = "Flushers",
    a_m_o_aa_activewear_casual_mixed_mid_00 = "Activewear · Casual",
    a_m_o_aa_cyclist_sports_mixed_mid_00 = "Cyclist · Sport $$",
    a_m_o_aa_genpopretireecasual_mixed_mixed_mid_00 = "Everyday Casual",
    a_m_o_aa_genpopruralretiree_mixed_mixed_mid_00 = "Everyday Retiree",
    a_m_o_aa_golfer_sport_mixed_mid_00 = "Golfer · Sport $$",
    a_m_o_aa_local_swim_mixed_high_00 = "Local · Swim $$$",
    a_m_o_aa_retiree_swim_mixed_mid_00 = "Retiree · Swim $$",
    a_m_o_aa_retireebeachlocal_casual_mixed_mid_00 = "Retiree Local Casual",
    a_m_o_aa_retireebeachwearparty_mixed_mixed_mid_00 = "Retiree Beach Party",
    a_m_o_aa_retireeparty_mixed_mixed_mid_00 = "Retiree Party $$",
    a_m_o_aa_retireeparty_swim_mixed_mid_00 = "Retiree Party · Swim",
    a_m_o_aa_sugardaddy_beachpop_mixed_high_00 = "Sugar daddy Beach",
    a_m_o_aa_sugardaddy_beachpop_mixed_high_01 = "Sugar daddy Beach",
    a_m_o_aa_sugardaddy_mixed_mixed_high_00 = "Sugar daddy $$$",
    a_m_o_aa_sugardaddy_mixed_mixed_high_01 = "Sugar daddy $$$",
    a_m_o_aa_tourist_mixed_mixed_high_00 = "Tourist $$$",
    a_m_o_aa_tourist_swim_mixed_high_00 = "Tourist · Swim $$$",
    a_m_o_aa_tourist_swim_mixed_mid_00 = "Tourist · Swim $$",
    a_m_o_aa_touristinternational_swim_mixed_mid_00 = "Tourist Intl · Swim",
    a_m_x_aa_activewear_casual_mixed_low_00 = "Activewear · Casual",
    a_m_x_aa_activewear_casual_mixed_mid_00 = "Activewear · Casual",
    a_m_x_aa_activewear_sport_mixed_mid_00 = "Activewear · Sport",
    a_m_x_aa_activeweartennis_sport_mixed_mid_00 = "Active Tennis · Sport",
    a_m_x_aa_altfashion_nightlife_mixed_high_00 = "Alt fashion · Night",
    a_m_x_aa_artbuyer_mixed_mixed_high_00 = "Art buyer $$$",
    a_m_x_aa_beachpop_swim_mixed_low_00 = "Beach · Swim $",
    a_m_x_aa_beachpop_swim_mixed_mid_00 = "Beach · Swim $$",
    a_m_x_aa_camperrvpark_casual_mixed_mid_00 = "Camper RV park",
    a_m_x_aa_daywear_casual_mixed_mid_00 = "Daywear · Casual $$",
    a_m_x_aa_daywearcountryclubcasual_mixed_mixed_high_00 = "Day C.club Casual",
    a_m_x_aa_daywearcountryclubelegant_mixed_mixed_high_00 = "Day C.club Elegant",
    a_m_x_aa_daywearelegant_mixed_mixed_high_00 = "Daywear Elegant",
    a_m_x_aa_entrepreneurbohemian_casual_mixed_mid_00 = "Entrep. Boho Casual",
    a_m_x_aa_entrepreneurbohemianrefined_mixed_mixed_mid_00 = "Entrep. Refined",
    a_m_x_aa_gay_swim_mixed_mid_00 = "Gay · Swim $$",
    a_m_x_aa_gaydaywear_casual_mixed_mid_00 = "Gay Day · Casual",
    a_m_x_aa_genpop_casual_mixed_low_00 = "Everyday · Casual $",
    a_m_x_aa_genpop_casual_mixed_mid_00 = "Everyday · Casual",
    a_m_x_aa_genpop_mixed_mixed_mid_02 = "Everyday $$",
    a_m_x_aa_genpopbasic_mixed_mixed_low_00 = "Everyday Basic $",
    a_m_x_aa_genpopbeachwearweird_mixed_mixed_mid_00 = "Everyday Weird",
    a_m_x_aa_genpopcountryrural_casual_mixed_mid_00 = "Everyday Rural",
    a_m_x_aa_genpopfishing_casual_mixed_high_00 = "Everyday Fish",
    a_m_x_aa_genpopfishing_casual_mixed_mid_00 = "Everyday Fish",
    a_m_x_aa_genpopfishingrural_casual_mixed_mid_00 = "Everyday Rural",
    a_m_x_aa_genpopfitness_sport_mixed_mid_00 = "Everyday Fitness",
    a_m_x_aa_genpoprural_mixed_mixed_low_00 = "Everyday Rural $",
    a_m_x_aa_genpoprural_mixed_mixed_mid_00 = "Everyday Rural $$",
    a_m_x_aa_genpopweird_mixed_mixed_mid_00 = "Everyday Weird $$",
    a_m_x_aa_gladesmen_casual_mixed_low_00 = "Gladesmen · Casual",
    a_m_x_aa_golfer_sport_mixed_mid_00 = "Golfer · Sport $$",
    a_m_x_aa_griffithranch_mixed_mixed_mid_00 = "Ranch $$",
    a_m_x_aa_hiker_casual_mixed_mid_00 = "Hiker · Casual $$",
    a_m_x_aa_hiphop_casual_mixed_mid_00 = "Hip-hop · Casual $$",
    a_m_x_aa_hiphop_nightlife_mixed_mid_00 = "Hip-hop · Night $$",
    a_m_x_aa_househusbands_casual_mixed_high_00 = "House husband",
    a_m_x_aa_internationalbros_nightlife_mixed_mid_00 = "Intl Bros · Night $$",
    a_m_x_aa_local_swim_mixed_high_00 = "Local · Swim $$$",
    a_m_x_aa_local_swim_mixed_mid_00 = "Local · Swim $$",
    a_m_x_aa_localbeachpop_mixed_mixed_high_00 = "Local Beach $$$",
    a_m_x_aa_localbeachpop_mixed_mixed_mid_00 = "Local Beach $$",
    a_m_x_aa_localbeachpop_mixed_mixed_mid_01 = "Local Beach $$",
    a_m_x_aa_localdaywear_casual_mixed_mid_00 = "Local Day · Casual",
    a_m_x_aa_localgeneral_swim_mixed_mid_00 = "Local General Swim",
    a_m_x_aa_localrevealing_mixed_mixed_mid_00 = "Local Revealing $$",
    a_m_x_aa_motocrossrace_sport_mixed_mid_00 = "Moto Race · Sport",
    a_m_x_aa_motorcycleclassic_casual_mixed_mid_00 = "Biker Classic Casual",
    a_m_x_aa_motorcyclesport_casual_mixed_mid_00 = "Biker Sport · Casual",
    a_m_x_aa_mountainbiker_sport_mixed_mid_00 = "MTB · Sport $$",
    a_m_x_aa_mudpark_mixed_mixed_mid_00 = "Mud park $$",
    a_m_x_aa_mudparkparty_mixed_mixed_mid_00 = "Mud park Party $$",
    a_m_x_aa_newager_mixed_mixed_mid_00 = "New Age $$",
    a_m_x_aa_pilothobby_casual_mixed_mid_00 = "Pilot Hobby · Casual",
    a_m_x_aa_racewayambrosia_sport_mixed_mid_00 = "Raceway Ambrosia",
    a_m_x_aa_recreationalhunters_casual_mixed_mid_00 = "Rec Hunter · Casual",
    a_m_x_aa_ruralhippie_casual_mixed_low_00 = "Rural Hippie · Casual",
    a_m_x_aa_ruralsundrenched_swim_mixed_mid_00 = "Rural Sun · Swim $$",
    a_m_x_aa_rydemedriver_mixed_mixed_mid_00 = "Rydeme Driver $$",
    a_m_x_aa_rydemepremiumdriver_mixed_mixed_mid_00 = "Rydeme Driver",
    a_m_x_aa_scubaboat_mixed_mixed_mid_00 = "Scuba Boat $$",
    a_m_x_aa_scubadiving_mixed_mixed_mid_00 = "Scuba Diving $$",
    a_m_x_aa_shopping_mixed_mixed_high_00 = "Shopping $$$",
    a_m_x_aa_speedwaycrowd_casual_mixed_mid_00 = "Speedway Crowd",
    a_m_x_aa_sportsfan_casual_mixed_mid_00 = "Sports fan · Casual",
    a_m_x_aa_streetartist_casual_mixed_mid_00 = "Street Artist · Casual",
    a_m_x_aa_swampfolk_casual_mixed_low_00 = "Swamp folk · Casual",
    a_m_x_aa_tourist_casual_mixed_low_00 = "Tourist · Casual $",
    a_m_x_aa_tourist_mixed_mixed_mid_00 = "Tourist $$",
    a_m_x_aa_tourist_nightlife_mixed_mid_00 = "Tourist · Night $$",
    a_m_x_aa_tourist_swim_mixed_high_00 = "Tourist · Swim $$$",
    a_m_x_aa_tourist_swim_mixed_high_01 = "Tourist · Swim $$$",
    a_m_x_aa_touristbeachpop_mixed_mixed_high_00 = "Tourist Beach $$$",
    a_m_x_aa_touristbeachpop_mixed_mixed_low_00 = "Tourist Beach $",
    a_m_x_aa_touristbeachpop_mixed_mixed_mid_00 = "Tourist Beach $$",
    a_m_x_aa_touristbeachrefined_mixed_mixed_high_00 = "Tourist Refined",
    a_m_x_aa_touristbeachrefined_mixed_mixed_high_01 = "Tourist Refined",
    a_m_x_aa_touristdaywear_casual_mixed_mid_00 = "Tourist Day · Casual",
    a_m_x_aa_touristdaywear_mixed_mixed_mid_00 = "Tourist Daywear $$",
    a_m_x_aa_touristinternational_beach_mixed_mid_00 = "Tourist Intl · Beach",
    a_m_x_aa_touristinternational_swim_mixed_mid_00 = "Tourist Intl · Swim",
    a_m_x_aa_touristrevealing_mixed_mixed_mid_00 = "Tourist Revealing $$",
    a_m_x_aa_touristrevealingdaywear_mixed_mixed_mid_00 = "Tourist Reveal Day",
    a_m_x_aa_touristrevealingdayweargay_mixed_mixed_mid_00 = "Tourist Day Gay",
    a_m_x_aa_touristshootinglodge_casual_mixed_mid_00 = "Tourist Lodge",
    a_m_x_aa_touristvacationshopping_mixed_mixed_mid_00 = "Tourist Vacay Shop",
    a_m_x_aa_trailerpark_mixed_mixed_low_00 = "Trailer park $",
    a_m_x_aa_trailerparkcity_mixed_mixed_low_00 = "Trailer park City $",
    a_m_x_aa_trucksurf_mixed_mixed_mid_00 = "Truck surf $$",
    a_m_x_aa_tweaker_mixed_mixed_low_00 = "Tweaker $",
    a_m_x_aa_unstablecity_casual_mixed_mid_00 = "Unstable City",
    a_m_x_aa_unstablerural_mixed_mixed_mid_00 = "Unstable Rural $$",
    a_m_x_aa_vagrant_mixed_mixed_low_00 = "Vagrant $",
    a_m_x_aa_vagrantshirtless_mixed_mixed_low_00 = "Vagrant Shirtless $",
    ["a_m_x_aa_vice" .. "cityphony_beachpop_mixed_high_00"] = "City Phony",
    ["a_m_x_aa_vice" .. "cityphony_mixed_mixed_mid_00"] = "City Phony $$",
    ["a_m_x_aa_vice" .. "cityphony_sports_mixed_mid_00"] = "City Phony",
    ["a_m_x_aa_vice" .. "cityphony_swim_mixed_high_00"] = "City Phony",
    a_m_x_aa_watersportslocals_swim_mixed_mid_00 = "Water Local · Swim",
    a_m_x_aa_watersportstourist_swim_mixed_mid_00 = "Water Tourist · Swim",
    a_m_x_aa_watersportstouristglam_swim_mixed_mid_00 = "Water Glam Swim",
    a_m_x_aa_wealthymansion_casual_mixed_mid_00 = "Wealthy Mansion",
    a_m_x_aa_wealthyoldmoney_mixed_mixed_high_00 = "Wealthy Old money",
    a_m_x_aa_yachtwear_mixed_mixed_mid_00 = "Yacht $$",
    a_m_x_aa_yoga_sport_mixed_mid_00 = "Yoga · Sport $$",
    a_m_x_dodos_rising_00 = "Rising",
    a_m_y_aa_basketball_casual_mixed_mid_00 = "Basketball · Casual",
    a_m_y_aa_basketball_sport_mixed_mid_00 = "Basketball · Sport",
    a_m_y_aa_clubgay_nightlife_mixed_mid_00 = "Club Gay · Night $$",
    a_m_y_aa_clubgaycasual_nightlife_mixed_mid_00 = "Club Casual Night",
    a_m_y_aa_cyclist_sport_mixed_mid_00 = "Cyclist · Sport $$",
    a_m_y_aa_eccentricraver_nightlife_mixed_mid_00 = "Eccentric Raver",
    a_m_y_aa_genpop_casual_mixed_mid_00 = "Everyday · Casual",
    a_m_y_aa_hiphop_casual_mixed_mid_00 = "Hip-hop · Casual $$",
    a_m_y_aa_hiphopbeachparty_mixed_mixed_mid_00 = "Hip-hop Party",
    a_m_y_aa_hipsterarty_casual_mixed_mid_00 = "Hipster Arty · Casual",
    a_m_y_aa_hypebeast_casual_mixed_high_00 = "Hypebeast · Casual",
    a_m_y_aa_localnightlife_casual_mixed_mid_00 = "Local Night · Casual",
    a_m_y_aa_motocross_mixed_mixed_low_00 = "Motocross $",
    a_m_y_aa_motocrosscity_casual_mixed_mid_00 = "Moto City · Casual",
    a_m_y_aa_nightclubpromoter_mixed_mixed_mid_00 = "Nightclub Promoter",
    a_m_y_aa_nightlife_casual_mixed_mid_00 = "Night · Casual $$",
    a_m_y_aa_raver_nightlife_mixed_mid_00 = "Raver · Night $$",
    a_m_y_aa_skatewear_casual_mixed_mid_00 = "Skater · Casual $$",
    a_m_y_aa_streetwear_casual_mixed_mid_00 = "Streetwear · Casual",
    a_m_y_aa_tourist_casual_mixed_mid_00 = "Tourist · Casual $$",
    a_m_y_aa_touristeuro_nightlife_mixed_mid_00 = "Tourist Euro · Night",
    a_m_y_aa_touristgeneral_mixed_mixed_mid_00 = "Tourist General $$",
    a_m_y_aa_touristglam_casual_mixed_mid_00 = "Tourist Glam Casual",
    a_m_y_aa_touristglamrefined_mixed_mixed_mid_00 = "Tourist Refined",
    a_m_y_aa_touristhipster_swim_mixed_mid_00 = "Tourist Hipster Swim",
    a_m_y_skater_01 = "Skater",
}

local function model_label(model: string): string
    local short = LOOK_NAMES[model]
    if short ~= nil then
        return short
    end
    local parts = string.split(model, "_")
    local words = {}
    for i = 5, #parts do
        local w = parts[i]
        if w ~= "mixed" and not string.match(w, "^%d+$") then
            table.insert(words, w)
        end
    end
    if #words == 0 then
        for i = 4, #parts do
            if not string.match(parts[i], "^%d+$") then
                table.insert(words, parts[i])
            end
        end
    end
    return table.concat(words, " ")
end

local char_on = vise.storage.get("oc_on") ~= false
local char_model = vise.storage.get("oc_model")
if type(char_model) ~= "string" or table.find(CHARACTER_MODELS, char_model) == nil then
    char_model = "a_m_y_skater_01"
end

local valid_models: { [string]: boolean }? = nil -- filled once the game's models can be asked

local function model_valid(model: string): boolean
    if valid_models == nil then
        if not vise.native.available() then
            return true
        end
        valid_models = {}
    end
    local known = (valid_models :: any)[model]
    if known ~= nil then
        return known
    end
    local hash = ViseHelpers.model_hash64(model)
    local ok_v, is_valid = pcall(vise.native.call, "STREAMING::IS_MODEL_VALID", "u64->b", hash)
    local ok_p, is_ped = pcall(vise.native.call, "STREAMING::IS_MODEL_A_PED", "u64->b", hash)
    local good = ok_v and is_valid == true and (not ok_p or is_ped == true)
    ;(valid_models :: any)[model] = good
    return good
end

local function body_index(model: string): number
    return if string.sub(model, 3, 3) == "f" then 2 else 1
end

local function age_index(model: string): number
    local a = string.sub(model, 5, 5)
    for i, codes in ipairs(AGE_CODES) do
        if codes[a] then
            return i
        end
    end
    return 2
end

-- The models of one body and age, with their labels (numbered when two read alike).
-- Presets the body editor does not have on its list of people (it puts only
-- the looks of people on its list on a story character): not offered.
local NOT_IN_EDITOR: { [string]: boolean } = {
    a_f_x_aa_promotergirl_nightlife_mixed_mid_00 = true,
    a_f_x_aa_promotergirl_swim_athletic_mid_00 = true,
    a_f_y_aa_sugarbaby_beachpop_mixed_high_00 = true,
    a_f_y_aa_sugarbaby_casual_mixed_mid_00 = true,
    a_f_y_aa_sugarbaby_nightlife_mixed_mid_00 = true,
    a_f_y_aa_sugarbaby_sports_mixed_mid_00 = true,
    a_f_y_aa_sugarbaby_swim_mixed_high_00 = true,
    a_m_y_skater_01 = true,
}

local function styles_for(body: number, age: number): ({ string }, { string })
    local models, labels, seen = {}, {}, {}
    for _, m in ipairs(CHARACTER_MODELS) do
        if string.sub(m, 3, 3) == BODY_CODE[body] and AGE_CODES[age][string.sub(m, 5, 5)] and model_valid(m) and not NOT_IN_EDITOR[m] then
            local label = model_label(m)
            seen[label] = (seen[label] or 0) + 1
            if seen[label] > 1 then
                label ..= " " .. tostring(seen[label])
            end
            table.insert(models, m)
            table.insert(labels, label)
        end
    end
    return models, labels
end

local function set_char_model(model: string)
    char_model = model
    vise.storage.set("oc_model", model)
end

-- Picks the first style of a body and age (when the current one is not among them).
local function pick_group(body: number, age: number)
    local models = styles_for(body, age)
    if #models > 0 and table.find(models, char_model) == nil then
        set_char_model(models[1])
    end
end

-- The swap itself. Stages: "story" (playing the story character), "spawning"
-- (the online character is being made), "online".
local char_dir = NpcDirector.Director.new({ auto_cleanup_on_unload = false })
local swap = {
    stage = "story",
    story_ped = nil :: string?,
    story_pos = nil :: { x: number, y: number, z: number, h: number }?,
    online_ped = nil :: string?,
    model = nil :: string?,
    failed_model = nil :: string?, -- the game refused to let the player take it
    wait = 0.0,
    note = "",
}

local function ncall(name: string, sig: string, ...): (boolean, any)
    return pcall(vise.native.call, name, sig, ...)
end

local function exists(ped: string?): boolean
    if ped == nil or not vise.native.handle_valid(ped) then
        return false
    end
    local ok, e = ncall("ENTITY::DOES_ENTITY_EXIST", "h->b", ped)
    return ok and e == true
end

local function is_dead(ped: string): boolean
    local ok, d = ncall("ENTITY::IS_ENTITY_DEAD", "h->b", ped)
    return ok and d == true
end

local function take_ped(ped: string): boolean
    local ok, done = ncall("PLAYER::_CHANGE_PLAYER_TO_PED", "i32,h,b,b,b->b", 0, ped, false, false, false)
    return ok and done == true
end

-- The story character, kept where they stand, hidden and untouchable.
local function park_story(ped: string)
    ncall("ENTITY::SET_ENTITY_AS_MISSION_ENTITY", "h,b,b->", ped, true, true)
    ncall("PED::SET_BLOCKING_OF_NON_TEMPORARY_EVENTS", "h,b->", ped, true)
    ncall("ENTITY::SET_ENTITY_INVINCIBLE", "h,b->", ped, true)
    ncall("ENTITY::FREEZE_ENTITY_POSITION", "h,b->", ped, true)
    ncall("ENTITY::SET_ENTITY_COLLISION", "h,b,b->", ped, false, false)
    ncall("ENTITY::SET_ENTITY_VISIBLE", "h,b->", ped, false)
end

local function unpark_story(ped: string)
    local p = swap.story_pos
    if p ~= nil then
        ncall("ENTITY::SET_ENTITY_COORDS_NO_OFFSET", "h,v3,b,b,b,f32->", ped, p.x, p.y, p.z, false, false, false, -1.0)
        ncall("ENTITY::SET_ENTITY_HEADING", "h,f32->", ped, p.h)
    end
    ncall("ENTITY::SET_ENTITY_VISIBLE", "h,b->", ped, true)
    ncall("ENTITY::SET_ENTITY_COLLISION", "h,b,b->", ped, true, true)
    ncall("ENTITY::FREEZE_ENTITY_POSITION", "h,b->", ped, false)
    ncall("ENTITY::SET_ENTITY_INVINCIBLE", "h,b->", ped, false)
    ncall("PED::SET_BLOCKING_OF_NON_TEMPORARY_EVENTS", "h,b->", ped, false)
end

local function drop_online_ped()
    local ped = swap.online_ped
    swap.online_ped = nil
    if ped ~= nil then
        char_dir:delete(ped)
    end
end

-- Back to the story character, in their own place. Safe to call at any stage.
local function back_to_story(note: string?)
    if swap.stage == "online" then
        local story = swap.story_ped
        if story ~= nil and exists(story) then
            unpark_story(story)
            if take_ped(story) then
                drop_online_ped()
            else
                log("could not hand control back to the story character")
                swap.note = "Could not return to your story character yet"
                park_story(story)
                swap.wait = 2.0
                return
            end
        else
            -- The game removed the story character: stay as the online one
            -- rather than leave the player without a body.
            log("the story character is gone; staying as the online character")
            swap.note = "Your story character was removed by the game"
            swap.online_ped = nil
        end
    elseif swap.stage == "spawning" then
        char_dir:cleanup("delete")
    end
    swap.stage = "story"
    swap.story_ped = nil
    swap.story_pos = nil
    swap.model = nil
    swap.wait = 3.0
    if note ~= nil then
        swap.note = note
    end
end

local function become_online(ped: string, model: string)
    local story = swap.story_ped
    local p = swap.story_pos
    if story == nil or p == nil or not exists(story) or not exists(ped) then
        char_dir:delete(ped)
        swap.stage = "story"
        swap.wait = 3.0
        return
    end
    ncall("ENTITY::SET_ENTITY_COORDS_NO_OFFSET", "h,v3,b,b,b,f32->", ped, p.x, p.y, p.z, false, false, false, -1.0)
    ncall("ENTITY::SET_ENTITY_HEADING", "h,f32->", ped, p.h)
    ncall("PED::SET_BLOCKING_OF_NON_TEMPORARY_EVENTS", "h,b->", ped, false)
    if not take_ped(ped) then
        log("the game did not let the player take the online character (" .. model .. ")")
        char_dir:delete(ped)
        swap.stage = "story"
        swap.failed_model = model
        swap.note = "This character could not be played; try another"
        return
    end
    park_story(story)
    swap.online_ped = ped
    swap.stage = "online"
    swap.note = ""
    log("playing as the online character (" .. model .. ")")
end

local function start_online()
    local ped = player_ped()
    if ped == nil or is_dead(ped) then
        return
    end
    local ok_c, in_car = ncall("PED::IS_PED_IN_ANY_VEHICLE", "h,b->b", ped, false)
    if ok_c and in_car then
        swap.note = "Your online character appears once you are on foot"
        return
    end
    local ok_s, switching = ncall("PLAYER::_GET_PLAYER_CHARACTER_SWAP_ACTIVE", "->b")
    if ok_s and switching then
        return
    end
    local ok, x, y, z = ncall("ENTITY::GET_ENTITY_COORDS", "h,b->v3", ped, true)
    if not ok then
        return
    end
    local ok_h, h = ncall("ENTITY::GET_ENTITY_HEADING", "h->f32", ped)
    swap.story_ped = ped
    swap.story_pos = { x = x, y = y, z = z, h = if ok_h then h else 0.0 }
    swap.stage = "spawning"
    swap.model = char_model
    swap.note = ""
    local model = char_model
    char_dir:spawn_async({
        model = ViseHelpers.model_hash64(model),
        x = x + 1.0,
        y = y,
        z = z,
        heading = if ok_h then h else 0.0,
        snap_ground = false,
        mission_entity = true,
        block_non_temp_events = true,
        tag = "vibe_together_me",
    }, function(new_ped, err)
        if swap.stage ~= "spawning" or swap.model ~= model then
            if new_ped ~= nil then
                char_dir:delete(new_ped)
            end
            return
        end
        if new_ped == nil then
            log("could not make the online character: " .. tostring(err))
            swap.stage = "story"
            swap.failed_model = model
            swap.note = "Could not make this character; try another"
            return
        end
        for _, c in pairs(copies) do
            if c.ped == new_ped then -- another player's copy was picked up: try again
                char_dir:untrack(new_ped)
                swap.stage = "story"
                swap.wait = 1.0
                return
            end
        end
        become_online(new_ped, model)
    end)
end

-- The wardrobe ------------------------------------------------------------------
--
-- Every piece of the body editor's catalog (clothes, hair, beards, makeup,
-- jewellery ...; tattoos are in the Body section) goes on every look: the
-- beard of one look on another, a woman's top on a man. The catalog comes
-- from the editor kind by kind, in pages; a choice is a catalog piece, put on
-- in its kind's place, or "none" (that kind taken off). Sent to the editor
-- with the body (see the Body section below).

local body_cat: any = nil -- the editor's catalog, once it answered
local body_rev = 0 -- one more with every change the editor must hear of
local WARDROBE_TATTOOS = 38 -- the editor's tattoo kind (in the Body section)

-- dress[body][kind] = catalog index, or "none"
local dress = { [1] = {}, [2] = {} }
for b = 1, 2 do
    local saved = vise.storage.get("oc_dress_" .. b)
    if type(saved) == "table" then
        dress[b] = saved
    end
end
local wardrobe_kinds: { any } = {} -- { k, name, n, hair } from the catalog
type KindData = {
    i: { number },
    s: { string },
    v: { string },
    styles: { string },
    of: { [string]: { number } }, -- style -> positions in i
    done: boolean,
    wait: number, -- since the last page came (asked again after 3 s)
}
local kind_data: { [number]: KindData } = {}
-- Who each catalog piece is for, as the editor's lists come (catalog index ->
-- 0 anyone, 1 men, 2 women; the same numbers as BODIES). A body gets only its
-- own and anyone's: a woman's piece on a man's body does not stay on (the
-- game takes it off, the editor dresses them anew - the clothes cycling and the
-- face going) or shows wrong.
local piece_sex: { [number]: number } = {}

-- Whether body b (1 man, 2 woman) can wear catalog piece idx; nil while not known.
local function wearable(b: number, idx: any): boolean?
    if type(idx) ~= "number" then
        return true
    end
    local x = piece_sex[idx]
    if x == nil then
        return nil
    end
    return x == 0 or x == b
end

local function set_dress(b: number, k: number, v: any)
    dress[b][tostring(k)] = v
    vise.storage.set("oc_dress_" .. b, dress[b])
    body_rev += 1
end

-- Kinds left out of the wardrobe: none now. Facial hair, its colour and the
-- eyebrows were (choosing one took parts of a preset's face off and the face
-- went), but that was a woman's piece on a man's body or the face not built
-- anew after a change; both are handled (wearable, the editor's fresh build).
local FACE_KINDS: { [number]: boolean } = {}

-- Pieces that do not stay on a preset (the body editor tells: the game keeps
-- taking them off, and the editor kept dressing the preset anew - the clothes
-- cycling, the face going meanwhile): misfit[model]["index"] = true. Not sent
-- for that preset, and not offered on it. Kept between games.
local misfit: { [string]: { [string]: boolean } } = {}
do
    local saved = vise.storage.get("oc_misfit")
    if type(saved) == "table" then
        misfit = saved
    end
end

local function fits(model: string?, idx: any): boolean
    if model == nil or type(idx) ~= "number" then
        return true
    end
    local m = misfit[model]
    return m == nil or m[tostring(idx)] ~= true
end

local function wardrobe_lines(b: number, lines: { string }, model: string?)
    for key, v in pairs(dress[b]) do
        if FACE_KINDS[tonumber(key) or -1] then
            continue -- kept from an earlier version; not sent (see FACE_KINDS)
        elseif not fits(model, v) then
            continue -- does not stay on this preset
        elseif wearable(b, v) ~= true then
            continue -- for the other body, or not known yet (its kind is being fetched)
        elseif v == "none" then
            table.insert(lines, "none " .. tostring(key))
        elseif type(v) == "number" then
            table.insert(lines, "piece " .. tostring(v))
        end
    end
end

-- The editor sends each list as one string (a script gets an event only with
-- at most 512 values in it): its entries, cut at `sep`.
local function entries_of(text: any, sep: string): { string }
    if type(text) ~= "string" or #text == 0 then
        return {}
    end
    return string.split(text, sep)
end

-- "<k>|<name>|<count>|<1: hair and the like>" lines.
local function wardrobe_catalog(cat: any)
    wardrobe_kinds = {}
    for _, line in ipairs(entries_of(cat.kinds, "\n")) do
        local f = string.split(line, "|")
        local k, n = tonumber(f[1]), tonumber(f[3])
        if k ~= nil and k ~= WARDROBE_TATTOOS and n ~= nil and n > 0 then
            table.insert(wardrobe_kinds, { k = k, name = f[2] or tostring(k), n = n, hair = f[4] == "1" })
        end
    end
end

local function ask_kind(k: number, from: number)
    vise.events.emit("vibe_together:body_ask", { kind = k, from = from })
end

vise.events.on("vibe_together:body_kind", function(page)
    if type(page) ~= "table" then
        return
    end
    local k, from = tonumber(page.kind), tonumber(page.from)
    local d = if k ~= nil then kind_data[k] else nil
    if d == nil or d.done or from ~= #d.i then
        return
    end
    local idxs, styles, colours = entries_of(page.i, ","), entries_of(page.s, "\n"), entries_of(page.v, "\n")
    local sexes = if type(page.x) == "string" then page.x else ""
    for n, idx in ipairs(idxs) do
        local style = styles[n] or ""
        local i = tonumber(idx) or 0
        piece_sex[i] = tonumber(string.sub(sexes, n, n)) or 0 -- an editor without the field: anyone
        table.insert(d.i, i)
        table.insert(d.s, style)
        table.insert(d.v, colours[n] or "")
        if d.of[style] == nil then
            d.of[style] = {}
            table.insert(d.styles, style)
        end
        table.insert(d.of[style], #d.i)
    end
    d.wait = 0.0
    local next_from = tonumber(page.next) or -1
    if next_from >= 0 and #idxs > 0 then
        ask_kind(k :: number, next_from)
    else
        d.done = true
        -- Choices saved for a body that cannot wear them (from before the
        -- wardrobe knew who a piece is for) are dropped.
        for b = 1, 2 do
            local dropped = 0
            for key, v in pairs(dress[b]) do
                if tonumber(key) == k and wearable(b, v) == false then
                    dress[b][key] = nil
                    dropped += 1
                end
            end
            if dropped > 0 then
                vise.storage.set("oc_dress_" .. b, dress[b])
                log("dropped a " .. string.lower(BODIES[b]) .. "'s " .. tostring(page.kind) .. " choice made for the other body")
            end
        end
        body_rev += 1 -- the rows show the kind now
    end
end)

-- A catalog name short enough for a row's value.
local function short_text(t: string, n: number): string
    if #t <= n then
        return t
    end
    return string.sub(t, 1, n - 1) .. "…"
end

-- The kind whose pieces are being fetched (one at a time, in the background
-- while the Clothing tab is open).
local function fetch_next_kind(saved_only: boolean?)
    for _, x in ipairs(wardrobe_kinds) do
        local d = kind_data[tonumber(x.k) :: number]
        if d ~= nil and not d.done then
            return -- one on its way
        end
    end
    -- First the kinds with choices saved (their pieces are sent only once it
    -- is known who they are for), then, with the Clothing tab open, the rest.
    for b = 1, 2 do
        for key, v in pairs(dress[b]) do
            local k = tonumber(key)
            if k ~= nil and type(v) == "number" and kind_data[k] == nil and k ~= WARDROBE_TATTOOS and not FACE_KINDS[k] then
                kind_data[k] = { i = {}, s = {}, v = {}, styles = {}, of = {}, done = false, wait = 0.0 }
                ask_kind(k, 0)
                return
            end
        end
    end
    if saved_only then
        return
    end
    for _, x in ipairs(wardrobe_kinds) do
        local k = tonumber(x.k) :: number
        if kind_data[k] == nil and k ~= WARDROBE_TATTOOS and not FACE_KINDS[k] then
            kind_data[k] = { i = {}, s = {}, v = {}, styles = {}, of = {}, done = false, wait = 0.0 }
            ask_kind(k, 0)
            return
        end
    end
end

-- The Clothing tab: a line for each kind, with what is worn in it; a Colour
-- line under a kind whose piece comes in more than one.
-- Hair goes on the Body tab (Hairstyles is where length comes from: there
-- is no length slider; Hair Color, Facial Hair, its colour and Eyebrows),
-- the rest of the wardrobe on the Clothing tab.
local HAIR_KINDS = {
    [31] = true, [32] = true, [33] = true, [34] = true, [35] = true, -- hair, facial hair, brows and their colours
    [36] = true, [37] = true, [39] = true, [40] = true, [41] = true, [42] = true, -- makeup, nails, piercings, grills, chest hair, other
}

-- hair: true for what belongs to the body (Body tab), false for the clothes (Clothing tab).
local function wardrobe_rows(add, b: number, hair: boolean?)
    if body_cat == nil or #wardrobe_kinds == 0 then
        if hair ~= true then -- the Body tab says it already
            add({ kind = "info", label = if body_cat == nil then "Looking for the body editor…" else "The body editor offers no wardrobe" })
        end
        return
    end
    fetch_next_kind()
    if hair == true then
        add({ kind = "header", label = "Hair, face and nails" })
    end
    for _, kd in ipairs(wardrobe_kinds) do
        local k = tonumber(kd.k) :: number
        if k == WARDROBE_TATTOOS or FACE_KINDS[k] or (HAIR_KINDS[k] == true) ~= (hair == true) then
            continue
        end
        local name = tostring(kd.name)
        local cur = dress[b][tostring(k)]
        local d = kind_data[k]
        if d == nil or not d.done then
            local now = if cur == nil then "Own" elseif cur == "none" then "None" else "Chosen"
            add({ kind = "choice", label = name, choices = { if d == nil then now else "Loading…" }, value = 1, on_change = function() end })
            continue
        end
        local kdata = d :: KindData
        -- The styles and colours for this body that stay on this preset (see
        -- wearable, misfit).
        local function fitting(style: string): { number }
            local out = {}
            for _, pos in ipairs(kdata.of[style] or {}) do
                if fits(char_model, kdata.i[pos]) and wearable(b, kdata.i[pos]) == true then
                    table.insert(out, pos)
                end
            end
            return out
        end
        local shown = {}
        for _, st in ipairs(kdata.styles) do
            if #fitting(st) > 0 then
                table.insert(shown, st)
            end
        end
        if #shown == 0 and cur == nil then
            continue -- nothing of this kind for this body (a woman's facial hair)
        end
        -- "None" on every kind: nothing of it worn (a jacket off, the shirt
        -- under it stays). On the story character's own body, nothing that
        -- should not shows.
        local none_ok = true
        local labels = { "Own" }
        if none_ok then
            table.insert(labels, "None")
        end
        local first = #labels
        for _, st in ipairs(shown) do
            table.insert(labels, short_text(st, 18))
        end
        local at, cur_style = 1, nil
        if cur == "none" and none_ok then
            at = 2
        elseif type(cur) == "number" then
            if not fits(char_model, cur) then
                -- Chosen, but it does not stay on this preset: not sent; said so.
                table.insert(labels, "Doesn't fit")
                at = #labels
            else
                for pos, idx in ipairs(kdata.i) do
                    if idx == cur then
                        cur_style = kdata.s[pos]
                        at = first + (table.find(shown, kdata.s[pos]) or 1)
                        break
                    end
                end
            end
        end
        add({
            kind = "choice",
            label = name,
            choices = labels,
            value = at,
            on_change = function(v)
                if v == 1 then
                    set_dress(b, k, nil)
                elseif none_ok and v == 2 then
                    set_dress(b, k, "none")
                elseif shown[v - first] ~= nil then
                    local list = fitting(shown[v - first])
                    if #list > 0 then
                        set_dress(b, k, kdata.i[list[1]])
                    end
                else
                    set_dress(b, k, nil) -- past the styles ("Doesn't fit"): back to the preset's own
                end
            end,
        })
        if cur_style ~= nil then
            local list = fitting(cur_style)
            if #list > 1 then
                local colours, pos = {}, 1
                for n, p in ipairs(list) do
                    local v = kdata.v[p]
                    colours[n] = short_text(if #v > 0 then v else "Standard " .. tostring(n), 18)
                    if kdata.i[p] == cur then
                        pos = n
                    end
                end
                add({
                    kind = "choice",
                    label = "   " .. name .. " colour",
                    choices = colours,
                    value = pos,
                    on_change = function(v)
                        set_dress(b, k, kdata.i[list[v]])
                    end,
                })
            end
        end
    end
    -- Back to the look's own: only what this tab shows.
    local changed = {}
    for key in pairs(dress[b]) do
        local k = tonumber(key) or -1
        if not FACE_KINDS[k] and (HAIR_KINDS[k] == true) == (hair == true) then
            table.insert(changed, key)
        end
    end
    local count = #changed
    if count > 0 then
        add({
            kind = "action",
            label = (if hair == true then "Hair and face as the look's own (" else "Wear the look's own (") .. tostring(count) .. " changed)",
            on_select = function()
                for _, key in ipairs(changed) do
                    dress[b][key] = nil
                end
                vise.storage.set("oc_dress_" .. b, dress[b])
                body_rev += 1
            end,
        })
    end
    if hair == true then
        return
    end
    local hidden = 0
    for _ in pairs(misfit[char_model] or {}) do
        hidden += 1
    end
    if hidden > 0 then
        add({
            kind = "action",
            label = "Offer " .. tostring(hidden) .. " hidden piece" .. (if hidden == 1 then "" else "s") .. " again",
            on_select = function()
                misfit[char_model] = nil
                vise.storage.set("oc_misfit", misfit)
                body_rev += 1
            end,
        })
        add({ kind = "info", label = "Hidden: pieces that did not stay on this preset" })
    end
end

-- The body ----------------------------------------------------------------------
--
-- Body fat, muscle, body sliders, skin tone and tattoos, through the body
-- editor that comes with VIbe Together (a build of the Modmee editor with an
-- interface for this app). The app sends the body as lines (see the editor's
-- vibe_ext.inc) for the online character's model, and the editor puts it on
-- everyone of that model, the played one included, while the app keeps asking.
-- Without the editor the rows say so and nothing is sent.

local BODY = "vibe_together:body"
local BODY_LEASE = 5.0 -- sent again this often (the editor lets go after 15 s)

local body_ask_in = 0.0

local function steps(from: number, to: number, step: number): { string }
    local out = { "Own" }
    for v = from, to, step do
        if v ~= 0 then
            table.insert(out, (if v > 0 then "+" else "") .. tostring(v))
        end
    end
    return out
end
local SHAPE_STEPS = steps(-100, 100, 20) -- body fat and sliders, in %
local SHAPE_VALUES = { 0 }
for v = -100, 100, 20 do
    if v ~= 0 then
        table.insert(SHAPE_VALUES, v)
    end
end
local MUSCLE_STEPS = { "Own" }
for i = 1, 10 do
    table.insert(MUSCLE_STEPS, tostring(i * 10) .. "%")
end
local SKIN_STEPS = steps(-100, 100, 10)
local SKIN_VALUES = { 0 }
for v = -100, 100, 10 do
    if v ~= 0 then
        table.insert(SKIN_VALUES, v)
    end
end

-- The choices, by body: { height, fat, muscle, skin (indices into the lists),
-- pairs = { [slider] = index }, tattoos = { catalog index, ... } }
local shapes = { [1] = {}, [2] = {} }
for b = 1, 2 do
    local saved = vise.storage.get("oc_body_" .. b)
    if type(saved) == "table" then
        shapes[b] = saved
    end
end
local tat_place = 1 -- the place being browsed in the tab
local tat_pick = 1 -- the tattoo being browsed there

local function save_shape(b: number)
    vise.storage.set("oc_body_" .. b, shapes[b])
    body_rev += 1
end

-- The body's lines for the editor ("" when all is the look's own).
local function body_text(b: number, model: string?): string
    local s = shapes[b]
    local lines = {}
    -- No height: a taller body holds the phone out of the camera's view (0.5.8).
    -- A height saved before is left unsent, so the body is the look's own size.
    if type(s.fat) == "number" and s.fat > 1 then
        table.insert(lines, string.format("fat %.2f", SHAPE_VALUES[s.fat] / 100))
    end
    if type(s.muscle) == "number" and s.muscle > 1 then
        table.insert(lines, string.format("muscle %.2f", (s.muscle - 1) / 10))
    end
    if type(s.skin) == "number" and s.skin > 1 then
        table.insert(lines, "skin " .. tostring(SKIN_VALUES[s.skin]))
    end
    if type(s.pairs) == "table" then
        for k, v in pairs(s.pairs) do
            local i = tonumber(k)
            if i ~= nil and type(v) == "number" and v > 1 then
                table.insert(lines, string.format("pair %d %.2f", i, SHAPE_VALUES[v] / 100))
            end
        end
    end
    if type(s.inks) == "table" then
        for _, t in ipairs(s.inks) do
            table.insert(lines, "ink " .. tostring(t))
        end
    end
    -- The story character's further controls: face shape, bounce, clothes fit
    -- (raw values, as the editor's file has them), skin extras, any colour.
    for _, group in ipairs({ "face", "jiggle", "fit" }) do
        local g = s[group]
        if type(g) == "table" then
            for key, v in pairs(g) do
                if type(v) == "number" then
                    table.insert(lines, string.format("%s %s %.3f", group, key, v))
                end
            end
        end
    end
    if type(s.warmth) == "number" and s.warmth ~= 0 then
        table.insert(lines, "warmth " .. tostring(s.warmth))
    end
    if type(s.wet) == "number" and s.wet > 0 then
        table.insert(lines, "wet " .. tostring(s.wet))
    end
    if type(s.marks) == "number" and s.marks > 0 then
        table.insert(lines, "marks " .. tostring(s.marks))
    end
    if type(s.hc) == "table" then
        for t = 0, 1 do
            local c = s.hc[tostring(t)]
            if type(c) == "table" and c.on == true then
                table.insert(lines, string.format("haircol %d 1 %d %d %d %d %d %d %d %d", t, c.h or 0, c.s or 85, c.v or 65,
                    if c.tip == true then 1 else 0, c.th or 45, c.ts or 70, c.tv or 85, c.streak or 0))
            end
        end
    end
    wardrobe_lines(b, lines, model)
    table.sort(lines)
    return table.concat(lines, "\n")
end

local function has_tattoo(b: number, t: number): number?
    local list = shapes[b].inks
    if type(list) ~= "table" then
        return nil
    end
    return table.find(list, t)
end

local choice_raw, control_group, colour_rows -- (below)
-- Skin extras and any colour: the values themselves are kept (not indices).
local SKIN_VALUES_ALL = { 0 } -- the first value of a list is the look's own
for v = -100, 100, 10 do
    if v ~= 0 then
        table.insert(SKIN_VALUES_ALL, v)
    end
end
local WET_VALUES = {}
for v = 0, 100, 10 do
    table.insert(WET_VALUES, v)
end
-- Freckles and moles left off, by zone (bits: 1 face, 2 upper body, 4 legs).
local MARKS_VALUES = { 0, 1, 2, 4, 3, 5, 6, 7 }
local MARKS_LABELS = {
    [0] = "As the look has them",
    [1] = "Off on the face",
    [2] = "Off on the body",
    [4] = "Off on the legs",
    [3] = "Off: face, body",
    [5] = "Off: face, legs",
    [6] = "Off: body, legs",
    [7] = "Off everywhere",
}
local PERCENT_VALUES = {}
for v = 0, 100, 10 do
    table.insert(PERCENT_VALUES, v)
end
local BRIGHT_VALUES = {}
for v = 0, 100, 5 do
    table.insert(BRIGHT_VALUES, v)
end
local HUE_NAMES = { "Red", "Scarlet", "Orange", "Amber", "Yellow", "Lime", "Chartreuse", "Leaf", "Green", "Emerald", "Spring", "Aqua",
    "Cyan", "Sky", "Azure", "Cobalt", "Blue", "Indigo", "Violet", "Purple", "Magenta", "Fuchsia", "Pink", "Rose" }
local HUE_VALUES = {}
for i = 0, 23 do
    table.insert(HUE_VALUES, i * 15)
end

-- The place of v in values (the nearest).
local function nearest(values: { number }, v: number): number
    local best, at = math.huge, 1
    for i, x in ipairs(values) do
        if math.abs(x - v) < best then
            best, at = math.abs(x - v), i
        end
    end
    return at
end

-- A choice row over raw values kept in s[key] (values[1] is the look's own).
choice_raw = function(add, s: any, b: number, label: string, key: string, values: { number }, name: (number) -> string, into: any?)
    local t = into or s
    local labels = {}
    for i, v in ipairs(values) do
        labels[i] = name(v)
    end
    local own = values[1]
    add({
        kind = "choice",
        label = label,
        choices = labels,
        value = nearest(values, if type(t[key]) == "number" then t[key] else own),
        on_change = function(v)
            t[key] = if values[v] == own and into == nil then nil else values[v]
            save_shape(b)
        end,
    })
end

-- A group of the editor's controls (face shape, bounce, clothes fit): ten
-- steps from its low to its high, and its own value ("Own", not sent).
control_group = function(add, s: any, b: number, title: string, group: string)
    local list = body_cat and body_cat[group]
    if type(list) ~= "table" or #list == 0 then
        return
    end
    add({ kind = "header", label = title })
    s[group] = if type(s[group]) == "table" then s[group] else {}
    local g = s[group]
    for _, c in ipairs(list) do
        local values, labels = { c.own }, { "Own" }
        for i = 0, 10 do
            local v = c.lo + (c.hi - c.lo) * i / 10
            if math.abs(v - c.own) > 1e-4 then
                table.insert(values, v)
                local shown = if c.unit == "" then string.format("%.2f", v) else string.format("%+.1f", v) .. " " .. c.unit
                table.insert(labels, (string.gsub(shown, "%.0 ", " ")))
            end
        end
        add({
            kind = "choice",
            label = c.label,
            choices = labels,
            value = if type(g[c.key]) == "number" then nearest(values, g[c.key]) else 1,
            on_change = function(v)
                g[c.key] = if v > 1 then values[v] else nil
                save_shape(b)
            end,
        })
    end
end

-- Any colour for the hair (t 0) or the beard, brows and chest hair (t 1),
-- as the editor's F5 has it: hue, strength, brightness, tips, streaks.
colour_rows = function(add, b: number)
    if body_cat == nil then
        return
    end
    local s = shapes[b]
    s.hc = if type(s.hc) == "table" then s.hc else {}
    for t = 0, 1 do
        local key = tostring(t)
        local c = if type(s.hc[key]) == "table" then s.hc[key] else { on = false }
        s.hc[key] = c
        local what = if t == 0 then "hair" else "beard & brow"
        add({
            kind = "toggle",
            label = "Any " .. what .. " colour",
            value = c.on == true,
            on_change = function(v)
                c.on = v == true
                c.h, c.s, c.v = c.h or 0, c.s or 85, c.v or 65
                c.th, c.ts, c.tv, c.streak = c.th or 45, c.ts or 70, c.tv or 85, c.streak or 0
                save_shape(b)
            end,
        })
        if c.on == true then
            local function hue(label: string, k: string)
                choice_raw(add, s, b, label, k, HUE_VALUES, function(v)
                    return HUE_NAMES[v // 15 + 1]
                end, c)
            end
            local function pct(label: string, k: string, values: { number })
                choice_raw(add, s, b, label, k, values, function(v)
                    return tostring(v) .. "%"
                end, c)
            end
            hue("   Hue", "h")
            pct("   Strength", "s", PERCENT_VALUES)
            pct("   Brightness", "v", BRIGHT_VALUES)
            add({
                kind = "toggle",
                label = "   Tips of their own",
                value = c.tip == true,
                on_change = function(v)
                    c.tip = v == true
                    save_shape(b)
                end,
            })
            if c.tip == true then
                hue("   Tip hue", "th")
                pct("   Tip strength", "ts", PERCENT_VALUES)
                pct("   Tip brightness", "tv", BRIGHT_VALUES)
            end
            pct("   Streaks", "streak", PERCENT_VALUES)
        end
    end
end

-- Rows for the Character tab.
local function body_rows(add, b: number)
    if body_cat == nil then
        add({ kind = "info", label = "Looking for the body editor…" })
        add({ kind = "info", label = "Shape, skin and tattoos come with VIbe Together's body editor" })
        return
    end
    local s = shapes[b]
    local function choice(label: string, list: { string }, key: string)
        add({
            kind = "choice",
            label = label,
            choices = list,
            value = if type(s[key]) == "number" and s[key] <= #list then s[key] else 1,
            on_change = function(v)
                s[key] = if v > 1 then v else nil
                save_shape(b)
            end,
        })
    end
    choice("Body fat", SHAPE_STEPS, "fat")
    choice("Muscle", MUSCLE_STEPS, "muscle")
    choice("Skin tone", SKIN_STEPS, "skin")
    if type(body_cat.pairs) == "table" then
        for i, label in ipairs(body_cat.pairs) do
            local name = tostring(label)
            local chest = string.find(name, "^Breast") ~= nil or name == "Cleavage"
            if string.sub(name, -1) ~= "*" and not (chest and b == 1) then
                s.pairs = if type(s.pairs) == "table" then s.pairs else {}
                local key = tostring(i - 1)
                add({
                    kind = "choice",
                    label = name,
                    choices = SHAPE_STEPS,
                    value = s.pairs[key] or 1,
                    on_change = function(v)
                        s.pairs[key] = if v > 1 then v else nil
                        save_shape(b)
                    end,
                })
            end
        end
    end
    -- Skin: warmth, wet look, freckles and moles.
    choice_raw(add, s, b, "Skin warmth", "warmth", SKIN_VALUES_ALL, function(v)
        return if v == 0 then "Own" else (if v > 0 then "+" else "") .. tostring(v)
    end)
    choice_raw(add, s, b, "Wet look", "wet", WET_VALUES, function(v)
        return if v == 0 then "Own" else tostring(v) .. "%"
    end)
    choice_raw(add, s, b, "Freckles & moles", "marks", MARKS_VALUES, function(v)
        return MARKS_LABELS[v] or "As the look has them"
    end)
    -- The story character's further controls, from the editor's catalog.
    control_group(add, s, b, "Face shape", "face")
    control_group(add, s, b, "Bounce", "jiggle")
    -- Tattoos: the editor's catalog by body place (several at once).
    local td = kind_data[WARDROBE_TATTOOS]
    if td == nil then
        td = { i = {}, s = {}, v = {}, styles = {}, of = {}, done = false, wait = 0.0 }
        kind_data[WARDROBE_TATTOOS] = td
        ask_kind(WARDROBE_TATTOOS, 0)
    end
    if not td.done then
        add({ kind = "info", label = "Loading tattoos…" })
    elseif #td.styles > 0 then
        local d = td :: KindData
        tat_place = math.clamp(tat_place, 1, #d.styles)
        local place = d.styles[tat_place]
        local list = d.of[place]
        tat_pick = math.clamp(tat_pick, 1, #list)
        local names = {}
        for n, pos in ipairs(list) do
            names[n] = d.v[pos] .. (if has_tattoo(b, d.i[pos]) then " •" else "")
        end
        add({
            kind = "choice",
            label = "Tattoo place",
            choices = d.styles,
            value = tat_place,
            on_change = function(v)
                tat_place, tat_pick = v, 1
            end,
        })
        add({
            kind = "choice",
            label = "Tattoo",
            choices = names,
            value = tat_pick,
            on_change = function(v)
                tat_pick = v
            end,
        })
        local t = d.i[list[tat_pick]]
        local at = has_tattoo(b, t)
        add({
            kind = "action",
            label = if at then "Take off this tattoo" else "Put on this tattoo",
            on_select = function()
                s.inks = if type(s.inks) == "table" then s.inks else {}
                local now = has_tattoo(b, t)
                if now then
                    table.remove(s.inks, now)
                elseif #s.inks < 64 then
                    table.insert(s.inks, t)
                end
                save_shape(b)
            end,
        })
        local count = if type(s.inks) == "table" then #s.inks else 0
        if count > 0 then
            add({
                kind = "action",
                label = "Take off all " .. tostring(count) .. " tattoos",
                on_select = function()
                    s.inks = nil
                    save_shape(b)
                end,
            })
        end
    end
    add({
        kind = "action",
        label = "Body as the look's own",
        on_select = function()
            shapes[b] = {}
            save_shape(b)
        end,
    })
end

vise.events.on("vibe_together:body_catalog", function(cat)
    if type(cat) ~= "table" then
        return
    end
    local fresh = body_cat == nil
    cat.pairs = entries_of(cat.pairs, "\n")
    -- "key|label|low|high|own|unit" lines (an older editor: none)
    for _, group in ipairs({ "face", "jiggle", "fit" }) do
        local list = {}
        for _, line in ipairs(entries_of(cat[group], "\n")) do
            local f = string.split(line, "|")
            local lo, hi, own = tonumber(f[3]), tonumber(f[4]), tonumber(f[5])
            if #f >= 5 and lo ~= nil and hi ~= nil and own ~= nil and hi > lo then
                table.insert(list, { key = f[1], label = f[2], lo = lo, hi = hi, own = own, unit = f[6] or "" })
            end
        end
        cat[group] = list
    end
    body_cat = cat
    wardrobe_catalog(cat)
    body_rev += 1 -- the rows show what the editor offers
    if fresh then
        log("the body editor answered: " .. tostring(#wardrobe_kinds) .. " wardrobe kinds, " .. tostring(#cat.pairs) .. " body sliders")
    end
end)

local function in_lobby(): boolean
    return state.mode == "hosting" or state.mode == "joined"
end

-- Set while the Character tab is open: the look is being chosen, so the
-- player's body is not made again at every change (it is when they leave).
local browsing = false

-- Every frame: keeps the player in the right character.

local function update_character(dt: number)
    char_dir:tick(dt)
    swap.wait = math.max(0.0, swap.wait - dt)
    -- No swap into a preset any more: the preset's look goes onto your story
    -- character through the body editor (update_story). An online body from
    -- an earlier version is given back below.
    local want = false
    if swap.stage == "online" then
        local ped = swap.online_ped
        if swap.wait > 0.0 then
            return
        elseif not want or (swap.model ~= char_model and char_on and not browsing) then
            back_to_story() -- left the lobby, turned it off, or picked another look (made again below)
        elseif ped ~= nil and exists(ped) and is_dead(ped) then
            back_to_story("Your online character went down; back in a moment")
            swap.wait = 5.0
        end
    elseif swap.stage == "spawning" then
        if not want then
            back_to_story()
        end
    elseif want and swap.wait <= 0.0 then
        swap.wait = 1.0
        start_online()
    end
end

-- Whether the look to send is settled (not while the online character is being made).
local function look_settled(): boolean
    return swap.stage ~= "spawning"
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
    if look_acc >= LOOK_EVERY and look_settled() then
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
--
-- Three tabs, Servers, Lobby and Character. With a VIbe that can draw on the phone
-- (`VIbe_phone_*`, asked through the plugin), the app is drawn on the phone
-- in the player's hand and takes the phone's buttons while it is open: the
-- script says what is on the screen (`vibe_together:phone`) and the plugin
-- draws it. With an older VIbe it is drawn beside the phone (`PhoneApp`).
-- ---------------------------------------------------------------------------

local PHONE = "vibe_together:phone"
local TABS = { "Servers", "Lobby", "Character" }
local SERVERS, LOBBY, CHARACTER = 1, 2, 3
local tab = SERVERS
local page = "home" -- the Lobby tab's page: home, join, create or lobby
local app -- the app beside the phone
-- While the camera faces you (the Character tab on the phone), the phone in
-- your hand faces away from it: its screen is drawn large on the right of the
-- screen (draw_phone_panel), the phone keeping the controls.
local mirror_on = false
-- Docked: the app on the screen without the phone - the phone put away while
-- the Character tab is open (your hands are free: no arm turned to show the
-- phone to the camera), or opened with F8. The same panel and keys; the game's
-- own actions are kept from those keys meanwhile (DOCK_BLOCK).
local docked = false
-- The game actions VISE's own menus keep from the game (scripts/lib/
-- ui_kit_game.luau, BLOCK): disabled every frame while docked.
local DOCK_BLOCK: { number } = {
    0x4CF871D0, 0x0F39B3D4, 0x972F8D1E, 0xE8342FF2, 0x580C4473, 0xF1301666, 0xAC4BD4F1, -- phone, radar, wheels, HUD
    0xD9D0E1C0, 0x8FFC75D6, 0xCEFD9220, 0x07CE1E61, 0xF84FA74F, 0xB2F377E8, 0xE30CD707, -- jump .. reload
    0xDE794E3E, 0xDB096B85, 0x06052D11, 0x7DCA9C75, 0xB73BCA77, 0xF19BE385, 0x9469BE68, -- cover .. draw weapon
    0xCEE12B50, 0xD0842EDF, 0xF78D7337, 0x7F8D09B8, 0x9959A6F0, 0xF8982F00, -- special .. lock-on
    0xF63A17F9, 0x26A18F47, 0x09A92B8B, 0xF6BB7378, 0x424BD2D2, 0xFEFAB9B4, 0x63A0D258, -- lock-on options .. horn
    0x65D24C98, 0x22E0F7E7, 0x9785CE13, 0x889A626F, 0x4D8FB4C1, 0xFDA83190, -- handbrake .. move
}
local function dock_block()
    for _, h in ipairs(DOCK_BLOCK) do
        pcall(vise.native.call, "PAD::DISABLE_CONTROL_ACTION", "i32,u32,b->", 0, h, false)
    end
end
local open = false -- the app on the phone is open
local on_phone: boolean? = nil -- VIbe can draw on the phone (nil: not heard yet)
local sel = 0 -- on the phone: 0 the tabs, n the nth row
local last_screen = ""
local phone_was_up = false
-- Whether VIbe has put the app on the phone since it opened: VIbe counts
-- its copies onto the screen; none a moment after opening means it did not
-- find the screen, and the app moves beside the phone.
local painted_at_open: number? = nil
local opened_for = 0.0
local checked = false

local function go(to: string)
    page = to
    sel = -1 -- the new page starts at its first row
    if app ~= nil then
        app.selected = 0
    end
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

-- The Character tab's own three: who it is (slot, preset, saved looks), the
-- body, and the clothes. A strip of tabs at the top of the list.
local EDIT_TABS = { "Character", "Body", "Clothing" }

-- Saved looks: the preset with everything chosen on it (body, skin, face, hair,
-- tattoos, clothes), under a name, to put on again.
local saved = {
    MOST = 24,
    list = {} :: { any },
    pick = 1,
    note = "",
    sure = false, -- Delete was chosen once
    named = nil :: ((string) -> ())?, -- waiting for the clipboard's text
    -- VIbe-Roster's slots, each with a character of its own ("3", "4"), and what the story character wore ("story")
    slots = {} :: { [string]: any },
    base = nil :: string?, -- the slot being edited is empty: what the editor showed when it was picked
    label = nil :: string?, -- the name of the saved look worn, and its preset
    label_model = nil :: string?,
}
do
    local kept = vise.storage.get("oc_saved")
    if type(kept) == "table" then
        for _, l in ipairs(kept) do
            if type(l) == "table" and type(l.name) == "string" and type(l.model) == "string" then
                table.insert(saved.list, l)
            end
        end
    end
end

function saved.copy(v: any): any
    if type(v) ~= "table" then
        return v
    end
    local out = {}
    for k, x in pairs(v) do
        out[k] = saved.copy(x)
    end
    return out
end

function saved.store()
    local ok, err = pcall(vise.storage.set, "oc_saved", saved.list)
    if not ok then
        saved.note = "Could not save: too many looks. Delete one."
        log("saving looks: " .. tostring(err))
    end
    return ok
end

function saved.now(label: string): any
    local b = body_index(char_model)
    return { name = label, model = char_model, body = saved.copy(shapes[b]), dress = saved.copy(dress[b]) }
end

-- "Look 3": the first number not in use.
function saved.free_name(): string
    for n = 1, saved.MOST + 1 do
        local label, taken = "Look " .. tostring(n), false
        for _, l in ipairs(saved.list) do
            taken = taken or l.name == label
        end
        if not taken then
            return label
        end
    end
    return "Look"
end

function saved.wear(l: any)
    if table.find(CHARACTER_MODELS, l.model) == nil or not model_valid(l.model) then
        saved.note = "This look's preset is not in this game"
        return
    end
    local b = body_index(l.model)
    shapes[b] = if type(l.body) == "table" then saved.copy(l.body) else {}
    dress[b] = if type(l.dress) == "table" then saved.copy(l.dress) else {}
    vise.storage.set("oc_dress_" .. b, dress[b])
    save_shape(b) -- (the editor hears of both)
    set_char_model(l.model)
    saved.base, saved.label, saved.label_model = nil, l.name, l.model
    saved.note = "Wearing " .. l.name
end

function saved.rows(add)
    if #saved.note > 0 then
        add({ kind = "info", label = saved.note })
    end
    add({
        kind = "action",
        label = "Save this look",
        detail = string.format("%d of %d", #saved.list, saved.MOST),
        on_select = function()
            saved.sure = false
            if #saved.list >= saved.MOST then
                saved.note = "All places are used: delete a look first"
                return
            end
            table.insert(saved.list, saved.now(saved.free_name()))
            if saved.store() then
                saved.pick = #saved.list
                saved.note = "Saved as " .. saved.list[saved.pick].name
            else
                table.remove(saved.list)
            end
        end,
    })
    if #saved.list == 0 then
        add({ kind = "info", label = "Keeps the preset, body, hair and clothes" })
        return
    end
    saved.pick = math.clamp(saved.pick, 1, #saved.list)
    local names = {}
    for i, l in ipairs(saved.list) do
        names[i] = l.name
    end
    local l = saved.list[saved.pick]
    add({ kind = "header", label = "Your looks" })
    add({
        kind = "choice",
        label = "Look",
        choices = names,
        value = saved.pick,
        on_change = function(v)
            saved.pick, saved.sure, saved.note = v, false, ""
        end,
    })
    add({ kind = "info", label = BODIES[body_index(l.model)] .. ", " .. model_label(l.model) })
    add({ kind = "action", label = "Wear it", on_select = function() saved.wear(l) end })
    add({
        kind = "action",
        label = "Replace with this look",
        on_select = function()
            local old = saved.list[saved.pick]
            saved.list[saved.pick] = saved.now(old.name)
            if saved.store() then
                saved.note = old.name .. " is now what you wear"
            else
                saved.list[saved.pick] = old
            end
        end,
    })
    add({
        kind = "action",
        label = "Rename",
        detail = "Ctrl+C a name first",
        on_select = function()
            saved.named = function(text: string)
                saved.named = nil
                if #text == 0 then
                    saved.note = "Copy a name first (Ctrl+C)"
                else
                    l.name = text
                    saved.store()
                    saved.note = "Renamed to " .. text
                end
            end
            servers_send({ op = "clip" })
        end,
    })
    add({
        kind = "action",
        label = if saved.sure then "Delete: choose again to confirm" else "Delete",
        on_select = function()
            if not saved.sure then
                saved.sure = true
                return
            end
            saved.sure = false
            saved.note = "Deleted " .. l.name
            table.remove(saved.list, saved.pick)
            saved.store()
        end,
    })
end
local edit_tab = math.clamp(tonumber(vise.storage.get("oc_edit_page")) or 1, 1, #EDIT_TABS)

local XCHAR_TARGETS = { "Slot 3", "Slot 4", "Story" }
local xchar_present = false
local xchar_target = math.clamp(tonumber(vise.storage.get("oc_xchar_target")) or 1, 1, #XCHAR_TARGETS)
vise.events.on("xchar:ready", function()
    if not xchar_present then
        xchar_present = true
        log("VIbe-Roster detected; editing " .. XCHAR_TARGETS[xchar_target])
    end
end)
do
    local kept = vise.storage.get("oc_slots")
    if type(kept) == "table" then
        for k, l in pairs(kept) do
            if type(l) == "table" and type(l.name) == "string" and type(l.model) == "string" then
                saved.slots[tostring(k)] = l
            end
        end
    end
end

-- A value written out, its keys in order: tells whether two looks are the same.
function saved.flat(v: any): string
    if type(v) ~= "table" then
        return tostring(v)
    end
    local parts = {}
    for k, x in pairs(v) do
        table.insert(parts, tostring(k) .. "=" .. saved.flat(x))
    end
    table.sort(parts)
    return "{" .. table.concat(parts, ",") .. "}"
end

function saved.key(): string
    local b = body_index(char_model)
    return char_model .. saved.flat(shapes[b]) .. saved.flat(dress[b])
end

function saved.slot(): string
    return if xchar_target == 1 then "3" elseif xchar_target == 2 then "4" else "story"
end

-- What the editor shows now becomes the character of the slot being edited.
function saved.keep()
    local l = saved.now(if saved.label ~= nil and saved.label_model == char_model then saved.label :: string else model_label(char_model))
    l.text = body_text(body_index(char_model), char_model)
    l.on = char_on
    local old = saved.slots[saved.slot()]
    if old ~= nil and saved.flat(old) == saved.flat(l) then
        return
    end
    saved.slots[saved.slot()] = l
    local ok, err = pcall(vise.storage.set, "oc_slots", saved.slots)
    if not ok then
        log("saving the slots: " .. tostring(err))
    end
end

-- Another slot to edit: the one left keeps its character, and the editor shows the new one's.
function saved.edit_slot(v: number)
    v = math.clamp(v, 1, #XCHAR_TARGETS)
    if v == xchar_target then
        return
    end
    if saved.slot() == "story" or saved.slots[saved.slot()] ~= nil then
        saved.keep()
    end
    xchar_target = v
    vise.storage.set("oc_xchar_target", v)
    local l = saved.slots[saved.slot()]
    if l ~= nil then
        saved.wear(l)
        saved.note = ""
    end
    -- A story character with nothing kept stays as they are: they never take a slot's look.
    char_on = if saved.slot() == "story" then l ~= nil and l.on == true else true
    vise.storage.set("oc_on", char_on)
    saved.base = if l == nil then saved.key() else nil
end
if xchar_target ~= 3 and saved.slots[saved.slot()] == nil then
    saved.base = saved.key()
end
pcall(vise.events.emit, "xchar:ping", {})

local function character_rows(add)
    local body = body_index(char_model)
    add({
        kind = "choice",
        subtabs = true, -- a strip of tabs on the phone; a choice row beside it
        label = "Edit",
        choices = EDIT_TABS,
        value = edit_tab,
        on_change = function(v)
            edit_tab = v
            vise.storage.set("oc_edit_page", v)
        end,
    })
    if #swap.note > 0 then
        add({ kind = "info", label = swap.note })
    end
    if edit_tab ~= 1 then
        if not char_on then
            add({ kind = "info", label = "Your story character's own look" })
            add({ kind = "info", label = "Pick a preset on the Character tab first" })
        elseif edit_tab == 2 then
            body_rows(add, body)
            wardrobe_rows(add, body, true)
            colour_rows(add, body)
        else
            wardrobe_rows(add, body)
            control_group(add, shapes[body], body, "Clothes fit", "fit")
        end
        return
    end
    if xchar_present then
        add({
            kind = "choice",
            label = "Character slot",
            choices = XCHAR_TARGETS,
            value = xchar_target,
            on_change = function(v)
                saved.edit_slot(v)
            end,
        })
        if xchar_target ~= 3 and saved.base ~= nil then
            add({ kind = "info", label = "Slot " .. saved.slot() .. " is empty: pick a preset or a saved look" })
            add({
                kind = "action",
                label = "Use this one in Slot " .. saved.slot(),
                on_select = function()
                    saved.base = nil
                end,
            })
        end
        if char_on and saved.base == nil and (xchar_target == 1 or xchar_target == 2) then
            local slot_num = if xchar_target == 1 then 3 else 4
            add({
                kind = "action",
                label = "Switch: Slot " .. tostring(slot_num),
                on_select = function()
                    vise.events.emit("xchar:switch", { slot = slot_num })
                end,
            })
            add({
                kind = "action",
                label = "Meet Up: Slot " .. tostring(slot_num),
                on_select = function()
                    vise.events.emit("xchar:partner", { slot = slot_num })
                end,
            })
            add({
                kind = "action",
                label = "Back to Story",
                on_select = function()
                    vise.events.emit("xchar:switch", { slot = 0 })
                end,
            })
        end
    end
    if not xchar_present or xchar_target == 3 then
        add({
            kind = "toggle",
            label = "Use the preset's look",
            value = char_on,
            on_change = function(v)
                char_on = v == true
                vise.storage.set("oc_on", char_on)
            end,
        })
    end
    if not char_on then
        add({ kind = "info", label = "Your story character's own look" })
        return
    end
    local age = age_index(char_model)
    add({ kind = "header", label = "Preset" })
    add({
        kind = "choice",
        label = "Body",
        choices = BODIES,
        value = body,
        on_change = function(v)
            pick_group(v, age)
        end,
    })
    add({
        kind = "choice",
        label = "Age",
        choices = AGES,
        value = age,
        on_change = function(v)
            pick_group(body, v)
        end,
    })
    local models, labels = styles_for(body, age)
    if #models > 0 then
        add({
            kind = "choice",
            label = "Preset",
            choices = labels,
            value = table.find(models, char_model) or 1,
            on_change = function(v)
                set_char_model(models[v])
            end,
        })
        add({
            kind = "action",
            label = "Surprise me",
            on_select = function()
                set_char_model(models[math.random(1, #models)])
            end,
        })
    else
        add({ kind = "info", label = "No looks of this kind in this game" })
    end
    add({ kind = "header", label = "Saved looks" })
    saved.rows(add)
end

local function lobby_rows(add)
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

    if vimp_on() then
        add({ kind = "info", label = "You are on a VI:MP server (see Servers)." })
        add({ kind = "info", label = "Leave it to use a lobby of your own." })
        return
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
            return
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
        if #swap.note > 0 then
            add({ kind = "info", label = swap.note })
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
            add({ kind = "action", label = "Close lobby", on_select = function() send({ op = "close" }) end })
        else
            add({ kind = "action", label = "Leave lobby", on_select = function() send({ op = "leave" }) end })
        end
    end
end

-- The Servers tab ------------------------------------------------------------
-- PortWatch's own names for the views, platforms and modes.

servers.VIEWS = { "browse", "favourites", "mine" }
servers.VIEW_NAMES = { "Browse", "Favourites", "My servers" }
servers.PLATFORMS = { "", "fastermp", "vimp", "americasm", "leonidamp" }
servers.PLATFORM_NAMES = { "All", "FasterMP", "VI:MP", "AmericasM", "LeonidaMP" }
servers.MODES = { "", "roleplay", "freeroam", "racing", "pvp", "coop", "other" }
servers.MODE_NAMES = { "Any", "Roleplay", "Freeroam", "Racing", "PvP", "Co-op", "Not said" }
servers.SORTS = { "players", "new", "name" }
servers.SORT_NAMES = { "Most players", "Newest", "Name" }
servers.ACCESS = { password = "Password", whitelist = "Whitelist", open = "Open to all" }

function servers.ask()
    servers.asked = 0.0
    servers_send(servers.query)
end

function servers.name_of(ids: { string }, names: { string }, id: any): string
    return names[table.find(ids, id) or 0] or ""
end

-- A change of the view or a filter starts at the first page.
function servers.set(key: string, value: any)
    servers.query[key] = value
    if key ~= "page" then
        servers.query.page = 0
    end
    servers.note = ""
    servers.ask()
end

function servers.go(to: string)
    servers.page = to
    sel = -1
end

function servers.open_details(id: string)
    servers.came_from = sel
    servers.details = nil
    servers.note = ""
    servers.go("details")
    servers_send({ op = "details", id = id })
end

function servers.back()
    servers.go("list")
    if servers.came_from > 0 then
        sel = servers.came_from
    end
    servers.came_from = 0
    servers.note = ""
    servers.ask()
end

function servers.players(s: any): string
    if type(s.players) ~= "number" then
        return "not listed now"
    end
    return if (s.max or 0) > 0 then string.format("%d/%d", s.players, s.max) else tostring(math.floor(s.players))
end

-- Text over several lines, broken between words.
function servers.wrap(text: string, width: number, most: number): { string }
    local lines, line = {}, ""
    for _, word in ipairs(string.split(text, " ")) do
        if #line > 0 and #line + 1 + #word > width then
            table.insert(lines, line)
            line = word
        else
            line = if #line > 0 then line .. " " .. word else word
        end
    end
    table.insert(lines, line)
    if #lines > most then
        lines[most] ..= " …"
    end
    return table.move(lines, 1, math.min(#lines, most), 1, {})
end

servers.JOIN = {
    game = { "Join now", "Joins in the game you are in" },
    link = { "Join", "Opens AmericasM, which starts the game itself" },
    command = { "Copy the join command", "Then paste it into the console" },
    copy = { "Copy the address", "" },
}

function servers.detail_rows(add)
    local s = servers.details
    if s == nil then
        add({ kind = "info", label = if #servers.note > 0 then servers.note else "One moment…" })
        add({ kind = "action", label = "Back", on_select = servers.back })
        return
    end
    add({ kind = "header", label = s.name })
    if #servers.note > 0 then
        for _, line in ipairs(servers.wrap(servers.note, 44, 3)) do
            add({ kind = "info", label = line })
        end
    end
    local how = servers.JOIN[s.how] or servers.JOIN.copy
    local hint = how[2]
    if s.how == "copy" then
        hint = if s.p == "fastermp" then "Then start the game with FasterMP and press F8"
            else "Then paste it in " .. s.platform .. "'s own launcher"
    elseif s.how == "game" and servers.client ~= "ready" then
        hint = "Joins with VI:MP's own launcher"
    elseif s.access == "password" and s.how == "game" then
        hint = "Copy the server's password first (Ctrl+C)"
    end
    add({
        kind = "action",
        label = how[1],
        on_select = function()
            servers.note = ""
            servers_send({ op = "join", id = s.id, name = name })
        end,
    })
    add({ kind = "info", label = hint })
    if s.how == "link" then
        add({ kind = "action", label = "Get AmericasM", detail = "Its website", on_select = function() servers_send({ op = "get", id = s.id }) end })
    end
    add({
        kind = "toggle",
        label = "Favourite",
        value = s.favourite == true,
        on_change = function(v)
            s.favourite = v == true
            servers_send({ op = "favourite", id = s.id, on = v == true })
        end,
    })
    add({ kind = "info", label = "Platform", detail = s.platform })
    add({ kind = "info", label = "Players", detail = servers.players(s) })
    local mode = servers.name_of(servers.MODES, servers.MODE_NAMES, s.mode)
    if #(s.mode or "") > 0 and #mode > 0 then
        add({ kind = "info", label = "Mode", detail = mode })
    end
    if servers.ACCESS[s.access] ~= nil then
        add({ kind = "info", label = "Access", detail = servers.ACCESS[s.access] })
    end
    if #(s.langs or "") > 0 then
        add({ kind = "info", label = "Language", detail = s.langs })
    end
    if #(s.desc or "") > 0 then
        for _, line in ipairs(servers.wrap(s.desc, 44, 7)) do
            add({ kind = "info", label = line })
        end
    end
    if s.mine then
        add({
            kind = "action",
            label = "Remove from My servers",
            on_select = function()
                servers_send({ op = "forget", id = s.id })
                servers.back()
            end,
        })
    end
    add({ kind = "action", label = "Back", on_select = servers.back })
end

-- Before a VI:MP server is joined: what it needs, and your mods. Those it would
-- not take are already chosen to turn off; the others are yours to choose.
function servers.check_rows(add)
    local c = servers.check
    add({ kind = "header", label = "Before you join" })
    if #servers.note > 0 then
        for _, line in ipairs(servers.wrap(servers.note, 44, 3)) do
            add({ kind = "info", label = line })
        end
    end
    local function leave_page()
        servers.note = ""
        servers.open_details(c ~= nil and c.id or "")
    end
    if c == nil then
        add({ kind = "info", label = "Asking the server which mods it takes…" })
        return
    end
    local join = function()
        servers.note = ""
        servers_send({ op = "join", id = c.id, name = name, checked = true })
        servers.open_details(c.id)
    end
    if c.way ~= "game" then
        if #c.need > 0 then
            add({ kind = "info", label = "This server needs VI:MP " .. c.need .. " or newer." })
        end
        add({ kind = "info", label = if #c.have > 0 then "The one in this game is " .. c.have .. "." else "VI:MP is not in this game." })
        if c.way == "link" then
            add({ kind = "action", label = "Join with VI:MP's launcher", on_select = join })
            add({ kind = "info", label = "It starts its own copy, not this VIbe" })
        else
            add({ kind = "action", label = "Get VI:MP", detail = "Its download page", on_select = function() servers_send({ op = "get", id = c.id }) end })
            add({ kind = "info", label = "Install and open it once, then join here" })
        end
        add({ kind = "action", label = "Back", on_select = leave_page })
        return
    end
    local chosen, refused = {}, 0
    for _, m in ipairs(c.mods) do
        if servers.off[m.file] then
            table.insert(chosen, m.file)
        end
        refused += if m.refused then 1 else 0
    end
    if c.restart then
        add({ kind = "info", label = "Restart the game, then join this server." })
    elseif #chosen > 0 then
        add({
            kind = "action",
            label = string.format("Turn off %d mod%s", #chosen, if #chosen == 1 then "" else "s"),
            on_select = function()
                servers_send({ op = "mods_off", files = chosen })
            end,
        })
        add({ kind = "info", label = "They come back when you leave" })
    else
        add({ kind = "action", label = if refused > 0 then "Join with these mods on" else "Join now", on_select = join })
    end
    if not c.said then
        add({ kind = "info", label = "The server did not say which mods it takes" })
    elseif c.resources > 0 then
        add({ kind = "info", label = "The server sends its own mods", detail = tostring(c.resources) })
    end
    local group = nil
    for _, m in ipairs(c.mods) do
        if group ~= m.refused then
            group = m.refused
            add({ kind = "header", label = if m.refused then (if c.said then "Not on this server's list" else "It may not take these") else "Your other mods" })
        end
        add({
            kind = "toggle",
            id = m.file,
            label = m.name,
            value = not servers.off[m.file],
            on_change = function(v)
                servers.off[m.file] = v ~= true
            end,
        })
    end
    add({ kind = "action", label = "Back", on_select = leave_page })
end

function servers.filter_rows(add)
    local q = servers.query
    local function filter(label: string, key: string, ids: { string }, names: { string })
        add({
            kind = "choice",
            label = label,
            choices = names,
            value = table.find(ids, q[key]) or 1,
            on_change = function(v)
                servers.set(key, ids[v])
            end,
        })
    end
    add({ kind = "header", label = "Filters" })
    filter("Platform", "platform", servers.PLATFORMS, servers.PLATFORM_NAMES)
    filter("Mode", "mode", servers.MODES, servers.MODE_NAMES)
    filter("Sort by", "sort", servers.SORTS, servers.SORT_NAMES)
    add({
        kind = "toggle",
        label = "Open to all",
        value = q.open,
        on_change = function(v)
            servers.set("open", v == true)
        end,
    })
    local n = if servers.list ~= nil then servers.list.total else 0
    add({ kind = "action", label = string.format("Show %d server%s", n, if n == 1 then "" else "s"), on_select = servers.back })
end

function servers.rows(add)
    if vimp_on() then
        local st = servers.status
        add({ kind = "header", label = if st.state == "joined" then "On a VI:MP server" else "Joining…" })
        add({ kind = "info", label = tostring(st.server) })
        if st.state == "joined" then
            add({ kind = "info", label = "Players", detail = tostring(st.players or 0) })
        end
        add({ kind = "action", label = "Leave server", on_select = function() servers_send({ op = "leave" }) end })
        return
    end
    if servers.page == "details" then
        servers.detail_rows(add)
        return
    elseif servers.page == "check" then
        servers.check_rows(add)
        return
    elseif servers.page == "filters" then
        servers.filter_rows(add)
        return
    end
    local q, l = servers.query, servers.list
    add({
        kind = "choice",
        subtabs = true,
        label = "View",
        choices = servers.VIEW_NAMES,
        value = table.find(servers.VIEWS, q.view) or 1,
        on_change = function(v)
            servers.list = nil
            servers.set("view", servers.VIEWS[v])
        end,
    })
    if #servers.note > 0 then
        for _, line in ipairs(servers.wrap(servers.note, 44, 3)) do
            add({ kind = "info", label = line })
        end
    end
    if q.view == "browse" then
        local on = {}
        for _, f in ipairs({
            servers.name_of(servers.PLATFORMS, servers.PLATFORM_NAMES, if q.platform ~= "" then q.platform else nil),
            servers.name_of(servers.MODES, servers.MODE_NAMES, if q.mode ~= "" then q.mode else nil),
            if q.open then "Open" else "",
        }) do
            if #f > 0 then
                table.insert(on, f)
            end
        end
        add({
            kind = "action",
            label = "Filters",
            detail = if #on > 0 then table.concat(on, " · ") else "All servers",
            on_select = function()
                servers.came_from = 0
                servers.go("filters")
            end,
        })
    elseif q.view == "mine" then
        add({
            kind = "action",
            label = "Join copied address",
            detail = "VI:MP host:port",
            on_select = function()
                servers_send({ op = "join_copied" })
            end,
        })
    end
    if l == nil or (not l.loaded and q.view == "browse") then
        add({ kind = "info", label = "Asking PortWatch for the servers…" })
        return
    end
    if (l.mods_off or 0) > 0 then
        add({
            kind = "action",
            label = "Turn my mods back on",
            detail = string.format("%d off", l.mods_off),
            on_select = function()
                servers_send({ op = "mods_on" })
            end,
        })
    end
    if #l.error > 0 then
        add({ kind = "info", label = l.error })
    end
    if l.total > 0 then
        add({ kind = "header", label = string.format("%d server%s · %d playing", l.total, if l.total == 1 then "" else "s", l.playing) })
    elseif #l.error == 0 then
        add({
            kind = "info",
            label = if q.view == "favourites" then "Turn on Favourite on a server to keep it here"
                elseif q.view == "mine" then "Servers you join are kept here"
                else "No server matches these filters",
        })
    end
    for _, sv in ipairs(l.rows) do
        add({
            kind = "action",
            id = sv.id,
            label = sv.name,
            detail = sv.platform .. " · " .. (if type(sv.players) == "number" then servers.players(sv) else "off"),
            on_select = function()
                servers.open_details(sv.id)
            end,
        })
    end
    if l.pages > 1 then
        local pages = {}
        for i = 1, l.pages do
            pages[i] = string.format("%d of %d", i, l.pages)
        end
        add({
            kind = "choice",
            id = "page",
            label = "Page",
            choices = pages,
            value = l.page + 1,
            on_change = function(v)
                l.page = v - 1
                servers.set("page", v - 1)
            end,
        })
    end
    if q.view == "browse" then
        add({ kind = "action", label = "Refresh", on_select = function() servers_send({ op = "refresh" }) end })
        add({ kind = "info", label = "List: PortWatch. Counts are the servers' own." })
    end
end

-- Every frame: the list is asked for again now and then while it is looked at.
function servers.tick(dt: number, looking: boolean)
    if looking and servers.page == "list" and not vimp_on() then
        servers.asked += dt
        if servers.asked >= 20.0 then
            servers.ask()
        end
    end
end

local function set_tab(t: number)
    if t == tab then
        return
    end
    tab = t
    sel = 0
    if app ~= nil then
        app.selected = 0
    end
    if tab == SERVERS then
        servers.page = "list"
        servers.ask()
    end
    browsing = tab == CHARACTER
    if browsing then
        pick_group(body_index(char_model), age_index(char_model))
    end
end

-- The rows of the tab shown; `with_tabs` puts the tab choice first (the app
-- beside the phone has no tab bar).
local function rows_now(with_tabs: boolean)
    local rows = {}
    local function add(row)
        table.insert(rows, row)
    end
    if with_tabs then
        add({
            kind = "choice",
            label = "View",
            choices = TABS,
            value = tab,
            on_change = function(v)
                set_tab(v)
            end,
        })
    end
    if tab == CHARACTER then
        character_rows(add)
    elseif tab == SERVERS then
        servers.rows(add)
    else
        lobby_rows(add)
    end
    return rows
end

-- The app beside the phone.
app = PhoneApp.create_app({
    id = "vibe_together",
    title = "VIbe Together",
    subtitle = "Play together",
    rows = {},
    on_back = function()
        if tab == SERVERS and servers.page ~= "list" and not vimp_on() then
            servers.back()
            app:set_rows(rows_now(true))
        elseif tab == LOBBY and (page == "join" or page == "create") then
            go("home")
            app:set_rows(rows_now(true))
        else
            app.visible = false
            browsing = false
        end
    end,
})
app.visible = false

-- The app on the phone ------------------------------------------------------

local rows = {}

local function selectable(row): boolean
    return row.kind == "action" or row.kind == "toggle" or row.kind == "choice"
end

local function next_row(from: number, step: number): number?
    local i = from + step
    while i >= 1 and i <= #rows do
        if selectable(rows[i]) then
            return i
        end
        i += step
    end
    return nil
end

local function phone_up(): boolean?
    local p = if type(vise.gameui) == "table" then vise.gameui.phone else nil
    if type(p) ~= "table" or type(p.is_open) ~= "function" then
        return nil
    end
    local ok, up = pcall(p.is_open)
    return if ok then up == true else nil
end

local function screen_of()
    local list = {}
    for _, row in ipairs(rows) do
        local entry: any = { kind = row.kind, label = row.label }
        if row.subtabs == true and type(row.choices) == "table" then
            entry.kind = "subtabs"
            entry.choices = row.choices
            entry.value = math.max(0, (tonumber(row.value) or 1) - 1)
        elseif row.kind == "choice" and type(row.choices) == "table" then
            entry.detail = row.choices[row.value]
        elseif type(row.detail) == "string" and #row.detail > 0 then
            entry.detail = row.detail
        end
        if row.kind == "toggle" then
            entry.on = row.value == true
        end
        table.insert(list, entry)
    end
    local screen = {
        title = "VIbe Together",
        tabs = TABS,
        tab = tab - 1,
        rows = list,
        footer = if sel == 0 then "◀▶ tab   ↓ list   B close"
            elseif tab == CHARACTER and char_on then "↑↓ move   ◀▶ change   Q/E turn   B back"
            else "↑↓ move   ◀▶ change   A select   B back",
    }
    if sel > 0 then
        screen.selected = sel - 1
    end
    if tab == CHARACTER then
        screen.banner = if char_on then model_label(char_model) else "Your story character"
    end
    return screen
end

local function show_screen()
    rows = rows_now(false)
    if sel == -1 then
        sel = next_row(0, 1) or 0
    end
    if sel > #rows or (sel > 0 and not selectable(rows[sel])) then
        sel = next_row(math.min(sel, #rows + 1), -1) or next_row(0, 1) or 0
    end
    local screen = screen_of()
    -- Said again only when it changed (the plugin draws it each time).
    local key = string.format("%d|%d|%d|%s", tab, sel, #rows, tostring(screen.banner))
    for _, r in ipairs(screen.rows) do
        key ..= "|" .. r.label .. "|" .. tostring(r.detail) .. "|" .. tostring(r.on) .. "|" .. tostring(r.value)
    end
    if key ~= last_screen then
        last_screen = key
        vise.events.emit(PHONE, { op = "show", screen = screen })
    end
end

local function close_app()
    if open then
        open = false
        if not docked then
            vise.events.emit(PHONE, { op = "hide" })
        end
    end
    docked = false
    app.visible = false
    browsing = false
    last_screen = ""
end

-- Closing the phone when the app opens from it: the app goes on the screen
-- (docked, the panel in a phone frame, the same keys) and the phone's own EXIT
-- is pressed for the player - the game's menu "back" action (VISE ui_kit's
-- back family; the phone's button that opens it did nothing: 7 presses in
-- 0.5.5), a frame at a time with PAD::SET_CONTROL_VALUE_NEXT_FRAME, until the
-- game says the phone is down. Given up after 3 s.
local BACK_ACTIONS = { 0x308588E6, 0x22A3B800, 0x156F7119 }
local phone_away = { on = false, t = 0.0, presses = 0, gap = 0.0, rest = 0.0 } -- rest: until the phone is looked at again
local function put_phone_away()
    phone_away = { on = true, t = 0.0, presses = 0, gap = 0.15, rest = 2.0 }
end
-- On each frame while under way; true once done (or given up).
local function phone_away_tick(dt: number): boolean
    if not phone_away.on then
        return true
    end
    phone_away.t += dt
    phone_away.gap -= dt
    local up = phone_up()
    if up == false and phone_away.presses > 0 then
        phone_away.on = false
        local h = BACK_ACTIONS[(phone_away.presses - 1) % #BACK_ACTIONS + 1]
        log(string.format("the phone is closed (back action %08x, %d presses); VIbe Together is on the screen", h, phone_away.presses))
        return true
    end
    if phone_away.t > 3.0 or (up == nil and phone_away.presses >= #BACK_ACTIONS) then
        phone_away.on = false
        log("the phone did not close (" .. tostring(phone_away.presses) .. " presses of back) - close it with its EXIT; VIbe Together stays on the screen")
        return true
    end
    if phone_away.gap <= 0.0 then
        -- One press of one of the back actions; the next one after a pause.
        phone_away.gap = 0.3
        phone_away.presses += 1
        local h = BACK_ACTIONS[(phone_away.presses - 1) % #BACK_ACTIONS + 1]
        pcall(vise.native.call, "PAD::ENABLE_CONTROL_ACTION", "i32,u32,b->", 0, h, true)
        pcall(vise.native.call, "PAD::SET_CONTROL_VALUE_NEXT_FRAME", "i32,u32,f32->b", 0, h, 1.0)
    end
    return false
end

-- from_tile: opened from the phone's own tile, so the phone is up whatever
-- the game says this frame; the app goes on the phone. F8 opens it beside the
-- phone when the phone is down.
local function open_app(from_tile: boolean?)
    if tab == SERVERS then
        servers.ask()
    end
    if from_tile == true then
        -- Opened from the phone: the app on the screen, the phone closed.
        vise.events.emit(PHONE, { op = "hide" })
        app.visible = false
        open = true
        docked = true
        phone_was_up = false
        opened_for = 0.0
        checked = true
        sel = 0
        browsing = tab == CHARACTER
        last_screen = ""
        show_screen()
        put_phone_away()
        return
    end
    if on_phone and phone_up() ~= false then
        app.visible = false
        open = true
        phone_was_up = false
        opened_for = 0.0
        checked = false
        sel = 0
        browsing = tab == CHARACTER
        last_screen = ""
        show_screen()
        return
    end
    if not vise.ui.available() then
        log("the app needs enable_overlay = true in vise.ini")
    end
    -- Docked on the screen: the same panel and keys as on the phone.
    app.visible = false
    open = true
    docked = true
    phone_was_up = false
    opened_for = 0.0
    checked = true -- nothing to ask the phone
    sel = 0
    browsing = tab == CHARACTER
    last_screen = ""
    show_screen()
end

vise.events.on("xchar:open_phone", function()
    if not (open or app.visible) then -- (Up moves through the list while the app is open: it never closes it)
        open_app()
    end
end)

-- VIbe-Roster's question for an empty slot was answered: the app opens on that slot's character.
function saved.open_for(info: any, sub: number, fresh: boolean)
    if type(info) ~= "table" or (info.slot ~= 3 and info.slot ~= 4) then
        return
    end
    local moved = xchar_target ~= info.slot - 2
    saved.edit_slot(info.slot - 2)
    char_on = true
    vise.storage.set("oc_on", true)
    if fresh and saved.base ~= nil then
        if moved then
            saved.wear({ name = model_label(char_model), model = char_model }) -- the preset with nothing changed on it
            saved.note = ""
        end
        saved.base = nil
    end
    edit_tab = sub
    vise.storage.set("oc_edit_page", sub)
    set_tab(CHARACTER)
    if not (open or app.visible) then
        open_app()
    end
end
vise.events.on("xchar:open_presets", function(info)
    saved.open_for(info, 1, false)
end)
vise.events.on("xchar:open_creator", function(info)
    saved.open_for(info, 1, true)
end)

local function pressed(key: string, pad: string): boolean
    return vise.input.just_pressed(key) or vise.input.pad_just_pressed(pad)
end

-- The phone's buttons, while the app is on it (VIbe keeps them from the
-- title meanwhile).
local function phone_input()
    local row = if sel > 0 then rows[sel] else nil
    if pressed("DOWN", "DPAD_DOWN") then
        sel = next_row(sel, 1) or sel
    elseif pressed("UP", "DPAD_UP") then
        sel = next_row(sel, -1) or 0
    elseif pressed("LEFT", "DPAD_LEFT") or pressed("RIGHT", "DPAD_RIGHT") then
        local step = if vise.input.just_pressed("LEFT") or vise.input.pad_just_pressed("DPAD_LEFT") then -1 else 1
        if row == nil then
            set_tab((tab - 1 + step) % #TABS + 1)
        elseif row.kind == "choice" and type(row.choices) == "table" and #row.choices > 0 then
            local v = (row.value - 1 + step) % #row.choices + 1
            if row.on_change then
                row.on_change(v)
            end
        elseif row.kind == "toggle" and row.on_change then
            row.on_change(not row.value)
        end
    elseif pressed("ENTER", "A") then
        if row == nil then
            sel = next_row(0, 1) or 0
        elseif row.kind == "action" and row.on_select then
            row.on_select(row)
        elseif row.kind == "toggle" and row.on_change then
            row.on_change(not row.value)
        elseif row.kind == "choice" and type(row.choices) == "table" and #row.choices > 0 and row.on_change then
            row.on_change(row.value % #row.choices + 1)
        end
    elseif pressed("BACKSPACE", "B") then
        if tab == SERVERS and servers.page ~= "list" and not vimp_on() then
            servers.back()
        elseif tab == LOBBY and (page == "join" or page == "create") then
            go("home")
        elseif sel > 0 then
            sel = 0
        else
            close_app()
            return
        end
    end
    show_screen()
    if not docked then
        vise.events.emit(PHONE, { op = "keep" })
    end
end

-- Every frame for whichever app is open.
local function update_app(dt: number)
    servers.tick(dt, tab == SERVERS and (open or app.visible))
    if open then
        opened_for += dt
        if not checked and opened_for > 1.5 then
            checked = true
            vise.events.emit(PHONE, { op = "ask" })
        end
        local up = if docked then nil else phone_up()
        if up == true then
            phone_was_up = true
        elseif up == false and phone_was_up then
            if tab == CHARACTER and char_on then
                -- Put away while choosing: the app stays, on the screen.
                docked = true
                vise.events.emit(PHONE, { op = "hide" })
                log("the phone is away: VIbe Together stays on the screen (B on the tabs closes it)")
            else
                close_app() -- the phone was put away
                return
            end
        end
        if docked and not phone_away.on then
            phone_away.rest -= dt
            if phone_away.rest <= 0.0 then
                phone_away.rest = 0.25
                if phone_up() == true then
                    put_phone_away() -- up again, or never put away: your hands stay free for the edit
                end
            end
        end
        if docked and phone_away_tick(dt) then
            dock_block()
        end
        if not phone_away.on then
            phone_input() -- (not while the phone is being closed: back would close the app too)
        end
    elseif app.visible then
        local input = app:handle_input()
        if input == "accept" or input == "left" or input == "right" then
            app:set_rows(rows_now(true)) -- a page or a setting changed
        end
        if not app.visible then
            browsing = false
        end
    end
end

-- When something outside the app changed (the lobby's state).
local function refresh_rows()
    if open then
        show_screen()
    elseif app.visible then
        app:set_rows(rows_now(true))
    end
end

-- The Character tab: you, seen from the front ----------------------------------

-- With "Use the preset's look" on, the look and every change go onto your own
-- story character through the body editor (see update_story), so while the
-- Character tab is open a camera of the app's own looks at you from the front:
-- each change shows on the real target. The phone in your hand faces away from
-- that camera, so the list shows on the overlay meanwhile (a copy of the
-- phone's rows and selection; the phone keeps the controls). Your own camera
-- setting is never touched: closing the tab, a vehicle or the script stopping
-- hands the view straight back to the game's camera. You hold still meanwhile;
-- Q / E or the right stick turn you.
local preview = { model = nil :: string? } -- no preset of the world is shown any more
local function preview_clear() end

local DRESS_CAM = vise.joaat("DEFAULT_SCRIPTED_CAMERA")
local ROT_ORDER_ZYX = 2
-- Where the camera stands: in front of you, a little above your middle.
local CAM_DIST = 2.3 -- in front of you (m)
local CAM_UP = 0.35 -- above your position (m)
local CAM_AIM_UP = 0.05 -- where it looks: your middle, a little up (m)
local CAM_FOV = 55.0 -- vertical field of view (degrees): head to toe
local TURN_SPEED = 2.2 -- turning you by hand (radians a second)
local dress_cam = { handle = nil :: number?, frozen = nil :: any, release = 0.0, failed = 0.0, said = false, x = 0.0, y = 0.0, z = 0.0, yaw = 0.0, pitch = 0.0 }

local function dress_cam_off()
    if dress_cam.handle ~= nil then
        local cam = dress_cam.handle :: number
        dress_cam.handle = nil
        pcall(vise.native.call, "CAMERA::RENDER_SCRIPT_CAMS", "b,b,i32,b,b,i32->", false, true, 250, true, false, 0)
        local ok, there = pcall(vise.native.call, "CAMERA::DOES_CAM_EXIST", "i32->b", cam)
        if ok and there then
            pcall(vise.native.call, "CAMERA::SET_CAM_ACTIVE", "i32,b->", cam, false)
            pcall(vise.native.call, "CAMERA::DESTROY_CAM", "i32,b->", cam, false)
        end
        log("the dressing camera is off; the game's camera is back")
    end
    if dress_cam.frozen ~= nil then
        pcall(vise.native.call, "ENTITY::FREEZE_ENTITY_POSITION", "h,b->", dress_cam.frozen, false)
        dress_cam.frozen = nil
        -- The body you play may not be the one held still: a look going on can give you another. Whoever you play
        -- now is let go too, and again every frame for a few seconds (0.5.6: stuck, walking on the spot, after the
        -- app closed).
        dress_cam.release = 3.0
    end
end

-- After the dressing camera: you are let go every frame for a few seconds, whatever body you play.
local function release_player(dt: number)
    if dress_cam.release <= 0.0 or dress_cam.handle ~= nil then
        return
    end
    dress_cam.release = math.max(0.0, dress_cam.release - dt)
    local me = player_ped()
    if me ~= nil then
        pcall(vise.native.call, "ENTITY::FREEZE_ENTITY_POSITION", "h,b->", me, false)
    end
end

vise.on_unload(function()
    dress_cam_off()
end)

-- Your position and heading (radians), on foot; nil otherwise.
local function player_on_foot(): (string?, number?, number?, number?, number?)
    local me = player_ped()
    if me == nil then
        return nil, nil, nil, nil, nil
    end
    local ok_v, in_car = ncall("PED::IS_PED_IN_ANY_VEHICLE", "h,b->b", me, false)
    if not ok_v or in_car == true then
        return nil, nil, nil, nil, nil
    end
    local ok_p, px, py, pz = ncall("ENTITY::GET_ENTITY_COORDS", "h,b->v3", me, true)
    local ok_h, h = ncall("ENTITY::GET_ENTITY_HEADING", "h->f32", me)
    if not (ok_p and ok_h) or type(px) ~= "number" or type(py) ~= "number" or type(pz) ~= "number" or type(h) ~= "number" then
        return nil, nil, nil, nil, nil
    end
    return me, px, py, pz, if HEADING_IN_RADIANS then h else math.rad(h)
end

-- The camera, made when the tab opens: in front of you, looking back at you.
local function dress_cam_on(): boolean
    if dress_cam.handle ~= nil then
        return true
    end
    if dress_cam.failed > 0.0 then
        return false
    end
    local me, px, py, pz, a = player_on_foot()
    if me == nil then
        return false
    end
    local ang = a :: number
    -- Forward for heading a is (-sin a, cos a); the camera faces back along it.
    local cx, cy, cz = (px :: number) - math.sin(ang) * CAM_DIST, (py :: number) + math.cos(ang) * CAM_DIST, (pz :: number) + CAM_UP
    local yaw = ang + math.pi
    local pitch = math.atan2(((pz :: number) + CAM_AIM_UP) - cz, CAM_DIST)
    local ok, cam = pcall(vise.native.call, "CAMERA::CREATE_CAMERA_WITH_PARAMS", "u32,v3,v3,f32,b,i32->i32", DRESS_CAM, cx, cy, cz, pitch, 0.0, yaw, CAM_FOV, true, ROT_ORDER_ZYX)
    if not ok or type(cam) ~= "number" or cam == 0 then
        dress_cam.failed = 5.0
        if not dress_cam.said then
            dress_cam.said = true
            log("could not make the dressing camera: " .. tostring(cam))
        end
        return false
    end
    dress_cam.handle = cam
    pcall(vise.native.call, "CAMERA::SET_CAM_ACTIVE", "i32,b->", cam, true)
    pcall(vise.native.call, "CAMERA::RENDER_SCRIPT_CAMS", "b,b,i32,b,b,i32->", true, true, 250, true, false, 0)
    pcall(vise.native.call, "ENTITY::FREEZE_ENTITY_POSITION", "h,b->", me, true)
    dress_cam.frozen = me
    log("the dressing camera is on, looking at you")
    return true
end

local function update_preview(dt: number)
    dress_cam.failed = math.max(0.0, dress_cam.failed - dt)
    local want = (open or app.visible) and tab == CHARACTER and char_on and vise.native.available()
    if not want then
        dress_cam_off()
        release_player(dt)
        mirror_on = false
        return
    end
    local cam = dress_cam_on()
    -- Another character can be put under you meanwhile (a slot's preset changed): the new one is held and turned.
    local now = player_ped()
    if cam and now ~= nil and now ~= dress_cam.frozen then
        pcall(vise.native.call, "ENTITY::FREEZE_ENTITY_POSITION", "h,b->", now, true)
        dress_cam.frozen = now
    end
    local m = cam and open
    if m ~= mirror_on then
        mirror_on = m
        refresh_rows() -- the overlay's copy, or none
    end
    if not cam then
        return
    end
    -- Turned by hand with Q / E or the right stick (the list keeps the arrows and the D-pad).
    local spin = 0.0
    if vise.input.is_down("Q") then
        spin += 1.0
    end
    if vise.input.is_down("E") then
        spin -= 1.0
    end
    local rx = vise.input.pad_axis("RX")
    if type(rx) == "number" and math.abs(rx) > 0.25 then
        spin -= rx
    end
    local me = dress_cam.frozen
    if spin ~= 0.0 and me ~= nil then
        local ok, h = ncall("ENTITY::GET_ENTITY_HEADING", "h->f32", me)
        if ok and type(h) == "number" then
            local turn = math.clamp(spin, -1.0, 1.0) * TURN_SPEED * dt
            ncall("ENTITY::SET_ENTITY_HEADING", "h,f32->", me, h + (if HEADING_IN_RADIANS then turn else turn * RAD))
        end
    end
end

-- The body to the editor: for the online character's model (played too) and the
-- model in the preview, while the online character is on.
local body_sent = { at = 0.0, rev = -1, rows = -1, models = {} :: { [string]: boolean } }

local function update_body(dt: number)
    local looking = (open or app.visible) and tab == CHARACTER
    if body_cat == nil then
        body_ask_in -= dt
        if (looking or char_on) and body_ask_in <= 0.0 then
            body_ask_in = 3.0
            vise.events.emit("vibe_together:body_ask", {})
        end
    end
    if body_sent.rows ~= body_rev and looking then
        body_sent.rows = body_rev
        refresh_rows()
    end
    if body_cat == nil then
        return
    end
    for k, d in pairs(kind_data) do
        if not d.done then
            d.wait += dt
            if d.wait > 3.0 then
                d.wait = 0.0
                ask_kind(k, #d.i)
            end
        end
    end
    if #wardrobe_kinds > 0 then
        fetch_next_kind(true) -- the kinds of saved choices, so their pieces can be sent
    end
    -- Which models wear a body now, and whether the played one is among them.
    local want: { [string]: boolean } = {}
    if char_on then
        local online = if swap.stage == "online" then swap.model else nil
        if online ~= nil then
            want[online] = true
        end
        if preview.model ~= nil and want[preview.model] == nil then
            want[preview.model] = false
        end
    end
    body_sent.at -= dt
    local changed = body_sent.rev ~= body_rev
    for m in pairs(body_sent.models) do
        if want[m] == nil then
            changed = true
        end
    end
    for m in pairs(want) do
        if body_sent.models[m] == nil then
            changed = true
        end
    end
    if not changed and body_sent.at > 0.0 then
        return
    end
    body_sent.at, body_sent.rev = BODY_LEASE, body_rev
    for m in pairs(body_sent.models) do
        if want[m] == nil then
            vise.events.emit(BODY, { model = ViseHelpers.model_hash64(m), body = "" })
        end
    end
    for m, played in pairs(want) do
        vise.events.emit(BODY, { model = ViseHelpers.model_hash64(m), body = body_text(body_index(m), m), player = played })
    end
    body_sent.models = want
end

-- The story-character route: with "Use the preset's look" on, the body
-- editor puts the preset's look on your story character (a
-- look of the other sex brings that person's body) and the Body and Clothing
-- choices into its own choices for that character, as F5's Save would. Off:
-- the character's own choices and look come back. Sent on every change, and
-- every 5 s in case the editor started again.
local STORY = "vibe_together:story"
local story_sent = { key = nil :: string?, look = nil :: string?, every = 0.0, editing = false }
local function update_story(dt: number)
    story_sent.every -= dt
    local use_extra_slot = xchar_present and (xchar_target == 1 or xchar_target == 2)
    -- The app is open: its keys are its own (no slot tiles behind it). Said again every 5 s, as the look is.
    local editing = open or app.visible
    if xchar_present and (editing ~= story_sent.editing or (editing and story_sent.every <= 0.0)) then
        story_sent.editing = editing
        vise.events.emit("xchar:editing", { on = if editing then 1 else 0 })
    end
    local text = if char_on then body_text(body_index(char_model), char_model) else ""
    local key = tostring(char_on) .. "|" .. tostring(use_extra_slot) .. "|" .. tostring(xchar_target) .. "|" .. tostring(saved.base == nil) .. "|" .. char_model .. "|" .. text
    if key == story_sent.key and story_sent.every > 0.0 then
        return
    end
    story_sent.key = key
    story_sent.every = 5.0

    if use_extra_slot then
        if saved.base ~= nil and saved.key() ~= saved.base then
            saved.base = nil -- something was chosen: the slot has a character now
        end
        if char_on and saved.base == nil then
            saved.keep()
        end
    end
    if xchar_present then
        for n = 3, 4 do
            local l = saved.slots[tostring(n)]
            if l ~= nil then
                vise.events.emit("xchar:set_slot", {
                    slot = n,
                    name = l.name,
                    model = l.model,
                    model_hash = ViseHelpers.model_hash64(l.model),
                    sex = if body_index(l.model) == 2 then "female" else "male",
                    body = l.text or "",
                })
            end
        end
    end
    if use_extra_slot then
        -- Your story character stays as they are.
        vise.events.emit(STORY, { on = false, look = "", body = "" })
        return
    end

    local look = tostring(char_on) .. "|" .. char_model
    if look ~= story_sent.look then
        story_sent.look = look
        log(if char_on then "your story character takes the look of " .. char_model else "your story character's own look")
    end
    vise.events.emit(STORY, { on = char_on, look = if char_on then char_model else "", body = text })
end

vise.events.on("vibe_together:story_state", function(st)
    if type(st) == "table" and st.ok == false then
        log("the body editor cannot put on the look of " .. tostring(st.look) .. " (not on its list of people)")
    end
end)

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
    if ON_VICEHOOK then
        -- ViceHook shows no name under a tile, and says which one was picked with an event.
        local id, why = vise.gameui.phone.app_add("vibe_together", "VIbe Together", vise.mm3_64("APP_ICON_DEFAULT"))
        if type(id) == "number" then
            tile_id = id
            pcall(vise.gameui.phone.selected_app) -- from the first ask on, it watches the phone
        else
            log("phone tile not yet: " .. tostring(why))
        end
        return
    end
    local id, err = GameUI.phone.app({
        id = "vibe_together",
        label = "VIbe Together",
        icon_path = "vibe_together/icon.png",
        on_open = function()
            open_app(true)
        end,
    })
    if type(id) == "number" then
        tile_id = id
    elseif err ~= nil then
        log("phone tile not yet: " .. tostring(err))
    end
end

if ON_VICEHOOK then
    vise.events.on("phone_select", function(e)
        if type(e) == "table" and e.home == true and tile_id ~= nil and e.focused == tile_id and not open then
            open_app(true)
        end
    end)
end

-- The body editor: pieces that do not stay on a preset (see misfit).
vise.events.on("vibe_together:wear_fail", function(f)
    if type(f) ~= "table" or type(f.model) ~= "string" or type(f.pieces) ~= "string" then
        return
    end
    local model = nil
    for _, m in ipairs({ char_model, preview.model, swap.model }) do
        if type(m) == "string" and string.upper(ViseHelpers.model_hash64(m)) == string.upper(f.model) then
            model = m
            break
        end
    end
    if model == nil then
        return
    end
    local m = misfit[model] or {}
    local n = 0
    for _, idx in ipairs(string.split(f.pieces, ",")) do
        if tonumber(idx) ~= nil and m[idx] ~= true then
            m[idx] = true
            n += 1
        end
    end
    if n == 0 then
        return
    end
    misfit[model] = m
    vise.storage.set("oc_misfit", misfit)
    log(tostring(n) .. " piece(s) do not stay on " .. model .. "; no longer offered on it")
    body_rev += 1 -- sent again without them
end)

vise.events.on("vibe_together:phone_state", function(s)
    if type(s) == "table" then
        local was = on_phone
        on_phone = s.available == true
        local painted = if type(s.painted) == "number" then s.painted else 0
        if open and checked and painted_at_open ~= nil and painted <= painted_at_open then
            log("VIbe did not find the phone's screen: the app opens beside the phone")
            on_phone = false
            close_app()
            open_app()
            return
        end
        if not open then
            painted_at_open = painted
        end
        if was == nil then
            log(if on_phone then "the app opens on the phone" else "this VIbe cannot draw on the phone: the app opens beside it")
        end
    end
end)
vise.events.emit(PHONE, { op = "ask" })

-- Asked again until the plugin answers (it may load after the script).
local ask_again = 2.0
local function ask_phone(dt: number)
    if on_phone ~= nil then
        return
    end
    ask_again -= dt
    if ask_again <= 0.0 then
        ask_again = 2.0
        vise.events.emit(PHONE, { op = "ask" })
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
    if (s.mode == "hosting" or s.mode == "joined") and was ~= "hosting" and was ~= "joined" then
        last_model = nil -- a new lobby has not heard our look yet
        look_acc = LOOK_EVERY
    end
    refresh_rows()
end)

-- The server browser: a page of the list, a server, what an ask did, and the
-- VI:MP client's state. On a VI:MP server the app's own lobby is left: VI:MP
-- shows the other players then.
vise.events.on("vibe_together:servers_state", function(m)
    if type(m) ~= "table" then
        return
    end
    local chosen = nil
    if m.kind == "list" then
        if m.view ~= servers.query.view then
            return -- an answer from before the view changed
        end
        chosen = if sel > 0 and rows[sel] ~= nil then rows[sel].id else nil
        servers.list = m
    elseif m.kind == "details" then
        if servers.page ~= "details" then
            return
        end
        servers.details = m
    elseif m.kind == "looking" then
        servers.note = ""
        servers.check = nil
        servers.off = {}
        servers.go("check")
    elseif m.kind == "check" then
        if servers.page ~= "check" then
            return
        end
        local first = servers.check == nil
        servers.check = m
        for _, x in ipairs(m.mods) do
            if first and x.refused and m.said then
                servers.off[x.file] = true
            end
        end
        if first and m.way == "game" and #m.mods == 0 and not m.restart then
            servers_send({ op = "join", id = m.id, name = name, checked = true }) -- nothing to choose
            servers.open_details(m.id)
        end
    elseif m.kind == "note" then
        servers.note = tostring(m.text or "")
    elseif m.kind == "clip" then
        if saved.named ~= nil then
            saved.named(tostring(m.text or ""))
        end
    elseif m.kind == "client" then
        local was = vimp_on()
        servers.client = if type(m.client) == "string" then m.client else "missing"
        servers.status = m.status
        local st = m.status
        if vimp_on() and not was then
            servers.note = ""
            sel = if tab == SERVERS then -1 else sel
            log("on VI:MP server " .. tostring(st.server) .. ": the app's own lobby is left")
            if state.mode ~= "off" then
                send({ op = "leave" })
            end
        elseif type(st) == "table" and st.state == "refused" and type(st.refused) == "string" and #st.refused > 0 then
            servers.note = "Not let in: " .. st.refused
        elseif was and not vimp_on() then
            servers.note = "Off the VI:MP server"
        end
    end
    refresh_rows()
    -- The list came in another order: stay on the server that was chosen.
    if chosen ~= nil and open and (rows[sel] == nil or rows[sel].id ~= chosen) then
        for i, row in ipairs(rows) do
            if row.id == chosen then
                sel = i
                show_screen()
                break
            end
        end
    end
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
    -- (Not before the plugin answers: with both loaders in one game, only one of them runs it.)
    if on_phone ~= nil and type(vise.gameui) == "table" and vise.gameui.available() then
        add_tile(dt)
    end
    GameUI.update()
    director:tick(dt)

    if vise.input.just_pressed(APP_KEY) then
        if open or app.visible then
            close_app()
        elseif on_phone == nil then
            log("vibe-together.asi has not answered: is it installed, or does the other loader run it?")
        else
            open_app()
        end
    end
    ask_phone(dt)
    update_app(dt)

    if vise.native.available() then
        update_preview(dt)
        update_character(dt)
        update_body(dt)
        update_story(dt)
        if state.mode == "hosting" or state.mode == "joined" then
            send_me(dt)
            update_copies()
        end
    end
end)

-- The phone on the screen --------------------------------------------------
-- The phone's screen drawn large on the right of the screen, in a phone, as
-- the plugin draws it on the phone (plugin/src/screen.rs: the same layout,
-- colours and font, in its 512 x 1024 units), while the camera faces you.
local PANEL_FONT = "vibe_together/Inter.ttf"
local P_BG_TOP = { 0x10, 0x13, 0x1A }
local P_BG_BOTTOM = { 0x1B, 0x1F, 0x2C }
local P_TEXT = { 0xF4, 0xF5, 0xF8 }
local P_MUTED = { 0x9A, 0xA1, 0xB2 }
local P_ACCENT = { 0x8E, 0x6B, 0xFF }
local P_ROW = { 0x24, 0x29, 0x37 }
local P_LINE = { 0x33, 0x39, 0x4A }
local P_STRIP = { 0x14, 0x16, 0x20 }
local P_W, P_H = 512, 1024
local P_MARGIN, P_HEADER_Y, P_TABS_Y, P_TABS_H, P_ROWS_Y, P_ROW_H, P_FOOTER_Y = 28, 92, 128, 52, 204, 70, 968
local panel = { x = 0.0, y = 0.0, s = 1.0, scroll = 0 }

local function prect(x: number, y: number, w: number, h: number, c: { number }, a: number?, round: number?)
    vise.ui.draw_rect(panel.x + x * panel.s, panel.y + y * panel.s, w * panel.s, h * panel.s, c[1] / 255, c[2] / 255, c[3] / 255, a or 1.0, (round or 0) * panel.s)
end

local function pfont(size: number): number?
    return vise.ui.load_font(PANEL_FONT, math.clamp(math.floor(size * panel.s + 0.5), 6, 128))
end

-- The overlay's font has the basic characters only (others showed as "?"):
-- the phone's arrows and quotes in plain ones.
local PANEL_PLAIN = { ["‹"] = "<", ["›"] = ">", ["↑↓"] = "Up/Down", ["◀▶"] = "Left/Right", ["…"] = "...", ["•"] = "*", ["’"] = "'" }
local function plain(t: string): string
    for from, to in pairs(PANEL_PLAIN) do
        t = (string.gsub(t, from, to))
    end
    return t
end

-- Width in screen units (512 across).
-- ViceHook draws a loaded font at one size only: there the panel uses its text of any size.
local function ppx(size: number): number
    return math.clamp(size * panel.s * 0.95, 6, 128)
end
local function pmeasure(t: string, size: number): number
    t = plain(t)
    if ON_VICEHOOK then
        local w = vise.ui.measure_text_px(t, ppx(size))
        return w / panel.s
    end
    local f = pfont(size)
    local w = vise.ui.measure_text(t, f)
    return w / panel.s
end

-- Text with its baseline at y (as the plugin's painter), cut at max_w.
local function ptext(x: number, y: number, size: number, c: { number }, t: string, max_w: number?, bold: boolean?)
    t = plain(t)
    local f = if ON_VICEHOOK then nil else pfont(size)
    local sx, sy = panel.x + x * panel.s, panel.y + (y - size * 0.80) * panel.s
    local clip = max_w ~= nil and pmeasure(t, size) > (max_w :: number)
    if clip then
        vise.ui.push_clip_rect(sx, sy - 2, (max_w :: number) * panel.s, size * 1.5 * panel.s)
    end
    if ON_VICEHOOK then
        vise.ui.draw_text_px(sx, sy, t, ppx(size), c[1] / 255, c[2] / 255, c[3] / 255, 1.0, if bold then 2 else 0)
    else
        vise.ui.draw_text(sx, sy, t, c[1] / 255, c[2] / 255, c[3] / 255, 1.0, f)
    end
    if bold and not ON_VICEHOOK then
        vise.ui.draw_text(sx + 0.7, sy, t, c[1] / 255, c[2] / 255, c[3] / 255, 1.0, f)
    end
    if clip then
        vise.ui.pop_clip_rect()
    end
end

local function draw_phone_panel()
    local vw, vh = vise.ui.viewport_size()
    if vw <= 0 or vh <= 0 then
        return
    end
    local screen = screen_of()
    panel.s = (vh * 0.80) / P_H
    local s = panel.s
    local sw, sh = P_W * s, P_H * s
    panel.x = vw - sw - vw * 0.05
    panel.y = (vh - sh) / 2
    -- The phone: a light body around the screen, an earpiece above it.
    local bx, by = 18, 46
    vise.ui.draw_rect(panel.x - bx * s, panel.y - by * s, sw + 2 * bx * s, sh + 2 * by * s, 0.80, 0.81, 0.84, 0.98, 58 * s)
    vise.ui.draw_rect_outline(panel.x - bx * s, panel.y - by * s, sw + 2 * bx * s, sh + 2 * by * s, 0.55, 0.56, 0.60, 1.0, 58 * s, 2.0)
    vise.ui.draw_rect(panel.x + sw / 2 - 46 * s, panel.y - 28 * s, 92 * s, 9 * s, 0.30, 0.31, 0.34, 1.0, 4.5 * s)
    -- The screen: the painter's gradient, in bands.
    prect(0, 0, P_W, P_H, P_BG_BOTTOM, 1.0, 34)
    local bands = 8
    for i = 0, bands - 1 do
        local t = i / (bands - 1)
        local c = {}
        for k = 1, 3 do
            c[k] = P_BG_TOP[k] + (P_BG_BOTTOM[k] - P_BG_TOP[k]) * t
        end
        local top = i * P_H / bands
        prect(0, top, P_W, P_H / bands + 1, c, 1.0, if i == 0 then 34 else 0)
    end
    prect(0, P_H - 40, P_W, 40, P_BG_BOTTOM, 1.0, 34)
    local w = P_W - 2 * P_MARGIN
    ptext(P_MARGIN, P_HEADER_Y, 34, P_TEXT, screen.title, w, true)
    -- The tabs.
    local on_tabs = screen.selected == nil
    prect(P_MARGIN, P_TABS_Y, w, P_TABS_H, P_ROW, 1.0, P_TABS_H / 2)
    local n = #screen.tabs
    local each = w / math.max(1, n)
    for i, name in ipairs(screen.tabs) do
        local x = P_MARGIN + each * (i - 1)
        local chosen = (i - 1) == screen.tab
        if chosen then
            prect(x + 4, P_TABS_Y + 4, each - 8, P_TABS_H - 8, P_ACCENT, if on_tabs then 1.0 else 0.6, (P_TABS_H - 8) / 2)
        end
        local tw = pmeasure(name, 21)
        ptext(x + (each - tw) / 2, P_TABS_Y + 34, 21, if chosen then P_TEXT else P_MUTED, name, each, chosen)
    end
    -- The banner (the preset's name).
    local top = P_ROWS_Y
    if screen.banner ~= nil and #screen.banner > 0 then
        prect(P_MARGIN, top, w, 96, P_ROW, 1.0, 18)
        ptext(P_MARGIN + 20, top + 38, 18, P_MUTED, "Look", 400)
        ptext(P_MARGIN + 20, top + 74, 28, P_TEXT, screen.banner, w - 40, true)
        top += 116
    end
    -- The rows, scrolled as on the phone.
    local list = screen.rows
    local fit = math.max(1, math.floor((P_FOOTER_Y - 40 - top) / P_ROW_H))
    local chosen_i = (screen.selected or 0) + 1
    if screen.selected == nil then
        panel.scroll = 0
    elseif chosen_i - 1 < panel.scroll then
        panel.scroll = chosen_i - 1
    elseif chosen_i - 1 >= panel.scroll + fit then
        panel.scroll = chosen_i - fit
    end
    panel.scroll = math.max(0, math.min(panel.scroll, #list - fit))
    for shown = 0, fit - 1 do
        local i = panel.scroll + shown + 1
        local row = list[i]
        if row == nil then
            break
        end
        local y = top + shown * P_ROW_H
        local is_chosen = screen.selected ~= nil and i == chosen_i
        if row.kind == "header" then
            ptext(P_MARGIN + 4, y + 46, 17, P_ACCENT, string.upper(row.label), w, true)
            prect(P_MARGIN + 4, y + 58, w - 8, 1, P_LINE)
        elseif row.kind == "subtabs" then
            local y0, h = y + 7, P_ROW_H - 14
            prect(P_MARGIN, y0, w, h, if is_chosen then P_TEXT else P_ACCENT, 1.0, h / 2)
            prect(P_MARGIN + 3, y0 + 3, w - 6, h - 6, P_STRIP, 1.0, (h - 6) / 2)
            local tabs_n = math.max(1, #row.choices)
            local each_t = (w - 12) / tabs_n
            for t, name in ipairs(row.choices) do
                local x = P_MARGIN + 6 + each_t * (t - 1)
                local on = (t - 1) == row.value
                if on then
                    prect(x + 1, y0 + 7, each_t - 2, h - 14, P_ACCENT, 1.0, (h - 14) / 2)
                end
                local tw = math.min(pmeasure(name, 21), each_t - 12)
                ptext(x + (each_t - tw) / 2, y0 + h / 2 + 8, 21, if on then P_TEXT else P_MUTED, name, each_t - 12, on)
            end
        elseif row.kind == "info" then
            local dw = if row.detail ~= nil then math.min(pmeasure(row.detail, 18), 180) + 12 else 0
            ptext(P_MARGIN + 4, y + 42, 20, P_MUTED, row.label, w - 8 - dw)
            if row.detail ~= nil then
                ptext(P_MARGIN + w + 8 - dw, y + 42, 18, P_MUTED, row.detail, 180)
            end
        else
            prect(P_MARGIN, y + 6, w, P_ROW_H - 12, if is_chosen then P_ACCENT else P_ROW, 1.0, 16)
            local right = 18
            if row.kind == "toggle" then
                local tx, ty = P_MARGIN + w - 74, y + 21
                prect(tx, ty, 56, 28, if row.on then (if is_chosen then P_TEXT else P_ACCENT) else P_LINE, 1.0, 14)
                prect(if row.on then tx + 30 else tx + 2, ty + 2, 24, 24, if row.on and is_chosen then P_ACCENT else P_TEXT, 1.0, 12)
                right = 86
            elseif row.kind == "choice" then
                local value = row.detail or ""
                local vwid = math.min(pmeasure(value, 20), 200)
                local x = P_MARGIN + w - 22 - vwid
                ptext(x - 20, y + 43, 22, P_TEXT, "‹", 16)
                ptext(x, y + 43, 20, P_TEXT, value, 200)
                ptext(P_MARGIN + w - 18, y + 43, 22, P_TEXT, "›", 16)
                right = vwid + 52
            elseif row.detail ~= nil then
                local dw = math.min(pmeasure(row.detail, 18), 180)
                ptext(P_MARGIN + w - 18 - dw, y + 43, 18, if is_chosen then P_TEXT else P_MUTED, row.detail, 180)
                right = dw + 28
            end
            ptext(P_MARGIN + 18, y + 43, 21, P_TEXT, row.label, w - 18 - right, is_chosen)
        end
    end
    -- Where the list is, when it does not all fit.
    if #list > fit then
        local track = fit * P_ROW_H
        local bar = math.max(24, track * fit / #list)
        local at = (track - bar) * panel.scroll / (#list - fit)
        prect(P_W - 12, top + at, 4, bar, P_LINE, 1.0, 2)
    end
    if screen.footer ~= nil then
        local fw = pmeasure(screen.footer, 18)
        ptext((P_W - fw) / 2, P_FOOTER_Y, 18, P_MUTED, screen.footer)
    end
end

vise.ui.on_hud(function()
    if app.visible then
        app:draw()
    elseif open and (docked or mirror_on) then
        draw_phone_panel()
    end
end)

vise.on_unload(function()
    if ON_VICEHOOK and tile_id ~= nil then
        pcall(vise.gameui.phone.app_remove, tile_id)
    end
    for m in pairs(body_sent.models) do
        pcall(vise.events.emit, BODY, { model = ViseHelpers.model_hash64(m), body = "" })
    end
    close_app()
    preview_clear()
    if vise.native.available() then
        back_to_story()
    end
    send({ op = "leave" })
    delete_all()
end)

log("ready: open VIbe Together from the phone, or press " .. APP_KEY)
