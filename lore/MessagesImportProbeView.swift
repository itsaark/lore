#if DEBUG
import SwiftUI
import UIKit

struct MessagesImportProbeView: View {
    @Environment(\.openURL) private var openURL
    @Environment(\.scenePhase) private var scenePhase
    @State private var snapshot = MessagesImportProbeStore.Snapshot()
    @State private var sessionID: String?
    @State private var errorMessage: String?
    @State private var updatingSelection = false
    @State private var confirmingDelete = false

    private let store = MessagesImportProbeStore.shared

    var body: some View {
        List {
            Section {
                Button("Start probe session", action: startSession)
                    .foregroundStyle(LoreTheme.ink)
                    .loreListRow()
                if let sessionID {
                    LabeledContent("Session ID", value: sessionID)
                        .font(.footnote.monospaced())
                        .textSelection(.enabled)
                        .loreListRow()
                }
                if let errorMessage {
                    Text(errorMessage)
                        .foregroundStyle(LoreTheme.secondaryInk)
                        .loreListRow()
                }
            }

            Section {
                let labels = snapshot.conversationLabels
                if labels.isEmpty {
                    Text("Run the Shortcut to receive conversation labels.")
                        .foregroundStyle(LoreTheme.secondaryInk)
                        .loreListRow()
                }
                ForEach(labels, id: \.self) { label in
                    selectionRow(label)
                }
                ForEach(snapshot.selectedLabels.filter { !labels.contains($0) }, id: \.self) { label in
                    selectionRow(label, saved: true)
                }
            } header: {
                LoreSectionHeader("Conversation picker · \(snapshot.selectedLabels.count) selected")
            }
            .disabled(updatingSelection)

            Section {
                if snapshot.captures.isEmpty {
                    Text("No captures yet.")
                        .foregroundStyle(LoreTheme.secondaryInk)
                        .loreListRow()
                }
                ForEach(snapshot.captures) { capture in
                    NavigationLink {
                        MessagesImportProbeCaptureView(captureID: capture.id)
                    } label: {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(capture.intentName == .conversations ? "Conversations" : "Messages batch")
                                .font(.body.weight(.medium))
                                .foregroundStyle(LoreTheme.ink)
                            if let label = capture.conversationLabel {
                                Text(verbatim: label)
                                    .lineLimit(1)
                            }
                            Text("\(capture.receivedAt.formatted(date: .abbreviated, time: .standard)) · \(capture.characterCount) chars · \(capture.fileCount) files")
                            Text(verbatim: capture.sessionID)
                                .font(.caption.monospaced())
                                .lineLimit(1)
                        }
                        .font(.footnote)
                        .foregroundStyle(LoreTheme.secondaryInk)
                    }
                    .loreListRow()
                }
            } header: {
                LoreSectionHeader("Received envelopes")
            }

            Section {
                Button("Delete all probe data", role: .destructive) { confirmingDelete = true }
                    .loreListRow()
            }
        }
        .listStyle(.insetGrouped)
        .loreGroupedList()
        .loreNavigationBar()
        .navigationTitle("Messages Import Probe")
        .navigationBarTitleDisplayMode(.inline)
        .task { await refresh() }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { Task { await refresh() } }
        }
        .refreshable { await refresh() }
        .confirmationDialog("Delete all probe data?", isPresented: $confirmingDelete, titleVisibility: .visible) {
            Button("Delete all probe data", role: .destructive) { Task { await deleteAll() } }
        } message: {
            Text("This clears received envelopes and selected conversations.")
        }
    }

    private func selectionRow(_ label: String, saved: Bool = false) -> some View {
        Toggle(isOn: Binding(
            get: { snapshot.selectedLabels.contains(label) },
            set: { isSelected in
                updatingSelection = true
                Task {
                    defer { updatingSelection = false }
                    do {
                        snapshot.selectedLabels = try await store.setSelected(isSelected, label: label)
                        errorMessage = nil
                    } catch {
                        errorMessage = "Could not save the conversation selection."
                    }
                }
            }
        )) {
            VStack(alignment: .leading) {
                Text(verbatim: label)
                    .foregroundStyle(LoreTheme.ink)
                if saved {
                    Text("Saved from an earlier capture")
                        .font(.footnote)
                        .foregroundStyle(LoreTheme.secondaryInk)
                }
            }
        }
        .loreListRow()
    }

    private func startSession() {
        let id = UUID().uuidString
        var components = URLComponents()
        components.scheme = "shortcuts"
        components.host = "run-shortcut"
        components.queryItems = [
            URLQueryItem(name: "name", value: "Lore Import Probe"),
            URLQueryItem(name: "input", value: "text"),
            URLQueryItem(name: "text", value: id)
        ]
        guard let url = components.url else { return }
        sessionID = id
        errorMessage = nil
        openURL(url) { accepted in
            if !accepted { errorMessage = "Could not open the Lore Import Probe Shortcut." }
        }
    }

    private func refresh() async {
        do {
            snapshot = try await store.snapshot()
        } catch {
            errorMessage = "Could not read probe data. Keep the iPhone unlocked and pull to refresh."
        }
    }

    private func deleteAll() async {
        do {
            try await store.deleteAll()
            snapshot = .init()
            sessionID = nil
            errorMessage = nil
        } catch {
            errorMessage = "Could not delete probe data. Keep the iPhone unlocked and try again."
        }
    }
}

private struct MessagesImportProbeCaptureView: View {
    let captureID: UUID
    @State private var envelope: MessagesImportProbeEnvelope?
    @State private var inventory = MessagesImportProbeInventory()
    @State private var showsFullPayload = false
    @State private var errorMessage: String?

    private let store = MessagesImportProbeStore.shared
    private let displayLimit = 16_000

    var body: some View {
        List {
            if let envelope {
                Section {
                    LabeledContent("Intent", value: envelope.intentName.rawValue).loreListRow()
                    LabeledContent("Session ID", value: envelope.sessionID).loreListRow()
                    dateRow("Received at", envelope.receivedAt)
                    if let label = envelope.parameters.conversationLabel {
                        LabeledContent("Conversation", value: label).loreListRow()
                    }
                    if let start = envelope.parameters.windowStart { dateRow("Window start", start) }
                    if let end = envelope.parameters.windowEnd { dateRow("Window end", end) }
                    Button("Copy envelope JSON") { Task { await copyEnvelope() } }
                        .loreListRow()
                }

                if !inventory.keyCounts.isEmpty || inventory.oldestDate != nil {
                    Section {
                        if let oldest = inventory.oldestDate { dateRow("Oldest date found", oldest) }
                        if let newest = inventory.newestDate { dateRow("Newest date found", newest) }
                        ForEach(inventory.keyCounts.keys.sorted(), id: \.self) { key in
                            LabeledContent {
                                Text(inventory.keyCounts[key, default: 0], format: .number)
                            } label: {
                                Text(verbatim: key)
                            }
                            .loreListRow()
                        }
                    } header: {
                        LoreSectionHeader("Field inventory")
                    }
                }

                Section {
                    if let raw = envelope.rawPayload {
                        Button("Copy raw payload") { copy(raw) }
                            .loreListRow()
                        if raw.isEmpty {
                            Text("Empty text received.").loreListRow()
                        } else {
                            let previewEnd = raw.index(raw.startIndex, offsetBy: displayLimit, limitedBy: raw.endIndex) ?? raw.endIndex
                            if !showsFullPayload && previewEnd < raw.endIndex {
                                rawText(String(raw[..<previewEnd]))
                                Button("Show full payload") { showsFullPayload = true }
                                    .loreListRow()
                            } else {
                                rawText(raw)
                            }
                        }
                    } else {
                        Text("No text payload received.").loreListRow()
                    }
                } header: {
                    LoreSectionHeader("Raw payload")
                }

                if let files = envelope.files {
                    ForEach(files.indices, id: \.self) { index in
                        fileSection(files[index])
                    }
                }
            }
            if let errorMessage {
                Text(errorMessage).loreListRow()
            }
        }
        .listStyle(.insetGrouped)
        .loreGroupedList()
        .loreNavigationBar()
        .foregroundStyle(LoreTheme.ink)
        .navigationTitle("Probe Capture")
        .navigationBarTitleDisplayMode(.inline)
        .task {
            do {
                (envelope, inventory) = try await store.inspection(id: captureID)
            } catch {
                errorMessage = "Could not read this probe capture."
            }
        }
    }

    private func fileSection(_ file: MessagesImportProbeEnvelope.FilePreview) -> some View {
        Section {
            LabeledContent("Filename", value: file.filename).loreListRow()
            if let size = file.sizeBytes {
                LabeledContent("Size", value: "\(size) bytes").loreListRow()
            }
            if let type = file.contentType {
                LabeledContent("Type", value: type).loreListRow()
            }
            if let preview = file.textPreview {
                Button("Copy file text preview") { copy(preview) }
                    .loreListRow()
                rawText(preview)
            } else {
                Text("No readable text preview.").loreListRow()
            }
        } header: {
            LoreSectionHeader("File · first 64 KB of text")
        }
    }

    private func dateRow(_ label: String, _ date: Date) -> some View {
        LabeledContent(label, value: Date.ISO8601FormatStyle(includingFractionalSeconds: true).format(date))
            .font(.footnote.monospaced())
            .textSelection(.enabled)
            .loreListRow()
    }

    private func rawText(_ text: String) -> some View {
        Text(verbatim: text)
            .font(.footnote.monospaced())
            .textSelection(.enabled)
            .loreListRow()
    }

    private func copy(_ text: String) {
        UIPasteboard.general.setItems([["public.utf8-plain-text": text]], options: [.localOnly: true])
    }

    private func copyEnvelope() async {
        do {
            copy(try await store.envelopeJSON(id: captureID))
        } catch {
            errorMessage = "Could not copy this probe capture."
        }
    }
}
#endif
