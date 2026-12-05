"""Schema validation for `documents/hltv_recorder.ini.example`.

The plugin loads this format at runtime; missing or mistyped keys break
recording silently. KTPInfrastructure has a parallel test against the
deployed `config/online/hltv_recorder.ini`, but the in-repo template
needs its own guard so a refactor that renames a key (or adds one
without updating the template) is caught at the source.
"""
from __future__ import annotations

from pathlib import Path

import pytest

from .conftest import REPO_ROOT

CONFIG_PATH = REPO_ROOT / "documents" / "hltv_recorder.ini.example"

REQUIRED_KEYS = {"hltv_enabled", "hltv_api_url", "hltv_api_key", "hltv_port"}

def _parse_kv(path: Path) -> dict[str, str]:
    """Flat key=value parser. Comments are `;`. Lowercases keys."""
    out: dict[str, str] = {}
    for lineno, raw in enumerate(path.read_text(encoding="utf-8").splitlines(), 1):
        line = raw.split(";", 1)[0].strip()
        if not line:
            continue
        if "=" not in line:
            raise ValueError(f"{path.name}:{lineno}: expected key=value, got {line!r}")
        k, _, v = line.partition("=")
        k = k.strip().lower()
        v = v.strip()
        if v.startswith('"') and v.endswith('"'):
            v = v[1:-1]
        if k in out:
            raise ValueError(f"{path.name}:{lineno}: duplicate key {k!r}")
        out[k] = v
    return out


@pytest.fixture(scope="module")
def cfg() -> dict[str, str]:
    if not CONFIG_PATH.exists():
        pytest.skip(f"{CONFIG_PATH} not present")
    return _parse_kv(CONFIG_PATH)


def test_template_parses(cfg):
    assert cfg, f"{CONFIG_PATH.name}: produced no key/value pairs"


def test_required_keys_present(cfg):
    missing = REQUIRED_KEYS - set(cfg.keys())
    assert not missing, (
        f"{CONFIG_PATH.name}: missing required keys: {sorted(missing)}"
    )


def test_hltv_enabled_is_zero_or_one(cfg):
    val = cfg.get("hltv_enabled", "")
    assert val in {"0", "1"}, (
        f"{CONFIG_PATH.name}: hltv_enabled={val!r} should be '0' or '1'"
    )


def check_no_copyable_pairing(cfg: dict[str, str]) -> None:
    """The template must not carry a working port/alias pair.

    A copy left unedited would otherwise be a valid, quiet config aimed at one
    real proxy. The plugin reads the port with str_to_num and treats anything
    outside 1024..65535 as not configured, so a non-numeric placeholder fails loud.
    """
    raw = cfg.get("hltv_port", "")
    assert raw, f"{CONFIG_PATH.name}: hltv_port must be present as a placeholder"
    assert not raw.isdigit(), (
        f"{CONFIG_PATH.name}: hltv_port={raw!r} is a real port; ship a placeholder the plugin rejects"
    )
    assert "hltv_friendly" not in cfg, (
        f"{CONFIG_PATH.name}: hltv_friendly={cfg['hltv_friendly']!r} is set; ship it commented out"
    )


def test_template_ships_no_working_port_or_alias(cfg):
    check_no_copyable_pairing(cfg)


def test_pairing_check_rejects_the_old_template():
    for old in ({"hltv_port": "27020"},
                {"hltv_port": "__SET_ME__", "hltv_friendly": "ATL1"}):
        with pytest.raises(AssertionError):
            check_no_copyable_pairing(old)


def test_hltv_api_url_shape_when_set(cfg):
    """If hltv_api_url has a value, it must look like an HTTP(S) URL.
    Template ships pre-filled with the production data-server URL."""
    url = cfg.get("hltv_api_url", "")
    if url:
        assert url.startswith(("http://", "https://")), (
            f"{CONFIG_PATH.name}: hltv_api_url={url!r} should start http:// or https://"
        )
