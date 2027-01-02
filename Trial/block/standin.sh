#!/bin/bash
# Takes the place of simctl and xcodebuild. Records who called, then refuses an agent without a turn, or runs the real tool.
tool=$(basename "$0"); real=$(cat /tmp/block/real)
chain=""; pid=$PPID; agent=no
while [ "$pid" -gt 1 ] 2>/dev/null; do
  path=$(ps -o comm= -p "$pid"); chain="$chain > ${path##*/}"
  case "$path" in */claude) agent=parent;; esac
  pid=$(ps -o ppid= -p "$pid" | tr -d ' ')
done
[ $agent = no ] && [ -n "$CLAUDECODE" ] && agent=marker
echo "$tool $* | agent=$agent | from$chain" >> /tmp/block/calls.log
if [ $agent != no ] && [ ! -e /tmp/block/turn ]; then echo "Hallkeeper: you have no turn. You are number 1 in line." >&2; exit 75; fi
DEVELOPER_DIR=$real exec "$real/usr/bin/$tool" "$@"
