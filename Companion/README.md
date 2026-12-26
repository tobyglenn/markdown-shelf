# Markdown Shelf for phones

Read the Markdown you opened on your Mac on an iPhone, iPad, Apple Vision Pro or
Android phone. It talks straight to the Mac over the local network. There is no
account and no server, and nothing is sent anywhere else.

| Folder | What it is |
|---|---|
| `Shared/` | Swift used by the Mac app and the iOS app: pairing, encryption, GitHub addresses |
| `web/` | The page that draws documents in both apps |
| `ios/` | iPhone, iPad and Apple Vision Pro app (iOS 17 or visionOS 1, or later) |
| `android/` | Android app (Android 8 or later) |
| `PROTOCOL.md` | How the phone and the Mac talk |

The Mac side is in `MarkdownShelf/Code/Companion/`.

## Using it

1. On the Mac, choose **File > Read on Your Phone** and turn on sharing.
2. Click **Pair a Phone** and scan the code with the phone app.
   Apps on Apple Vision Pro can't use the camera: click **Copy Code** on the Mac and paste it there.

The phone can read, and never change, your recent files and the project folders
you opened with **File > Open Folder**. Files stay readable on the phone when the
Mac is away. Remove a phone in the same Mac window at any time.

## Building

iOS: open `ios/MarkdownShelf.xcodeproj` in Xcode, pick your team, and run
on an iPhone, iPad or Vision Pro, or a simulator.

Android: `cd android && ./gradlew assembleDebug`. This needs JDK 17 or later and
the Android SDK with platform 36.

App Store version of the Mac app: build the `MarkdownShelf` scheme with the `AppStore`
configuration. It is sandboxed, has no updater, and is called Markdown Shelf, with its own icon.

## Tests

`Shared/known-answer.txt` holds one encrypted exchange. The Mac tests
(`ShelfTests.swift`) and the Android tests (`ReaderTest.kt`) both check it, so the
two implementations can't drift apart. Delete the file and run the Mac tests to
write it again after a deliberate protocol change.

## Licences

The code is under the repository's MIT licence. The libraries in `web/vendor/`
keep their own, listed in `web/vendor/LICENSES.md`.
