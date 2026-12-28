//
//  MemberRegistration.swift
//  ios_watchme_v9
//
//  Whether the signed-in login is a WatchMe member (has a profile in public.users), and making it one.
//  Nothing of the account works without the profile, so the app counts as signed in only once it is there
//  (2026-12-27: people were asked about keeping audio before it existed, and could not get past the question).
//  The server decides who may be registered (platform backend/common/registration.py).
//

import Foundation

/// The server's answer that this login is not a member and will not be made one without signing in again.
struct SignInRequiredError: LocalizedError {
    var errorDescription: String? { "会員情報が見つかりませんでした。ログインし直してください。" }
}

enum MemberState {
    case member(UserProfile)
    case signInRequired
    /// Could not be known (no connection, the server failed): neither a member nor not one.
    case unavailable
}

struct MemberRegistration {
    /// The person has just signed in / a session was found on the phone / only ask.
    enum Mode: String { case signIn = "sign_in", restore, check }

    /// The profile as this login may read it; nil when no row came back.
    var fetchProfile: (_ userId: String) async throws -> UserProfile?
    /// Whether the login is a member after the call.
    var register: (_ mode: Mode, _ name: String?) async throws -> Bool
    var pause: () async -> Void = { try? await Task.sleep(nanoseconds: 1_000_000_000) }

    func resolve(userId: String, mode: Mode, name: String? = nil) async -> MemberState {
        for attempt in 1...2 {
            if attempt > 1 { await pause() }
            do {
                if let profile = try await fetchProfile(userId) { return .member(profile) }
                // No row can also mean the read went out without the session, so the server is asked
                guard try await register(mode, name) else { return .signInRequired }
                if let profile = try await fetchProfile(userId) { return .member(profile) }
            } catch is SignInRequiredError {
                return .signInRequired
            } catch {
                print("⚠️ MemberRegistration: attempt \(attempt) failed: \(error)")
            }
        }
        return .unavailable
    }
}
