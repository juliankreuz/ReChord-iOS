#!/usr/bin/env python3
"""Generate an AltStore / SideStore compatible JSON source feed for ReChord iOS Preview builds."""

import argparse
import datetime
import hashlib
import json
import os
import plistlib
import zipfile


def sha256_file(path: str) -> str:
    h = hashlib.sha256()
    with open(path, "rb") as f:
        for chunk in iter(lambda: f.read(1024 * 1024), b""):
            h.update(chunk)
    return h.hexdigest()


def read_ipa_info_plist(ipa_path: str) -> dict:
    with zipfile.ZipFile(ipa_path, "r") as zf:
        candidates = [
            name for name in zf.namelist()
            if name.startswith("Payload/") and name.endswith(".app/Info.plist") and name.count("/") == 2
        ]
        if len(candidates) != 1:
            raise RuntimeError(f"Expected 1 app Info.plist in {ipa_path}, found {candidates}")
        with zf.open(candidates[0]) as fp:
            return plistlib.load(fp)


def main() -> None:
    parser = argparse.ArgumentParser(description="Generate AltStore/SideStore source JSON for ReChord iOS.")
    parser.add_argument("--ipa", required=True, help="Path to built .ipa file")
    parser.add_argument("--repo", required=True, help="GitHub owner/repo slug (e.g. juliankreuz/ReChord-iOS)")
    parser.add_argument("--tag", default="ios-preview", help="GitHub release tag hosting the IPA")
    parser.add_argument("--branch", default="ios-develop", help="Branch hosting the raw app icon PNG")
    parser.add_argument("--sha", default="", help="Short commit SHA for version notes")
    parser.add_argument("--notes", default="", help="Plain-text release notes / changelog")
    parser.add_argument("--output", required=True, help="Output JSON file path")
    args = parser.parse_args()

    info = read_ipa_info_plist(args.ipa)
    bundle_id = info["CFBundleIdentifier"]
    display_name = info.get("CFBundleDisplayName") or info.get("CFBundleName") or "ReChord Preview"
    marketing_version = info.get("CFBundleShortVersionString", "1.32.3")
    build_version = str(info.get("CFBundleVersion", "1"))
    min_os = info.get("MinimumOSVersion", "18.0")
    ipa_name = os.path.basename(args.ipa)
    ipa_size = os.path.getsize(args.ipa)
    ipa_sha256 = sha256_file(args.ipa)
    now_iso = datetime.datetime.now(datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")

    download_url = f"https://github.com/{args.repo}/releases/download/{args.tag}/{ipa_name}"
    icon_rel = (
        "ios/App/Assets.xcassets/AppIconPreview.appiconset/AppIconPreview.png"
        if bundle_id == "com.rechord.preview"
        else "ios/App/Assets.xcassets/AppIcon.appiconset/AppIcon.png"
    )
    icon_url = f"https://raw.githubusercontent.com/{args.repo}/{args.branch}/{icon_rel}"
    repo_url = f"https://github.com/{args.repo}"

    notes = args.notes.strip()
    if not notes:
        sha_part = f" ({args.sha})" if args.sha else ""
        notes = f"Automated preview build from {args.branch}{sha_part}."

    source = {
        "name": "ReChord iOS Preview",
        "subtitle": "Preview builds from ios-develop for SideStore & AltStore",
        "description": "Automated unsigned preview builds of ReChord for iOS. Installs side-by-side with ReChord stable using a separate bundle ID and isolated storage.",
        "iconURL": icon_url,
        "website": repo_url,
        "tintColor": "#1C1C1E",
        "featuredApps": [bundle_id],
        "apps": [
            {
                "name": display_name,
                "bundleIdentifier": bundle_id,
                "developerName": "ReChord Contributors",
                "subtitle": "Preview build (ios-develop)",
                "localizedDescription": (
                    "Preview channel for ReChord iOS — hi-res local & online music player with "
                    "Liquid Glass UI, 5 Now Playing skins, and C++17 real-time DSP. "
                    "Installs side-by-side with stable ReChord."
                ),
                "iconURL": icon_url,
                "tintColor": "#1C1C1E",
                "category": "music",
                "versions": [
                    {
                        "version": marketing_version,
                        "buildVersion": build_version,
                        "date": now_iso,
                        "localizedDescription": notes,
                        "downloadURL": download_url,
                        "size": ipa_size,
                        "sha256": ipa_sha256,
                        "minOSVersion": min_os,
                    }
                ],
                "appPermissions": {
                    "entitlements": [],
                    "privacy": {
                        "NSLocalNetworkUsageDescription": info.get("NSLocalNetworkUsageDescription", ""),
                    },
                },
            }
        ],
        "news": [],
    }

    os.makedirs(os.path.dirname(os.path.abspath(args.output)), exist_ok=True)
    with open(args.output, "w", encoding="utf-8") as f:
        json.dump(source, f, indent=2)
        f.write("\n")

    print(
        f"Generated {args.output} "
        f"(bundleId={bundle_id}, version={marketing_version}, build={build_version}, size={ipa_size})"
    )


if __name__ == "__main__":
    main()
