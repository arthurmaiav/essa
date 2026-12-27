<h1 align="center">
  <img src="assets/essa.png" width="96" alt=""><br>
  essa
</h1>

<p align="center">
  <a href="https://github.com/arthurmaiav/essa/releases/latest/download/essa-macos.zip">download for mac</a> · <a href="https://github.com/arthurmaiav/essa/releases/latest">install notes</a><br>
  macos 14+ · apple silicon and intel
</p>

pick photos straight from a usb camera or a folder on your mac. essa pairs matching jpeg and fujifilm raf files so you only review each shot once.

| key | action |
| --- | --- |
| ⌘o / ⌘k | open a folder / browse a camera |
| ↑ / ↓ | previous / next photo |
| → or f | ✓ keep and advance |
| ← or d | × reject and advance |
| 1–9 | tag someone |
| space | toggle grid |
| ⌘z | undo |
| ⌘e | copy your picks |

rejecting a photo never deletes it. on the x100vi, choose **usb card reader** before connecting.

## sd card recovery

stop using the card as soon as you notice a deletion. in the [source build](#build), press **⇧⌘r** and choose **use a card reader** before inserting the locked card. essa makes a verified backup on your mac. allow space for the whole card plus the photos you save.

if you already have a `.dd` or `.img` backup, drop it into essa. mark picks with **→** or choose **recover all**.

recovery supports jpeg and raf on exfat and fat12/16/32. missing directory entries and overwritten data can prevent recovery. check your copies before reusing the card.

## build

requires xcode.

```sh
./build.sh
open dist/essa.app
```

`swift test` · [mit license](LICENSE)
