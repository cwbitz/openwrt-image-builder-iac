#!/usr/bin/env python3
"""Verify that a built firmware manifest contains the required packages.

The ImageBuilder writes a ``.manifest`` next to every image; each line names one
installed package. This helper checks the router prerequisite list against the
manifest of a finished build, so a missing package fails the build instead of
being discovered on the device at the first deploy.

Usage: check_image_manifest.py --manifest <file> [--requirements pkg,pkg,...]
"""
from __future__ import annotations

import argparse
import sys


def package_names(text: str) -> set[str]:
    names: set[str] = set()
    for line in text.splitlines():
        fields = line.split()
        if fields:
            names.add(fields[0])
    return names


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--manifest", required=True, help="built image .manifest file")
    parser.add_argument(
        "--requirements",
        default="",
        help="comma-separated package names the image must contain",
    )
    args = parser.parse_args(argv)

    required = [name.strip() for name in args.requirements.split(",") if name.strip()]
    try:
        with open(args.manifest, encoding="utf-8") as handle:
            installed = package_names(handle.read())
    except OSError as error:
        print(f"ERROR: cannot read the image manifest {args.manifest}: {error}", file=sys.stderr)
        return 1

    missing = [name for name in required if name not in installed]
    if missing:
        print(
            "ERROR: the built image is missing required packages: " + ", ".join(missing),
            file=sys.stderr,
        )
        return 1

    print(f"check_image_manifest: OK ({len(required)} required packages present)")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
