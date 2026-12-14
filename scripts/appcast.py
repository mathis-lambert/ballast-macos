#!/usr/bin/env python3
"""Sparkle appcast for Ballast for Mac: one feed, three channels.

  entry   writes the appcast entry of one update archive (scripts/distribute.sh, attached to its release)
  build   rebuilds the whole feed from the GitHub releases that carry an entry (release.yml), unsigned:
          sign it afterwards with Sparkle's `sign_update --ed-key-file <key> appcast.xml`

Stable items have no <sparkle:channel>, so every installation sees them; beta and nightly items carry their channel
and only reach the apps that allow it (AppUpdater.allowedChannels). The feed is rebuilt from scratch each time, so a
skipped or failed run is repaired by the next one.
"""

import argparse
import email.utils
import json
import os
import subprocess
import sys
from datetime import datetime
from xml.sax.saxutils import escape, quoteattr

CHANNELS = ("stable", "beta", "nightly")
ENTRY_SUFFIX = ".appcast.json"
FEED_TAG = "appcast"


def entry(args):
    data = {
        "channel": args.channel,
        "version": args.version,
        "shortVersion": args.short_version,
        "minimumSystemVersion": args.minimum_system_version,
        "archive": os.path.basename(args.archive),
        "length": os.path.getsize(args.archive),
        "edSignature": args.ed_signature,
        "commit": args.commit,
    }
    if args.channel not in CHANNELS or not args.version.isdigit() or not args.ed_signature:
        sys.exit(f"Invalid entry: {data}")
    with open(args.output, "w") as file:
        json.dump(data, file, indent=2)
        file.write("\n")


def gh(*args, binary=False):
    output = subprocess.run(["gh", *args], check=True, capture_output=True).stdout
    return output if binary else json.loads(output)


def releases(repo):
    pages = gh("api", "--paginate", "--slurp", f"repos/{repo}/releases?per_page=100")
    return [release for page in pages for release in page]


def items(repo, keep):
    found = []
    for release in releases(repo):
        if release["draft"] or release["tag_name"] == FEED_TAG:
            continue
        assets = {asset["name"]: asset for asset in release["assets"]}
        entries = [asset for name, asset in assets.items() if name.endswith(ENTRY_SUFFIX)]
        if len(entries) != 1:
            continue
        raw = gh(
            "api", "-H", "Accept: application/octet-stream", f"repos/{repo}/releases/assets/{entries[0]['id']}",
            binary=True,
        )
        data = json.loads(raw)
        archive = assets.get(data["archive"])
        if data["channel"] not in CHANNELS or archive is None or archive["size"] != data["length"]:
            print(f"Skipping {release['tag_name']}: entry and archive disagree.", file=sys.stderr)
            continue
        found.append((data, archive["browser_download_url"], release))
    selected = []
    for channel in CHANNELS:
        ours = sorted((item for item in found if item[0]["channel"] == channel), key=lambda i: -int(i[0]["version"]))
        selected += ours[: keep[channel]]
    return sorted(selected, key=lambda i: -int(i[0]["version"]))


def render(repo, selected):
    lines = [
        '<?xml version="1.0" encoding="utf-8"?>',
        '<rss version="2.0" xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle">',
        "  <channel>",
        "    <title>Ballast for Mac</title>",
        f"    <link>{escape(f'https://github.com/{repo}/releases')}</link>",
        "    <language>en</language>",
    ]
    for data, url, release in selected:
        published = datetime.fromisoformat(release["published_at"].replace("Z", "+00:00"))
        notes = (release.get("body") or "").strip() or f"Ballast for Mac {data['shortVersion']}."
        description = f'<pre style="white-space: pre-wrap; font: inherit">{escape(notes)}</pre>'
        lines += [
            "    <item>",
            f"      <title>{escape(data['shortVersion'])}</title>",
            f"      <pubDate>{email.utils.format_datetime(published)}</pubDate>",
            f"      <sparkle:version>{escape(data['version'])}</sparkle:version>",
            f"      <sparkle:shortVersionString>{escape(data['shortVersion'])}</sparkle:shortVersionString>",
            f"      <sparkle:minimumSystemVersion>{escape(data['minimumSystemVersion'])}</sparkle:minimumSystemVersion>",
        ]
        if data["channel"] != "stable":
            lines.append(f"      <sparkle:channel>{data['channel']}</sparkle:channel>")
        lines += [
            f"      <sparkle:fullReleaseNotesLink>{escape(release['html_url'])}</sparkle:fullReleaseNotesLink>",
            f"      <description><![CDATA[{description.replace(']]>', ']]&gt;')}]]></description>",
            f"      <enclosure url={quoteattr(url)} length=\"{int(data['length'])}\" type=\"application/octet-stream\""
            f" sparkle:edSignature={quoteattr(data['edSignature'])}/>",
            "    </item>",
        ]
    lines += ["  </channel>", "</rss>", ""]
    return "\n".join(lines)


def build(args):
    keep = {"stable": args.keep_stable, "beta": args.keep_beta, "nightly": args.keep_nightly}
    selected = items(args.repo, keep)
    if not selected:
        sys.exit(f"No release of {args.repo} carries an appcast entry.")
    with open(args.output, "w") as file:
        file.write(render(args.repo, selected))
    for data, _, release in selected:
        print(f"{data['channel']:8} {data['version']:>6} {data['shortVersion']} ({release['tag_name']})")


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    commands = parser.add_subparsers(dest="command", required=True)
    one = commands.add_parser("entry")
    one.add_argument("--output", required=True)
    one.add_argument("--channel", required=True, choices=CHANNELS)
    one.add_argument("--version", required=True, help="build number (CFBundleVersion)")
    one.add_argument("--short-version", required=True)
    one.add_argument("--minimum-system-version", required=True)
    one.add_argument("--archive", required=True)
    one.add_argument("--ed-signature", required=True)
    one.add_argument("--commit", required=True)
    one.set_defaults(run=entry)
    feed = commands.add_parser("build")
    feed.add_argument("--repo", required=True, help="owner/name of the repository holding the releases")
    feed.add_argument("--output", required=True)
    feed.add_argument("--keep-stable", type=int, default=5)
    feed.add_argument("--keep-beta", type=int, default=3)
    feed.add_argument("--keep-nightly", type=int, default=1)
    feed.set_defaults(run=build)
    args = parser.parse_args()
    args.run(args)


if __name__ == "__main__":
    main()
