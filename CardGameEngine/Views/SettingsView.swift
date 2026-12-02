import SwiftUI
import UIKit

public struct SettingsView: View {
    @ObservedObject var viewModel: GameViewModel
    @Environment(\.presentationMode) var presentationMode
    
    // Voice Training State for J - Q - K
    @State private var selectedRankForTraining: Rank = .jack
    @State private var isTrainingRecording: Bool = false
    @State private var trainedSpokenText: String = ""
    @State private var manualCustomKeyword: String = ""
    @State private var customKeywordsVersion: Int = 0
    @State private var recordedTokens: [String] = []
    @State private var isLogCopied: Bool = false
    @State private var isShowingLicenseModal: Bool = false
    @State private var isShowingFloatingConfig: Bool = false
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
                
                if licenseService.isVoiceUnlocked {
                    Section(header: Text("Chế Độ Giọng Nói (Voice Mode)")) {
                    Toggle("Chế độ chuyên giọng nói (Ẩn bàn phím)", isOn: $viewModel.isVoiceMode)

                    VStack(alignment: .leading, spacing: 6) {
                        Text("Bộ nhận diện giọng nói")
                            .font(.subheadline)
                        Picker("Bộ nhận diện giọng nói", selection: $viewModel.useOfflineAIVoice) {
                            Text("AI Offline (Không ghép số)").tag(true)
                            Text("Apple Speech (iOS)").tag(false)
                        }
                        .pickerStyle(SegmentedPickerStyle())
                    }
                    .padding(.vertical, 2)

                    HStack {
                        Text("Trạng thái bộ đọc")
                        Spacer()
                        if viewModel.useOfflineAIVoice {
                            if viewModel.sherpaService.isModelLoaded {
                                Text("🟢 AI Offline đã sẵn sàng")
                                    .font(.caption.bold())
                                    .foregroundColor(.green)
                            } else if viewModel.sherpaService.isModelLoading {
                                Text("⏳ Đang nạp AI Offline...")
                                    .font(.caption.bold())
                                    .foregroundColor(.orange)
                            } else {
                                Text("⚠️ Dự phòng Apple Speech")
                                    .font(.caption.bold())
                                    .foregroundColor(.red)
                            }
                        } else {
                            Text(viewModel.voiceService.customLMStatus)
                                .font(.caption.bold())
                                .foregroundColor(viewModel.voiceService.customLMStatus.contains("🟢") ? .green : .blue)
                        }
                    }

                    if viewModel.useOfflineAIVoice, !viewModel.sherpaService.isModelLoaded, let err = viewModel.sherpaService.modelLoadError {
                        Text("Chi tiết: \(err)")
                            .font(.caption2)
                            .foregroundColor(.red)
                    }
                    
                    HStack {
                        Text("Thiết bị thu âm")
                        Spacer()

                        Text(viewModel.voiceService.currentInputDeviceName)
                            .font(.subheadline)
                            .foregroundColor(.blue)
                    }
                    
                    Text("AI Offline (Zipformer) tách từng chữ rời và không bao giờ tự ghép chữ thành số như Apple (tránh lỗi 10+bồi ➔ 14 hay 5-10-7 ➔ 57). Bạn có thể chuyển qua lại với Apple Speech bất cứ lúc nào.")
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
                
                Section(header: Text("🎙️ Bộ Lọc & Huấn Luyện Âm Đọc (J - Q - K)")) {
                    Picker("Chọn lá bài", selection: $selectedRankForTraining) {
                        Text("J (Bồi / 11)").tag(Rank.jack)
                        Text("Q (Đầm / 12)").tag(Rank.queen)
                        Text("K (Già / 13)").tag(Rank.king)
                    }
                    .pickerStyle(SegmentedPickerStyle())
                    .padding(.vertical, 2)
                    
                    // Danh sách từ khóa đã học
                    if !currentLearnedKeywords.isEmpty {
                        VStack(alignment: .leading, spacing: 6) {
                            Text("Từ khóa riêng của bạn cho \(selectedRankForTraining.displaySymbol):")
                                .font(.caption)
                                .foregroundColor(.secondary)
                            
                            ScrollView(.horizontal, showsIndicators: false) {
                                HStack(spacing: 8) {
                                    ForEach(currentLearnedKeywords, id: \.self) { word in
                                        HStack(spacing: 4) {
                                            Text(word)
                                                .font(.subheadline.bold())
                                            Button(action: {
                                                VietnameseCardVoiceParser.removeCustomKeyword(word, for: selectedRankForTraining)
                                                customKeywordsVersion += 1
                                            }) {
                                                Image(systemName: "xmark.circle.fill")
                                                    .foregroundColor(.secondary)
                                            }
                                            .buttonStyle(PlainButtonStyle())
                                        }
                                        .padding(.horizontal, 10)
                                        .padding(.vertical, 5)
                                        .background(Color.blue.opacity(0.12))
                                        .cornerRadius(12)
                                    }
                                }
                            }
                        }
                        .padding(.vertical, 2)
                    } else {
                        Text("Chưa có từ khóa riêng nào cho \(selectedRankForTraining.displaySymbol). Hãy thu âm phát âm của bạn hoặc gõ từ bên dưới.")
                            .font(.caption)
                            .foregroundColor(.secondary)
                    }
                    
                    // Khu vực thu âm huấn luyện
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            Button(action: {
                                toggleTrainingRecording()
                            }) {
                                HStack(spacing: 6) {
                                    Image(systemName: isTrainingRecording ? "stop.circle.fill" : "mic.fill")
                                        .foregroundColor(isTrainingRecording ? .red : .blue)
                                    Text(isTrainingRecording ? "DỪNG THU" : "🎙️ Bấm & Đọc Thử")
                                        .font(.subheadline.bold())
                                        .foregroundColor(isTrainingRecording ? .red : .blue)
                                }
                                .padding(.horizontal, 12)
                                .padding(.vertical, 7)
                                .background(isTrainingRecording ? Color.red.opacity(0.12) : Color.blue.opacity(0.12))
                                .cornerRadius(8)
                            }
                            .buttonStyle(PlainButtonStyle())
                            
                            Spacer()
                            
                            if !recordedTokens.isEmpty {
                                Button("Xóa gợi ý") {
                                    recordedTokens.removeAll()
                                    trainedSpokenText = ""
                                }
                                .font(.caption)
                                .foregroundColor(.red)
                            }
                        }
                        
                        if !trainedSpokenText.isEmpty {
                            HStack {
                                Text("Mic nghe:")
                                    .font(.caption)
                                    .foregroundColor(.secondary)
                                Text("\"\(trainedSpokenText)\"")
                                    .font(.caption.bold())
                                    .foregroundColor(.primary)
                            }
                        }
                        
                        // Hiển thị từng chữ/từ riêng biệt để người dùng chạm 1 cái là thêm ngay
                        if !recordedTokens.isEmpty {
                            VStack(alignment: .leading, spacing: 6) {
                                Text("Chạm vào từ để thêm vào \(selectedRankForTraining.displaySymbol):")
                                    .font(.caption)
                                    .foregroundColor(.secondary)
                                
                                ScrollView(.horizontal, showsIndicators: false) {
                                    HStack(spacing: 8) {
                                        ForEach(recordedTokens, id: \.self) { token in
                                            Button(action: {
                                                saveTrainedWord(token)
                                            }) {
                                                HStack(spacing: 4) {
                                                    Image(systemName: "plus.circle.fill")
                                                        .foregroundColor(.green)
                                                    Text(token)
                                                        .font(.subheadline.bold())
                                                        .foregroundColor(.primary)
                                                }
                                                .padding(.horizontal, 10)
                                                .padding(.vertical, 6)
                                                .background(Color.green.opacity(0.15))
                                                .cornerRadius(10)
                                            }
                                            .buttonStyle(PlainButtonStyle())
                                        }
                                    }
                                }
                            }
                            .padding(.vertical, 2)
                        }
                        
                        // Hoặc gõ chữ trực tiếp
                        HStack {
                            TextField("Hoặc gõ từ (vd: zi, dây, kiu...)", text: $manualCustomKeyword)
                                .textFieldStyle(RoundedBorderTextFieldStyle())
                            
                            if !manualCustomKeyword.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                                Button("Thêm") {
                                    saveTrainedWord(manualCustomKeyword)
                                    manualCustomKeyword = ""
                                }
                                .buttonStyle(BorderedProminentButtonStyle())
                            }
                        }
                    }
                    .padding(.vertical, 4)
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
                        Text("Chưa có bản ghi âm lời nói nào. Hãy bật mic đọc bài để tự động lưu lại toàn bộ nhật ký từng chữ kèm timestamp (trước & sau khi Apple sửa) để gửi báo cáo.")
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
                        if isTrainingRecording {
                            viewModel.sherpaService.stopRecording()
                            viewModel.voiceService.stopRecording(callEndAudio: false)
                            isTrainingRecording = false
                        }
                        presentationMode.wrappedValue.dismiss()
                    }
                }
            }
            .onAppear {
                licenseService.syncLicenseStatusFromServer()
            }
            .onDisappear {
                if isTrainingRecording {
                    viewModel.sherpaService.stopRecording()
                    viewModel.voiceService.stopRecording(callEndAudio: false)
                    isTrainingRecording = false
                }
            }
            .sheet(isPresented: $isShowingLicenseModal) {
                VoiceLicenseModalView()
            }
            .sheet(isPresented: $isShowingFloatingConfig) {
                FloatingCloseButtonConfigView(viewModel: viewModel)
            }
        }

    }
    
    private var currentLearnedKeywords: [String] {
        _ = customKeywordsVersion
        return VietnameseCardVoiceParser.getCustomKeywords(for: selectedRankForTraining)
    }
    
    private func toggleTrainingRecording() {
        if isTrainingRecording {
            viewModel.sherpaService.stopRecording()
            viewModel.voiceService.stopRecording(callEndAudio: false)
            isTrainingRecording = false
        } else {
            trainedSpokenText = ""
            recordedTokens.removeAll()
            let handleResult: (String, Int) -> Void = { text, _ in
                DispatchQueue.main.async {
                    self.trainedSpokenText = text.trimmingCharacters(in: .whitespacesAndNewlines)
                    let words = VietnameseCardVoiceParser.extractTrainingWords(text)
                    for w in words {
                        if !self.recordedTokens.contains(w) {
                            self.recordedTokens.append(w)
                        }
                    }
                }
            }
            let handleError: (String) -> Void = { _ in
                DispatchQueue.main.async {
                    self.isTrainingRecording = false
                }
            }
            if viewModel.shouldUseSherpaVoice {
                viewModel.sherpaService.startRecording(onResult: handleResult, onError: handleError)
            } else {
                viewModel.voiceService.startRecording(onResult: handleResult, onError: handleError)
            }
            isTrainingRecording = true
        }
    }
    
    private func saveTrainedWord(_ rawWord: String) {
        let clean = rawWord.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !clean.isEmpty else { return }
        VietnameseCardVoiceParser.addCustomKeyword(clean, for: selectedRankForTraining)
        recordedTokens.removeAll { $0 == clean }
        customKeywordsVersion += 1
    }
}
