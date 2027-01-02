#!/bin/bash
# Only for GitHub's Mac: crashes an app again and again, and says when macOS shows a window.
cd "$(dirname "$0")"
[ "${GITHUB_ACTIONS:-}" = true ] || exit 1
./build.sh
app=$PWD/../build/CrashTest.app; windows=$PWD/../build/windows; reports=~/Library/Logs/DiagnosticReports
seen() { "$windows" | grep -E "UserNotificationCenter|Problem Reporter|ReportCrash" | tr '\n' ' '; }
restart() { launchctl kickstart -k "gui/$(id -u)/com.apple.ReportCrash"; }
crash() { # label
  killall -9 UserNotificationCenter 2>/dev/null; sleep 3
  local before; before=$(seen); local n; n=$(ls $reports | grep -c CrashTest)
  local t=$SECONDS report=- window=-
  open -n "$app"
  for _ in $(seq 60); do
    [ "$report" = - ] && [ "$(ls $reports | grep -c CrashTest)" -gt "$n" ] && report=$((SECONDS-t))
    [ "$window" = - ] && [ "$(seen)" != "$before" ] && window="$((SECONDS-t)) $(seen)"
    sleep 0.5
  done
  echo "$1 | setting: $(defaults read com.apple.CrashReporter DialogType 2>/dev/null || echo absent) | left from before: ${before:-nothing} | report after: $report | window after: $window"
}
echo "== untouched, four times"; for i in 1 2 3 4; do crash "untouched $i"; done
echo "== restart only"; restart; for i in 1 2 3; do crash "restarted $i"; done
echo "== none"; defaults write com.apple.CrashReporter DialogType none; restart; for i in 1 2; do crash "none $i"; done
echo "== deleted"; defaults delete com.apple.CrashReporter DialogType; restart; for i in 1 2 3 4; do crash "deleted $i"; done
echo "== fresh app name"
sed -i '' 's/crashtest</crashtesttwo</' ../build/CrashTest.app/Contents/Info.plist
for i in 1 2; do crash "new id $i"; done
launchctl print "gui/$(id -u)/com.apple.ReportCrash" | grep -E "state|runs|throttl|exit"
