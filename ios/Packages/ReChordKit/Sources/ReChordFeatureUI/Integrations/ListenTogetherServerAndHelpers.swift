// Listen Together custom server editor sheet, CoreImage QR generator & pasteboard helper.
import CoreImage
import CoreImage.CIFilterBuiltins
import ReChordAudio
import ReChordCore
import ReChordLibrary
import ReChordNetwork
import ReChordDesignSystem
import SwiftUI
import UniformTypeIdentifiers
#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

// MARK: - Custom Server Editor Sheet (Android PartyServerEditor.kt Parity)

struct PartyServerEditorSheet: View {
    let store: ListenTogetherStore
    let colors: ReChordColors

    @Environment(\.dismiss) private var dismiss
    @State private var input = ""
    @State private var statusMessage: String?
    @State private var statusIsGood = false
    @State private var isBusy = false
    @State private var showRemoveConfirm = false
    @State private var activeTask: Task<Void, Never>?

    private var hasStoredCustomServer: Bool {
        !store.customServerURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 18) {
                Text("Point Listen Together at your own self-hosted party server. Leave empty or remove to use the built-in server.")
                    .font(.system(size: 14))
                    .foregroundStyle(colors.onSurfaceVariant)

                // Never prefill or show the built-in default server address here.
                TextField("https://party.example.com", text: $input)
                    .autocorrectionDisabled()
                    #if os(iOS)
                    .textInputAutocapitalization(.never)
                    .keyboardType(.URL)
                    #endif
                    .font(.system(size: 15))
                    .foregroundStyle(colors.onBackground)
                    .padding(.horizontal, 14)
                    .frame(height: 48)
                    .background(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .fill(colors.surfaceVariant)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .stroke(colors.outline, lineWidth: 0.75)
                    )
                    .onChange(of: input) { _, _ in
                        statusMessage = nil
                    }

                if let statusMessage {
                    HStack(spacing: 8) {
                        Circle()
                            .fill(statusIsGood ? Color(red: 0.20, green: 0.78, blue: 0.35) : ReChordPalette.accentRed)
                            .frame(width: 8, height: 8)
                        Text(statusMessage)
                            .font(.system(size: 13).monospacedDigit())
                            .foregroundStyle(statusIsGood ? colors.onBackground : ReChordPalette.accentRed)
                    }
                }

                HStack(spacing: 10) {
                    Button {
                        runTest()
                    } label: {
                        HStack(spacing: 6) {
                            if isBusy {
                                ProgressView()
                                    .controlSize(.small)
                            }
                            Text("Test")
                                .font(.system(size: 15, weight: .semibold))
                        }
                        .foregroundStyle(colors.onBackground)
                        .frame(maxWidth: .infinity)
                        .frame(height: 46)
                        .background(Capsule().fill(colors.surfaceVariant))
                        .overlay(Capsule().stroke(colors.outline, lineWidth: 0.75))
                    }
                    .buttonStyle(.plain)
                    .disabled(isBusy || input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

                    Button {
                        runSave()
                    } label: {
                        Text("Save")
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(colors.onPrimary)
                            .frame(maxWidth: .infinity)
                            .frame(height: 46)
                            .background(Capsule().fill(colors.primary))
                    }
                    .buttonStyle(.plain)
                    .disabled(isBusy || input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    .opacity(input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? 0.45 : 1.0)
                }

                if hasStoredCustomServer && !store.inParty {
                    Button(role: .destructive) {
                        showRemoveConfirm = true
                    } label: {
                        Text("Remove custom server")
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(ReChordPalette.accentRed)
                            .frame(maxWidth: .infinity)
                            .frame(height: 44)
                    }
                    .buttonStyle(.plain)
                    .disabled(isBusy)
                }

                Spacer()
            }
            .padding(20)
            .background(colors.background.ignoresSafeArea())
            .navigationTitle("Custom server")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
            }
        }
        .presentationDetents([.medium])
        .confirmationDialog(
            "Remove custom server?",
            isPresented: $showRemoveConfirm,
            titleVisibility: .visible
        ) {
            Button("Remove custom server", role: .destructive) {
                isBusy = true
                statusMessage = nil
                activeTask?.cancel()
                activeTask = Task {
                    _ = await store.setCustomServerURL("")
                    guard !Task.isCancelled else { return }
                    isBusy = false
                    dismiss()
                }
            }
            Button(ReChordL10n.string("cancel", fallback: "Cancel"), role: .cancel) {}
        }
        .onAppear {
            input = store.customServerURL
        }
        .onDisappear {
            activeTask?.cancel()
            activeTask = nil
        }
    }

    private func runTest() {
        switch ListenTogetherStore.validateServerURL(input) {
        case .invalid(let msg):
            statusMessage = msg
            statusIsGood = false
        case .valid:
            isBusy = true
            statusMessage = nil
            activeTask?.cancel()
            activeTask = Task {
                let probe = await store.probeHealthWithLatency(urlString: input, timeoutSeconds: 5.0)
                guard !Task.isCancelled else { return }
                isBusy = false
                if probe.isOnline {
                    statusMessage = "Online · \(probe.latencyMs) ms"
                    statusIsGood = true
                } else {
                    statusMessage = "Offline — could not reach /healthz"
                    statusIsGood = false
                }
            }
        }
    }

    private func runSave() {
        switch ListenTogetherStore.validateServerURL(input) {
        case .invalid(let msg):
            statusMessage = msg
            statusIsGood = false
        case .valid:
            isBusy = true
            statusMessage = nil
            activeTask?.cancel()
            activeTask = Task {
                _ = await store.setCustomServerURL(input)
                guard !Task.isCancelled else { return }
                isBusy = false
                dismiss()
            }
        }
    }
}

// MARK: - Cross-Platform Helpers (QR & Pasteboard)

@MainActor
enum PartyQRCodeGenerator {
    private static let context = CIContext()

    static func makeImage(from string: String) -> Image? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(string.utf8)
        filter.correctionLevel = "M"
        guard let outputImage = filter.outputImage,
              let cgImage = context.createCGImage(outputImage, from: outputImage.extent) else {
            return nil
        }
        #if canImport(UIKit)
        return Image(uiImage: UIImage(cgImage: cgImage))
        #elseif canImport(AppKit)
        return Image(nsImage: NSImage(cgImage: cgImage, size: NSSize(width: cgImage.width, height: cgImage.height)))
        #else
        return nil
        #endif
    }
}

func copyTextToPasteboard(_ text: String) {
    #if canImport(UIKit)
    UIPasteboard.general.string = text
    #elseif canImport(AppKit)
    NSPasteboard.general.clearContents()
    NSPasteboard.general.setString(text, forType: .string)
    #endif
}
