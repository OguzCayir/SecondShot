# SecondShot

A free Mac app that gets deleted photos and videos back from SD cards and USB drives.

![SecondShot](docs/screenshot.png)

## Why I made this

Last year a friend who studies media deleted the photos from their camera's SD card. They were ready to pay for a
recovery program, because almost everything we found was paid. I didn't like that,
so I tried it with command line tools. It worked and we got the photos back, but it took hours, and I found the
tools really hard to use even though I'm a CS student. Someone who isn't wouldn't have had a chance.

What I learned from it is that delete doesn't really delete. The card just marks the space as free to
write over. Until that happens your photos are still there, so you shouldn't need a subscription to get them.

I'm a third year CS student. I started planning this in June 2026 and the first working version is from November 2026. I hope it's
useful to somebody who just lost their photos. It's free, it stays free, and nothing leaves your Mac.

## Where it is now

Still in progress, I keep updating it.

- [x] June 2026: research and first plan (it was going to be Python)
- [x] November 2026: switched to Swift, first version with the app, command line tool and tests
- [ ] **Doing now:** testing with real SD cards and USB drives
- [ ] Real RAW files from different cameras
- [x] Early version as a download
- [ ] First proper release
- [ ] Video previews
- [ ] Windows, maybe

If the photos really matter, copy the card first (there's an option for that).

## If you just deleted something

1. **Stop using the card.** Every new photo can land on top of an old one
2. If it's an SD card, slide the **lock** switch on its side before you plug it in
3. Open SecondShot, choose the card, press Start Scan
4. Pick what you want and save it **on your Mac**, not on the card. The app won't let you save to the same card anyway

Each file gets a mark, so you know what to expect:

| | |
|---|---|
| Looks complete | I could read it from start to end |
| Might be damaged | it starts fine, then something is wrong |
| Can't check | the space is free but I can't check this type |
| Probably overwritten | something else is there now (hidden unless you ask for everything) |

## Install

macOS 14 or newer.

### Download, no Terminal needed

**[Download SecondShot.dmg](https://github.com/OguzCayir/SecondShot/releases/download/v0.1.0/SecondShot.dmg)** (Apple Silicon and Intel)

1. Open the file and drag SecondShot onto the Applications folder
2. Open it from Applications. macOS says it can't check the app, press **Done** (not Move to Trash)
3. Go to System Settings > Privacy & Security, scroll down to Security and press **Open Anyway** next to SecondShot. You only do this once

The message is there because I'm a student and don't pay Apple for a developer account. It's also in the dmg as a text file.
To check the download, compare `shasum -a 256 SecondShot.dmg` with the `.sha256` file on the [release page](https://github.com/OguzCayir/SecondShot/releases).

It's an early version, the real card tests aren't finished.

### Build it yourself

You need Xcode or the Command Line Tools (`xcode-select --install`). There's no warning this way.

```bash
git clone https://github.com/OguzCayir/SecondShot.git
cd SecondShot
./build.sh install
```

There's a command line version too, in `SecondShot.app/Contents/Helpers`:

```bash
secondshot-cli list
secondshot-cli scan disk4
secondshot-cli recover disk4 --to ~/Desktop --types jpg,cr3
secondshot-cli image disk4 --to ~/Desktop/card.img      # copy the whole card
```

## What it finds

- **Photos:** JPEG, HEIC, PNG, TIFF, GIF, WebP, AVIF, BMP, PSD
- **RAW:** CR2, CR3, CRW, NEF, ARW, DNG, RAF, ORF, RW2, PEF, SRW, 3FR, IIQ, DCR, ERF, X3F
- **Video:** MP4, MOV, M4V, 3GP, AVI, MTS/M2TS, MXF, MKV, WebM
- **Sound:** WAV, MP3, M4A, FLAC, OGG
- **Documents:** PDF, ZIP, DOCX, XLSX, PPTX

If the card still has the file's entry, any type can come back, with its name, folder and date.

Cards: exFAT, FAT32, FAT16 and FAT12, which is what cameras use. Anything else (a Mac or Windows drive) still gets searched by content.

## What it can't do

- Anything that was written over is gone. No program can bring that back
- A full (slow) format, or a camera's low level format, really erases the card
- SSDs usually erase deleted space on their own (TRIM), so don't expect much there
- FAT32 forgets how a file was split up. I try a few guesses, but badly fragmented files come out damaged
- A nameless file that was split into pieces that aren't in order won't come back whole
- It doesn't work on the Mac's own disk, on purpose. Use Time Machine for that

## How it works

1. **Folders first.** On exFAT a delete clears one bit per entry, so the name, size and position are all still there. FAT loses the
   first letter of the short name and the list of where the pieces are
2. **Then the free space,** looking for how each format starts. Files always start on a cluster, so I only check the start of each sector
   instead of every byte. It's a lot faster, and the preview inside a photo doesn't count as a photo
3. **Free space is read as if it was one piece.** If a deleted file was split around one that still exists, it comes out right
4. **Every file is parsed,** not just matched. A JPEG is walked marker by marker, a video box by box, a RAW by following its offsets
5. **After a quick format** the old folders are often still lying around. If I find one, its files get their names back

## Security

- Cards are only ever opened read-only, there's no code that writes to one
- The app never runs as root. If macOS doesn't allow opening the card, Apple's own `authopen` asks for the password and passes back
  a read-only handle, and I check that it really is read-only and the right device
- The card is unmounted during the scan, because macOS likes to write its own files on it
- It only offers cards and external drives, and refuses to save on the card it's reading. If it can't tell, it refuses too
- Everything on a card is treated as hostile: sizes and loops have limits, names can't escape the folder, nothing is overwritten and links aren't followed
- Thumbnails are decoded in a separate program, in a sandbox with no network, no writing and no access to your files
- Saved files are private to your user and get the same quarantine mark as downloads
- No network code, no analytics, no accounts

What it doesn't cover: the sandbox uses `sandbox-exec`, which Apple marks as deprecated (without it there are just no thumbnails). Only the
thumbnail helper is sandboxed, not the app. And a recovered file can be malicious like any other file, so be careful with ones you don't recognise.

## Tests

```bash
./scripts/test.sh          # unit tests, with damaged cards and files
./scripts/card-test.sh     # real exFAT and FAT32 cards made by macOS, files deleted or card formatted, compared by checksum
```

`card-test.sh` also checks that the card has the exact same checksum after a scan. Results on my Mac, counting files that come back byte for byte identical out of
those still on the card:

| | SecondShot | PhotoRec 7.2 |
|---|---|---|
| exFAT, deleted | 11 of 11 | 9 of 11 |
| exFAT, formatted | 7 of 7 | 5 of 7 |
| FAT32, deleted | 11 of 11 | 9 of 11 |
| FAT32, formatted | 8 of 8 | 6 of 8 |

Don't read too much into that. It's a small test with generated files that I picked, with PhotoRec's default settings. PhotoRec knows
hundreds of formats and has 20 years of experience.

**Not tested enough yet:** I'm testing real cards and USB drives now. Real RAW files are next, the RAW tests use files I built with the same
structure, and some RAW types have no test yet. If something doesn't work with your camera, please open an issue (but don't upload your photos).

## Compared with other tools

| | Good at | Why I still made this |
|---|---|---|
| [PhotoRec](https://www.cgsecurity.org/wiki/PhotoRec) | hundreds of formats, every system | terminal, no names, needs root for cards |
| [TestDisk](https://www.cgsecurity.org) | broken partitions, undelete on FAT and NTFS | terminal, not made for beginners |
| Paid apps | support, more file systems | the price |

## Other things I'd like to add

Repairing fragmented videos, names on NTFS and Mac drives, other languages.

## Credits

I built this with help from Claude (Anthropic).

MIT licence.
