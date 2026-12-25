// Runs mac-cleaner.sh --app and keeps the state the views show.
//
// The script prints tab-separated lines (@ITEM, @SUB, @READY, @OK …) and then waits.
// It deletes nothing until it receives the selection followed by "go".

import SwiftUI
import AppKit

enum Phase: Equatable {
    case start, scanning, ready, cleaning, done, failed(String)
}

enum Check { case on, off, mixed }

struct SubItem: Identifiable {
    let path: String
    let kb: Double
    var isOn: Bool
    var id: String { path }
}

/// The script's groups. Safe items are checked at the start, the others are not.
enum ItemGroup: String { case safe = "1", optional = "2", files = "3" }

/// Something only the user can decide about. The script never touches it.
struct LookItem: Identifiable {
    let id: String
    let kb: Double
    let title: String
    let note: String
    let path: String
}

struct CleanItem: Identifiable {
    enum Outcome: Equatable { case waiting, running, cleaned(Double), skipped }

    let id: String
    let group: ItemGroup
    let kb: Double
    let title: String
    var note: String
    var isOn: Bool
    var subs: [SubItem] = []
    var isExpanded = false
    var outcome: Outcome = .waiting

    var check: Check {
        if subs.isEmpty { return isOn ? .on : .off }
        let count = subs.filter(\.isOn).count
        return count == 0 ? .off : (count == subs.count ? .on : .mixed)
    }
    var selectedKB: Double {
        subs.isEmpty ? (isOn ? kb : 0) : subs.filter(\.isOn).reduce(0) { $0 + $1.kb }
    }
    /// The user's own files go to the Trash, so they do not free space yet.
    var movesToTrash: Bool { group == .files }

    mutating func set(_ on: Bool) {
        isOn = on
        for i in subs.indices { subs[i].isOn = on }
    }
}

final class Cleaner: ObservableObject {
    static let shared = Cleaner()

    @Published private(set) var phase: Phase = .start
    @Published private(set) var items: [CleanItem] = []
    @Published private(set) var looks: [LookItem] = []
    @Published private(set) var status = ""
    @Published private(set) var freeKB: Double = 0
    @Published private(set) var totalKB: Double = 0
    @Published private(set) var cleanedKB: Double = 0
    @Published private(set) var freeBeforeKB: Double = 0
    @Published private(set) var needsFullDiskAccess = false
    @Published private(set) var openApps: [String] = []
    @Published private(set) var openAppsKB: Double = 0
    @Published private(set) var hints: [String] = []
    @Published var isConfirming = false

    private final class Run {
        let process = Process()
        let input = Pipe()
        let output = Pipe()
    }
    private var run: Run?

    init() { readDisk() }

    // MARK: Derived values

    func items(in group: ItemGroup) -> [CleanItem] { visible.filter { $0.group == group } }
    var selected: [CleanItem] { items.filter { $0.check != .off } }

    /// While cleaning and afterwards only the chosen items are shown.
    private var visible: [CleanItem] {
        let list = phase == .cleaning || phase == .done ? selected : items
        return list.sorted { $0.kb > $1.kb }
    }

    /// Space that the current selection should free.
    var selectedKB: Double { selected.filter { !$0.movesToTrash }.reduce(0) { $0 + $1.selectedKB } }

    /// Size of the chosen files that will be moved to the Trash.
    var selectedForTrashKB: Double { selected.filter(\.movesToTrash).reduce(0) { $0 + $1.selectedKB } }

    /// The part of the selection that has not been cleaned yet.
    var pendingKB: Double {
        switch phase {
        case .scanning, .ready: return selectedKB
        case .cleaning:
            return selected.filter { !$0.movesToTrash && ($0.outcome == .waiting || $0.outcome == .running) }
                .reduce(0) { $0 + $1.selectedKB }
        default: return 0
        }
    }

    var finishedCount: Int {
        selected.filter { $0.outcome != .waiting && $0.outcome != .running }.count
    }

    var movedToTrashKB: Double {
        items.reduce(0) { sum, item in
            if item.movesToTrash, case .cleaned(let kb) = item.outcome { return sum + kb }
            return sum
        }
    }

    // MARK: Selection

    func set(_ id: String, _ on: Bool) {
        guard let i = index(id) else { return }
        items[i].set(on)
    }

    func set(_ id: String, sub path: String, _ on: Bool) {
        guard let i = index(id), let j = items[i].subs.firstIndex(where: { $0.path == path }) else { return }
        items[i].subs[j].isOn = on
    }

    func setAll(_ group: ItemGroup, _ on: Bool) {
        for i in items.indices where items[i].group == group { items[i].set(on) }
    }

    func toggleExpanded(_ id: String) {
        guard let i = index(id) else { return }
        items[i].isExpanded.toggle()
    }

    private func index(_ id: String) -> Int? { items.firstIndex { $0.id == id } }

    // MARK: Actions

    func scan() {
        stop()
        guard let script = Bundle.main.path(forResource: "mac-cleaner", ofType: "sh") else {
            phase = .failed("The mac-cleaner.sh script is missing from the app. Build the app again.")
            return
        }
        items = []; looks = []; hints = []; openApps = []; openAppsKB = 0
        cleanedKB = 0; needsFullDiskAccess = false; status = ""
        readDisk()

        let run = Run()
        run.process.executableURL = URL(fileURLWithPath: "/bin/bash")
        run.process.arguments = [script, "--app"]
        run.process.standardInput = run.input
        run.process.standardOutput = run.output
        run.process.standardError = FileHandle.nullDevice
        do {
            try run.process.run()
        } catch {
            phase = .failed("The scan could not start: \(error.localizedDescription)")
            return
        }
        self.run = run
        phase = .scanning
        read(run)
    }

    /// Asks first when something that is off by default is selected.
    func requestClean() {
        if selected.contains(where: { $0.group != .safe }) { isConfirming = true } else { clean() }
    }

    func clean() {
        guard phase == .ready, let run, !selected.isEmpty else { return }
        var message = ""
        for item in selected {
            message += "item \(item.id)\n"
            for sub in item.subs where sub.isOn { message += "sub \(item.id)\t\(sub.path)\n" }
        }
        message += "go\n"
        freeBeforeKB = freeKB
        withAnimation(.easeInOut(duration: 0.3)) { phase = .cleaning }
        do {
            try run.input.fileHandleForWriting.write(contentsOf: Data(message.utf8))
        } catch {
            fail("Cleaning could not start. Scan again and retry.")
        }
    }

    /// Ends the script. Before "go" was sent this never deletes anything.
    func stop() {
        guard let run else { return }
        self.run = nil
        try? run.input.fileHandleForWriting.close()
        if run.process.isRunning { run.process.terminate() }
    }

    // MARK: Script output

    private func read(_ run: Run) {
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let reader = run.output.fileHandleForReading
            var buffer = Data()
            while true {
                let chunk = reader.availableData
                if chunk.isEmpty { break }
                buffer.append(chunk)
                var lines: [String] = []
                while let nl = buffer.firstIndex(of: 0x0A) {
                    lines.append(String(decoding: buffer[buffer.startIndex..<nl], as: UTF8.self))
                    buffer.removeSubrange(buffer.startIndex...nl)
                }
                DispatchQueue.main.async {
                    guard let self, self.run === run else { return }
                    lines.forEach(self.handle)
                }
            }
            run.process.waitUntilExit()
            DispatchQueue.main.async {
                guard let self, self.run === run else { return }
                self.run = nil
                switch self.phase {
                case .scanning: self.fail("The scan stopped before it finished.")
                case .cleaning: self.fail("Cleaning stopped before it finished. Scan again to see what is left.")
                case .ready where !self.items.isEmpty: self.fail("The scan is no longer valid. Scan again.")
                default: break
                }
            }
        }
    }

    private func handle(_ line: String) {
        guard line.hasPrefix("@") else { return }
        let f = line.components(separatedBy: "\t")
        func text(_ i: Int) -> String { i < f.count ? f[i] : "" }
        func number(_ i: Int) -> Double { Double(text(i)) ?? 0 }

        switch f[0] {
        case "@STATUS":
            status = text(1)
        case "@ITEM":
            let group = ItemGroup(rawValue: text(2)) ?? .optional
            let item = CleanItem(id: text(1), group: group, kb: number(3), title: text(4), note: text(5), isOn: group == .safe)
            withAnimation(.easeOut(duration: 0.25)) { items.append(item) }
        case "@SUB":
            guard let i = index(text(1)) else { return }
            items[i].subs.append(SubItem(path: text(3), kb: number(2), isOn: items[i].isOn))
        case "@LOOK":
            looks.append(LookItem(id: text(1), kb: number(2), title: text(3), note: text(4), path: text(5)))
        case "@WARN":
            if text(1) == "fda" { needsFullDiskAccess = true }
        case "@BUSY":
            openAppsKB = number(1)
            openApps = text(2).components(separatedBy: ", ").filter { !$0.isEmpty }
        case "@INFO":
            hints.append(text(1))
        case "@READY":
            withAnimation(.easeInOut(duration: 0.3)) { phase = .ready }
        case "@RUN":
            update(text(1)) { $0.outcome = .running }
        case "@OK":
            let kb = number(2)
            update(text(1)) {
                $0.outcome = .cleaned(kb)
                if !text(3).isEmpty { $0.note = text(3).prefix(1).uppercased() + text(3).dropFirst() }
            }
            if let i = index(text(1)), !items[i].movesToTrash {
                withAnimation(.easeOut(duration: 0.4)) { cleanedKB += kb; freeKB += kb }
            }
        case "@SKIP":
            update(text(1)) { $0.outcome = .skipped; $0.note = text(2) }
        case "@RESULT":
            withAnimation(.easeInOut(duration: 0.3)) {
                cleanedKB = number(1)
                freeBeforeKB = number(2)
                freeKB = number(3)
                phase = .done
            }
            if !NSApp.isActive { NSApp.requestUserAttention(.informationalRequest) }
        default:
            break
        }
    }

    private func update(_ id: String, _ change: (inout CleanItem) -> Void) {
        guard let i = index(id) else { return }
        withAnimation(.easeOut(duration: 0.25)) { change(&items[i]) }
    }

    private func fail(_ message: String) {
        stop()
        readDisk()
        withAnimation { phase = .failed(message) }
    }

    private func readDisk() {
        let keys: Set<URLResourceKey> = [.volumeAvailableCapacityKey, .volumeTotalCapacityKey]
        let values = try? URL(fileURLWithPath: "/").resourceValues(forKeys: keys)
        freeKB = Double(values?.volumeAvailableCapacity ?? 0) / 1024
        totalKB = Double(values?.volumeTotalCapacity ?? 0) / 1024
    }
}

func formatKB(_ kb: Double) -> String {
    let f = ByteCountFormatter()
    f.countStyle = .file
    f.allowedUnits = [.useMB, .useGB, .useTB]
    f.allowsNonnumericFormatting = false
    return f.string(fromByteCount: Int64(max(0, kb) * 1024)).replacingOccurrences(of: " ", with: "\u{00A0}")
}
