# QDrop

A small Mac menu bar app for sending things with **AirDrop**: files, folders, links, images, text and screenshots, to any Mac, iPhone or iPad nearby.

QDrop doesn't replace AirDrop; it gets you to it faster. Instead of finding the Share button in each app, you drop or pick what to send from the menu bar, and macOS shows its usual AirDrop window with everyone nearby. Click who should get it.

## What QDrop does

- **Drop on the QDrop icon:** the QDrop icon in the menu bar is a water drop shaped like a Q. Drag files, folders, an image or a link onto it to send them.
- **Clipboard:** sends whatever you last copied: files, a link, an image or text. The menu shows what's on the clipboard, so you know what you're sending.
- **Finder Selection:** sends the files and folders selected in Finder.
- **Files…:** pick files or folders to send from a standard Open window.
- **Screenshot of an Area… / Screenshot of a Window…:** take a screenshot and send it straight away. Press Esc to cancel.
- **Open at Login:** keeps QDrop in the menu bar after a restart.

### The Shelf: collect first, send together

Turn on **Collect on Shelf Instead of Sending**, and everything you drop on the icon or choose from the menu goes onto the **Shelf**, a small floating window, instead of straight to AirDrop. Gather a file from here, a link from there and a screenshot or two, then click **Send** to AirDrop them all in one go. (With collecting off, hold **Option** while dropping on the icon to put something on the Shelf.)

You can also drop things straight onto the Shelf window. Select items and press Delete (or click **Remove**) to take them off. The Shelf is kept when you quit QDrop or restart the Mac. If you cancel the AirDrop window, the items go back on the Shelf.

### Photos: smaller and more private

The **Photos** menu changes photos on their way out. Your originals are never touched; QDrop sends a changed copy.

- **Size:** Original, or Large (3072 pixels), Medium (2048) or Small (1024) on the longest side. Photos that are already smaller are left at their size.
- **Convert HEIC to JPEG:** iPhone photos (HEIC) are sent as JPEG, which every computer and website can open.
- **Remove Location and Camera Info:** strips where the photo was taken, the camera or phone model, and the other details stored in the photo.

These apply to photos sent on their own, not to photos inside a folder you send.

### Keyboard shortcuts

These work from any app, with QDrop running in the background:

| Shortcut | Does |
|---|---|
| ⌃⌥⇧V | AirDrop the clipboard |
| ⌃⌥⇧F | AirDrop the Finder selection |
| ⌃⌥⇧4 | Screenshot of an area, then AirDrop it |
| ⌃⌥⇧W | Screenshot of a window, then AirDrop it |
| ⌃⌥⇧S | Show the Shelf |

(⌃ is Control, ⌥ Option, ⇧ Shift.) With collecting on, the first four add to the Shelf instead. Turn them all off with **Keyboard Shortcuts** in the menu.

### Good to know

- macOS always asks who to send to. Apps can't send to a person by name without the AirDrop window, so QDrop can't skip that click.
- You can send to several people: after one send finishes, click another person in the same AirDrop window.
- AirDrop from a Mac doesn't send plain text by itself, so QDrop sends text as a file named `Text.txt`.
- Screenshots and copied images are kept only while they're on the Shelf; QDrop deletes them two minutes after they're sent.

## Requirements

- A Mac with **Apple silicon** (M1 or newer) running **macOS 13 Ventura or later**.
- Wi-Fi and Bluetooth turned on, on both the sending and receiving device.

## Install

**Download:** get `QDrop-<version>.dmg` from the [Releases page](https://github.com/spurious-cox/qdrop/releases), open it, and drag QDrop to Applications. The app is signed and notarized by Apple, so it opens without warnings.

**Homebrew:**

```bash
brew install --cask spurious-cox/tap/qdrop
```

Its icon, a water drop shaped like a Q, appears at the top right of the screen; QDrop has no Dock icon or window. Click the icon for the menu, or drop things on it to send them. Choose **Open at Login** to keep it there.

To give a copy to another Mac nearby, drop the downloaded DMG on the QDrop icon and pick that Mac.

### First use of Finder Selection

The first time you choose **Finder Selection**, macOS asks whether QDrop may control Finder. Click **Allow**; QDrop only asks Finder which items are selected. If you clicked Don't Allow, turn QDrop on in System Settings → Privacy & Security → Automation.

## Receiving on an iPhone or iPad

Nothing to install: the receiving device needs AirDrop set to **Contacts Only** or **Everyone for 10 Minutes** in Settings → General → AirDrop. To send from an iPhone or iPad, use the **Share** button in any app and choose AirDrop.

## Troubleshooting

- **The person you want isn't in the AirDrop window:** make sure their device is awake and unlocked, has Wi-Fi and Bluetooth on, and that its AirDrop setting allows you (Contacts Only needs your Apple Account email or phone number in their Contacts).
- **"AirDrop isn't available":** turn on Wi-Fi and Bluetooth, and check that AirDrop isn't turned off in System Settings → General → AirDrop & Handoff.
- **Clipboard is grayed out:** the clipboard is empty, or holds something AirDrop can't send.
- **A keyboard shortcut does nothing:** another app may already use it. Hover over **Keyboard Shortcuts** in the menu to see which ones QDrop couldn't claim.
- **Screenshots come out as just the desktop:** allow QDrop in System Settings → Privacy & Security → Screen & System Audio Recording.

## Uninstall

Turn off **Open at Login** in QDrop's menu, choose **Quit QDrop**, and drag QDrop to the Trash. The Shelf is kept in `~/Library/Application Support/QDrop`; delete that folder too.

## Building from source

```bash
git clone https://github.com/spurious-cox/qdrop.git
cd qdrop
./build.sh --install     # builds, signs and installs /Applications/QDrop.app, then opens it
```

`build.sh` needs the Xcode command line tools and a code-signing identity (edit `SIGN_ID`, or use `-` for an ad hoc signature). The whole app is one file, `main.swift`.

## Privacy

QDrop collects no data. See the [privacy policy](PRIVACY.md).

## License

MIT license, © 2026 Tim McCoy. See [LICENSE](LICENSE).
