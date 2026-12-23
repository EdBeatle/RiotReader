# Riot Reader

A comic reader for iPad that connects to your own Komga server.
Needs iPadOS 17 or later and Komga 1.20 or later.

## Install

Every change to `main` builds a new IPA on GitHub.

1. On the iPad, open this repository in Safari, go to **Releases**, and download `RiotReader.ipa`.
2. In LiveContainer, tap **+** and pick the file.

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
| Tap the middle | Show the controls |
| Double-tap the middle, or pinch | Zoom |
| Arrow keys or space | Turn the page |
| Touch and hold a cover | Download, or mark as read |

Downloads run while the app is open and resume where they stopped.

## Where things are

- `Core/`: Komga connection, page pairing, folders, downloads, progress
- `App/`: screens and the reader
- `project.yml`: app name, version and identifier
