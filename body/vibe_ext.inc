// ------------------------------------------------------------------------------------------------
// vibe_ext.inc - the VIbe Together interface of this editor (GPL-3.0-or-later, as the rest of it).
//
// VIbe Together's phone app (a Luau script) asks, over VISE's event bus, for a body on everyone of
// a model: its online character, the look turning in the phone's window, and later the other
// players' copies. The body goes in as one of the editor's own "person of the world" edits
// (NpcEdit, creator.inc), only in memory (never written to a file), and only while the app keeps
// asking (a lease). With "player" set, the played person of that model wears it too: the online
// character is played, and the editor leaves the played person alone otherwise.
//
// Events (JSON payloads):
//   vibe_together:body      {"model":"0x<64-bit model hash>", "body":"<lines>", "player":true}
//                           an empty body takes it off at once
//   vibe_together:body_ask  {}  -> vibe_together:body_catalog (what the phone can offer)
//   vibe_together:body_ask  {"kind":k, "from":n}  -> vibe_together:body_kind: the wardrobe pieces
//                           of kind k from the n-th on, as many as fit (next: where to go on, -1: done)
// A script gets an event only with at most 512 values in it (VISE's Luau data limit), so every
// list goes as one string, its entries on lines of their own:
//   body_catalog {"version":2, "size_min", "size_max", "pairs":"<label>\n...",
//                 "kinds":"<k>|<name>|<count>|<1: hair and the like>\n..."}
//   body_kind    {"kind", "from", "next", "i":"<catalog index>,...", "s":"<style>\n...", "v":"<colour>\n..."}
//                (tattoos: style = the body place, colour = its number there)
// Body lines:
//   size <f>          the body's size (taller only: below the person's own it does nothing)
//   skin <i>          skin tone -100 .. 100
//   fat <f>           every fat control at once, -1 .. 1
//   face/jiggle/fit <key> <f>, warmth/wet/marks <i>, haircol ...: the further choices (Extra)
//   muscle <f>        every muscle control at once, -0.5 .. 1.5
//   pair <i> <f>      body slider i of the catalog, -1 .. 1
//   ctl <hex> <f>     one body control, as the editor's own files have them
//   ink <i>           wardrobe piece i, a tattoo (several lines for several)
//   tattoo <i>        the i-th tattoo of the catalog (the first interface)
//   piece <i>         wardrobe piece i (wd::PIECES): it takes its kind's place on the body
//   none <k>          wardrobe kind k taken off
// Every piece goes on every body: the catalog's men / women marks say only who wore it first.
//
// Calls come on the script thread (VISE runs event callbacks there), as does the tick.
// ------------------------------------------------------------------------------------------------
namespace vt {

constexpr double LEASE_S = 15.0;  // a body the app stopped asking for comes off after this long
constexpr int TATTOO_KIND = 38;   // the wardrobe's tattoo kind (wear.inc)
constexpr size_t MAX_WANTS = 32;

struct Want {
    std::string text;
    bool player = false;
    double until = 0;
};

std::unordered_map<uint64_t, Want> g_wants;     // model -> the body asked for
std::unordered_map<uint64_t, std::string> g_put;  // model -> the text of the edit put in g_npc_edits
std::unordered_set<uint64_t> g_player;            // models whose played person wears it too
std::vector<uint16_t> g_tattoos;                  // the catalog's tattoos: indices into wd::PIECES
vise_handle_t g_sub_body{}, g_sub_ask{}, g_sub_story{};
bool g_ask = false;
void send_kind(int kind, int from);
void report(uint64_t model);
void check_fits(uint64_t model);

// A person's further choices: what a story character keeps in their file (face shape, bounce, the fit of clothes, skin
// warmth, wet look, freckles and moles, any colour for hair and beard). Not in the text: their own.
struct Extra {
    float face[FS_N] = {}, jig[JG_N] = {}, fit[CF_N] = {};
    int warmth = 0, wet = 0, marks = 0;
    HcSpec hair;
    bool any = false;
};
std::unordered_map<uint64_t, Extra> g_extra;   // model -> those of the body put on
std::unordered_map<uint64_t, double> g_closing;  // model whose body came off -> until when their own is put back
// What a person had before a body of ours, so a choice taken back brings their own back.
struct Own {
    uint64_t lo = 0;
    std::vector<Item> worn, put;    // their own pieces; what they wore once ours were on
    bool fresh = false;             // ours just went on: the next look at them is `put`
    std::map<uint32_t, std::pair<float, double>> ctl;  // body control -> its own value, until when it is put back (0: ours is on)
    bool sized = false;
};
std::unordered_map<uintptr_t, Own> g_own;
Own& own_entry(uintptr_t p, uint64_t lo)
{
    if (g_own.size() > 256)
        g_own.clear();
    Own& o = g_own[p];
    if (o.lo != lo)
        o = Own{}, o.lo = lo;
    return o;
}
bool is_ours(uint64_t model) { return g_put.count(model) != 0 || g_closing.count(model) != 0; }
const std::vector<Item>* own_pieces(uint64_t model, uintptr_t p, uint64_t lo, const std::vector<Item>& worn)
{
    if (!is_ours(model) || worn.empty())
        return nullptr;
    Own& o = own_entry(p, lo);
    if (o.fresh)
        o.fresh = false, o.put = worn;
    if (o.worn.empty() || !(wd_same(worn, o.put) || wd_same(worn, o.worn)))
        o.worn = worn, o.put.clear();  // first seen, or the game dressed them anew: that is their own now
    return &o.worn;
}
bool dressed(uintptr_t p, uint64_t lo)
{
    const auto it = g_own.find(p);
    return it != g_own.end() && it->second.lo == lo && (it->second.fresh || !it->second.put.empty());
}
void applied(uintptr_t p, uint64_t lo)
{
    if (const auto it = g_own.find(p); it != g_own.end() && it->second.lo == lo)
        it->second.fresh = true;
}
void own_controls(const NpcEdit& e, uintptr_t p, uint64_t lo, float own_size, const std::vector<Dof>& cur, const std::function<void(uint32_t, float)>& put)
{
    if (!is_ours(e.model))
        return;
    Own& o = own_entry(p, lo);
    for (const auto& [id, v] : e.ctl) {
        const uint32_t want = id;
        if (const auto it = o.ctl.find(want); it != o.ctl.end()) {
            it->second.second = 0;
            continue;
        }
        const auto d = std::find_if(cur.begin(), cur.end(), [&](const Dof& x) { return x.id == want; });
        if (d != cur.end())
            o.ctl[want] = {d->has ? d->value : 0.f, 0.0};
    }
    for (auto it = o.ctl.begin(); it != o.ctl.end();) {
        const uint32_t id = it->first;
        if (std::any_of(e.ctl.begin(), e.ctl.end(), [&](const auto& x) { return x.first == id; })) {
            ++it;
            continue;
        }
        if (it->second.second <= 0)
            it->second.second = g_now + 3.0;
        put(id, it->second.first);
        it = g_now > it->second.second ? o.ctl.erase(it) : std::next(it);
    }
    if (e.size > 0 && own_size > 0 && e.size > own_size + 0.002f)
        o.sized = true;
    else if (o.sized && own_size > 0)
        o.sized = false, frame_set(p, own_size - 1.f);
}

// The played person of this model wears its edit too (npc_world_tick).
bool lets_player(uint64_t model) { return model && g_player.count(model) != 0; }

const std::vector<uint16_t>& tattoos()
{
    if (g_tattoos.empty())
        for (size_t i = 0; i < std::size(wd::PIECES); ++i)
            if (wd::PIECES[i].cat == TATTOO_KIND)
                g_tattoos.push_back(static_cast<uint16_t>(i));
    return g_tattoos;
}

// ---- A small reader for the payloads (flat objects of strings, numbers and booleans) -------------
size_t find_value(std::string_view json, std::string_view key)
{
    const std::string quoted = "\"" + std::string(key) + "\"";
    size_t at = 0;
    while ((at = json.find(quoted, at)) != std::string_view::npos) {
        size_t p = at + quoted.size();
        while (p < json.size() && (json[p] == ' ' || json[p] == '\t' || json[p] == '\r' || json[p] == '\n'))
            ++p;
        if (p < json.size() && json[p] == ':') {
            ++p;
            while (p < json.size() && (json[p] == ' ' || json[p] == '\t' || json[p] == '\r' || json[p] == '\n'))
                ++p;
            return p;
        }
        at = p;
    }
    return std::string_view::npos;
}

bool read_string(std::string_view json, std::string_view key, std::string& out)
{
    size_t p = find_value(json, key);
    if (p == std::string_view::npos || p >= json.size() || json[p] != '"')
        return false;
    out.clear();
    for (++p; p < json.size(); ++p) {
        const char c = json[p];
        if (c == '"')
            return true;
        if (c != '\\') {
            out += c;
            continue;
        }
        if (++p >= json.size())
            return false;
        switch (json[p]) {
        case 'n': out += '\n'; break;
        case 't': out += '\t'; break;
        case 'r': out += '\r'; break;
        case 'b': out += '\b'; break;
        case 'f': out += '\f'; break;
        case 'u':
            if (p + 4 < json.size()) {
                const unsigned cp = static_cast<unsigned>(strtoul(std::string(json.substr(p + 1, 4)).c_str(), nullptr, 16));
                out += cp < 0x80 ? static_cast<char>(cp) : '?';
                p += 4;
            }
            break;
        default: out += json[p]; break;  // \" \\ \/
        }
    }
    return false;
}

bool read_bool(std::string_view json, std::string_view key)
{
    const size_t p = find_value(json, key);
    return p != std::string_view::npos && json.substr(p, 4) == "true";
}

std::string quote(std::string_view s)
{
    std::string o = "\"";
    for (const char c : s) {
        if (c == '"' || c == '\\')
            o += '\\', o += c;
        else if (c == '\n')
            o += "\\n";
        else if (static_cast<unsigned char>(c) < 0x20)
            o += ' ';
        else
            o += c;
    }
    return o + "\"";
}

// ---- The body text to an edit ---------------------------------------------------------------------
bool parse(const std::string& text, uint64_t model, NpcEdit& e)
{
    e = NpcEdit{};
    e.model = model;
    std::map<uint32_t, float> ctl;
    std::vector<Item> inked;
    const auto set = [&](uint32_t id, float v) {
        if (std::isfinite(v))
            ctl[id] = std::clamp(v, CC_MIN_CTL, CC_MAX_CTL);
    };
    size_t at = 0;
    while (at < text.size()) {
        size_t end = text.find('\n', at);
        if (end == std::string::npos)
            end = text.size();
        const std::string line = text.substr(at, end - at);
        at = end + 1;
        unsigned id = 0;
        int n = 0;
        float v = 0;
        if (sscanf(line.c_str(), "size %f", &v) == 1 && std::isfinite(v))
            e.size = v > 0 ? std::clamp(v, CC_MIN_SIZE, CC_MAX_SIZE) : 0;
        else if (sscanf(line.c_str(), "skin %d", &n) == 1)
            e.skin = std::clamp(n, -100, 100);
        else if (sscanf(line.c_str(), "fat %f", &v) == 1 && std::isfinite(v)) {
            v = std::clamp(v, -1.f, 1.f);
            for (const CcPair& p : CC_PAIRS)
                if (p.fat)
                    set(p.m, std::max(v, 0.f)), set(p.l, std::max(-v, 0.f));
        } else if (sscanf(line.c_str(), "muscle %f", &v) == 1)
            for (const uint32_t m : CC_MUSCLE)
                set(m, v);
        else if (sscanf(line.c_str(), "pair %d %f", &n, &v) == 2 && n >= 0 && n < static_cast<int>(std::size(CC_PAIRS)) && std::isfinite(v)) {
            v = std::clamp(v, -1.f, 1.f);
            set(CC_PAIRS[n].m, std::max(v, 0.f)), set(CC_PAIRS[n].l, std::max(-v, 0.f));
        } else if (sscanf(line.c_str(), "ctl %x %f", &id, &v) == 2)
            set(id, v);
        else if (sscanf(line.c_str(), "piece %d", &n) == 1 && n >= 0 && n < static_cast<int>(std::size(wd::PIECES))) {
            const int k = wd::PIECES[n].cat;
            const Item it = wd_arg_item(n);
            if (k >= 0 && k < WD_N && k != TATTOO_KIND && it.h && e.wear.kinds[k].size() < 8)
                e.wear.kinds[k].push_back(it);
        } else if (sscanf(line.c_str(), "none %d", &n) == 1 && n >= 0 && n < WD_N && n != TATTOO_KIND)
            e.wear.kinds[n].clear();  // empty: that kind taken off
        else if (sscanf(line.c_str(), "ink %d", &n) == 1 && n >= 0 && n < static_cast<int>(std::size(wd::PIECES)) &&
                 wd::PIECES[n].cat == TATTOO_KIND && inked.size() < 64) {
            const Item it = wd_arg_item(n);
            if (it.h && std::find(inked.begin(), inked.end(), it) == inked.end())
                inked.push_back(it);
        } else if (sscanf(line.c_str(), "tattoo %d", &n) == 1 && n >= 0 && n < static_cast<int>(tattoos().size()) && inked.size() < 64) {
            const Item it = wd_arg_item(tattoos()[static_cast<size_t>(n)]);
            if (it.h && std::find(inked.begin(), inked.end(), it) == inked.end())
                inked.push_back(it);
        }
    }
    e.ctl.assign(ctl.begin(), ctl.end());
    if (!inked.empty())
        e.wear.kinds[TATTOO_KIND] = inked;
    return e.size > 0 || e.skin != 0 || !e.ctl.empty() || !e.wear.empty();
}

Extra parse_extra(const std::string& text)
{
    Extra x;
    for (int c = 0; c < JG_N; ++c)
        x.jig[c] = JG_CTLS[c].def;
    for (size_t at = 0; at < text.size();) {
        size_t end = text.find('\n', at);
        if (end == std::string::npos)
            end = text.size();
        const std::string line = text.substr(at, end - at);
        at = end + 1;
        char key[40] = {};
        float v = 0;
        int n = 0;
        if (sscanf(line.c_str(), "face %39s %f", key, &v) == 2) {
            if (const int c = fs_find(key); c >= 0 && std::isfinite(v))
                x.face[c] = std::clamp(v, FS_CTLS[c].lo, FS_CTLS[c].hi);
        } else if (sscanf(line.c_str(), "jiggle %39s %f", key, &v) == 2) {
            if (const int c = jg_find(key); c >= 0 && std::isfinite(v))
                x.jig[c] = std::clamp(v, JG_CTLS[c].lo, JG_CTLS[c].hi);
        } else if (sscanf(line.c_str(), "fit %39s %f", key, &v) == 2) {
            for (int c = 0; c < CF_N; ++c)
                if (std::isfinite(v) && !strcmp(key, CF_CTLS[c].key))
                    x.fit[c] = std::clamp(v, CF_CTLS[c].lo, FIT_HI);
        } else if (sscanf(line.c_str(), "warmth %d", &n) == 1)
            x.warmth = std::clamp(n, -100, 100);
        else if (sscanf(line.c_str(), "wet %d", &n) == 1)
            x.wet = std::clamp(n, 0, 100);
        else if (sscanf(line.c_str(), "marks %d", &n) == 1)
            x.marks = n & 7;
        else if (!strncmp(line.c_str(), "haircol ", 8))
            hc_read_line(line.c_str(), x.hair);
        else
            continue;
        x.any = true;
    }
    return x;
}

NpcEdit* find_edit(uint64_t model)
{
    for (NpcEdit& x : g_npc_edits)
        if (x.model == model)
            return &x;
    return nullptr;
}

void close_edit(uint64_t model);
// The body comes off: for ten seconds an empty one stands in its place, while their own pieces, body and size go back on.
void take_off(uint64_t model)
{
    const auto it = g_put.find(model);
    if (it == g_put.end())
        return;
    g_put.erase(it);
    g_extra.erase(model);
    if (NpcEdit* x = find_edit(model)) {
        *x = NpcEdit{};
        x->model = model;
        x->gen = ++g_npc_gen;
        g_closing[model] = g_now + 10.0;
        return;
    }
    close_edit(model);
}
void close_edit(uint64_t model)
{
    g_player.erase(model);
    g_closing.erase(model);
    g_extra.erase(model);
    const size_t before = g_npc_edits.size();
    g_npc_edits.erase(std::remove_if(g_npc_edits.begin(), g_npc_edits.end(), [&](const NpcEdit& x) { return x.model == model; }), g_npc_edits.end());
    if (g_npc_edits.size() != before) {
        ++g_npc_gen;
        logf("vibe together: the body of model %016llx is off", static_cast<unsigned long long>(model));
    }
}

// ---- What the phone can offer ---------------------------------------------------------------------
// A list entry: one line, no separator in it.
std::string entry(std::string text)
{
    for (char& c : text)
        if (c == '\n' || c == '\r' || c == '|')
            c = ' ';
    return text;
}

void send_catalog()
{
    std::string pairs, kinds;
    for (const CcPair& p : CC_PAIRS)
        pairs += (pairs.empty() ? "" : "\n") + entry(p.fat ? std::string(p.label) + "*" : p.label);  // * : one of the fat controls
    int count[WD_N] = {};
    for (const wd::Piece& p : wd::PIECES)
        if (p.cat < WD_N)
            ++count[p.cat];
    for (int k = 0; k < WD_N; ++k)
        kinds += (kinds.empty() ? "" : "\n") + std::to_string(k) + "|" + entry(wd::CATS[k].name) + "|" + std::to_string(count[k]) + "|" +
                 (wd::CATS[k].group ? "1" : "0");
    // The story character's further controls (sculpt.inc, jiggle.inc, fit.inc): key|label|low|high|its own value|unit
    std::string face, jig, fit;
    const auto num = [](float v) {
        char b[24];
        snprintf(b, sizeof b, "%g", v);
        return std::string(b);
    };
    for (int c = 0; c < FS_N; ++c)
        face += (face.empty() ? "" : "\n") + std::string(FS_CTLS[c].key) + "|" + entry(FS_CTLS[c].label) + "|" + num(FS_CTLS[c].lo) + "|" + num(FS_CTLS[c].hi) + "|0|" +
                (FS_CTLS[c].kind <= FS_SA ? "%" : "mm");
    for (int c = 0; c < JG_N; ++c)
        jig += (jig.empty() ? "" : "\n") + std::string(JG_CTLS[c].key) + "|" + entry(JG_CTLS[c].label) + "|" + num(JG_CTLS[c].lo) + "|" + num(JG_CTLS[c].hi) + "|" +
               num(JG_CTLS[c].def) + "|";
    for (int c = 0; c < CF_N; ++c)
        fit += (fit.empty() ? "" : "\n") + std::string(CF_CTLS[c].key) + "|" + entry(CF_CTLS[c].label) + "|" + num(CF_CTLS[c].lo) + "|" + num(FIT_HI) + "|0|cm";
    const std::string j = "{\"version\":3,\"size_min\":" + std::to_string(CC_MIN_SIZE) + ",\"size_max\":" + std::to_string(CC_MAX_SIZE) +
                          ",\"pairs\":" + quote(pairs) + ",\"kinds\":" + quote(kinds) + ",\"face\":" + quote(face) + ",\"jiggle\":" + quote(jig) +
                          ",\"fit\":" + quote(fit) + "}";
    g_host.emit_event("vibe_together:body_catalog", j);
}

// The pieces of one kind, from the from-th on: their catalog index, style and colour (a tattoo:
// the body place it takes and its number there).
std::vector<std::pair<int, int>> g_kind_asks;  // kind, from

void send_kind(int kind, int from)
{
    std::string is, ss, vs, xs;  // xs: each piece's wearers, a digit each (0 anyone, 1 men, 2 women)
    int seen = 0, next = -1;
    std::unordered_map<std::string, int> per;  // tattoos: how many so far at each place
    for (size_t i = 0; i < std::size(wd::PIECES); ++i) {
        const wd::Piece& p = wd::PIECES[i];
        if (p.cat != kind)
            continue;
        ++seen;
        std::string style, colour;
        if (kind == TATTOO_KIND) {
            const Item it = wd_arg_item(static_cast<int>(i));
            if (g_wd_slots_done)
                for (const uint32_t place : wd_places(it.h))
                    if (const char* n = su_tattoo_place_name(place)) {
                        style = n;
                        break;
                    }
            if (style.empty())
                style = "Tattoos";
            colour = std::to_string(++per[style]);
        } else {
            const char* n = p.name < std::size(wd::STR) ? wd::STR[p.name] : "";
            const char* v = p.var && p.var < std::size(wd::STR) ? wd::STR[p.var] : "";
            style = n && *n ? n : std::string(wd::CATS[kind].name) + " " + std::to_string(seen);
            colour = v ? v : "";
        }
        if (seen - 1 < from)
            continue;
        const bool first = is.empty();
        const std::string a = (first ? "" : ",") + std::to_string(i), b = (first ? "" : "\n") + entry(style), c = (first ? "" : "\n") + entry(colour);
        // Room for the escaping of the line ends (one more byte each) and the rest of the object.
        if (is.size() + a.size() + 2 * (ss.size() + vs.size() + b.size() + c.size()) + xs.size() + 1 + 170 > VISE_EVENT_MAX_PAYLOAD_BYTES) {
            next = seen - 1;
            break;
        }
        is += a, ss += b, vs += c;
        xs += static_cast<char>('0' + (p.sex <= 2 ? p.sex : 0));
    }
    const std::string j = "{\"kind\":" + std::to_string(kind) + ",\"from\":" + std::to_string(from) + ",\"next\":" + std::to_string(next) +
                          ",\"i\":" + quote(is) + ",\"s\":" + quote(ss) + ",\"v\":" + quote(vs) + ",\"x\":" + quote(xs) + "}";
    g_host.emit_event("vibe_together:body_kind", j);
}

// ---- Events -------------------------------------------------------------------------------------
void VISE_CALL on_body(void*, vise_str_view_t, vise_str_view_t payload)
{
    const std::string_view json(payload.data ? payload.data : "", payload.data ? payload.len : 0);
    std::string model_text, body;
    if (!read_string(json, "model", model_text))
        return;
    const uint64_t model = strtoull(model_text.c_str(), nullptr, 16);
    if (!model)
        return;
    read_string(json, "body", body);
    if (body.empty() || body.size() > 16 * 1024) {
        g_wants.erase(model);
        return;
    }
    if (g_wants.size() >= MAX_WANTS && !g_wants.count(model))
        return;
    Want& w = g_wants[model];
    w.text = body;
    w.player = read_bool(json, "player");
    w.until = g_now + LEASE_S;
}

int read_int(std::string_view json, std::string_view key, int otherwise)
{
    const size_t p = find_value(json, key);
    if (p == std::string_view::npos)
        return otherwise;
    const std::string rest(json.substr(p, 12));
    char* end = nullptr;
    const long v = strtol(rest.c_str(), &end, 10);
    return end == rest.c_str() ? otherwise : static_cast<int>(v);
}

void VISE_CALL on_ask(void*, vise_str_view_t, vise_str_view_t payload)
{
    const std::string_view json(payload.data ? payload.data : "", payload.data ? payload.len : 0);
    const int kind = read_int(json, "kind", -1);
    if (kind < 0) {
        g_ask = true;
        return;
    }
    if (kind < WD_N && g_kind_asks.size() < 8)
        g_kind_asks.emplace_back(kind, std::max(0, read_int(json, "from", 0)));
}

// ---- The story-character route: the preset's look and the phone's body on the played story character -------------
// A preset (a person of the world) does not take the editor's changes the way a story character does: the game
// dresses them by its own rules and the editor can only put its changes back afterwards (the clothes cycling, the
// face going). So with "Own character" on, the played story character - either lead - wears the preset's look
// through the editor's own machines (other_look.inc for lead A, the look stages for lead B, bodyswap.inc when the
// look is of the other sex), and the phone's body goes into the editor's choices for that character as F5's Save
// would put them: size, skin tone, sliders, the wardrobe set. The character's own file is kept once
// (<file>.vibe-backup) before the first change, and put back when "Own character" goes off.
//   vibe_together:story  {"on":bool, "look":"<model name>", "body":"<body text>"}
struct Story {
    bool on = false;          // asked for by the phone
    std::string look, body;   // asked for by the phone
    uint32_t who = 0;         // the character the applied state is for
    std::string look_on, body_on;
    std::string wear_on;      // the wardrobe lines of the body put on (the set is put on again only when they change)
    uint32_t load_seen = 0;   // g_load_over_gen when put on
    double check_at = 0;      // when the look was last looked at
    double hold_at = 0;       // when the phone's clothes were last committed (story_commit)
    bool asked = false;       // a message came
};
Story g_story;

void VISE_CALL on_story(void*, vise_str_view_t, vise_str_view_t payload)
{
    const std::string_view json(payload.data ? payload.data : "", payload.data ? payload.len : 0);
    std::string look, body;
    read_string(json, "look", look);
    read_string(json, "body", body);
    if (body.size() > 16 * 1024 || look.size() > 128)
        return;
    g_story.on = read_bool(json, "on");
    g_story.look = look;
    g_story.body = body;
    g_story.asked = true;
}

std::filesystem::path story_backup(uint32_t who)
{
    auto f = cc_char_file_of(who);
    f += L".vibe-backup";
    return f;
}

// The person's look on the played character (empty: their own). As F5's list does, without its hold of the view
// (that waits for the editor's copy, which is not there with the editor closed).
bool story_look(const std::string& look)
{
    if (look.empty()) {
        g_full_model = 0;
        reset_layers(g_cc_who);
        if (cc_other())
            ol_ask(0, 0, "");
        else
            g_bc_want.store(-4);
        logf("vibe together: the story character's own look");
        return true;
    }
    for (size_t k = 0; k < g_people.size(); ++k)
        if (g_people[k].first == look) {
            if (cc_other())
                ol_ask(2, vise::game::model_hash64(look.c_str()), g_people[k].second);
            else
                g_bc_want.store(static_cast<int>(k));
            logf("vibe together: the look of %s (%s) on the story character", look.c_str(), g_people[k].second.c_str());
            return true;
        }
    logf("vibe together: %s is not on the editor's list of people - its look cannot go on", look.c_str());
    return false;
}

// The phone's clothes made the played character's outfit, over the game's own.
//
// Until the player commits an outfit, the dress gate keeps what the game dressed the body in: the set's clothing kinds
// give way (dressgate.inc: game_layers, gt_native_set - kinds 0..30 left out). F5 commits at its close when its clothes
// differ from those at its open (wardrobe_edited: g_game_open_clothes). The phone has no open: 0.5.7 committed with
// nothing to compare, the commit counted as no change of clothes, and the game's outfit kept winning (12-14 log: "lead A
// wears the set again" with the same upper and lower every time). Here the open's snapshot is set to "nothing" so a set
// with clothes counts as changed. The commit also makes it the outfit after sleeping (choose_after_sleep), the keeper
// puts it on at once, and lead A's person look goes on again with the set laid over it.
constexpr uint32_t LEAD_A = 0x072B3FF4u, LEAD_B = 0xD058819Fu;  // the two playable leads, as the game keys them
bool story_has_clothes() { return !wardrobe_clothes().empty() || full_look_edited(); }
void story_commit(const char* why)
{
    const uint32_t who = g_cc_who;
    if (who != LEAD_A && who != LEAD_B)
        return;
    g_game_open_who = who;
    g_game_open_clothes.clear();
    commit_outfit(who);
    g_wd_keep_kick = g_now;  // the wardrobe keeper at once and four times a second, as when F5 closes with a new set
    if (who == LEAD_A && g_ol.who == who && g_ol.st == OlState::On)
        g_ol_kick_real = true;
    g_story.hold_at = g_now;
    logf("vibe together: %s - the phone's clothes are %s's outfit now (game's own clothes in charge before: %d)", why,
         who == LEAD_A ? "lead A" : "lead B", g_game_layers.keep(who, real_player_ptr(), g_load_over_gen) ? 1 : 0);
}
// A loading or black screen (waking up is one) puts everything on again through story_body, which commits. A cutscene
// without one dresses the body in the game's outfit too: the phone's clothes are committed again when it ends. (Not on
// any sign that the game's layers are in charge: once our set is on and accepted, they are, over our own clothes.)
void story_hold()
{
    static bool cut_was = false;
    const bool cut = g_game_cut;
    const bool ended = cut_was && !cut;
    cut_was = cut;
    if (!ended || g_story.body_on.empty() || g_story.wear_on.empty() || !story_has_clothes())
        return;
    story_commit("a cutscene ended");
}

// The phone's body as the editor's choices for the played character, then saved as F5's Save does.
void story_body(const std::string& text)
{
    NpcEdit e;
    if (!parse(text, 0, e))
        return;
    g_cc_size = e.size;
    g_cc_skin = e.skin;
    g_cc_over.clear();
    for (const auto& [id, v] : e.ctl)
        g_cc_over[id] = v;
    g_wear = e.wear;
    // The story character's further choices, as their character file has them (cc_load_from): face shape, bounce,
    // the fit of clothes, warmth, wet look, freckles and moles, any colour for hair and beard. Not in the text: their own.
    const Extra x = parse_extra(text);
    memcpy(g_fs_v, x.face, sizeof g_fs_v);
    memcpy(g_jg_v, x.jig, sizeof g_jg_v);
    memcpy(g_cf_v, x.fit, sizeof g_cf_v);
    g_cc_warmth = x.warmth, g_cc_wet = x.wet, g_cc_marks = x.marks;
    g_cc_hair = x.hair;
    g_fs_dirty = g_jg_dirty = g_cf_dirty = true;
    g_cc_retry_all = true;  // every slider asked again, as when another character is played
    // The set is put on again only when the wardrobe lines changed: a slider, a colour or the skin is not a reason to
    // dress the character anew (each dressing asks the game for the whole outfit, and a real change of clothes
    // waited behind them).
    std::string wear;
    for (size_t at = 0; at < text.size();) {
        size_t end = text.find('\n', at);
        if (end == std::string::npos)
            end = text.size();
        const std::string line = text.substr(at, end - at);
        at = end + 1;
        if (!line.compare(0, 6, "piece ") || !line.compare(0, 5, "none ") || !line.compare(0, 4, "ink ") || !line.compare(0, 7, "tattoo "))
            wear += line + "\n";
    }
    if (wear != g_story.wear_on) {
        g_story.wear_on = wear;
        wd_changed("VIbe Together");
        story_commit("the wardrobe set changed");
    }
    cc_save();
    logf("vibe together: the story character's body - size %.3f, skin tone %d %%, %zu body controls, %zu wardrobe kinds", g_cc_size, g_cc_skin, g_cc_over.size(),
         g_wear.kinds.size());
}

void story_tick()
{
    if (!g_story.asked || !g_cc.loaded || !g_cc_who || g_people.empty() || g_cc.open)
        return;  // the editor not ready, or open (F5 is the player's own then)
    if (g_story.who && g_story.who != g_cc_who)
        g_story.look_on.clear(), g_story.body_on.clear();  // another character is played: theirs is put on anew
    const bool applied = g_story.who == g_cc_who && (!g_story.look_on.empty() || !g_story.body_on.empty());
    std::error_code ec;
    if (!g_story.on) {
        if (!applied && !std::filesystem::exists(story_backup(g_cc_who), ec))
            return;
        // back to the character's own choices and look
        const auto backup = story_backup(g_cc_who);
        if (std::filesystem::exists(backup, ec)) {
            cc_load_from(backup, nullptr);
            wd_sex_sync();
            g_cc_retry_all = true;
            wd_changed("VIbe Together: back to their own");
            cc_save();
            std::filesystem::remove(backup, ec);
            logf("vibe together: the story character's own choices put back from %ls", backup.filename().c_str());
        }
        story_look("");
        g_story.who = 0, g_story.look_on.clear(), g_story.body_on.clear();
        return;
    }
    if (ol_busy() || g_bc_want.load() != -1)
        return;  // a look still on its way
    // A loading or black screen (sleep, a cutscene, a save) can take the look and the choices off: all put on again
    // once it is over. And the look itself is looked at every 2 s: gone (the game or another mod put their own back),
    // it is asked for again.
    if (g_story.load_seen != g_load_over_gen) {
        if (g_story.load_seen)
            logf("vibe together: a loading or black screen is over - the look and the choices go on again");
        g_story.load_seen = g_load_over_gen;
        g_story.look_on.clear(), g_story.body_on.clear(), g_story.wear_on.clear();
    } else if (!g_story.look_on.empty() && g_now - g_story.check_at > 2.0) {
        g_story.check_at = g_now;
        const uint64_t m = vise::game::model_hash64(g_story.look_on.c_str());
        const bool on = cc_other() ? (g_ol.st != OlState::Off && g_ol.model == m) : (g_cfg.enabled && g_cfg.src_model == m);
        if (!on) {
            logf("vibe together: the look of %s is not on the story character any more - asked for again", g_story.look_on.c_str());
            g_story.look_on.clear(), g_story.body_on.clear(), g_story.wear_on.clear();
        }
    }
    g_story.who = g_cc_who;
    if (const auto backup = story_backup(g_cc_who); !std::filesystem::exists(backup, ec)) {
        const auto file = cc_char_file();
        if (std::filesystem::exists(file, ec))
            std::filesystem::copy_file(file, backup, std::filesystem::copy_options::overwrite_existing, ec);
        else if (FILE* f = _wfopen(backup.c_str(), L"wb"))  // no file yet: going back means the game's own look
            fprintf(f, "# VIbe Together: this character had no choices of their own\n"), fclose(f);
        logf("vibe together: the story character's own choices kept in %ls", backup.filename().c_str());
    }
    if (g_story.look != g_story.look_on) {
        g_story.look_on = g_story.look;
        if (!story_look(g_story.look))
            g_host.emit_event("vibe_together:story_state", "{\"ok\":false,\"look\":\"" + g_story.look + "\"}");
        return;  // the body after the look is on
    }
    if (g_story.body != g_story.body_on) {
        g_story.body_on = g_story.body;
        story_body(g_story.body);
        return;
    }
    story_hold();
}

void start()
{
    if (!g_host.has_events()) {
        logf("vibe together: this VISE has no event bus - the phone cannot reach the editor");
        return;
    }
    g_host.subscribe_event("vibe_together:body", &on_body, nullptr, &g_sub_body);
    g_host.subscribe_event("vibe_together:body_ask", &on_ask, nullptr, &g_sub_ask);
    g_host.subscribe_event("vibe_together:story", &on_story, nullptr, &g_sub_story);
    logf("vibe together: listening for bodies from the phone");
}

// ---- Its own character played --------------------------------------------------------------------------------------
// The game then says no story character is played, and the editor's tick ends early (sync_story_actor): nothing of the
// people's part ran, so no choice ever reached the played one. Here that part runs, and the parts made for the played
// story character (face, bounce, fit, wet look) run with this character's values in place of the story character's -
// put back before the step ends, so the story character's choices and file are never touched.
bool g_slot_on = false;        // inside that step
uintptr_t g_slot_ped = 0;      // the body it last ran for
uint32_t g_slot_gen = 0;
bool slot_on() { return g_slot_on; }
uint32_t slot_key() { return g_slot_on ? static_cast<uint32_t>(g_slot_ped >> 4) | 0x80000000u : 0; }

// the adults-only check of the people of the world (npc_world_tick) passed for this body
bool passed(uintptr_t p)
{
    const auto it = g_pg_seen.find(p);
    return it != g_pg_seen.end() && it->second.ok > 0;
}
uint64_t slot_model()  // 0: no character of ours is played
{
    if (!g_base || !g_cc.loaded || g_cc.open || g_subj.on || g_bs_on || g_pe.on)
        return 0;
    const uint64_t m = sk_model_of(real_player_ptr());
    return m && !sk_story_model(m) && !model_child(m) && lets_player(m) && is_ours(m) ? m : 0;
}
struct SlotScope {
    float face[FS_N], jig[JG_N], fit[CF_N];
    int wet = g_cc_wet;
    SlotScope(const Extra& x)
    {
        memcpy(face, g_fs_v, sizeof face), memcpy(jig, g_jg_v, sizeof jig), memcpy(fit, g_cf_v, sizeof fit);
        memcpy(g_fs_v, x.face, sizeof face), memcpy(g_jg_v, x.jig, sizeof jig), memcpy(g_cf_v, x.fit, sizeof fit);
        g_cc_wet = x.wet;
        g_slot_on = true;
    }
    ~SlotScope()
    {
        g_slot_on = false;
        memcpy(g_fs_v, face, sizeof face), memcpy(g_jg_v, jig, sizeof jig), memcpy(g_cf_v, fit, sizeof fit);
        g_cc_wet = wet;
    }
    SlotScope(const SlotScope&) = delete;
    SlotScope& operator=(const SlotScope&) = delete;
};
void slot_tick()
{
    const uint64_t m = slot_model();
    if (!m || in_load())
        return;
    wd_slots_tick(400);
    if (g_wd_slots_done)
        wd_kits_tick(150);
    wd_places_build();
    wd_extra_build();
    npc_world_tick();
    hl_tick();
    hl_others_tick();
    fs_copies_tick();
    const uintptr_t p = real_player_ptr();
    const NpcEdit* e = find_edit(m);
    if (!e || !passed(p))
        return;
    Extra x;
    for (int c = 0; c < JG_N; ++c)
        x.jig[c] = JG_CTLS[c].def;
    if (const auto it = g_extra.find(m); it != g_extra.end())
        x = it->second;
    if (p != g_slot_ped || e->gen != g_slot_gen) {
        if (p != g_slot_ped)
            logf("vibe together: the own character is played (model %016llx, ped %p) - their choices go on", static_cast<unsigned long long>(m), reinterpret_cast<void*>(p));
        g_slot_ped = p, g_slot_gen = e->gen;
        g_fs_dirty = g_jg_dirty = g_cf_dirty = true;
    }
    {
        SlotScope scope(x);
        fs_tick();
        cc_wet_tick();
        jg_tick();
        cf_tick();
        hc_tick();
    }
    sk_tick();
}
void slot_gone()  // a story character is played again (or another body): their own values are bound anew
{
    if (!g_slot_ped || slot_model())
        return;
    g_slot_ped = 0;
    g_fs_dirty = g_jg_dirty = g_cf_dirty = true;
}
// The same character beside the played one (met up with): the face as far as it is on bones. Jaw, chin, cheeks, nose and
// lips are in the head mesh, and bounce and fit are one body's: those are on while the character is played.
void others_tick()
{
    static double next = 0;
    if (g_now < next || g_extra.empty() || !g_base || g_cc.open || g_subj.on || g_bs_on || in_load())
        return;
    next = g_now + 0.4;
    const uintptr_t mine = real_player_ptr();
    for (const auto& [model, x] : g_extra) {
        if (!fs_vals_any(x.face))
            continue;
        int n = 0;
        for (const auto& [p, h] : peds_of_model(model, vise::NativeHandle{}))
            if (p && p != mine && p != cc_doll_ptr() && passed(p) && ++n <= 3)
                fs_x_want(p, 0, x.face);
    }
}
void each_hair(const std::function<void(uint64_t, const HcSpec&)>& f)
{
    for (const auto& [model, x] : g_extra)
        if (x.hair.any())
            f(model, x.hair);
}

// On the editor's tick.
void tick()
{
    if (g_ask) {
        g_ask = false;
        send_catalog();
    }
    for (const auto& [kind, from] : g_kind_asks)
        send_kind(kind, from);
    g_kind_asks.clear();
    for (auto it = g_wants.begin(); it != g_wants.end();)
        it = it->second.until < g_now ? g_wants.erase(it) : std::next(it);
    std::vector<uint64_t> gone;
    for (const auto& [model, text] : g_put)
        if (!g_wants.count(model))
            gone.push_back(model);
    for (const uint64_t m : gone)
        take_off(m);
    gone.clear();
    for (const auto& [model, until] : g_closing)
        if (g_now > until)
            gone.push_back(model);
    for (const uint64_t m : gone)
        close_edit(m);
    for (const auto& [model, want] : g_wants) {
        if (!g_npc_loaded)
            break;  // the saved people of the world first: npc_load_all() starts the list anew
        if (model_child(model))
            continue;
        NpcEdit* have = find_edit(model);
        const auto put = g_put.find(model);
        if (have && put == g_put.end() && !g_closing.count(model))
            continue;  // the player's own saved edit of this model: theirs wins
        if (want.player)
            g_player.insert(model);
        else
            g_player.erase(model);
        if (have && put != g_put.end() && put->second == want.text)
            continue;  // on already
        NpcEdit e;
        const Extra extra = parse_extra(want.text);
        if (!parse(want.text, model, e) && !extra.any) {
            take_off(model);
            continue;
        }
        e.warmth = extra.warmth, e.marks = extra.marks;
        g_extra[model] = extra;
        g_closing.erase(model);
        if (have)
            g_npc_edits.erase(std::remove_if(g_npc_edits.begin(), g_npc_edits.end(), [&](const NpcEdit& x) { return x.model == model; }), g_npc_edits.end());
        e.gen = ++g_npc_gen;
        g_npc_edits.push_back(e);
        g_put[model] = want.text;
        logf("vibe together: body for model %016llx%s%s - size %.3f, skin tone %d %%, %zu body controls, %zu wardrobe kinds, %zu tattoos", static_cast<unsigned long long>(model),
             want.player ? " (played too)" : "", extra.any ? " (with face, skin, hair, bounce or fit)" : "", e.size, e.skin, e.ctl.size(), e.wear.kinds.size(), e.wear.has(TATTOO_KIND) ? e.wear.kinds.at(TATTOO_KIND).size() : size_t(0));
    }
    slot_gone();
    others_tick();
    story_tick();
    static double reported_at = 0;
    if (g_now - reported_at > 1.0) {  // a person of the model may come into the world later: looked for once a second
        reported_at = g_now;
        for (const auto& [model, text] : g_put) {
            report(model);
            check_fits(model);
        }
    }
}

// Once per body asked for: what a person of the model wears, piece by piece (its place, the kind that place counts
// as, and whether the game calls it clothes or the body's own), and which pieces the wardrobe choices take off.
// Finds why a look can lose its body: a person of the world often wears legs and trousers, or torso and top, as one
// piece in a clothing place.
std::unordered_map<uint64_t, std::string> g_said;  // model -> the text last reported
void report(uint64_t model)
{
    const auto put = g_put.find(model);
    NpcEdit* e = find_edit(model);
    if (put == g_put.end() || !e || e->wear.empty())
        return;
    if (const auto it = g_said.find(model); it != g_said.end() && it->second == put->second)
        return;
    for (const auto& [p, h] : peds_of_model(model, vise::NativeHandle{})) {
        if (!p)
            continue;
        const auto worn = capture(h);
        if (worn.size() < 3)
            continue;
        const auto merged = wd_merge(worn, e->wear, false);
        std::string l;
        int off = 0;
        for (const Item& i : worn) {
            const bool stays = std::any_of(merged.begin(), merged.end(), [&](const Item& x) { return x.h == i.h; });
            off += stays ? 0 : 1;
            const int k = wd_kind_of(i.h);
            char b[96];
            snprintf(b, sizeof b, " %08x place %08x kind %d %s%s,", i.h, wd_slot(i.h), k, pg_cls(i.h) == 2 ? "own" : pg_cls(i.h) == 1 ? "clothes" : "unknown",
                     stays ? "" : " OFF");
            l += b;
        }
        std::string added;
        for (const Item& x : merged)
            if (std::none_of(worn.begin(), worn.end(), [&](const Item& i) { return i.h == x.h; })) {
                char b[48];
                snprintf(b, sizeof b, " %08x (kind %d),", x.h, wd_kind_of(x.h));
                added += b;
            }
        logf("vibe together: a person of model %016llx wears %zu pieces, %d come off for the wardrobe:%s", static_cast<unsigned long long>(model), worn.size(), off, l.c_str());
        logf("vibe together: and these go on:%s", added.empty() ? " none" : added.c_str());
        g_said[model] = put->second;
        return;
    }
}

// Pieces that do not stay on: a person of the model the editor had to dress three times for the same body (the game
// keeps taking a piece off - a story character's piece on a body it does not fit) is looked at, and the pieces of the
// body still not on them go to the app (catalog indices), once for each body put on. The app stops asking for them on
// that model, so the editor stops dressing the person anew (the clothes cycling, the face going while they do).
std::unordered_map<uint64_t, uint32_t> g_fit_said;  // model -> the gen of the body last looked at
void check_fits(uint64_t model)
{
    NpcEdit* e = find_edit(model);
    if (!e || e->wear.empty() || !g_put.count(model))
        return;
    if (const auto it = g_fit_said.find(model); it != g_fit_said.end() && it->second == e->gen)
        return;
    for (const auto& [p, h] : peds_of_model(model, vise::NativeHandle{})) {
        const auto s = g_pg_seen.find(p);
        if (!p || s == g_pg_seen.end() || s->second.gen != e->gen)
            continue;
        if (s->second.tries < 3 && s->second.quiet_until <= g_now)
            continue;
        const auto worn = capture(h);
        if (worn.size() < 3)
            continue;
        std::string list;
        int n = 0;
        for (const auto& [k, items] : e->wear.kinds)
            for (const Item& x : items) {
                if (std::any_of(worn.begin(), worn.end(), [&](const Item& w) { return w.h == x.h; }))
                    continue;
                for (size_t i = 0; i < std::size(wd::PIECES); ++i)
                    if (wd::PIECES[i].cat == k && wd_arg_item(static_cast<int>(i)).h == x.h) {
                        list += (n++ ? "," : "") + std::to_string(i);
                        break;
                    }
            }
        g_fit_said[model] = e->gen;
        if (n == 0)
            return;  // all on now
        char m[24];
        snprintf(m, sizeof m, "0x%016llX", static_cast<unsigned long long>(model));
        logf("vibe together: model %s - %d wardrobe piece(s) do not stay on (catalog %s); the app stops asking for them", m, n, list.c_str());
        g_host.emit_event("vibe_together:wear_fail", std::string("{\"model\":\"") + m + "\",\"pieces\":\"" + list + "\"}");
        return;
    }
}

void shutdown()
{
    if (g_sub_body.id)
        g_host.unsubscribe_event(g_sub_body), g_sub_body = {};
    if (g_sub_ask.id)
        g_host.unsubscribe_event(g_sub_ask), g_sub_ask = {};
    if (g_sub_story.id)
        g_host.unsubscribe_event(g_sub_story), g_sub_story = {};
    std::vector<uint64_t> all;
    for (const auto& [model, text] : g_put)
        all.push_back(model);
    for (const auto& [model, until] : g_closing)
        all.push_back(model);
    for (const uint64_t m : all)
        g_put.erase(m), close_edit(m);  // at once: no tick comes any more
    g_wants.clear();
    g_player.clear();
}

}  // namespace vt
