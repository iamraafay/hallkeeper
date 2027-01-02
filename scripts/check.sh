#!/bin/bash
# Builds the app and runs every test. Uses made-up simulators only, so it never touches a real one.
set -euo pipefail
cd "$(dirname "$0")/.."

swift test
scripts/build.sh

# The version people use must not have the test hooks. The test build must, or this check proves nothing.
release=$(swift build -c release --show-bin-path)/Hallkeeper
debug=$(swift build --show-bin-path)/Hallkeeper
for hook in "--sample" "--clock" "--pairing-link" "--reports" "Made-up screen"; do
  grep -qF -e "$hook" "$debug" || { echo "The check is out of date: \"$hook\" isn't in the test build." >&2; exit 1; }
  if grep -qF -e "$hook" "$release"; then echo "\"$hook\" is in the release build." >&2; exit 1; fi
done
# The agents' command has one of its own.
hook=HALLKEEPER_TEST_DATA
grep -qF -e "$hook" "$(dirname "$debug")/hallkeeper-command" || { echo "The check is out of date: \"$hook\" isn't in the test build." >&2; exit 1; }
if grep -qF -e "$hook" build/Hallkeeper.app/Contents/Helpers/hallkeeper; then echo "\"$hook\" is in the release build's command." >&2; exit 1; fi
echo "All good. The release build has no test hooks."
