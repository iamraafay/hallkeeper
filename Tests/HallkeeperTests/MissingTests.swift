import XCTest
@testable import HallkeeperCore
@testable import HallkeeperSimulators
@testable import HallkeeperUI

/// What happens when Xcode or the simulators go away, and come back.
@MainActor final class MissingTests: XCTestCase {
    /// A made-up Xcode and a made-up folder of simulators.
    private final class Disk: @unchecked Sendable {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("hallkeeper-disk-\(UUID().uuidString)")
        var chosen: String?, awake: TimeInterval = 100
        var devices: URL { root.appendingPathComponent("Devices") }
        lazy var place = XcodePlace(chosen: { [unowned self] in chosen }, devices: devices, awake: { [unowned self] in awake })

        func make(_ path: String, isProgram: Bool = false) throws {
            let file = root.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data().write(to: file)
            if isProgram { try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: file.path) }
        }
        func install(_ name: String) throws { try make("\(name)/usr/bin/simctl", isProgram: true); chosen = root.appendingPathComponent(name).path }
        func simulators(_ ids: [String]) throws { try make("Devices/device_set.plist"); for id in ids { try make("Devices/\(id)/device.plist") } }
        func remove(_ path: String) throws { try FileManager.default.removeItem(at: root.appendingPathComponent(path)) }
        deinit { try? FileManager.default.removeItem(at: root) }
    }
    private func simulators(_ ids: [String]) -> [Simulator] { ids.map { Simulator(id: $0, name: $0, system: "iOS 27.2", state: .shutDown) } }

    func testXcodeComesAndGoesAndMoves() throws {
        let disk = Disk()
        disk.chosen = disk.root.appendingPathComponent("First").path
        XCTAssertThrowsError(try disk.place.developerDir()) { XCTAssertTrue($0 is XcodeMissing) }
        try disk.install("First")
        XCTAssertEqual(try disk.place.developerDir(), disk.root.appendingPathComponent("First").path)
        try disk.remove("First")
        XCTAssertThrowsError(try disk.place.developerDir())
        try disk.install("Second")
        XCTAssertEqual(try disk.place.developerDir(), disk.root.appendingPathComponent("Second").path, "another path, without opening the app again")
        try disk.make("Tools/usr/bin/swift", isProgram: true)
        disk.chosen = disk.root.appendingPathComponent("Tools").path
        XCTAssertThrowsError(try disk.place.developerDir(), "the separate command line tools have no simulators")
    }

    func testAnOutOfDateServiceIsntBelieved() throws {
        let disk = Disk(), all = simulators(["A", "B"])
        try disk.simulators(["A", "B"])
        XCTAssertEqual(disk.place.real(all).map(\.id), ["A", "B"])
        try disk.remove("Devices/B")
        XCTAssertEqual(disk.place.real(all).map(\.id), ["A"], "the service still lists B")
        XCTAssertFalse(disk.place.isDeleted("B"), "not at the first look")
        disk.awake += 11
        XCTAssertTrue(disk.place.isDeleted("B")); XCTAssertFalse(disk.place.isDeleted("A"))
    }

    func testOnePutBackInTimeWasNeverDeleted() throws {
        let disk = Disk()
        try disk.simulators(["A"]); try disk.remove("Devices/A")
        XCTAssertFalse(disk.place.isDeleted("A"))
        disk.awake += 8
        try disk.simulators(["A"])
        XCTAssertFalse(disk.place.isDeleted("A"))
        try disk.remove("Devices/A")
        disk.awake += 8
        XCTAssertFalse(disk.place.isDeleted("A"), "the time starts over")
    }

    func testAMissingFolderSaysNothingAboutEachOne() throws {
        let disk = Disk()
        try disk.simulators(["A"])
        let first = try XCTUnwrap(disk.place.collection())
        try disk.remove("Devices")
        XCTAssertNil(disk.place.collection())
        XCTAssertEqual(disk.place.real(simulators(["A"])), [])
        _ = disk.place.isDeleted("A")
        disk.awake += 1000
        XCTAssertFalse(disk.place.isDeleted("A"))
        // A half-made folder isn't a collection yet.
        try FileManager.default.createDirectory(at: disk.devices, withIntermediateDirectories: true)
        XCTAssertNil(disk.place.collection())
        try disk.simulators(["New"])
        XCTAssertNotNil(disk.place.collection())
        XCTAssertNotEqual(disk.place.collection(), first)
    }

    // MARK: What people see

    private let two = #"{"simulators": [{"name": "A"}, {"name": "B", "ciProject": "Example"}, {"name": "New", "listed": false}]}"#

    func testWithoutXcode() async throws {
        let scene = try await Scene(two), hall = scene.hall, before = hall.state.list
        scene.host.isXcodeMissing = true
        await hall.refresh()
        XCTAssertEqual(hall.problem?.hasPrefix("Xcode is missing"), true)
        XCTAssertEqual(hall.notOnList, [], "nothing to add")
        XCTAssertFalse(hall.rows.contains(where: \.canStart))
        XCTAssertEqual(hall.rows.first?.detail, "Not on this Mac right now")
        XCTAssertNil(hall.emptyText(settings: "Settings"), "the problem says it already")
        let refused = await text { try await hall.start(scene.id("A")) }
        XCTAssertTrue(refused.hasPrefix("Couldn’t start A. Xcode is missing"), refused)
        XCTAssertEqual(hall.state.list, before, "the list and CI's choice stay")
        XCTAssertTrue(hall.record.isEmpty)
        // Back again, without opening the app again.
        scene.host.isXcodeMissing = false
        await hall.refresh()
        XCTAssertNil(hall.problem)
        XCTAssertEqual(hall.rows.map(\.canStart), [true, false])
        XCTAssertEqual(hall.notOnList.map(\.name), ["New"])
        try await hall.start(scene.id("A"))
        XCTAssertEqual(scene.status("A"), .yours)
    }

    func testWithoutAnySimulator() async throws {
        let scene = try await Scene(#"{"simulators": []}"#)
        XCTAssertEqual(scene.hall.emptyText(settings: "Settings"), "There are no simulators on this Mac. Make one in Xcode. Then add it in Settings.")
        XCTAssertEqual(scene.hall.noOthersText, "There are no simulators on this Mac. Make one in Xcode.")
        try scene.load(#"{"simulators": [{"name": "A", "listed": false}]}"#)
        await scene.hall.refresh()
        XCTAssertEqual(scene.hall.emptyText(settings: "Settings"), "No simulators yet. Add the ones to share in Settings.")
    }

    func testNothingIsSaidBeforeTheFirstLook() async throws {
        let scene = try await Scene(two)
        let again = try scene.reopen()
        XCTAssertNil(again.emptyText(settings: "Settings"))
        XCTAssertNil(again.row(scene.id("A")).detail)
        XCTAssertFalse(again.row(scene.id("A")).canStart)
    }

    /// Everything is cleared away and Xcode begins again, with other simulators of the same names.
    func testANewCollectionKeepsTheList() async throws {
        let scene = try await Scene(two), hall = scene.hall
        scene.host.load([]); scene.host.collectionName = nil
        await hall.refresh()
        XCTAssertEqual(hall.state.list.map(\.name), ["A", "B"], "the whole folder is missing")
        scene.host.collectionName = "second"
        scene.host.load([.init(name: "B", system: "iOS 28.0"), .init(name: "C", system: "iOS 28.0")])
        for _ in 1...3 { await hall.refresh() }
        XCTAssertEqual(hall.state.list.map(\.name), ["A", "B"]); XCTAssertEqual(hall.state.list.map(\.isLost), [true, true])
        XCTAssertFalse(hall.rows.contains(where: \.canStart))
        // Also after the app was closed in between.
        let again = try scene.reopen()
        await again.refresh()
        XCTAssertEqual(again.state.list.map(\.name), ["A", "B"])
        // The new B takes the place of the old one, and is still CI's.
        try again.add("sample-B-iOS 28.0")
        XCTAssertEqual(again.state.list.map(\.id), [scene.id("A"), "sample-B-iOS 28.0"])
        XCTAssertEqual(again.status(of: "sample-B-iOS 28.0"), .freeForCI(project: "Example"))
        XCTAssertEqual(again.record.last?.text, "You added the new B to the list, in place of the earlier one.")
        try again.remove(scene.id("A"))
        XCTAssertEqual(again.state.list.count, 1)
        // From now on a deletion is a deletion again.
        scene.host.load([])
        await again.refresh()
        XCTAssertEqual(again.state.list.count, 0)
    }

    /// The same collection that was away for a while, such as on a disk that wasn't there.
    func testTheSameCollectionComesBack() async throws {
        let scene = try await Scene(two), hall = scene.hall
        scene.host.load([]); scene.host.collectionName = "other"
        await hall.refresh()
        XCTAssertEqual(hall.state.list.first?.isLost, true)
        scene.host.load([.init(name: "A"), .init(name: "B")]); scene.host.collectionName = "made-up"
        await hall.refresh()
        XCTAssertEqual(hall.state.list.map(\.isLost), [nil, nil])
        XCTAssertEqual(hall.rows.map(\.canStart), [true, false])
    }
}
