// One window for every step: headline and disk bar on top, the checklist, actions at the bottom.
//
// No @State: on newer SDKs it is a macro that the Command Line Tools do not include.
// View state lives in Cleaner instead.

import SwiftUI
import AppKit

extension Color {
    static let brand = Color(nsColor: NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            ? NSColor(srgbRed: 0.42, green: 0.60, blue: 1.00, alpha: 1)
            : NSColor(srgbRed: 0.20, green: 0.38, blue: 0.90, alpha: 1)
    })
    static let card = Color(nsColor: .controlBackgroundColor)
    static let hairline = Color(nsColor: .separatorColor)
}

struct ContentView: View {
    @ObservedObject var cleaner: Cleaner

    var body: some View {
        VStack(spacing: 0) {
            Header(cleaner: cleaner)
                .padding(.horizontal, 28)
                .padding(.top, 20)
                .padding(.bottom, 20)
            Divider()
            content
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            Divider()
            Footer(cleaner: cleaner)
                .padding(.horizontal, 28)
                .frame(height: 64)
        }
        .background(Color(nsColor: .windowBackgroundColor))
        .tint(.brand)
        .alert("Check these before cleaning", isPresented: $cleaner.isConfirming) {
            Button("Clean") { cleaner.clean() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(confirmation)
        }
    }

    private var confirmation: String {
        func titles(_ group: ItemGroup) -> String {
            cleaner.selected.filter { $0.group == group }.map(\.title).joined(separator: "\n")
        }
        var parts: [String] = []
        if !titles(.optional).isEmpty {
            parts.append("Deleted. You may have to download or rebuild these later:\n" + titles(.optional))
        }
        if !titles(.files).isEmpty {
            parts.append("Moved to the Trash. You can put these back:\n" + titles(.files))
        }
        return parts.joined(separator: "\n\n")
    }

    @ViewBuilder private var content: some View {
        switch cleaner.phase {
        case .start:
            StartView()
        case .failed(let message):
            Message(symbol: "exclamationmark.triangle", title: "Something went wrong", text: message)
        case .ready where cleaner.items.isEmpty && cleaner.looks.isEmpty:
            Message(symbol: "checkmark.circle", title: "Your Mac is already clean",
                    text: "The scan found nothing larger than 1 MB to remove.")
        default:
            Checklist(cleaner: cleaner)
        }
    }
}

// MARK: - Header

struct Header: View {
    @ObservedObject var cleaner: Cleaner

    private var title: String {
        switch cleaner.phase {
        case .start:    return "Free up space on your Mac"
        case .scanning: return "Scanning…"
        case .ready:
            if cleaner.items.isEmpty { return "Nothing to clean" }
            return "\(formatKB(cleaner.selectedKB + cleaner.selectedForTrashKB)) selected"
        case .cleaning: return "Cleaning…"
        case .done:     return "\(formatKB(cleaner.cleanedKB)) cleaned"
        case .failed:   return "Stopped"
        }
    }

    private var subtitle: String {
        switch cleaner.phase {
        case .start:    return "Scan first, then choose what goes. Nothing is deleted until you press Clean."
        case .scanning: return cleaner.status.isEmpty ? "Starting" : "Checking \(cleaner.status)"
        case .ready:
            if cleaner.items.isEmpty { return "Come back when space runs low." }
            if cleaner.selectedForTrashKB > 0 {
                return "\(formatKB(cleaner.selectedForTrashKB)) of it goes to the Trash and is freed when you empty it."
            }
            return "Uncheck anything you want to keep."
        case .cleaning: return "Keep the app open until it finishes."
        case .done:     return doneText
        case .failed:   return "Nothing else will be deleted."
        }
    }

    private var doneText: String {
        let gained = cleaner.freeKB - cleaner.freeBeforeKB
        if gained < cleaner.cleanedKB / 2 { return "macOS can take a few minutes to show all of it as free space." }
        return "Free space went from \(formatKB(cleaner.freeBeforeKB)) to \(formatKB(cleaner.freeKB))."
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(title)
                .font(.system(size: 28, weight: .semibold))
                .monospacedDigit()
            Text(subtitle)
                .font(.system(size: 13))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .padding(.top, 4)
            DiskBar(total: cleaner.totalKB, pending: cleaner.pendingKB, free: cleaner.freeKB)
                .padding(.top, 20)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// Shows how much of the disk the current selection would give back.
struct DiskBar: View {
    let total: Double
    let pending: Double
    let free: Double

    private var used: Double { max(0, total - free - pending) }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            GeometryReader { geo in
                let scale = total > 0 ? geo.size.width / total : 0
                let pendingWidth = pending > 0 ? max(4, pending * scale) : 0
                HStack(spacing: 0) {
                    Rectangle().fill(Color.primary.opacity(0.32))
                        .frame(width: max(0, used * scale - (pendingWidth - pending * scale)))
                    Rectangle().fill(Color.brand)
                        .frame(width: pendingWidth)
                    Rectangle().fill(Color.primary.opacity(0.08))
                }
            }
            .frame(height: 12)
            .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))

            HStack(spacing: 18) {
                legend(Color.primary.opacity(0.32), "Used", used)
                if pending > 0 { legend(.brand, "To be freed", pending) }
                legend(Color.primary.opacity(0.12), "Free", free)
                Spacer()
                Text("\(formatKB(total)) disk").foregroundStyle(.secondary)
            }
            .font(.system(size: 11))
            .monospacedDigit()
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Disk: \(formatKB(used)) used, \(formatKB(pending)) to be freed, \(formatKB(free)) free")
    }

    private func legend(_ color: Color, _ name: String, _ kb: Double) -> some View {
        HStack(spacing: 6) {
            RoundedRectangle(cornerRadius: 2).fill(color).frame(width: 8, height: 8)
            Text(name).foregroundStyle(.secondary)
            Text(formatKB(kb))
        }
    }
}

// MARK: - Start and messages

struct StartView: View {
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 28) {
                list("Looks for", symbol: "magnifyingglass", [
                    ("Caches, logs and the Trash", "From browsers, chat apps and everything else on this Mac"),
                    ("Files you may have forgotten", "Old downloads, installers, screenshots and large files"),
                    ("What deleted apps left behind", "Data in your Library with no app that uses it"),
                    ("Developer leftovers", "Homebrew, npm, Xcode, Docker and old node_modules"),
                ])
                list("Never touches", symbol: "lock", [
                    ("Your own files, unless you choose them", "They are off by default and only move to the Trash"),
                    ("Photos, music, Mail, Messages and iPhone backups", "At most you see how much space they take"),
                    ("Passwords, bookmarks and history", "Only the caches of browsers are cleaned"),
                ])
            }
            .padding(28)
        }
    }

    private func list(_ title: String, symbol: String, _ rows: [(String, String)]) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title).font(.system(size: 13, weight: .semibold))
            Card {
                ForEach(rows.indices, id: \.self) { i in
                    if i > 0 { Divider().padding(.leading, 46) }
                    HStack(spacing: 12) {
                        Image(systemName: symbol)
                            .foregroundStyle(.secondary)
                            .frame(width: 20)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(rows[i].0).font(.system(size: 13))
                            Text(rows[i].1).font(.system(size: 11)).foregroundStyle(.secondary)
                        }
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
                }
            }
        }
    }
}

struct Message: View {
    let symbol: String
    let title: String
    let text: String

    var body: some View {
        VStack(spacing: 8) {
            Image(systemName: symbol)
                .font(.system(size: 34, weight: .light))
                .foregroundStyle(.secondary)
                .padding(.bottom, 6)
            Text(title).font(.system(size: 15, weight: .semibold))
            Text(text)
                .font(.system(size: 13))
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: 340)
    }
}

struct Card<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        VStack(spacing: 0) { content }
            .background(Color.card)
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Color.hairline))
    }
}

// MARK: - Checklist

struct Checklist: View {
    @ObservedObject var cleaner: Cleaner

    private var isChoosing: Bool { cleaner.phase == .ready || cleaner.phase == .scanning }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                if cleaner.phase == .ready { notices }
                ItemSection(cleaner: cleaner, title: "Safe to clean",
                            text: "Caches, logs and leftovers that apps recreate.",
                            items: cleaner.items(in: .safe), group: .safe, isChoosing: isChoosing)
                ItemSection(cleaner: cleaner, title: "Optional",
                            text: "Off by default. Check only what you can download or rebuild.",
                            items: cleaner.items(in: .optional), group: .optional, isChoosing: isChoosing)
                ItemSection(cleaner: cleaner, title: "Your files",
                            text: "Off by default. What you check moves to the Trash.",
                            items: cleaner.items(in: .files), group: .files, isChoosing: isChoosing)
                if cleaner.phase == .ready {
                    LookSection(items: cleaner.looks)
                    ForEach(cleaner.hints, id: \.self) { hint in
                        Text(hint).font(.system(size: 11)).foregroundStyle(.secondary)
                    }
                }
            }
            .padding(28)
        }
    }

    @ViewBuilder private var notices: some View {
        let showsApps = !cleaner.openApps.isEmpty && cleaner.openAppsKB > 50 * 1024
        if cleaner.needsFullDiskAccess || showsApps {
            VStack(spacing: 10) {
                if showsApps {
                    Notice(symbol: "macwindow.on.rectangle",
                           title: "Open apps are left out",
                           text: "Quit \(cleaner.openApps.formatted(.list(type: .and))), then scan again to add up to \(formatKB(cleaner.openAppsKB)).",
                           button: "Scan Again") { cleaner.scan() }
                }
                if cleaner.needsFullDiskAccess {
                    Notice(symbol: "lock.shield",
                           title: "The Trash and App Store apps are left out",
                           text: "Give Mac Cleaner Full Disk Access, then scan again to include them.",
                           button: "Open Settings") {
                        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles") {
                            NSWorkspace.shared.open(url)
                        }
                    }
                }
            }
        }
    }
}

struct Notice: View {
    let symbol: String
    let title: String
    let text: String
    let button: String
    let action: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: symbol).foregroundStyle(Color.brand).frame(width: 20)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.system(size: 13, weight: .medium))
                Text(text)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
            Button(button, action: action)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(Color.brand.opacity(0.08), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }
}

struct ItemSection: View {
    let cleaner: Cleaner
    let title: String
    let text: String
    let items: [CleanItem]
    let group: ItemGroup
    let isChoosing: Bool

    private var check: Check {
        if items.allSatisfy({ $0.check == .on }) { return .on }
        return items.allSatisfy { $0.check == .off } ? .off : .mixed
    }

    var body: some View {
        if !items.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .firstTextBaseline, spacing: 12) {
                    if isChoosing {
                        CheckBox(check: check, label: "Select all: \(title)") { cleaner.setAll(group, $0) }
                            .frame(width: 16)
                    }
                    VStack(alignment: .leading, spacing: 2) {
                        Text(title).font(.system(size: 13, weight: .semibold))
                        if isChoosing { Text(text).font(.system(size: 11)).foregroundStyle(.secondary) }
                    }
                    Spacer()
                    if isChoosing {
                        Text(formatKB(items.reduce(0) { $0 + $1.kb }))
                            .font(.system(size: 13, weight: .semibold))
                            .monospacedDigit()
                    }
                }
                .padding(.horizontal, isChoosing ? 14 : 0)

                Card {
                    ForEach(items) { item in
                        if item.id != items.first?.id { Divider().padding(.leading, isChoosing ? 74 : 46) }
                        ItemRow(cleaner: cleaner, item: item, isChoosing: isChoosing)
                    }
                }
            }
        }
    }
}

/// Things the app only points at: the user opens them in Finder and decides.
struct LookSection: View {
    let items: [LookItem]

    var body: some View {
        if !items.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Worth a look").font(.system(size: 13, weight: .semibold))
                    Text("Mac Cleaner does not delete these. You decide.")
                        .font(.system(size: 11)).foregroundStyle(.secondary)
                }
                .padding(.horizontal, 14)
                Card {
                    ForEach(items.sorted { $0.kb > $1.kb }) { item in
                        if item.id != items.max(by: { $0.kb < $1.kb })?.id { Divider().padding(.leading, 46) }
                        row(item)
                    }
                }
            }
        }
    }

    private func row(_ item: LookItem) -> some View {
        HStack(spacing: 12) {
            Image(systemName: symbol(item.id)).foregroundStyle(.secondary).frame(width: 20)
            VStack(alignment: .leading, spacing: 2) {
                Text(item.title).font(.system(size: 13))
                Text(item.note)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
            Button("Show in Finder") { NSWorkspace.shared.open(URL(fileURLWithPath: item.path)) }
                .buttonStyle(.borderless)
                .font(.system(size: 11))
                .accessibilityLabel("Show \(item.title) in Finder")
            Text(formatKB(item.kb))
                .font(.system(size: 13))
                .monospacedDigit()
                .frame(minWidth: 64, alignment: .trailing)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }

    private func symbol(_ id: String) -> String {
        switch id {
        case "unused":   return "app.dashed"
        case "macos":    return "arrow.down.app"
        case "backups":  return "iphone"
        case "messages": return "message"
        case "mail":     return "envelope"
        default:         return "archivebox"
        }
    }
}

struct ItemRow: View {
    let cleaner: Cleaner
    let item: CleanItem
    let isChoosing: Bool

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                if isChoosing {
                    CheckBox(check: item.check, label: item.title) { cleaner.set(item.id, $0) }
                        .frame(width: 16)
                }
                Image(systemName: symbol)
                    .foregroundStyle(.secondary)
                    .frame(width: 20)
                VStack(alignment: .leading, spacing: 2) {
                    Text(item.title).font(.system(size: 13))
                    Text(item.note)
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 8)
                if isChoosing && !item.subs.isEmpty {
                    Button { withAnimation(.easeInOut(duration: 0.2)) { cleaner.toggleExpanded(item.id) } } label: {
                        HStack(spacing: 4) {
                            Text(item.isExpanded ? "Hide" : "Choose")
                            Image(systemName: "chevron.down")
                                .font(.system(size: 9, weight: .semibold))
                                .rotationEffect(.degrees(item.isExpanded ? 180 : 0))
                        }
                        .font(.system(size: 11))
                    }
                    .buttonStyle(.borderless)
                    .accessibilityLabel(item.isExpanded ? "Hide the list of \(item.title)" : "Choose from \(item.title)")
                }
                trailing
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .contentShape(Rectangle())
            .onTapGesture { if isChoosing { cleaner.set(item.id, item.check != .on) } }

            if isChoosing && item.isExpanded {
                VStack(spacing: 0) {
                    ForEach(item.subs) { sub in subRow(sub) }
                }
                .padding(.bottom, 8)
            }
        }
    }

    @ViewBuilder private var trailing: some View {
        switch item.outcome {
        case .waiting where isChoosing:
            size(formatKB(item.check == .mixed ? item.selectedKB : item.kb), dimmed: item.check == .off)
        case .waiting:
            result(formatKB(item.selectedKB), dimmed: true) { Color.clear }
        case .running:
            result(formatKB(item.selectedKB), dimmed: true) { ProgressView().controlSize(.small) }
        case .cleaned(let kb):
            result(formatKB(kb), dimmed: false) {
                Image(systemName: "checkmark.circle.fill").foregroundStyle(Color.brand)
            }
        case .skipped:
            result("Skipped", dimmed: true) { Image(systemName: "minus.circle").foregroundStyle(.secondary) }
        }
    }

    private func result<Mark: View>(_ text: String, dimmed: Bool, @ViewBuilder mark: () -> Mark) -> some View {
        HStack(spacing: 8) {
            size(text, dimmed: dimmed)
            mark().frame(width: 16, height: 16)
        }
    }

    private func size(_ text: String, dimmed: Bool) -> some View {
        Text(text)
            .font(.system(size: 13))
            .monospacedDigit()
            .foregroundStyle(dimmed ? .secondary : .primary)
            .frame(minWidth: 64, alignment: .trailing)
    }

    private func subRow(_ sub: SubItem) -> some View {
        HStack(spacing: 10) {
            CheckBox(check: sub.isOn ? .on : .off, label: name(sub)) { cleaner.set(item.id, sub: sub.path, $0) }
                .frame(width: 16)
            Text(name(sub))
                .font(.system(size: 12))
                .lineLimit(1)
                .truncationMode(.middle)
                .help(sub.path)
            Spacer(minLength: 8)
            Text(formatKB(sub.kb))
                .font(.system(size: 12))
                .monospacedDigit()
                .foregroundStyle(.secondary)
        }
        .padding(.leading, 74)
        .padding(.trailing, 14)
        .padding(.vertical, 5)
        .contentShape(Rectangle())
        .onTapGesture { cleaner.set(item.id, sub: sub.path, !sub.isOn) }
    }

    private func name(_ sub: SubItem) -> String {
        if ["installers", "downloads"].contains(item.id) { return (sub.path as NSString).lastPathComponent }
        let path = sub.path.hasSuffix("/node_modules") ? String(sub.path.dropLast(13)) : sub.path
        let home = ProcessInfo.processInfo.environment["HOME"] ?? NSHomeDirectory()   // same home as the script
        return path.hasPrefix(home + "/") ? "~" + path.dropFirst(home.count) : path
    }

    private var symbol: String {
        switch item.id {
        case "trash":              return "trash"
        case "logs":               return "doc.text"
        case "caches":             return "square.stack.3d.up"
        case "browsers":           return "globe"
        case "desktop":            return "bubble.left.and.bubble.right"
        case "adobe":              return "film"
        case "spotify":            return "music.note"
        case "derived":            return "hammer"
        case "docker":             return "cube.transparent"
        case "nodemods":           return "folder"
        case "dotcache":           return "internaldrive"
        case "devsupport", "sims", "iosupd": return "iphone"
        case "installers":         return "opticaldisc"
        case "downloads":          return "arrow.down.circle"
        case "screenshots":        return "camera.viewfinder"
        case "bigfiles":           return "doc"
        case "leftovers":          return "questionmark.folder"
        case "turbo":              return "bolt"
        default:                   return "shippingbox"
        }
    }
}

/// A native checkbox that can also show the mixed state.
struct CheckBox: View {
    let check: Check
    let label: String
    let set: (Bool) -> Void

    private struct Source { let isOn: Binding<Bool> }

    var body: some View {
        let values = check == .mixed ? [true, false] : [check == .on]
        let sources = values.map { value in Source(isOn: Binding(get: { value }, set: { set($0) })) }
        Toggle(sources: sources, isOn: \.isOn) { Text(label) }
            .toggleStyle(.checkbox)
            .labelsHidden()
    }
}

// MARK: - Footer

struct Footer: View {
    @ObservedObject var cleaner: Cleaner

    var body: some View {
        HStack(spacing: 10) {
            switch cleaner.phase {
            case .start:
                Spacer()
                primary("Scan") { cleaner.scan() }.keyboardShortcut(.defaultAction)
            case .scanning:
                ProgressView().controlSize(.small)
                caption(cleaner.items.isEmpty ? "Looking for things to clean" : "\(cleaner.items.count) items found so far")
                Spacer()
                primary("Clean") {}.disabled(true)
            case .ready where cleaner.items.isEmpty:   // nothing to check
                Spacer()
                scanAgain
            case .ready:
                caption("\(cleaner.selected.count) of \(cleaner.items.count) items selected")
                Spacer()
                scanAgain
                primary("Clean") { cleaner.requestClean() }.disabled(cleaner.selected.isEmpty)
            case .cleaning:
                ProgressView(value: Double(cleaner.finishedCount), total: Double(max(1, cleaner.selected.count)))
                caption("\(cleaner.finishedCount) of \(cleaner.selected.count)")
            case .done:
                if cleaner.movedToTrashKB > 0 {
                    caption("Your files are in the Trash. Empty it to free \(formatKB(cleaner.movedToTrashKB)) more.")
                }
                Spacer()
                scanAgain
                primary("Done") { NSApp.terminate(nil) }.keyboardShortcut(.defaultAction)
            case .failed:
                Spacer()
                primary("Scan Again") { cleaner.scan() }.keyboardShortcut(.defaultAction)
            }
        }
    }

    private var scanAgain: some View {
        Button("Scan Again") { cleaner.scan() }
            .controlSize(.large)
            .keyboardShortcut("r")
    }

    private func primary(_ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) { Text(title).frame(minWidth: 72) }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
    }

    private func caption(_ text: String) -> some View {
        Text(text).font(.system(size: 12)).monospacedDigit().foregroundStyle(.secondary)
    }
}
