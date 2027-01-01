#!/usr/bin/python3
"""PreToolUse hook: refuses to start simulators or Xcode builds for an agent with no turn.
In this trial nobody ever has a turn. Exit code 2 blocks the call; stderr is what the agent reads."""
import json, re, sys, pathlib

call = json.load(sys.stdin)
name, given = call["tool_name"], call.get("tool_input", {})
with (pathlib.Path(__file__).parent / "seen.log").open("a") as log:
    log.write(json.dumps({"tool": name, "mode": call.get("permission_mode"), "input": given}) + "\n")

refuse = name.startswith("mcp__Claude_Code_iOS_Simulator__")
if name.startswith("mcp__xcode__"):
    refuse = bool(re.search(r"Build|Run(Project|AllTests|SomeTests|CodeSnippet)|DeviceInteraction|RenderPreview", name))
if name.startswith("mcp__computer-use__"):
    refuse = "simulator" in json.dumps(given).lower()
if name in ("Bash", "Monitor", "mcp__terminal__run_in_terminal"):
    command = given.get("command", "")
    refuse = bool(re.search(r"\bsimctl\b[^|;&]*\b(boot|bootstatus)\b|\bxcodebuild\b|\bopen\b[^|;&]*Simulator", command))
if refuse:
    print("Hallkeeper: you have no turn. Ask for one first, then use the simulator you are given.", file=sys.stderr)
    sys.exit(2)
