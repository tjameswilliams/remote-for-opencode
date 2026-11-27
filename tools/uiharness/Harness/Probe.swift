import SwiftUI

// Phase 0 instrumentation for resizable and foldable devices. Records what
// the scene actually reports (size, safe area, size classes, scenePhase)
// every time one of them changes, so a fold, a rotation or a Split View
// entry leaves a timestamped trail instead of a guess.
//
// Lines go to Documents/probe.log in the app container:
//   xcrun simctl get_app_container <device> com.timwilliams.harness.ui data

enum ProbeLog {
    private static let url = FileManager.default
        .urls(for: .documentDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("probe.log")
    private static let start = Date()

    static func reset() { try? FileManager.default.removeItem(at: url) }

    static func write(_ line: String) {
        let stamp = String(format: "%8.3f", Date().timeIntervalSince(start))
        let data = Data("\(stamp) \(line)\n".utf8)
        if let handle = try? FileHandle(forWritingTo: url) {
            handle.seekToEndOfFile()
            handle.write(data)
            try? handle.close()
        } else {
            try? data.write(to: url)
        }
    }
}

struct Probe: ViewModifier {
    @Environment(\.horizontalSizeClass) private var horizontal
    @Environment(\.verticalSizeClass) private var vertical
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.displayScale) private var scale
    @State private var summary = ""

    func body(content: Content) -> some View {
        content
            .background {
                GeometryReader { geometry in
                    Color.clear
                        .onChange(of: geometry.size, initial: true) { record("size", geometry) }
                        .onChange(of: geometry.safeAreaInsets) { record("insets", geometry) }
                        .onChange(of: horizontal) { record("hClass", geometry) }
                        .onChange(of: vertical) { record("vClass", geometry) }
                        .onChange(of: scenePhase) { record("phase", geometry) }
                }
            }
            .overlay(alignment: .center) {
                Text(summary)
                    .font(.system(size: 10, design: .monospaced))
                    .padding(4)
                    .background(.yellow.opacity(0.85))
                    .foregroundStyle(.black)
                    .allowsHitTesting(false)
            }
    }

    private func name(_ sizeClass: UserInterfaceSizeClass?) -> String {
        switch sizeClass {
        case .compact: "compact"
        case .regular: "regular"
        default: "nil"
        }
    }

    private func record(_ event: String, _ geometry: GeometryProxy) {
        let insets = geometry.safeAreaInsets
        let width = geometry.size.width + insets.leading + insets.trailing
        let height = geometry.size.height + insets.top + insets.bottom
        let scene = String(format: "%.0fx%.0f", width, height)
        let safe = String(format: "t%.0f l%.0f b%.0f r%.0f", insets.top, insets.leading, insets.bottom, insets.trailing)
        let line = "\(event): scene=\(scene) safe=[\(safe)] h=\(name(horizontal)) v=\(name(vertical)) "
            + "phase=\(scenePhase) scale=\(scale)"
        ProbeLog.write(line)
        summary = "\(scene) [\(safe)] h=\(name(horizontal)) v=\(name(vertical))"
    }
}

/// A bare system split view with an inspector, to see how many columns the
/// system tiles at each width before any real layout is built on it.
struct SplitProbe<Detail: View>: View {
    @ViewBuilder var detail: Detail
    @State private var visibility: NavigationSplitViewVisibility = .automatic
    @State private var selection: Int? = 1
    @State private var inspector = UserDefaults.standard.bool(forKey: "inspector")

    var body: some View {
        NavigationSplitView(columnVisibility: $visibility) {
            List(1 ..< 30, id: \.self, selection: $selection) { index in
                Label("Session \(index)", systemImage: "bubble.left")
            }
            .navigationTitle("Sessions")
            .background { widthLog("sidebar") }
        } detail: {
            VStack(spacing: 0) {
                IdentityProbe()
                detail
            }
                .navigationTitle("Session \(selection ?? 0)")
                .navigationBarTitleDisplayMode(.inline)
                .background { widthLog("detail") }
                .toolbar {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button { inspector.toggle() } label: {
                            Label("Inspector", systemImage: "sidebar.trailing")
                        }
                    }
                }
        }
        .inspector(isPresented: $inspector) {
            List(1 ..< 20, id: \.self) { index in
                Text("Sources/File\(index).swift").font(.system(.footnote, design: .monospaced))
            }
            .background { widthLog("inspector") }
        }
        .onChange(of: visibility) { ProbeLog.write("visibility: \(visibility)") }
    }

    private func widthLog(_ name: String) -> some View {
        GeometryReader { geometry in
            Color.clear.onChange(of: geometry.size, initial: true) {
                ProbeLog.write(String(format: "column %@: %.0fx%.0f", name, geometry.size.width, geometry.size.height))
            }
        }
    }
}

/// Says whether a view's own state lived through a layout change: the
/// token is minted once per identity, and the object logs its lifetime.
struct IdentityProbe: View {
    final class Marker: ObservableObject {
        let token = String(UUID().uuidString.prefix(4))
        init() { ProbeLog.write("identity born \(token)") }
        deinit { ProbeLog.write("identity died \(token)") }
    }

    @StateObject private var marker = Marker()
    @State private var text = ""
    @Environment(\.horizontalSizeClass) private var sizeClass

    var body: some View {
        TextField("state \(marker.token) column=\(sizeClass == .regular ? "regular" : "compact")", text: $text)
            .textFieldStyle(.roundedBorder)
            .padding(8)
    }
}
