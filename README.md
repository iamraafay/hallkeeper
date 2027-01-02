# Hallkeeper

A Mac menu bar app for iOS simulators. See and control them from your Mac or your phone, and make AI agents take turns with them instead of fighting over them.

**Version 1 is being built, one step at a time.** What works today is the menu, the list and the live screens on the Mac, and the same on an iPhone or iPad. Agents' turns and crash reports come next. The [version 1 story](process/stories/001-version-1.md) says what the whole version will do, and [Ideas](process/IDEAS.md) shows where everything stands.

It takes inspiration from [SimDeck](https://simdeck.sh/guide/) and [xq](https://github.com/freddi-kit/xq). It isn't a fork of either.

## What works today

- **Now:** every simulator on the list, whether it is free, yours or started some other way, and how many turns are running.
- **Live screens:** click one to see its screen. On yours you can tap, swipe, type on the Mac's keyboard, press Home, rotate and take a screenshot, which is saved to the Desktop.
- **Start and Done:** start a free one and it's yours. Done shuts it down. So do 15 minutes without input.
- **History:** what happened, newest first.
- **Settings:** choose which simulators are on the list, keep one for a project's CI, and pair phones and iPads.
- **Move to Front:** put anyone who waits in line first. Until agents take turns, only made-up ones wait.

The list starts empty. Add simulators in Settings. Hallkeeper never creates, erases or deletes one.

## On an iPhone or iPad

Hallkeeper serves a web page for Safari, with the same simulators, live screens, controls and line. It is off until you turn it on, and it works only through [Tailscale](https://tailscale.com), at home too.

1. Install Tailscale on the Mac and the phone, and connect both to the same account. Hallkeeper only looks whether it is on. It never installs, opens or changes it.
2. In Hallkeeper's Settings, under Phones and iPads, turn on "Let paired devices see and control simulators". The first time, macOS may ask whether Hallkeeper may accept incoming connections. Choose Allow.
3. Press Pair a Device and scan the code with the phone's Camera. Each code works once, for 5 minutes.

Remove a device in the same place. It loses access at once.

The page is at port 4255 of the Mac's Tailscale address, and nowhere else. Other addresses of the Mac don't answer. Devices on your Tailscale network that aren't paired see only how to pair.

If the picture falls more than about 2 seconds behind, the page says so and takes no taps until it has caught up. On a slow phone or connection, pictures get smaller first.

iOS ignores touches for about half a second while it turns. So after Rotate, the window and the page show "Turning…" and take no taps for a moment. Each press turns the simulator from how it stands then, whoever turned it last.

If the Mac goes quiet, the page says so within 10 seconds, takes no taps, and comes back by itself.

## Build and run

You need macOS 27 or later and Xcode. It was made and tested with Xcode 27.2. There are no third-party packages.

```bash
scripts/build.sh
open build/Hallkeeper.app
```

Look for the key in the menu bar. To quit, use the button at the bottom of Settings, which also shows the version and commit.

## Test

```bash
scripts/check.sh
```

This runs every test, builds the app, and checks that the test hooks below aren't in it. It starts no simulator and shows nothing on the Mac's screen: the tests draw the real panel and windows without opening them, and fail if one shows.

Six tests check where macOS puts the panel, the windows and the question before taking over. They show windows and a second key in the menu bar for about a minute, so here they only run when you ask for them. GitHub runs them every time:

```bash
HALLKEEPER_ON_SCREEN=1 swift test --filter OnScreenTests
```

Five more tests need a real simulator, so they only run when you name one. It must be shut down and free to use. The first test starts it, opens a page of its own in Safari, and shuts it down, twice. The page says what reaches it, so each tap, swipe, key, turn, screenshot and Home press has to prove that it arrived. Leave Xcode's Device Hub open for one run, because it changes how simulators take input.

```bash
HALLKEEPER_SIMULATOR=<simulator ID> swift test --filter testRealSimulator
```

The second does the same from the phone page, and prints how long each tap takes to show there. Then the simulator is the phone: its own Safari pairs, and a finger on its glass controls a made-up simulator.

```bash
HALLKEEPER_SIMULATOR=<simulator ID> swift test --filter testRealPhonePage
```

The third measures how old the picture on the phone really is. The simulator's Safari shows screens that never stop changing, with the time in every picture, and the test reads that time from the simulator's glass. What the page says about itself doesn't count.

```bash
HALLKEEPER_SIMULATOR=<simulator ID> HALLKEEPER_MINUTES=5 swift test --filter RealDelayTests
```

Add `HALLKEEPER_SLOW=1` to let that Safari run only a quarter of the time, like a slow phone. `HALLKEEPER_ONLY=one` or `list` tries one view.

The fourth turns the simulator from the Mac's window, from the page and from outside the app, and taps right after each turn. The last one needs two simulators, as an iPhone and an iPad that use the same made-up simulator, together with the Mac's window:

```bash
HALLKEEPER_SIMULATOR=<simulator ID> swift test --filter testRealRotate
```

```bash
HALLKEEPER_SIMULATOR=<iPhone ID> HALLKEEPER_SECOND=<iPad ID> swift test --filter testTwoRealPhones
```

For the first, add `HALLKEEPER_WAIT=130` to do everything again 130 seconds after each start.

Set `HALLKEEPER_PICTURES=<folder>` to keep pictures of the windows from either kind of test.

## Test builds

A test build can show made-up simulators and turns, and use a clock you control. It has its own name, settings and history, so it never mixes with the real one.

```bash
scripts/build.sh --test-build
open "build/Hallkeeper Test.app" --args --sample "$PWD/sample.json" --clock "$PWD/clock.json"
```

| Option | What it does |
| --- | --- |
| `--sample <file>` | Shows the simulators, turns, waiting requests and history in the file. Saving the file loads it again. Nothing reaches Xcode. Leave `simulators` out of the file to put made-up turns on the Mac's real simulators instead |
| `--clock <file>` | Sets the time from the file, as soon as it is saved |
| `--data <folder>` | Keeps the app's list and history there |
| `--screenshots <folder>` | Saves screenshots there instead of the Desktop |
| `--only <IDs>` | Sees only these real simulators, separated by commas |
| `--phone here` | Serves the phone page to this Mac only, without Tailscale. `off` and `missing` show what Settings says then |
| `--pairing-link <file>` | Writes what the code on the screen says to the file, for a test that can't scan |
| `--behind` | Never comes to the front by itself, so it doesn't take the keyboard from whoever is using the Mac |

A sample file. Every part except a simulator's `name`, and a turn's `role` and `project`, is optional:

```json
{
  "simulators": [
    {"name": "Phone 1", "system": "iOS 27.2"},
    {"name": "Phone 2", "state": "running", "yours": true},
    {"name": "Phone 3", "state": "running"},
    {"name": "Phone 4", "ciProject": "Notes"},
    {"name": "Phone 5", "state": "running", "listed": false},
    {"name": "Phone 6", "fails": "Starting it fails with this reason."},
    {"name": "Phone 7", "deleted": true},
    {"name": "Phone 8", "state": "running", "yours": true, "inputFails": "Input to it fails with this reason."}
  ],
  "turns": [
    {"role": "qa", "project": "Notes", "story": "004", "simulators": ["Phone 3"], "minutesLeft": 41},
    {"role": "builder", "project": "Notes", "minutesLeft": 20}
  ],
  "waiting": [{"role": "ci", "project": "Notes", "simulators": ["Phone 4"]}],
  "events": [{"minutesAgo": 5, "text": "Something that happened."}]
}
```

`state` is `shutDown`, `starting`, `running` or `shuttingDown`. A simulator with `"moves": true` has a screen that never stops changing, one with `"staysUpright": true` has an app that doesn't turn with the device, and one with `"white": true` has a white screen. `role` is `builder`, `ci` or `qa`. Turns in a sample don't end by themselves yet.

A clock file. Every part is optional:

```json
{"now": "2027-01-04T09:00:00Z", "advance": 900, "asleep": 3600, "restart": "b"}
```

`now` is the time the app opened at. `advance` adds seconds that pass while the Mac is awake, and `asleep` adds seconds that pass while it sleeps. Changing `restart` looks like the Mac was restarted, the next time the app opens.

## How it is put together

- `HallkeeperCore` holds the rules. `Hall` is the only place that knows who has which simulator, and all input to a simulator goes through it.
- `HallkeeperSimulators` and `XcodeBridge` reach real simulators. Starting and shutting down use Apple's `simctl`. The picture and input use private parts of Xcode, so a new Xcode can break them. Input goes to the same service inside the simulator that Xcode's Device Hub uses, and the service confirms each tap and key. What it doesn't confirm isn't counted as input, and the window says so.
- `HallkeeperPhone` is the web server, the pairing and the page. It has no rules of its own: it asks `Hall`, like the panel does. The page is plain HTML, CSS and JavaScript, built into the app.
- `HallkeeperUI` is the panel and the live windows.
