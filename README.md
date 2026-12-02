# ScanDesk: one-button scanning for the Epson ES-C320W on a Mac

ScanDesk is a small native Mac app (menu bar + window) that makes the Epson
ES-C320W's **Start button work over Wi-Fi** on a Mac. Press it, or click
**Scan Now**, and a searchable PDF lands in your folder, named from the
document's own date and heading.

<p align="center">
  <img src="docs/screenshots/scans.png" alt="ScanDesk's main window: recent scans with a preview" width="820">
</p>

Not affiliated with or endorsed by Epson.

## The button, and why this exists

<p align="center">
  <img src="docs/scan-button.svg" alt="The ES-C320W control panel. The Start button on the right is the one ScanDesk answers." width="760">
</p>

The ES-C320W is a good Wi-Fi document scanner with a Start button on the front.
On a Mac, over Wi-Fi, that button did nothing:

- **Epson's Mac software scanned, but not from the button.** Set up as Epson
  intends, scanning from the software on screen worked; pressing the hardware button
  only flashed the lights or showed an orange error. Asked through Apple's standard
  scanning protocol (eSCL), the scanner doesn't offer button-started scans at all.
- **Epson's own Windows software didn't do better.** Pressing the button with it
  set up gave the same orange error, its installer reported it couldn't start
  scanning from the button, and a network capture showed the scanner giving up on
  it after 8 seconds.
- **Epson ScanSmart won't use the button** with a scanner added by IP address.

So in practice Epson doesn't ship working software for this hardware's button,
on the Mac or, in our testing, on Windows.

### How we solved it

1. **Booted Windows to watch the conversation.** We ran a free Windows 11 virtual
   machine (UTM) on the Mac, installed Epson's Windows software, paired it with the
   scanner and recorded every packet while pressing the button.
2. **Decoded the button signal.** A press multicasts an SLPv2 request
   (`service:NetScanMonitor-agent`) asking for the computer it's paired with. That
   computer then gets a SOAP `JobList` call on TCP 2968. The pairing name is stored
   in the scanner and readable over SNMP.
3. **Answered as the paired computer.** ScanDesk replies with that name and the
   Mac's address, registers a job and answers `JobList`. The scanner expects one
   more step that Epson encrypts, gives up after about 8 seconds, and frees itself.
4. **Scanned the moment it's free.** ScanDesk drives the scan itself with Epson's
   ESC/I-2 protocol over plain TCP, and processes the pages on the Mac.

The Windows machine was only needed once, to store the pairing name in the
scanner, and it has since been deleted.

```mermaid
sequenceDiagram
    participant S as ES-C320W
    participant M as ScanDesk (Mac)
    Note over S: Start pressed
    S->>M: SLPv2 multicast: who's paired? (UDP 2968)
    M-->>S: paired name + Mac's address
    S->>M: SOAP JobList (TCP 2968)
    M->>S: register job (JOBW, TCP 1865)
    M-->>S: JobList OK
    Note over S: waits ~8 s for Epson's encrypted step
    S->>M: SOAP ScanEnd
    M->>S: ESC/I-2: lock, settings, scan (TCP 1865)
    S-->>M: JPEG pages, both sides
    Note over M: trim, rotate, drop blanks, OCR, PDF
```

## Features

- **The scanner's button works**, about 10 seconds after the press (the scanner's
  own wait, described above). **Scan Now** starts straight away.
- **Profiles** you switch between: resolution (200/300/600 dpi), colour, greyscale
  or black & white, one or two sides, skip blank pages, trim short pages,
  rotation, image quality and save folder. The active profile is used for both
  the button and Scan Now.
- **Searchable PDFs** with macOS's built-in text recognition. Nothing leaves your Mac.
- **Automatic names** like `2026-03-14 Example Energy Co.pdf`: the date written on
  the document (never a future one, so due dates are skipped) and its most
  prominent heading.
- **Any folder**, including Google Drive or iCloud Drive. Files appear in one
  piece, so sync tools never upload half a PDF.
- **Finds the scanner itself** with Bonjour, and keeps up if its address changes.
- Starts at login and runs quietly in the menu bar.

<p align="center">
  <img src="docs/screenshots/profiles.png" alt="Editing a scan profile" width="440">
  <img src="docs/screenshots/activity.png" alt="Scanner status, the button setting for this Mac, and the activity log" width="440">
</p>

## Install

1. Download `ScanDesk-x.y.z.zip` from [Releases](../../releases), unzip, and move
   **ScanDesk** to Applications. It's signed and notarised by Apple.
2. Open it. It finds the scanner and sets itself to start at login.
3. If macOS asks, allow ScanDesk to find devices on your local network and to
   accept incoming network connections. Both are needed for the button.

Requires macOS 14 or later, Apple silicon or Intel.

### Scanner setup (once)

- **Pairing:** the button only calls a computer the scanner has been paired with.
  If it was ever set up with Epson's software (on a Mac or PC), it remembers that
  computer's name, and ScanDesk answers as that computer. If it never was, set it
  up once with Epson's software. Without pairing, **Scan Now** still works.
- **Web settings:** open the scanner's address in a browser (log in as
  administrator; the default password is the serial number on its label). Under
  Network Security → Network Communication Restriction, keep
  **Scan and Save Files to Computer** enabled.
- **Firewall:** if the macOS firewall is on, ScanDesk must be allowed incoming
  connections (System Settings → Network → Firewall → Options).

### More than one Mac

Only one Mac should answer the button. On the others, turn off
**Answer the scanner's button on this Mac** under Scanner & Activity. Scan Now
works from any of them.

## Roadmap

- **Agents that work with your documents:** let AI agents find, read, file and act
  on what you scan (bills, letters, receipts), with your say on what they can touch.
- **Interface improvements:** a smoother main window, better previews and more
  control over naming and folders.
- **An iOS partner app** for the hardware button: start, watch and receive scans
  from your iPhone, with the button working when no Mac is awake.

Ideas and pull requests are welcome.

## Build from source

```bash
cd ScanApp && ./install.sh
```

Needs Xcode (or its command-line tools with Swift 5.10+). `build.sh` builds a
universal app in `ScanApp/dist/`; it signs with a Developer ID from your keychain
if there is one (ad hoc otherwise) and notarises it when `NOTARY_PROFILE` names
stored `notarytool` credentials.

Check the page pipeline without a scanner:
`ScanApp/dist/ScanDesk.app/Contents/MacOS/ScanDesk --process page1.jpg page2.jpg <out-folder>`.

Code: `ScanApp/Sources/ScanDesk/`: `Scanner/` (network protocols and discovery),
`Pipeline/` (page processing, OCR, PDF, naming), `Views/` (UI), `AppModel.swift`
(scan flow). Other Epson scanners that speak ESC/I-2 over the network may work
too, but only the ES-C320W has been tested.

Settings are kept in `~/Library/Application Support/ScanDesk/`.

## Licence

MIT. See [LICENSE](LICENSE). Epson, ScanSmart and ES-C320W are trademarks of
Seiko Epson Corporation.
