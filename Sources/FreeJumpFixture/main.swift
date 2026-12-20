import AppKit
import SwiftUI

// Adapted from the deterministic FixtureModel.search behavior and its accessible
// query/result controls in Freefall app/Sources/FixtureApp/main.swift.
// Copyright (c) 2026 Freefall contributors. See ThirdParty/Freefall-MIT.txt.
// No network, telemetry, file operations, global input observation or injection.
final class FixtureAppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
    }
}

@main
struct FreeJumpFixtureApp: App {
    @NSApplicationDelegateAdaptor(FixtureAppDelegate.self) private var delegate

    var body: some Scene {
        WindowGroup("FreeJump Fixture") { FixtureView() }
    }
}

struct FixtureView: View {
    @State private var query = ""
    @State private var note = ""
    @State private var secret = ""
    @State private var result = "No search yet"
    @State private var count = 0

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("FreeJump Fixture").font(.headline)

            TextField("Fixture query", text: $query)
                .accessibilityIdentifier("freejump-fixture-query")
                .onSubmit(search)

            TextField("Fixture note", text: $note)
                .accessibilityIdentifier("freejump-fixture-note")

            SecureField("Fixture secret (must never be read)", text: $secret)
                .accessibilityIdentifier("freejump-fixture-secret")

            HStack {
                Button("Check fixture") { search() }
                    .accessibilityIdentifier("freejump-fixture-check")
                Button("Reset fixture") { reset() }
                    .accessibilityIdentifier("freejump-fixture-reset")
            }

            Text(result).accessibilityIdentifier("freejump-fixture-result")
            Text("Checks: \(count)").accessibilityIdentifier("freejump-fixture-count")
        }
        .padding(24)
        .frame(minWidth: 380, minHeight: 240)
    }

    private func search() {
        count += 1
        result = query.isEmpty ? "Type something first" : "Results for \(query)"
    }

    private func reset() {
        query = ""
        note = ""
        secret = ""
        result = "No search yet"
        count = 0
    }
}
