import SwiftUI
import UIKit

/// Gets the car's log and opens the share sheet for it, so the USB stick can stay in the car.
struct CarLogCard: View {
    @ObservedObject private var accentManager = AccentThemeManager.shared
    @Environment(\.menuTokens) private var tokens
    @ObservedObject private var link = CarLink.shared

    @State private var log: LogFile?
    @State private var problem: String?
    @State private var working = false

    private struct LogFile: Identifiable {
        let url: URL
        var id: URL { url }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Car log").font(.headline).foregroundStyle(tokens.colors.textPrimary)
            Text(problem ?? "One file with the unit, its version, your answers and the log. Without names, numbers or songs.")
                .font(.footnote)
                .foregroundStyle(tokens.colors.textSecondary)
            Button {
                Task { await get() }
            } label: {
                Label(working ? "Getting the Log…" : "Send the Car's Log", systemImage: "square.and.arrow.up")
                    .frame(maxWidth: .infinity, minHeight: 32)
            }
            .buttonStyle(.bordered)
            .tint(accentManager.current.accent)
            .disabled(working)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .menuCardStyle()
        .sheet(item: $log) { CarLogSheet(url: $0.url) }
    }

    private func get() async {
        working = true
        problem = nil
        defer { working = false }
        do {
            log = LogFile(url: try await link.fetchLog())
        } catch let r as CarLink.Refused {
            problem = r.status == 404 ? "Update Bluetooth+ on the car to 0.40 first." : "The car didn't send its log. Try again."
        } catch {
            problem = "The car can't be reached right now."
        }
    }
}

private struct CarLogSheet: UIViewControllerRepresentable {
    let url: URL

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: [url], applicationActivities: nil)
    }

    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}
