Agents taking turns works better in three ways. Hallkeeper needs macOS 27 or later on a Mac with Apple silicon, and Xcode. It is signed and checked by Apple.

**Fixed**
- Nobody overtakes the next agent in line while a simulator is being shut down and handed over to it.
- A build that an agent left running in the background is now stopped when its turn ends. If Hallkeeper can't be sure whose a build is, it leaves it running and says so, in the menu and to the agent.
- The blocking recognizes more ways of writing simulator commands, and tools that build with Xcode, such as fastlane and Flutter, where the command makes that plain. The [README](https://github.com/iamraafay/hallkeeper#for-agents) says what it still can't see.

**Not tried yet**
- Agents' turns were tested with two real Claude Code sessions, but with made-up simulators and builds. An agent's turn on a real simulator, and stopping a real Xcode build, haven't been tried.
- Live screens and taps haven't been tried again since releases are signed.
- Resetting a real simulator. It erases every app and all data on that simulator, and only a QA agent can ask for it, in its own turn.
- A real iPhone over Tailscale.

**Not in it yet**
- Crash reports

**Good to know**
- Nothing changes for your agents until you turn on the blocking in a project, or tell them to use the command. Try it in one project first.
- macOS asks once whether you want to open an app you downloaded. That is normal.
