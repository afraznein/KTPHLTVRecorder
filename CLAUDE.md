# KTPHLTVRecorder - Claude Code Context

**REQUIRED: Before writing or modifying any code in this repo, invoke the `plugin-dev` skill** (`.claude/skills/plugin-dev/SKILL.md`). It carries the async-boundary identity rule and deploy workflow; do not edit the .sma without it loaded.

🔴 **A design that ships as a document is NOT done** — every proposal in a docs-only PR becomes a
tracked board item in the same act (operator ruling 2026-09-14). See `DESIGN_DOCS_ARE_NOT_DONE.md`.

## Compile Command
To compile this plugin, use:
```bash
wsl bash -c "cd '/mnt/n/Nein_/KTP Git Projects/KTPHLTVRecorder' && bash compile.sh"
```

This will:
1. Compile `KTPHLTVRecorder.sma` using KTPAMXX compiler
2. Output to `compiled/KTPHLTVRecorder.amxx`
3. Auto-stage to `N:\Nein_\KTP Git Projects\KTP DoD Server\serverfiles\dod\addons\ktpamx\plugins\`

## Project Structure
- `KTPHLTVRecorder.sma` - Main plugin source
- `compile.sh` - WSL compile script (also generates `build_info.inc` with git SHA + UTC build time)
- `compiled/` - Compiled .amxx output
- `include/ktp_matchhandler.inc` - Vendored forward signatures; `smoke.yml` fails on a non-comment difference from KTPMatchHandler's `main` (`scripts/check_matchhandler_header.py`)
- `documents/hltv_recorder.ini.example` - Config template
- `tests/config_parse/` - pytest schema guard for the ini template
- `.github/workflows/config-tests.yml` - ini-template schema test
- `CHANGELOG.md` - Version history
- `README.md` - Documentation
- `.github/workflows/smoke.yml` - Tier 1 build-time smoke (calls KTPInfrastructure's reusable workflow)

## Purpose
Hooks `ktp_match_start` / `ktp_match_end` / `ktp_match_aborted` from KTPMatchHandler and emits structured `MATCH_WINDOW_OPEN` / `MATCH_WINDOW_CLOSE` log lines that the data server's `hltv-demo-renamer` service uses to name demos post-match. Since v1.7.0 the plugin does **not** drive recording — HLTV instances record always-on via `record auto_<friendly>` in their own config. One game server pairs 1:1 with one HLTV proxy instance; the HTTP API is used only for the `.hltvrestart` admin command and the match-start `/state` health check (warn-only — the plugin never restarts or recovers HLTV on its own).

## Dependencies
- **KTPMatchHandler v0.10.4+** — provides `ktp_match_start` and `ktp_match_end` forwards; v0.10.188+ also fires `ktp_match_aborted` (an older handler never does)
- **KTP AMXX Curl module** — non-blocking HTTP POST to the HLTV API
- **`ktp_version_reporter` shared include** — registers with fleet-wide `amx_ktp_versions` rcon command

## Configuration
Per-server config at `addons/ktpamx/configs/hltv_recorder.ini`:
```ini
hltv_enabled = 1                  ; gates chat announcements + health check; log lines emit regardless
hltv_api_url = http://<data-server>:8087
hltv_api_key = <your-api-key>
hltv_port = <paired-hltv-port>    ; logged for the renamer
hltv_friendly = <UPPER-alias>     ; e.g. ATL1 — drives chat demo glob + portal URL
```
`hltv_stop_delay` is a legacy field, ignored since v1.7.0.

⚠️ **`hltv_port` names a proxy on a shared host, not a local resource.** Whatever
port it holds is where `.hltvrestart` and the health check land, so a config cloned
across a region restarts and reports on someone else's proxy — mid-broadcast, with
no error anywhere. Every Dallas instance once shipped pointed at Atlanta 1. Validate
the pairing per instance; never per template. Since 1.9.0 a missing or invalid
`hltv_port` is `0` (not configured), logged at load and in every window line, and
`.hltvrestart` and the health check refuse it; the old fallback to 27020 aimed at Atlanta 1.

🔑 **Rotating `hltv_api_key` takes two nightlies, in this order.** This file is re-read
at every `plugin_init` (each map change in extension mode), and every key is reset
first, so a deleted line does not keep its old value. A changed key rebuilds the
request headers only when no API request is in flight; otherwise the log says the old
headers are kept until the next map change. Plan the rotation as if the key reaches
the plugin at the next game-server restart. Teach the API to accept the old key *or* the new one first, then write the
new value to every instance's config, let the nightly restarts activate both sides,
and only then drop the old key. The failure mode is not opening that window — it is
forgetting to close it.

Each game server needs its own config with its paired HLTV port. The HLTV port mapping is documented in `KTP Git Projects/CLAUDE.md` under "Current Servers".

## Recording Architecture (v1.7.0+)
```
HLTV cfg (record auto_<friendly>) ------> HLTV Instance (always recording, auto-rotates per source-reconnect)
Game Server Plugin --amxx log lines--> hltv-demo-renamer (data server) --rename--> demo portal
Game Server Plugin --HTTP POST------> HLTV API (data server :8087) --FIFO pipe--> HLTV Instance  (.hltvrestart + /state health check only)
```

Recording is always-on: each HLTV instance's cfg carries `record auto_<friendly>` at boot, so HLTV records continuously and rotates on its own internal time-or-size cadence. ⛔ **That cadence is unrelated to match structure, and a segment boundary is not a half boundary** — assuming otherwise is what made v1.7.0 mislabel h2 demos as h1, because `rename(2)` preserves the open descriptor and HLTV keeps writing the next half into the file just renamed. Matching segments to match windows is therefore a time-overlap problem, not an alignment one, which is why the renamer probes whether a sibling extends into the window. `autoretry 1` only means "reconnect if disconnected"; it is not a polling interval. The plugin never sends `record`/`stoprecording` — per the 2026-04-29 investigation, HLTV processes record commands one-per-source-reconnect with a sticky basename, so per-match commands caused cross-match bleed no matter how the plugin polled (see CHANGELOG 1.6.0/1.7.0).

The plugin's job per match:
1. `ktp_match_start` → log `[KTP HLTV] MATCH_WINDOW_OPEN match_id=... half=... match_type=... map=... hltv_port=... wall_time=...`
2. If `hltv_enabled`: async `GET /hltv/<port>/state` health check, then chat — either the expected demo glob + portal URL, or an explicit warning (API unreachable / HLTV offline / not recording). **Warn-only**: the health check never restarts or recovers anything.
3. `ktp_match_end` → log `MATCH_WINDOW_CLOSE` with score; chat points players at the portal. It says "Match recorded" only when the latest `/state` check of every half that started said recording. Each check (match start or `.hltvstatus`) and each accepted `.hltvrestart` takes a ticket and clears the previous answer, so a check that never answers, or a late reply to an earlier one, reads as not confirmed. Keep this line within 126 bytes: the client cuts chat at 127, and the link must survive.
4. `ktp_match_aborted` → log `MATCH_WINDOW_CLOSE` with `reason=`; no chat.

The `MATCH_WINDOW_*` lines are the renamer's input contract — emitted regardless of `hltv_enabled`, format must stay stable (renamer parses with regexes; matchtype regex is lowercase-only). The contract is **not** that a line appears once: `ktp_match_start` can double-fire for h1, seconds or minutes apart with distinct `wall_time` values, so anything consuming these lines has to be idempotent on `(port, match_id, half)`. The renamer already is; a new consumer that assumes uniqueness will silently mis-close windows.

⚠️ **`recording: false` from `/state` is weak evidence, so the check stays warn-only.** HLTV writes its `Recording to <file>, Length` line only in answer to an rcon `status`. The API now sends that `status` itself on every `/state` call and polls the journal for a fresh line (`_parse_state` in `KTPInfrastructure` `scripts/hltv-api.py.example`; `STATE_TRIGGER_MAX_WAIT` 1.5 s), so a reading is fresh in the common case. It can still miss: under journald load the fresh line may not land inside the poll window, and the API then falls back to an older scan and reports `recording: false` while the demo grows on disk (seen fleet-wide on 2026-06-16, before the poll was added). The live `/home/hltvserver/hltv-api.py` is compared against the example in `KTPInfrastructure` `docs/LIVE_SCRIPT_INVENTORY.md` § hltv-api drift: the only code difference recorded is the empty-key fail-fast, so the status trigger is live. Never wire recovery logic to this field.

⚠️ **A green systemd unit is not a live proxy.** HLTV is fed its commands through a FIFO held open on stdin, which never reaches EOF — so a proxy that hits a fatal error prints its stop banner and then *parks* at the console prompt instead of exiting. systemd sees a healthy PID and `Restart=` never fires. This is the state where `/state` and recording are both dead while everything upstream reads fine, and `.hltvrestart` is the lever that resolves it.

The HLTV API service, FIFO pipes, HLTV wrapper script, and renamer all live on the data server. See `KTPInfrastructure/docs/TECHNICAL_GUIDE.md` for the implementation-side details (paths, systemd units, auth setup).

## Demo Naming (renamer output)
HLTV writes `auto_<friendly>-<hltv_ts>-<map>.dem` segments; the renamer matches them to logged match windows and renames to:
`<matchtype>_<match_id>[-<UPPER_FRIENDLY>][_h1|_h2]-<hltv_ts>-<map>.dem`
Example: `ktp_1777070040-ATL1_h1-2604241856-dod_lennon5_b1.dem` (match id `1777070040-ATL1`). Match-type prefixes are lowercase (`ktp_`, `scrim_`, `12man_`, `draft_`, `ktpot_`, `draftot_`). The friendly is appended only when the match id does not already end in `-<FRIENDLY>`, and only `h1`/`h2` get a half marker: OT rounds have none. The chat glob (`build_demo_stem`) follows the same two rules, so change both together. The 4 AM ET organizer then sorts renamed demos into per-friendly portal directories.

## Admin Commands
- **`.hltvrestart`** — restart paired HLTV instance via the API (ADMIN_RCON, Discord audit for every restart sent, one `HLTV restart result=` log line per request). During an active match (`ktp_is_match_active()`) it needs `.hltvconfirm` from the same admin within 10 s (one word: a two-word chat command can never match, because AMXX keeps only the first word after `say` and chat sends the whole line as one argument; a confirm with no pending prompt does nothing); restarts are at least 30 s apart. Refuses without `hltv_api_key` or `hltv_port`. Useful when HLTV disconnects or gets stuck.
- **`.hltvstatus`** / console `amx_hltvstatus` — run the match-start `/state` check now (ADMIN_RCON). Same request function as the match-start check, so it tests exactly that path. Replies with the API origin, curl code / HTTP status, process and recording state; one `HLTV status result=` log line per request. Read-only on the HLTV side: it never restarts anything.

⚠️ **An `https://` `hltv_api_url` needs KTPAmxxCurl 1.3.18-ktp+ on that instance.** The plugin sets `VERIFYPEER 1` / `VERIFYHOST 2` explicitly (libcurl's defaults, so no behaviour change on any module), and 1.3.17 has no CA bundle, so every HTTPS call there fails with curl code 77. Never "fix" that with `VERIFYPEER 0`: the request carries `X-Auth-Key`. `.hltvstatus` is how to check an instance after the URL changes.

## Server Deployment
A new build is staged as `KTPHLTVRecorder.amxx.new` in each instance's plugins dir
(`~/dod-{port}/serverfiles/dod/addons/ktpamx/plugins/`) and swaps in at the 03:00 ET nightly
restart — the only activation path; extension mode never reloads plugins on map change. Stage a
wave with `KTPInfrastructure/scripts/stage-wave.py`, never by writing `KTPHLTVRecorder.amxx`
directly. The live build's md5 is recorded outside this repo (the root `fleet-versions` skill), not here.

## Related Projects
- `N:\Nein_\KTP Git Projects\KTPMatchHandler` - Source of the `ktp_match_start` / `ktp_match_end` / `ktp_match_aborted` forwards
- `N:\Nein_\KTP Git Projects\KTPInfrastructure` - HLTV API service + FIFO pipe + wrapper scripts (data server)
- `N:\Nein_\KTP Git Projects\KTPAMXX` - Custom AMX Mod X fork (compiler + curl module + shared include)
- `N:\Nein_\KTP Git Projects\KTP DoD Server` - Test server with staged plugins
- `N:\Nein_\KTP Git Projects\TODO.md` - Development TODO list

## Key Files to Update on Version Bump
1. `KTPHLTVRecorder.sma` - `#define PLUGIN_VERSION`
2. `CHANGELOG.md` - Add new version section
3. `README.md` - Update version in header
4. `N:\Nein_\KTP Git Projects\TODO.md` - Update completed/pending items
