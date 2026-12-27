"""Source-contract tests for 1.10.0: .hltvstatus, explicit TLS, CONFIG_LOAD.

The plugin cannot run outside a game server, so these read the .sma: the
status command is admin-only and refuses an unconfigured API before sending,
it uses the same /state request as the match-start check, it re-checks the
requester's authid across the curl callback, every curl handle states its TLS
verification, and the key never reaches a log line.
"""
from __future__ import annotations

import re

from .conftest import REPO_ROOT

SOURCE = (REPO_ROOT / "KTPHLTVRecorder.sma").read_text(encoding="utf-8")


def _body(signature: str) -> str:
    start = SOURCE.index(signature)
    end = SOURCE.index("\n}\n", start)
    return SOURCE[start:end]


def test_status_is_registered_for_chat_and_console() -> None:
    for prefix in ("say .", "say_team .", "say /", "say_team /"):
        assert f'register_clcmd("{prefix}hltvstatus", "cmd_hltv_status");' in SOURCE
    assert re.search(r'register_concmd\("amx_hltvstatus", "cmd_hltv_status_console", ADMIN_HLTVSTATUS,', SOURCE)
    assert re.search(r"^#define ADMIN_HLTVSTATUS\s+ADMIN_RCON$", SOURCE, re.M)


def test_status_checks_access_before_doing_anything() -> None:
    chat = _body("public cmd_hltv_status(id)")
    assert chat.index("get_user_flags(id) & ADMIN_HLTVSTATUS") < chat.index("start_hltv_status(")
    console = _body("public cmd_hltv_status_console(")
    assert console.index("cmd_access(id, level, cid, 1)") < console.index("start_hltv_status(")


def test_status_refuses_unconfigured_api_before_sending() -> None:
    body = _body("stock start_hltv_status(")
    guard = body[: body.index("send_state_request(")]
    for cond in ("!g_hltvApiUrl[0]", "g_hltvPort == 0", "g_curlHeaders == SList_Empty"):
        assert cond in guard, cond
    assert "result=not_configured" in guard


def test_status_and_match_start_share_one_request() -> None:
    assert 'send_state_request("hltv_health_check_callback", data, sizeof(data))' in _body("stock request_hltv_health_check()")
    assert 'send_state_request("hltv_status_callback", data, sizeof(data))' in _body("stock start_hltv_status(")
    assert SOURCE.count('"%s/hltv/%d/state"') == 1


def test_status_logs_one_result_line_with_curl_and_http() -> None:
    body = _body("public hltv_status_callback(")
    lines = re.findall(r'log_amx\("\[KTP HLTV\] HLTV status result=%s[^"]*"', body)
    assert len(lines) == 1
    assert "curl=%d http=%d" in lines[0]
    # Logged before the identity check, so a requester who left still leaves a record.
    assert body.index("HLTV status result=") < body.index("is_user_connected(id)")


def test_status_reply_rechecks_requester_identity() -> None:
    body = _body("public hltv_status_callback(")
    assert "equal(authid, data[3])" in body
    assert body.index("equal(authid, data[3])") < body.index("status_reply(")


def test_every_curl_handle_states_tls_verification() -> None:
    helper = _body("stock ktp_curl_tls(")
    assert "CURLOPT_SSL_VERIFYPEER, 1" in helper
    assert "CURLOPT_SSL_VERIFYHOST, 2" in helper
    inits = [m.start() for m in re.finditer(r"curl_easy_init\(\)", SOURCE)]
    assert inits, "no curl_easy_init in source"
    for pos in inits:
        perform = SOURCE.index("curl_easy_perform(", pos)
        assert "ktp_curl_tls(curl);" in SOURCE[pos:perform], f"handle at offset {pos} skips ktp_curl_tls"
    # Nothing else sets verification, so the helper is the only statement of it.
    assert SOURCE.count("CURLOPT_SSL_VERIFYPEER") == 1
    assert SOURCE.count("CURLOPT_SSL_VERIFYHOST") == 1


def test_match_start_check_logs_http_status_of_a_refusal() -> None:
    body = _body("public hltv_health_check_callback(")
    assert re.search(r'/state refused at match start \(port %d, code=%d, http=%d\)', body)
    assert "HLTV API refused the request (HTTP %d)" in body


def test_config_load_logs_origin_and_never_the_key() -> None:
    assert "log_config_if_changed();" in _body("stock load_config()")
    body = _body("stock log_config_if_changed()")
    assert "CONFIG_LOAD" in body
    assert "url_origin(g_hltvApiUrl" in body
    assert "equal(line, g_lastConfigLine)" in body
    assert 'g_hltvApiKey[0] ? "set" : "unset"' in body
    # The key itself is only ever tested for emptiness, never formatted.
    assert re.search(r"g_hltvApiKey(?!\[0\])", body) is None


def test_url_origin_drops_userinfo_and_path() -> None:
    body = _body("stock url_origin(")
    assert "'@'" in body and "'/'" in body
