"""Source-contract tests for 1.10.1: a curl request that did not start.

curl_easy_perform returns non-zero when amxxcurl did not start the transfer, and the
completion callback then never fires, so the sender itself must free the handle and
lower g_requestsInFlight. Otherwise init_curl_headers refuses to rebuild the headers
for the rest of the process. The plugin cannot run outside a game server, so these
read the .sma.
"""
from __future__ import annotations

import re

from .conftest import REPO_ROOT

SOURCE = (REPO_ROOT / "KTPHLTVRecorder.sma").read_text(encoding="utf-8")

SENDERS = ("stock bool:send_state_request(", "stock bool:send_hltv_restart(")


def _body(signature: str, source: str = SOURCE) -> str:
    start = source.index(signature)
    end = source.index("\n}\n", start)
    return source[start:end]


def _failure_branch(body: str) -> str:
    match = re.search(r"new ret = [^;]*curl_easy_perform\(", body)
    assert match, "curl_easy_perform's return is not kept"
    branch = re.search(r"if \(ret != 0\) \{(.*?)\n    \}", body[match.end():], re.S)
    assert branch, "the return is not tested against 0"
    return branch.group(1)


def check_senders(source: str) -> None:
    release = _body("stock release_unstarted_request(", source)
    assert "g_requestsInFlight--" in release
    assert "curl_easy_cleanup(curl)" in release
    performs = 0
    for signature in SENDERS:
        body = _body(signature, source)
        performs += body.count("curl_easy_perform(")
        branch = _failure_branch(body)
        assert "release_unstarted_request(curl);" in branch, signature
        assert "return false;" in branch, signature
        assert body.index("g_requestsInFlight++;") < body.index("curl_easy_perform("), signature
    # Every perform in the plugin is inside one of the two senders.
    assert source.count("curl_easy_perform(") == performs


def _after_refused_send(body: str) -> str:
    match = re.search(r"if \(!send_hltv_restart\(id\)\)\s*\n\s*return PLUGIN_HANDLED;", body)
    assert match, "a refused restart request does not return before the cooldown and the embed"
    return body[match.end():]


def check_restart_cooldown(source: str) -> None:
    body = _body("stock handle_hltv_restart(", source)
    assert body.count("g_lastRestartSent = now;") == 1
    assert "g_lastRestartSent = now;" in _after_refused_send(body)


def check_restart_embed(source: str) -> None:
    body = _body("stock handle_hltv_restart(", source)
    assert body.count("ktp_discord_send_embed_audit(") == 1
    assert "ktp_discord_send_embed_audit(" in _after_refused_send(body)


def test_a_request_that_did_not_start_is_released() -> None:
    check_senders(SOURCE)


def test_restart_cooldown_starts_only_for_a_sent_request() -> None:
    check_restart_cooldown(SOURCE)


def test_restart_audit_embed_is_sent_only_for_a_sent_request() -> None:
    check_restart_embed(SOURCE)


def test_restart_not_started_is_logged_as_a_result_line() -> None:
    branch = _failure_branch(_body("stock bool:send_hltv_restart("))
    assert "HLTV restart result=not_started" in branch


def _embed_first(source: str) -> str:
    body = _body("stock handle_hltv_restart(", source)
    start = body.index("    new description[256];")
    end = body.index("\n", body.index("ktp_discord_send_embed_audit(")) + 1
    embed = body[start:end]
    anchor = '    client_print(id, print_chat, "[KTP HLTV] Restarting HLTV'
    moved = body.replace("\n" + embed, "", 1).replace(anchor, embed + "\n" + anchor, 1)
    return source.replace(body, moved, 1)


def test_checks_reject_the_unfixed_shapes() -> None:
    mutations = [
        (check_senders, SOURCE.replace("        release_unstarted_request(curl);\n", "", 1)),
        (check_senders, SOURCE.replace("    g_requestsInFlight--;\n    curl_easy_cleanup(curl);\n}",
                                       "    g_requestsInFlight--;\n}", 1)),
        (check_senders, SOURCE.replace(
            '    new ret = curl_easy_perform(curl, "hltv_restart_callback", data, sizeof(data));',
            '    curl_easy_perform(curl, "hltv_restart_callback", data, sizeof(data));\n    new ret = 0;', 1)),
        (check_restart_cooldown, SOURCE.replace(
            "    if (!send_hltv_restart(id))\n        return PLUGIN_HANDLED;\n    g_lastRestartSent = now;",
            "    g_lastRestartSent = now;\n    send_hltv_restart(id);", 1)),
        # The embed ahead of the request, as it shipped up to 1.10.2.
        (check_restart_embed, _embed_first(SOURCE)),
    ]
    for check, mutated in mutations:
        assert mutated != SOURCE, "mutation did not apply"
        try:
            check(mutated)
        except AssertionError:
            continue
        raise AssertionError(f"{check.__name__} accepted an unfixed shape")
