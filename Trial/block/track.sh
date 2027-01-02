#!/bin/bash
# Which ways of watching see every simulator command, and what each one knows about it. Only for a throwaway Mac.
[ "$GITHUB_ACTIONS" = true ] || { echo "Only for GitHub's throwaway Mac."; exit 1; }
here=$(cd "$(dirname "$0")" && pwd)
real=/Applications/Xcode_27.2.app/Contents/Developer; fake=/Library/HallkeeperTrial/Developer; T=/tmp/track
unset DEVELOPER_DIR; before=$(xcode-select -p); rm -rf $T; mkdir -p $T/bin $T/ProjectA; touch $T/calls.log
say() { echo; echo "## $*"; }
DEVELOPER_DIR=$real xcrun clang -o $T/bin/claude "$here/claude.c" && DEVELOPER_DIR=$real xcrun clang -O2 -o $T/track "$here/track.c" || exit 1
say "The Mac"; sw_vers | tr '\n' ' '; DEVELOPER_DIR=$real xcodebuild -version | tr '\n' ' '; echo; file "$real/usr/bin/simctl" | cut -c1-160
device=$(DEVELOPER_DIR=$real xcrun simctl list devices available -j | python3 -c 'import json,sys
d=json.load(sys.stdin)["devices"]
print([x["udid"] for k in sorted(d) if "iOS-27" in k for x in d[k] if "iPhone" in x["name"]][-1])'); echo "simulator: $device"

say "Stand-ins that only write down"
cat > $T/standin <<'S'
#!/bin/bash
tool=${0##*/}; up=$PPID; from=""; while [ "$up" -gt 1 ] 2>/dev/null; do set_=$(ps -o ppid=,comm= -p $up); read -r next name <<<"$set_"; from="$from>${name##*/}"; up=$next; done
echo "$tool|$(date +%T)|$tool $*|folder=$PWD|marker=${CLAUDECODE:-0}|from=$from" >> /tmp/track/calls.log
DEVELOPER_DIR=REAL exec "REAL/usr/bin/$tool" "$@"
S
sed -i '' "s#REAL#$real#g" $T/standin
sudo mkdir -p $fake/usr/bin
for one in "$real"/*; do [ "${one##*/}" = usr ] || sudo ln -s "$one" $fake/; done
for one in "$real"/usr/*; do [ "${one##*/}" = bin ] || sudo ln -s "$one" $fake/usr/; done
for one in "$real"/usr/bin/*; do case ${one##*/} in simctl|xcodebuild) sudo cp $T/standin "$fake/usr/bin/${one##*/}"; sudo chmod 755 "$fake/usr/bin/${one##*/}";; *) sudo ln -s "$one" $fake/usr/bin/;; esac; done
sudo xcode-select -s $fake; echo "xcode-select: exit $?, now $(xcode-select -p)"

say "Start every way of watching"
$T/track 400 5 > $T/fast.log & fast=$!
$T/track 400 50 > $T/slow.log & slow=$!
$T/track 400 1000 > $T/second.log & second=$!
log stream --level debug --style compact --predicate 'process == "simctl" OR process == "xcodebuild" OR process == "com.apple.CoreSimulator.CoreSimulatorService" OR subsystem BEGINSWITH "com.apple.CoreSimulator"' > $T/unified.log 2>&1 & unified=$!
sudo sh -c "eslogger exec > $T/es.log 2> $T/es.err" & sleep 4
csl=~/Library/Logs/CoreSimulator/CoreSimulator.log; ls -la ~/Library/Logs/CoreSimulator 2>&1 | head; wc -l $csl 2>/dev/null

# Every command carries a tag, so each way of watching can be checked for it. All of them end at once: the app doesn't exist.
N=20; agent=$T/bin/claude; cd $T/ProjectA
what() { echo "simctl get_app_container $device tag.$1"; }
script() { printf '#!/bin/bash\n%s\n' "$1" > $T/s.sh; chmod +x $T/s.sh; }
echo "how long one takes: $( { /usr/bin/time -p "$real/usr/bin/simctl" get_app_container $device tag.none; } 2>&1 | grep real)"
for i in $(seq -w 1 $N); do
  xcrun $(what person$i) >/dev/null 2>&1
  CLAUDECODE=1 $agent "xcrun $(what agent$i)" >/dev/null 2>&1
  script "/usr/bin/xcrun $(what script$i)"; CLAUDECODE=1 $agent $T/s.sh >/dev/null 2>&1
  script "$real/usr/bin/$(what fullpath$i)"; CLAUDECODE=1 $agent $T/s.sh >/dev/null 2>&1
  CLAUDECODE=1 $agent "DEVELOPER_DIR=$real xcrun $(what devdir$i)" >/dev/null 2>&1
  CLAUDECODE=1 $agent "python3 -c 'import subprocess; subprocess.run(\"$real/usr/bin/$(what python$i)\".split())'" >/dev/null 2>&1
  CLAUDECODE=1 $agent "(nohup sh -c 'sleep 0.5; $real/usr/bin/$(what orphan$i)' >/dev/null 2>&1 &)"
  CLAUDECODE=1 $agent "$real/usr/bin/xcodebuild -version -scheme tag.build$i" >/dev/null 2>&1
done; sleep 2
echo "20 at the same moment"; for i in $(seq -w 1 $N); do "$real/usr/bin/simctl" get_app_container $device tag.burst$i >/dev/null 2>&1 & jobs_="$jobs_ $!"; done; wait $jobs_
"$real/usr/bin/simctl" boot $device; "$real/usr/bin/simctl" shutdown $device; sleep 3
kill $fast $slow $second $unified; sudo pkill eslogger; sleep 1

say "Caught, out of $N each"
printf '%-34s %8s %8s %8s %8s %8s %8s %8s\n' "" stand-in 5ms 50ms 1s unified simlog eslogger
for kind in person agent script fullpath devdir python orphan build burst; do
  row=""; for f in calls.log fast.log slow.log second.log unified.log SIM es.log; do [ $f = SIM ] && p=$csl || p=$T/$f; row="$row $(printf '%8s' "$(grep -ao "tag\.$kind[0-9]*" "$p" 2>/dev/null | sort -u | grep -c .)")"; done; printf '%-34s%s\n' "$kind" "$row"
done
say "What each one knows"
for kind in agent script fullpath orphan build; do grep -a "tag.${kind}07" $T/fast.log | tail -1 | cut -c1-420; done; echo; grep -a tag.script07 $T/calls.log | cut -c1-420
echo "-- unified log"; wc -l < $T/unified.log; grep -a tag. $T/unified.log | head -4 | cut -c1-400; echo ...; grep -ai "boot" $T/unified.log | head -6 | cut -c1-300
echo "-- CoreSimulator's own log"; tail -400 $csl 2>/dev/null | grep -ai "tag\.\|boot" | head -6 | cut -c1-400
echo "-- eslogger"; wc -l < $T/es.log; head -2 $T/es.err
say "Cost"; cat > /dev/null; for f in 5:fast 50:slow 1000:second; do echo "every ${f%%:*} ms:"; done
for ms in 5 20 50; do $T/track 10 $ms | grep END; done; ps -u $(id -u) | wc -l
say "Putting it back"; sudo xcode-select -s "$before"; xcode-select -p; sudo rm -rf /Library/HallkeeperTrial
