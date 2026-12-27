"""Writes source.json, which lets LiveContainer install and update the app."""
import datetime, json, os, plistlib, sys

app, ipa, output = sys.argv[1:4]
with open(os.path.join(app, "Info.plist"), "rb") as file:
    info = plistlib.load(file)
with open(os.path.join(os.path.dirname(__file__), "whats-new.txt"), encoding="utf-8") as file:
    news = file.read().strip()

repo = os.environ["GITHUB_REPOSITORY"]
site = f"https://github.com/{repo}"
icon = f"https://raw.githubusercontent.com/{repo}/main/App/Assets.xcassets/AppIcon.appiconset/icon.png"
version = info["CFBundleShortVersionString"]
date = datetime.datetime.now(datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")
download = f"{site}/releases/download/latest/RiotReader.ipa"
size = os.path.getsize(ipa)

source = {
    "name": "Riot Reader",
    "identifier": "com.riotreader.source",
    "subtitle": "A comic and manga reader for iPad",
    "iconURL": icon,
    "website": site,
    "tintColor": "#A78BFA",
    "apps": [{
        "name": "Riot Reader",
        "bundleIdentifier": info["CFBundleIdentifier"],
        "developerName": repo.split("/")[0],
        "subtitle": "Comics and manga from Komga, your iPad and the cloud",
        "localizedDescription": "Reads comics and manga from Komga, the iPad and WebDAV, tracks releases and keeps AniList up to date.",
        "iconURL": icon,
        "tintColor": "#A78BFA",
        # The first four are for older versions of the format.
        "version": version,
        "versionDate": date,
        "versionDescription": news,
        "downloadURL": download,
        "size": size,
        "versions": [{
            "version": version,
            "date": date,
            "localizedDescription": news,
            "downloadURL": download,
            "size": size,
            "minOSVersion": info["MinimumOSVersion"],
        }],
    }],
}
with open(output, "w", encoding="utf-8") as file:
    json.dump(source, file, indent=2, ensure_ascii=False)
