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

local function in_lobby(): boolean
    return state.mode == "hosting" or state.mode == "joined"
end

-- Every frame: keeps the player in the right character.
local function update_character(dt: number)
    char_dir:tick(dt)
    swap.wait = math.max(0.0, swap.wait - dt)
    local want = char_on and in_lobby() and swap.failed_model ~= char_model
    if swap.stage == "online" then
        local ped = swap.online_ped
        if swap.wait > 0.0 then
            return
        elseif not want or (swap.model ~= char_model and char_on) then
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
-- ---------------------------------------------------------------------------

local page = "home"
local app

local function go(to: string)
    page = to
    if app ~= nil then
        app.selected = 0 -- the new page starts at its first row
    end
    if to == "join" then
        send({ op = "scan" })
    end
    if to == "character" then
        pick_group(body_index(char_model), age_index(char_model))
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
    local function character_note()
        if #swap.note > 0 then
            add({ kind = "info", label = swap.note })
        end
    end

    if page == "home" then
        message()
        add({ kind = "info", label = "Playing as " .. name })
        add({ kind = "action", label = "Join a lobby", on_select = function() go("join") end })
        add({ kind = "action", label = "Create a lobby", on_select = function() go("create") end })
        add({
            kind = "action",
            label = "Online character",
            detail = if char_on then model_label(char_model) else "story character",
            on_select = function() go("character") end,
        })
    elseif page == "character" then
        character_note()
        add({
            kind = "toggle",
            label = "Own character in lobbies",
            value = char_on,
            on_change = function(v)
                char_on = v == true
                vise.storage.set("oc_on", char_on)
            end,
        })
        if char_on then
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
            add({ kind = "info", label = "Your story character waits where you left them" })
        end
        add({ kind = "action", label = "Back", on_select = function() go("home") end })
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
        character_note()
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
    return rows
end

app = PhoneApp.create_app({
    id = "vibe_together",
    title = "VIbe Together",
    subtitle = "Play together",
    rows = {},
    on_back = function()
        if page == "join" or page == "create" or page == "character" then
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
        if app.visible then
            app.visible = false
        else
            open_app()
        end
    end
    if app.visible then
        local input = app:handle_input()
        if input == "accept" or input == "left" or input == "right" then
            refresh_rows() -- a page or a setting changed
        end
    end

    if vise.native.available() then
        update_character(dt)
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
    if vise.native.available() then
        back_to_story()
    end
    send({ op = "leave" })
    delete_all()
end)

log("ready: open VIbe Together from the phone, or press " .. APP_KEY)
