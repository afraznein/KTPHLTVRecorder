# KTPHLTVRecorder

**Version 1.10.4** - Match-window logger for the always-on HLTV recording pipeline.

## Overview

Since v1.7.0, HLTV instances record **always-on** via their own config (`record auto_<friendly>` at HLTV boot) — this plugin does not start or stop recording. Instead it hooks [KTPMatchHandler](https://github.com/afraznein/KTPMatchHandler) match events and emits structured `MATCH_WINDOW_OPEN` / `MATCH_WINDOW_CLOSE` log lines. The `hltv-demo-renamer` service on the data server reads those windows and renames HLTV's `auto_*` demo segments to canonical match filenames post-match.

## Features

- Match-window logging for all match types (`.ktp`, `.scrim`, `.draft`, `.12man`, `.ktpOT`, `.draftOT`) — the renamer's input contract
- 1:1 game server to HLTV pairing
- **Match-start health check** - Async `GET /hltv/<port>/state`; warns in chat if HLTV is unreachable, offline, or not recording. Warn-only: it never restarts or recovers anything on its own. If `hltv_api_url`, `hltv_api_key` or `hltv_port` is unset the check is skipped and chat says the recording status was not checked; the boot-time log names what is missing. The request waits up to 10 s
- **Recording announcements** - Verified match-start chat with the expected demo glob + portal URL; match-end chat pointing at the portal
- **Admin HLTV restart command** - `.hltvrestart` or `/hltvrestart` to restart the paired HLTV instance (ADMIN_RCON; HTTP POST with X-Auth-Key, Discord audit of every restart sent, one `result=` log line per request). While a match is active it asks the same admin to type `.hltvconfirm` within 10 s; restarts are at least 30 s apart; it refuses when `hltv_api_key` or `hltv_port` is not configured
- **Admin HLTV status command** - `.hltvstatus` or `/hltvstatus` in chat, `amx_hltvstatus` in the console or over rcon (ADMIN_RCON). Sends the same `GET /hltv/<port>/state` the match-start check sends and replies with the API origin (`scheme://host[:port]`), the curl code or HTTP status, and whether the proxy is running and recording. Writes one `HLTV status result=` line to the amxx log. Use it after any change to `hltv_api_url`, the key, the certificate or the proxy, instead of waiting for a match start. Over rcon only the "Checking..." line comes back; the result is in the server console and the log
- **Config change log line** - when the effective config changes, one `CONFIG_LOAD api_url=<origin> port=<p> friendly=<f> enabled=<n> key=<set|unset>` line goes to the amxx log, so a URL edit shows when it loaded (the file is re-read at every map change). The key and any URL path or userinfo are never logged
- **TLS** - every API request sets `CURLOPT_SSL_VERIFYPEER 1` and `CURLOPT_SSL_VERIFYHOST 2`. Those are libcurl's defaults, so this states the behaviour rather than changing it. An `https://` `hltv_api_url` needs KTPAmxxCurl 1.3.18-ktp or later (1.4.0-ktp in practice): older modules have no CA bundle and every HTTPS request fails with curl code 77

## Requirements

- [KTPMatchHandler](https://github.com/afraznein/KTPMatchHandler) v0.10.4+ (provides `ktp_match_start`/`ktp_match_end` forwards); v0.10.188+ also fires `ktp_match_aborted`. An older handler simply never fires it
- KTP AMXX Curl module
- [ktp_discord.inc](https://github.com/afraznein/KTPMatchHandler) - Shared Discord library (for audit notifications)
- `ktp_version_reporter.inc` - Registers this plugin with the fleet-wide `amx_ktp_versions` rcon command (ADMIN_RCON), which reports version and build SHA
- HLTV API service running on data server
- Paired HLTV instance per game server, with `record auto_<friendly>` in its config (the actual recording trigger)
- `hltv-demo-renamer` service on the data server (produces the canonical filenames)

> **Forward signatures are checked at compile time (1.8.0+); names and the enum are not.**
> The build includes KTPMatchHandler's `ktp_matchhandler.inc`, so a re-signatured
> forward fails the compile. A renamed forward, or a reordered `MatchType` enum (still a
> local mirror of KTPMatchHandler's), still fails silently at runtime: demos stop being
> renamed, or get mislabelled. Recompile this plugin after any such change upstream.

## Installation

1. Build with `bash compile.sh`, then copy `compiled/KTPHLTVRecorder.amxx` to
   `addons/ktpamx/plugins/`. (Not `addons/amxmodx/` — this plugin consumes
   KTPMatchHandler forwards and KTPAMXX natives, so it only runs on the KTP stack.)
2. Add to `plugins.ini`: `KTPHLTVRecorder.amxx`
3. Copy `documents/hltv_recorder.ini.example` to `addons/ktpamx/configs/hltv_recorder.ini`
   (the plugin resolves it via `get_configsdir()`; a file anywhere else is never read
   and `.hltvrestart` stays unavailable)
4. Configure your HLTV API settings

## Configuration

```ini
hltv_enabled = 1
hltv_api_url = http://74.91.112.242:8087
hltv_api_key = your-api-key-here
hltv_port = <paired HLTV port>      ; per instance, see the table below
hltv_friendly = <UPPER alias>       ; e.g. NY3
```

| Key | Default | Description |
|-----|---------|-------------|
| `hltv_enabled` | `0` | Gates chat announcements + the match-start health check (1/0). Match-window log lines are emitted regardless |
| `hltv_api_url` | | HLTV API base URL (used by `.hltvrestart` + health check) |
| `hltv_api_key` | | API authentication key (X-Auth-Key header) |
| `hltv_port` | none | Paired HLTV instance port (logged for the renamer). Unset or invalid logs `hltv_port=0` and disables `.hltvrestart` and the health check; it never falls back to 27020, which is Atlanta 1's proxy |
| `hltv_friendly` | | UPPERCASE fleet alias (e.g. `ATL1`) — drives the demo glob and portal URL in chat. Generic fallback if unset |

`hltv_stop_delay` is a legacy field — ignored since v1.7.0, safe to remove from existing configs.

Each game server needs its own config with its paired HLTV port:

| Game Server | Port  | HLTV Port |
|-------------|-------|-----------|
| Atlanta 1   | 27015 | 27020     |
| Atlanta 2   | 27016 | 27021     |
| Atlanta 3   | 27017 | 27022     |

## Demo Naming

HLTV records `auto_<friendly>-<hltv_ts>-<map>.dem` segments continuously (one per source-reconnect). The renamer matches segments to match windows and produces:

`<matchtype>_<match_id>[-<UPPER_FRIENDLY>][_h1|_h2]-<hltv_ts>-<map>.dem`

e.g. `ktp_1777070040-ATL1_h1-2604241856-dod_lennon5_b1.dem`, where the match id is `1777070040-ATL1`. KTPMatchHandler already ends the match id with the short hostname, so the renamer appends the friendly only when the match id does not already end in `-<FRIENDLY>`. Only `h1`/`h2` get a half marker; overtime rounds get none and are told apart by `<hltv_ts>`. Match types are lowercase prefixes: `ktp_`, `scrim_`, `12man_`, `draft_`, `ktpot_`, `draftot_`.

The plugin can't predict `<hltv_ts>` at match start, so chat announces a glob built by the same two rules (`ktp_1777070040-ATL1_h1-*.dem`) plus the portal URL. The 4 AM ET organizer sorts renamed demos into per-friendly portal directories.

## How It Works

1. HLTV instances are always recording — `record auto_<friendly>` in each HLTV config at boot. The plugin never sends record/stop commands
2. On `ktp_match_start`: plugin logs `[KTP HLTV] MATCH_WINDOW_OPEN match_id=... half=... match_type=... map=... hltv_port=... wall_time=... enabled=<0|1>`
3. Still at match start (if `hltv_enabled`): async `/state` health check — success announces the expected demo glob + portal URL in chat; failure prints an explicit warning (API unreachable / HLTV offline / not recording). Warn-only — no recovery is attempted
4. On `ktp_match_end`: plugin logs `MATCH_WINDOW_CLOSE` with the final score and says in chat where to look for the demo. The line says "Match recorded" only when the latest `/state` check of every half answered that HLTV was recording; a restart sent with `.hltvrestart` clears the answer until the next check. Otherwise it says recording was not confirmed. On `ktp_match_aborted` (any close with no result, 1.8.0+) it logs the same line with `reason=` in place of `score=`, and prints nothing. The reason is passed through unread; `include/ktp_matchhandler.inc` lists them
5. The `hltv-demo-renamer` service tails the amxx logs, associates `auto_*` segments with match windows, and renames them to canonical filenames within ~30s of match end

Both `MATCH_WINDOW_*` lines are emitted regardless of `hltv_enabled` — they are the renamer's input contract and their format must stay stable.

## Architecture

```
HLTV cfg (record auto_*) ---------> HLTV Instance (always recording)
Game Server Plugin --amxx log--> hltv-demo-renamer (data server) --rename--> portal
Game Server Plugin --HTTP POST--> HLTV API (8087) --FIFO--> HLTV Instance   (.hltvrestart + /state only)
```

## Building

Requires WSL with KTPAMXX compiler:

```bash
./compile.sh
```

`compile.sh` takes `ktp_matchhandler.inc` from `$KTPMATCHHANDLER_ROOT`, else a sibling
`../KTPMatchHandler` checkout, else the vendored `include/` copy (which is what CI
builds with). It warns when the vendored copy differs from the checkout's; refresh it
when KTPMatchHandler's forwards change.

See [CHANGELOG.md](CHANGELOG.md) for version history.

## License

GPL-3.0 - See [LICENSE](LICENSE)

## Author

**Nein_** ([@afraznein](https://github.com/afraznein))

Part of the [KTP Competitive Infrastructure](https://github.com/afraznein).
