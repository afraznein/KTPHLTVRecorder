"""The end-of-match line says "Match recorded" only on a confirmed check.

Plays matches through the plugin's own forwards and /state callbacks (see _pawn_sim).
A request stays pending until the test answers it, so a check can also never answer,
or answer after a later one was sent.
"""
from __future__ import annotations

import pytest

from .conftest import REPO_ROOT
from ._pawn_sim import Plugin, pawn_format

SOURCE = (REPO_ROOT / "KTPHLTVRecorder.sma").read_text(encoding="utf-8")
CLAIM = "Match recorded"

RECORDING = (0, 200, '{"process_running": true, "recording": true}')
IDLE = (0, 200, '{"process_running": true, "recording": false}')
OFFLINE = (0, 200, '{"process_running": false, "recording": false}')
REFUSED = (0, 401, '{"error": "unauthorized"}')
UNREACHABLE = (28, 0, "")
NOT_RECORDING = [IDLE, OFFLINE, REFUSED, UNREACHABLE]


class Server:
    def __init__(self, source: str = SOURCE):
        self.chat, self.log, self.pending, self.starts = [], [], [], True
        self.p = Plugin(source, {
            "client_print": lambda _id, _dest, fmt, *a: self.chat.append(pawn_format(fmt, a)),
            "log_amx": lambda fmt, *a: self.log.append(pawn_format(fmt, a)),
            "get_systime": lambda: 1790000000,
            "equal": lambda a, b: a == b,
            "send_state_request": self._send,
            "curl_easy_cleanup": lambda _curl: 0,
            "contain": lambda text, part: text.find(part),
            "status_reply": lambda *_: 0,
            "is_user_connected": lambda _id: 0,
        }, {
            "copy": lambda _dst, _n, src: {0: src},
            "match_type_string": lambda *_: {1: "ktp"},
            "half_string": lambda half, *_: {1: f"h{half}"},
            "build_demo_stem": lambda match_id, kind, *_: {2: f"{kind}_{match_id}"},
            "build_expected_demo_glob": lambda match_id, _t, half, *_: {3: f"ktp_{match_id}_h{half}-*.dem"},
            "build_portal_path": lambda *_: {1: "/demos/ATL1/ktp/"},
            "url_origin": lambda *_: {1: "http://api"},
            "get_user_authid": lambda *_: {1: "ADMIN"},
            "curl_easy_strerror": lambda *_: {1: "error"},
            "curl_easy_getinfo": lambda *_: {2: self.reply[1]},
            "curl_get_response_body": lambda *_: {1: self.reply[2]},
        })
        self.p.g.update(g_hltvEnabled=1, g_hltvApiUrl="http://api", g_hltvPort=27020, g_hltvFriendly="ATL1",
                        g_curlHeaders=1, SList_Empty=0, CURLE_OK=0, CURLINFO_RESPONSE_CODE=0, print_chat=3, MAX_PLAYERS=32)

    def _send(self, callback, data=0, _len=0):
        if self.starts:
            self.pending.append((callback, data))
        return self.starts

    def start(self, match_id="1-ATL1", half=1):
        self.p.call("ktp_match_start", match_id, "dod_anzio", 0, half)

    def answer(self, reply, which=0):
        callback, data = self.pending.pop(which)
        self.reply = reply
        self.p.call(callback, 7, reply[0], data)

    def status(self):
        self.p.call("start_hltv_status", 0, False)

    def end(self, match_id="1-ATL1") -> str:
        before = len(self.chat)
        self.p.call("ktp_match_end", match_id, "dod_anzio", 0, 3, 2)
        assert len(self.chat) == before + 1
        return self.chat[-1]


def test_a_confirmed_match_is_called_recorded():
    s = Server()
    for half in (1, 2):
        s.start(half=half)
        s.answer(RECORDING)
    line = s.end()
    assert CLAIM in line and "ktp_1-ATL1*.dem" in line and "/demos/ATL1/ktp/" in line


@pytest.mark.parametrize("reply", NOT_RECORDING)
def test_a_check_that_found_no_recording_is_not_called_recorded(reply):
    s = Server()
    s.start()
    s.answer(reply)
    line = s.end()
    assert CLAIM not in line and "not confirmed" in line
    assert "ktp_1-ATL1*.dem" in line, "the line still says where a demo would be"


def test_a_check_that_never_answered_is_not_called_recorded():
    s = Server()
    s.start()
    assert CLAIM not in s.end()


def test_the_second_half_check_replaces_the_first():
    s = Server()
    s.start(half=1)
    s.answer(RECORDING)
    s.start(half=2)
    assert CLAIM not in s.end(), "the 2nd half's check has not answered"

    s = Server()
    s.start(half=1)
    s.answer(OFFLINE)
    s.start(half=2)
    s.answer(RECORDING)
    assert CLAIM in s.end()


@pytest.mark.parametrize("skip", ["no_port", "not_started", "no_answer", "disabled"])
def test_nothing_carries_over_from_the_previous_match(skip):
    s = Server()
    s.start("1-ATL1")
    s.answer(RECORDING)
    assert CLAIM in s.end("1-ATL1")
    if skip == "no_port":
        s.p.g["g_hltvPort"] = 0
    elif skip == "not_started":
        s.starts = False
    elif skip == "disabled":
        s.p.g["g_hltvEnabled"] = 0
    s.start("2-ATL1")
    s.p.g["g_hltvEnabled"] = 1
    assert CLAIM not in s.end("2-ATL1")


def test_a_late_reply_from_the_previous_match_is_ignored():
    s = Server()
    s.start("1-ATL1")
    s.end("1-ATL1")
    s.start("2-ATL1")
    said = len(s.chat)
    s.answer(RECORDING, which=0)
    assert len(s.chat) == said, "the old reply must not announce the new match's demo"
    assert "earlier match start ignored" in s.log[-1]
    assert CLAIM not in s.end("2-ATL1")


def test_a_match_whose_start_was_never_seen_is_not_called_recorded():
    s = Server()
    s.start("1-ATL1")
    s.answer(RECORDING)
    assert CLAIM not in s.end("2-ATL1")


def test_replies_out_of_order_leave_the_latest_check_in_charge():
    s = Server()
    s.start()
    s.start()
    s.answer(OFFLINE, which=1)
    s.answer(RECORDING, which=0)
    assert CLAIM not in s.end()


def test_an_admin_status_check_counts_as_the_latest_check():
    s = Server()
    s.start()
    s.answer(RECORDING)
    s.status()
    s.answer(OFFLINE)
    assert CLAIM not in s.end()

    s = Server()
    s.start()
    s.status()
    said = len(s.chat)
    s.answer(RECORDING, which=0)
    assert len(s.chat) == said + 1, "a status check must not silence the match-start announcement"
    s.answer(RECORDING)
    assert CLAIM in s.end()
