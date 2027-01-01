# First trial

A throwaway test of the riskiest parts of [version 1](../process/stories/001-version-1.md), run on 2026-12-31. This is not the app.

Tested on macOS 27.2.1 (26B131), Xcode 27.2 (27B52), an M1 Max MacBook Pro, and an iPhone 18 Pro simulator with iOS 27.2.

| Part | Result |
| --- | --- |
| Live screen | **Works.** About 26 ms behind, 54 ms at worst. The story allows 1 second |
| Control | **Works.** Tap, swipe, typing, Home, rotate and screenshot |
| Blocking an agent with no turn | **Partly.** Works in the Terminal version. The desktop app's own simulator tools are untested |
| No crash pop-ups | **Not yet.** The pop-up still appeared with `none` and with `server`. A restart of the crash reporter is untested |

## Live screen

`LiveScreen/` is a small Swift app that shows a running simulator in a window. It works with Apple's Simulator app closed. It uses two private Xcode frameworks: CoreSimulator for the picture and SimulatorKit for input.

To measure the delay, `clock.html` draws the time as black and white columns in the simulator. The app then takes a picture of its own window and reads the time back. Both share the Mac's clock. Two runs, 500 pictures: [evidence/delay.txt](evidence/delay.txt). The time the Mac's display itself needs, up to about one frame, isn't included.

```sh
LiveScreen/build.sh
build/LiveScreen <identifier of a running simulator>
```

## Control

The test sent ordinary Mac mouse and key events to the window, so they took the same path as a person's clicks. Nobody has tried it by hand yet.

| Action | Result | Proof in `evidence/` |
| --- | --- | --- |
| Tap | Works, also in landscape | `rotate-2` |
| Swipe | Works. Carry made one move | Kept private |
| Typing | Works. US letters, numbers and Shift | `type-1`, `type-2`, and `screenshot` for the full text |
| Home | Works | `home-2` |
| Rotate | Works. The window turns too | `rotate-1`, `rotate-2` |
| Screenshot | Works, upright in landscape | `screenshot` |

Screenshots of the Carry app are kept private.

What is fragile:

- **Home and typing failed silently at first.** SimulatorKit still addresses keys to a target that iOS 27.2 ignores, and the usual target for Home is ignored too. Both work when sent to the main screen's target. For keys, that means changing one number inside Apple's message. Each Xcode update needs this tested again.
- **Nothing reports a failed tap.** The app has to check the picture to know that input landed.
- **A busy Mac can stall the simulator.** With a load average above 60, the simulator itself stopped responding for several seconds, probably because of the load. The window kept matching Apple's own screenshot.

Not tested: iPad, iPhone Duo, pinch, other keyboard layouts, accented letters, two live windows at once, running for hours.

## Blocking

`Blocking/` holds a project hook that runs before each tool call and refuses it. In the Terminal version it refused `xcrun simctl boot`, `xcodebuild`, the same command from a subagent, and two stand-in tools with the real simulator tools' names. An ordinary command still ran. Results: [evidence/blocking.txt](evidence/blocking.txt).

The names to block:

- `mcp__Claude_Code_iOS_Simulator__control` and `mcp__Claude_Code_iOS_Simulator__build`: the desktop app's simulator tools
- `mcp__computer-use__*`: computer use, which the Terminal version uses to reach simulators
- `mcp__xcode__*`: Xcode's own tools, when connected. They can build and run too, and the story doesn't mention them

Ways around it, all let through by this hook: a script or `make` that calls `xcodebuild`, a command name hidden in a variable, `fastlane`, AppleScript, any program that uses CoreSimulator directly as `LiveScreen` does, and editing the hook's settings file. This trial's hook also allows `simctl launch`, `shutdown` and `erase`. The real one should refuse every `simctl` action on a simulator outside the turn.

Not tested: the desktop app's real simulator tools, and computer use. The documentation says hooks run in the desktop app but doesn't say they cover these tools.

## Crash pop-ups

`CrashTest/` is an app that crashes on purpose. Results: [evidence/crash-popup.txt](evidence/crash-popup.txt).

Changing `DialogType` in `com.apple.CrashReporter` had no effect right away. macOS 27 does still have the setting: its crash reporter contains the name, and its code skips the pop-up for both `none` and `server`. The likely reason is that the crash reporter was already running and kept its old settings. If so, the change works after that process restarts or after logging out. That is a guess until it is tested.
