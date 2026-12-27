/* KTP HLTV Recorder v1.10.4
 * Match window logger (Phase F+A architecture)
 *
 * AUTHOR: Nein_
 * VERSION: 1.10.4
 * DATE: 2026-12-27
 *
 * DESCRIPTION:
 * In v1.7.0 the recording-control responsibility moves from this plugin to
 * HLTV itself: each HLTV instance is configured with a port-stamped
 * `record auto_<friendly>` directive in its cfg, so HLTV is always recording
 * and auto-rotates per source-reconnect with file names like
 * `auto_ny2-2604291902-dod_anzio.dem`. This plugin no longer issues
 * `record` / `stoprecording` commands.
 *
 * What this plugin does in v1.7.0:
 *   - Emits structured MATCH_WINDOW_OPEN / MATCH_WINDOW_CLOSE log lines on
 *     ktp_match_start / ktp_match_end (and CLOSE on ktp_match_aborted,
 *     since v1.8.0). The hltv-demo-renamer service reads
 *     these to associate HLTV's auto_* demo segments with match_ids and
 *     rename them post-match to
 *     `<matchtype>_<match_id>-<UPPER_FRIENDLY>_<half>-<hltv_ts>-<map>.dem`
 *     (the same format build_expected_demo_glob announces in chat).
 *   - Provides the `.hltvrestart` admin command (unchanged from v1.6.0).
 *   - Provides `.hltvstatus` / amx_hltvstatus (v1.10.0): the match-start /state
 *     check on demand, result to the caller and one log line.
 *
 * What this plugin no longer does (intentional):
 *   - Issuing `record` / `stoprecording` HTTP commands. Per the 2026-04-29
 *     architectural investigation, HLTV processes record commands one-per-
 *     source-reconnect and auto-rotates with a sticky basename; per-match
 *     commands cause the bleed bug regardless of plugin-side polling
 *     cleverness. Removing them eliminates the bug at the architectural
 *     level.
 *   - /state polling, idle confirmation, verify-after-record, delayed stop.
 *     None of these are meaningful when the plugin doesn't drive recording.
 *   - Bleed-detection alerts. There's nothing to bleed since the plugin
 *     doesn't issue per-match record commands.
 *
 * REQUIREMENTS:
 * - KTPMatchHandler v0.10.4+ (for ktp_match_start / ktp_match_end forwards);
 *   v0.10.188+ for ktp_match_aborted. An older handler never fires it, which is
 *   the pre-1.8.0 behaviour, not an error.
 * - ktp_matchhandler.inc at build time (forward signatures; see compile.sh)
 * - Curl module (for the `.hltvrestart` admin command)
 * - Each HLTV instance's cfg must have `record auto_<friendly>` (Phase 1a)
 *
 * CONFIGURATION (hltv_recorder.ini):
 *   hltv_enabled  = 1               ; gates chat announcements + the health
 *                                   ; check ONLY — window log lines and
 *                                   ; .hltvrestart work regardless
 *   hltv_api_url  = http://...:8087  ; used by .hltvrestart + match-start /state
 *   hltv_api_key  = <key>            ; used by .hltvrestart + match-start /state
 *   hltv_port     = <paired port>    ; paired HLTV port (logged for renamer); no
 *                                    ; default -- unset or invalid logs hltv_port=0
 *                                    ; and disables .hltvrestart + the health check
 *   hltv_friendly = <UPPER alias>    ; UPPER fleet alias (NEW v1.7.0) — drives
 *                                    ; the portal-URL hint in match-start chat
 *                                    ; and the demo glob the renamer produces
 *
 * (hltv_stop_delay is ignored in v1.7.0; left in config for back-compat
 * during rollout — operator can remove the line at next config touch.)
 *
 * LOG OUTPUT FORMAT (the renamer's input contract — must match the log_amx
 * sites in ktp_match_start/ktp_match_end/ktp_match_aborted exactly):
 *   [KTP HLTV] MATCH_WINDOW_OPEN  match_id=<id> half=<h> match_type=<t> map=<m> hltv_port=<p> wall_time=<unix> enabled=<0|1>
 *   [KTP HLTV] MATCH_WINDOW_CLOSE match_id=<id> match_type=<t> map=<m> hltv_port=<p> wall_time=<unix> score=<a>-<b>
 *   [KTP HLTV] MATCH_WINDOW_CLOSE match_id=<id> match_type=<t> map=<m> hltv_port=<p> wall_time=<unix> reason=<ktp_match_aborted's reason, unread; listed in ktp_matchhandler.inc>
 *
 * Both lines are emitted regardless of `hltv_enabled` value. The renamer
 * reads these from each game server's amxx log via paramiko-tail.
 *
 * CHANGELOG (most recent first; full history in CHANGELOG.md):
 *   v1.10.4 (2026-12-27): the end-of-match chat line says "Match recorded" only
 *     when the latest /state check of every half answered that HLTV was recording.
 *   v1.10.3 (2026-12-06): the .hltvrestart audit embed goes out only once the
 *     restart request was accepted by curl.
 *   v1.10.2 (2026-12-05): the restart confirm is one word, .hltvconfirm, because
 *     a two-word chat command never matches. Chat demo names follow the renamer.
 *   v1.10.1 (2026-12-05): a curl request that did not start (non-zero
 *     curl_easy_perform) now frees its handle and lowers the in-flight count.
 *   v1.10.0 (2026-12-03): .hltvstatus / amx_hltvstatus runs the /state check on
 *     demand. The match-start check logs the HTTP status of a refusal. A changed
 *     config logs one CONFIG_LOAD line. Every request sets VERIFYPEER 1 and
 *     VERIFYHOST 2 explicitly (libcurl's defaults, so no behaviour change).
 *   v1.9.0 (2026-12-02): hltv_port has no default (0 = not configured);
 *     .hltvrestart needs `confirm` within 10s during a match, has a 30s
 *     cooldown, refuses without an API key, and logs one result line. The
 *     /state check waits 10s and stays quiet when unconfigured. Config reload
 *     resets old values; unexpected halves log as unknown<N>.
 *   v1.8.0 (2026-11-25): MATCH_WINDOW_CLOSE on ktp_match_aborted (2nd-half
 *     .cancel, .forcereset), which previously left the window open. Builds
 *     against ktp_matchhandler.inc so a forward signature drift fails the compile.
 *   v1.7.4 (2026-09-28): rebuild against the ktp_discord.inc that prewarms the
 *     relay once per process instead of on every map change. No source change.
 *   v1.7.3 (2026-07-18): demo-portal chat links repointed from the raw IP to
 *     https://fastdl.ktpdod.com/demos (HTTPS; ktpdod.com migration). Cosmetic —
 *     human-clicked browser links, so the FastDL HTTP-only-client caveat doesn't apply.
 *   v1.7.2 (2026-07-13): .hltvrestart callback verifies the requester's
 *     authid before printing — slot indices are recycled, and the 30s curl
 *     window is long enough for another player to land in the slot.
 *   v1.7.1 (2026-07-08): docs-truth release; dead g_currentMatchId removed,
 *     say_team /hltvrestart registered, comment/log fixes.
 *   v1.7.0 (2026-04-29):
 *     - Removed all record / stoprecording / poll / verify logic.
 *     - HLTV cfg `record auto_<friendly>` is now the recording trigger.
 *     - Added MATCH_WINDOW_OPEN / MATCH_WINDOW_CLOSE structured log lines
 *       for the hltv-demo-renamer service (Phase 1c).
 *     - Plugin drops from 1118 lines to ~280 lines.
 *   v1.6.0 (2026-04-28): poll-before-record bleed fix (superseded by v1.7.0)
 *   v1.5.0 (2026-01-30): preserve-buffer-across-map-change recording lifecycle
 *   v1.2.1 (2026-01-13): admin .hltvrestart command (preserved in v1.7.0)
 */

#include <amxmodx>
#include <amxmisc>
#include <curl>
#include <ktp_discord>
#include <ktp_version_reporter>

#define PLUGIN_NAME    "KTP HLTV Recorder"
#define PLUGIN_VERSION "1.10.4"
#define PLUGIN_AUTHOR  "Nein_"

// Admin flag for HLTV restart and status commands
#define ADMIN_HLTVRESTART ADMIN_RCON
#define ADMIN_HLTVSTATUS  ADMIN_RCON

// Seconds. A restart cuts every HLTV viewer and splits the demo mid-half.
#define RESTART_CONFIRM_WINDOW 10
#define RESTART_COOLDOWN       30

// /state can run an rcon status poll plus a journal scan before answering.
#define STATE_TIMEOUT 10

// KTPMatchHandler native; filtered optional so this plugin still loads without it.
native ktp_is_match_active();

// Match types — mirrors KTPMatchHandler's enum; ktp_matchhandler.inc states the values.
// Used only for the match_type=<str> field in log lines; the renamer maps
// these to file-prefix conventions (ktp_, scrim_, 12man_, draft_, ktpot_,
// draftot_) when renaming auto-* segments. Prefixes are lowercase — see
// match_type_string.
enum MatchType {
    MATCH_TYPE_COMPETITIVE = 0,
    MATCH_TYPE_SCRIM = 1,
    MATCH_TYPE_12MAN = 2,
    MATCH_TYPE_DRAFT = 3,
    MATCH_TYPE_KTP_OT = 4,
    MATCH_TYPE_DRAFT_OT = 5
};

// After the enum: the forward declarations carry this plugin's MatchType tag.
#include <ktp_matchhandler>

// Configuration (loaded from hltv_recorder.ini)
new g_hltvEnabled = 0;
new g_hltvApiUrl[256];
new g_hltvApiKey[64];
new g_hltvPort = 0;       // 0 = not configured; never guess, 27020 is ATL1's proxy
new g_hltvFriendly[16];   // UPPER fleet alias (e.g., "ATL1") — see config docs above

// .hltvrestart confirmation and cooldown, in get_systime() seconds.
new g_confirmAuth[35];
new g_confirmExpires;
new g_lastRestartSent;

// Requests whose callback has not run yet. Headers are only rebuilt at zero.
new g_requestsInFlight;
new g_headerKey[64];      // the key g_curlHeaders was built from

// Last CONFIG_LOAD line written, so an unchanged reload at each map change logs nothing.
new g_lastConfigLine[256];

// Pending context for the async match-start health-check callback. Set in
// ktp_match_start, read in hltv_health_check_callback. One match in flight at
// a time on a given server, so a single global set is fine.
new g_pendingExpectedDemo[160];
new g_pendingHalfStr[16];
new g_pendingPortalPath[64];

// What the latest /state check said about the running half. Every check, and every
// restart sent, takes a new ticket and clears the answer, so one that never replies,
// or a late reply to an earlier one, cannot read as recording.
new g_checkMatchId[64];
new g_checkHalf;
new bool:g_earlierHalfMissed;   // a half of this match before g_checkHalf was not confirmed
new g_checkTicket;
new g_matchStartTicket;   // the ticket of the latest match-start check
new bool:g_recordingConfirmed;

// Curl headers, reused by .hltvrestart and the match-start /state health check.
// IMPORTANT: never free/recreate while requests are in flight (use-after-free).
new curl_slist:g_curlHeaders = SList_Empty;

public plugin_init() {
    register_plugin(PLUGIN_NAME, PLUGIN_VERSION, PLUGIN_AUTHOR);
    KTP_RegisterVersion(PLUGIN_NAME, PLUGIN_VERSION);

    load_config();
    init_curl_headers();

    // Admin command for HLTV restart (kept from v1.6.0 — useful for
    // operator-initiated proxy resets when HLTV gets stuck).
    register_clcmd("say .hltvrestart", "cmd_hltv_restart");
    register_clcmd("say_team .hltvrestart", "cmd_hltv_restart");
    register_clcmd("say /hltvrestart", "cmd_hltv_restart");
    register_clcmd("say_team /hltvrestart", "cmd_hltv_restart");
    // One word: AMXX keeps only the first word after say, and chat sends the whole line as one argument.
    register_clcmd("say .hltvconfirm", "cmd_hltv_restart_confirm");
    register_clcmd("say_team .hltvconfirm", "cmd_hltv_restart_confirm");
    register_clcmd("say /hltvconfirm", "cmd_hltv_restart_confirm");
    register_clcmd("say_team /hltvconfirm", "cmd_hltv_restart_confirm");

    register_clcmd("say .hltvstatus", "cmd_hltv_status");
    register_clcmd("say_team .hltvstatus", "cmd_hltv_status");
    register_clcmd("say /hltvstatus", "cmd_hltv_status");
    register_clcmd("say_team /hltvstatus", "cmd_hltv_status");
    register_concmd("amx_hltvstatus", "cmd_hltv_status_console", ADMIN_HLTVSTATUS,
        "- run the HLTV /state check for this server's paired proxy");
}

public plugin_natives() {
    set_native_filter("native_filter_optional");
}

// Without KTPMatchHandler no match can be active, so a trapped call returning 0 is correct.
public native_filter_optional(const name[], index, trap) {
    return equal(name, "ktp_is_match_active") ? PLUGIN_HANDLED : PLUGIN_CONTINUE;
}

public plugin_cfg() {
    // Load shared Discord configuration for .hltvrestart audit alerts.
    ktp_discord_load_config();
}

public plugin_end() {
    // No cleanup needed — HLTV recording is independent of plugin lifecycle
    // in v1.7.0. The HLTV process keeps recording across plugin reloads /
    // map changes / restarts; renamer associates demos to matches via the
    // logged window timestamps, not via plugin state.
}

// Build the persistent curl header list after each config load. A live request
// holds a pointer to the list, so a changed key is applied only at zero in flight.
stock init_curl_headers() {
    if (equal(g_hltvApiKey, g_headerKey) && (g_curlHeaders != SList_Empty || !g_hltvApiKey[0]))
        return;

    if (g_requestsInFlight > 0) {
        log_amx("[KTP HLTV] hltv_api_key changed but %d request(s) in flight — keeping the previous headers until the next map change",
            g_requestsInFlight);
        return;
    }

    if (g_curlHeaders != SList_Empty) {
        curl_slist_free_all(g_curlHeaders);
        g_curlHeaders = SList_Empty;
    }
    copy(g_headerKey, charsmax(g_headerKey), g_hltvApiKey);

    if (!g_hltvApiKey[0])
        return;

    g_curlHeaders = curl_slist_append(SList_Empty, "Content-Type: application/json");

    new authHeader[128];
    formatex(authHeader, charsmax(authHeader), "X-Auth-Key: %s", g_hltvApiKey);
    g_curlHeaders = curl_slist_append(g_curlHeaders, authHeader);
    log_amx("[KTP HLTV] API headers built from the current hltv_api_key");
}

// Every request carries X-Auth-Key, so the peer must prove its name. These are libcurl's
// defaults; set here so an https URL never depends on what the module inherits.
stock ktp_curl_tls(CURL:curl) {
    curl_easy_setopt(curl, CURLOPT_SSL_VERIFYPEER, 1);
    curl_easy_setopt(curl, CURLOPT_SSL_VERIFYHOST, 2);
}

// scheme://host[:port] of a URL, without path or userinfo, for logs and replies.
stock url_origin(const url[], output[], maxlen) {
    new sep = contain(url, "://");
    new schemeLen = (sep == -1) ? 0 : sep + 3;
    new hostStart = schemeLen, hostEnd = schemeLen;
    while (url[hostEnd] && url[hostEnd] != '/' && url[hostEnd] != '?' && url[hostEnd] != '#') {
        if (url[hostEnd] == '@')
            hostStart = hostEnd + 1;
        hostEnd++;
    }
    new used = copy(output, min(schemeLen, maxlen), url);
    if (used < maxlen)
        copy(output[used], min(hostEnd - hostStart, maxlen - used), url[hostStart]);
}

// ============================================================================
// Match Window Logging
// ============================================================================
// MATCH_WINDOW_OPEN / MATCH_WINDOW_CLOSE log lines are the contract this
// plugin exposes to the hltv-demo-renamer service. Format MUST stay stable
// across versions; the renamer parses with `match_id=([^ ]+) ...` regexes.

// IMPORTANT: the renamer and ktp-organize-hltv-demos.sh both parse matchtype
// with `[a-z0-9]+` (lowercase only). Mixed-case `ktpOT`/`draftOT` would NOT
// match and OT demos would never auto-organize/rename. Stay lowercase.
stock match_type_string(MatchType:matchType, output[], maxlen) {
    switch (matchType) {
        case MATCH_TYPE_COMPETITIVE: copy(output, maxlen, "ktp");
        case MATCH_TYPE_SCRIM:       copy(output, maxlen, "scrim");
        case MATCH_TYPE_12MAN:       copy(output, maxlen, "12man");
        case MATCH_TYPE_DRAFT:       copy(output, maxlen, "draft");
        case MATCH_TYPE_KTP_OT:      copy(output, maxlen, "ktpot");
        case MATCH_TYPE_DRAFT_OT:    copy(output, maxlen, "draftot");
        default:                     copy(output, maxlen, "match");
    }
}

stock half_string(half, output[], maxlen) {
    if (half == 1 || half == 2) {
        formatex(output, maxlen, "h%d", half);
    } else if (half >= 101) {
        formatex(output, maxlen, "ot%d", half - 100);
    } else {
        formatex(output, maxlen, "unknown%d", half);
    }
}

// The renamer's name for a match window:
//   <matchtype>_<match_id>[-<FRIENDLY>][_h1|_h2]-<hltv_ts>-<map>.dem
// e.g., ktp_1777070040-ATL1_h1-2604241856-dod_lennon5_b1.dem
// It skips the friendly when match_id already ends in -<FRIENDLY> (KTPMatchHandler
// bakes the short hostname in) and writes a half marker only for h1/h2.
// <hltv_ts> is picked by HLTV on source-rotate, so chat can only offer a glob.
stock build_demo_stem(const matchId[], const typeStr[], output[], maxlen) {
    new suffix[20];
    formatex(suffix, charsmax(suffix), "-%s", g_hltvFriendly);
    new idLen = strlen(matchId), sufLen = strlen(suffix);
    if (g_hltvFriendly[0] && !(idLen >= sufLen && equal(matchId[idLen - sufLen], suffix))) {
        formatex(output, maxlen, "%s_%s-%s", typeStr, matchId, g_hltvFriendly);
    } else {
        formatex(output, maxlen, "%s_%s", typeStr, matchId);
    }
}

stock build_expected_demo_glob(const matchId[], MatchType:matchType, half, output[], maxlen) {
    new typeStr[16], stem[128];
    match_type_string(matchType, typeStr, charsmax(typeStr));
    build_demo_stem(matchId, typeStr, stem, charsmax(stem));
    if (half != 1 && half != 2) {
        formatex(output, maxlen, "%s-*.dem", stem);
    } else if (g_hltvFriendly[0]) {
        formatex(output, maxlen, "%s_h%d-*.dem", stem, half);
    } else {
        // Without the friendly we cannot tell whether the renamer appended one.
        formatex(output, maxlen, "%s*_h%d-*.dem", stem, half);
    }
}

// Build the per-friendly portal URL fragment players can copy-paste.
// Returns just the path segment (caller can prepend portal base if desired).
stock build_portal_path(MatchType:matchType, output[], maxlen) {
    new typeStr[16];
    match_type_string(matchType, typeStr, charsmax(typeStr));
    if (g_hltvFriendly[0]) {
        formatex(output, maxlen, "/demos/%s/%s/", g_hltvFriendly, typeStr);
    } else {
        formatex(output, maxlen, "/demos/");
    }
}

// Forward from KTPMatchHandler — match/half started.
// half: 1=1st half, 2=2nd half, 101+=OT round (101, 102, 103...)
public ktp_match_start(const matchId[], const map[], MatchType:matchType, half) {
    new typeStr[16], halfStr[16];
    match_type_string(matchType, typeStr, charsmax(typeStr));
    half_string(half, halfStr, charsmax(halfStr));

    // Structured log line — primary contract with hltv-demo-renamer service.
    log_amx(
        "[KTP HLTV] MATCH_WINDOW_OPEN match_id=%s half=%s match_type=%s map=%s hltv_port=%d wall_time=%d enabled=%d",
        matchId, halfStr, typeStr, map, g_hltvPort, get_systime(), g_hltvEnabled
    );

    // Before the enabled gate: a match that is never checked must not inherit the last one's answer.
    if (!equal(matchId, g_checkMatchId)) {
        // First seen past its opening half: this process has no answer for the halves before.
        g_earlierHalfMissed = half != 1 && half != 101;
    } else if (half != g_checkHalf && !g_recordingConfirmed) {
        g_earlierHalfMissed = true;
    }
    copy(g_checkMatchId, charsmax(g_checkMatchId), matchId);
    g_checkHalf = half;
    g_matchStartTicket = new_recording_check();

    // Player-facing chat — announce the expected post-rename demo glob AFTER
    // verifying HLTV is alive and recording. Stash context for the async
    // /state callback; chat fires from hltv_health_check_callback.
    if (g_hltvEnabled) {
        build_expected_demo_glob(matchId, matchType, half,
            g_pendingExpectedDemo, charsmax(g_pendingExpectedDemo));
        build_portal_path(matchType, g_pendingPortalPath, charsmax(g_pendingPortalPath));
        copy(g_pendingHalfStr, charsmax(g_pendingHalfStr), halfStr);
        request_hltv_health_check();
    }
}

// Forward from KTPMatchHandler — match ended (whole match, both halves done).
public ktp_match_end(const matchId[], const map[], MatchType:matchType, team1Score, team2Score) {
    new typeStr[16];
    match_type_string(matchType, typeStr, charsmax(typeStr));

    // Structured log line — primary contract with hltv-demo-renamer service.
    log_amx(
        "[KTP HLTV] MATCH_WINDOW_CLOSE match_id=%s match_type=%s map=%s hltv_port=%d wall_time=%d score=%d-%d",
        matchId, typeStr, map, g_hltvPort, get_systime(), team1Score, team2Score
    );

    // Player-facing chat — where to look for the demo. Renamer (Phase 1c)
    // produces the canonical filenames within ~30s of this log line; the
    // 4 AM organizer then sorts them into the per-friendly portal directory.
    if (g_hltvEnabled) {
        // The client cuts a chat line at 127 bytes, so keep both leads short enough for the whole link.
        new stem[128], lead[32];
        build_demo_stem(matchId, typeStr, stem, charsmax(stem));
        if (g_recordingConfirmed && !g_earlierHalfMissed && equal(matchId, g_checkMatchId))
            copy(lead, charsmax(lead), "Match recorded");
        else
            copy(lead, charsmax(lead), "Recording not confirmed");
        if (g_hltvFriendly[0]) {
            client_print(0, print_chat,
                "[KTP] %s: %s*.dem at https://fastdl.ktpdod.com/demos/%s/%s/ after 4 AM ET",
                lead, stem, g_hltvFriendly, typeStr);
        } else {
            client_print(0, print_chat,
                "[KTP] %s: %s*.dem at https://fastdl.ktpdod.com/demos/ after 4 AM ET",
                lead, stem);
        }
    }

    // An overtime under the same id is a recording of its own.
    g_checkMatchId[0] = EOS;
}

// Forward from KTPMatchHandler — any close with no result; the reason is passed through
// unread. Same close as ktp_match_end; reason= replaces score= because there is no
// final score, and a 0-0 would read as one.
public ktp_match_aborted(const matchId[], const map[], MatchType:matchType, const reason[]) {
    new typeStr[16];
    match_type_string(matchType, typeStr, charsmax(typeStr));

    log_amx(
        "[KTP HLTV] MATCH_WINDOW_CLOSE match_id=%s match_type=%s map=%s hltv_port=%d wall_time=%d reason=%s",
        matchId, typeStr, map, g_hltvPort, get_systime(), reason
    );
}

// ============================================================================
// HLTV Health Check (match_start)
// ============================================================================
// Async GET /hltv/<port>/state on match start. Verifies the paired HLTV is
// up and actively recording before we promise players a specific demo name.
// On failure modes (API unreachable, process down, recording=false) we post
// a warning instead of the optimistic announcement.
//
// Context (g_pendingExpectedDemo / g_pendingHalfStr) is stashed by
// ktp_match_start before we kick this off — passing it through curl
// userdata would mean re-encoding strings as cell arrays. Only the ticket goes
// through userdata: match start can fire twice for one half, and the reply to the
// first must not speak for the second.

stock new_recording_check() {
    g_recordingConfirmed = false;
    return ++g_checkTicket;
}

stock note_recording_check(ticket, bool:isRecording) {
    if (ticket == g_checkTicket)
        g_recordingConfirmed = isRecording;
}

stock request_hltv_health_check() {
    if (!g_hltvApiUrl[0] || g_curlHeaders == SList_Empty || g_hltvPort == 0) {
        // Nothing was checked, so promise nothing; the load-time log names the gap.
        client_print(0, print_chat, "[KTP] HLTV %s: recording status not checked", g_pendingHalfStr);
        log_amx("[KTP HLTV] Health check skipped at match start: api_url=%s api_key=%s hltv_port=%d",
            g_hltvApiUrl[0] ? "set" : "unset", g_curlHeaders != SList_Empty ? "set" : "unset", g_hltvPort);
        return;
    }

    new data[1];
    data[0] = g_matchStartTicket;
    if (!send_state_request("hltv_health_check_callback", data, sizeof(data))) {
        client_print(0, print_chat, "[KTP] HLTV %s: recording status not checked", g_pendingHalfStr);
    }
}

// The one /state request, shared by the match-start check and .hltvstatus so the
// command tests exactly what a match start will do. Caller checks the config first.
stock bool:send_state_request(const callback[], const data[] = {0}, dataLen = 0) {
    new url[256];
    formatex(url, charsmax(url), "%s/hltv/%d/state", g_hltvApiUrl, g_hltvPort);

    new CURL:curl = curl_easy_init();
    if (!curl) {
        log_amx("[KTP HLTV] ERROR: curl_easy_init() failed for /state");
        return false;
    }

    curl_easy_setopt(curl, CURLOPT_URL, url);
    curl_easy_setopt(curl, CURLOPT_HTTPHEADER, g_curlHeaders);
    curl_easy_setopt(curl, CURLOPT_HTTPGET, 1);
    curl_easy_setopt(curl, CURLOPT_TIMEOUT, STATE_TIMEOUT);
    ktp_curl_tls(curl);

    g_requestsInFlight++;
    new ret = (dataLen > 0) ? curl_easy_perform(curl, callback, data, dataLen) : curl_easy_perform(curl, callback);
    if (ret != 0) {
        // Not started, so the callback that would undo all this never runs.
        release_unstarted_request(curl);
        log_amx("[KTP HLTV] ERROR: /state request did not start (port %d, perform=%d)", g_hltvPort, ret);
        return false;
    }
    return true;
}

stock release_unstarted_request(CURL:curl) {
    if (g_requestsInFlight > 0)
        g_requestsInFlight--;
    curl_easy_cleanup(curl);
}

// Reads a /state reply. Returns the HTTP status (0 on a curl error) and fills the flags.
stock read_state_reply(CURL:curl, CURLcode:code, &bool:processRunning, &bool:recording, &bool:apiError) {
    processRunning = false;
    recording = false;
    apiError = false;
    if (code != CURLE_OK)
        return 0;

    new httpCode;
    curl_easy_getinfo(curl, CURLINFO_RESPONSE_CODE, httpCode);
    if (httpCode < 200 || httpCode >= 300)
        return httpCode;

    new body[512];
    curl_get_response_body(curl, body, charsmax(body));

    // Naive substring parse — JSON is small and well-formed (see
    // hltv-api.py _parse_state). Match both space and no-space JSON
    // serializations to be defensive across module versions.
    // "already_recording_warning" doesn't false-match "recording":
    // the chars between "recording" and ":" differ.
    processRunning = contain(body, "^"process_running^": true") != -1 ||
                     contain(body, "^"process_running^":true") != -1;
    recording = contain(body, "^"recording^": true") != -1 ||
                contain(body, "^"recording^":true") != -1;
    // The API answers 200 with an "error" key when its journal scan timed out.
    apiError = contain(body, "^"error^"") != -1;
    return httpCode;
}

public hltv_health_check_callback(CURL:curl, CURLcode:code, const data[]) {
    if (g_requestsInFlight > 0)
        g_requestsInFlight--;

    new bool:processRunning, bool:recording, bool:apiError;
    new httpCode = read_state_reply(curl, code, processRunning, recording, apiError);
    curl_easy_cleanup(curl);
    note_recording_check(data[0], processRunning && recording);

    // The pending demo name and half now belong to a later match start, whose own reply announces them.
    if (data[0] != g_matchStartTicket) {
        log_amx("[KTP HLTV] /state reply for an earlier match start ignored (port %d, code=%d, http=%d)",
                g_hltvPort, _:code, httpCode);
        return;
    }

    if (code != CURLE_OK) {
        client_print(0, print_chat,
            "[KTP] WARNING: HLTV API unreachable — recording status unknown for this match.");
        log_amx("[KTP HLTV] /state unreachable at match start (port %d, code=%d)",
                g_hltvPort, _:code);
    } else if (httpCode < 200 || httpCode >= 300) {
        // 401 is a wrong key, 403 an address not on the allow list; neither is a dead server.
        client_print(0, print_chat,
            "[KTP] WARNING: HLTV API refused the request (HTTP %d) — recording status unknown for this match.",
            httpCode);
        log_amx("[KTP HLTV] /state refused at match start (port %d, code=%d, http=%d)",
                g_hltvPort, _:code, httpCode);
    } else if (!processRunning) {
        client_print(0, print_chat,
            "[KTP] WARNING: HLTV %d is offline — this match may NOT be recorded.",
            g_hltvPort);
        log_amx("[KTP HLTV] HLTV process not running at match start (port %d)", g_hltvPort);
    } else if (!recording) {
        client_print(0, print_chat,
            "[KTP] WARNING: HLTV %d is up but not recording — match may be missing.",
            g_hltvPort);
        log_amx("[KTP HLTV] HLTV up but not recording at match start (port %d, api_error=%d)", g_hltvPort, apiError);
    } else {
        client_print(0, print_chat,
            "[KTP] HLTV %s recording: %s  (portal: https://fastdl.ktpdod.com%s)",
            g_pendingHalfStr, g_pendingExpectedDemo, g_pendingPortalPath);
    }
}

// ============================================================================
// Configuration
// ============================================================================

// Load configuration from hltv_recorder.ini.
// Tolerates the legacy hltv_stop_delay line (silently ignored in v1.7.0).
stock load_config() {
    // plugin_init re-runs per map and globals survive it, so a deleted line must not keep its old value.
    g_hltvEnabled = 0;
    g_hltvApiUrl[0] = EOS;
    g_hltvApiKey[0] = EOS;
    g_hltvPort = 0;
    g_hltvFriendly[0] = EOS;

    new configsDir[256], configPath[320];
    get_configsdir(configsDir, charsmax(configsDir));
    formatex(configPath, charsmax(configPath), "%s/hltv_recorder.ini", configsDir);

    if (!file_exists(configPath)) {
        log_amx("[KTP HLTV] WARNING: config not found: %s — hltv_port=0, .hltvrestart and the health check unavailable", configPath);
        return;
    }

    new file = fopen(configPath, "r");
    if (!file) {
        log_amx("[KTP HLTV] WARNING: failed to open config: %s — hltv_port=0, .hltvrestart and the health check unavailable", configPath);
        return;
    }

    new line[256], key[64], value[128];
    while (fgets(file, line, charsmax(line))) {
        trim(line);
        if (!line[0] || line[0] == ';' || line[0] == '#')
            continue;

        new eqPos = contain(line, "=");
        if (eqPos < 1) continue;

        copy(key, min(eqPos, charsmax(key)), line);
        trim(key);

        copy(value, charsmax(value), line[eqPos + 1]);
        trim(value);

        if (equali(key, "hltv_enabled")) {
            g_hltvEnabled = str_to_num(value);
        } else if (equali(key, "hltv_api_url")) {
            copy(g_hltvApiUrl, charsmax(g_hltvApiUrl), value);
        } else if (equali(key, "hltv_api_key")) {
            copy(g_hltvApiKey, charsmax(g_hltvApiKey), value);
        } else if (equali(key, "hltv_port")) {
            g_hltvPort = str_to_num(value);
            if (g_hltvPort < 1024 || g_hltvPort > 65535) {
                log_amx("[KTP HLTV] WARNING: invalid hltv_port '%s' — treating as not configured (hltv_port=0)", value);
                g_hltvPort = 0;
            }
        } else if (equali(key, "hltv_friendly")) {
            copy(g_hltvFriendly, charsmax(g_hltvFriendly), value);
        }
        // hltv_stop_delay intentionally ignored in v1.7.0 (legacy field).
    }

    fclose(file);

    if (g_hltvPort == 0) {
        log_amx("[KTP HLTV] WARNING: hltv_port not configured — .hltvrestart and the health check are disabled, window lines log hltv_port=0");
    }
    if (!g_hltvApiKey[0]) {
        log_amx("[KTP HLTV] WARNING: hltv_api_key not configured — .hltvrestart and the health check are disabled");
    }
    if (!g_hltvFriendly[0]) {
        server_print("[KTP HLTV] WARNING: hltv_friendly not configured — chat announcements will fall back to a generic glob");
    }

    server_print("[KTP HLTV] Config loaded: api=%s port=%d friendly=%s enabled=%d (recording driven by HLTV cfg)",
                 g_hltvApiUrl, g_hltvPort, g_hltvFriendly[0] ? g_hltvFriendly : "<unset>", g_hltvEnabled);
    log_config_if_changed();
}

// One amxx-log line when the effective config changes, so a URL edit shows when it loaded.
// Origin only: a path or userinfo in the URL never reaches the log, and neither does the key.
stock log_config_if_changed() {
    new origin[128], line[256];
    url_origin(g_hltvApiUrl, origin, charsmax(origin));
    formatex(line, charsmax(line), "api_url=%s port=%d friendly=%s enabled=%d key=%s",
        origin[0] ? origin : "<unset>", g_hltvPort, g_hltvFriendly[0] ? g_hltvFriendly : "<unset>",
        g_hltvEnabled, g_hltvApiKey[0] ? "set" : "unset");
    if (equal(line, g_lastConfigLine))
        return;
    copy(g_lastConfigLine, charsmax(g_lastConfigLine), line);
    log_amx("[KTP HLTV] CONFIG_LOAD %s", line);
}

// ============================================================================
// Admin Commands — .hltvrestart
// ============================================================================

public cmd_hltv_restart(id) {
    new arg2[16];
    read_argv(2, arg2, charsmax(arg2));
    return handle_hltv_restart(id, bool:equali(arg2, "confirm"));
}

public cmd_hltv_restart_confirm(id) {
    if (!(get_user_flags(id) & ADMIN_HLTVRESTART))
        return handle_hltv_restart(id, true);

    // Only answers a prompt this admin was given, so a stray confirm never restarts on its own.
    new auth[35];
    get_user_authid(id, auth, charsmax(auth));
    if (!equal(g_confirmAuth, auth) || get_systime() > g_confirmExpires) {
        client_print(id, print_chat, "[KTP HLTV] No HLTV restart is waiting for your confirmation. Type .hltvrestart first.");
        return PLUGIN_HANDLED;
    }
    return handle_hltv_restart(id, true);
}

stock handle_hltv_restart(id, bool:confirmed) {
    if (!(get_user_flags(id) & ADMIN_HLTVRESTART)) {
        client_print(id, print_chat, "[KTP HLTV] You don't have permission to restart HLTV.");
        return PLUGIN_HANDLED;
    }

    if (!g_hltvApiUrl[0] || g_hltvPort == 0) {
        client_print(id, print_chat, "[KTP HLTV] HLTV not configured for this server (hltv_api_url or hltv_port missing).");
        return PLUGIN_HANDLED;
    }

    if (g_curlHeaders == SList_Empty) {
        client_print(id, print_chat, "[KTP HLTV] HLTV restart unavailable: hltv_api_key not configured.");
        return PLUGIN_HANDLED;
    }

    new adminName[32], adminAuth[35];
    get_user_name(id, adminName, charsmax(adminName));
    get_user_authid(id, adminAuth, charsmax(adminAuth));

    new now = get_systime();
    if (g_lastRestartSent && now - g_lastRestartSent < RESTART_COOLDOWN) {
        client_print(id, print_chat, "[KTP HLTV] HLTV was restarted %d s ago; wait %d s before restarting again.",
            now - g_lastRestartSent, RESTART_COOLDOWN - (now - g_lastRestartSent));
        log_amx("[KTP HLTV] Admin %s <%s> HLTV restart refused: cooldown (port %d)", adminName, adminAuth, g_hltvPort);
        return PLUGIN_HANDLED;
    }

    new bool:matchActive = ktp_is_match_active() != 0;
    if (matchActive) {
        new bool:armed = confirmed && equal(g_confirmAuth, adminAuth) && now <= g_confirmExpires;
        if (!armed) {
            copy(g_confirmAuth, charsmax(g_confirmAuth), adminAuth);
            g_confirmExpires = now + RESTART_CONFIRM_WINDOW;
            client_print(id, print_chat,
                "[KTP HLTV] A match is active: restarting HLTV drops every viewer and splits the demo. Type .hltvconfirm within %d s to proceed.",
                RESTART_CONFIRM_WINDOW);
            log_amx("[KTP HLTV] Admin %s <%s> HLTV restart during an active match awaiting confirm (port %d)",
                adminName, adminAuth, g_hltvPort);
            return PLUGIN_HANDLED;
        }
    }
    g_confirmAuth[0] = EOS;
    g_confirmExpires = 0;

    log_amx("[KTP HLTV] Admin %s <%s> requested HLTV restart (port %d, match_active=%d)",
        adminName, adminAuth, g_hltvPort, matchActive);

    client_print(id, print_chat, "[KTP HLTV] Restarting HLTV on port %d...", g_hltvPort);
    // The cooldown and the audit embed are for a request that went out, not one curl refused.
    if (!send_hltv_restart(id))
        return PLUGIN_HANDLED;
    g_lastRestartSent = now;
    // Any earlier answer was about the process this restart ends; only a new check can confirm.
    new_recording_check();

    new description[256];
    formatex(description, charsmax(description),
        "**Admin:** %s (`%s`)^n**HLTV Port:** %d^n**Match active:** %s",
        adminName, adminAuth, g_hltvPort, matchActive ? "yes (confirmed)" : "no");
    ktp_discord_send_embed_audit("<:KTP:1002382703020212245> HLTV Restart", description, KTP_DISCORD_COLOR_ORANGE);

    return PLUGIN_HANDLED;
}

stock bool:send_hltv_restart(requesterId = 0) {
    if (!g_hltvApiUrl[0]) {
        log_amx("[KTP HLTV] ERROR: hltv_api_url not configured");
        return false;
    }

    new url[256];
    formatex(url, charsmax(url), "%s/hltv/%d/restart", g_hltvApiUrl, g_hltvPort);

    new CURL:curl = curl_easy_init();
    if (!curl) {
        log_amx("[KTP HLTV] ERROR: curl_easy_init() failed for restart");
        return false;
    }

    curl_easy_setopt(curl, CURLOPT_URL, url);
    curl_easy_setopt(curl, CURLOPT_HTTPHEADER, g_curlHeaders);
    curl_easy_setopt(curl, CURLOPT_POST, 1);
    curl_easy_setopt(curl, CURLOPT_POSTFIELDSIZE, 0);
    curl_easy_setopt(curl, CURLOPT_TIMEOUT, 30);
    ktp_curl_tls(curl);

    log_amx("[KTP HLTV] Sending restart request to %s", url);

    // data[0] = requester slot, data[1..] = requester authid. The 30s curl
    // window outlives disconnects and map changes, and slots are recycled —
    // the callback must prove the occupant is still the same person before
    // printing to that slot.
    new data[36];
    data[0] = requesterId;
    if (requesterId > 0)
        get_user_authid(requesterId, data[1], sizeof(data) - 2);
    g_requestsInFlight++;
    new ret = curl_easy_perform(curl, "hltv_restart_callback", data, sizeof(data));
    if (ret != 0) {
        release_unstarted_request(curl);
        log_amx("[KTP HLTV] HLTV restart result=not_started port=%d requester=%s perform=%d",
            g_hltvPort, data[1], ret);
        if (requesterId > 0)
            client_print(requesterId, print_chat, "[KTP HLTV] HLTV restart request could not be sent; see the server log.");
        return false;
    }
    return true;
}

public hltv_restart_callback(CURL:curl, CURLcode:code, const data[]) {
    if (g_requestsInFlight > 0)
        g_requestsInFlight--;

    new requesterId = data[0];
    new bool:success = true;

    // One result line per request, paired with the request line and the audit embed by requester and port.
    if (code != CURLE_OK) {
        new error[128];
        curl_easy_strerror(code, error, charsmax(error));
        curl_easy_cleanup(curl);
        log_amx("[KTP HLTV] HLTV restart result=curl_error port=%d requester=%s curl=%d error='%s'",
            g_hltvPort, data[1], _:code, error);
        success = false;
    } else {
        new httpCode;
        curl_easy_getinfo(curl, CURLINFO_RESPONSE_CODE, httpCode);
        curl_easy_cleanup(curl);

        success = (httpCode >= 200 && httpCode < 300);
        log_amx("[KTP HLTV] HLTV restart result=%s port=%d requester=%s http=%d",
            success ? "ok" : "http_error", g_hltvPort, data[1], httpCode);
    }

    if (requesterId > 0 && requesterId <= MAX_PLAYERS && is_user_connected(requesterId)) {
        // Connected only proves the slot is occupied, not by whom — recheck
        // the authid captured at request time.
        new authid[35];
        get_user_authid(requesterId, authid, charsmax(authid));
        if (equal(authid, data[1])) {
            if (success) {
                client_print(requesterId, print_chat, "[KTP HLTV] HLTV on port %d restarted successfully.", g_hltvPort);
            } else {
                client_print(requesterId, print_chat, "[KTP HLTV] HLTV restart failed! Check server logs.");
            }
        }
    }
}

// ============================================================================
// Admin Commands — .hltvstatus
// ============================================================================
// The match-start /state check on demand, so a URL, key, certificate or proxy
// change can be tested per instance without starting a match.

public cmd_hltv_status(id) {
    if (!(get_user_flags(id) & ADMIN_HLTVSTATUS)) {
        client_print(id, print_chat, "[KTP HLTV] You don't have permission to check HLTV status.");
        return PLUGIN_HANDLED;
    }
    start_hltv_status(id, false);
    return PLUGIN_HANDLED;
}

public cmd_hltv_status_console(id, level, cid) {
    if (!cmd_access(id, level, cid, 1))
        return PLUGIN_HANDLED;
    start_hltv_status(id, true);
    return PLUGIN_HANDLED;
}

stock start_hltv_status(id, bool:viaConsole) {
    new origin[128], requester[35];
    url_origin(g_hltvApiUrl, origin, charsmax(origin));
    if (id > 0)
        get_user_authid(id, requester, charsmax(requester));
    else
        copy(requester, charsmax(requester), "SERVER");

    if (!g_hltvApiUrl[0] || g_hltvPort == 0 || g_curlHeaders == SList_Empty) {
        status_reply(id, viaConsole, "[KTP HLTV] HLTV status not checked: api_url=%s api_key=%s hltv_port=%d",
            g_hltvApiUrl[0] ? origin : "unset", g_curlHeaders != SList_Empty ? "set" : "unset", g_hltvPort);
        log_amx("[KTP HLTV] HLTV status result=not_configured port=%d requester=%s api=%s key=%s",
            g_hltvPort, requester, g_hltvApiUrl[0] ? origin : "unset", g_curlHeaders != SList_Empty ? "set" : "unset");
        return;
    }

    // data[0] = slot, data[1] = reply via console, data[2] = check ticket, data[3..] =
    // requester authid: the slot can change hands before the callback runs.
    new data[38];
    data[0] = id;
    data[1] = viaConsole ? 1 : 0;
    data[2] = new_recording_check();
    copy(data[3], sizeof(data) - 4, requester);

    if (!send_state_request("hltv_status_callback", data, sizeof(data))) {
        status_reply(id, viaConsole, "[KTP HLTV] HLTV status not checked: the request could not be sent");
        log_amx("[KTP HLTV] HLTV status result=not_sent port=%d requester=%s api=%s", g_hltvPort, requester, origin);
        return;
    }
    status_reply(id, viaConsole, "[KTP HLTV] Checking HLTV %d via %s ...", g_hltvPort, origin);
}

public hltv_status_callback(CURL:curl, CURLcode:code, const data[]) {
    if (g_requestsInFlight > 0)
        g_requestsInFlight--;

    new bool:processRunning, bool:recording, bool:apiError;
    new httpCode = read_state_reply(curl, code, processRunning, recording, apiError);
    new error[96];
    error[0] = EOS;
    if (code != CURLE_OK)
        curl_easy_strerror(code, error, charsmax(error));
    curl_easy_cleanup(curl);
    note_recording_check(data[2], processRunning && recording);

    new origin[128];
    url_origin(g_hltvApiUrl, origin, charsmax(origin));

    new result[16];
    if (code != CURLE_OK)
        copy(result, charsmax(result), "curl_error");
    else if (httpCode < 200 || httpCode >= 300)
        copy(result, charsmax(result), "http_error");
    else
        copy(result, charsmax(result), "ok");

    log_amx("[KTP HLTV] HLTV status result=%s port=%d requester=%s api=%s curl=%d http=%d process_running=%d recording=%d api_error=%d",
        result, g_hltvPort, data[3], origin, _:code, httpCode, processRunning, recording, apiError);

    new id = data[0];
    if (id > 0) {
        if (id > MAX_PLAYERS || !is_user_connected(id))
            return;
        new authid[35];
        get_user_authid(id, authid, charsmax(authid));
        if (!equal(authid, data[3]))
            return;
    }

    new bool:viaConsole = data[1] != 0;
    if (code != CURLE_OK) {
        status_reply(id, viaConsole, "[KTP HLTV] HLTV %d via %s: curl error %d (%s)", g_hltvPort, origin, _:code, error);
    } else if (httpCode < 200 || httpCode >= 300) {
        status_reply(id, viaConsole, "[KTP HLTV] HLTV %d via %s: HTTP %d", g_hltvPort, origin, httpCode);
    } else {
        status_reply(id, viaConsole, "[KTP HLTV] HLTV %d via %s: HTTP %d, process %s, %s%s",
            g_hltvPort, origin, httpCode, processRunning ? "running" : "NOT running",
            recording ? "recording" : "NOT recording", apiError ? " (API reported an error; status may be stale)" : "");
    }
}

stock status_reply(id, bool:viaConsole, const fmt[], any:...) {
    new msg[192];
    vformat(msg, charsmax(msg), fmt, 4);
    if (id == 0)
        server_print("%s", msg);
    else if (viaConsole)
        console_print(id, "%s", msg);
    else
        client_print(id, print_chat, "%s", msg);
}
