#!/bin/bash
# Tries, on a throwaway Mac, what can block and redirect simulator commands. Never run it on a Mac someone uses:
# it changes which Xcode the whole Mac uses.
[ "$GITHUB_ACTIONS" = true ] || { echo "Only for GitHub's throwaway Mac."; exit 1; }
here=$(cd "$(dirname "$0")" && pwd)
real=${1:-/Applications/Xcode_27.2.app/Contents/Developer}; fake=/Library/HallkeeperTrial/Developer
unset DEVELOPER_DIR; before=$(xcode-select -p)
mkdir -p /tmp/block && echo "$real" > /tmp/block/real && : > /tmp/block/calls.log
say() { echo; echo "## $*"; }
try() { local name=$1; shift; : > /tmp/block/calls.log; local out code; out=$("$@" 2>&1); code=$?; echo "[$name] exit $code, stand-in called $(grep -c . /tmp/block/calls.log) time(s)"; echo "$out" | head -3 | cut -c1-200 | sed 's/^/    /'; sed 's/^/    call: /' /tmp/block/calls.log | head -4 | cut -c1-300; }
now() { python3 -c 'import time; print(time.time())'; }

say "The Mac"; sw_vers | tr '\n' ' '; echo; echo "selected before: $before"
DEVELOPER_DIR=$real xcodebuild -version | tr '\n' ' '; echo; DEVELOPER_DIR=$real xcrun --find simctl
ls "$real" "$real/usr" | tr '\n' ' '; echo; file "$real/usr/bin/simctl" "$real/usr/bin/xcodebuild" | cut -c1-200

say "A developer folder with stand-ins, everything else linked to the real one"
sudo mkdir -p $fake/usr/bin
for one in "$real"/*; do [ "$(basename "$one")" = usr ] || sudo ln -s "$one" $fake/; done
for one in "$real"/usr/*; do [ "$(basename "$one")" = bin ] || sudo ln -s "$one" $fake/usr/; done
for one in "$real"/usr/bin/*; do case $(basename "$one") in simctl|xcodebuild) ;; *) sudo ln -s "$one" $fake/usr/bin/;; esac; done
for tool in simctl xcodebuild; do sudo cp "$here/standin.sh" $fake/usr/bin/$tool; sudo chmod 755 $fake/usr/bin/$tool; done
sudo xcode-select -s $fake; echo "xcode-select accepted it: exit $?, now $(xcode-select -p)"
mkdir -p /tmp/block/bin
DEVELOPER_DIR=$real xcrun clang -o /tmp/block/bin/claude "$here/claude.c" && DEVELOPER_DIR=$real xcrun clang -O2 -o /tmp/block/watch "$here/watch.c" || exit 1

say "A person's calls: they should pass"
try "xcrun simctl" xcrun simctl help
try "/usr/bin/xcrun simctl" /usr/bin/xcrun simctl help
try "/usr/bin/xcodebuild" /usr/bin/xcodebuild -version
try "python" python3 -c 'import subprocess; print(subprocess.run(["/usr/bin/xcrun","simctl","help"],capture_output=True,text=True).stdout[:60])'

say "An agent's calls without a turn: they should be refused"
printf '#!/bin/bash\n/usr/bin/xcrun simctl list devices\n' > /tmp/block/hidden.sh; chmod +x /tmp/block/hidden.sh
agent=/tmp/block/bin/claude
try "xcrun simctl" $agent 'xcrun simctl list devices'
try "full path in a script" $agent /tmp/block/hidden.sh
try "xcodebuild" $agent '/usr/bin/xcodebuild -version'
try "path from xcode-select" $agent '$(xcode-select -p)/usr/bin/simctl help'
try "node or python" $agent "python3 -c 'import os; os.system(\"xcrun simctl help\")'"
: > /tmp/block/calls.log; CLAUDECODE=1 $agent '(nohup sh -c "sleep 1; xcrun simctl help" >/dev/null 2>&1 &)'; sleep 4; echo "[left behind, with Claude Code's marker]"; sed 's/^/    call: /' /tmp/block/calls.log
: > /tmp/block/calls.log; $agent '(nohup sh -c "sleep 1; xcrun simctl help" >/dev/null 2>&1 &)'; sleep 4; echo "[left behind, without a marker]"; sed 's/^/    call: /' /tmp/block/calls.log
say "Ways around the stand-in"
try "the real tool's own path" $agent "$real/usr/bin/simctl help"
try "DEVELOPER_DIR set to the real Xcode" $agent "DEVELOPER_DIR=$real xcrun simctl help"
say "The same agent with a turn"; touch /tmp/block/turn
try "xcrun simctl" $agent 'xcrun simctl help'; rm /tmp/block/turn

say "Does other work go on as usual?"
try "git" git --version; try "clang path" xcrun --find clang; try "SDK path" xcrun --sdk iphonesimulator --show-sdk-path
mkdir -p /tmp/block/pkg && cd /tmp/block/pkg && swift package init --type library --name Small >/dev/null 2>&1; 
try "swift build" swift build; try "swift test" swift test
device=$(DEVELOPER_DIR=$real xcrun simctl list devices available -j | python3 -c 'import json,sys
d=json.load(sys.stdin)["devices"]
print([x["udid"] for k in sorted(d) if "iOS-27" in k for x in d[k] if "iPhone" in x["name"]][-1])'); echo "simulator: $device"
start=$(now); try "build and test on a simulator, by a person" xcodebuild -scheme Small -destination "id=$device" -parallel-testing-enabled NO -derivedDataPath /tmp/block/dd1 -quiet test; python3 -c "import time; print('    took %.0f s' % (time.time()-$start))"
DEVELOPER_DIR=$real xcrun simctl shutdown "$device" 2>/dev/null
start=$(now); for i in 1 2 3 4 5 6 7 8 9 10; do DEVELOPER_DIR=$real xcrun simctl help >/dev/null 2>&1; done; mid=$(now); for i in 1 2 3 4 5 6 7 8 9 10; do xcrun simctl help >/dev/null 2>&1; done; python3 -c "import time; print('one call: %.0f ms real, %.0f ms through the stand-in' % (($mid-$start)*100, (time.time()-$mid)*100))"

say "The watchdog, for calls that go around the stand-in"
for every in 10 100; do
  /tmp/block/watch see 12 $every 0 > /tmp/block/w.log & sleep 1
  for i in $(seq 1 20); do "$real/usr/bin/simctl" help >/dev/null 2>&1; done
  for i in $(seq 1 5); do "$real/usr/bin/xcodebuild" -version >/dev/null 2>&1; done
  wait %1 2>/dev/null || wait; echo "every $every ms: $(grep -c 'see simctl' /tmp/block/w.log) of 20 simctl, $(grep -c 'see xcodebuild' /tmp/block/w.log) of 5 xcodebuild; $(tail -1 /tmp/block/w.log)"
done
state() { DEVELOPER_DIR=$real xcrun simctl list devices | grep "$device" | sed 's/.*(\([A-Za-z ]*\)) *$/\1/'; }
say "Pausing a start of a simulator"
/tmp/block/watch hold 14 10 6 > /tmp/block/w.log & sleep 1
start=$(now); "$real/usr/bin/simctl" boot "$device" & boot=$!; sleep 4; kill -0 $boot 2>/dev/null && echo "still paused after 4 s"; wait $boot; echo "boot ended with $? after $(python3 -c "import time; print(round(time.time()-$start,1))") s"; wait; cat /tmp/block/w.log; echo "state: $(state)"
"$real/usr/bin/simctl" shutdown "$device" 2>/dev/null; sleep 2
say "Stopping a start of a simulator"
/tmp/block/watch stop 6 10 0 > /tmp/block/w.log & sleep 1; "$real/usr/bin/simctl" boot "$device"; echo "boot ended with $?"; wait; cat /tmp/block/w.log; echo "state: $(state)"; "$real/usr/bin/simctl" shutdown "$device" 2>/dev/null
build() { DEVELOPER_DIR=$real "$real/usr/bin/xcodebuild" -scheme Small -destination "id=$device" -parallel-testing-enabled NO -derivedDataPath $1 -quiet test; }
say "Pausing a build and test"
/tmp/block/watch hold 15 10 8 > /tmp/block/w.log & start=$(now); sleep 1; build /tmp/block/dd2 2>&1 | tail -3; echo "ended with ${PIPESTATUS[0]} after $(python3 -c "import time; print(round(time.time()-$start,1))") s"; wait; cat /tmp/block/w.log
say "Stopping a build halfway, then building again in the same folder"
build /tmp/block/dd3 > /tmp/block/half.log 2>&1 & half=$!; sleep 5; pkill -TERM -x xcodebuild; wait $half; echo "stopped build ended with $?"; tail -2 /tmp/block/half.log
build /tmp/block/dd3 2>&1 | tail -3; echo "the next build ended with ${PIPESTATUS[0]}"

say "Apple's own event log, without a permission from Apple"
sudo sh -c 'eslogger exec > /tmp/block/es.log 2>/tmp/block/es.err & p=$!; sleep 3; '"$real"'/usr/bin/simctl help >/dev/null; sleep 2; kill $p'; echo "events: $(wc -l < /tmp/block/es.log), with simctl: $(grep -c 'usr/bin/simctl' /tmp/block/es.log)"; head -2 /tmp/block/es.err

say "Putting it back"; sudo xcode-select -s "$before"; xcode-select -p; sudo rm -rf /Library/HallkeeperTrial
