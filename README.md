# RecBar

A lightweight, native macOS menu bar screen recorder with a **macOS Liquid Glass** UI, written in Swift 6 (`AppKit` and `SwiftUI`) with no third-party dependencies.

RecBar records a **whole display**, a **single window** or a **dragged area**, with your **microphone**, the Mac's **system audio** and an optional **camera bubble**. It uses `0.0%` CPU and about `25 MB` of memory while idle, because nothing runs until you press record.

---

## Highlights

- **Display, Window or Area**
  - On a Mac with one screen, Display mode starts straight away. With several screens, you click the one to record.
  - Window mode highlights the window under the pointer.
  - Area mode lets you drag a rectangle and shows its size as you drag.
- **Microphone and System Audio**
  - Both are captured by ScreenCaptureKit on the same clock as the video, so they stay in sync.
  - They're mixed into **one AAC track**, so every player and upload site hears both.
  - You can pick any input device.
- **Camera Bubble**: A round, draggable camera preview that appears *in* the recording, like Loom. Double-click it to switch between three sizes. It costs almost nothing because no video compositing is involved. It only appears in Display and Area recordings.
- **Pause and Resume**: Paused time is cut from the file, so there's no frozen gap.
- **Floating HUD**: A glass pill with the timer, Pause, Stop and Discard. It's never captured in the video, and you can drag it anywhere.
- **Menu bar timer**: While recording, the menu bar shows a red dot and the elapsed time. Click it to stop.
- **Global Hotkey (`⌥⌘R`)**: Starts and stops recording from anywhere. It uses Carbon `RegisterEventHotKey`, so it needs no Accessibility permission.
- **Efficient encoding**:
  - Encoding uses the **hardware HEVC encoder** by default, with H.264 as an option.
  - Frames arrive in the encoder's native `420v` pixel format, so there's no colour conversion.
  - When the screen doesn't change, ScreenCaptureKit sends no new frames, which saves work.
- **Saved toast**: After each recording, a glass card shows a thumbnail, the duration and the file size, with **Show in Finder** and **Copy** buttons. Copy puts the file on the clipboard so you can paste it into Slack, Mail or Finder.
- **Authentic Liquid Glass**: Every surface uses `NSGlassEffectView` on macOS 26 and later, falling back to `NSVisualEffectView` on macOS 15, with a hairline rim and a shadow drawn only outside the card. This matches ClipBar and PulseBar.

---

## Shortcuts

| Shortcut | Action |
| :--- | :--- |
| **`⌥⌘R`** | Start a recording, or stop and save the current one |
| **`Return`** (panel open) | Start recording |
| **`Esc`** | Cancel window or area selection, or the countdown |
| **Right-click** in the selection overlay | Cancel |
| **Double-click** the camera bubble | Switch the bubble size (S / M / L) |
| **Right-click** the menu bar icon | Pause, Stop, Open Recordings Folder, Quit |

---

## Options (the slider button in the panel)

- **Frame rate**: `30` or `60` fps (default)
- **Resolution**: Native (default), `1080p` or `720p`, scaled down by ScreenCaptureKit before encoding
- **Format**: HEVC `.mp4` (default) or H.264 `.mp4`
- **Show cursor**, **3-second countdown**, **Shortcut ⌥⌘R**, **Launch at login**
- **Save to**: defaults to `~/Movies/RecBar/`. Files are named `RecBar 2026-12-08 at 14.03.22.mp4`.

---

## Permissions

| Permission | When it's asked for |
| :--- | :--- |
| Screen & System Audio Recording | The first time you record (required) |
| Microphone | The first time you record with the microphone on |
| Camera | The first time you turn on the camera bubble |

RecBar is ad-hoc signed. If you rebuild it from source, macOS may ask for Screen Recording permission again.

---

## Architecture

```text
Sources/
├── RecBar/
│   └── RecBarApp.swift                  # Accessory NSApplication entry point (LSUIElement)
└── RecBarCore/
    ├── App/
    │   ├── RecBarApplication.swift      # Wires prefs, recorder, menu bar and hotkey together
    │   ├── RecorderController.swift     # Flow: permissions → select → countdown → record → toast
    │   ├── StatusBarController.swift    # Menu bar item, timer and glass panel
    │   └── GlobalHotKeyManager.swift    # Permission-free Carbon ⌥⌘R hotkey
    ├── Capture/
    │   ├── RecordingEngine.swift        # SCStream (screen, system audio, mic) → MovieWriter
    │   ├── MovieWriter.swift            # AVAssetWriter: hardware HEVC/H.264 + AAC; PCM converter
    │   ├── AudioMixer.swift             # Aligns system audio and mic by timestamp and sums them
    │   ├── RecordingTimeline.swift      # Maps capture timestamps to the file; removes paused time
    │   ├── CaptureGeometry.swift        # Coordinate conversion, output size, file naming
    │   └── Permissions.swift            # TCC checks and the device lists
    ├── Selection/SelectionOverlay.swift # Display / window / area picker (AppKit-drawn)
    ├── Camera/CameraBubble.swift        # Round AVCaptureVideoPreviewLayer panel
    ├── Design/
    │   ├── GlassWindow.swift            # NSGlassEffectView panel host with exterior shadow
    │   └── LiquidGlassStyle.swift       # Pills, segmented control, buttons, cards
    ├── Storage/PreferencesStore.swift   # UserDefaults + SMAppService Launch at Login
    └── UI/
        ├── PanelView.swift              # Mode picker, sources, options, record button
        └── OverlayViews.swift           # HUD, countdown, saved/error toast, area frame
```

RecBar's own windows (panel, HUD, toast, countdown and selection overlay) are excluded from every recording through `SCContentFilter(display:excludingApplications:exceptingWindows:)`. The camera bubble is passed in `exceptingWindows`, so it stays in the video.

---

## Requirements

- macOS 15.0+ (ScreenCaptureKit microphone capture needs macOS 15)
- Xcode 26+ / Swift 6.0+ (Xcode compiles the adaptive app icon; with only the Command Line Tools the build uses a flat icon)

## Build & Install

```bash
git clone https://github.com/RafayYousafzai/recbar.git
cd recbar
./Scripts/build_app.sh
cp -Rf build/RecBar.app /Applications/
open /Applications/RecBar.app
```

## Run Tests

```bash
swift test
```

The tests cover the audio mixer, the pause timeline, the coordinate maths, file naming and the PCM converter. They also run a full encode that writes real HEVC and H.264 files with an AAC track and checks the result.

## License

MIT — see [LICENSE](LICENSE).
