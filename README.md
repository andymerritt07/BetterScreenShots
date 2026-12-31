# BetterScreenShots

A native Mac app for taking, editing and keeping screenshots. Everything stays on your Mac.

![The Library, with collections, tags and text found inside images](docs/library.png)

**Edit:** arrows, shapes, text, numbered steps, blur and permanent redaction, without changing the original.

![The Editing Studio with a box, numbered steps, an arrow and a hidden address](docs/editor.png)

**Quick Capture:** a small panel under the menu bar icon.

<img src="docs/quick-capture.png" width="384" alt="The Quick Capture panel">

## Download

Get `BetterScreenShots.zip` from [Releases](https://github.com/andymerritt07/BetterScreenShots/releases/latest). Needs macOS 26.

1. Unzip it and move the app to Applications.
2. Open it. The app isn't registered with Apple, so macOS blocks it the first time. Go to System Settings >
   Privacy & Security, scroll down, and click **Open Anyway**.
3. Turn on BetterScreenShots under Screen & System Audio Recording when it asks, then reopen the app.

After installing an update, macOS asks for step 3 again. If the switch is already on but the app keeps asking,
remove BetterScreenShots from that list with the minus button, then add it again.

## Build

```bash
./Scripts/build-app.sh
```

Then move `dist/BetterScreenShots.app` to Applications. Needs macOS 26 and Xcode or Apple's Command Line Tools.

macOS ties the Screen Recording permission to the app's signature. The build script signs with `SIGN_IDENTITY` if set,
or a certificate named "BetterScreenShots Local Signing" in your keychain. With neither, macOS asks again after each rebuild.

To make the version for other people, run `./Scripts/build-share.sh`. It builds `.build/share/BetterScreenShots.zip` for
Apple and Intel Macs with no certificate, and leaves `dist` alone.

## Capture

Click the menu bar icon for **Quick Capture**: Region, Window, Full Screen, Scroll or Repeat, and where the
result goes (clipboard, editor, library). Right-click the icon for the full menu. Double-click a mode, or press
1 to 5, to capture straight away.

Or press **F6** (changeable in Settings), then:

| Do this | To get |
|---|---|
| Drag | That area. Hold Space to move it, Shift for a square |
| Click a window | That window |
| F6 again, or F | The whole screen |
| S, then drag | A scrolling capture: scroll down slowly, then Done |
| C, then drag | The text in that area, copied |
| R | The last area again |
| T | A 3, 5 or 10 second timer |
| Esc | Cancel |

Turn on "Adjust the region before capturing" in Settings to fine-tune a region with handles first.

## Edit

Tool keys: V select, C crop, A arrow, L line, R rectangle, O ellipse, P pen, H highlighter, T text, N numbered
step, B blur, S spotlight, X select text, E remove object. Pinch or ⌘-scroll to zoom, hold Space to pan,
⌘0 fits the window, ⌘1 is actual size. ⌥⌘I hides the inspector and ⌥⌘F the filmstrip.

Edits save by themselves and never change the original, with one exception you have to confirm:
**Redact permanently** erases the covered areas from the stored original too. Without it, an image with something
hidden still has its untouched original in the library. Copied, saved and shared images never contain the hidden parts.

Background removal, upscaling, object removal and text reading all run on this Mac. Object removal rebuilds the
gap from the surrounding picture; it does not invent new content.

## Library

Collections, tags, favorites, pins, duplicates and trash. Search covers names, tags, collections and the words
inside images. Select two images to compare them, or several to convert, resize and export together.
Exports: PNG, JPEG, HEIC, WebP (lossless), TIFF and PDF.

To keep the library somewhere else, choose **File > Choose Library Folder…** or go to Settings > Library. An empty folder
moves your library there; a folder that already has a library opens that one. The app restarts to make the change, and the
old copy goes to the Trash once the new one is checked. **Import…** (⌘O) adds existing images.

## Code

- `Sources/ShotCore`: rendering, scroll stitching, text reading, file formats. No UI. Tested by `./Scripts/test.sh`.
- `Sources/BetterScreenShots`: the app.

For development, `BSS_LIBRARY=<folder>` uses a separate library and `BSS_FAKE_SCREEN=<png>` stands in for the display.
