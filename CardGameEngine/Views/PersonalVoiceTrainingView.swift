import SwiftUI
import UIKit

/// Màn hình Khóa Vân Giọng Chủ (CAM++ 192-chiều), Test Đọc Nối Nhanh & Tùy chọn Dạy Từ Lóng / Mẫu Bỏ Qua
public struct PersonalVoiceTrainingView: View {
    @ObservedObject var viewModel: GameViewModel
    @ObservedObject var aiService: PersonalVoiceAIService
    @Environment(\.presentationMode) var presentationMode
    
    @State private var selectedLabel: PersonalVoiceCardLabel = .ace
    @State private var isTestingLive: Bool = false
    @State private var ownerFeedbackText: String = "Đọc liền 3 cụm ngắn (~5 giây) để khóa đúng chất giọng chủ máy — chặn sạch người khác & tạp âm!"
    @State private var enrollSessionCaptured: Int = 0
    @State private var feedbackText: String = "Bấm 'Test Thử AI Ngay' rồi đọc nối nhanh (vd: 'hai năm bảy', 'một hai ba bốn') hoặc nhờ người khác nói thử để kiểm tra khóa giọng chủ."
    @State private var testHistory: [String] = []
    @State private var showAdvancedCardTraining: Bool = false
    @State private var showClearOwnerConfirm: Bool = false
    @State private var showClearAllConfirm: Bool = false
    
    private let columns = Array(repeating: GridItem(.flexible(), spacing: 8), count: 5)
    private let recommendedSamples: Int = 5
    private let ownerPrompts: [String] = [
        "Lượt 1/3: Đọc liền \"Một hai ba bốn năm\"",
        "Lượt 2/3: Đọc liền \"Sáu bảy tám chín mười\"",
        "Lượt 3/3: Đọc liền \"Bồi đầm già không\""
    ]
    
    public init(viewModel: GameViewModel) {
        self.viewModel = viewModel
        self.aiService = viewModel.personalVoiceAI
    }
    
    private var currentOwnerPrompt: String {
        if aiService.ownerVoiceClipsCount < ownerPrompts.count {
            return ownerPrompts[aiService.ownerVoiceClipsCount]
        }
        return "Đã đủ 3 lượt chuẩn! Có thể thu thêm 1 lượt ngay tại phòng đang chơi nếu đổi không gian ồn hơn."
    }
    
    public var body: some View {
        NavigationView {
            ScrollView {
                VStack(spacing: 14) {
                    // 1. Thẻ tổng quan hệ thống AI v8.0
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            Label("AI 6000h v8.0 + Vân Giọng Chủ", systemImage: "person.wave.2.fill")
                                .font(.headline)
                                .foregroundColor(.purple)
                            Spacer()
                            Text(aiService.isZipformerReady ? "🚀 Sẵn sàng" : "Đang nạp...")
                                .font(.subheadline.bold())
                                .padding(.horizontal, 10)
                                .padding(.vertical, 4)
                                .background(aiService.isZipformerReady ? Color.green.opacity(0.18) : Color.orange.opacity(0.18))
                                .foregroundColor(aiService.isZipformerReady ? .green : .orange)
                                .cornerRadius(10)
                        }
                        
                        Text("Thiết bị thu: \(aiService.currentInputDeviceName)")
                            .font(.caption)
                            .foregroundColor(.secondary)
                        
                        Text(aiService.calibrationSummary)
                            .font(.caption2.bold())
                            .foregroundColor(.purple)
                        
                        if viewModel.voiceFeedbackMode == .speakCard {
                            HStack(spacing: 8) {
                                Text("⚠️ Đang bật 'Đọc lá bài': nếu dùng loa ngoài, mic sẽ tạm chờ loa đọc xong (~0.5s). Nên chuyển sang '🔔 Ting' hoặc đeo tai nghe để đọc nối nhanh liên tục.")
                                    .font(.caption2)
                                    .foregroundColor(.orange)
                                Button("🔔 Ting") {
                                    viewModel.voiceFeedbackMode = .ting
                                }
                                .font(.caption2.bold())
                                .padding(.horizontal, 8)
                                .padding(.vertical, 5)
                                .background(Color.orange.opacity(0.18))
                                .foregroundColor(.orange)
                                .cornerRadius(8)
                                .buttonStyle(PlainButtonStyle())
                            }
                            .padding(8)
                            .background(Color.orange.opacity(0.08))
                            .cornerRadius(8)
                        }
                    }
                    .padding(12)
                    .background(Color(.secondarySystemGroupedBackground))
                    .cornerRadius(12)
                    
                    // 2. KHÓA VÂN GIỌNG CHỦ (CHỨC NĂNG CHÍNH HIỆU QUẢ NHẤT)
                    VStack(alignment: .leading, spacing: 10) {
                        HStack {
                            Label("1. Khóa Vân Giọng Chủ (CAM++)", systemImage: aiService.isOwnerVoiceLockEnabled && aiService.hasOwnerVoiceprint ? "lock.fill" : "lock.open.fill")
                                .font(.subheadline.bold())
                                .foregroundColor(aiService.isOwnerVoiceLockEnabled && aiService.hasOwnerVoiceprint ? .green : .purple)
                            Spacer()
                            Text("\(aiService.ownerVoiceClipsCount)/3 lượt")
                                .font(.caption.bold())
                                .padding(.horizontal, 8)
                                .padding(.vertical, 3)
                                .background(aiService.ownerVoiceClipsCount >= 3 ? Color.green.opacity(0.18) : (aiService.ownerVoiceClipsCount > 0 ? Color.orange.opacity(0.18) : Color.secondary.opacity(0.15)))
                                .foregroundColor(aiService.ownerVoiceClipsCount >= 3 ? .green : (aiService.ownerVoiceClipsCount > 0 ? .orange : .secondary))
                                .cornerRadius(8)
                        }
                        
                        Text("AI chỉ nhận bài từ đúng chất giọng chủ máy (mở nhạy tối đa cả khi đọc nối nhanh 5–6 lá liên tiếp), đồng thời chặn người ngồi kế bên, tiếng TV & tạp âm.")
                            .font(.caption)
                            .foregroundColor(.secondary)
                        
                        Toggle(isOn: $aiService.isOwnerVoiceLockEnabled) {
                            Text(aiService.hasOwnerVoiceprint ? "🔒 Bật Khóa Vân Giọng Chủ" : "🔒 Bật Khóa Vân Giọng Chủ (cần thu mẫu trước)")
                                .font(.subheadline.bold())
                        }
                        .disabled(!aiService.hasOwnerVoiceprint || !aiService.isSpeakerModelReady)
                        
                        // Gợi ý câu đọc từng lượt
                        Text("👉 \(currentOwnerPrompt)")
                            .font(.caption.bold())
                            .foregroundColor(.purple)
                            .padding(8)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(Color.purple.opacity(0.08))
                            .cornerRadius(8)
                        
                        // Thanh mức âm thanh trực tiếp
                        GeometryReader { geo in
                            ZStack(alignment: .leading) {
                                RoundedRectangle(cornerRadius: 6)
                                    .fill(Color.secondary.opacity(0.18))
                                RoundedRectangle(cornerRadius: 6)
                                    .fill(aiService.audioLevel > 0.04 ? Color.green : (aiService.audioLevel > 0.01 ? Color.orange : Color.blue))
                                    .frame(width: max(4, min(geo.size.width, geo.size.width * CGFloat(aiService.audioLevel * 10.0))))
                                    .animation(.linear(duration: 0.08), value: aiService.audioLevel)
                            }
                        }
                        .frame(height: 10)
                        
                        Text(ownerFeedbackText)
                            .font(.caption.bold())
                            .foregroundColor(aiService.isEnrollingOwnerVoice ? .purple : .secondary)
                            .multilineTextAlignment(.center)
                            .frame(maxWidth: .infinity)
                        
                        HStack(spacing: 10) {
                            Button(action: {
                                toggleOwnerEnrollment()
                            }) {
                                HStack {
                                    Image(systemName: aiService.isEnrollingOwnerVoice ? "stop.circle.fill" : "mic.fill")
                                    Text(aiService.isEnrollingOwnerVoice
                                         ? "DỪNG THU GIỌNG CHỦ"
                                         : (aiService.hasOwnerVoiceprint ? "🎙️ Thu Thêm Lượt Giọng Chủ" : "🎙️ Bắt Đầu Thu Giọng Chủ (5s)"))
                                        .fontWeight(.bold)
                                }
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 12)
                                .background(aiService.isEnrollingOwnerVoice ? Color.red : (aiService.isSpeakerModelReady ? Color.purple : Color.gray))
                                .foregroundColor(.white)
                                .cornerRadius(10)
                            }
                            .disabled(!aiService.isSpeakerModelReady && !aiService.isEnrollingOwnerVoice)
                            .buttonStyle(PlainButtonStyle())
                            
                            if aiService.hasOwnerVoiceprint {
                                Button(action: {
                                    showClearOwnerConfirm = true
                                }) {
                                    Image(systemName: "trash.fill")
                                        .font(.title3)
                                        .foregroundColor(.red)
                                        .padding(11)
                                        .background(Color.red.opacity(0.14))
                                        .cornerRadius(10)
                                }
                                .buttonStyle(PlainButtonStyle())
                            }
                        }
                        
                        if !aiService.isSpeakerModelReady {
                            Text("⏳ Đang nạp model vân giọng CAM++ (8.2 MB)...")
                                .font(.caption2)
                                .foregroundColor(.orange)
                        }
                    }
                    .padding(12)
                    .background(Color(.secondarySystemGroupedBackground))
                    .cornerRadius(12)
                    
                    // 3. Độ nhạy & Test thử trực tiếp AI (đọc nối nhanh + kiểm tra khóa giọng chủ)
                    VStack(alignment: .leading, spacing: 10) {
                        HStack {
                            Text("2. Độ Nhạy & Test Đọc Nối Nhanh:")
                                .font(.subheadline.bold())
                            Spacer()
                            if aiService.isOwnerVoiceLockEnabled && aiService.hasOwnerVoiceprint && aiService.lastOwnerSimilarity > 0 {
                                let pct = Int(round(max(0, min(1, aiService.lastOwnerSimilarity)) * 100))
                                Text("Khớp giọng: \(pct)%")
                                    .font(.caption2.bold())
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 3)
                                    .background(aiService.lastOwnerSimilarity >= aiService.sensitivity.ownerMinSimShort ? Color.green.opacity(0.18) : Color.red.opacity(0.18))
                                    .foregroundColor(aiService.lastOwnerSimilarity >= aiService.sensitivity.ownerMinSimShort ? .green : .red)
                                    .cornerRadius(8)
                            }
                        }
                        
                        Picker("Độ nhạy lọc nhiễu", selection: $aiService.sensitivity) {
                            ForEach(PersonalAISensitivity.allCases) { mode in
                                Text(mode.title).tag(mode)
                            }
                        }
                        .pickerStyle(SegmentedPickerStyle())
                        
                        Button(action: {
                            toggleLiveTest()
                        }) {
                            HStack {
                                Image(systemName: isTestingLive ? "stop.circle.fill" : "waveform.circle.fill")
                                Text(isTestingLive ? "DỪNG TEST THỬ" : "🧪 Test Thử AI Ngay (Đọc Nối Nhanh Bất Kỳ)")
                                    .fontWeight(.bold)
                            }
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 11)
                            .background(isTestingLive ? Color.red : (aiService.isReadyForLiveRecognition ? Color.blue : Color.gray))
                            .foregroundColor(.white)
                            .cornerRadius(10)
                        }
                        .disabled(!aiService.isReadyForLiveRecognition && !isTestingLive)
                        .buttonStyle(PlainButtonStyle())
                        
                        Text(feedbackText)
                            .font(.caption.bold())
                            .foregroundColor(isTestingLive ? .blue : .secondary)
                            .multilineTextAlignment(.center)
                            .frame(maxWidth: .infinity)
                        
                        if !testHistory.isEmpty {
                            VStack(alignment: .leading, spacing: 4) {
                                HStack {
                                    Text("Chuỗi lá AI vừa nhận:")
                                        .font(.caption.bold())
                                        .foregroundColor(.secondary)
                                    Spacer()
                                    Button("Xóa") { testHistory.removeAll() }
                                        .font(.caption)
                                        .foregroundColor(.red)
                                }
                                Text(testHistory.suffix(16).joined(separator: " ➔ "))
                                    .font(.subheadline.bold())
                                    .foregroundColor(.blue)
                            }
                            .padding(8)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(Color.blue.opacity(0.08))
                            .cornerRadius(8)
                        }
                    }
                    .padding(12)
                    .background(Color(.secondarySystemGroupedBackground))
                    .cornerRadius(12)
                    
                    // 4. Nâng cao (Thu gọn): Dạy từ lóng vùng miền riêng & Mẫu Bỏ Qua
                    VStack(alignment: .leading, spacing: 10) {
                        Button(action: {
                            withAnimation {
                                showAdvancedCardTraining.toggle()
                            }
                        }) {
                            HStack {
                                Label("3. Nâng cao: Từ Lóng Riêng & 🛡️ Mẫu Bỏ Qua", systemImage: "shield.lefthalf.filled")
                                    .font(.subheadline.bold())
                                    .foregroundColor(.primary)
                                Spacer()
                                Text("\(aiService.totalSamplesCount + aiService.rejectSamplesCount) mẫu")
                                    .font(.caption)
                                    .foregroundColor(.secondary)
                                Image(systemName: showAdvancedCardTraining ? "chevron.down" : "chevron.right")
                                    .font(.caption.bold())
                                    .foregroundColor(.secondary)
                            }
                        }
                        .buttonStyle(PlainButtonStyle())
                        
                        Text("14 lá chuẩn đã có sẵn trong AI 6000h (không cần train lại). Chỉ mở mục này nếu muốn dạy thêm từ lóng lạ hoặc dạy tiếng tạp âm cố định vào lớp Bỏ Qua.")
                            .font(.caption2)
                            .foregroundColor(.secondary)
                        
                        if showAdvancedCardTraining {
                            LazyVGrid(columns: columns, spacing: 8) {
                                ForEach(PersonalVoiceCardLabel.cardLabels) { label in
                                    let count = aiService.sampleCount(for: label)
                                    let isSelected = (selectedLabel == label)
                                    Button(action: {
                                        if aiService.isRecording && aiService.isTrainingMode {
                                            aiService.stopRecording()
                                        }
                                        selectedLabel = label
                                        feedbackText = "Đang chọn lá \(label.displaySymbol) (\(count)/\(recommendedSamples) mẫu). Bấm 'Thu Mẫu Nâng Cao' để dạy từ lóng riêng."
                                    }) {
                                        VStack(spacing: 3) {
                                            Text(label.displaySymbol)
                                                .font(.headline.bold())
                                                .foregroundColor(isSelected ? .white : .primary)
                                            Text("\(count)/\(recommendedSamples)")
                                                .font(.caption2.bold())
                                                .foregroundColor(isSelected ? .white.opacity(0.9) : badgeColor(for: count))
                                        }
                                        .frame(maxWidth: .infinity)
                                        .padding(.vertical, 9)
                                        .background(
                                            isSelected
                                            ? Color.purple
                                            : (count >= 3 ? Color.green.opacity(0.14) : (count > 0 ? Color.orange.opacity(0.14) : Color(.tertiarySystemGroupedBackground)))
                                        )
                                        .overlay(
                                            RoundedRectangle(cornerRadius: 10)
                                                .stroke(isSelected ? Color.purple : (count >= 3 ? Color.green.opacity(0.5) : Color.clear), lineWidth: 1.5)
                                        )
                                        .cornerRadius(10)
                                    }
                                    .buttonStyle(PlainButtonStyle())
                                }
                            }
                            
                            // Ô thứ 15: Lớp Bỏ Qua (Tạp âm / Lời nói ngoài lề)
                            let rejSelected = (selectedLabel == .reject)
                            let rejCount = aiService.sampleCount(for: .reject)
                            Button(action: {
                                if aiService.isRecording && aiService.isTrainingMode {
                                    aiService.stopRecording()
                                }
                                selectedLabel = .reject
                                feedbackText = "🛡️ Đang chọn lớp Bỏ qua (\(rejCount) mẫu). Bấm 'Thu Mẫu Nâng Cao' rồi nói từ ngoài lề hoặc tạp âm cần chặn."
                            }) {
                                HStack(spacing: 8) {
                                    Image(systemName: "shield.lefthalf.filled")
                                        .foregroundColor(rejSelected ? .white : .orange)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text("🛡️ Mẫu Bỏ Qua — Lời nói ngoài / Tạp âm")
                                            .font(.caption.bold())
                                            .foregroundColor(rejSelected ? .white : .primary)
                                        Text("Thu tiếng gõ bài / quạt / câu nói hay lặp lại để AI chủ động bỏ qua")
                                            .font(.caption2)
                                            .foregroundColor(rejSelected ? .white.opacity(0.85) : .secondary)
                                    }
                                    Spacer()
                                    Text("\(rejCount) mẫu")
                                        .font(.caption.bold())
                                        .foregroundColor(rejSelected ? .white : .orange)
                                }
                                .padding(10)
                                .background(rejSelected ? Color.orange : Color.orange.opacity(0.10))
                                .overlay(
                                    RoundedRectangle(cornerRadius: 10)
                                        .stroke(Color.orange.opacity(rejSelected ? 1.0 : 0.45), lineWidth: 1.5)
                                )
                                .cornerRadius(10)
                            }
                            .buttonStyle(PlainButtonStyle())
                            
                            HStack(spacing: 10) {
                                Button(action: {
                                    toggleTrainCapture()
                                }) {
                                    HStack {
                                        Image(systemName: (aiService.isRecording && aiService.isTrainingMode) ? "stop.circle.fill" : "mic.fill")
                                        Text((aiService.isRecording && aiService.isTrainingMode) ? "DỪNG THU" : "🎙️ Thu Mẫu (\(selectedLabel.displaySymbol))")
                                            .fontWeight(.bold)
                                    }
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 10)
                                    .background((aiService.isRecording && aiService.isTrainingMode) ? Color.red : Color.purple)
                                    .foregroundColor(.white)
                                    .cornerRadius(10)
                                }
                                .buttonStyle(PlainButtonStyle())
                                
                                if aiService.sampleCount(for: selectedLabel) > 0 {
                                    Button(action: {
                                        aiService.removeLastTemplate(for: selectedLabel)
                                        feedbackText = "Đã xóa mẫu cuối của \(selectedLabel.displaySymbol)."
                                    }) {
                                        Image(systemName: "arrow.uturn.backward.circle.fill")
                                            .font(.title2)
                                            .foregroundColor(.orange)
                                            .padding(7)
                                            .background(Color.orange.opacity(0.14))
                                            .cornerRadius(10)
                                    }
                                    .buttonStyle(PlainButtonStyle())
                                    
                                    Button(action: {
                                        aiService.clearTemplates(for: selectedLabel)
                                        feedbackText = "Đã xóa mẫu của \(selectedLabel.displaySymbol)."
                                    }) {
                                        Image(systemName: "trash.fill")
                                            .font(.title3)
                                            .foregroundColor(.red)
                                            .padding(8)
                                            .background(Color.red.opacity(0.14))
                                            .cornerRadius(10)
                                    }
                                    .buttonStyle(PlainButtonStyle())
                                }
                            }
                            
                            if aiService.totalSamplesCount > 0 || aiService.rejectSamplesCount > 0 {
                                Button(action: {
                                    showClearAllConfirm = true
                                }) {
                                    Text("Xóa Toàn Bộ Mẫu Nâng Cao")
                                        .font(.caption.bold())
                                        .foregroundColor(.red)
                                        .frame(maxWidth: .infinity)
                                        .padding(.vertical, 6)
                                }
                            }
                        }
                    }
                    .padding(12)
                    .background(Color(.secondarySystemGroupedBackground))
                    .cornerRadius(12)
                }
                .padding()
            }
            .background(Color(.systemGroupedBackground))
            .navigationTitle("🔒 Giọng Chủ & Test AI")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("Xong") {
                        stopAllLocal()
                        presentationMode.wrappedValue.dismiss()
                    }
                }
            }
            .alert(isPresented: $showClearOwnerConfirm) {
                Alert(
                    title: Text("Xóa vân giọng chủ?"),
                    message: Text("Hồ sơ vân giọng chủ (\(aiService.ownerVoiceClipsCount) lượt) sẽ bị xóa và Khóa Giọng Chủ sẽ tạm tắt."),
                    primaryButton: .destructive(Text("Xóa vân giọng")) {
                        stopAllLocal()
                        aiService.clearOwnerVoiceprint()
                        ownerFeedbackText = "Đã xóa vân giọng chủ. Bấm 'Bắt Đầu Thu Giọng Chủ' để thu lại."
                    },
                    secondaryButton: .cancel(Text("Hủy"))
                )
            }
            .background(
                EmptyView().alert(isPresented: $showClearAllConfirm) {
                    Alert(
                        title: Text("Xóa mẫu nâng cao?"),
                        message: Text("Tất cả \(aiService.totalSamplesCount + aiService.rejectSamplesCount) mẫu từ lóng / mẫu Bỏ Qua sẽ bị xóa (không ảnh hưởng Vân Giọng Chủ)."),
                        primaryButton: .destructive(Text("Xóa hết")) {
                            stopAllLocal()
                            aiService.clearAllTemplates()
                            testHistory.removeAll()
                            feedbackText = "Đã xóa sạch mẫu nâng cao."
                        },
                        secondaryButton: .cancel(Text("Hủy"))
                    )
                }
            )
            .onAppear {
                viewModel.stopAllVoiceRecording()
                aiService.updateAudioInputDevice()
            }
            .onDisappear {
                stopAllLocal()
            }
        }
    }
    
    private func badgeColor(for count: Int) -> Color {
        if count >= 3 { return .green }
        if count > 0 { return .orange }
        return .secondary
    }
    
    private func stopAllLocal() {
        aiService.stopRecording()
        isTestingLive = false
    }
    
    private func toggleOwnerEnrollment() {
        if aiService.isEnrollingOwnerVoice {
            aiService.stopRecording()
            ownerFeedbackText = aiService.hasOwnerVoiceprint
                ? "✅ Đã lưu \(aiService.ownerVoiceClipsCount) lượt vân giọng chủ. Bạn có thể bấm Test Thử ngay bên dưới!"
                : "Đã dừng thu vân giọng chủ."
        } else {
            isTestingLive = false
            enrollSessionCaptured = 0
            aiService.requestMicrophonePermission { granted in
                guard granted else {
                    ownerFeedbackText = "⚠️ Chưa cấp quyền Micro trong Cài đặt iPhone."
                    return
                }
                ownerFeedbackText = "🎙️ Đang nghe — hãy đọc tự nhiên cụm gợi ý ở trên (3 lượt ngắn)..."
                aiService.startOwnerVoiceEnrollment(
                    onSampleCaptured: { success, totalCount, msg in
                        ownerFeedbackText = msg
                        if success {
                            enrollSessionCaptured += 1
                            let gen = UINotificationFeedbackGenerator()
                            gen.notificationOccurred(.success)
                            if totalCount >= 3 && enrollSessionCaptured >= 1 {
                                aiService.stopRecording()
                                ownerFeedbackText = "✅ Hoàn tất khóa vân giọng chủ (\(totalCount) lượt)! Bấm 'Test Thử AI Ngay' bên dưới để kiểm tra."
                            }
                        }
                    },
                    onError: { err in
                        ownerFeedbackText = "⚠️ \(err)"
                    }
                )
            }
        }
    }
    
    private func toggleTrainCapture() {
        if aiService.isRecording && aiService.isTrainingMode {
            aiService.stopRecording()
            feedbackText = "Đã dừng thu cho \(selectedLabel.displaySymbol)."
        } else {
            isTestingLive = false
            startTrainCaptureForCurrent()
        }
    }
    
    private func startTrainCaptureForCurrent() {
        let target = selectedLabel
        aiService.requestMicrophonePermission { granted in
            guard granted else {
                feedbackText = "⚠️ Chưa cấp quyền Micro trong Cài đặt iPhone."
                return
            }
            feedbackText = "🎙️ Đang nghe — hãy đọc rõ \"\(target.displaySymbol)\" (ngắt nhẹ giữa mỗi lần đọc)..."
            aiService.startTrainingCapture(
                for: target,
                onSampleCaptured: { success, msg in
                    feedbackText = msg
                    if success {
                        let gen = UINotificationFeedbackGenerator()
                        gen.notificationOccurred(.success)
                    }
                },
                onError: { err in
                    feedbackText = "⚠️ \(err)"
                }
            )
        }
    }
    
    private func toggleLiveTest() {
        if isTestingLive {
            aiService.stopRecording()
            isTestingLive = false
            feedbackText = "Đã dừng test thử AI."
        } else {
            aiService.requestMicrophonePermission { granted in
                guard granted else {
                    feedbackText = "⚠️ Chưa cấp quyền Micro trong Cài đặt iPhone."
                    return
                }
                isTestingLive = true
                feedbackText = "🧪 Đang nghe — hãy thử đọc nối nhanh (vd: 'hai năm bảy', 'một hai ba bốn')..."
                aiService.startLiveRecognition(
                    onCardRecognized: { label, conf, dist in
                        let entry = "\(label.displaySymbol)(\(conf)%)"
                        testHistory.append(entry)
                        feedbackText = "✅ AI nhận: \(label.displaySymbol) — Độ tin cậy \(conf)% (d=\(String(format: "%.2f", dist)))"
                        let gen = UIImpactFeedbackGenerator(style: .light)
                        gen.impactOccurred()
                    },
                    onRejectedNoise: { dist, _, reason in
                        feedbackText = "🛡️ Đã chặn: \(reason) (d=\(String(format: "%.2f", dist)))"
                    },
                    onError: { err in
                        isTestingLive = false
                        feedbackText = "⚠️ \(err)"
                    }
                )
            }
        }
    }
}
