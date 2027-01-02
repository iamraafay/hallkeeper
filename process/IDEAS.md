# Ideas

The tracker: every idea, request, story and decision, and where each one stands. Anyone can read it. During a story, only the coordinator edits it.

Never put hidden tests here, or hints about them, because the Builder may read this file.

**Statuses:** `idea` → `drafting` → `needs approval` → `locked` → `building` → `testing` → `merged` → `released`, or `parked` or `dropped`, with a reason.

A factory rule or process change uses `Trial` for the next 1 to 2 stories, then `Adopted` if its measure improved, or `dropped` with a note saying why. A hygiene rule the owner requires is recorded as `Adopted`, with the reason `owner requirement`. When you commit the tracker, follow the Git rules in [AGENTS.md](../AGENTS.md).

## Waiting for the owner

Approvals and decisions only the owner can make. Remove a line once it's settled, and record the decision below.

| Since | What's needed | Story or idea |
|---|---|---|

## Stories

In build order.

| Story | Status | File | QA results | Pull request | Notes |
|---|---|---|---|---|---|
| 001 Version 1 | building | [001](stories/001-version-1.md) | | [Step 2](https://github.com/iamraafay/hallkeeper/pull/1), [phone page](https://github.com/iamraafay/hallkeeper/pull/2), [step 3](https://github.com/iamraafay/hallkeeper/pull/7) | Step 1, the trial, is done: [results](https://github.com/iamraafay/hallkeeper/blob/live-screen-trial/Trial/README.md). Step 2, the menu and live screens, is merged. Step 4, the phone page, is merged too, ahead of step 3. The first build to try, [v0.1.0](https://github.com/iamraafay/hallkeeper/releases/tag/v0.1.0), has both, and says when Xcode or the simulators are missing. Step 3, agents taking turns, is merged and in [v0.2.0](https://github.com/iamraafay/hallkeeper/releases/tag/v0.2.0). [v0.2.1](https://github.com/iamraafay/hallkeeper/releases/tag/v0.2.1) is signed and checked by Apple. QA then found two problems with made-up simulators, [both fixed](https://github.com/iamraafay/hallkeeper/pull/9) in [v0.2.2](https://github.com/iamraafay/hallkeeper/releases/tag/v0.2.2). Raafay chose to skip the test on a real Mac with real simulators, and to find out by using it. Step 5, [crashes](https://github.com/iamraafay/hallkeeper/pull/10), the last one, passed QA with made-up reports |
| 002 One switch for every Claude agent on the Mac | building | [002](stories/002-whole-mac-block.md) | | | Raafay asked for the block on 2027-01-02. The details wait for Raafay's review. Not part of 0.3.0 |

## Ideas

One line each, before there's a story. Move a line to Stories when its story is started.

| Idea | Status | Why | Added |
|---|---|---|---|
| Factory view: stories moving from Builder to CI to QA to approval | idea | See the whole factory working in one place | 2026-12-31 |
| Slim switch for each simulator, inspired by [SimSlim](https://github.com/MobAI-App/simslim) (MIT). It turns off background services that tests rarely need, and can be undone | idea | Less memory for each simulator, so more can run at once. Push notifications, purchase tests and universal links stop working while it is on, so the switch has to say so. Planned after agents take turns | 2027-01-01 |
| Pinch on live screens, from the Mac and the phone page, inspired by [AXe Mirror](https://www.axe-cli.com/mirror) | idea | Maps and photos need two fingers. Planned after agents take turns | 2027-01-01 |
| Look into connecting away from home without Tailscale, as AXe Mirror does | idea | Nothing extra to install. Only to look into: the decision for version 1 is still Tailscale only | 2027-01-01 |

## Process trials

At most 1 to 2 process changes per story. A Trial lasts 1 to 2 stories.

| Rule | Problem | Measure | Trial stories | Status |
|---|---|---|---|---|

## Decisions

Newest first. Include ideas that were turned down, and why. Include process rules that were dropped, and why.

| Date | Decision | Why |
|---|---|---|
| 2027-01-01 | The phone page works only through Tailscale, even at home | On plain Wi-Fi, someone with the right tools could watch the screens and control the simulators |
| 2027-01-01 | Accept that an agent in the Claude desktop app may slip past the line | Blocking there is untested. The other way would probably turn off Claude's own simulator panel for Raafay |
| 2027-01-02 | Step 3 is released before QA tests it | Raafay wants to try it. The release notes say what hasn’t been tested |
| 2027-01-01 | Step 2 is merged | QA passed it, and Raafay approved it |
| 2026-12-31 | Build version 1, one pull request for each step | The trial's live screen, control and crash setting worked |
| 2026-12-31 | The repository is public | Raafay is building in public |
| 2026-12-31 | Checks are designed so Raafay doesn't have to be at the Mac | The app exists so Raafay can be away from it |
| 2026-12-31 | Hallkeeper is the name | Raafay's choice. Two tiny unrelated GitHub projects use it |
| 2026-12-31 | Build our own app, inspired by SimDeck and xq | It can grow into a wider Mac companion |
| 2026-12-31 | Hallkeeper never needs Claude to be open | Raafay wants to use it directly |
