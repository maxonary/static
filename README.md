# static — Keep your Mac's microphone input locked 🎙️

**static** is a tiny macOS menu bar app that *pins* your microphone input so macOS can't silently switch it on you. Pick the mic you want once, and static keeps it static — for apps that follow the system default input.

## Demo: one-key mute for ChatGPT SkyDive

If your SkyDive session doesn't have a mute button or keyboard shortcut, Static can mute your Mac's selected microphone without leaving the session. In Karabiner-Elements, set **Function Keys → F5 → f5** for your keyboard, then select **Mute shortcut → F5** in Static. Press and release the physical microphone key to toggle mute. Static shows the new mic state in the upper-right corner.

https://github.com/user-attachments/assets/8e2b7361-68c9-4369-82c9-e3efc576f521

The clip shows Static's actual mute confirmation. Static controls the selected macOS input, not a SkyDive setting. Use the same input in ChatGPT (or leave it on **System Default** if offered). The remap replaces the key's normal Dictation action.

## Why?

When you connect Bluetooth headphones (AirPods and friends), macOS often switches the **default audio input** to the headset's built-in microphone. That forces the Bluetooth link into the low-quality hands-free profile (HFP/SCO), so your **output** suddenly sounds muffled and tinny — and battery drains faster because the headset has to broadcast a mic stream back to your Mac.

static keeps your input locked to the device you choose (for example, the built-in microphone), so:

- 🎧 **Output stays high quality** — your headphones stay on the high-fidelity A2DP profile instead of dropping to call-quality audio.
- 🔋 **Better battery life** — the headset doesn't have to stream a microphone signal back.
- 🎚️ **Consistent mic everywhere** — your chosen input stays selected across every app, controlled from the menu bar.

## Features

- **Locked microphone selection.** Choose an input device once; static remembers its persistent device identity across reconnects and restarts. It reacts to input/device changes and wake, and checks every two seconds to recover missed notifications or retry transient failures. An unavailable selected microphone stays selected, with a waiting message, until it returns.
- **Mute and volume from the menu.** Mute your microphone with one click and set its input level with a slider, right in the menu bar dropdown. The menu bar glyph switches to a slashed mic while you're muted.
- **Locale-independent built-in mic detection.** static detects the built-in microphone using CoreAudio's transport type property (`kAudioDevicePropertyTransportType == kAudioDeviceTransportTypeBuiltIn`) instead of relying on localized device names, so it works in every language.
- **Menu bar control.** A microphone icon lives in your menu bar — click it to see and switch input devices, mute, adjust volume, pause locking, or hide the icon.
- **Tray icon visibility persistence.** static remembers whether its menu bar icon was hidden and restores that state on the next launch. To restore a hidden icon, simply launch the app again.
- **In-app updates.** “Check for updates” downloads, verifies, installs, and relaunches new versions using Sparkle. Checks are manual; archives and the update feed are signed.
- **Open at login.** Optionally launch static automatically when your Mac starts.

**Compatibility: Requires macOS 13.0 (Ventura) or later.**

## Download & Installation

1.  Download the latest compiled application (`Static.app.zip`) from the [releases page](https://github.com/maxonary/Static/releases).
2.  Unzip the downloaded file.
3.  Drag `Static.app` to your Applications folder.

**Note:** If you encounter a "developer cannot be verified" warning when launching the app, this is a standard Gatekeeper security measure. To open it, right-click (or Control-click) the app icon in Finder, then choose "Open." You'll see a dialog with an "Open" button. Clicking this will add an exception, and you won't be prompted again.

## Usage

Once launched, static appears as a microphone icon in your macOS menu bar.

*   **Click the menu bar icon** to see the list of available audio input devices.
*   **Select a device** to lock it as the default audio input. static keeps that device selected even if macOS tries to switch to a Bluetooth headset mic — so your headphones stay on high-quality output.
*   **Mute microphone** toggles the mute state of the locked input. The menu bar icon shows a slashed mic while muted.
*   **Input volume** sets the microphone's input level with the slider.
*   Apps with their own microphone selection must use **System Default** to follow static.
*   **Pause** temporarily stops static from re-applying your choice.
*   **Open at login** automatically launches static when your Mac starts up.

## Development

After cloning, set up git hooks:

```
git config core.hooksPath .githooks
```

This installs a pre-push hook that verifies version tags (`v*`) match the `CFBundleShortVersionString` in `Info.plist`. To release a new version:

1. Update `CFBundleShortVersionString` and increment `CFBundleVersion` in `Static/Info.plist`
2. Commit and merge the PR into master
3. Tag the merged release commit and push the matching version tag (for example, `git tag v1.11 && git push origin v1.11`).

The CI workflow archives and exports a Developer ID app, runs regression tests, notarizes and staples the app, and publishes `Static.app.zip` plus a signed `appcast.xml` to the GitHub release. Sparkle reads the feed from the latest release. Every future release must include both assets.

The release workflow requires the existing `APPLE_*` secrets and `SPARKLE_PRIVATE_KEY`, exported with Sparkle's `generate_keys`. Only the public key is checked into `Info.plist`; keep the private key in Keychain and GitHub Actions secrets. Sparkle is pinned to 2.10.1 through Swift Package Manager.

Versions up to 1.10 only open the releases website. Install 1.11 manually once to enable in-app updates.

Build and test locally:

```sh
xcodebuild -project Static.xcodeproj -scheme Static -configuration Debug -derivedDataPath build CODE_SIGNING_ALLOWED=NO build
Tests/run.sh
```

The tests exercise concurrent audio callbacks, repeated menu construction, and Sparkle menu wiring without changing microphone settings. To use another Sparkle distribution, set `SPARKLE_FRAMEWORK_DIR` to the directory containing `Sparkle.framework`.

## Support & Contributing

If you encounter any issues or have suggestions for improvements, please open an issue on the [GitHub Issues page](https://github.com/maxonary/Static/issues). Contributions via pull requests are also welcome!

## Credits

static is a rebrand and continuation of the original *AirPods Sound Quality Fixer* by [Milan Toth (milgra)](https://github.com/milgra/airpodssoundqualityfixer), licensed under the terms in [LICENSE](LICENSE).

## Global mute shortcut

While static is running, press and **release F5** to toggle the same microphone
mute control as the menu. A small, click-through confirmation appears at the top
right of the display under the pointer for 1.6 seconds. It does not activate
static or replace the existing menu bar indicator. Holding the shortcut does not
repeatedly toggle mute. Failed writes and unavailable/unknown mute states show an
error instead of claiming the microphone is muted.

Choose **Mute shortcut → F5 (may require Fn)**, **Control–Option–M**, or **Off**
in static's menu. The choice is saved across launches. Control–Option–M is the
fallback if F5 is reserved or unavailable on your keyboard. A registration error
appears in that submenu; select another choice, or select the same choice to retry
after freeing a conflicting shortcut. Only the selected shortcut is registered.
The shortcut also works while the menu bar icon is hidden; launch static again
to reveal the menu.

### F5 versus the physical microphone/Dictation key

Apple keyboards can send either a standard function key or their special system
action from the same physical key. Apple documents the microphone-marked key as
[Dictation/Siri](https://support.apple.com/guide/macbook-pro/apdab672d5e9/mac),
not microphone mute. With the usual keyboard configuration, hold **Fn/Globe and
press F5** to send standard F5. If your existing settings already use standard
function keys, F5 alone is sufficient. See Apple's
[function key guidance](https://support.apple.com/102439).

static registers standard F5 through the public Carbon `RegisterEventHotKey` API.
It does **not** intercept the special Dictation/media-key event or change your
keyboard or Dictation settings. Successful F5 registration does not prove that
the bare microphone key sends F5 on a particular Mac. That requires a physical
keyboard check. Use Fn/F5 or the menu-selectable fallback if the bare key starts
Dictation. Hardware support for muting is unchanged: some microphones do not
expose CoreAudio mute controls.

No Accessibility, Input Monitoring, notification, or audio-recording permission
is requested for this shortcut or confirmation. Extra permission alone does not
turn a Dictation event into F5. Apple's public IOKit APIs can observe HID input
(with [Input Monitoring for keyboard devices](https://developer.apple.com/forums/thread/804793));
observation is not proof of safe, exclusive interception of the Dictation action.
This build deliberately has no experimental HID/event-tap opt-in. Do not grant
extra permissions to static for the bare Dictation key: that mode is not
implemented or verified. A future implementation needs hardware validation of
its event mapping, suppression of Dictation, and minimum permission requirements.

### Validation on a Mac

Build the app and run `Tests/run.sh` as above. The regression harness uses the real
menu target/action and installed Carbon event handler with fake microphone I/O;
it checks repeats, stale events, conflicts, saved settings, failure feedback, and
the real confirmation panel's dismissal. It does not synthesize physical keys.
Then launch `build/Build/Products/Debug/Static.app` and check:

1. With another app focused, try F5 and Fn/F5, then hold/release for several seconds.
   Each complete activation should toggle exactly once, retaining focus in the
   other app. Test the microphone-marked key separately and note if it starts
   Dictation instead; don't treat it as equivalent to F5.
2. Select Control–Option–M and Off; relaunch and confirm the saved choice. Check
   the original menu mute action and slashed menu bar glyph as well.
3. Check muted/unmuted feedback at the top right in light/dark mode, full screen,
   on each display, and with the menu icon hidden. Rapid activations should replace
   the message and restart its timeout, never stack windows.
4. Check an input without mute support and a disconnected input; no success
   confirmation should appear for an unsuccessful change.

PR CI builds the exact PR head as a universal macOS app and stores a zipped test
build with build metadata. This development build is not Developer ID signed or
notarized; it is separate from the existing signed stable release flow. Physical
keyboard/Dictation behavior and real microphone hardware still require the manual
checks above.
