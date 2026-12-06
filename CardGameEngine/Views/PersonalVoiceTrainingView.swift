import SwiftUI
import UIKit

/// Màn hình Huấn Luyện AI Giọng Nói Cá Nhân (14 lá: A, 2..10, J, Q, K, Ẩn)
/// Người dùng chỉ cần chọn từng lá và đọc rõ 4–5 lần; AI tự cắt âm tiết, lưu đặc trưng thanh điệu tiếng Việt (MFCC+Pitch+DTW)
/// và cho phép bấm "Test Thử AI Ngay" trực tiếp để kiểm tra độ chính xác trước khi bật vào ván bài.
public struct PersonalVoiceTrainingView: View {
    @ObservedObject var viewModel: GameViewModel
    @ObservedObject var aiService: PersonalVoiceAIService
    @Environment(\.presentationMode) var presentationMode
    
    @State private var selectedLabel: PersonalVoiceCardLabel = .ace
    @State private var isTestingLive: Bool = false
    @State private var feedbackText: String = "Chọn 1 lá bài bên dưới rồi bấm 'Bắt Đầu Thu Mẫu' và đọc 4–5 lần."
    @State private var testHistory: [String] = []
    @State private var showClearAllConfirm: Bool = false
    
    private let columns = Array(repeating: GridItem(.flexible(), spacing: 8), count: 5)
    private let recommendedSamples: Int = 5
    
    public init(viewModel: GameViewModel) {
        self.viewModel = viewModel
        self.aiService = viewModel.personalVoiceAI
    }
    
    public var body: some View {
        NavigationView {
            ScrollView {
                VStack(spacing: 14) {
                    // 1. Thẻ tổng quan tiến độ Train
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            Label("AI Tiếng Việt 6000h + Silero", systemImage: "brain.head.profile")
                                .font(.headline)
                                .foregroundColor(.purple)
                            Spacer()
                            Text(aiService.isZipformerReady ? "🚀 Sẵn sàng" : "\(aiService.trainedLabelsCount)/14 lá")
                                .font(.subheadline.bold())
                                .padding(.horizontal, 10)
                                .padding(.vertical, 4)
                                .background((aiService.isZipformerReady || aiService.trainedLabelsCount >= 13) ? Color.green.opacity(0.18) : Color.orange.opacity(0.18))
                                .foregroundColor((aiService.isZipformerReady || aiService.trainedLabelsCount >= 13) ? .green : .orange)
                                .cornerRadius(10)
                        }
                        
                        Text("Tổng \(aiService.totalSamplesCount) mẫu giọng riêng • \(aiService.rejectSamplesCount) mẫu bỏ qua • \(aiService.currentInputDeviceName)")
                            .font(.caption)
                            .foregroundColor(.secondary)
                        
                        Text(aiService.calibrationSummary)
                            .font(.caption2.bold())
                            .foregroundColor(.purple)
                        
                        Text("💡 AI Tiếng Việt 6000h + Fast Silero VAD (~0.17s) đã nhận chuẩn sẵn 14 lá KHÔNG CẦN TRAIN. Bạn chỉ cần thu thêm 1–3 mẫu cho các từ giọng vùng miền riêng (vd: 'ẩn', 'heo', 'tư', 'chục') hoặc bấm Test Thử Ngay bên dưới.")
                            .font(.caption)
                            .foregroundColor(.primary.opacity(0.85))
                            .padding(8)
                            .background(Color.purple.opacity(0.08))
                            .cornerRadius(8)
                        
                        if viewModel.voiceFeedbackMode == .speakCard {
                            HStack(spacing: 8) {
                                Text("⚠️ Đang bật 'Đọc lá bài': nếu dùng loa ngoài, mic sẽ phải tạm chờ loa đọc xong (~0.5s). Nên chuyển sang '🔔 Ting' hoặc đeo tai nghe để đọc nhanh liên tục.")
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
                    
                    // 2. Lưới chọn 14 lá bài kèm trạng thái mẫu
                    VStack(alignment: .leading, spacing: 8) {
                        Text("1. Chọn lá bài cần thu mẫu:")
                            .font(.subheadline.bold())
                        
                        LazyVGrid(columns: columns, spacing: 8) {
                            ForEach(PersonalVoiceCardLabel.cardLabels) { label in
                                let count = aiService.sampleCount(for: label)
                                let isSelected = (selectedLabel == label)
                                Button(action: {
                                    if aiService.isRecording && aiService.isTrainingMode {
                                        aiService.stopRecording()
                                    }
                                    selectedLabel = label
                                    feedbackText = "Đang chọn lá \(label.displaySymbol) (\(count)/\(recommendedSamples) mẫu). Bấm 'Bắt Đầu Thu Mẫu' để thu thêm."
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
                        
                        // Ô thứ 15 tùy chọn: Lớp Bỏ Qua (Tạp âm / Lời nói chuyện ngoài lề)
                        let rejSelected = (selectedLabel == .reject)
                        let rejCount = aiService.sampleCount(for: .reject)
                        Button(action: {
                            if aiService.isRecording && aiService.isTrainingMode {
                                aiService.stopRecording()
                            }
                            selectedLabel = .reject
                            feedbackText = "🛡️ Đang chọn lớp Bỏ qua (\(rejCount) mẫu). Bấm 'Bắt Đầu Thu Mẫu' rồi nói từ ngoài lề hoặc tạp âm cần chặn."
                        }) {
                            HStack(spacing: 8) {
                                Image(systemName: "shield.lefthalf.filled")
                                    .foregroundColor(rejSelected ? .white : .orange)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text("🛡️ Mẫu Bỏ Qua — Lời nói ngoài / Tạp âm (Tùy chọn)")
                                        .font(.caption.bold())
                                        .foregroundColor(rejSelected ? .white : .primary)
                                    Text("Thu thêm 5–10 từ hay nói chuyện ở bàn ('chia đi', 'ừ', 'nhanh'...) để AI chủ động loại bỏ")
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
                    }
                    .padding(12)
                    .background(Color(.secondarySystemGroupedBackground))
                    .cornerRadius(12)
                    
                    // 3. Khu vực thu mẫu cho lá đang chọn
                    VStack(spacing: 10) {
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Lá đang chọn: \(selectedLabel.displaySymbol)")
                                    .font(.headline)
                                Text("Gợi ý đọc: \(selectedLabel.antiITNTip) • Đã thu \(aiService.sampleCount(for: selectedLabel)) mẫu")
                                    .font(.caption)
                                    .foregroundColor(.secondary)
                            }
                            Spacer()
                        }
                        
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
                        
                        Text(feedbackText)
                            .font(.caption.bold())
                            .foregroundColor(aiService.isRecording ? .purple : .secondary)
                            .multilineTextAlignment(.center)
                            .frame(maxWidth: .infinity)
                        
                        HStack(spacing: 10) {
                            Button(action: {
                                toggleTrainCapture()
                            }) {
                                HStack {
                                    Image(systemName: (aiService.isRecording && aiService.isTrainingMode) ? "stop.circle.fill" : "mic.fill")
                                    Text((aiService.isRecording && aiService.isTrainingMode) ? "DỪNG THU" : "🎙️ Bắt Đầu Thu Mẫu")
                                        .fontWeight(.bold)
                                }
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 12)
                                .background((aiService.isRecording && aiService.isTrainingMode) ? Color.red : Color.purple)
                                .foregroundColor(.white)
                                .cornerRadius(10)
                            }
                            .buttonStyle(PlainButtonStyle())
                            
                            if aiService.sampleCount(for: selectedLabel) > 0 {
                                Button(action: {
                                    aiService.removeLastTemplate(for: selectedLabel)
                                    feedbackText = "Đã xóa mẫu cuối của lá \(selectedLabel.displaySymbol)."
                                }) {
                                    Image(systemName: "arrow.uturn.backward.circle.fill")
                                        .font(.title2)
                                        .foregroundColor(.orange)
                                        .padding(8)
                                        .background(Color.orange.opacity(0.14))
                                        .cornerRadius(10)
                                }
                                .buttonStyle(PlainButtonStyle())
                                
                                Button(action: {
                                    aiService.clearTemplates(for: selectedLabel)
                                    feedbackText = "Đã xóa toàn bộ mẫu của lá \(selectedLabel.displaySymbol)."
                                }) {
                                    Image(systemName: "trash.fill")
                                        .font(.title3)
                                        .foregroundColor(.red)
                                        .padding(9)
                                        .background(Color.red.opacity(0.14))
                                        .cornerRadius(10)
                                }
                                .buttonStyle(PlainButtonStyle())
                            }
                        }
                        
                        // Nút chuyển nhanh sang lá tiếp theo sau khi thu đủ mẫu (chỉ duyệt 14 lá bài)
                        if !selectedLabel.isRejectClass,
                           aiService.sampleCount(for: selectedLabel) >= 3,
                           let idx = PersonalVoiceCardLabel.cardLabels.firstIndex(of: selectedLabel),
                           idx + 1 < PersonalVoiceCardLabel.cardLabels.count {
                            let nextLabel = PersonalVoiceCardLabel.cardLabels[idx + 1]
                            Button(action: {
                                let wasTraining = aiService.isRecording && aiService.isTrainingMode
                                if wasTraining { aiService.stopRecording() }
                                selectedLabel = nextLabel
                                feedbackText = "Chuyển sang lá \(nextLabel.displaySymbol). Hãy đọc 4–5 lần!"
                                if wasTraining {
                                    startTrainCaptureForCurrent()
                                }
                            }) {
                                HStack {
                                    Text("Sang lá tiếp theo: \(nextLabel.displaySymbol)")
                                        .font(.subheadline.bold())
                                    Image(systemName: "arrow.right.circle.fill")
                                }
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 9)
                                .background(Color.green.opacity(0.16))
                                .foregroundColor(.green)
                                .cornerRadius(10)
                            }
                            .buttonStyle(PlainButtonStyle())
                        }
                    }
                    .padding(12)
                    .background(Color(.secondarySystemGroupedBackground))
                    .cornerRadius(12)
                    
                    // 4. Độ nhạy & Test thử trực tiếp AI
                    VStack(alignment: .leading, spacing: 10) {
                        Text("2. Độ nhạy & Test Thử AI Trực Tiếp:")
                            .font(.subheadline.bold())
                        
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
                                Text(isTestingLive ? "DỪNG TEST THỬ" : "🧪 Test Thử AI Ngay (Đọc Chuỗi Bất Kỳ)")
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
                        
                        if !testHistory.isEmpty {
                            VStack(alignment: .leading, spacing: 4) {
                                HStack {
                                    Text("Kết quả AI đoán:")
                                        .font(.caption.bold())
                                        .foregroundColor(.secondary)
                                    Spacer()
                                    Button("Xóa") { testHistory.removeAll() }
                                        .font(.caption)
                                        .foregroundColor(.red)
                                }
                                Text(testHistory.suffix(12).joined(separator: " ➔ "))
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
                    
                    // 5. Xóa toàn bộ dữ liệu train (AI Tự Train luôn được dùng duy nhất)
                    if aiService.totalSamplesCount > 0 || aiService.rejectSamplesCount > 0 {
                        VStack(spacing: 8) {
                            Text("Ứng dụng chỉ dùng AI Tự Train của bạn (đã tắt hoàn toàn Apple Speech).")
                                .font(.caption)
                                .foregroundColor(.secondary)
                                .multilineTextAlignment(.center)
                            
                            Button(action: {
                                showClearAllConfirm = true
                            }) {
                                Text("Xóa Toàn Bộ Dữ Liệu Train AI")
                                    .font(.caption.bold())
                                    .foregroundColor(.red)
                                    .padding(.vertical, 6)
                            }
                        }
                        .frame(maxWidth: .infinity)
                        .padding(12)
                        .background(Color(.secondarySystemGroupedBackground))
                        .cornerRadius(12)
                    }
                }
                .padding()
            }
            .background(Color(.systemGroupedBackground))
            .navigationTitle("🧠 Train AI Giọng Nói")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("Xong") {
                        stopAllLocal()
                        presentationMode.wrappedValue.dismiss()
                    }
                }
            }
            .alert(isPresented: $showClearAllConfirm) {
                Alert(
                    title: Text("Xóa toàn bộ mẫu giọng?"),
                    message: Text("Tất cả \(aiService.totalSamplesCount) mẫu giọng đã train sẽ bị xóa và bạn cần thu lại từ đầu."),
                    primaryButton: .destructive(Text("Xóa hết")) {
                        stopAllLocal()
                        aiService.clearAllTemplates()
                        testHistory.removeAll()
                        feedbackText = "Đã xóa sạch toàn bộ dữ liệu train."
                    },
                    secondaryButton: .cancel(Text("Hủy"))
                )
            }
            .onAppear {
                // Dừng mic ván bài (Apple Speech hoặc AI Tự Train nếu đang mở) trước khi thu mẫu train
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
    
    private func toggleTrainCapture() {
        if aiService.isRecording && aiService.isTrainingMode {
            aiService.stopRecording()
            feedbackText = "Đã dừng thu cho lá \(selectedLabel.displaySymbol)."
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
                feedbackText = "🧪 Đang nghe test — hãy đọc thử các lá bạn đã train..."
                aiService.startLiveRecognition(
                    onCardRecognized: { label, conf, dist in
                        let entry = "\(label.displaySymbol)(\(conf)%)"
                        testHistory.append(entry)
                        feedbackText = "✅ AI đoán: \(label.displaySymbol) — Độ khớp \(conf)% (d=\(String(format: "%.2f", dist)))"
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
