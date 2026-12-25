#!/usr/bin/env python3
"""Writes the AltStore source from the repository's published ios-v* releases.

usage: gh api --paginate --slurp repos/OWNER/REPO/releases | make_source.py SITE_URL OUTPUT
"""
import json
import pathlib
import plistlib
import re
import sys

ROOT = pathlib.Path(__file__).resolve().parents[1]
BUNDLE_ID = re.search(r"SAKURACORD_BUNDLE_ID: (\S+)", (ROOT / "project.yml").read_text())[1]
MINIMUM_OS = re.search(r'iOS: "([\d.]+)"', (ROOT / "project.yml").read_text())[1]
TAG = re.compile(r"ios-v(\d+\.\d+\.\d+)")


def versions(releases):
    """Newest first, which is how stores decide what the latest version is."""
    found = []
    for release in releases:
        tag = TAG.fullmatch(release["tag_name"])
        ipa = next((a for a in release["assets"] if a["name"].endswith(".ipa")), None)
        if not tag or not ipa or release["draft"] or release["prerelease"]:
            continue
        found.append({
            "version": tag[1],
            "buildVersion": tag[1],
            "date": release["published_at"],
            "localizedDescription": release["body"] or f"SakuraCord {tag[1]}",
            "downloadURL": ipa["browser_download_url"],
            "size": ipa["size"],
            "minOSVersion": MINIMUM_OS,
        })
    return sorted(found, key=lambda v: tuple(map(int, v["version"].split("."))), reverse=True)


def source(site, releases):
    info = plistlib.loads((ROOT / "Info.plist").read_bytes())
    published = versions(releases)
    app = {
        "name": "SakuraCord",
        "bundleIdentifier": BUNDLE_ID,
        "developerName": "domainus",
        "subtitle": "Unofficial iPhone and iPad port",
        "localizedDescription": (
            "A native Discord client: SakuraCord for Mac, compiled for iPhone and iPad.\n\n"
            "This is an unofficial port. It isn't made or supported by the SakuraCord team or by Discord. "
            "It builds on woofbrush's iPad port and is licensed under the GPL-3.0.\n\n"
            "Keep the app extensions when you install: they add screen sharing, the widget and sharing from other apps."
        ),
        "iconURL": f"{site}/icon.png",
        "tintColor": "#F74F9E",
        "category": "social",
        "screenshots": {
            "iphone": [f"{site}/iphone-{n}.jpg" for n in (1, 2, 3)],
            "ipad": [{"imageURL": f"{site}/ipad-1.jpg", "width": 1032, "height": 1376}],
        },
        "versions": published,
        # Stores refuse an app whose permissions differ from these.
        "appPermissions": {
            "entitlements": ["com.apple.security.application-groups"],
            "privacy": {k: v for k, v in info.items() if k.endswith("UsageDescription")},
        },
    }
    if published:  # The older single-version keys, for apps that don't read "versions".
        latest = published[0]
        app |= {
            "version": latest["version"], "versionDate": latest["date"], "size": latest["size"],
            "versionDescription": latest["localizedDescription"], "downloadURL": latest["downloadURL"],
        }
    return {
        "name": "SakuraCord for iPhone and iPad",
        "identifier": f"{BUNDLE_ID}.source",
        "subtitle": "Unofficial iPhone and iPad port",
        "iconURL": f"{site}/icon.png",
        "website": site,
        "sourceURL": f"{site}/apps.json",
        "tintColor": "#F74F9E",
        "apps": [app],
        "news": [],
    }


if __name__ == "__main__":
    pages = json.load(sys.stdin)
    result = source(sys.argv[1].rstrip("/"), [release for page in pages for release in page])
    pathlib.Path(sys.argv[2]).write_text(json.dumps(result, indent=2, ensure_ascii=False) + "\n")
    print(f"{len(result['apps'][0]['versions'])} version(s)")
