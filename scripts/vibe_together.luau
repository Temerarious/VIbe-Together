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
local ViseHelpers = require("vise_helpers")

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
    "a_m_x_aa_vagrantshirtless_mixed_mixed_low_00", "a_m_x_aa_vicecityphony_beachpop_mixed_high_00",
    "a_m_x_aa_vicecityphony_mixed_mixed_mid_00", "a_m_x_aa_vicecityphony_sports_mixed_mid_00",
    "a_m_x_aa_vicecityphony_swim_mixed_high_00", "a_m_x_aa_watersportslocals_swim_mixed_mid_00",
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
local function model_label(model: string): string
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
local function styles_for(body: number, age: number): ({ string }, { string })
    local models, labels, seen = {}, {}, {}
    for _, m in ipairs(CHARACTER_MODELS) do
        if string.sub(m, 3, 3) == BODY_CODE[body] and AGE_CODES[age][string.sub(m, 5, 5)] and model_valid(m) then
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
local w_kind = tonumber(vise.storage.get("oc_wkind")) or 1

local function set_dress(b: number, k: number, v: any)
    dress[b][tostring(k)] = v
    vise.storage.set("oc_dress_" .. b, dress[b])
    body_rev += 1
end

local function wardrobe_lines(b: number, lines: { string })
    for key, v in pairs(dress[b]) do
        if v == "none" then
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
    for n, idx in ipairs(idxs) do
        local style = styles[n] or ""
        table.insert(d.i, tonumber(idx) or 0)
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
        body_rev += 1 -- the rows show the kind now
    end
end)

local function wardrobe_rows(add, b: number)
    add({ kind = "header", label = "Wardrobe" })
    if body_cat == nil then
        add({ kind = "info", label = "Looking for the body editor…" })
        return
    end
    if #wardrobe_kinds == 0 then
        add({ kind = "info", label = "The body editor offers no wardrobe" })
        return
    end
    w_kind = math.clamp(w_kind, 1, #wardrobe_kinds)
    local kd = wardrobe_kinds[w_kind]
    local k = tonumber(kd.k) :: number
    local names = {}
    for n, x in ipairs(wardrobe_kinds) do
        names[n] = (if dress[b][tostring(x.k)] ~= nil then "• " else "") .. tostring(x.name)
    end
    add({
        kind = "choice",
        label = "Kind",
        choices = names,
        value = w_kind,
        on_change = function(v)
            w_kind = v
            vise.storage.set("oc_wkind", v)
        end,
    })
    local d = kind_data[k]
    if d == nil then
        d = { i = {}, s = {}, v = {}, styles = {}, of = {}, done = false, wait = 0.0 }
        kind_data[k] = d
        ask_kind(k, 0)
    end
    if not d.done then
        add({ kind = "info", label = "Loading " .. tostring(kd.name) .. "…" })
        return
    end
    local cur = dress[b][tostring(k)]
    -- "None" only where nothing shows that should not: hair and the like,
    -- and the accessories (hats on), not the main clothes.
    local none_ok = kd.hair == true or k >= 17
    local labels = { "Own" }
    if none_ok then
        table.insert(labels, "None")
    end
    local first = #labels
    for _, st in ipairs(d.styles) do
        table.insert(labels, st)
    end
    local at, cur_style = 1, nil
    if cur == "none" and none_ok then
        at = 2
    elseif type(cur) == "number" then
        for p, idx in ipairs(d.i) do
            if idx == cur then
                cur_style = d.s[p]
                at = first + (table.find(d.styles, d.s[p]) or 1)
                break
            end
        end
    end
    local function wear_style(style: string)
        local list = d.of[style]
        if list ~= nil and #list > 0 then
            set_dress(b, k, d.i[list[1]])
        end
    end
    add({
        kind = "choice",
        label = "Style",
        choices = labels,
        value = at,
        on_change = function(v)
            if v == 1 then
                set_dress(b, k, nil)
            elseif none_ok and v == 2 then
                set_dress(b, k, "none")
            else
                wear_style(d.styles[v - first])
            end
        end,
    })
    -- Long lists: a jump by first letter.
    if #d.styles > 30 then
        local letters, first_of = {}, {}
        for _, st in ipairs(d.styles) do
            local c = string.upper(string.sub(st, 1, 1))
            if first_of[c] == nil then
                first_of[c] = st
                table.insert(letters, c)
            end
        end
        local now = if cur_style ~= nil then string.upper(string.sub(cur_style, 1, 1)) else nil
        add({
            kind = "choice",
            label = "Jump to",
            choices = letters,
            value = (if now ~= nil then table.find(letters, now) else nil) or 1,
            on_change = function(v)
                wear_style(first_of[letters[v]])
            end,
        })
    end
    -- The colours (and versions) of the style worn.
    if cur_style ~= nil then
        local list = d.of[cur_style]
        if list ~= nil and #list > 1 then
            local colours, pos = {}, 1
            for n, p in ipairs(list) do
                local v = d.v[p]
                colours[n] = if #v > 0 then v else "Standard " .. tostring(n)
                if d.i[p] == cur then
                    pos = n
                end
            end
            add({
                kind = "choice",
                label = "Colour",
                choices = colours,
                value = pos,
                on_change = function(v)
                    set_dress(b, k, d.i[list[v]])
                end,
            })
        end
    end
    local count = 0
    for _ in pairs(dress[b]) do
        count += 1
    end
    if count > 0 then
        add({
            kind = "action",
            label = "Wear the look's own (" .. tostring(count) .. " changed)",
            on_select = function()
                dress[b] = {}
                vise.storage.set("oc_dress_" .. b, dress[b])
                body_rev += 1
            end,
        })
    end
end

-- The body ----------------------------------------------------------------------
--
-- Height, body fat, muscle, body sliders, skin tone and tattoos, through the body
-- editor that comes with VIbe Together (a build of the Modmee editor with an
-- interface for this app). The app sends the body as lines (see the editor's
-- vibe_ext.inc) for the online character's model, and the editor puts it on
-- everyone of that model, the played one included, while the app keeps asking.
-- Without the editor the rows say so and nothing is sent.

local BODY = "vibe_together:body"
local BODY_LEASE = 5.0 -- sent again this often (the editor lets go after 15 s)

local body_ask_in = 0.0

local HEIGHTS = { "Own" }
for i = 1, 12 do
    table.insert(HEIGHTS, "+" .. tostring(i * 2) .. "%")
end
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
local function body_text(b: number): string
    local s = shapes[b]
    local lines = {}
    if type(s.height) == "number" and s.height > 1 then
        table.insert(lines, string.format("size %.3f", 1.0 + (s.height - 1) * 0.02))
    end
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
    wardrobe_lines(b, lines)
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

-- Rows for the Character tab.
local function body_rows(add, b: number)
    add({ kind = "header", label = "Body" })
    if body_cat == nil then
        add({ kind = "info", label = "Looking for the body editor…" })
        add({ kind = "info", label = "Height, shape, skin and tattoos come with VIbe Together's body editor" })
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
    choice("Height", HEIGHTS, "height")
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
    add({ kind = "info", label = "Height only goes taller than the look's own" })
end

vise.events.on("vibe_together:body_catalog", function(cat)
    if type(cat) ~= "table" then
        return
    end
    local fresh = body_cat == nil
    cat.pairs = entries_of(cat.pairs, "\n")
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
    local want = char_on and in_lobby() and swap.failed_model ~= char_model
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
-- Two tabs, Lobby and Character. With a VIbe that can draw on the phone
-- (`VIbe_phone_*`, asked through the plugin), the app is drawn on the phone
-- in the player's hand and takes the phone's buttons while it is open: the
-- script says what is on the screen (`vibe_together:phone`) and the plugin
-- draws it. With an older VIbe it is drawn beside the phone (`PhoneApp`).
-- ---------------------------------------------------------------------------

local PHONE = "vibe_together:phone"
local TABS = { "Lobby", "Character" }
local tab = 1
local page = "home" -- the Lobby tab's page: home, join, create or lobby
local app -- the app beside the phone
local open = false -- the app on the phone is open
local on_phone: boolean? = nil -- VIbe can draw on the phone (nil: not heard yet)
local WINDOW_H = 340 -- the Character tab's window of the look, on the phone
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

local function character_rows(add)
    if #swap.note > 0 then
        add({ kind = "info", label = swap.note })
    end
    add({
        kind = "toggle",
        label = "Own character in lobbies",
        value = char_on,
        on_change = function(v)
            char_on = v == true
            vise.storage.set("oc_on", char_on)
        end,
    })
    if not char_on then
        add({ kind = "info", label = "You play lobbies as your story character" })
        return
    end
    local body, age = body_index(char_model), age_index(char_model)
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
            label = "Look",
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
    wardrobe_rows(add, body)
    body_rows(add, body)
    add({ kind = "info", label = "Your story character waits where you left them" })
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

local function set_tab(t: number)
    if t == tab then
        return
    end
    tab = t
    sel = 0
    if app ~= nil then
        app.selected = 0
    end
    browsing = tab == 2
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
    if tab == 2 then
        character_rows(add)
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
        if tab == 1 and (page == "join" or page == "create") then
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
        local entry = { kind = row.kind, label = row.label }
        if row.kind == "choice" and type(row.choices) == "table" then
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
        footer = if sel == 0 then "◀▶ tab   ↓ list   B close" else "↑↓ move   ◀▶ change   A select   B back",
    }
    if sel > 0 then
        screen.selected = sel - 1
    end
    if tab == 2 then
        screen.banner = if char_on then model_label(char_model) else "Your story character"
        if char_on then
            screen.window = WINDOW_H
        end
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
        key ..= "|" .. r.label .. "|" .. tostring(r.detail) .. "|" .. tostring(r.on)
    end
    if key ~= last_screen then
        last_screen = key
        vise.events.emit(PHONE, { op = "show", screen = screen })
    end
end

local function close_app()
    if open then
        open = false
        vise.events.emit(PHONE, { op = "hide" })
    end
    app.visible = false
    browsing = false
    last_screen = ""
end

local function open_app()
    if on_phone and phone_up() ~= false then
        app.visible = false
        open = true
        phone_was_up = false
        opened_for = 0.0
        checked = false
        sel = 0
        browsing = tab == 2
        last_screen = ""
        show_screen()
        return
    end
    if not vise.ui.available() then
        log("the app needs enable_overlay = true in vise.ini")
    end
    browsing = tab == 2
    app:set_rows(rows_now(true))
    app.visible = true
end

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
        if tab == 1 and (page == "join" or page == "create") then
            go("home")
        elseif sel > 0 then
            sel = 0
        else
            close_app()
            return
        end
    end
    show_screen()
    vise.events.emit(PHONE, { op = "keep" })
end

-- Every frame for whichever app is open.
local function update_app(dt: number)
    if open then
        opened_for += dt
        if not checked and opened_for > 1.5 then
            checked = true
            vise.events.emit(PHONE, { op = "ask" })
        end
        local up = phone_up()
        if up == true then
            phone_was_up = true
        elseif up == false and phone_was_up then
            close_app() -- the phone was put away
            return
        end
        phone_input()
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

-- The Character tab's model ----------------------------------------------------

-- The look being chosen: it stands where the camera on screen sees it whole,
-- on the left of the picture (the phone is held on the right), facing the
-- camera and turning; the phone's window shows that part of the picture.
-- The phone's own view decides the camera while the phone is up, so the spot
-- is found by asking the game where points would show on screen. If the look
-- leaves the picture (the player turned), it is moved back into it.
local preview_dir = NpcDirector.Director.new({ auto_cleanup_on_unload = true, default_cleanup_mode = "delete" })
local preview = {
    ped = nil :: string?,
    model = nil :: string?,
    pending = false,
    pending_for = 0.0,
    failed = nil :: string?,
    retry = 0.0,
    out_for = 0.0, -- how long it has been out of the picture
    shown = nil :: string?, -- the model last said to be in view (for the log)
    no_spot = false, -- said once that no spot was found
}
-- A look that would not spawn is tried again after this long.
local PREVIEW_RETRY = 3.0
-- A spawn that never answers is given up after this long.
local PREVIEW_GIVE_UP = 10.0
-- Out of the picture this long: moved back into it.
local PREVIEW_MOVE_AFTER = 1.0
-- A ped's position is about this far above its feet, and its head this far above it.
local FEET_BELOW = 1.0
local HEAD_ABOVE = 0.95

local function preview_clear()
    if preview.model ~= nil or preview.pending then
        preview_dir:cleanup("delete")
    end
    preview.ped = nil
    preview.model = nil
    preview.pending = false
    preview.shown = nil
    preview.out_for = 0.0
end

-- The game's own projection: a world point to 0..1 of the screen, or nil.
-- Also gives the raw answer, for the log.
local function game_to_screen(x: number, y: number, z: number): (number?, number?, string)
    local bx, by = buffer.create(8), buffer.create(8)
    local ok, on = ncall("GRAPHICS::GET_SCREEN_COORD_FROM_WORLD_COORD", "v3,buf,buf->b", x, y, z, bx, by)
    local sx, sy = buffer.readf32(bx, 0), buffer.readf32(by, 0)
    local raw = string.format("ok=%s on=%s x=%.3f y=%.3f", tostring(ok), tostring(on), sx, sy)
    if not ok or on ~= true then
        return nil, nil, raw
    end
    return sx, sy, raw
end

-- The camera on screen, read once a frame: position, its axes, the half
-- height of the view at 1 m (tan of half the vertical field of view) and the
-- screen's width over height.
local cam = { at = -1.0, ok = false, cx = 0.0, cy = 0.0, cz = 0.0, fx = 0.0, fy = 1.0, fz = 0.0, rx = 1.0, ry = 0.0, ux = 0.0, uy = 0.0, uz = 1.0, tanv = 0.0, aspect = 16 / 9, raw = "" }
local clock = 0.0

local function read_cam(): boolean
    if cam.at == clock then
        return cam.ok
    end
    cam.at = clock
    cam.ok = false
    local ok_c, cx, cy, cz = ncall("CAMERA::GET_FINAL_RENDERED_CAM_COORD", "->v3")
    local ok_r, pitch, roll, yaw = ncall("CAMERA::GET_FINAL_RENDERED_CAM_ROT", "i32->v3", 2)
    local ok_f, fov = ncall("CAMERA::GET_FINAL_RENDERED_CAM_FOV", "->f32")
    if not ok_f or type(fov) ~= "number" or fov <= 0.0 then
        ok_f, fov = ncall("CAMERA::GET_GAMEPLAY_CAM_FOV", "->f32")
    end
    local bw, bh = buffer.create(8), buffer.create(8)
    local ok_s = ncall("GRAPHICS::GET_ACTUAL_SCREEN_RESOLUTION", "buf,buf->", bw, bh)
    local sw, sh = buffer.readi32(bw, 0), buffer.readi32(bh, 0)
    cam.raw = string.format(
        "cam %s (%.1f, %.1f, %.1f) rot %s (%.3f, %.3f, %.3f) fov %s %s screen %s %dx%d",
        tostring(ok_c), tonumber(cx) or 0, tonumber(cy) or 0, tonumber(cz) or 0,
        tostring(ok_r), tonumber(pitch) or 0, tonumber(roll) or 0, tonumber(yaw) or 0,
        tostring(ok_f), tostring(fov), tostring(ok_s), sw, sh
    )
    if not (ok_c and ok_r and ok_f) or type(cx) ~= "number" or type(yaw) ~= "number" or type(fov) ~= "number" or type(pitch) ~= "number" then
        return false
    end
    -- Angles are radians in this build; a field of view under ~3.2 is too.
    local p, a = pitch, yaw
    if not HEADING_IN_RADIANS then
        p, a = math.rad(pitch), math.rad(yaw)
    end
    local vfov = if fov < 3.2 then fov else math.rad(fov)
    if vfov < 0.05 or vfov > 3.0 then
        return false
    end
    cam.cx, cam.cy, cam.cz = cx, cy, cz
    -- Forward for heading a: (-sin a, cos a), tilted up by the pitch.
    cam.fx, cam.fy, cam.fz = -math.sin(a) * math.cos(p), math.cos(a) * math.cos(p), math.sin(p)
    cam.rx, cam.ry = math.cos(a), math.sin(a)
    -- up = right x forward
    cam.ux = cam.ry * cam.fz
    cam.uy = -cam.rx * cam.fz
    cam.uz = cam.rx * cam.fy - cam.ry * cam.fx
    cam.tanv = math.tan(vfov / 2)
    cam.aspect = if ok_s and sw >= 320 and sh >= 200 then sw / sh else 16 / 9
    cam.ok = true
    return true
end

-- Our own projection from the camera on screen (roll ignored).
local function own_to_screen(x: number, y: number, z: number): (number?, number?)
    if not read_cam() then
        return nil, nil
    end
    local dx, dy, dz = x - cam.cx, y - cam.cy, z - cam.cz
    local depth = dx * cam.fx + dy * cam.fy + dz * cam.fz
    if depth < 0.1 then
        return nil, nil
    end
    local side = dx * cam.rx + dy * cam.ry
    local up = dx * cam.ux + dy * cam.uy + dz * cam.uz
    local sx = 0.5 + 0.5 * side / (depth * cam.tanv * cam.aspect)
    local sy = 0.5 - 0.5 * up / (depth * cam.tanv)
    if sx < -0.5 or sx > 1.5 or sy < -0.5 or sy > 1.5 then
        return nil, nil
    end
    return sx, sy
end

-- Which projection worked, for the log: the game's is used when it answers.
local projection_used = nil :: string?

-- A world point to 0..1 of the screen, or nil off screen.
local function to_screen(x: number, y: number, z: number): (number?, number?)
    local gx, gy = game_to_screen(x, y, z)
    if gx ~= nil then
        if projection_used ~= "game" then
            projection_used = "game"
            log("placing the look with the game's projection")
        end
        return gx, gy
    end
    local ox, oy = own_to_screen(x, y, z)
    if ox ~= nil and projection_used ~= "own" then
        projection_used = "own"
        log("the game's projection gives nothing; placing the look with our own from the camera")
    end
    return ox, oy
end

-- Check 1 of the handoff: both projections of the player's own head, once
-- each time the tab opens, on the phone or beside it (F7).
local probe_said = {} :: { [string]: boolean }
local function probe_projection(on_phone: boolean)
    local key = if on_phone then "app on the phone" else "app beside the phone"
    if probe_said[key] then
        return
    end
    local me = player_ped()
    if me == nil then
        return
    end
    local ok, x, y, z = ncall("ENTITY::GET_ENTITY_COORDS", "h,b->v3", me, true)
    if not ok or type(x) ~= "number" then
        return
    end
    probe_said[key] = true
    local _, _, raw = game_to_screen(x, y, z + 0.8)
    local ox, oy = own_to_screen(x, y, z + 0.8)
    log(string.format(
        "projection check (%s), your head: game %s; ours %s; %s",
        key, raw,
        if ox ~= nil then string.format("x=%.3f y=%.3f", ox, oy :: number) else "off screen",
        cam.raw
    ))
end

-- Where a person standing at (x, y), position height z, shows: true when
-- feet and head are both in the left part of the picture.
local function fits_left(x: number, y: number, z: number): boolean
    local fx, fy = to_screen(x, y, z - FEET_BELOW)
    local hx, hy = to_screen(x, y, z + HEAD_ABOVE)
    if fx == nil or fy == nil or hx == nil or hy == nil then
        return false
    end
    local inside = function(sx: number, sy: number): boolean
        return sx >= 0.04 and sx <= 0.46 and sy >= 0.04 and sy <= 0.96
    end
    return inside(fx, fy) and inside(hx, hy)
end

-- A spot the camera on screen sees whole, on the left: the nearest that
-- fits, at the player's height. Returns x, y, z and a heading facing the
-- camera, or nil.
local function find_spot(): (number?, number?, number?, number?)
    local me = player_ped()
    if me == nil then
        return nil, nil, nil, nil
    end
    local ok_p, _, _, pz = ncall("ENTITY::GET_ENTITY_COORDS", "h,b->v3", me, true)
    local ok_c, cx, cy = ncall("CAMERA::GET_FINAL_RENDERED_CAM_COORD", "->v3")
    local ok_r, _, _, yaw = ncall("CAMERA::GET_FINAL_RENDERED_CAM_ROT", "i32->v3", 2)
    if not (ok_p and ok_c and ok_r) or type(yaw) ~= "number" or type(cx) ~= "number" or type(cy) ~= "number" then
        return nil, nil, nil, nil
    end
    local a = if HEADING_IN_RADIANS then yaw else math.rad(yaw)
    for _, dist in ipairs({ 2.2, 2.7, 3.2, 3.8, 4.5, 5.5, 6.5 }) do
        -- From well left of the view's middle toward it (an angle to the
        -- left is a larger heading).
        for _, side in ipairs({ 30, 24, 18, 13, 8, 4 }) do
            local h = a + math.rad(side)
            local x, y = cx - math.sin(h) * dist, cy + math.cos(h) * dist
            if fits_left(x, y, pz) then
                local facing = math.atan2(-(cx - x), cy - y)
                return x, y, pz, if HEADING_IN_RADIANS then facing else math.deg(facing)
            end
        end
    end
    return nil, nil, nil, nil
end

-- Asks VIbe for the part of the picture the look stands in, for the
-- phone's window: from its feet to above its head, as wide as the window
-- is shaped. False when the look is not in the picture.
local function view_of(ped: string): boolean
    local ok, x, y, z = ncall("ENTITY::GET_ENTITY_COORDS", "h,b->v3", ped, true)
    if not ok then
        return false
    end
    local fx, fy = to_screen(x, y, z - FEET_BELOW - 0.05)
    local hx, hy = to_screen(x, y, z + HEAD_ABOVE)
    if fx == nil or hx == nil or fy == nil or hy == nil then
        if preview.shown ~= nil then
            preview.shown = nil
            log("the look is out of the picture")
        end
        return false
    end
    local tall = math.abs(fy - hy) * 1.12
    if tall < 0.02 then
        return false
    end
    local mid_x, mid_y = (fx + hx) / 2, (fy + hy) / 2
    if preview.shown ~= preview.model then
        preview.shown = preview.model
        log(string.format("the look is in the picture at %.2f, %.2f (%.0f%% of its height)", mid_x, mid_y, tall * 100))
    end
    if open then
        -- The window is 456 by WINDOW_H on a 512 by 1024 screen; the frame
        -- is about 16:9, so a part `tall` high is this wide to keep the shape.
        local wide = tall * (456 / WINDOW_H) * (9 / 16)
        vise.events.emit(PHONE, { op = "view", x = mid_x - wide / 2, y = mid_y - tall / 2, w = wide, h = tall })
    end
    return true
end

local function update_preview(dt: number)
    preview_dir:tick(dt)
    clock += dt
    local want = (open or app.visible) and tab == 2 and char_on and vise.native.available()
    if not want then
        preview_clear()
        probe_said = {}
        return
    end
    probe_projection(open)
    local ped = preview.ped
    if ped ~= nil and exists(ped) then
        local ok, h = ncall("ENTITY::GET_ENTITY_HEADING", "h->f32", ped)
        if ok then
            local turn = if HEADING_IN_RADIANS then dt * 0.8 else dt * 0.8 * RAD
            ncall("ENTITY::SET_ENTITY_HEADING", "h,f32->", ped, h + turn)
        end
        if view_of(ped) then
            preview.out_for = 0.0
        else
            preview.out_for += dt
            if preview.out_for > PREVIEW_MOVE_AFTER then
                preview.out_for = 0.0
                local x, y, z, facing = find_spot()
                if x ~= nil then
                    ViseHelpers.teleport_entity(ped, x :: number, y :: number, z :: number, facing)
                    log("moved the look back into the picture")
                end
            end
        end
    elseif ped ~= nil then
        log("the look " .. tostring(preview.model) .. " was removed by the game; showing it again")
        preview_clear()
    end
    if preview.failed ~= nil then
        preview.retry -= dt
        if preview.retry <= 0.0 then
            preview.failed = nil
        end
    end
    if preview.pending then
        preview.pending_for += dt
        if preview.pending_for > PREVIEW_GIVE_UP then
            log("the look " .. tostring(preview.model) .. " did not appear in 10 s; trying again")
            preview.failed = preview.model
            preview.retry = PREVIEW_RETRY
            preview_clear()
        end
        return
    end
    if preview.model == char_model or preview.failed == char_model then
        return
    end
    preview_clear()
    local me = player_ped()
    if me == nil then
        return
    end
    local x, y, z, facing = find_spot()
    if x == nil then
        -- Nowhere the camera sees a whole person (a wall close in front):
        -- in front of the player, as the look first stood; moved into the
        -- picture once the view opens up.
        if not preview.no_spot then
            preview.no_spot = true
            log("no spot in the picture shows a whole person here; the look stands in front of you")
        end
        local ok, px, py, pz = ncall("ENTITY::GET_ENTITY_COORDS", "h,b->v3", me, true)
        local ok_h, h = ncall("ENTITY::GET_ENTITY_HEADING", "h->f32", me)
        if not ok or not ok_h then
            return
        end
        local rad = if HEADING_IN_RADIANS then h else h / RAD
        x, y, z = px - math.sin(rad) * 2.4, py + math.cos(rad) * 2.4, pz
        facing = h + (if HEADING_IN_RADIANS then math.pi else 180.0)
    else
        preview.no_spot = false
    end
    local model = char_model
    preview.model = model
    preview.pending = true
    preview.pending_for = 0.0
    log("showing the look " .. model)
    preview_dir:spawn_async({
        model = ViseHelpers.model_hash64(model),
        x = x :: number,
        y = y :: number,
        z = z :: number,
        heading = facing :: number,
        snap_ground = true,
        mission_entity = true,
        block_non_temp_events = true,
        invincible = true,
        tag = "vibe_together_preview",
    }, function(new_ped, err)
        if preview.model ~= model or not preview.pending then
            if new_ped ~= nil then
                preview_dir:delete(new_ped)
            end
            return
        end
        preview.pending = false
        if new_ped == nil then
            log("could not show the look " .. model .. ": " .. tostring(err))
            preview.failed = model
            preview.retry = PREVIEW_RETRY
            preview.model = nil
            return
        end
        preview.ped = new_ped
        ncall("ENTITY::FREEZE_ENTITY_POSITION", "h,b->", new_ped, true)
        log("the look " .. model .. " is standing in front of you")
    end)
end

-- The body to the editor: for the online character's model (played too) and the
-- model in the preview, while the online character is on.
local body_sent = { at = 0.0, rev = -1, rows = -1, models = {} :: { [string]: boolean } }

local function update_body(dt: number)
    local looking = (open or app.visible) and tab == 2
    if body_cat == nil then
        body_ask_in -= dt
        if looking and body_ask_in <= 0.0 then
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
        vise.events.emit(BODY, { model = ViseHelpers.model_hash64(m), body = body_text(body_index(m)), player = played })
    end
    body_sent.models = want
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
        if open or app.visible then
            close_app()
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
        if state.mode == "hosting" or state.mode == "joined" then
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
