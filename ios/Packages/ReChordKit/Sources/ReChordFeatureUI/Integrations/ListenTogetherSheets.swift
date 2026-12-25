// Listen Together Party create, join, confirm & QR invite sheets.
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

// MARK: - Create Party Sheet (Android ListenTogetherSheets.kt Parity)

struct PartySheetAvatar: View {
    let avatarURL: URL?
    let colors: ReChordColors

    var body: some View {
        ZStack {
            Circle()
                .fill(colors.surfaceVariant)
            Image(systemName: "person.fill")
                .font(.system(size: 18, weight: .medium))
                .foregroundStyle(colors.onSurfaceVariant)
            if let avatarURL {
                SongArtworkView(
                    remoteURL: avatarURL,
                    size: 40,
                    cornerRadius: 20,
                    showsPlaceholderSymbol: false,
                    placeholderColor: .clear,
                    showBorder: false
                )
            }
        }
        .frame(width: 40, height: 40)
        .clipShape(Circle())
    }
}

struct CreatePartySheet: View {
    let store: ListenTogetherStore
    let avatarURL: URL?
    let initialNickname: String
    let colors: ReChordColors
    let onCreated: () -> Void

    @State private var nickname = ""
    @State private var maxMembers = 5
    @State private var isCreating = false
    @State private var errorMessage: String?
    @State private var sheetHeight: CGFloat = 350
    @State private var selectedDetent: PresentationDetent = .height(350)
    @State private var createTask: Task<Void, Never>?

    var body: some View {
        ScrollView(.vertical, showsIndicators: false) {
            VStack(spacing: 0) {
                Text(ReChordL10n.string("listen_together_create", fallback: "Create a party"))
                    .font(.system(size: 22, weight: .bold))
                    .foregroundStyle(colors.onBackground)
                    .multilineTextAlignment(.center)

                Text(ReChordL10n.string(
                    "listen_together_create_sheet_subtitle",
                    fallback: "Pick how you’ll show up, and how many can join."
                ))
                .font(.system(size: 14))
                .foregroundStyle(colors.onSurfaceVariant)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 6)

                HStack(spacing: 14) {
                    PartySheetAvatar(avatarURL: avatarURL, colors: colors)

                    TextField(
                        ReChordL10n.string("listen_together_nickname_hint", fallback: "Nickname for this party"),
                        text: $nickname
                    )
                    .autocorrectionDisabled()
                    .submitLabel(.done)
                    .font(.system(size: 16))
                    .foregroundStyle(colors.onBackground)
                    .padding(.horizontal, 18)
                    .frame(height: 48)
                    .background(
                        Capsule()
                            .fill(colors.surfaceVariant)
                    )
                    .onChange(of: nickname) { _, newValue in
                        if newValue.count > 80 {
                            nickname = String(newValue.prefix(80))
                        }
                        errorMessage = nil
                    }
                }
                .padding(.top, 22)

                HStack(alignment: .center, spacing: 12) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(ReChordL10n.string("listen_together_party_size", fallback: "Party size"))
                            .font(.system(size: 16, weight: .medium))
                            .foregroundStyle(colors.onBackground)
                        Text(ReChordL10n.string("listen_together_party_size_subtitle", fallback: "Choose 2–10 listeners"))
                            .font(.system(size: 13.5))
                            .foregroundStyle(colors.onSurfaceVariant)
                    }

                    Spacer(minLength: 12)

                    HStack(spacing: 4) {
                        Button {
                            maxMembers = max(2, maxMembers - 1)
                        } label: {
                            Image(systemName: "minus")
                                .font(.system(size: 17, weight: .semibold))
                                .foregroundStyle(maxMembers > 2 ? colors.onBackground : colors.onSurfaceVariant.opacity(0.35))
                                .frame(width: 44, height: 44)
                                .contentShape(Circle())
                        }
                        .buttonStyle(.plain)
                        .disabled(maxMembers <= 2)
                        .accessibilityLabel("Decrease party size")

                        Text("\(maxMembers)")
                            .font(.system(size: 16, weight: .semibold).monospacedDigit())
                            .foregroundStyle(colors.onBackground)
                            .frame(minWidth: 28)

                        Button {
                            maxMembers = min(10, maxMembers + 1)
                        } label: {
                            Image(systemName: "plus")
                                .font(.system(size: 17, weight: .semibold))
                                .foregroundStyle(maxMembers < 10 ? colors.onBackground : colors.onSurfaceVariant.opacity(0.35))
                                .frame(width: 44, height: 44)
                                .contentShape(Circle())
                        }
                        .buttonStyle(.plain)
                        .disabled(maxMembers >= 10)
                        .accessibilityLabel("Increase party size")
                    }
                }
                .padding(.top, 18)

                Button {
                    isCreating = true
                    errorMessage = nil
                    createTask?.cancel()
                    createTask = Task {
                        let err = await store.createParty(
                            nickname: nickname,
                            maxMembers: maxMembers,
                            avatarURL: avatarURL
                        )
                        guard !Task.isCancelled else { return }
                        isCreating = false
                        if let err {
                            errorMessage = err
                        } else {
                            onCreated()
                        }
                    }
                } label: {
                    ZStack {
                        if isCreating {
                            ProgressView()
                                .tint(colors.onPrimary)
                        } else {
                            Text(ReChordL10n.string("listen_together_create", fallback: "Create a party"))
                                .font(.system(size: 16, weight: .semibold))
                                .foregroundStyle(colors.onPrimary)
                        }
                    }
                    .frame(maxWidth: .infinity)
                    .frame(height: 52)
                    .background(Capsule().fill(colors.primary))
                }
                .buttonStyle(.plain)
                .disabled(isCreating)
                .padding(.top, 22)

                if let errorMessage, !errorMessage.isEmpty {
                    Text(errorMessage)
                        .font(.system(size: 13))
                        .foregroundStyle(ReChordPalette.accentRed)
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity)
                        .padding(.top, 14)
                }
            }
            .padding(.horizontal, 24)
            .padding(.top, 28)
            .padding(.bottom, 24)
            .frame(maxWidth: .infinity, alignment: .top)
            .onGeometryChange(for: CGFloat.self) { proxy in
                proxy.size.height
            } action: { newHeight in
                let measured = ceil(newHeight)
                if measured > 0, abs(measured - sheetHeight) > 1 {
                    sheetHeight = measured
                    if selectedDetent != .large {
                        selectedDetent = .height(max(300, measured))
                    }
                }
            }
        }
        .scrollBounceBehavior(.basedOnSize)
        .presentationDetents([.height(max(300, sheetHeight)), .large], selection: $selectedDetent)
        .presentationDragIndicator(.visible)
        .presentationBackground(colors.background)
        .onAppear {
            if nickname.isEmpty {
                nickname = initialNickname
            }
        }
        .onDisappear {
            createTask?.cancel()
            createTask = nil
        }
    }
}

// MARK: - Join Code Sheet

struct JoinPartySheet: View {
    let store: ListenTogetherStore
    let colors: ReChordColors
    let onPreviewFound: (PartyPreview, String?) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var code = ""
    @State private var isLookingUp = false
    @State private var errorMessage: String?

    var body: some View {
        NavigationStack {
            VStack(spacing: 20) {
                Text("Enter the 6-character code shared by the party host.")
                    .font(.system(size: 14))
                    .foregroundStyle(colors.onSurfaceVariant)
                    .multilineTextAlignment(.center)
                    .padding(.top, 8)

                PartyCodeField(code: $code, colors: colors)
                    .onChange(of: code) { _, _ in
                        errorMessage = nil
                    }

                if let errorMessage {
                    Text(errorMessage)
                        .font(.system(size: 13))
                        .foregroundStyle(ReChordPalette.accentRed)
                        .multilineTextAlignment(.center)
                }

                Button {
                    isLookingUp = true
                    errorMessage = nil
                    Task {
                        let result = await store.previewParty(code: code)
                        isLookingUp = false
                        switch result {
                        case .success(let preview):
                            onPreviewFound(preview, nil)
                        case .failure(let error):
                            errorMessage = error.localizedDescription
                        }
                    }
                } label: {
                    HStack(spacing: 8) {
                        if isLookingUp {
                            ProgressView()
                                .tint(colors.onPrimary)
                        }
                        Text("Look up party")
                            .font(.system(size: 16, weight: .semibold))
                    }
                    .foregroundStyle(colors.onPrimary)
                    .frame(maxWidth: .infinity)
                    .frame(height: 50)
                    .background(Capsule().fill(colors.primary))
                }
                .buttonStyle(.plain)
                .disabled(code.count < ListenTogetherStore.codeLength || isLookingUp)
                .opacity(code.count < ListenTogetherStore.codeLength ? 0.45 : 1.0)

                Spacer()
            }
            .padding(20)
            .background(colors.background.ignoresSafeArea())
            .navigationTitle("Join party")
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
    }
}

// MARK: - Join Confirmation Sheet

struct JoinConfirmSheet: View {
    let store: ListenTogetherStore
    let preview: PartyPreview
    let serverOverride: String?
    let avatarURL: URL?
    let initialNickname: String
    let colors: ReChordColors
    let onJoined: () -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var nickname = ""
    @State private var isJoining = false
    @State private var errorMessage: String?

    var body: some View {
        NavigationStack {
            VStack(spacing: 18) {
                VStack(spacing: 8) {
                    Text(preview.code.map(String.init).joined(separator: " "))
                        .font(.system(size: 24, weight: .bold, design: .monospaced))
                        .foregroundStyle(colors.onBackground)

                    Text("Hosted by \(preview.hostName)")
                        .font(.system(size: 15, weight: .medium))
                        .foregroundStyle(colors.onBackground)

                    Text("\(preview.memberCount) of \(preview.maxMembers) listeners")
                        .font(.system(size: 13))
                        .foregroundStyle(colors.onSurfaceVariant)

                    if let serverOverride = serverOverride?.trimmingCharacters(in: .whitespacesAndNewlines),
                       !serverOverride.isEmpty {
                        let serverLabel = URLComponents(string: serverOverride)?.host ?? serverOverride
                        HStack(spacing: 5) {
                            Image(systemName: "server.rack")
                                .font(.system(size: 11))
                            Text("Custom server: \(serverLabel)")
                                .font(.system(size: 12, weight: .medium))
                                .lineLimit(1)
                                .truncationMode(.middle)
                        }
                        .foregroundStyle(colors.onSurfaceVariant)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 4)
                        .background(Capsule().fill(colors.surface))
                        .overlay(Capsule().stroke(colors.outline.opacity(0.6), lineWidth: 0.5))
                        .padding(.top, 2)
                    }

                    if let title = preview.currentTrackTitle, !title.isEmpty {
                        HStack(spacing: 6) {
                            Image(systemName: "waveform")
                                .font(.system(size: 12))
                            Text([title, preview.currentTrackArtist].compactMap { $0 }.joined(separator: " · "))
                                .font(.system(size: 13))
                                .lineLimit(1)
                        }
                        .foregroundStyle(colors.onSurfaceVariant)
                        .padding(.top, 2)
                    }
                }
                .frame(maxWidth: .infinity)
                .padding(16)
                .background(
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .fill(colors.surfaceVariant)
                )

                VStack(alignment: .leading, spacing: 8) {
                    Text("DISPLAY NAME")
                        .font(.system(size: 11, weight: .semibold))
                        .tracking(0.35)
                        .foregroundStyle(colors.onSurfaceVariant)
                        .padding(.leading, 4)

                    TextField("Your name in the party", text: $nickname)
                        .autocorrectionDisabled()
                        .font(.system(size: 16))
                        .foregroundStyle(colors.onBackground)
                        .padding(.horizontal, 16)
                        .frame(height: 48)
                        .background(Capsule().fill(colors.surfaceVariant))
                        .overlay(Capsule().stroke(colors.outline, lineWidth: 0.75))
                }

                if preview.isFull {
                    Text("This party is full.")
                        .font(.system(size: 13))
                        .foregroundStyle(ReChordPalette.accentRed)
                        .frame(maxWidth: .infinity, alignment: .leading)
                } else if let errorMessage {
                    Text(errorMessage)
                        .font(.system(size: 13))
                        .foregroundStyle(ReChordPalette.accentRed)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }

                Button {
                    isJoining = true
                    errorMessage = nil
                    Task {
                        let err = await store.joinParty(
                            code: preview.code,
                            nickname: nickname,
                            serverURL: serverOverride,
                            avatarURL: avatarURL
                        )
                        isJoining = false
                        if let err {
                            errorMessage = err
                        } else {
                            onJoined()
                        }
                    }
                } label: {
                    HStack(spacing: 8) {
                        if isJoining {
                            ProgressView()
                                .tint(colors.onPrimary)
                        }
                        Text("Join party")
                            .font(.system(size: 16, weight: .semibold))
                    }
                    .foregroundStyle(colors.onPrimary)
                    .frame(maxWidth: .infinity)
                    .frame(height: 50)
                    .background(Capsule().fill(colors.primary))
                }
                .buttonStyle(.plain)
                .disabled(isJoining || preview.isFull)
                .opacity(preview.isFull ? 0.45 : 1.0)

                Spacer()
            }
            .padding(20)
            .background(colors.background.ignoresSafeArea())
            .navigationTitle("Confirm party")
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
        .onAppear {
            if nickname.isEmpty {
                nickname = initialNickname
            }
        }
    }
}

// MARK: - Invite Sheet (Code + Crisp CoreImage QR + ShareLink)

struct InviteSheet: View {
    let store: ListenTogetherStore
    let colors: ReChordColors

    @Environment(\.dismiss) private var dismiss
    @State private var copied = false
    @State private var cachedQRImage: Image?
    @State private var copyResetTask: Task<Void, Never>?

    private var code: String { store.party.roomCode }
    private var inviteLink: String { store.inviteLink(for: code) }

    var body: some View {
        NavigationStack {
            VStack(spacing: 20) {
                Text(code.map(String.init).joined(separator: " "))
                    .font(.system(size: 30, weight: .bold, design: .monospaced))
                    .foregroundStyle(colors.onBackground)
                    .tracking(2)
                    .padding(.top, 8)

                if let qrImage = cachedQRImage {
                    qrImage
                        .interpolation(.none)
                        .resizable()
                        .scaledToFit()
                        .frame(width: 184, height: 184)
                        .padding(16)
                        .background(
                            RoundedRectangle(cornerRadius: 18, style: .continuous)
                                .fill(Color.white)
                        )
                }

                Text("Friends can scan this QR code or enter the 6-character code in ReChord.")
                    .font(.system(size: 13))
                    .foregroundStyle(colors.onSurfaceVariant)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 12)

                HStack(spacing: 10) {
                    Button {
                        copyTextToPasteboard(code)
                        copied = true
                        copyResetTask?.cancel()
                        copyResetTask = Task { @MainActor in
                            try? await Task.sleep(for: .seconds(1.8))
                            guard !Task.isCancelled else { return }
                            copied = false
                        }
                    } label: {
                        Label(copied ? "Copied" : "Copy code", systemImage: copied ? "checkmark" : "doc.on.doc")
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(colors.onBackground)
                            .frame(maxWidth: .infinity)
                            .frame(height: 46)
                            .background(Capsule().fill(colors.surfaceVariant))
                            .overlay(Capsule().stroke(colors.outline, lineWidth: 0.75))
                    }
                    .buttonStyle(.plain)

                    ShareLink(item: inviteLink) {
                        Label("Share link", systemImage: "square.and.arrow.up")
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(colors.onPrimary)
                            .frame(maxWidth: .infinity)
                            .frame(height: 46)
                            .background(Capsule().fill(colors.primary))
                    }
                    .buttonStyle(.plain)
                }

                Spacer()
            }
            .padding(20)
            .background(colors.background.ignoresSafeArea())
            .navigationTitle("Invite friends")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
        .presentationDetents([.medium, .large])
        .task(id: inviteLink) {
            cachedQRImage = PartyQRCodeGenerator.makeImage(from: inviteLink)
        }
        .onDisappear {
            copyResetTask?.cancel()
            copyResetTask = nil
        }
    }
}
