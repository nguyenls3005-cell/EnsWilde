//
//  DisableCallRecordingSoundView.swift
//  EnsWilde
//

import SwiftUI

struct DisableCallRecordingSoundView: View {
    @StateObject private var viewModel = DisableCallRecordingSoundViewModel()
    @State private var showRebootAlert = false
    @State private var isRebooting = false

    var body: some View {
        NavigationStack {
            List {
                Section {
                    HStack(spacing: 14) {
                        Image(systemName: viewModel.isMuted ? "speaker.slash.fill" : "waveform.circle.fill")
                            .font(.system(size: 36))
                            .foregroundStyle(viewModel.isMuted ? .orange : .blue)
                            .frame(width: 44, height: 44)

                        VStack(alignment: .leading, spacing: 4) {
                            Text("Trạng thái hiện tại")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            Text(viewModel.isMuted ? "Đã tắt âm (Muted)" : "Đang bật âm thanh gốc")
                                .font(.headline)
                                .foregroundStyle(viewModel.isMuted ? .orange : .primary)
                        }
                    }
                    .padding(.vertical, 6)
                }

                Section(header: Text("Thao tác")) {
                    Button {
                        Task { await viewModel.toggleMuteSound() }
                    } label: {
                        HStack {
                            Label("Tắt tiếng thông báo ghi âm", systemImage: "speaker.slash")
                            Spacer()
                            if viewModel.isProcessing {
                                ProgressView()
                            }
                        }
                    }
                    .disabled(viewModel.isProcessing || isRebooting)

                    Button {
                        Task { await viewModel.restoreOriginalSound() }
                    } label: {
                        HStack {
                            Label("Khôi phục âm thanh gốc", systemImage: "arrow.counterclockwise")
                            Spacer()
                            if viewModel.isProcessing {
                                ProgressView()
                            }
                        }
                    }
                    .disabled(viewModel.isProcessing || isRebooting || !viewModel.backupFileExists)
                }

                Section(header: Text("Khởi động lại")) {
                    Button(role: .destructive) {
                        showRebootAlert = true
                    } label: {
                        HStack {
                            Label("Khởi động lại thiết bị (Reboot)", systemImage: "power")
                            Spacer()
                            if isRebooting {
                                ProgressView()
                            }
                        }
                    }
                    .disabled(viewModel.isProcessing || isRebooting)
                }

                Section(header: Text("Thông tin")) {
                    Text("Tệp mục tiêu: /private/var/mobile/Library/Caches/com.apple.coreaudio.avfaudio/recording_tone.caf")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Text("Bản sao lưu được lưu tại Documents/AirBeepBackups.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Text("Sau khi thay đổi hoặc khôi phục, cần Reboot thiết bị để hệ thống áp dụng hoàn toàn.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .navigationTitle("Tắt âm ghi âm cuộc gọi")
            .onAppear {
                viewModel.checkStatus()
            }
            .alert(viewModel.alertTitle, isPresented: $viewModel.showAlert) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(viewModel.alertMessage)
            }
            .alert("Khởi động lại thiết bị?", isPresented: $showRebootAlert) {
                Button("Hủy", role: .cancel) {}
                Button("Reboot", role: .destructive) {
                    isRebooting = true
                    RebootHelper.rebootDevice()
                }
            } message: {
                Text("Thiết bị sẽ khởi động lại ngay bây giờ để áp dụng thay đổi âm thanh ghi âm.")
            }
        }
    }
}
