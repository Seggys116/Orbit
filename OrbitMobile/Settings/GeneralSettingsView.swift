import SwiftUI
import UIKit

struct GeneralSettingsView: View {
    @State private var confirmingClearList = false

    private var downloads: MobileDownloadManager { MobileDownloadManager.shared }

    var body: some View {
        let records = downloads.records
        let inProgress = records.filter(\.isActive).count
        let paused = records.filter { $0.item.state == .paused }.count
        let clearable = records.count - inProgress - paused
        Form {
            Section {
                LabeledContent("Downloading", value: "\(inProgress)")
                if paused > 0 {
                    LabeledContent("Paused", value: "\(paused)")
                }
                LabeledContent("Finished or Stopped", value: "\(clearable)")
                Button("Clear Download List", role: .destructive) {
                    confirmingClearList = true
                }
                .disabled(clearable == 0)
            } header: {
                Text("Downloads")
            } footer: {
                Text("Clearing the list keeps the files in Orbit's Downloads folder, which the Files app shows under On My \(UIDevice.current.model). Downloads in progress or paused stay in the list.")
            }
        }
        .navigationTitle("General")
        .navigationBarTitleDisplayMode(.inline)
        .confirmationDialog("Clear the download list?", isPresented: $confirmingClearList, titleVisibility: .visible) {
            Button("Clear Download List", role: .destructive) {
                downloads.clearFinished()
            }
        } message: {
            Text("The downloaded files are kept.")
        }
    }
}
