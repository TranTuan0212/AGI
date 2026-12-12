import SwiftUI
import UIKit

/// Màn hình Học Từ Đồng Âm (Đọc 10 lần -> Lưu trực tiếp lên Server1, thay thế Khóa Giọng Chủ)
/// Ví dụ: Chọn lá K ("Già") -> đọc 10 lần -> AI Server1 ghi nhận các từ thực tế ("già", "dạ", "da", "gia"...)
/// -> bấm "Lưu Lên Server1" để cập nhật ngay vào bộ giải mã trên Server1 & đồng bộ cho toàn bộ phòng.
public struct PersonalVoiceTrainingView: View {
    @ObservedObject var viewModel: GameViewModel
    @ObservedObject var aiService: PersonalVoiceAIService
    @ObservedObject var remoteVoice: RemoteVoiceStreamService
    @Environment(\.presentationMode) var presentationMode

    private struct CardChoice: Identifiable, Equatable {
        let cardValue: String
        let symbol: String
        let sampleWord: String
        var id: String { cardValue }
    }

    private let cardChoices: [CardChoice] = [
        CardChoice(cardValue: "1", symbol: "A", sampleWord: "Một/Xì"),
        CardChoice(cardValue: "2", symbol: "2", sampleWord: "Hai"),
        CardChoice(cardValue: "3", symbol: "3", sampleWord: "Ba"),
        CardChoice(cardValue: "4", symbol: "4", sampleWord: "Bốn"),
        CardChoice(cardValue: "5", symbol: "5", sampleWord: "Năm"),
        CardChoice(cardValue: "6", symbol: "6", sampleWord: "Sáu"),
        CardChoice(cardValue: "7", symbol: "7", sampleWord: "Bảy"),
        CardChoice(cardValue: "8", symbol: "8", sampleWord: "Tám"),
        CardChoice(cardValue: "9", symbol: "9", sampleWord: "Chín"),
        CardChoice(cardValue: "10", symbol: "10", sampleWord: "Mười"),
        CardChoice(cardValue: "11", symbol: "J", sampleWord: "Bồi/Ri"),
        CardChoice(cardValue: "12", symbol: "Q", sampleWord: "Đầm/Quy"),
        CardChoice(cardValue: "13", symbol: "K", sampleWord: "Già/Ca"),
        CardChoice(cardValue: "__hidden__", symbol: "0", sampleWord: "Không/Ẩn")
    ]

    private let targetReadsCount: Int = 10
    private let gridColumns = Array(repeating: GridItem(.flexible(), spacing: 7), count: 5)
    private let chipColumns = [GridItem(.adaptive(minimum: 84), spacing: 6)]

    @State private var selectedCardValue: String = "13" // Mặc định K (Già) để dễ thấy ngay ví dụ thực tế
    @State private var isReadingProbe: Bool = false
    @State private var isTestingAfterSave: Bool = false
    @State private var readCount: Int = 0
    @State private var probeLevel: Float = 0.0
    @State private var heardWordCounts: [String: Int] = [:]
    @State private var draftWords: [String] = []
    @State private var manualWordInput: String = ""
    @State private var statusMessage: String = "Chọn 1 con số rồi bấm 'Bắt Đầu Đọc 10 Lần'. Các từ đồng âm AI nghe được sẽ tự gom để bạn bấm Lưu lên Server1."
    @State private var statusIsError: Bool = false
    @State private var testFeed: [String] = []
    @State private var showClearCardAlert: Bool = false
    @State private var showClearAllAlert: Bool = false

    public init(viewModel: GameViewModel) {
        self.viewModel = viewModel
        self.aiService = viewModel.personalVoiceAI
        self.remoteVoice = viewModel.remoteVoiceStream
    }

    private var selectedChoice: CardChoice {
        cardChoices.first(where: { $0.cardValue == selectedCardValue }) ?? cardChoices[0]
    }

    private var sortedHeardWords: [(word: String, count: Int)] {
        heardWordCounts
            .map { (word: $0.key, count: $0.value) }
            .sorted { lhs, rhs in
                if lhs.count != rhs.count { return lhs.count > rhs.count }
                return lhs.word < rhs.word
            }
    }

    private func displaySymbol(for cardVal: String?) -> String {
        guard let cv = cardVal else { return "—" }
        return cardChoices.first(where: { $0.cardValue == cv })?.symbol ?? cv
    }

    public var body: some View {
        NavigationView {
            ScrollView {
                VStack(spacing: 12) {
                    // 1. Tổng quan trạng thái Server1 & số từ đồng âm đã lưu
                    headerSummaryCard

                    // 2. Lưới chọn 1 trong 14 lá bài
                    cardPickerSection

                    // 3. Đọc 10 lần để gom từ đồng âm + Chỉnh sửa + Lưu lên Server1
                    tenReadTrainingSection

                    // 4. Test đọc thử trực tiếp trên Server1 sau khi lưu
                    quickVerifySection
                }
                .padding(12)
            }
            .background(Color(.systemGroupedBackground))
            .navigationTitle("🗣️ Từ Đồng Âm Server1")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("Xong") {
                        stopProbeAndTest()
                        presentationMode.wrappedValue.dismiss()
                    }
                    .font(.body.bold())
                }
            }
            .alert(isPresented: $showClearCardAlert) {
                Alert(
                    title: Text("Xóa từ đồng âm của lá \(selectedChoice.symbol)?"),
                    message: Text("Các từ đồng âm đã lưu cho lá \(selectedChoice.symbol) trên Server1 sẽ bị xóa (các từ gốc mặc định vẫn giữ nguyên)."),
                    primaryButton: .destructive(Text("Xóa lá \(selectedChoice.symbol)")) {
                        clearSelectedCardAliasesOnServer()
                    },
                    secondaryButton: .cancel(Text("Hủy"))
                )
            }
            .background(
                EmptyView().alert(isPresented: $showClearAllAlert) {
                    Alert(
                        title: Text("Xóa toàn bộ từ đồng âm trên Server1?"),
                        message: Text("Tất cả \(remoteVoice.totalServerAliasWordsCount) từ đồng âm riêng của mọi lá bài sẽ được đặt lại về mặc định."),
                        primaryButton: .destructive(Text("Xóa tất cả")) {
                            clearAllAliasesOnServer()
                        },
                        secondaryButton: .cancel(Text("Hủy"))
                    )
                }
            )
            .onAppear {
                viewModel.stopAllVoiceRecording()
                loadDraftForSelectedCard()
                remoteVoice.fetchServerAliases { _ in
                    self.loadDraftForSelectedCard()
                    self.aiService.applySyncedServerAliases(self.remoteVoice.serverAliases)
                }
            }
            .onDisappear {
                stopProbeAndTest()
            }
        }
    }

    // MARK: - Section 1: Header Summary
    private var headerSummaryCard: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Label("Học Từ Đồng Âm 10 Lần ➔ Server1", systemImage: "text.bubble.fill")
                    .font(.subheadline.bold())
                    .foregroundColor(.blue)
                Spacer()
                Text("\(remoteVoice.totalServerAliasWordsCount) từ đã lưu")
                    .font(.caption.bold())
                    .padding(.horizontal, 9)
                    .padding(.vertical, 3)
                    .background(remoteVoice.totalServerAliasWordsCount > 0 ? Color.green.opacity(0.16) : Color.secondary.opacity(0.14))
                    .foregroundColor(remoteVoice.totalServerAliasWordsCount > 0 ? .green : .secondary)
                    .cornerRadius(8)
            }

            Text("Đọc 1 con số 10 lần (vd: đọc 'Già' 10 lần ra 'già, dạ, da, gia') rồi bấm Lưu — Server1 cập nhật ngay lập tức cho phòng của bạn, không còn phải bật Khóa Giọng Chủ.")
                .font(.caption)
                .foregroundColor(.secondary)

            HStack(spacing: 8) {
                Text("Đầu vào: \(remoteVoice.currentInputDeviceName)")
                    .font(.caption2.bold())
                    .foregroundColor(.secondary)
                Spacer()
                Text("Chống ồn: \(remoteVoice.denoiseMode.shortTitle)")
                    .font(.caption2.bold())
                    .foregroundColor(.purple)
            }
        }
        .padding(12)
        .background(Color(.secondarySystemGroupedBackground))
        .cornerRadius(12)
    }

    // MARK: - Section 2: 14-Card Picker Grid
    private var cardPickerSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("1. Chọn lá bài cần đọc 10 lần:")
                    .font(.subheadline.bold())
                Spacer()
                if remoteVoice.totalServerAliasWordsCount > 0 {
                    Button("Xóa tất cả") {
                        showClearAllAlert = true
                    }
                    .font(.caption.bold())
                    .foregroundColor(.red)
                }
            }

            LazyVGrid(columns: gridColumns, spacing: 7) {
                ForEach(cardChoices) { item in
                    let isSelected = (item.cardValue == selectedCardValue)
                    let savedCount = remoteVoice.aliasesForCard(item.cardValue).count
                    Button(action: {
                        selectCard(item.cardValue)
                    }) {
                        VStack(spacing: 2) {
                            Text(item.symbol)
                                .font(.headline.bold())
                                .foregroundColor(isSelected ? .white : .primary)
                            Text(savedCount > 0 ? "+\(savedCount) từ" : item.sampleWord)
                                .font(.system(size: 9.5, weight: savedCount > 0 ? .bold : .medium))
                                .foregroundColor(isSelected ? .white.opacity(0.92) : (savedCount > 0 ? .green : .secondary))
                                .lineLimit(1)
                                .minimumScaleFactor(0.75)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 8)
                        .background(
                            isSelected
                            ? Color.blue
                            : (savedCount > 0 ? Color.green.opacity(0.13) : Color(.tertiarySystemGroupedBackground))
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 10)
                                .stroke(isSelected ? Color.blue : (savedCount > 0 ? Color.green.opacity(0.45) : Color.clear), lineWidth: 1.5)
                        )
                        .cornerRadius(10)
                    }
                    .buttonStyle(PlainButtonStyle())
                }
            }
        }
        .padding(12)
        .background(Color(.secondarySystemGroupedBackground))
        .cornerRadius(12)
    }

    // MARK: - Section 3: 10-Read Capture + Edit + Save to Server1
    private var tenReadTrainingSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("2. Đọc 10 lần lá \(selectedChoice.symbol) (\(selectedChoice.sampleWord)):")
                    .font(.subheadline.bold())
                Spacer()
                Text("\(readCount)/\(targetReadsCount) lần")
                    .font(.caption.bold())
                    .padding(.horizontal, 9)
                    .padding(.vertical, 3)
                    .background(readCount >= targetReadsCount ? Color.green.opacity(0.18) : (readCount > 0 ? Color.blue.opacity(0.16) : Color.secondary.opacity(0.14)))
                    .foregroundColor(readCount >= targetReadsCount ? .green : (readCount > 0 ? .blue : .secondary))
                    .cornerRadius(8)
            }

            // Thanh tiến độ 10 lần đọc
            GeometryReader { geo in
                let ratio = min(1.0, CGFloat(readCount) / CGFloat(max(1, targetReadsCount)))
                ZStack(alignment: .leading) {
                    RoundedRectangle(cornerRadius: 5)
                        .fill(Color.secondary.opacity(0.16))
                    RoundedRectangle(cornerRadius: 5)
                        .fill(readCount >= targetReadsCount ? Color.green : Color.blue)
                        .frame(width: max(0, geo.size.width * ratio))
                        .animation(.easeInOut(duration: 0.15), value: readCount)
                }
            }
            .frame(height: 8)

            // Thanh mức âm thanh trực tiếp khi đang thu
            if isReadingProbe {
                GeometryReader { geo in
                    ZStack(alignment: .leading) {
                        RoundedRectangle(cornerRadius: 4)
                            .fill(Color.secondary.opacity(0.16))
                        RoundedRectangle(cornerRadius: 4)
                            .fill(probeLevel > 0.35 ? Color.green : Color.orange)
                            .frame(width: max(4, geo.size.width * CGFloat(min(1.0, probeLevel))))
                            .animation(.linear(duration: 0.08), value: probeLevel)
                    }
                }
                .frame(height: 6)
            }

            // Nút Bắt đầu / Dừng đọc 10 lần + Làm lại 0/10
            HStack(spacing: 8) {
                Button(action: {
                    toggleTenReadCapture()
                }) {
                    HStack(spacing: 6) {
                        Image(systemName: isReadingProbe ? "stop.circle.fill" : "mic.fill")
                            .font(.system(size: 16, weight: .bold))
                        Text(isReadingProbe
                             ? "DỪNG ĐỌC (\(readCount)/\(targetReadsCount))"
                             : (readCount >= targetReadsCount ? "🎙️ ĐỌC THÊM 10 LẦN (\(selectedChoice.symbol))" : "🎙️ BẮT ĐẦU ĐỌC 10 LẦN (\(selectedChoice.symbol))"))
                            .font(.subheadline.bold())
                    }
                    .foregroundColor(.white)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 12)
                    .background(isReadingProbe ? Color.red : Color.blue)
                    .cornerRadius(11)
                }
                .buttonStyle(PlainButtonStyle())

                if readCount > 0 || !heardWordCounts.isEmpty {
                    Button(action: {
                        readCount = 0
                        heardWordCounts.removeAll()
                        statusIsError = false
                        statusMessage = "Đã đặt lại bộ đếm 0/10 cho lá \(selectedChoice.symbol)."
                    }) {
                        Image(systemName: "arrow.counterclockwise")
                            .font(.system(size: 15, weight: .bold))
                            .foregroundColor(.orange)
                            .frame(width: 44, height: 44)
                            .background(Color.orange.opacity(0.14))
                            .cornerRadius(11)
                    }
                    .buttonStyle(PlainButtonStyle())
                }
            }

            // Các từ AI vừa nghe qua 10 lần đọc (kèm số lần xuất hiện)
            if !sortedHeardWords.isEmpty {
                VStack(alignment: .leading, spacing: 5) {
                    Text("AI Server1 vừa nghe được:")
                        .font(.caption.bold())
                        .foregroundColor(.secondary)
                    LazyVGrid(columns: chipColumns, alignment: .leading, spacing: 6) {
                        ForEach(sortedHeardWords, id: \.word) { item in
                            let alreadyInDraft = draftWords.contains(item.word)
                            Button(action: {
                                toggleWordInDraft(item.word)
                            }) {
                                HStack(spacing: 4) {
                                    Text("\"\(item.word)\"")
                                        .font(.caption.bold())
                                    Text("×\(item.count)")
                                        .font(.caption2)
                                        .opacity(0.85)
                                    Image(systemName: alreadyInDraft ? "checkmark.circle.fill" : "plus.circle")
                                        .font(.caption2)
                                }
                                .foregroundColor(alreadyInDraft ? .white : .blue)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 5)
                                .frame(maxWidth: .infinity)
                                .background(alreadyInDraft ? Color.blue : Color.blue.opacity(0.12))
                                .cornerRadius(8)
                            }
                            .buttonStyle(PlainButtonStyle())
                        }
                    }
                }
                .padding(8)
                .background(Color(.tertiarySystemGroupedBackground))
                .cornerRadius(9)
            }

            // Danh sách từ đồng âm đang chọn để lưu cho lá này + ô thêm thủ công
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("Từ đồng âm sẽ lưu cho lá \(selectedChoice.symbol):")
                        .font(.caption.bold())
                        .foregroundColor(.primary)
                    Spacer()
                    if !draftWords.isEmpty {
                        Button("Xóa lá này") {
                            showClearCardAlert = true
                        }
                        .font(.caption2.bold())
                        .foregroundColor(.red)
                    }
                }

                if draftWords.isEmpty {
                    Text("Chưa có từ đồng âm riêng cho lá \(selectedChoice.symbol). Hãy đọc 10 lần hoặc nhập tay bên dưới.")
                        .font(.caption2)
                        .foregroundColor(.secondary)
                } else {
                    LazyVGrid(columns: chipColumns, alignment: .leading, spacing: 6) {
                        ForEach(draftWords, id: \.self) { w in
                            HStack(spacing: 4) {
                                Text(w)
                                    .font(.caption.bold())
                                    .foregroundColor(.green)
                                    .lineLimit(1)
                                Spacer(minLength: 2)
                                Button(action: {
                                    draftWords.removeAll(where: { $0 == w })
                                }) {
                                    Image(systemName: "xmark.circle.fill")
                                        .font(.caption)
                                        .foregroundColor(.red.opacity(0.8))
                                }
                                .buttonStyle(PlainButtonStyle())
                            }
                            .padding(.horizontal, 8)
                            .padding(.vertical, 5)
                            .background(Color.green.opacity(0.13))
                            .overlay(
                                RoundedRectangle(cornerRadius: 8)
                                    .stroke(Color.green.opacity(0.35), lineWidth: 1)
                            )
                            .cornerRadius(8)
                        }
                    }
                }

                // Thêm nhanh từ đồng âm bằng tay nếu cần (vd: gõ "da, gia")
                HStack(spacing: 6) {
                    TextField("Thêm từ đồng âm (vd: dạ, da, gia)...", text: $manualWordInput)
                        .textFieldStyle(RoundedBorderTextFieldStyle())
                        .font(.caption)
                        .autocapitalization(.none)
                        .disableAutocorrection(true)

                    Button(action: {
                        addManualWordsFromInput()
                    }) {
                        Text("+ Thêm")
                            .font(.caption.bold())
                            .foregroundColor(.white)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 7)
                            .background(Color.purple)
                            .cornerRadius(8)
                    }
                    .buttonStyle(PlainButtonStyle())
                }
            }

            // Trạng thái phản hồi
            Text(statusMessage)
                .font(.caption.bold())
                .foregroundColor(statusIsError ? .red : .blue)
                .frame(maxWidth: .infinity, alignment: .leading)

            // Nút LƯU LÊN SERVER1 (Nổi bật nhất)
            Button(action: {
                saveDraftAliasesToServer()
            }) {
                HStack(spacing: 6) {
                    if remoteVoice.isSyncingAliases {
                        ProgressView()
                            .progressViewStyle(CircularProgressViewStyle(tint: .white))
                    } else {
                        Image(systemName: "icloud.and.arrow.up.fill")
                            .font(.system(size: 16, weight: .bold))
                    }
                    Text(remoteVoice.isSyncingAliases
                         ? "Đang cập nhật lên Server1..."
                         : "☁️ LƯU \(draftWords.count) TỪ ĐỒNG ÂM LÁ \(selectedChoice.symbol) LÊN SERVER1")
                        .font(.subheadline.bold())
                }
                .foregroundColor(.white)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 12)
                .background(
                    LinearGradient(colors: [Color.green, Color.teal], startPoint: .leading, endPoint: .trailing)
                )
                .cornerRadius(11)
                .shadow(color: Color.green.opacity(0.28), radius: 3, y: 1.5)
            }
            .disabled(remoteVoice.isSyncingAliases)
            .buttonStyle(PlainButtonStyle())
        }
        .padding(12)
        .background(Color(.secondarySystemGroupedBackground))
        .cornerRadius(12)
    }

    // MARK: - Section 4: Live Verification Test on Server1
    private var quickVerifySection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("3. Test Đọc Nhanh Sau Khi Lưu:")
                    .font(.subheadline.bold())
                Spacer()
                if !testFeed.isEmpty {
                    Button("Xóa") { testFeed.removeAll() }
                        .font(.caption.bold())
                        .foregroundColor(.red)
                }
            }

            Button(action: {
                toggleQuickVerify()
            }) {
                HStack(spacing: 6) {
                    Image(systemName: isTestingAfterSave ? "stop.circle.fill" : "waveform.circle.fill")
                    Text(isTestingAfterSave ? "DỪNG TEST THỬ" : "🧪 Test Đọc Thử Trên Server1 Ngay")
                        .font(.subheadline.bold())
                }
                .foregroundColor(.white)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 11)
                .background(isTestingAfterSave ? Color.red : Color.indigo)
                .cornerRadius(10)
            }
            .buttonStyle(PlainButtonStyle())

            if !testFeed.isEmpty {
                Text(testFeed.suffix(12).joined(separator: "  •  "))
                    .font(.caption.bold())
                    .foregroundColor(.indigo)
                    .padding(8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.indigo.opacity(0.08))
                    .cornerRadius(8)
            }
        }
        .padding(12)
        .background(Color(.secondarySystemGroupedBackground))
        .cornerRadius(12)
    }

    // MARK: - Actions & Helpers
    private func selectCard(_ cardVal: String) {
        stopProbeAndTest()
        selectedCardValue = cardVal
        readCount = 0
        heardWordCounts.removeAll()
        loadDraftForSelectedCard()
        statusIsError = false
        statusMessage = "Đang chọn lá \(selectedChoice.symbol) (\(selectedChoice.sampleWord)). Bấm 'Bắt Đầu Đọc 10 Lần' để gom từ đồng âm."
    }

    private func loadDraftForSelectedCard() {
        draftWords = remoteVoice.aliasesForCard(selectedCardValue)
    }

    private func toggleWordInDraft(_ word: String) {
        if draftWords.contains(word) {
            draftWords.removeAll(where: { $0 == word })
        } else {
            draftWords.append(word)
        }
    }

    private func addManualWordsFromInput() {
        let parts = manualWordInput
            .components(separatedBy: CharacterSet(charactersIn: ",; \n\t"))
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
            .filter { !$0.isEmpty && $0.count <= 20 }
        guard !parts.isEmpty else { return }
        for w in parts {
            if !draftWords.contains(w) {
                draftWords.append(w)
            }
        }
        manualWordInput = ""
        statusIsError = false
        statusMessage = "Đã thêm \(parts.count) từ vào danh sách tạm. Bấm 'LƯU LÊN SERVER1' để áp dụng!"
    }

    private func stopProbeAndTest() {
        if isReadingProbe || isTestingAfterSave || remoteVoice.isStreaming {
            remoteVoice.stopStreaming()
        }
        isReadingProbe = false
        isTestingAfterSave = false
        probeLevel = 0.0
    }

    private func currentSensitivityString() -> String {
        switch aiService.sensitivity {
        case .strict: return "strict"
        case .balanced: return "balanced"
        case .sensitive: return "sensitive"
        }
    }

    private func toggleTenReadCapture() {
        if isReadingProbe {
            stopProbeAndTest()
            statusIsError = false
            statusMessage = "Đã dừng ở \(readCount)/\(targetReadsCount) lần đọc. Kiểm tra các từ bên dưới rồi bấm 'LƯU LÊN SERVER1'!"
            return
        }

        stopProbeAndTest()
        let auth = AppAuthManager.shared
        guard auth.isAuthenticated, let token = auth.authToken, !token.isEmpty else {
            statusIsError = true
            statusMessage = "⚠️ Bạn cần đăng nhập Server1 để thu và lưu từ đồng âm lên Server."
            return
        }

        if readCount >= targetReadsCount {
            readCount = 0
            heardWordCounts.removeAll()
        }

        aiService.requestMicrophonePermission { granted in
            guard granted else {
                self.statusIsError = true
                self.statusMessage = "⚠️ Chưa cấp quyền Micro trong Cài đặt iPhone."
                return
            }

            let targetRoom = auth.currentUserId ?? auth.currentUsername ?? "viewer"
            let activeTargetCard = self.selectedCardValue
            let targetSym = self.selectedChoice.symbol
            let targetSample = self.selectedChoice.sampleWord
            self.isReadingProbe = true
            self.statusIsError = false
            self.statusMessage = "🎙️ Hãy đọc rõ lá \(targetSym) (\(targetSample)) đủ \(self.targetReadsCount) lần..."

            self.remoteVoice.startProbeStreaming(
                serverURL: auth.serverURL,
                token: token,
                roomId: targetRoom,
                sensitivity: self.currentSensitivityString(),
                onProbeWord: { word, _, coreCard, _, _ in
                    guard self.isReadingProbe else { return }
                    let cleaned = word.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                    guard !cleaned.isEmpty else { return }

                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    self.readCount += 1
                    self.heardWordCounts[cleaned, default: 0] += 1

                    // Không tự động gán từ lõi thuộc lá bài KHÁC (tránh nhầm từ bài khác đè nhau)
                    if let otherCore = coreCard, otherCore != activeTargetCard {
                        self.statusIsError = false
                        self.statusMessage = "Lần \(self.readCount)/\(self.targetReadsCount): nghe \"\(cleaned)\" (đang là từ gốc của lá \(self.displaySymbol(for: otherCore)) nên bỏ qua)."
                    } else {
                        if !self.draftWords.contains(cleaned) {
                            self.draftWords.append(cleaned)
                        }
                        self.statusIsError = false
                        self.statusMessage = "Lần \(self.readCount)/\(self.targetReadsCount): Server1 nghe \"\(cleaned)\" ✅"
                    }

                    if self.readCount >= self.targetReadsCount {
                        UINotificationFeedbackGenerator().notificationOccurred(.success)
                        self.stopProbeAndTest()
                        self.statusIsError = false
                        self.statusMessage = "🎉 Đã đọc đủ \(self.targetReadsCount)/\(self.targetReadsCount) lần cho lá \(targetSym)! Bấm 'LƯU LÊN SERVER1' ngay bên dưới."
                    }
                },
                onStatusChange: { _, level, _, _, _ in
                    self.probeLevel = level
                },
                onError: { reason in
                    self.stopProbeAndTest()
                    self.statusIsError = true
                    self.statusMessage = "⚠️ \(reason)"
                }
            )
        }
    }

    private func toggleQuickVerify() {
        if isTestingAfterSave {
            stopProbeAndTest()
            return
        }
        stopProbeAndTest()
        let auth = AppAuthManager.shared
        guard auth.isAuthenticated, let token = auth.authToken, !token.isEmpty else {
            statusIsError = true
            statusMessage = "⚠️ Cần đăng nhập Server1 để test trực tiếp."
            return
        }
        aiService.requestMicrophonePermission { granted in
            guard granted else { return }
            let targetRoom = auth.currentUserId ?? auth.currentUsername ?? "viewer"
            self.isTestingAfterSave = true
            self.statusIsError = false
            self.statusMessage = "🧪 Đang nghe thử trên Server1 — hãy đọc nhanh lá bạn vừa lưu!"

            self.remoteVoice.startProbeStreaming(
                serverURL: auth.serverURL,
                token: token,
                roomId: targetRoom,
                sensitivity: self.currentSensitivityString(),
                onProbeWord: { word, matchedCard, _, _, _ in
                    guard self.isTestingAfterSave else { return }
                    let entry: String
                    if let mc = matchedCard {
                        entry = "\"\(word)\" ➔ \(self.displaySymbol(for: mc)) ✅"
                    } else {
                        entry = "\"\(word)\" (chưa gán)"
                    }
                    self.testFeed.append(entry)
                    if self.testFeed.count > 24 {
                        self.testFeed.removeFirst(self.testFeed.count - 24)
                    }
                },
                onStatusChange: { _, level, _, _, _ in
                    self.probeLevel = level
                },
                onError: { reason in
                    self.stopProbeAndTest()
                    self.statusIsError = true
                    self.statusMessage = "⚠️ \(reason)"
                }
            )
        }
    }

    private func saveDraftAliasesToServer() {
        stopProbeAndTest()
        let targetCard = selectedCardValue
        let wordsToSave = draftWords
        remoteVoice.saveServerAliases(cardValue: targetCard, words: wordsToSave) { ok, msg in
            self.statusIsError = !ok
            self.statusMessage = msg
            if ok {
                UINotificationFeedbackGenerator().notificationOccurred(.success)
                self.aiService.applySyncedServerAliases(self.remoteVoice.serverAliases)
                self.loadDraftForSelectedCard()
            }
        }
    }

    private func clearSelectedCardAliasesOnServer() {
        stopProbeAndTest()
        remoteVoice.deleteServerAliases(cardValue: selectedCardValue) { ok, msg in
            self.statusIsError = !ok
            self.statusMessage = msg
            if ok {
                self.draftWords = []
                self.heardWordCounts.removeAll()
                self.readCount = 0
                self.aiService.applySyncedServerAliases(self.remoteVoice.serverAliases)
            }
        }
    }

    private func clearAllAliasesOnServer() {
        stopProbeAndTest()
        remoteVoice.deleteServerAliases(cardValue: nil) { ok, msg in
            self.statusIsError = !ok
            self.statusMessage = msg
            if ok {
                self.draftWords = []
                self.heardWordCounts.removeAll()
                self.readCount = 0
                self.aiService.applySyncedServerAliases(self.remoteVoice.serverAliases)
            }
        }
    }
}
