#!/usr/bin/env python3
"""Fails when a UI string the compiler extracted has no French in Ballast/Localizable.xcstrings.

Xcode updates the catalogue when it builds in the IDE; xcodebuild doesn't, so run this after `scripts/build.sh`
(or any Debug build into build/) and add what it lists to the catalogue.
"""

import glob
import json
import os
import sys

root = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
objects = glob.glob(
    os.path.join(root, "build/Build/Intermediates.noindex/Ballast.build/*/Ballast.build/Objects-normal/*")
)
if not objects:
    sys.exit("No build found: run scripts/build.sh first.")

# The latest build (Debug and Release leave their own folders).
latest = max(objects, key=os.path.getmtime)
keys = set()
for path in glob.glob(os.path.join(latest, "*.stringsdata")):
    for table, items in json.load(open(path)).get("tables", {}).items():
        if table == "Localizable":
            keys.update(item["key"] for item in items)

catalogue = json.load(open(os.path.join(root, "Ballast/Localizable.xcstrings")))["strings"]
missing = sorted(k for k in keys if "fr" not in catalogue.get(k, {}).get("localizations", {}))
unused = sorted(k for k in catalogue if k not in keys)

for key in missing:
    print(f"missing French: {key!r}")
for key in unused:
    print(f"no longer used: {key!r}")
print(f"{len(keys)} strings, {len(missing)} without French, {len(unused)} unused")
sys.exit(1 if missing else 0)
