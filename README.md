# Hallkeeper

A Mac menu bar app for iOS simulators. See and control them from your Mac or your phone, and make AI agents take turns with them instead of fighting over them.

**Version 1 is being built, one step at a time.** What works today is the menu, the list and the live screens on the Mac, the same on an iPhone or iPad, agents taking turns, and crash reports that reach the right agent. The [version 1 story](process/stories/001-version-1.md) says what the whole version will do, and [Ideas](process/IDEAS.md) shows where everything stands.

It takes inspiration from [SimDeck](https://simdeck.sh/guide/) and [xq](https://github.com/freddi-kit/xq). It isn't a fork of either.

## What works today

- **Now:** every simulator on the list, whether it is free, yours or started some other way, and how many turns are running.
- **Live screens:** click one to see its screen. On yours you can tap, swipe, type on the Mac's keyboard, press Home, rotate and take a screenshot, which is saved to the Desktop.
- **Start and Done:** start a free one and it's yours. Done shuts it down. So do 15 minutes without input.
- **History:** what happened, newest first.
- **Settings:** choose which simulators are on the list, keep one for a project's CI, change how long turns may take, and pair phones and iPads.
- **Agents take turns:** one line for the whole Mac. At most two agents at once, and never two of the same role.
- **Take Control:** take a simulator from an agent, after a question. The agent is told.
- **Move to Front:** put anyone who waits in line first.
- **Crashes:** one quiet line for each, and the report goes to the agent whose simulator it was. A switch turns off macOS's crash pop-ups.

The list starts empty. Add simulators in Settings. Hallkeeper never creates or deletes one. It erases one only when a QA agent asks for that, on a simulator it has at that moment.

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

## Crashes

When an app crashes in an agent's simulator, the menu shows one line, and that agent gets the report with its next answer from the command, even if its turn is over by then. The report goes to whoever had the simulator when it crashed.

If the same app crashes at the same place in its code three times in one story, you get one notification, and no more for that crash. macOS asks whether Hallkeeper may notify you when the first one comes. If you say no, the line in the menu still counts them.

### The switch for pop-ups

In Settings, "Turn off crash pop-ups for every app on this Mac" is off until you turn it on. macOS has only one such setting, for all your apps. While the switch is on, a crash of any other app, or in a simulator of yours, shows one line in the menu instead and goes to no agent.

Hallkeeper remembers the setting as it was and puts exactly that back when you turn the switch off or quit Hallkeeper. Open Hallkeeper again, and the switch does what it did before.

**Before you remove Hallkeeper,** quit it with the button in Settings. If it was deleted or stopped some other way, this puts macOS back to how a new Mac is:

```bash
defaults delete com.apple.CrashReporter DialogType; launchctl kickstart -k gui/$(id -u)/com.apple.ReportCrash
```

### What it reads and keeps

- It reads the reports in `~/Library/Logs/DiagnosticReports`, where macOS writes those of your apps and of simulators. It changes and deletes none, and sends nothing anywhere.
- History keeps only the one line. The agent's copy of the report waits in Hallkeeper's data folder until the agent has read it. Each agent gets at most the last five, and a crash that repeats counts as one.
- A report that no agent collects is deleted after 7 days.
- Crashes in unit tests count, also when the tests have no app. So do Apple's own apps, such as Safari.
- Background programs of iOS and macOS are left out. They stop dozens of times a day, mostly when a simulator shuts down. So are reports of something that an app survived.
- What crashed while Hallkeeper was closed still reaches the agent when you open it.

## For agents

Agents use one command, which is inside the app:

```bash
/Applications/Hallkeeper.app/Contents/Helpers/hallkeeper help
```

```text
hallkeeper ask --role qa --project Example --story 012 "Phone 1"
hallkeeper wait
hallkeeper done --passed
```

- **Ask** names the simulators, or none when the agent only builds. It gets all of them together, or a place in line.
- **Wait** ends by itself when the turn begins. An agent runs it in the background and does something else meanwhile.
- **Done** gives the turn back. Hallkeeper stops the turn's builds and shuts its simulators down.
- The others are `leave`, `list`, `restart`, `add`, `remove` and, for QA, `reset`.

A turn also ends when its time runs out (CI 15 minutes, Builder and Product 30, QA 60), when the agent's session closes, or when you take control. The agent hears why the next time it uses the command. An agent is known by its role, project and story, so a new session of the same one hears it too.

The command ends with 0 when it is done, 1 when something is refused, 2 when it doesn't understand, 3 when the agent is still in line, and 4 when Hallkeeper is closed.

A session is the Claude Code that ran the command. For any other agent it is the program that ran the command, so that program has to stay open for the whole turn.

### Keep a project's agents from skipping the line

Put this in the project's own `.claude/settings.json`. Hallkeeper never changes that file, or your personal Claude settings. Use the place where you keep the app.

```json
{
  "hooks": {
    "PreToolUse": [
      {
        "matcher": "^(Bash|Monitor|mcp__Claude_Code_iOS_Simulator__.*|mcp__computer-use__.*|mcp__xcode__.*|mcp__terminal__.*)$",
        "hooks": [
          {"type": "command", "command": "/Applications/Hallkeeper.app/Contents/Helpers/hallkeeper check", "timeout": 20, "onFailure": "block"}
        ]
      }
    ]
  }
}
```

Claude Code then asks Hallkeeper before each of these. Without a turn, it refuses a command that starts or uses a simulator or builds with Xcode, and tells the agent how to ask. With a turn, it refuses simulators that aren't part of it.

Creating, copying, deleting or renaming a simulator is always refused, with or without a turn: agents use one from the list. So is erasing one directly. QA erases one of its own with `hallkeeper reset`, which puts it on record. Xcode can also make copies to run tests side by side, so tests need `-parallel-testing-enabled NO`. Everything else goes on as before. `"onFailure": "block"` needs Claude Code 2.1.295 or later.

**To undo it,** delete that entry. Do this before you delete or move Hallkeeper: while the entry points to a command that isn't there, Claude Code blocks every shell command in the project.

**While Hallkeeper is closed,** the same commands stay blocked and the agent is told to ask you to open it. Nobody skips the line.

What it can't do:

- It reads the command, not what a script does. An agent that runs `./test.sh`, `make test` or `npm run ios`, where that calls `xcodebuild`, isn't stopped. The same goes for a script from a file or the web that is piped to a shell, for commands kept for later with `at` or `cron`, and for text that is changed on its way, such as with `base64`. Tests started inside Xcode can still make copies, if the project asks for them.
- It knows the usual forms of fastlane, Flutter, React Native, Expo, Capacitor, Cordova, Detox, Tuist, Carthage, CocoaPods and EAS. Of fastlane it sees only the lane's name: `fastlane test` or `fastlane ios build` need a turn, and `fastlane beta` passes, whatever it does. When such a tool picks a simulator without naming it, Hallkeeper may not notice, and it can't keep fastlane from making copies.
- It covers Claude Code in the Terminal. Some tools of the Claude desktop app may slip past it.
- Anyone who can edit the project's settings can turn it off. It keeps agents orderly, not out.

If the project's agents run in Claude Code's sandbox, the command can't reach Hallkeeper until you allow its file in the same settings, with your own home folder:

```json
{"sandbox": {"network": {"allowUnixSockets": ["/Users/you/Library/Application Support/Hallkeeper/agents"]}}}
```

### What Hallkeeper stops when a turn ends

Only `xcodebuild` processes that the agent's own session started after its turn began, and what those started. That includes one that its shell left behind, as with `xcodebuild … &`: macOS remembers who started a process and in which group, also when the shell is gone. Before each stop, Hallkeeper checks again that it is still the same process. It never touches Xcode itself, a build you started, or another session's.

When it can't be sure whose a build is, it leaves it running, names it in the menu, and tells the agent that it may still be running. That happens with:

- two turns in one session, or a second session started inside a command of the first;
- a build inside tmux or screen, which serve whoever connects to them;
- a build that was left behind just when Hallkeeper itself was closed or started again.

It doesn't see builds that an app such as Terminal or Xcode started, or builds of another user, such as with `sudo`. So it can't name them either.

### Who can use the command

The command reaches the app through a file in its data folder that only your user account can open. Nothing goes over a network. Any program you run yourself could use it too: it could take or give back turns in its own name, and see the list and who is in line. It can't see a screen, tap anything, end another session's turn, or take a simulator that is yours.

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

This runs every test, builds the app, and checks that the test hooks below aren't in it. Some tests start and stop small programs of their own, called `xcodebuild` and `claude`, in a temporary folder. It starts no simulator and shows nothing on the Mac's screen: the tests draw the real panel and windows without opening them, and fail if one shows.

Two tests crash an app of their own, one on the Mac and one in a simulator, and try macOS's real crash setting. They run only on GitHub's Mac. All other tests use made-up reports and a made-up setting.

Seven tests check where macOS puts the panel, the windows and the question before taking over, and how a switch looks when it moves. They show windows and a second key in the menu bar for about a minute, so here they only run when you ask for them. GitHub runs them every time:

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

## Release

A tag doesn't publish anything by itself. `scripts/release.sh`, run on a Mac with the tag checked out, builds the app, signs it, has Apple check it, and puts it on GitHub. That way no certificate or key is ever on GitHub. The top of the script says what it needs. `--dry-run` does everything except publishing.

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
| `--reports <folder>` | Reads crash reports there. A test build never reads the Mac's own, never changes its crash setting, and writes notifications to a file in its data folder |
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

`state` is `shutDown`, `starting`, `running` or `shuttingDown`. A simulator with `"moves": true` has a screen that never stops changing, one with `"staysUpright": true` has an app that doesn't turn with the device, and one with `"white": true` has a white screen. `role` is `builder`, `ci`, `qa` or `product`. Turns in a sample end when their time runs out, but have no session that could close.

A clock file. Every part is optional:

```json
{"now": "2027-01-04T09:00:00Z", "advance": 900, "asleep": 3600, "restart": "b"}
```

`now` is the time the app opened at. `advance` adds seconds that pass while the Mac is awake, and `asleep` adds seconds that pass while it sleeps. Changing `restart` looks like the Mac was restarted, the next time the app opens.

## How it is put together

- `HallkeeperCore` holds the rules. `Hall` is the only place that knows who has which simulator, and all input to a simulator goes through it.
- `HallkeeperSimulators` and `XcodeBridge` reach real simulators. Starting and shutting down use Apple's `simctl`. The picture and input use private parts of Xcode, so a new Xcode can break them. Input goes to the same service inside the simulator that Xcode's Device Hub uses, and the service confirms each tap and key. What it doesn't confirm isn't counted as input, and the window says so.
- `HallkeeperCommand` is the agents' command and the check before their commands. `HallkeeperAgents` is the app's side of it. Neither has rules of its own.
- `HallkeeperPhone` is the web server, the pairing and the page. It has no rules of its own: it asks `Hall`, like the panel does. The page is plain HTML, CSS and JavaScript, built into the app.
- `HallkeeperUI` is the panel and the live windows.
