// Mac Cleaner – one button: runs mac-cleaner.sh --all, animates while it works,
// and shows how much space was freed at the end.

import SwiftUI
import AppKit

// MARK: - App

@main
struct MacCleanerApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var appDelegate

    var body: some Scene {
        WindowGroup("Mac Cleaner") {
            ContentView()
                .frame(width: 380, height: 480)
        }
        .windowStyle(.hiddenTitleBar)
        .windowResizability(.contentSize)
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
}

// MARK: - Model

enum Phase: Equatable {
    case idle, scanning, cleaning, done, failed(String)

    var isWorking: Bool { self == .scanning || self == .cleaning }
}

final class Cleaner: ObservableObject {
    @Published var phase: Phase = .idle
    @Published var status = ""
    @Published var cleanedKB: Double = 0
    @Published var freeKB: Double = Cleaner.currentFreeKB()
    @Published var totalSteps = 0
    @Published var doneSteps = 0
    @Published var movedToTrashKB: Double = 0
    @Published var needsFullDiskAccess = false

    private var process: Process?

    var progress: Double {
        totalSteps > 0 ? min(1, Double(doneSteps) / Double(totalSteps)) : 0
    }

    static func currentFreeKB() -> Double {
        let values = try? URL(fileURLWithPath: "/").resourceValues(forKeys: [.volumeAvailableCapacityKey])
        return Double(values?.volumeAvailableCapacity ?? 0) / 1024
    }

    func start() {
        guard !phase.isWorking else { return }
        guard let script = Bundle.main.path(forResource: "mac-cleaner", ofType: "sh") else {
            phase = .failed("The mac-cleaner.sh script was not found in the app.")
            return
        }

        cleanedKB = 0
        totalSteps = 0
        doneSteps = 0
        movedToTrashKB = 0
        needsFullDiskAccess = false
        status = "Looking for things to clean…"
        withAnimation(.easeInOut(duration: 0.4)) { phase = .scanning }

        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/bash")
        p.arguments = [script, "--all", "--machine"]
        let out = Pipe()
        p.standardOutput = out
        p.standardError = FileHandle.nullDevice
        p.standardInput = FileHandle.nullDevice

        do {
            try p.run()
        } catch {
            phase = .failed("Could not start cleaning: \(error.localizedDescription)")
            return
        }
        process = p

        let reader = out.fileHandleForReading
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            var buffer = Data()
            while true {
                let chunk = reader.availableData
                if chunk.isEmpty { break }
                buffer.append(chunk)
                while let nl = buffer.firstIndex(of: 0x0A) {
                    let line = String(decoding: buffer[buffer.startIndex..<nl], as: UTF8.self)
                    buffer.removeSubrange(buffer.startIndex...nl)
                    DispatchQueue.main.async { self?.handle(line) }
                }
            }
            p.waitUntilExit()
            let code = p.terminationStatus
            DispatchQueue.main.async { self?.finish(code: code) }
        }
    }

    // Lines from the script: @STATUS, @PLAN, @RUN, @OK, @SKIP, @MOVED, @WARN, @RESULT
    private func handle(_ line: String) {
        guard line.hasPrefix("@") else { return }
        let parts = line.dropFirst().split(separator: " ", maxSplits: 1, omittingEmptySubsequences: false)
        guard let tag = parts.first else { return }
        let rest = parts.count > 1 ? String(parts[1]) : ""
        let fields = rest.split(separator: " ")

        switch tag {
        case "STATUS":
            if phase == .scanning { status = "Checking: " + rest }
        case "PLAN":
            totalSteps = fields.count > 1 ? Int(fields[1]) ?? 0 : 0
            withAnimation(.easeInOut(duration: 0.4)) { phase = .cleaning }
        case "RUN":
            status = rest
        case "OK":
            let kb = fields.first.flatMap { Double($0) } ?? 0
            withAnimation(.easeOut(duration: 0.6)) {
                cleanedKB += kb
                doneSteps += 1
            }
        case "SKIP":
            withAnimation(.easeOut(duration: 0.4)) { doneSteps += 1 }
        case "MOVED":
            movedToTrashKB = fields.first.flatMap { Double($0) } ?? 0
        case "WARN":
            if rest == "fda" { needsFullDiskAccess = true }
        case "RESULT":
            if fields.count >= 3 {
                cleanedKB = Double(fields[0]) ?? cleanedKB
                freeKB = Double(fields[2]) ?? freeKB
            }
        default:
            break
        }
    }

    private func finish(code: Int32) {
        process = nil
        if code == 0 {
            if freeKB <= 0 { freeKB = Cleaner.currentFreeKB() }
            withAnimation(.spring(response: 0.55, dampingFraction: 0.7)) { phase = .done }
            NSSound(named: NSSound.Name("Glass"))?.play()
            if !NSApp.isActive { NSApp.requestUserAttention(.informationalRequest) }
        } else {
            withAnimation { phase = .failed("Cleaning was interrupted (code \(code)).") }
        }
    }

    func reset() {
        freeKB = Cleaner.currentFreeKB()
        withAnimation(.easeInOut(duration: 0.4)) { phase = .idle }
    }
}

// MARK: - Helpers

func formatKB(_ kb: Double) -> String {
    let f = ByteCountFormatter()
    f.countStyle = .file
    f.allowedUnits = [.useMB, .useGB, .useTB]
    return f.string(fromByteCount: Int64(max(0, kb) * 1024))
}

extension Color {
    static let bgTop    = Color(red: 0.05, green: 0.07, blue: 0.13)
    static let bgBottom = Color(red: 0.09, green: 0.11, blue: 0.21)
    static let brandAqua     = Color(red: 0.25, green: 0.85, blue: 0.95)
    static let brandViolet   = Color(red: 0.55, green: 0.40, blue: 1.00)
    static let brandMint     = Color(red: 0.30, green: 0.90, blue: 0.60)
    static let brandAmber    = Color(red: 1.00, green: 0.70, blue: 0.30)
}

// MARK: - Views

struct ContentView: View {
    @StateObject private var cleaner = Cleaner()

    var body: some View {
        ZStack {
            LinearGradient(colors: [.bgTop, .bgBottom], startPoint: .top, endPoint: .bottom)
                .ignoresSafeArea()

            VStack(spacing: 0) {
                Spacer(minLength: 24)

                Orb(phase: cleaner.phase, progress: cleaner.progress)
                    .frame(width: 190, height: 190)
                    .onTapGesture { if cleaner.phase == .idle { cleaner.start() } }

                Spacer(minLength: 20)

                Group {
                    switch cleaner.phase {
                    case .idle:               IdleText(freeKB: cleaner.freeKB)
                    case .scanning, .cleaning: WorkingText(cleaner: cleaner)
                    case .done:               DoneText(cleaner: cleaner)
                    case .failed(let msg):    FailedText(message: msg)
                    }
                }
                .frame(maxWidth: .infinity)
                .transition(.opacity)

                Spacer(minLength: 16)

                BottomButton(cleaner: cleaner)
                    .padding(.bottom, 26)
            }
            .padding(.horizontal, 28)
        }
        .preferredColorScheme(.dark)
    }
}

// The big orb: breathes while idle, spins while working, turns green when done.
struct Orb: View {
    let phase: Phase
    let progress: Double

    private var colors: [Color] {
        switch phase {
        case .idle:                return [.brandAqua, .brandViolet]
        case .scanning, .cleaning: return [.brandViolet, .brandAqua]
        case .done:                return [.brandMint, .brandAqua]
        case .failed:              return [.brandAmber, .brandViolet]
        }
    }

    private var icon: String {
        switch phase {
        case .idle, .scanning, .cleaning: return "sparkles"
        case .done:                       return "checkmark"
        case .failed:                     return "exclamationmark"
        }
    }

    var body: some View {
        TimelineView(.animation) { timeline in
            OrbFrame(t: timeline.date.timeIntervalSinceReferenceDate,
                     working: phase.isWorking,
                     colors: colors,
                     icon: icon,
                     progress: progress)
        }
        .contentShape(Circle())
    }
}

struct OrbFrame: View {
    let t: Double
    let working: Bool
    let colors: [Color]
    let icon: String
    let progress: Double

    private var breathe: CGFloat { working ? 1.0 : CGFloat(1.0 + 0.025 * sin(t * 1.8)) }
    private var glowScale: CGFloat { working ? CGFloat(1.15 + 0.06 * sin(t * 3.0)) : 1.05 }
    private var iconScale: CGFloat { working ? CGFloat(1.0 + 0.08 * sin(t * 4.0)) : 1.0 }
    private var iconTilt: Double { working ? 8.0 * sin(t * 2.5) : 0.0 }
    private var spin: Double { (t * 280.0).truncatingRemainder(dividingBy: 360.0) }

    var body: some View {
        ZStack {
            glow
            orbBody
            if working {
                spinner
                progressRing
                ForEach(0..<3, id: \.self) { i in bubble(i) }
            }
            iconView
        }
        .scaleEffect(breathe)
    }

    private var glow: some View {
        let gradient = RadialGradient(colors: [colors[0].opacity(0.45), Color.clear],
                                      center: .center, startRadius: 40, endRadius: 120)
        return Circle()
            .fill(gradient)
            .scaleEffect(glowScale)
            .blur(radius: 8)
    }

    private var orbBody: some View {
        let gradient = LinearGradient(colors: colors, startPoint: .topLeading, endPoint: .bottomTrailing)
        return Circle()
            .fill(gradient)
            .overlay(Circle().stroke(Color.white.opacity(0.18), lineWidth: 1))
            .padding(18)
            .shadow(color: colors[0].opacity(0.5), radius: 20)
    }

    private var spinner: some View {
        let gradient = AngularGradient(colors: [Color.white.opacity(0), Color.white], center: .center)
        return Circle()
            .trim(from: 0, to: 0.28)
            .stroke(gradient, style: StrokeStyle(lineWidth: 5, lineCap: .round))
            .rotationEffect(.degrees(spin))
            .padding(4)
    }

    private var progressRing: some View {
        Circle()
            .trim(from: 0, to: CGFloat(progress))
            .stroke(Color.white.opacity(0.85), style: StrokeStyle(lineWidth: 3, lineCap: .round))
            .rotationEffect(.degrees(-90))
            .padding(11)
            .animation(.easeOut(duration: 0.6), value: progress)
    }

    private func bubble(_ i: Int) -> some View {
        let k = Double(i)
        let angle = t * (1.4 + k * 0.5) + k * 2.1
        let r = 62.0 + k * 6.0
        let size = CGFloat(8 - 2 * i)
        return Circle()
            .fill(Color.white.opacity(0.85 - k * 0.2))
            .frame(width: size, height: size)
            .offset(x: CGFloat(cos(angle) * r), y: CGFloat(sin(angle) * r))
    }

    private var iconView: some View {
        Image(systemName: icon)
            .font(.system(size: 62, weight: .semibold))
            .foregroundColor(.white)
            .shadow(color: Color.black.opacity(0.25), radius: 6, y: 3)
            .scaleEffect(iconScale)
            .rotationEffect(.degrees(iconTilt))
            .id(icon)
            .transition(.scale.combined(with: .opacity))
    }
}

struct IdleText: View {
    let freeKB: Double

    var body: some View {
        VStack(spacing: 8) {
            Text("Mac Cleaner")
                .font(.system(size: 26, weight: .bold, design: .rounded))
            Text("Free: \(formatKB(freeKB))")
                .font(.system(size: 15, weight: .medium, design: .rounded))
                .foregroundColor(Color.white.opacity(0.75))
            Text("Caches, logs, Trash, old node_modules, Docker images and other things that can be recreated. Documents, photos and backups are not touched.")
                .font(.system(size: 12))
                .foregroundColor(Color.white.opacity(0.5))
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 4)
        }
    }
}

struct WorkingText: View {
    @ObservedObject var cleaner: Cleaner

    var body: some View {
        VStack(spacing: 8) {
            Text(cleaner.phase == .scanning ? "Looking for things to clean" : "Cleaning…")
                .font(.system(size: 20, weight: .semibold, design: .rounded))

            Text(formatKB(cleaner.cleanedKB))
                .font(.system(size: 34, weight: .bold, design: .rounded))
                .monospacedDigit()
                .contentTransition(.numericText())
                .opacity(cleaner.phase == .cleaning ? 1 : 0.0)

            Text(cleaner.status)
                .font(.system(size: 12))
                .foregroundColor(Color.white.opacity(0.55))
                .lineLimit(1)
                .truncationMode(.middle)
                .animation(nil, value: cleaner.status)
        }
    }
}

struct DoneText: View {
    @ObservedObject var cleaner: Cleaner

    var body: some View {
        VStack(spacing: 6) {
            Text(cleaner.cleanedKB > 1024 ? "Freed" : "Everything is already clean")
                .font(.system(size: 17, weight: .medium, design: .rounded))
                .foregroundColor(Color.white.opacity(0.75))

            if cleaner.cleanedKB > 1024 {
                Text(formatKB(cleaner.cleanedKB))
                    .font(.system(size: 44, weight: .heavy, design: .rounded))
                    .foregroundStyle(LinearGradient(colors: [.brandMint, .brandAqua], startPoint: .leading, endPoint: .trailing))
            }

            Text("Free now: \(formatKB(cleaner.freeKB))")
                .font(.system(size: 14, weight: .medium, design: .rounded))
                .foregroundColor(Color.white.opacity(0.7))

            if cleaner.movedToTrashKB > 1024 {
                Text("Installers (\(formatKB(cleaner.movedToTrashKB))) are in the Trash – empty it once you have checked.")
                    .font(.system(size: 11))
                    .foregroundColor(Color.white.opacity(0.5))
                    .multilineTextAlignment(.center)
                    .padding(.top, 6)
            }

            if cleaner.needsFullDiskAccess {
                VStack(spacing: 4) {
                    Text("The Trash was not emptied – the app needs Full Disk Access.")
                        .font(.system(size: 11))
                        .foregroundColor(Color.brandAmber)
                        .multilineTextAlignment(.center)
                    Button("Open Settings") {
                        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles") {
                            NSWorkspace.shared.open(url)
                        }
                    }
                    .buttonStyle(.link)
                    .font(.system(size: 11, weight: .semibold))
                }
                .padding(.top, 6)
            }
        }
    }
}

struct FailedText: View {
    let message: String

    var body: some View {
        VStack(spacing: 8) {
            Text("Something went wrong")
                .font(.system(size: 20, weight: .semibold, design: .rounded))
            Text(message)
                .font(.system(size: 12))
                .foregroundColor(Color.white.opacity(0.6))
                .multilineTextAlignment(.center)
        }
    }
}

struct BottomButton: View {
    @ObservedObject var cleaner: Cleaner

    var body: some View {
        switch cleaner.phase {
        case .idle:
            PillButton(title: "Clean", colors: [.brandAqua, .brandViolet]) { cleaner.start() }
                .keyboardShortcut(.defaultAction)
        case .scanning, .cleaning:
            Text("Keep this window open until it finishes")
                .font(.system(size: 11))
                .foregroundColor(Color.white.opacity(0.4))
                .frame(height: 46)
        case .done:
            PillButton(title: "Done", colors: [.brandMint, .brandAqua]) { NSApp.terminate(nil) }
                .keyboardShortcut(.defaultAction)
        case .failed:
            PillButton(title: "Try again", colors: [.brandAmber, .brandViolet]) { cleaner.reset() }
        }
    }
}

// No @State: on newer SDKs @State is a macro that Command Line Tools do not include.
// The press effect goes through a ButtonStyle (configuration.isPressed).
struct PillButton: View {
    let title: String
    let colors: [Color]
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 16, weight: .semibold, design: .rounded))
                .foregroundColor(.white)
                .frame(width: 200, height: 46)
        }
        .buttonStyle(PillStyle(colors: colors))
    }
}

struct PillStyle: ButtonStyle {
    let colors: [Color]

    func makeBody(configuration: Configuration) -> some View {
        let pressed = configuration.isPressed
        let gradient = LinearGradient(colors: colors, startPoint: .leading, endPoint: .trailing)
        return configuration.label
            .background(Capsule().fill(gradient))
            .overlay(Capsule().stroke(Color.white.opacity(0.2), lineWidth: 1))
            .shadow(color: colors[0].opacity(pressed ? 0.6 : 0.4), radius: pressed ? 6 : 12, y: 4)
            .scaleEffect(pressed ? 0.96 : 1.0)
            .animation(.easeOut(duration: 0.12), value: pressed)
            .contentShape(Capsule())
    }
}
