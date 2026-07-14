import SwiftUI

struct CaptureAccessoryBar: View {
    @Environment(\.colorScheme) private var colorScheme
    @ObservedObject var model: CaptureQueueModel
    @State private var receiptItem: LinxCaptureQueueItem?

    let onChooseFiles: () -> Void
    let onChoosePhotos: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Menu {
                    Button(action: onChooseFiles) {
                        Label("Choose Files", systemImage: "folder")
                    }
                    .disabled(model.canCaptureFiles == false)

                    Button(action: onChoosePhotos) {
                        Label("Choose Photos", systemImage: "photo.on.rectangle")
                    }
                    .disabled(model.canCapturePhotos == false)
                } label: {
                    HStack(spacing: 6) {
                        if model.isCheckingAvailability {
                            ProgressView()
                                .controlSize(.mini)
                        } else {
                            Image(systemName: "tray.and.arrow.down")
                        }
                        Text("Store")
                            .font(.footnote.weight(.semibold))
                    }
                    .padding(.horizontal, 11)
                    .padding(.vertical, 7)
                    .background(LinxChatPalette.surface(for: colorScheme), in: Capsule())
                    .overlay {
                        Capsule()
                            .stroke(LinxChatPalette.stroke(for: colorScheme), lineWidth: 1)
                    }
                }
                .disabled(model.isCaptureAvailable == false)
                .accessibilityIdentifier("capture-store-menu")
                .accessibilityHint(model.isCaptureAvailable ? "Store files in your LinX context" : "Capture service unavailable")

                if model.items.isEmpty {
                    Text(emptyStatusText)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .frame(maxWidth: .infinity, alignment: .leading)
                } else {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            ForEach(model.items) { item in
                                CaptureItemChip(
                                    item: item,
                                    onRetry: { model.retry(item.id) },
                                    onRemove: { model.remove(item.id) },
                                    onOpenReceipt: { receiptItem = item }
                                )
                            }
                        }
                        .padding(.vertical, 1)
                    }
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)

            if let errorMessage = model.errorMessage, errorMessage.isEmpty == false {
                HStack(spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(LinxChatPalette.warning)

                    Text(errorMessage)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                        .frame(maxWidth: .infinity, alignment: .leading)

                    Button(action: model.dismissError) {
                        Image(systemName: "xmark")
                            .font(.caption.weight(.bold))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Dismiss capture error")
                }
                .padding(.horizontal, 14)
                .padding(.bottom, 8)
            }
        }
        .background(.thinMaterial)
        .sheet(item: $receiptItem) { item in
            CaptureReceiptView(item: item)
        }
    }

    private var emptyStatusText: String {
        if model.isCheckingAvailability {
            return "Checking secure storage…"
        }
        if model.isCaptureAvailable {
            return "Files and photos become durable context"
        }
        return "Secure storage is unavailable"
    }
}

private struct CaptureItemChip: View {
    let item: LinxCaptureQueueItem
    let onRetry: () -> Void
    let onRemove: () -> Void
    let onOpenReceipt: () -> Void

    var body: some View {
        HStack(spacing: 6) {
            statusIcon

            VStack(alignment: .leading, spacing: 0) {
                Text(item.originalFileName)
                    .font(.caption2.weight(.semibold))
                    .lineLimit(1)
                Text(statusText)
                    .font(.caption2)
                    .foregroundStyle(statusColor)
                    .lineLimit(1)
            }
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 5)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .stroke(statusColor.opacity(0.22), lineWidth: 1)
        }
        .frame(maxWidth: 190)
        .contentShape(Rectangle())
        .onTapGesture {
            if item.receipt != nil {
                onOpenReceipt()
            }
        }
        .contextMenu {
            if item.receipt != nil {
                Button(action: onOpenReceipt) {
                    Label("View Receipt", systemImage: "doc.text.magnifyingglass")
                }
            }

            if item.state == .failed {
                Button(action: onRetry) {
                    Label("Retry", systemImage: "arrow.clockwise")
                }
            }

            if item.state.isActive == false {
                Button(role: .destructive, action: onRemove) {
                    Label("Remove", systemImage: "trash")
                }
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(item.originalFileName), \(statusText)")
        .accessibilityAction(named: "View receipt") {
            if item.receipt != nil {
                onOpenReceipt()
            }
        }
    }

    @ViewBuilder
    private var statusIcon: some View {
        switch item.state {
        case .planning, .uploading:
            ProgressView()
                .controlSize(.mini)
        case .queued:
            Image(systemName: "clock")
                .foregroundStyle(.secondary)
        case .committed:
            Image(systemName: "checkmark.circle.fill")
                .foregroundStyle(LinxChatPalette.accent)
        case .failed:
            Button(action: onRetry) {
                Image(systemName: "arrow.clockwise.circle.fill")
                    .foregroundStyle(LinxChatPalette.warning)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Retry \(item.originalFileName)")
        }
    }

    private var statusText: String {
        switch item.state {
        case .queued:
            return "Queued"
        case .planning:
            return "Planning"
        case .uploading:
            return "Uploading"
        case .committed:
            return "Stored"
        case .failed:
            return item.retryable ? "Retry needed" : "Failed"
        }
    }

    private var statusColor: Color {
        switch item.state {
        case .committed:
            return LinxChatPalette.accent
        case .failed:
            return LinxChatPalette.warning
        default:
            return .secondary
        }
    }
}

private struct CaptureReceiptView: View {
    @Environment(\.dismiss) private var dismiss
    let item: LinxCaptureQueueItem

    var body: some View {
        NavigationStack {
            List {
                Section("File") {
                    LabeledContent("Name", value: item.originalFileName)
                    LabeledContent("Size", value: ByteCountFormatter.string(fromByteCount: item.byteCount, countStyle: .file))
                    LabeledContent("SHA-256") {
                        Text(item.sha256)
                            .font(.caption.monospaced())
                            .textSelection(.enabled)
                    }
                }

                if let receipt = item.receipt {
                    Section("Stored Resources") {
                        receiptRow("Source", uri: receipt.sourceURI)
                        receiptRow("Candidate", uri: receipt.candidateURI)
                        receiptRow("Event", uri: receipt.eventURI)
                    }
                }
            }
            .navigationTitle("Capture Receipt")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done", action: dismiss.callAsFunction)
                }
            }
        }
    }

    @ViewBuilder
    private func receiptRow(_ title: String, uri: String) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(title)
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
            if let url = URL(string: uri) {
                Link(destination: url) {
                    Text(uri)
                        .font(.caption.monospaced())
                        .multilineTextAlignment(.leading)
                }
            } else {
                Text(uri)
                    .font(.caption.monospaced())
                    .textSelection(.enabled)
            }
        }
        .padding(.vertical, 2)
    }
}
