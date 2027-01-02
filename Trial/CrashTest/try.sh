#!/bin/bash
# Only for GitHub's Mac: crashes an app again and again, and says when macOS shows a window.
cd "$(dirname "$0")"
[ "${GITHUB_ACTIONS:-}" = true ] || exit 1
./build.sh
app=$PWD/../build/CrashTest.app; windows=$PWD/../build/windows; reports=~/Library/Logs/DiagnosticReports
seen() { "$windows" | grep -E "UserNotificationCenter|Problem Reporter|ReportCrash" | tr '\n' ' '; }
restart() { launchctl kickstart -k "gui/$(id -u)/com.apple.ReportCrash"; }
crash() { # label
  killall -9 UserNotificationCenter 2>/dev/null; sleep "${pause:-3}"
  local before; before=$(seen); local n; n=$(ls $reports | grep -c CrashTest)
  local t=$SECONDS report=- window=-
  open -n "$app"
  for _ in $(seq 50); do
    [ "$report" = - ] && [ "$(ls $reports | grep -c CrashTest)" -gt "$n" ] && report=$((SECONDS-t))
    [ "$window" = - ] && [ "$(seen)" != "$before" ] && window="$((SECONDS-t)) $(seen)"
    sleep 0.5
  done
  echo "$1 | setting: $(defaults read com.apple.CrashReporter DialogType 2>/dev/null || echo absent) | left from before: ${before:-nothing} | report after: $report | window after: $window"
}
xcrun swiftc -swift-version 5 prefs.swift -o ../build/prefs; prefs=$PWD/../build/prefs
crash "first"
for round in 1 2 3; do
  echo "== round $round: from inside an app, 3 s after the restart"
  "$prefs" none >/dev/null; restart; crash "app none"
  "$prefs" >/dev/null; restart; crash "app removed"
  echo "== round $round: from inside an app, at once"
  pause=0
  "$prefs" none >/dev/null; restart; crash "app none, at once"
  "$prefs" >/dev/null; restart; crash "app removed, at once"; crash "the next one"
  echo "== round $round: with defaults, at once"
  defaults write com.apple.CrashReporter DialogType none; restart; crash "defaults none, at once"
  defaults delete com.apple.CrashReporter DialogType; restart; crash "defaults removed, at once"; crash "the next one"
  pause=3
done
