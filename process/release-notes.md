Hallkeeper is now signed and checked by Apple, so macOS no longer blocks a copy you download. Apart from that, it is the same as 0.2.0. It needs macOS 27 or later on a Mac with Apple silicon, and Xcode.

**Not fully tested yet**
- There has been no separate round of testing for this release. The automated tests passed for 0.2.0.
- Apple's check needs a stricter kind of signature. With it, Hallkeeper still reads the simulators, but live screens and taps haven't been tried again.
- Two real agents haven't shared a simulator yet. The rules were tested with made-up simulators and made-up commands, and with one real Claude Code session.
- Resetting a real simulator hasn't been tried. It erases every app and all data on that simulator, and only a QA agent can ask for it, in its own turn.

**New since 0.1.0**
- One line for all your projects. At most two agents at once, and never two of the same role. Agents ask for simulators on your list, wait, and give them back.
- A turn ends by itself when its time runs out, when the agent's session closes, or when you take control. Hallkeeper then stops the turn's Xcode builds and shuts its simulators down.
- In a Claude Code project where you turn on the blocking, agents can't start simulators or Xcode builds without a turn, and can never create, copy, delete, rename or erase a simulator by command. The [README](https://github.com/iamraafay/hallkeeper#for-agents) says how to turn it on, how to undo it, and what it can't see.
- You can change how long turns may take, in Settings.
- A menu bar icon that matches the app icon.
- On a phone or iPad on its side, the typing field stays in view while you type.

**Not in it yet**
- Crash reports

**Good to know**
- Nothing changes for your agents until you turn on the blocking in a project, or tell them to use the command.
- macOS asks once whether you want to open an app you downloaded. That is normal. If it says it couldn't check the app, it isn't this version.
- It hasn't been tried with a real iPhone over Tailscale yet.
