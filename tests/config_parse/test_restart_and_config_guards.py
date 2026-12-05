"""Source-contract tests for the 1.9.0 restart guard and config handling.

The plugin cannot run outside a game server, so these read the .sma and pin
the shape of each guard: an unconfigured port is 0, never ATL1's 27020;
an unconfigured API never claims "recording"; a restart during a match needs
a confirm; every restart logs one result line.
"""
from __future__ import annotations

import re

from .conftest import REPO_ROOT

SOURCE = (REPO_ROOT / "KTPHLTVRecorder.sma").read_text(encoding="utf-8")


def _body(signature: str) -> str:
    start = SOURCE.index(signature)
    end = SOURCE.index("\n}\n", start)
    return SOURCE[start:end]


def _define(name: str) -> int:
    m = re.search(rf"^#define {name}\s+(\d+)", SOURCE, re.M)
    assert m, f"no #define {name}"
    return int(m.group(1))


def test_port_defaults_to_not_configured() -> None:
    assert re.search(r"^new g_hltvPort = 0;", SOURCE, re.M)


def test_invalid_port_never_falls_back_to_27020() -> None:
    body = _body("stock load_config()")
    assert "27020" not in body
    assert "g_hltvPort = 0;" in body


def test_load_config_resets_before_reading() -> None:
    body = _body("stock load_config()")
    first_open = body.index("fopen(")
    for reset in ("g_hltvEnabled = 0;", "g_hltvApiUrl[0] = EOS;", "g_hltvApiKey[0] = EOS;",
                  "g_hltvPort = 0;", "g_hltvFriendly[0] = EOS;"):
        assert body.index(reset) < first_open, reset


def test_headers_rebuild_only_with_nothing_in_flight() -> None:
    body = _body("stock init_curl_headers()")
    assert body.index("g_requestsInFlight > 0") < body.index("curl_slist_free_all(")
    for cb in ("public hltv_health_check_callback(", "public hltv_restart_callback(",
               "public hltv_status_callback("):
        assert "g_requestsInFlight--" in _body(cb), cb
    # One increment per sender: the shared /state request and the restart.
    assert SOURCE.count("g_requestsInFlight++;") == 2


def test_unconfigured_health_check_promises_nothing() -> None:
    body = _body("stock request_hltv_health_check()")
    guard = body[: body.index("return;")]
    assert "g_hltvPort == 0" in guard and "SList_Empty" in guard
    assert "recording status not checked" in guard
    assert "recording: %s" not in body


def test_state_timeout_covers_the_api_worst_case() -> None:
    assert _define("STATE_TIMEOUT") >= 10
    assert "CURLOPT_TIMEOUT, STATE_TIMEOUT" in _body("stock bool:send_state_request(")


def test_half_string_marks_unexpected_halves() -> None:
    body = _body("stock half_string(")
    assert "half == 1 || half == 2" in body
    assert "half >= 101" in body
    assert '"unknown%d"' in body


def test_restart_refuses_without_port_or_key() -> None:
    body = _body("stock handle_hltv_restart(")
    send = body.index("send_hltv_restart(id)")
    assert body.index("g_hltvPort == 0") < send
    assert body.index("g_curlHeaders == SList_Empty") < send
    assert "hltv_api_key not configured" in body


def test_restart_during_match_needs_a_timely_confirm() -> None:
    assert _define("RESTART_CONFIRM_WINDOW") == 10
    body = _body("stock handle_hltv_restart(")
    send = body.index("send_hltv_restart(id)")
    assert body.index("ktp_is_match_active()") < send
    assert "confirmed && equal(g_confirmAuth, adminAuth) && now <= g_confirmExpires" in body
    assert body.index("g_confirmExpires = now + RESTART_CONFIRM_WINDOW") < send


def test_restart_has_a_cooldown() -> None:
    assert _define("RESTART_COOLDOWN") == 30
    body = _body("stock handle_hltv_restart(")
    assert body.index("now - g_lastRestartSent < RESTART_COOLDOWN") < body.index("send_hltv_restart(id)")


def test_confirm_is_one_word_for_every_chat_prefix() -> None:
    for prefix in ("say .", "say_team .", "say /", "say_team /"):
        assert f'register_clcmd("{prefix}hltvconfirm", "cmd_hltv_restart_confirm");' in SOURCE


def test_confirm_with_nothing_pending_sends_nothing() -> None:
    body = _body("public cmd_hltv_restart_confirm(")
    guard = body.index("!equal(g_confirmAuth, auth) || get_systime() > g_confirmExpires")
    refuse = body.index("return PLUGIN_HANDLED;", guard)
    assert guard < refuse < body.rindex("handle_hltv_restart(id, true)")


def test_match_active_native_is_optional() -> None:
    assert "set_native_filter(\"native_filter_optional\")" in SOURCE
    assert 'equal(name, "ktp_is_match_active") ? PLUGIN_HANDLED : PLUGIN_CONTINUE' in SOURCE


def test_every_restart_logs_one_result_line() -> None:
    body = _body("public hltv_restart_callback(")
    results = re.findall(r'"\[KTP HLTV\] HLTV restart result=', body)
    assert len(results) == 2  # curl error branch, HTTP branch
    assert "ktp_discord_send_embed" not in body
