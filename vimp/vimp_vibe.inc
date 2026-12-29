// VIbe Together: joining a VI:MP server from the game (GPL-3.0-or-later, like VI:MP).
//
// VI:MP joins the server in vimp.ini's `server` when the game starts. With VIbe Together the player picks one
// from its app while the game runs, so this client:
//   - starts idle with `server=none` (or empty): no socket, no HELLO, and none of the session's work each frame,
//     so the story plays as without VI:MP;
//   - joins, leaves or changes servers when asked through the exports below (vimp_vibe_connect, vimp_vibe_leave),
//     between two frames of its own script (the ask is only noted on the caller's thread);
//   - says how it is going in vimp_vibe_status (JSON, made once a frame).
// Included into vimp.cpp's namespace after netDisconnect (it uses the session's state the same way).

namespace vibe {

std::mutex g_mx;
struct Ask {
    bool pending = false;
    bool leave = false;
    std::string server, password, name;
};
Ask g_ask;
bool g_idle = false;        // no server: the session's work is skipped
std::string g_status = "{}";  // made in pump(), read by vimp_vibe_status

bool idleServer(const std::string& s) {
    std::string t;
    for (char c : s)
        if (!std::isspace(static_cast<unsigned char>(c))) t += static_cast<char>(std::tolower(static_cast<unsigned char>(c)));
    return t.empty() || t == "none" || t == "off";
}

std::string jsonStr(const std::string& s) {
    std::string o = "\"";
    for (unsigned char c : s) {
        if (c == '"' || c == '\\') { o += '\\'; o += static_cast<char>(c); }
        else if (c < 0x20) { char b[8]; std::snprintf(b, sizeof b, "\\u%04x", c); o += b; }
        else o += static_cast<char>(c);
    }
    return o + "\"";
}

// Out of the server we are on: as netDisconnect, without the box, the countdown or closing the game.
void leaveServer(uint64_t now) {
    if (g_sock != INVALID_SOCKET) {
        if (g_myId >= 0) sendMsg(Writer(BYE));
        closesocket(g_sock);
        g_sock = INVALID_SOCKET;
    }
    for (auto it = g_remotes.begin(); it != g_remotes.end();) {
        if (it->first == kMirrorId) { ++it; continue; }
        deletePed(it->second);
        it = g_remotes.erase(it);
    }
    g_myId = -1;
    g_lastFromServer = 0;
    g_lastHeard = 0;
    g_everJoined = false;
    g_refused.clear();
    g_lost = netlost::Watch{};
    g_lateness.clear();
    g_session = newSession();
    g_relSend = RelSend{};
    g_relRecv = RelRecv{};
    g_netCaps = 0;
    g_sessionToken.store(0, std::memory_order_relaxed);
    g_quantDec.reset();
    vsync::reset();
    objsync::reset();
    pedactivity::reset();
    trafficsync::reset();
    crimesync::reset();
    polishsync::reset();
    g_controlsVersion.clear();
    scripts::reset();
    drops::reset();
    logsend::reset();
    ui::rosterReset();
    // What is the last server's and not the session's (14-15 December: every change of server said "Lost the
    // connection" at the new one's welcome, from the old server's last pong; the old server's clock offset was kept;
    // our car was asked back under the old server's entity number).
    g_lastPong = 0;
    g_clock.have = false;
    g_reclaim.clear();
    for (auto& [local, mv] : g_myVehicles) mv.net = 0;  // claimed anew at the welcome
    ui::g_link = 0;
    ui::g_serverVerAsked = false;
    {
        std::lock_guard<std::mutex> lock(ui::g_serverVerMu);
        ui::g_serverVer.clear();
    }
    g_lastHello = 0;
    (void)now;
}

void makeStatus() {
    int players = 0;
    for (auto& [id, r] : g_remotes)
        if (id != kMirrorId && r.kind == ENTITY_PLAYER && !r.left) ++players;
    const char* state = !g_refused.empty() ? "refused"
                        : g_idle ? "idle"
                        : g_lost.dropped ? "lost"
                        : g_myId >= 0 ? "joined"
                        : "joining";
    std::string s = std::string("{\"api\":1,\"state\":\"") + state + "\",\"server\":" + jsonStr(g_idle ? "" : g_cfg.server) +
                    ",\"id\":" + std::to_string(g_myId) + ",\"players\":" + std::to_string(players) +
                    ",\"name\":" + jsonStr(g_cfg.name) + ",\"version\":" + jsonStr(VIMP_VERSION_STR) +
                    ",\"refused\":" + jsonStr(g_refused) + "}";
    std::lock_guard<std::mutex> lock(g_mx);
    g_status = std::move(s);
}

// Once a frame, before the session's work: an ask taken up, and the status made.
void pump(uint64_t now) {
    Ask ask;
    {
        std::lock_guard<std::mutex> lock(g_mx);
        if (g_ask.pending) {
            ask = g_ask;
            g_ask = Ask{};
        }
    }
    if (ask.pending) {
        leaveServer(now);
        if (ask.leave || idleServer(ask.server)) {
            g_idle = true;
            logf("vibe: left the server; idle until VIbe Together asks for another");
        } else {
            g_cfg.server = ask.server;
            g_cfg.password = ask.password;
            if (!ask.name.empty()) g_cfg.name = ask.name;  // the name VIbe Together plays under
            if (openSocket()) {
                g_idle = false;
                logf("vibe: joining %s (asked by VIbe Together)", g_cfg.server.c_str());
            } else {
                g_idle = true;
                g_refused = "could not reach " + g_cfg.server;
                logf("vibe: cannot join %s (see above): idle", g_cfg.server.c_str());
            }
        }
    }
    makeStatus();
}

}  // namespace vibe
