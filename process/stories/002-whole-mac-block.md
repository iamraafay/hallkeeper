# 002 — One switch for every Claude agent on the Mac

Today each project has to add Hallkeeper's check to its own settings, and its agents have to ask for a turn themselves. With one switch in Settings, the check covers every Claude Code session on the Mac, and asks for the turn when an agent has none.

- **Status:** building, as a draft. Raafay asked for the block on 2027-01-02. The details below are proposed, and Raafay confirms them when reviewing this
- **Builds on:** [001](001-version-1.md), criteria 13 to 23. All of them still hold
- **Owner:** Raafay
- **Created:** 2027-01-02

## Acceptance criteria

### The switch

1. **Off until Raafay turns it on.** Settings has one switch for it. Installing, updating or opening Hallkeeper never turns it on or changes Claude Code's settings. Agents have no command for it.
2. **It says what it does first.** Before it is turned on, Settings says that it covers every Claude Code session on this Mac, that it needs an administrator's password, that it also checks Xcode's agent tools and computer use in the Simulator, that it turns off Claude's own simulator tools in the Claude desktop app, that Raafay can still use that app's simulator pane, and that the desktop app has to be quit and opened again to notice.
3. **macOS asks for the password.** Hallkeeper never sees it. If Raafay cancels, or something fails, nothing has changed, the switch shows the truth and a line says why.
4. **It needs a simulator on the list.** While the list is empty, the switch can't be turned on, and a line says why. If the list becomes empty later, the switch stays as it is and can still be turned off.
5. **Only its own files.** It adds one file of its own to Claude Code's settings for the whole Mac, and never changes or removes anyone else's. Turning it off removes everything it added.
6. **The switch shows what is really there.** If its files were changed or removed some other way, Settings says so and offers to put them right.
7. **Claude Code can always start.** The settings file is complete and valid at every moment, also if the Mac loses power halfway, and every user can read it.
8. **For everyone who uses this Mac.** Settings says so. Hallkeeper runs for one person at a time, so in an account where it isn't open, commands that need a turn are stopped, as in criterion 24.
9. **Turning it on or off in the middle.** Work that is already running is left alone, and the next command is checked. Turning it off ends no turn and no place in line: they carry on under the same rules.
10. **Is it working?** Settings shows when a command was last checked, or that none has been yet. If a device profile on the Mac makes Claude Code ignore the file, Settings says that the switch has no effect. Hallkeeper can't see settings that come from an organization's account, so the line about the last check is the only sign there.

### Asking by itself

11. **No turn yet.** When an agent without a turn runs a command that needs one, Hallkeeper asks for it, with exactly the simulators the command names. A build that needs no simulator gets a turn with none. The project is the name of the folder's repository, or of the folder. The role is Builder. An agent that is something else asks for itself first, as today.
12. **Free.** The command goes ahead once the simulator is ready. The agent is told which simulators it has, and how to give them back.
13. **Not free, or not ready in time.** The command is stopped. The agent is told its place in line, or that its simulator is starting, and to run `wait` and then the same command again. It keeps its place.
14. **Not on the list, not named, or kept for CI.** The command is stopped without taking a turn or a place, and the agent is told which simulators it can use.
15. **Never on a guess.** What nobody may do, such as creating, deleting or erasing a simulator, is refused as today, and no turn is asked for.
16. **One more simulator.** If a turn Hallkeeper asked for lacks a simulator that is free and nobody in line is waiting for, it is added. Otherwise the command is stopped, and the agent is told to give its turn back and ask for everything together. Nobody waits while holding a simulator.
17. **The agent's own request wins.** An agent with such a turn can still ask with its own role and story. That request replaces the automatic one.
18. **Two sessions of one project** each get a turn or a place of their own. Neither is refused because of the other, and never two Builders work at once. Helper agents share the turn of the session they belong to. Two commands at the same moment in one session lead to one turn.
19. **It ends by itself.** A turn Hallkeeper asked for ends after 10 minutes without a command that needs it and without a running build. Time asleep doesn't count. The normal time limits hold too. A turn an agent asked for itself works as before.
20. **It is on record.** The menu and History show that Hallkeeper asked for the turn.

### Claude's other ways to a simulator

21. **Xcode's own agent tools.** A tool that only builds is treated like a typed build. One that operates a device needs a turn with a simulator. One that runs the app or its tests goes where Xcode is set to, which Hallkeeper can't see. So it needs a turn the agent asked for itself, and an automatic one, for example from a build, doesn't count: the agent is told to ask for one itself, with the simulator Xcode is set to, or with none for the Mac. Tools that only read are let through.
22. **Computer use.** A step that names the Simulator app or Device Hub needs a turn with a simulator, and never gets an automatic one. Computer use in other apps is never stopped for lack of a turn.
23. **The Claude desktop app's simulator tools.** They are turned off with the switch. If they are still there, the check covers them too: only on a simulator the agent holds, named in the call.

### When Hallkeeper isn't there

24. **Closed.** Commands that need a turn are stopped, and the agent is told to ask Raafay to open Hallkeeper. Everything else goes on.
25. **Missing, broken or being updated.** The same. The part that checks is kept outside the app, so deleting the app never stops an agent's other commands. It belongs to the administrator, so an agent can't change it without the password. The settings never point to a part that isn't there, also halfway through turning the switch on or off.
26. **A broken check never stops other work.** If any part of the check is missing, damaged, crashes or takes too long, only commands that look like simulator or Xcode work are stopped. Everything else goes ahead, in every session. A small filter in the settings entry itself decides this, so it needs no other file. If even that filter fails, the command goes ahead, and Settings says that the block isn't working and offers to repair it.
27. **Quick.** A command that has nothing to do with simulators or Xcode isn't noticeably slower, and Hallkeeper isn't asked about it.
28. **Side by side.** A project that still has its own entry works as before, with one turn and no message twice.

## Later

- Stand-ins for `xcrun`, `simctl` and `xcodebuild`, which catch the same calls inside scripts
- A watch for simulators that were started without a turn
- Instead of turning off the desktop app's simulator tools, let an agent use them on the simulator it holds. It needs a try on a real Mac first, because the documentation doesn't say that checks see these tools

## Known limits

- If the filter in the settings entry fails itself, a simulator command can get through. Stopping everything instead could block every Claude session on the Mac.
- With computer use, only a step that names the Simulator app is seen. A later click that names no app isn't, and Hallkeeper can't tell which simulator it is for.
- If Xcode is set to another simulator than the one an agent said, Hallkeeper doesn't stop it. That simulator shows as “outside the line”.
- A script that starts a simulator isn't seen when its command doesn't say so. Neither are agents that aren't Claude.
- If an organization sends Claude Code settings through its account or a device profile, Claude Code uses those and ignores files like this one, unless they say otherwise.
- Not tested yet: whether the Claude desktop app reads its simulator setting from a separate file, and everything on a real Mac with real sessions.
- Deleting Hallkeeper doesn't remove the block. Turn the switch off first. The message an agent gets says how to remove it by hand.
