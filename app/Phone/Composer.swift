import RemoteKit
import PhotosUI
import SwiftUI
import UniformTypeIdentifiers

/// The prompt bar, following the shape Claude and ChatGPT have converged
/// on: attachments strip, text field, then a control row — add-context and
/// model on the left, dictate and send on the right, all inside one rounded
/// container.
///
/// Circular 36pt controls: the earlier inline icons sat under the 44pt
/// touch target and read small against the field.
struct Composer: View {
    @Binding var input: String
    let running: Bool
    @ObservedObject var dictation: Dictation
    @ObservedObject var attachments: PromptAttachments
    @ObservedObject var models: ModelChoice
    @ObservedObject var agents: AgentStore
    @ObservedObject var mcp: McpStore
    let onDictate: () -> Void
    let onSend: () -> Void

    @State private var photoSelection: [PhotosPickerItem] = []
    @FocusState private var focused: Bool
    @State private var showingPhotos = false
    @State private var showingFiles = false
    @State private var showingCamera = false
    /// Something is being dragged over the bar.
    @State private var dropTargeted = false

    private var empty: Bool {
        input.trimmingCharacters(in: .whitespaces).isEmpty
    }

    /// Send needs something to send — text or files; stop is always
    /// available while a turn runs.
    private var sendEnabled: Bool { running || !empty || !attachments.isEmpty }

    var body: some View {
        VStack(spacing: 8) {
            if !attachments.isEmpty {
                AttachmentStrip(attachments: attachments)
            }

            TextField(
                dictation.recording ? "Listening…" : "Ask the agent…",
                text: $input, axis: .vertical
            )
            .textFieldStyle(.plain)
            .lineLimit(1 ... 6)
            .focused($focused)
            .frame(maxWidth: .infinity, alignment: .leading)
            // A tap anywhere near the text focuses it, not only on the
            // line itself, and the bottom padding is the gutter that keeps
            // a tap meant for the text off the controls below.
            .padding(.vertical, 4)
            .contentShape(Rectangle())
            .onTapGesture { focused = true }
            .padding(.bottom, 6)

            // Spelled out where there is room; the agent folds to an icon
            // where there is not (a small phone, the cover screen of a
            // folding one, a split-screen half), and then the effort
            // level folds to a glyph. Past that the model name truncates,
            // which is the last resort because it is the chip people read
            // most.
            ViewThatFits(in: .horizontal) {
                controls(compact: false)
                controls(compact: true)
                controls(compact: true, tight: true)
            }
        }
        // Room around the text on the top and sides; the bottom stays
        // tighter because the controls carry their own padding.
        .padding(.horizontal, 16)
        .padding(.top, 14)
        .padding(.bottom, 10)
        .background(
            RoundedRectangle(cornerRadius: 26, style: .continuous)
                .fill(Color.primary.opacity(0.06))
                .overlay(
                    RoundedRectangle(cornerRadius: 26, style: .continuous)
                        .stroke(
                            dropTargeted ? Color.accentColor : Color.primary.opacity(0.08),
                            lineWidth: dropTargeted ? 2 : 1
                        )
                )
        )
        // Files and images dragged in from another app, which a phone
        // with two apps side by side makes an ordinary thing to do.
        .onDrop(of: [.image, .fileURL, .item], isTargeted: $dropTargeted, perform: accept)
        // A hardware keyboard's Escape puts the keyboard focus down, the
        // way it leaves a field anywhere else.
        .onKeyPress(.escape) {
            guard focused else { return .ignored }
            focused = false
            return .handled
        }
        .onChange(of: input) { old, new in liftLargeInsertion(from: old, to: new) }
        .padding(.horizontal, 10)
        .padding(.bottom, 8)
        .animation(.easeInOut(duration: 0.15), value: dictation.recording)
        .animation(.easeInOut(duration: 0.15), value: sendEnabled)
        .animation(.easeInOut(duration: 0.2), value: attachments.items.count)
        .photosPicker(
            isPresented: $showingPhotos, selection: $photoSelection,
            maxSelectionCount: 5, matching: .images
        )
        .onChange(of: photoSelection) {
            let picked = photoSelection
            photoSelection = []
            Task { await attachments.load(picked) }
        }
        .fileImporter(
            isPresented: $showingFiles, allowedContentTypes: [.item],
            allowsMultipleSelection: true
        ) { result in
            guard case let .success(urls) = result else { return }
            for url in urls { attachments.add(fileAt: url) }
        }
        .sheet(isPresented: $showingCamera) {
            CameraPicker { image in attachments.add(image: image) }
                .ignoresSafeArea()
        }
    }

    private func controls(compact: Bool, tight: Bool = false) -> some View {
        HStack(spacing: 8) {
            addMenu
            // Always present, even before the catalogue arrives:
            // hiding it made a failed fetch look like a missing
            // feature, which is exactly how it was first reported.
            // It takes the row's spare width before the spacer does, so
            // the name is cut only when there is none left.
            ModelMenu(choice: models, compact: tight)
                .layoutPriority(1)
            if !agents.agents.isEmpty {
                AgentMenu(agents: agents, compact: compact)
            }
            Spacer(minLength: 4)
            if !dictation.unavailable {
                CircleButton(
                    systemName: dictation.recording ? "mic.fill" : "mic",
                    foreground: dictation.recording ? .white : .primary,
                    background: dictation.recording ? Color.red : Color.primary.opacity(0.08),
                    action: onDictate
                )
                .accessibilityLabel(dictation.recording ? "Stop dictation" : "Dictate")
            }
            CircleButton(
                systemName: running ? "stop.fill" : "arrow.up",
                foreground: sendEnabled ? .white : .secondary,
                background: sendEnabled ? Color.accentColor : Color.primary.opacity(0.08),
                action: onSend
            )
            .disabled(!sendEnabled)
            .accessibilityLabel(running ? "Stop the agent" : "Send")
            // Return alone still breaks the line, as it does on the
            // software keyboard. Stop takes Xcode's chord, and not the
            // send chord: a second Command-Return must never be what
            // halts a turn.
            .keyboardShortcut(running
                ? KeyboardShortcut(".", modifiers: .command)
                : KeyboardShortcut(.return, modifiers: .command))
        }
    }

    /// A large block of text that lands in the field at once (a paste, a
    /// dropped clipping) is lifted out into an attachment chip: the field
    /// stays quick, and the text rides with the message like any file.
    /// Typing never inserts this much at once.
    private func liftLargeInsertion(from old: String, to new: String) {
        guard new.count - old.count > PromptAttachments.pasteCharacterLimit else { return }
        let before = Array(old), after = Array(new)
        var prefix = 0
        while prefix < before.count, prefix < after.count, before[prefix] == after[prefix] { prefix += 1 }
        var suffix = 0
        while suffix < before.count - prefix, suffix < after.count - prefix,
              before[before.count - 1 - suffix] == after[after.count - 1 - suffix] {
            suffix += 1
        }
        let inserted = String(after[prefix ..< after.count - suffix])
        guard PromptAttachments.isLargePaste(inserted) else { return }
        attachments.add(pastedText: inserted)
        input = old
    }

    private func accept(_ providers: [NSItemProvider]) -> Bool {
        let tray = attachments
        for provider in providers {
            if provider.hasItemConformingToTypeIdentifier(UTType.image.identifier) {
                let name = (provider.suggestedName ?? "dropped") + ".jpg"
                _ = provider.loadDataRepresentation(forTypeIdentifier: UTType.image.identifier) { data, _ in
                    guard let data else { return }
                    Task { @MainActor in tray.add(imageData: data, name: name) }
                }
            } else {
                _ = provider.loadFileRepresentation(forTypeIdentifier: UTType.item.identifier) { url, _ in
                    // The file is only lent for the length of this call;
                    // keep a copy under its own name until it is staged.
                    guard let url else { return }
                    let folder = FileManager.default.temporaryDirectory
                        .appendingPathComponent(UUID().uuidString, isDirectory: true)
                    let copy = folder.appendingPathComponent(url.lastPathComponent)
                    do {
                        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                        try FileManager.default.copyItem(at: url, to: copy)
                    } catch { return }
                    Task { @MainActor in
                        tray.add(fileAt: copy)
                        try? FileManager.default.removeItem(at: folder)
                    }
                }
            }
        }
        return !providers.isEmpty
    }

    private var addMenu: some View {
        Menu {
            Button {
                showingPhotos = true
            } label: {
                Label("Photo Library", systemImage: "photo.on.rectangle")
            }
            if UIImagePickerController.isSourceTypeAvailable(.camera) {
                Button {
                    showingCamera = true
                } label: {
                    Label("Take Photo", systemImage: "camera")
                }
            }
            Button {
                showingFiles = true
            } label: {
                Label("Files", systemImage: "folder")
            }
            // A text field takes pasted text and nothing else, so a
            // copied screenshot needs its own way in.
            Button {
                if let image = UIPasteboard.general.image {
                    attachments.add(image: image, name: "pasted.jpg")
                } else {
                    attachments.error = "There's no image on the clipboard."
                }
            } label: {
                Label("Paste Image", systemImage: "doc.on.clipboard")
            }
            // Which MCP servers' tools the conversation gets. It is set
            // once and left, so it lives here and not in the row, whose
            // width the model's name needs more. Only there when the
            // user's OpenCode has MCP servers at all.
            if mcp.configured {
                Divider()
                Menu {
                    McpMenuItems(mcp: mcp)
                } label: {
                    Label(mcp.label, systemImage: "wrench.and.screwdriver")
                }
            }
        } label: {
            // Tinted while some servers are off: a conversation missing
            // tools it usually has is worth saying where it can be seen.
            Image(systemName: "plus")
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(mcp.filtered ? Color.clay : Color.primary)
                .frame(width: 36, height: 36)
                .background(Circle().fill(mcp.filtered
                    ? Color.clay.opacity(0.15) : Color.primary.opacity(0.08)))
        }
        // Menu tints its label with the accent colour; these are chrome,
        // not calls to action — the send button is the only accent here.
        .tint(.primary)
        .accessibilityLabel(addLabel)
    }

    private var addLabel: String {
        guard mcp.configured else { return "Add files to the conversation" }
        return "Add files, or choose tools: \(mcp.enabledCount) of \(mcp.servers.count) MCP servers on"
    }
}

/// UIKit's camera, wrapped — SwiftUI still has no native capture view.
struct CameraPicker: UIViewControllerRepresentable {
    let onCapture: (UIImage) -> Void
    @Environment(\.dismiss) private var dismiss

    func makeUIViewController(context: Context) -> UIImagePickerController {
        let picker = UIImagePickerController()
        picker.sourceType = .camera
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_: UIImagePickerController, context _: Context) {}

    func makeCoordinator() -> Coordinator {
        Coordinator(onCapture: onCapture, dismiss: { dismiss() })
    }

    final class Coordinator: NSObject, UIImagePickerControllerDelegate,
        UINavigationControllerDelegate {
        private let onCapture: (UIImage) -> Void
        private let dismiss: () -> Void

        init(onCapture: @escaping (UIImage) -> Void, dismiss: @escaping () -> Void) {
            self.onCapture = onCapture
            self.dismiss = dismiss
        }

        func imagePickerController(
            _: UIImagePickerController,
            didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]
        ) {
            if let image = info[.originalImage] as? UIImage { onCapture(image) }
            dismiss()
        }

        func imagePickerControllerDidCancel(_: UIImagePickerController) {
            dismiss()
        }
    }
}
