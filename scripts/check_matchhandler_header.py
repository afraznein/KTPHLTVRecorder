#!/usr/bin/env python3
"""Fail when the vendored ktp_matchhandler.inc differs from KTPMatchHandler's in
anything but comments and whitespace.

CI compiles against the vendored copy, so a forward signature that changes
upstream would otherwise keep CI green while the handler here silently
mis-binds.

    check_matchhandler_header.py <vendored.inc> <upstream.inc>
"""
import difflib
import re
import sys


def code_lines(text: str) -> list[str]:
    text = text.replace("\r\n", "\n")
    text = re.sub(r"/\*.*?\*/", " ", text, flags=re.S)
    text = re.sub(r"//[^\n]*", "", text)
    lines = (" ".join(line.split()) for line in text.split("\n"))
    return [line for line in lines if line]


def main(argv: list[str]) -> int:
    if len(argv) != 3:
        print(__doc__.strip(), file=sys.stderr)
        return 2
    with open(argv[1], encoding="utf-8") as f:
        vendored = code_lines(f.read())
    with open(argv[2], encoding="utf-8") as f:
        upstream = code_lines(f.read())
    if not upstream:
        print(f"ERROR: {argv[2]} has no code lines; refusing to call that a match.")
        return 1
    if vendored == upstream:
        print(f"OK: vendored ktp_matchhandler.inc matches upstream ({len(upstream)} code lines).")
        return 0
    print("ERROR: include/ktp_matchhandler.inc differs from KTPMatchHandler's in code, not just comments.")
    print("Refresh the vendored copy and check this plugin's forward handlers against it.")
    for line in difflib.unified_diff(vendored, upstream, "vendored", "upstream", lineterm=""):
        print(line)
    return 1


if __name__ == "__main__":
    sys.exit(main(sys.argv))
