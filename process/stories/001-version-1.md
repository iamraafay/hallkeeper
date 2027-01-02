# 001 — Version 1

A Mac menu bar app that does two things in one place. Like SimDeck, it lets you see and control your simulators, on the Mac and from your phone. Like xq, it makes AI agents take turns with them and cleans up after them. It is our own app, and you never need Claude to use it.

- **Status:** building
- **Name:** Hallkeeper (see Names)
- **Platform:** a native Mac app, a private web page it serves to your phone, and a small command that agents use
- **Supported devices:** your Mac on macOS 27 or later, and Safari on your iPhone and iPad
- **First project to use it:** one of Raafay’s own apps
- **Owner:** Raafay
- **Created:** 2026-12-31
- **Approved:** 2026-12-31
- **Approved prototype:** a clickable version, kept private
- **QA results:** none yet

## What we take from each

|  | In version 1 | Left out |
| --- | --- | --- |
| **Like SimDeck** | Live simulator screens on the Mac and on your phone. Tap, swipe, type, Home and rotate. Start and shut down. Screenshots. Pairing a phone with a QR code | Android, a phone app of its own, the VS Code view, screen recordings, logs, test scripts, tools that inspect an app’s screen, erasing a simulator by hand, installing apps by hand |
| **Like xq** | One line for the whole Mac, turns, time limits, moving someone to the front, cleanup after a crash, a history | Choosing between scheduling policies, agents managing each other’s turns |
| **Our own** | A simulator only CI uses, no crash pop-ups, and crash reports sent to the right agent | The factory view and other companion jobs, which come later |

## Decisions for Raafay

Raafay approved all of these. The crash setting is checked with Raafay once more before the Mac’s setting changes.

| # | Decision | Recommendation |
| --- | --- | --- |
| 1 | What is it called? | Hallkeeper |
| 2 | May the app turn off macOS crash pop-ups? The setting covers every app on your Mac, not only simulators | Yes, with a switch in the menu. Crashes of your other apps still appear there as a quiet line |
| 3 | What happens if you take control of a simulator an agent is using? | The app asks you to confirm, then ends the agent’s turn and tells it why |
| 4 | How does your phone connect? | Through Tailscale, a private network app on both devices, at home and away. Nothing is opened to the internet |
| 5 | Are these time limits right? | CI 15 minutes, Builder 30, QA 60. They are guesses, to adjust after real runs |
| 6 | Public or private repository? | Public, since you are building in public |

## Problem

Several agents share one Mac, and none of them knows what the others are doing. Two can pick the same simulator, a crashed agent can leave one running, and crash pop-ups land on Raafay’s screen. Raafay can’t see who is using what, can’t watch a simulator when away from the Mac, and sorts out problems by hand.

## Target user

Raafay, running the factory’s Builder, CI and QA for one or more Apple projects on one MacBook Pro.

## Demo

Raafay opens the page on an iPhone and sees two simulators live, labelled “QA, Example” and “CI, Example”. Raafay taps a third, free one and uses an app on it. Back on the Mac, the menu shows all three and who is waiting next.

## What changes

- **On the Mac:** the menu bar lists every simulator, who has it and who is waiting. Clicking one opens its live screen.
- **On the phone:** the same list and the same live screens, in Safari.
- **For agents:** they ask for a turn, get named simulators or a place in line, and give them back when done.
- **When something goes wrong:** the app takes the simulators back, keeps the pop-up away and sends the report to the agent.

## Acceptance criteria

### Seeing and controlling

1. **The list.** The menu shows every simulator on the app’s list with one status: Free (shut down), Free and kept for CI, Yours, In use, or Outside the line. In use also shows the role, project, story and minutes left. A running turn with no simulator has its own line, “Building”, with the same details. Raafay can’t end that turn: it ends when the agent finishes, its session ends or time runs out. Everyone waiting is listed below, in order, with the simulators they need, or “Needs no simulator”.
2. **Live screen.** Clicking a running simulator opens a window with its live screen. A change on the simulator shows there within 1 second.
3. **Control.** On a simulator that is Raafay’s, Raafay can tap, swipe, type, press Home, rotate and take a screenshot. On the Mac, Raafay types on the Mac’s keyboard. On the phone, a Keyboard button opens the phone’s keyboard.
4. **Start and Done.** Raafay can start any free simulator except a CI one, and it becomes Raafay’s. Done shuts it down and frees it.
5. **Watching is harmless.** While Raafay watches an agent’s simulator, nothing Raafay taps or types reaches it, and the agent’s turn carries on.
6. **Taking over.** To control a simulator an agent is using, except a CI one, Raafay presses Take Control and confirms. The question names the agent and the other simulators it will lose. The chosen simulator keeps running and becomes Raafay’s, the agent’s turn ends, and its other simulators are shut down and freed. If that turn ends before Raafay confirms, no other agent’s turn is ended.
7. **Raafay’s turn.** Raafay never waits in line for a free simulator, can hold several, and doesn’t use up an agent’s place. Closing the window or losing the phone’s connection doesn’t end it. Done ends it. Each simulator also has its own 15 minutes: with no input to it from the Mac or the phone in that time, it is shut down and freed, as if Raafay had pressed Done. Time the Mac spends asleep doesn’t count.
8. **Without Claude.** Everything in this section, and the next, works with Claude closed.

### From the phone

9. **Same thing, smaller.** In Safari on iPhone and iPad, Raafay gets the same simulators and statuses, Building turns, live screens, controls, Take Control, the line and Move to Front. History, Settings and crashes are only on the Mac. A change on the simulator shows within 2 seconds on the home Wi-Fi, through Tailscale. Screenshots are saved to the Mac’s Desktop.
10. **Pairing.** A new device gets in only by scanning a QR code shown on the Mac. Each code works once and expires after 5 minutes. Raafay can remove a device from Settings. It loses access at once, including any live screen it has open, and a simulator it was controlling stays Raafay’s.
11. **Private.** Simulators and screens go only to paired devices, over Tailscale, at home too. On the plain home network the page isn’t there at all. Any other device on Raafay’s Tailscale network sees only how to pair.
12. **Mac not reachable.** Within 10 seconds of losing the Mac, the page says so, shows when the Mac was last seen and stops taking taps. It comes back by itself when the Mac does.

### Agents take turns

13. **One line for the whole Mac.** Every project’s agents wait in the same line, and a simulator never has two holders.
14. **Two agent turns at once, never two of the same role.** One CI and one QA can work side by side. A Builder takes a free place, or waits. So does Product, the agent that checks a build before Raafay sees it. (Added on 2027-01-02, with step 3.)
15. **Who goes first.** A waiting CI run goes before Builder, QA and Product. After that, it is first come, first served. Anyone Raafay moves to the front stays ahead of everyone, including CI runs that join later. The latest move goes first.
16. **No needless waiting.** If the first in line can’t start yet, a later one may, unless it would take a simulator the earlier one is waiting for. A simulator that is being shut down or handed over counts as ready: its place is held for the one whose turn is next, so nobody overtakes in those seconds. (Made clear on 2027-01-02.)
17. **Asking.** Agents ask for simulators by name, from the list, or for a turn with none when they only need to build. An agent that asks for two gets both together, and holds neither while it waits. It is told within 10 seconds of its turn beginning, and it can leave the line. A request that can never be met, such as another project’s CI simulator, is refused at once with the reason.
18. **Hallkeeper starts them and shuts them down.** When a turn begins, the app starts its simulators and gives the agent their names. If one shuts down during the turn, the turn continues and the agent can ask for it to be started again. However a turn ends, the app stops its builds and tests and shuts down its simulators, except one Raafay has taken over.
19. **Time limits.** CI gets 15 minutes, Builder and Product 30, and QA 60. At the limit, the turn ends. Time the Mac spends asleep doesn’t count. Raafay can change the limits in Settings, 5 minutes at a time and never below 5, and a change also applies to running turns.
20. **Crashed agents.** If an agent’s session is closed, quits or crashes, its turn or its place in line ends within a minute, not counting sleep. If the session is open but stuck, the time limit ends the turn.
21. **The agent is told.** An agent whose turn or place was ended learns that, and why, the next time it uses the command.
22. **Skipping the line is blocked.** In a Claude Code project that uses the app, a direct command to start a simulator or an Xcode build without a turn, or on a simulator outside its turn, is refused, with a note on how to ask for one. Every Xcode build needs a turn, even one that uses no simulator. A command that creates or copies a simulator is always refused, with or without a turn: agents ask for one from the list. (Added by Raafay on 2027-01-01.) A command that deletes, renames or erases a simulator is always refused too. QA erases one only by asking Hallkeeper to reset it. (Added on 2027-01-02, with step 3.)
23. **Agents have a short list of actions.** They can ask for a turn, leave the line, give a turn back, restart a simulator they hold, see the list, and add or remove simulators on it. QA can also reset a simulator it holds. Nothing else.

### Looking after simulators

24. **Raafay and agents pick them.** Agents get only simulators on the app’s list. Raafay and agents can add one that is already on the Mac, or remove one from the list. Removing it doesn’t delete it. Nobody can remove a simulator that is in use, Raafay’s, outside the line or being waited for. If one is deleted in Xcode, it leaves the list. An agent using it is told and keeps its turn. A request waiting for it is cancelled, and that agent is told why. Names on the list are unique: adding a second simulator with the same name is refused, with the reason. Settings shows each one’s iOS version.
25. **CI has its own.** Each project can have one CI simulator. Only Raafay can choose it, in Settings. Only that project’s CI gets it, and Raafay can watch it but not control it. Raafay can’t change who a simulator is kept for while it is in use, Raafay’s, outside the line or being waited for, or while the project’s current CI simulator is.
26. **Nothing is created or deleted.** The app has no way to do either, and it never touches a real device.
27. **QA decides about leftover data.** The app never clears data by itself. QA can ask it to reset a simulator that QA holds, which erases every app and all data on it.
28. **Started some other way.** Any simulator running on this Mac that the app didn’t start, and that neither an agent nor Raafay holds, is shown as “outside the line”, even if it isn’t on the app’s list. Raafay can watch it but not control it, and the app doesn’t hand it out or shut it down. Once it is shut down, a listed one becomes free and an unlisted one disappears. An agent waiting for one sees that as the reason.

### Crashes

29. **No pop-ups.** With the switch on, a crash doesn’t put a window on the Mac’s screen. Turning it off brings macOS’s normal behavior back. It is off until Raafay turns it on. When Raafay quits Hallkeeper, macOS’s own windows are back, and the switch works again when it opens. If Hallkeeper is stopped some other way, they stay hidden until it opens again. (Made clear on 2027-01-02. Raafay confirms it when reviewing step 5.)
30. **The right agent gets the report.** When an app crashes in an agent’s simulator, the menu shows one line, and that agent gets the report the next time it uses the command, even if its turn has ended. With the switch on, a crash of any other app, or in Raafay’s own simulator, shows one line and goes to no agent. Background programs of iOS and macOS are left out, because they stop many times a day without harm. Tests and Apple’s own apps, such as Safari, count. A report nobody collects is deleted after 7 days. (Made clear on 2027-01-02. Raafay confirms it when reviewing step 5.)
31. **Raafay hears only about repeats.** When the same app crashes at the same place in its code three times in one story, Raafay gets one notification, and no more for that crash. The same place means the same function.

### The record

32. **Every event is kept.** Who asked, waited, moved to the front, started, finished, was stopped, was reset or crashed, who added or removed a simulator, when Raafay changed who one is kept for, when Raafay started, took over or finished with one, and when a phone was paired or removed. Each has its time and, where they apply, its project, role, story, simulators and “passed” or “failed”.
33. **It stays on the Mac.** It holds no code, conversations or screenshots. For a crash it keeps only the one-line summary. The report itself waits outside the record until the agent has read it, for 7 days at most.
34. **Restarts.** While the app is closed, turns keep their simulators, time keeps counting and no new turn begins. The agents’ command says the app is closed. Reopening it loses no turn, no place in line and no simulator of Raafay’s, and ends anything that ran out of time. Restarting the Mac clears all turns and places, tells those agents, and keeps the record.
35. **History.** Raafay can read the record in the menu, newest first.

## What stays the same

- Claude’s own question, “Let Claude see and control this simulator?”, always comes to Raafay. The app never answers it. Reusing the same simulators should make it rare.
- Each project’s testing rules, such as keeping an app muted.
- Raafay’s own use of Xcode.

## Claude’s own simulator panel

Claude’s panel shows the same Xcode simulators, so Hallkeeper sees them too. It can’t control the panel.

- **The rule for agents:** ask Hallkeeper first, then tell Claude to use the simulator they were given, by name. Version 1 is built on this rule.
- **Why Hallkeeper starts them:** Claude shuts down simulators it started itself once they go unused, but not ones started outside Claude.
- **The risk:** with no name, Claude picks a running simulator that no other Claude session is using, or starts another. Once it finishes responding, another session can take the same one. If a simulator is named, Claude uses it even if another session is using it. Claude in the Terminal reaches simulators another way, through computer use.
- **Tested in the first trial:** blocking works in Claude in the Terminal. In the Claude desktop app it couldn’t be tested.
- **Decided by Raafay on 2027-01-01:** factory agents run in Claude in the Terminal. An agent in the Claude desktop app may slip past, and a simulator it starts shows as “outside the line”.

## Later

The factory view: stories moving from Builder to CI to QA to approval. Then other companion jobs. The menu has sections, and Simulators is the first. The record can hold other kinds of events, so these get added without starting over.

## Known limits

- **Live screens and touch are the hardest part.** I know of no official Apple tool that sends taps to a simulator, so a new Xcode could break this. SimDeck shows it can be done. We try it first, before building the rest.
- **Blocking isn’t airtight.** A simulator started without a turn shows as “outside the line”, but an agent that uses a simulator someone else holds may not be noticed.
- **The crash setting is unproven on macOS 27.** Guides disagree on its exact value, so the first trial tests it, after asking Raafay. If no setting works, criterion 29 goes back to Raafay.
- **The phone needs the Mac awake.**

## Needed around it

- **A factory change, as its own story.** The factory’s rules still say each role has its own cloud Mac and that roles never share one. They need to allow one shared Mac, and to say: release before committing, and release before stopping to ask a question.
- **CI on this Mac.** It isn’t set up yet. The CI criteria still apply now, to any agent that asks as CI.

## Verification gate

- [ ] Unit and integration tests pass in CI
- [ ] QA: every acceptance criterion works
- [ ] Product: the build is what Raafay meant
- [ ] Live check: one real story from another project goes from Builder to QA using only the app, while Raafay watches from the phone

**Build order,** each its own pull request:

1. A small trial: one simulator, live in a window, that responds to taps, plus tests of blocking Claude’s simulator tools and of the crash setting
2. The menu, the list and the live screens on the Mac
3. Agents taking turns, and the record
4. The phone page
5. Crashes

## Names

Checked with a web search and a GitHub search. This isn’t a trademark check, and the App Store couldn’t be searched directly.

| Name | Why it fits | What already uses it |
| --- | --- | --- |
| **Hallkeeper** (chosen) | The person who looks after a building and its keys. Works for simulators and for a wider companion | Two tiny unrelated projects on GitHub |
| Stationmaster | Runs the traffic and sees every train. Best fit for the factory view | A few small projects, including ham radio software |
| Bellhop | Friendly, and hands over keys | An Azure tool and an underwater sound simulator |
| SimKeeper | Clear for version 1, too narrow later | Several small projects, including some for phone SIM cards |

## Sources

- SimDeck (Apache 2.0 licence): [what it does](https://simdeck.sh/guide/), [pairing and remote access](https://simdeck.sh/guide/lan-access), [how it works](https://simdeck.sh/guide/architecture)
- [xq](https://github.com/freddi-kit/xq) (MIT licence). If code is ever copied from either project, its licence notice stays
- [Claude’s iOS simulator guide](https://code.claude.com/docs/en/desktop-ios-simulator): when Claude asks for permission, and how it picks simulators
- [Guide to the macOS crash setting](https://trymainspring.com/blog/disable-crash-reporter-mac), and [Blender’s use of a different value](https://projects.blender.org/infrastructure/blender-projects-platform/issues/100)
