#!/usr/bin/env python3
"""Stamp [workspace.package].version in Cargo.toml (and optionally sync Cargo.lock)."""
import argparse
from pathlib import Path
import re
import subprocess
import sys

SEMVER_RE = re.compile(r"^(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)(-beta\.[1-9][0-9]*)?$")


def stamp_cargo_toml(cargo_toml: Path, version: str) -> None:
    if not SEMVER_RE.fullmatch(version):
        raise SystemExit(f"Unsupported version {version!r}; expected X.Y.Z or X.Y.Z-beta.N.")
    text = cargo_toml.read_text(encoding="utf-8")
    pattern = re.compile(r'(?ms)(^\[workspace\.package\]\s*.*?^version\s*=\s*")([^"]+)(")')
    updated, count = pattern.subn(rf"\g<1>{version}\g<3>", text, count=1)
    if count != 1:
        raise SystemExit(f"Could not locate [workspace.package].version in {cargo_toml}")
    cargo_toml.write_text(updated, encoding="utf-8")


def main() -> None:
    parser = argparse.ArgumentParser()
    parser.add_argument("version", help="Release version without leading v, e.g. 0.1.0 or 0.1.0-beta.1")
    parser.add_argument("--cargo-toml", type=Path, default=Path("Cargo.toml"))
    parser.add_argument("--sync-lock", action="store_true", help="Run cargo update --workspace to keep Cargo.lock aligned")
    args = parser.parse_args()
    stamp_cargo_toml(args.cargo_toml, args.version)
    if args.sync_lock:
        subprocess.run(["cargo", "update", "--workspace"], check=True, cwd=args.cargo_toml.parent)
    print(f"Stamped workspace version {args.version} in {args.cargo_toml}")


if __name__ == "__main__":
    main()
