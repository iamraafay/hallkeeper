Crash reports now reach the right agent, and Hallkeeper can keep macOS's crash pop-ups away. With this, every part of version 1 is in. It needs macOS 27 or later on a Mac with Apple silicon, and Xcode. It is signed and checked by Apple.

**New**
- When an app or a test crashes in an agent's simulator, the menu shows one quiet line. That agent gets the report the next time it uses the command, even if its turn is over.
- A switch in Settings turns off macOS's crash pop-ups. It covers every app on your Mac, and is off until you turn it on. When you quit Hallkeeper, macOS's setting is put back as it was. The [README](https://github.com/iamraafay/hallkeeper#crashes) says how to undo it by hand.
- When the same app crashes in the same function three times in one story, you get one notification, and no more for that crash.

**Not tried yet**
- The crash pop-up switch was tried on a test Mac with macOS 27, but not with a restart or a logout while it was on. The real notification, and macOS's question about allowing it, haven't been seen yet.
- An agent's turn on a real simulator, and stopping a real Xcode build.
- Live screens and taps haven't been tried again since releases are signed.
- Resetting a real simulator, which erases everything on it.
- A real iPhone over Tailscale.

**Good to know**
- Reports stay on your Mac. One that no agent collects is deleted from Hallkeeper after 7 days.
- Background programs of iOS and macOS that stop aren't shown, because that happens many times a day.
- Nothing changes for your agents until you turn on the blocking in a project, or tell them to use the command.
