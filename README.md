# ScanDesk: one-button scanning for the Epson ES-C320W on a Mac

ScanDesk is a small native Mac app (menu bar + window) that replaces Epson's
software for the ES-C320W over Wi-Fi. Press the scanner's button, or click
**Scan Now**, and a searchable PDF lands in your folder, named from the
document's own date and heading.

Not affiliated with or endorsed by Epson. It talks to the scanner with the
same network protocols Epson's own software uses, worked out for interoperability.

## Features

- **The scanner's button works.** ScanDesk answers it like Epson's software does.
- **Profiles** you switch between: resolution (200/300/600 dpi), colour, greyscale
  or black & white, one or two sides, skip blank pages, trim short pages,
  rotation, image quality and save folder. The active profile is used for both
  the button and Scan Now.
- **Searchable PDFs** with macOS's built-in text recognition (nothing leaves your Mac).
- **Automatic names** like `2024-01-01 Your Mortgage.pdf`: the date written on
  the document (never a future one, so due dates are skipped) and its most
  prominent heading.
- **Any folder**, including Google Drive or iCloud Drive folders. Files appear
  in one piece, so sync tools never upload half a PDF.
- **Finds the scanner itself** with Bonjour, and keeps up if its address changes.
- Starts at login and runs quietly in the menu bar.

## Install

1. Download `ScanDesk-x.y.z.zip` from [Releases](../../releases), unzip, and move
   **ScanDesk** to Applications.
2. Open it. It finds the scanner and sets itself to start at login.
3. If macOS asks, allow ScanDesk to find devices on your local network and to
   accept incoming network connections. Both are needed for the scanner's button.

Requires macOS 14 or later, Apple silicon or Intel.

### Scanner setup (once)

- **Pairing:** the scanner's button only works with a computer it has been
  paired with. If it was ever set up with Epson's software (Epson Scan 2 /
  Event Manager, on a Mac or PC), it remembers that computer's name, and
  ScanDesk answers as that computer. If it never was, set it up once with Epson's
  software. Without pairing, **Scan Now** still works.
- **Web settings:** open the scanner's address in a browser (log in as
  administrator; the default password is the serial number on its label). Under
  Network Security → Network Communication Restriction, keep
  **Scan and Save Files to Computer** enabled.
- **Firewall:** if the macOS firewall is on, ScanDesk must be allowed incoming
  connections (System Settings → Network → Firewall → Options).

### More than one Mac

Only one Mac should answer the scanner's button. On the others, turn off
**Answer the scanner's button on this Mac** under Scanner & Activity. Scan Now
works from any of them.

## Using it

- **Button:** load paper and press it. Scanning starts about 10 seconds later.
  The scanner waits for Epson's software to take the job, gives up, and only then
  lets any computer scan; ScanDesk can't shorten that wait.
- **Scan Now** (toolbar or menu bar) starts straight away.
- Open the window from Applications or Spotlight; the menu bar icon may be hidden
  if your menu bar is full.

Settings are kept in `~/Library/Application Support/ScanDesk/`.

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

## How it talks to the scanner

- **Button:** a press multicasts an SLPv2 request (`service:NetScanMonitor-agent`,
  UDP 2968). ScanDesk replies with the paired computer name (read from the scanner
  over SNMP) and its own address, registers a job (`JOBW` on TCP 1865) and answers the
  scanner's SOAP `JobList` on TCP 2968. The ES-C320W never follows with `PushScan`;
  it sends `ScanEnd` about 8 seconds later, and ScanDesk scans then.
- **Scanning:** Epson ESC/I-2 over plain TCP 1865: lock, `FS X`, `INFO`, `CAPA`,
  `STAT`, `PARA`, `TRDT`, then `IMG` until the feeder is empty, `FIN`, unlock. Pages
  arrive upside down as JPEG; ScanDesk trims, rotates, drops blank pages, runs Vision
  text recognition and writes the PDF with an invisible text layer.

Code: `ScanApp/Sources/ScanDesk/`: `Scanner/` (network protocols and discovery),
`Pipeline/` (page processing, OCR, PDF, naming), `Views/` (UI), `AppModel.swift`
(scan flow).

Other Epson scanners that speak ESC/I-2 over the network may work too, but only the
ES-C320W has been tested.

## Licence

MIT. See [LICENSE](LICENSE).
