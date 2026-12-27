# Riot Reader

A comic reader for iPad. Reads from your own Komga server, from files on the iPad, and from TorBox or other WebDAV servers.
Needs iPadOS 17 or later. Komga is optional, 1.20 or later.

## Install

Every change to `main` builds a new IPA on GitHub.

1. On the iPad, open this repository in Safari, go to **Releases**, and download `RiotReader.ipa`.
2. In LiveContainer, tap **+** and pick the file.

Or add this repo as a source, to install and update from inside LiveContainer: open its **Sources** tab, add this address and tap **Install**.

```
https://github.com/EdBeatle/RiotReader/releases/download/latest/source.json
```

It works only while this repo is public.

If a build turns red in the **Actions** tab, its summary page lists the errors.

Your server address and login are typed into the app and stay on the iPad. Nothing private is stored here.

## Connect to Komga

- **Komga address:** the Pi's local address, for example `192.168.0.10`. Port 25600 is assumed.
- **Tailscale address:** optional. Used when the first one doesn't answer.
- **API key:** in Komga's web page, open your account, then **API Keys**. Prefer this to your password: LiveContainer apps can read each other's data, and a key can be revoked.

The Folders tab needs a key from an admin account, because Komga hides folder paths from everyone else.

## Reading

| Do this | To |
|---|---|
| Tap the left or right edge, or swipe | Turn the page |
| Tap the middle | Show the controls and page previews; tap a preview or drag the bar to jump |
| Double-tap the middle, or pinch | Zoom |
| Drag two fingers up or down | Darken or brighten the pages, up to your iPad's own brightness |
| The crop button, next to reading options | Save the page, or a panel you drag around, to Photos |
| Arrow keys or space | Turn the page |
| Touch and hold a cover | Download, or mark as read |
| Select, at the top | Tick several comics or series and mark them as read or unread |

**Automatic fit** makes portrait pages fill the width, and wide pages (including two-page spreads) fill the height. When part of a page is off screen, a tap shows the rest before turning. All of this can be changed in Settings.

Downloads run while the app is open and resume where they stopped.

## Komga, Local and Cloud

The switch at the top moves between your Komga libraries, the comics on the iPad, and TorBox or another WebDAV server.

Local comics are grouped into series from their file names: `Bleach 3-in-1 Edition v10 (2015) (Digital).cbr` becomes number 10 of *Bleach 3-in-1 Edition*. Files called just `001` take their folder's name. The menu at the top left can group by folder instead, or show only local files or only Komga downloads; each has its own badge. Use **+** to add comics:

- **A folder** is linked: its comics are read where they are, subfolders included, and nothing is copied or changed.
- **A file** is copied into the app.

Works with CBZ, CBR, CB7, CBT, ZIP, RAR and PDF. Password-protected files and old "solid" RAR4 files can't be opened.

In LiveContainer, if the file picker does nothing after you choose something, turn on **Fix File Picker** in the app's settings there. Avoid the one marked "Legacy": it copies whole folders.

### AniList

The **AniList** folder in the reading list shows your manga list, starting with **Plan to Read**. When you finish a volume or chapter, the app updates your entry there: it moves planned manga to Reading, and finished ones to Completed. It only moves progress forward, and sends it later if you're offline.

- Series are matched to your list by title. For the rest, touch and hold a series and choose **Link to AniList**.
- For a volume, the chapter is sent too if the page names inside the file say it, such as `c021`.
- Deluxe and omnibus editions number their volumes differently, so only their chapters are sent.
- Signing in opens AniList in a small window. It needs a client ID, which is free: the app explains how to make one.
- A manga's page lists official places to read it, such as MANGA Plus, when AniList knows them.

This app isn't affiliated with AniList.

### Storage

**Manage storage**, in the + menu and in Settings, lists every local comic and Komga download with its size. Tick what you're done with and delete it. Deleting a comic from a linked folder deletes the real file, so other apps that use the folder lose it too. What you've read still counts in Stats and TBR.

### Cloud

- **CBZ** files open straight away: only the pages you look at are fetched, and they are kept so they aren't fetched twice. If the server only sends whole files, the comic is downloaded instead.
- **CBR, CB7, CBT and PDF** files are downloaded first, then open by themselves.
- Downloads go to the Local library and continue where they stopped. The app has to stay open.
- For TorBox, sign in with your API key. Browsing comics only reads; adding torrents is separate, see below.
- Scroll mode works best with downloaded comics, because page sizes aren't known in advance.

### Discovery

Follows RSS and Atom feeds. Open it from **Cloud**, **Releases** or the Komga sidebar.

- Add a feed's address, or that of a site that has one. **Manage feeds** renames and removes them, sets how often they're checked, and imports and exports OPML files.
- Search covers the entries saved from all your feeds. Filter by feed, date and unread, and sort by date or feed.
- The newest 1,000 entries of each feed are kept. Entries are recognised by their GUID or Atom ID, or else their address, so they don't repeat and stay read.
- Feeds are checked while the app is open, not in the background.
- An entry with a magnet or a torrent file has **Add to TorBox**, which opens the same importer as everywhere else.

### Torrents

**Torrents**, in Cloud and in Settings, shows what's in your TorBox account and adds to it, once you enter your TorBox API key.

- Paste a magnet or a link to a torrent file, choose a `.torrent` file, or share one from another app. With LiveContainer, share it to LiveContainer and pick Riot Reader there.
- The app reads and checks the torrent, shows what's in it and asks before adding it. It looks in your account first, so nothing is added twice.
- It works with any link that leads straight to a torrent, and has no search of its own. Only add what you're allowed to download.

### Releases

Shows when comics and manga volumes come out, by day. **Everything** lists a whole week; **Tracked** lists only the series you follow. The bell on any release, search result or series you own tracks it, and reminders can arrive at 9:00 on release day.

- **Manga** dates come from [mangarelease.github.io](https://mangarelease.github.io), an open calendar of English editions. No account needed.
- **Comics** come from [Metron](https://metron.cloud), which needs a free account and an API token.
- Dates are for the United States and can change.
- In LiveContainer, reminders may need **Fix Local Notification** turned on in the app's settings there.

### Reading list

Has three folders:

- **My Comics**: anything you add from Komga or Local by touching and holding it.
- **TBR**: a folder for every series tracked in Releases, with each issue or volume, what you've read, what's next and what's coming. Comics you own are recognised by name; if that goes wrong, use **Choose comics** in the series' menu. Anything you read elsewhere can be ticked by hand, and touching and holding an entry marks everything up to it.
- **AniList**: your manga list there; see below.

## What syncs

Page progress and read or unread marks go both ways with Komga. Anything done offline is sent the next time the app connects.

Favorites, the reading list, finish dates, tracked series and everything about local comics stay on the iPad. Deleting the app deletes them.

## Where things are

- `Core/`: Komga connection, page pairing, folders, downloads, progress, shelves
- `App/`: screens and the reader
- `project.yml`: app name, version and identifier
