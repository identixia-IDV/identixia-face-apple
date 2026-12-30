"""Restore macOS framework symlinks dropped by a zip extract.

    python3 scripts/repair_macos_framework.py path/to/IdentixiaFaceSDK.xcframework
"""
from __future__ import annotations

import os
import sys
from pathlib import Path

NAME = "IdentixiaFaceSDK"


def repair(framework: Path) -> bool:
    version = framework / "Versions/A"
    if not (version / NAME).is_file():
        return False
    current = framework / "Versions/Current"
    if not current.exists():
        os.symlink("A", current)
    changed = False
    for link in (NAME, "Headers", "Modules", "Resources"):
        target = framework / link
        if target.exists() or target.is_symlink():
            continue
        os.symlink(f"Versions/Current/{link}", target)
        changed = True
    return changed


def main() -> None:
    root = Path(sys.argv[1])
    repaired = 0
    for framework in root.rglob(f"{NAME}.framework"):
        if "macos" in str(framework):
            repaired += int(repair(framework))
    print(f"repaired {repaired} macOS framework(s)")


if __name__ == "__main__":
    main()
