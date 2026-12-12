import SwiftUI
import UIKit

public struct SettingsView: View {
    @ObservedObject var viewModel: GameViewModel
    @Environment(\.presentationMode) var presentationMode
    
    @State private var isLogCopied: Bool = false
    @State private var isShowingLicenseModal: Bool = false
    @State private var isShowingFloatingConfig: Bool = false
    @State private var isShowingPersonalAITraining: Bool = false
    @ObservedObject var licenseService = LicenseService.shared
    
    public var body: some View {
        NavigationView {
            Form {
                Section(header: Text("👤 Tài Khoản Hệ Thống")) {
                    HStack {
                        Text("Tài khoản")
                        Spacer()
                        Text(AppAuthManager.shared.currentUsername ?? "User")
                            .font(.subheadline.bold())
                            .foregroundColor(.blue)
                    }

                    Button(action: {
                        AppAuthManager.shared.logout()
                        presentationMode.wrappedValue.dismiss()
                    }) {
                        HStack {
                            Image(systemName: "rectangle.portrait.and.arrow.right")
                            Text("Đăng Xuất Tài Khoản")
                                .fontWeight(.bold)
                        }
                        .foregroundColor(.red)
                    }
                }

                Section(header: Text("🛡️ Quản Lý Bản Quyền")) {
                    HStack {
                        Text("Thiết bị")
                        Spacer()
                        Text(DeviceIdentityService.shared.getDeviceModelName())
                            .font(.subheadline.bold())
                            .foregroundColor(.primary)
                    }

                    HStack {
                        Text("Trạng thái")
                        Spacer()
                        if licenseService.isVoiceUnlocked {
                            Text("ĐANG HOẠT ĐỘNG")
                                .font(.caption.bold())
                                .foregroundColor(.green)
                        } else {
                            Text(licenseService.remainingTimeText.contains("hết hạn") ? "ĐÃ HẾT HẠN" : "CHƯA KÍCH HOẠT")
                                .font(.caption.bold())
                                .foregroundColor(.red)
                        }
                    }

                    if let exp = licenseService.expiresAtDate {
                        HStack {
                            Text("Hết hạn")
                            Spacer()
                            Text(licenseService.isLifetime ? "Vĩnh viễn" : licenseService.formatDate(exp))
                                .font(.subheadline.bold())
                                .foregroundColor(licenseService.isVoiceUnlocked ? .secondary : .red)
                        }
                    }

                    HStack {
                        Text("Thời gian còn lại")
                        Spacer()
                        Text(licenseService.remainingTimeText)
                            .font(.subheadline.bold())
                            .foregroundColor(licenseService.isVoiceUnlocked ? .green : .red)
                    }

                    Button(action: {
                        isShowingLicenseModal = true
                    }) {
                        HStack {
                            Image(systemName: "key.fill")
                            Text("Quản Lý & Gia Hạn Bản Quyền")
                                .fontWeight(.bold)
                        }
                        .foregroundColor(.blue)
                    }
                }
                
                Section(header: Text("🔊 Âm Thanh Đọc Bài & Kết Quả")) {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text("Khi nhập lá bài (tay & giọng nói)")
                                .font(.subheadline)
                            Spacer()
                            if viewModel.voiceFeedbackMode != .off {
                                Button(action: {
                                    VoiceFeedbackAudioService.shared.playPreview(
                                        mode: viewModel.voiceFeedbackMode,
                                        isMicActive: viewModel.isAnyVoiceRecording
                                    )
                                }) {
                                    HStack(spacing: 4) {
                                        Image(systemName: "speaker.wave.2.fill")
                                        Text("Nghe thử")
                                    }
                                    .font(.caption.bold())
                                    .foregroundColor(.blue)
                                    .padding(.horizontal, 9)
                                    .padding(.vertical, 4)
                                    .background(Color.blue.opacity(0.12))
                                    .cornerRadius(8)
                                }
                                .buttonStyle(PlainButtonStyle())
                            }
                        }
                        
                        Picker("Phản hồi khi nhập bài", selection: $viewModel.voiceFeedbackMode) {
                            ForEach(VoiceFeedbackMode.allCases) { mode in
                                Text(mode.shortTitle).tag(mode)
                            }
                        }
                        .pickerStyle(SegmentedPickerStyle())
                        
                        Text(viewModel.voiceFeedbackMode.descriptionVN)
                            .font(.caption2)
                            .foregroundColor(.secondary)
                    }
                    .padding(.vertical, 2)
                    
                    VStack(alignment: .leading, spacing: 6) {
                        Toggle("Đọc to 2 nhà lớn nhất khi ra kết quả", isOn: $viewModel.announceResultsEnabled)
                        
                        HStack {
                            Text("Mỗi nhà đọc 2 lần kèm lý do thắng (áp dụng mọi loại bài).")
                                .font(.caption2)
                                .foregroundColor(.secondary)
                            Spacer()
                            if viewModel.announceResultsEnabled {
                                Button(action: {
                                    VoiceFeedbackAudioService.shared.playResultAnnouncementPreview(
                                        isMicActive: viewModel.isAnyVoiceRecording
                                    )
                                }) {
                                    HStack(spacing: 4) {
                                        Image(systemName: "speaker.wave.2.fill")
                                        Text("Thử KQ")
                                    }
                                    .font(.caption.bold())
                                    .foregroundColor(.purple)
                                    .padding(.horizontal, 9)
                                    .padding(.vertical, 4)
                                    .background(Color.purple.opacity(0.12))
                                    .cornerRadius(8)
                                }
                                .buttonStyle(PlainButtonStyle())
                            }
                        }
                    }
                    .padding(.vertical, 2)
                }
                
                if licenseService.isVoiceUnlocked {
                    Section(header: Text("☁️ Mic iPhone -> Server1 AI (Chống ồn Discord & Apple)")) {
                        Toggle("☁️ Dùng Server1 xử lý giọng nói (Không ghép chữ)", isOn: $viewModel.useServerVoiceAI)

                        if viewModel.useServerVoiceAI {
                            VStack(alignment: .leading, spacing: 6) {
                                Text("Chế độ chống ồn Mic iPhone")
                                    .font(.subheadline)
                                Picker("Chế độ chống ồn", selection: $viewModel.remoteVoiceStream.denoiseMode) {
                                    ForEach(ServerVoiceDenoiseMode.allCases) { mode in
                                        Text(mode.shortTitle).tag(mode)
                                    }
                                }
                                .pickerStyle(SegmentedPickerStyle())
                                Text(viewModel.remoteVoiceStream.denoiseMode.descriptionVN)
                                    .font(.caption2)
                                    .foregroundColor(.secondary)
                            }
                            .padding(.vertical, 2)

                            HStack {
                                Text("Mic iOS: \(viewModel.remoteVoiceStream.appleMicModeName)")
                                    .font(.caption.bold())
                                    .foregroundColor(viewModel.remoteVoiceStream.isAppleVoiceIsolationActive ? .green : .orange)
                                Spacer()
                                Button(action: {
                                    viewModel.openAppleMicrophoneModesUI(autoStartMicIfNeeded: false)
                                }) {
                                    HStack(spacing: 4) {
                                        Image(systemName: "slider.horizontal.3")
                                        Text("Chọn Tách giọng")
                                    }
                                    .font(.caption.bold())
                                    .foregroundColor(.purple)
                                    .padding(.horizontal, 9)
                                    .padding(.vertical, 4)
                                    .background(Color.purple.opacity(0.12))
                                    .cornerRadius(8)
                                }
                                .buttonStyle(PlainButtonStyle())
                            }

                            Toggle("🎙️ Chế độ Chỉ Làm Mic (dùng cho máy iPhone thứ 2)", isOn: $viewModel.remoteVoiceStream.isMicOnlyMode)
                        }

                        Text("iPhone thu âm sạch (Apple Voice Isolation hoặc 48kHz nguyên bản) đẩy lên Server1 lọc chuẩn Discord (DPDFNet2 48kHz) và tách từng số rời không ghép chữ. Tự động đồng bộ số & Top 3 nhà cao nhất lên Web Server1; tự chuyển AI offline nếu mất mạng.")
                            .font(.caption2)
                            .foregroundColor(.secondary)
                    }

                    Section(header: Text("Chế Độ Giọng Nói Offline (⚡ AI 0s + AI 6000h)")) {
                    Toggle("Chế độ chuyên giọng nói (Ẩn bàn phím)", isOn: $viewModel.isVoiceMode)
                    
                    if viewModel.personalVoiceAI.isInstantModelReady {
                        Toggle("⚡ AI Tức Thời 0s + Tự cứu 6000h", isOn: $viewModel.personalVoiceAI.isInstantZeroLatencyEnabled)
                        if viewModel.personalVoiceAI.isInstantZeroLatencyEnabled {
                            Toggle("🔒 Khóa giọng chủ (Bật khi chỗ đông người)", isOn: $viewModel.personalVoiceAI.isInstantOwnerLockEnabled)
                                .disabled(!viewModel.personalVoiceAI.isSpeakerModelReady)
                        }
                    }
                    
                    Button(action: {
                        viewModel.stopAllVoiceRecording()
                        isShowingPersonalAITraining = true
                    }) {
                        HStack {
                            Image(systemName: viewModel.personalVoiceAI.isOwnerVoiceLockEnabled && viewModel.personalVoiceAI.hasOwnerVoiceprint ? "lock.fill" : "person.wave.2.fill")
                                .foregroundColor(viewModel.personalVoiceAI.isOwnerVoiceLockEnabled && viewModel.personalVoiceAI.hasOwnerVoiceprint ? .green : .purple)
                            VStack(alignment: .leading, spacing: 2) {
                                Text("🔒 Khóa Giọng Chủ & Test Đọc Nhanh")
                                    .fontWeight(.semibold)
                                    .foregroundColor(.primary)
                                Text(
                                    viewModel.personalVoiceAI.hasOwnerVoiceprint
                                    ? (viewModel.personalVoiceAI.isOwnerVoiceLockEnabled
                                       ? "🔒 Đang khóa vân giọng chủ (\(viewModel.personalVoiceAI.ownerVoiceClipsCount) lượt) • Chống người lạ & tạp âm"
                                       : "🔓 Đã có vân giọng chủ (\(viewModel.personalVoiceAI.ownerVoiceClipsCount) lượt) • Đang tắt")
                                    : (viewModel.personalVoiceAI.isZipformerReady
                                       ? "🚀 Sẵn sàng đọc nối nhanh 14 lá • Bấm để khóa giọng chủ (5s)"
                                       : "Đang nạp AI Tiếng Việt 6000h...")
                                )
                                .font(.caption)
                                .foregroundColor((viewModel.personalVoiceAI.isOwnerVoiceLockEnabled && viewModel.personalVoiceAI.hasOwnerVoiceprint) ? .green : (viewModel.personalVoiceAI.isZipformerReady ? .purple : .secondary))
                            }
                            Spacer()
                            Image(systemName: "chevron.right")
                                .font(.caption)
                                .foregroundColor(.secondary)
                        }
                    }
                    
                    Toggle(
                        viewModel.personalVoiceAI.hasOwnerVoiceprint
                        ? "🔒 Khóa Vân Giọng Chủ (Chỉ nhận giọng bạn)"
                        : "🔒 Khóa Vân Giọng Chủ (Thu 5s ở mục trên trước)",
                        isOn: $viewModel.personalVoiceAI.isOwnerVoiceLockEnabled
                    )
                    .disabled(!viewModel.personalVoiceAI.hasOwnerVoiceprint || !viewModel.personalVoiceAI.isSpeakerModelReady)
                    
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Mức lọc tiếng quạt & lời nói ngoài")
                            .font(.subheadline)
                        Picker("Mức lọc tiếng quạt & lời nói ngoài", selection: $viewModel.personalVoiceAI.sensitivity) {
                            ForEach(PersonalAISensitivity.allCases) { mode in
                                Text(mode.title).tag(mode)
                            }
                        }
                        .pickerStyle(SegmentedPickerStyle())
                        
                        Text(viewModel.personalVoiceAI.calibrationSummary)
                            .font(.caption2.bold())
                            .foregroundColor(.purple)
                    }
                    .padding(.vertical, 2)
                    
                    VStack(alignment: .leading, spacing: 6) {
                        Toggle("🎙️ Chống ồn Mic Apple (Voice Isolation)", isOn: $viewModel.personalVoiceAI.useAppleVoiceProcessing)
                        
                        if viewModel.personalVoiceAI.useAppleVoiceProcessing {
                            HStack {
                                Text("Chế độ Mic iOS: \(viewModel.personalVoiceAI.appleMicModeName)")
                                    .font(.caption.bold())
                                    .foregroundColor(viewModel.personalVoiceAI.isAppleVoiceIsolationActive ? .green : .orange)
                                Spacer()
                                Button(action: {
                                    viewModel.openAppleMicrophoneModesUI(autoStartMicIfNeeded: false)
                                }) {
                                    HStack(spacing: 4) {
                                        Image(systemName: "slider.horizontal.3")
                                        Text("Chọn Tách giọng")
                                    }
                                    .font(.caption.bold())
                                    .foregroundColor(.purple)
                                    .padding(.horizontal, 9)
                                    .padding(.vertical, 4)
                                    .background(Color.purple.opacity(0.12))
                                    .cornerRadius(8)
                                }
                                .buttonStyle(PlainButtonStyle())
                            }
                        }
                        
                        Text("Bật khi ngồi phòng ồn/nhiều người nói (dùng lọc đa-mic phần cứng Apple, vẫn chạy 100% AI 6000h chống ghép chữ). Tắt khi đặt máy xa trên bàn để thu nhạy tối đa. Bấm \"Chọn Tách giọng\" khi đang bật mic để khóa chế độ Tách giọng nói của iOS.")
                            .font(.caption2)
                            .foregroundColor(.secondary)
                    }
                    .padding(.vertical, 2)
                    
                    HStack {
                        Text("Thiết bị thu âm")
                        Spacer()

                        Text(viewModel.personalVoiceAI.currentInputDeviceName)
                            .font(.subheadline)
                            .foregroundColor(.blue)
                    }
                    
                    Text("Đang chạy 100% offline 🚀 Fast Silero VAD (~0.15s) + AI Tiếng Việt 6000h Dual-Pass + Tự học giọng riêng v4 (tùy chọn chống ồn đa-mic Apple Voice Isolation, không ghép số Apple, chặn tạp âm & lời nói ngoài).")
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
                
                Section(header: Text("🎯 Nút Đóng Thứ 2 (Bảng Điểm)")) {
                    Toggle("Bật nút đóng thứ 2 trong bảng điểm", isOn: $viewModel.isFloatingCloseButtonEnabled)
                    
                    if viewModel.isFloatingCloseButtonEnabled {
                        Button(action: {
                            isShowingFloatingConfig = true
                        }) {
                            HStack {
                                Image(systemName: "hand.draw.fill")
                                    .foregroundColor(.blue)
                                Text("Chỉnh Sửa Vị Trí & Phóng To/Thu Nhỏ")
                                    .fontWeight(.semibold)
                                    .foregroundColor(.primary)
                                Spacer()
                                Image(systemName: "chevron.right")
                                    .font(.caption)
                                    .foregroundColor(.secondary)
                            }
                        }
                        
                        Text("Khi bật, một nút đóng nổi thứ 2 sẽ xuất hiện trên bảng điểm kết quả. Bấm vào nút trên để mở Bảng điểm ảo, kéo thả nút đến vị trí thuận tay và chỉnh kích thước to/nhỏ tùy ý.")
                            .font(.caption)
                            .foregroundColor(.secondary)
                    }
                }
                
                Section(header: Text("Quy Ước So Chất Bài (Khi Chơi 52 Lá)")) {
                    Picker("Hệ Thống Chất", selection: $viewModel.suitPreset) {
                        ForEach(SuitRulePreset.allCases) { preset in
                            Text(preset.rawValue).tag(preset)
                        }
                    }
                    .pickerStyle(InlinePickerStyle())
                }
                
                Section(header: Text("Luật Chơi Hiện Tại")) {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(viewModel.gameType.rawValue)
                            .font(.headline)
                            .foregroundColor(.blue)
                        
                        Text(viewModel.gameType.descriptionVN)
                            .font(.subheadline)
                            .foregroundColor(.secondary)
                    }
                    .padding(.vertical, 4)
                }
                
                Section(header: Text("📋 Nhật Ký Lời Nói Thực Tế (Voice Log & Timestamps)")) {
                    HStack {
                        Button(action: {
                            let text = viewModel.getVoiceLogText()
                            UIPasteboard.general.string = text
                            isLogCopied = true
                            DispatchQueue.main.asyncAfter(deadline: .now() + 2.0) {
                                isLogCopied = false
                            }
                        }) {
                            HStack(spacing: 6) {
                                Image(systemName: isLogCopied ? "checkmark.circle.fill" : "doc.on.doc.fill")
                                Text(isLogCopied ? "ĐÃ SAO CHÉP!" : "Sao Chép Nhật Ký")
                            }
                            .font(.subheadline.bold())
                            .padding(.horizontal, 12)
                            .padding(.vertical, 7)
                            .background(isLogCopied ? Color.green : Color.blue)
                            .foregroundColor(.white)
                            .cornerRadius(8)
                        }
                        .buttonStyle(PlainButtonStyle())
                        
                        Spacer()
                        
                        if !viewModel.voiceService.voiceLogs.isEmpty {
                            Button("Xóa Nhật Ký") {
                                viewModel.clearVoiceLogs()
                            }
                            .font(.caption)
                            .foregroundColor(.red)
                        }
                    }
                    
                    if viewModel.voiceService.voiceLogs.isEmpty {
                        Text("Chưa có bản ghi âm lời nói nào. Hãy bật mic đọc bài để tự động lưu nhật ký các lá AI Tự Train nhận diện và các tạp âm/lời nói ngoài bị chặn kèm timestamp.")
                            .font(.caption)
                            .foregroundColor(.secondary)
                    } else {
                        ScrollView(.vertical, showsIndicators: true) {
                            Text(viewModel.getVoiceLogText())
                                .font(.system(size: 11, design: .monospaced))
                                .foregroundColor(.primary)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(8)
                                .background(Color.secondary.opacity(0.08))
                                .cornerRadius(8)
                        }
                        .frame(maxHeight: 250)
                    }
                }
                }
                
                Section(header: Text("Tùy Chọn Bàn Phím Số A➔K (Tất Cả Trò Chơi)")) {
                    Toggle("Bàn phím số A➔K (Tất cả trò chơi)", isOn: $viewModel.isRankOnlyMode)
                    
                    Text("Khi bật, tất cả các trò chơi dùng bàn phím A➔K to bản. Chạm nhanh để nhập số không chất, hoặc bật công tắc Giữ vuốt ♥ ♦ ♣ ♠ dưới bàn phím rồi nhấn giữ số và vuốt lên chọn chất.")
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
                
                Section(header: Text("Hướng Dẫn Cơ Chế Chia Bài")) {
                    Text("• Chia Tuần Tự (Round-Robin): Khi bấm lá bài trên lưới 52 lá, lá bài sẽ tự động chia xoay vòng: Lá 1 vào A, Lá 2 vào B, Lá 3 vào C, Lá 4 vào A... đúng như ngoài đời thực.")
                        .font(.caption)
                    Text("• Chọn Thủ Công: Bấm chọn trực tiếp một nhóm để nạp đầy đủ bài cho nhóm đó trước khi chuyển sang nhóm tiếp theo.")
                        .font(.caption)
                    Text("• Chạm lại lá bài đã chia để hoàn tác (Undo) hoặc bấm nút Hoàn Tác trên thanh công cụ.")
                        .font(.caption)
                }
            }
            .navigationTitle("Cài Đặt & Luật Bài")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("Xong") {
                        presentationMode.wrappedValue.dismiss()
                    }
                }
            }
            .onAppear {
                licenseService.syncLicenseStatusFromServer()
            }
            .sheet(isPresented: $isShowingLicenseModal) {
                VoiceLicenseModalView()
            }
            .sheet(isPresented: $isShowingFloatingConfig) {
                FloatingCloseButtonConfigView(viewModel: viewModel)
            }
        }
        .sheet(isPresented: $isShowingPersonalAITraining) {
            PersonalVoiceTrainingView(viewModel: viewModel)
        }

    }
}
