import Foundation
import HallkeeperCommand

var folder = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Hallkeeper")
#if TEST_BUILD
// The command in a test build talks only to the test build.
folder = ProcessInfo.processInfo.environment["HALLKEEPER_TEST_DATA"].map { URL(fileURLWithPath: $0) }
    ?? folder.deletingLastPathComponent().appendingPathComponent("Hallkeeper Test")
#endif
let path = folder.appendingPathComponent(Line.name).path
let file = Bundle.main.executableURL?.path ?? CommandLine.arguments[0]
let me = file.contains(" ") ? "\"\(file)\"" : file
let arguments = Array(CommandLine.arguments.dropFirst())

if arguments.first == "check" {
    // Claude Code runs this before an agent's command. 2 stops the command, and the agent reads what is on the error output.
    if let reason = Check(path: path, me: me).reason(FileHandle.standardInput.readDataToEndOfFile()) {
        FileHandle.standardError.write(Data((reason + "\n").utf8))
        exit(2)
    }
    exit(0)
}
setvbuf(stdout, nil, _IOLBF, 0)
exit(Command(path: path, me: me, print: { print($0) }, sleep: { sleep(1) }).run(arguments).rawValue)
