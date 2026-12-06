# iPhone Files

![downloads](https://img.shields.io/badge/dynamic/json?url=https%3A%2F%2Fabacus.jasoncameron.dev%2Fget%2Fkolosovtem%2Fiphone-files&query=%24.value&label=downloads&color=2ea44f&cacheSeconds=3600)

<sub>Download counter: the installer anonymously adds 1 to it, no data about you or your Mac is sent.</sub>

[Русский](README.md) · **English** · [Website](https://kolosovtem.github.io/iphone-files/)

A free Mac app: connect your iPhone with a cable and drag files straight into the app folders you see in Files → On My iPhone. Copy files back to the Mac, create folders, rename and delete. No cable? Send with AirDrop from the same window.

> Ad: **[Dobroe Agency](https://dobroe.agency/)** - marketing, websites, SEO and advertising.

## Why

Finder only puts files into the root of an app folder, with no subfolders and no proper browsing. iTunes is gone, and paid tools cost money and want an account.

iPhone Files gives you:

- an iPhone icon in the menu bar; the window opens by itself when an iPhone is connected
- every app folder with file sharing (VLC, Documents, Pages, Numbers and more), with app icons
- drag and drop of files and whole folders from the Mac, with progress and Cancel
- "To Mac" to save files and folders from the iPhone; double-click a file to open it on the Mac
- new folder, rename, delete
- no cable: AirDrop (button, menu item or drag into the window)
- works over Wi-Fi too when "Show this iPhone when on Wi-Fi" is on in Finder
- Russian and English interface (Language menu), launch at login
- updates: the app checks for a new version, shows an "Update available" window and updates in one click

## How it works

iOS lets a computer write only into the folders of apps with file sharing. These are exactly the folders shown in Files → On My iPhone → App name. The app uses the same Apple service as Finder (usbmuxd → lockdown → house_arrest → AFC) with your existing "Trust This Computer" pairing.

- **No jailbreak, no drivers, no admin password.**
- **No third-party libraries.** All iPhone work is one open file, `iphone-helper.py`, on the standard Python from Apple's tools.
- **Nothing goes to the internet.** Files travel only over the cable or your local Wi-Fi.

## Install

One command in Terminal:

```bash
curl -fsSL https://raw.githubusercontent.com/kolosovtem/iphone-files/main/install.sh | bash
```

If a "Command Line Tools" window appears, click Install and run the command again.

Requirements: macOS 13 Ventura or newer, Apple Silicon or Intel. Any iPhone or iPad with a recent iOS.

## Usage

1. Connect the iPhone with a cable and unlock it. If asked "Trust This Computer?", tap Trust.
2. Pick an app on the left, for example VLC or Documents.
3. Drag files into the window. On the iPhone they appear in Files → On My iPhone → VLC.

A crossed-out eye next to an app means its folder is not shown in Files: the files open only inside that app.

## Tested

macOS 27 (Apple Silicon) + iPhone on iOS 27: sending a 5 MB file and folders with Cyrillic names, copying back with byte-for-byte check, rename, delete, app icons, AirDrop. Logic self-test without an iPhone: `python3 tests/mock_afc_test.py` (24 checks).

## Updating

When a new version is out, the app tells you right away: an "Update available" window, a bar in the window and a menu item. Click Update and everything happens in one go: the app downloads and installs the new version and restarts in about a minute. No Terminal needed. You can also run the install command again. Manual check: menu → Check for Updates.

## Uninstall

```bash
curl -fsSL https://raw.githubusercontent.com/kolosovtem/iphone-files/main/uninstall.sh | bash
```

Files on the iPhone itself stay in place.

## Support

[Boosty](https://boosty.to/gambody) · Made by [produmano.kg](https://produmano.kg/)
