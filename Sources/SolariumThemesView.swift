import SwiftUI

struct SolariumThemesView: View {
    @State private var isRunning = false
    @State private var statusText = "Sẵn sàng"
    @State private var alertTitle = ""
    @State private var alertMessage = ""
    @State private var showAlert = false

    var body: some View {
        Form {
            Section(header: Text("Global.plist · hotd0g")) {
                Text("Xoá toàn bộ key liên quan tới Solarium trong /var/preferences/FeatureFlags/Global.plist và ghi lại qua hotd0g.")
                    .font(.footnote)
                    .foregroundColor(.secondary)

                Button {
                    runDeleteSolarium()
                } label: {
                    HStack {
                        Image(systemName: "trash")
                        Text("Xoá key Solarium (hotd0g)")
                    }
                }
                .disabled(isRunning)

                Button(role: .destructive) {
                    runRestoreBackup()
                } label: {
                    HStack {
                        Image(systemName: "arrow.counterclockwise")
                        Text("Khôi phục Global.plist gốc")
                    }
                }
                .disabled(isRunning)
            }

            Section(header: Text("Trạng thái")) {
                HStack {
                    if isRunning {
                        ProgressView()
                            .padding(.trailing, 6)
                    }
                    Text(statusText)
                        .font(.footnote)
                }
            }
        }
        .navigationTitle("Themes Ui")
        .navigationBarTitleDisplayMode(.inline)
        .alert(alertTitle, isPresented: $showAlert) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(alertMessage)
        }
    }

    private func runDeleteSolarium() {
        guard !isRunning else { return }
        isRunning = true
        GLOBAL_LOG.beginNewSession(header: "=== Themes Ui · Xoá Solarium ===")

        Task { @MainActor in
            do {
                try await Hotd0gSolariumTask.deleteSolariumKeys { msg in
                    statusText = msg
                }
                isRunning = false
                alertTitle = "Thành công"
                alertMessage = "Đã xoá key Solarium trong Global.plist bằng hotd0g. Hãy respring để áp dụng."
                showAlert = true
            } catch {
                isRunning = false
                statusText = "Lỗi: \(error.localizedDescription)"
                alertTitle = "Chạy không thành công"
                alertMessage = error.localizedDescription
                showAlert = true
            }
        }
    }

    private func runRestoreBackup() {
        guard !isRunning else { return }
        isRunning = true
        GLOBAL_LOG.beginNewSession(header: "=== Themes Ui · Khôi phục Global.plist ===")

        Task { @MainActor in
            do {
                try await Hotd0gSolariumTask.restoreBackup { msg in
                    statusText = msg
                }
                isRunning = false
                alertTitle = "Thành công"
                alertMessage = "Đã khôi phục Global.plist từ bản backup. Hãy respring để áp dụng."
                showAlert = true
            } catch {
                isRunning = false
                statusText = "Lỗi: \(error.localizedDescription)"
                alertTitle = "Chạy không thành công"
                alertMessage = error.localizedDescription
                showAlert = true
            }
        }
    }
}
