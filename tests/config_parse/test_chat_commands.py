"""What chat can actually reach, and what chat tells players to look for.

AMXX splits a registered command with sscanf("%63s %63s") and keeps two words:
the command and one argument (KTPAMXX amxmodx/CCmd.cpp). A chat line arrives as
`say "<whole line>"`, so the argument is matched against the whole typed line.
A chat registration with a third word can therefore never match. These tests
model that split instead of trusting the registration text.
"""
from __future__ import annotations

import re

from .conftest import REPO_ROOT

SOURCE = (REPO_ROOT / "KTPHLTVRecorder.sma").read_text(encoding="utf-8")
CHAT = ("say", "say_team")


def registrations(source: str) -> list[str]:
    return re.findall(r'register_clcmd\("([^"]*)"', source)


def amxx_split(registered: str) -> tuple[str, str, list[str]]:
    words = registered.split()
    return words[0], words[1] if len(words) > 1 else "", words[2:]


def chat_reachable(source: str) -> set[str]:
    """Typed chat lines that some registration matches, lowercased (stricmp)."""
    out = set()
    for reg in registrations(source):
        cmd, arg, _ = amxx_split(reg)
        if cmd in CHAT and arg:
            out.add(arg.lower())
    return out


def check_no_unreachable_chat_registration(source: str) -> None:
    regs = registrations(source)
    assert regs, "no register_clcmd found"
    for reg in regs:
        cmd, _, dropped = amxx_split(reg)
        if cmd in CHAT:
            assert not dropped, f"{reg!r}: AMXX drops {dropped}, so chat can never match it"


def check_prompted_commands_are_reachable(source: str) -> None:
    prompts = re.findall(r"Type (\S+) within", source)
    assert prompts, "no confirm prompt found"
    reachable = chat_reachable(source)
    for typed in prompts:
        assert typed.lower() in reachable, f"the prompt asks for {typed!r}, which no chat registration matches"


def test_every_chat_registration_is_two_words() -> None:
    check_no_unreachable_chat_registration(SOURCE)


def test_every_command_a_prompt_asks_for_can_be_typed() -> None:
    check_prompted_commands_are_reachable(SOURCE)


def test_restart_and_status_are_reachable_from_chat() -> None:
    reachable = chat_reachable(SOURCE)
    for typed in (".hltvrestart", "/hltvrestart", ".hltvconfirm", "/hltvconfirm", ".hltvstatus", "/hltvstatus"):
        assert typed in reachable, typed


def test_checks_reject_the_two_word_confirm() -> None:
    old = SOURCE.replace('register_clcmd("say .hltvconfirm"', 'register_clcmd("say .hltvrestart confirm"', 1)
    old = old.replace("Type .hltvconfirm within", "Type .hltvrestart confirm within", 1)
    assert old != SOURCE
    for check in (check_no_unreachable_chat_registration, check_prompted_commands_are_reachable):
        try:
            check(old)
        except AssertionError:
            continue
        raise AssertionError(f"{check.__name__} accepted a two-word chat command")


# --- demo names announced in chat (the renamer's two rules) ---

def _body(signature: str, source: str = SOURCE) -> str:
    start = source.index(signature)
    return source[start:source.index("\n}\n", start)]


def check_demo_names(source: str) -> None:
    stem = _body("stock build_demo_stem(", source)
    # The friendly is appended only when the match id does not already end in -<FRIENDLY>.
    assert "equal(matchId[idLen - sufLen], suffix)" in stem
    assert '"%s_%s", typeStr, matchId' in stem
    glob = _body("stock build_expected_demo_glob(", source)
    assert "build_demo_stem(" in glob
    # Only h1/h2 carry a half marker; OT and anything else gets none.
    assert "half != 1 && half != 2" in glob
    no_marker = glob.index("half != 1 && half != 2")
    assert glob.index('"%s-*.dem", stem') > no_marker
    assert "half_string(" not in glob
    end = _body("public ktp_match_end(", source)
    assert "build_demo_stem(matchId, typeStr" in end
    # No announced name may put the friendly after the match id by itself.
    assert not re.search(r'%s_%s-%s_', source), "a chat name appends the friendly unconditionally"


def test_chat_demo_names_follow_the_renamer() -> None:
    check_demo_names(SOURCE)


def test_demo_name_check_rejects_the_old_shapes() -> None:
    mutations = [
        SOURCE.replace("if (half != 1 && half != 2) {", "if (half == 0) {", 1),
        SOURCE.replace(" && !(idLen >= sufLen && equal(matchId[idLen - sufLen], suffix))", "", 1),
        SOURCE.replace('"[KTP] Match recorded — find %s*.dem at https://fastdl.ktpdod.com/demos/%s/%s/',
                       '"[KTP] Match recorded — find %s_%s-%s_*.dem at https://fastdl.ktpdod.com/demos/%s/%s/', 1),
    ]
    for mutated in mutations:
        assert mutated != SOURCE, "mutation did not apply"
        try:
            check_demo_names(mutated)
        except AssertionError:
            continue
        raise AssertionError("check_demo_names accepted an unfixed shape")
