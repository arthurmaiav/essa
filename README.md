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

## build

requires xcode.

```sh
./build.sh
open dist/essa.app
```

`swift test` · [mit license](LICENSE)
