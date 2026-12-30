//
//  FirstRun.swift
//  ios_watchme_v9
//
//  What comes up by itself after signing in, one at a time and in this order: the welcome and recording
//  time cards (NoticeCards.swift), the question about keeping audio (AudioKeep.swift), the tip on the
//  record button. A step starts only once the one before it is known to be over: while something is still
//  being read, or could not be read, nothing later appears. That goes for a welcome the server has not written
//  yet too: the time given does not open without it.
//

import SwiftUI

enum FirstRunStep: Equatable {
    case loading
    /// The cards or the saved choice could not be read; they can be read again.
    case failed
    case cards
    case audioKeep
    /// Everything before the tip is over.
    case ready

    @MainActor
    init(member: String?, cards: NoticeCardQueue, audioKeep: AudioKeepStore) {
        // What was read for the account before never counts for this one
        guard let member, cards.member == member, audioKeep.member == member else {
            self = .loading
            return
        }
        switch cards.phase {
        case .loading: self = .loading
        case .failed: self = .failed
        // The welcome belongs before all of this, and it may still be missing
        case .loaded where audioKeep.welcomeUnknown && !cards.hadWelcome: self = .failed
        case .loaded where !cards.items.isEmpty: self = .cards
        case .loaded:
            switch audioKeep.question {
            case .loading: self = .loading
            case .failed: self = .failed
            case .open: self = .audioKeep
            case .settled: self = .ready
            }
        }
    }

    /// Reads the saved choice first, then the cards: asking for the choice is also when the server adds a
    /// welcome it could not write at sign-up (platform notices.catch_up), so the cards are read with it there.
    /// The cards are read also when the choice could not be: with the welcome among them they can open.
    @MainActor
    static func load(member: String?, isAnonymous: Bool, cards: NoticeCardQueue, audioKeep: AudioKeepStore) async {
        // Keeps the question about the audio from coming up before the cards are read again
        cards.reset(for: member)
        await audioKeep.syncAfterSignIn(member: member, isAnonymous: isAnonymous)
        // Another account meanwhile: its own load reads its cards
        guard !Task.isCancelled, audioKeep.member == member else { return }
        await cards.load(userId: member)
    }

    /// Members who got through it once on this phone are not told when it cannot be read (starting the
    /// app without a connection is ordinary); it is read again when the app comes back to the front.
    static func isDone(for member: String) -> Bool {
        UserDefaults.standard.bool(forKey: "first_run_done_\(member)")
    }

    static func setDone(for member: String) {
        UserDefaults.standard.set(true, forKey: "first_run_done_\(member)")
    }
}

/// Above the footer when the first steps could not be read. The app can be used meanwhile.
struct FirstRunRetryBanner: View {
    let isRetrying: Bool
    let onRetry: () -> Void
    let onLater: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("はじめの案内を読み込めませんでした")
                .font(.system(size: 14, weight: .semibold))
                .foregroundColor(.white)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 12) {
                Spacer(minLength: 0)
                Button(action: onLater) {
                    Text("あとで")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundColor(Color.white.opacity(0.8))
                        .padding(.horizontal, 12)
                        .frame(minHeight: 44)
                }
                Button(action: onRetry) {
                    Group {
                        if isRetrying {
                            ProgressView().tint(Color.darkBase).accessibilityLabel("読み込んでいます")
                        } else {
                            Text("もう一度試す")
                        }
                    }
                    .font(.system(size: 14, weight: .bold))
                    .foregroundColor(Color.darkBase)
                    .frame(minWidth: 96)
                    .padding(.horizontal, 12)
                    .frame(minHeight: 44)
                    .background(Capsule().fill(Color.accentTeal))
                }
            }
            .buttonStyle(.plain)
            .disabled(isRetrying)
        }
        .padding(14)
        .frame(maxWidth: 460)
        .background(
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .fill(Color.darkSurface.opacity(0.97))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .stroke(Color.accentTeal.opacity(0.35), lineWidth: 1)
        )
        .shadow(color: Color.black.opacity(0.22), radius: 18, x: 0, y: 8)
    }
}
