// swift-tools-version: 6.2
import PackageDescription

// Debug builds are the test builds. They can load made-up simulators and a test clock.
// Release builds, the version people use, leave that code out.
let settings: [SwiftSetting] = [
    .swiftLanguageMode(.v5),
    .define("TEST_BUILD", .when(configuration: .debug)),
]

let package = Package(
    name: "Hallkeeper",
    platforms: [.macOS("27.0")],
    targets: [
        // The rules: who has which simulator, and the record. Knows nothing about Xcode or windows.
        .target(name: "HallkeeperCore", swiftSettings: settings),
        // Declarations for the private Xcode interfaces. The only Objective-C.
        .target(name: "XcodeBridge"),
        // Real simulators: list, start, shut down, live screen and input.
        .target(name: "HallkeeperSimulators", dependencies: ["HallkeeperCore", "XcodeBridge"], swiftSettings: settings),
        // The page for iPhone and iPad: the web server, pairing, and who may ask for what.
        .target(name: "HallkeeperPhone", dependencies: ["HallkeeperCore"], resources: [.embedInCode("Page")], swiftSettings: settings),
        // The command agents use, and what it and the app say to each other. Small, because it runs before every command of an agent.
        .target(name: "HallkeeperCommand", swiftSettings: settings),
        .executableTarget(name: "hallkeeper-command", dependencies: ["HallkeeperCommand"], swiftSettings: settings),
        // The app's side of the command: who is asking, and the answers in words.
        .target(name: "HallkeeperAgents", dependencies: ["HallkeeperCore", "HallkeeperCommand"], swiftSettings: settings),
        // The menu bar panel and the live windows.
        .target(name: "HallkeeperUI", dependencies: ["HallkeeperCore", "HallkeeperPhone", "XcodeBridge"], swiftSettings: settings),
        .executableTarget(name: "Hallkeeper", dependencies: ["HallkeeperAgents", "HallkeeperCore", "HallkeeperPhone", "HallkeeperSimulators", "HallkeeperUI"], swiftSettings: settings),
        .testTarget(name: "HallkeeperTests", dependencies: ["HallkeeperAgents", "HallkeeperCommand", "HallkeeperCore", "HallkeeperPhone", "HallkeeperSimulators", "HallkeeperUI"], swiftSettings: settings),
    ]
)
