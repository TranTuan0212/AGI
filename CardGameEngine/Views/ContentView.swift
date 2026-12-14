import SwiftUI

public struct ContentView: View {
    @StateObject private var viewModel = GameViewModel()
    @ObservedObject private var licenseService = LicenseService.shared
    @ObservedObject private var socketService = LiveRemoteSocketService.shared
    @ObservedObject private var remoteVoice = RemoteVoiceStreamService.shared
    @State private var isShowingSettings = false
    @State private var isShowingHomophoneTrainer = false
    @AppStorage("server1_player_scale") private var playerScale: Double = 1.0

    public init() {}

    private var isServerConnected: Bool {
        viewModel.isOnlineRemoteConnected || socketService.isConnected
    }

    public var body: some View {
        NavigationView {
            VStack(spacing: 0) {
                // 1. Compact Header: Trò chơi + Zoom tụ + Số tụ + Thanh 3 chế độ đồng nhất
                VStack(spacing: 6) {
                    HStack(spacing: 6) {
                        // Chọn trò chơi
                        Menu {
                            ForEach(GameType.allCases) { type in
                                Button(action: {
                                    viewModel.gameType = type
                                }) {
                                    HStack {
                                        Text(type.rawValue)
                                        if viewModel.gameType == type {
                                            Image(systemName: "checkmark")
                                        }
                                    }
                                }
                            }
                        } label: {
                            HStack(spacing: 5) {
                                Image(systemName: "suit.spade.fill")
                                    .font(.system(size: 12, weight: .bold))
                                    .foregroundColor(.blue)
                                Text(viewModel.gameType.shortName)
                                    .font(.system(size: 13, weight: .bold))
                                    .foregroundColor(.primary)
                                    .lineLimit(1)
                                Image(systemName: "chevron.up.chevron.down")
                                    .font(.system(size: 9.5, weight: .semibold))
                                    .foregroundColor(.secondary)
                            }
                            .padding(.horizontal, 8)
                            .padding(.vertical, 6)
                            .background(Color(.secondarySystemBackground))
                            .cornerRadius(8)
                        }

                        // Thanh kéo to/nhỏ các tụ bài
                        HStack(spacing: 3) {
                            Slider(value: $playerScale, in: 0.55...1.25, step: 0.05)
                                .tint(.blue)
                                .frame(maxWidth: .infinity)
                            Text("\(Int(round(playerScale * 100)))%")
                                .font(.system(size: 10, weight: .bold, design: .monospaced))
                                .foregroundColor(.blue)
                                .frame(width: 32, alignment: .trailing)
                        }

                        // Tăng/giảm số tụ
                        HStack(spacing: 3) {
                            Button(action: {
                                if viewModel.numberOfPlayers > viewModel.gameType.minPlayers {
                                    viewModel.numberOfPlayers -= 1
                                }
                            }) {
                                Image(systemName: "minus")
                                    .font(.system(size: 11, weight: .bold))
                                    .foregroundColor(viewModel.numberOfPlayers > viewModel.gameType.minPlayers ? .blue : .gray)
                                    .frame(width: 24, height: 24)
                                    .background(Color(.systemBackground))
                                    .cornerRadius(6)
                            }
                            .disabled(viewModel.numberOfPlayers <= viewModel.gameType.minPlayers)

                            Text("\(viewModel.numberOfPlayers) Tụ")
                                .font(.system(size: 11.5, weight: .bold))
                                .foregroundColor(.blue)
                                .frame(minWidth: 38)

                            Button(action: {
                                if viewModel.numberOfPlayers < viewModel.gameType.maxPlayers {
                                    viewModel.numberOfPlayers += 1
                                }
                            }) {
                                Image(systemName: "plus")
                                    .font(.system(size: 11, weight: .bold))
                                    .foregroundColor(viewModel.numberOfPlayers < viewModel.gameType.maxPlayers ? .blue : .gray)
                                    .frame(width: 24, height: 24)
                                    .background(Color(.systemBackground))
                                    .cornerRadius(6)
                            }
                            .disabled(viewModel.numberOfPlayers >= viewModel.gameType.maxPlayers)
                        }
                        .padding(3)
                        .background(Color(.secondarySystemBackground))
                        .cornerRadius(8)
                    }

                    // Hàng 2: Chuyển nhanh 3 chế độ đồng nhất (Bàn phím | Giọng nói | Nhận từ xa) + Chia Tuần Tự/Thủ công
                    HStack(spacing: 6) {
                        Picker("Chế độ hiển thị", selection: Binding(
                            get: { viewModel.activeInputViewMode },
                            set: { viewModel.activeInputViewMode = $0 }
                        )) {
                            ForEach(AppInputViewMode.allCases) { mode in
                                Text(mode.shortTitle).tag(mode)
                            }
                        }
                        .pickerStyle(SegmentedPickerStyle())

                        Button(action: {
                            viewModel.inputMode = (viewModel.inputMode == .roundRobin) ? .manual : .roundRobin
                        }) {
                            HStack(spacing: 3) {
                                Image(systemName: viewModel.inputMode == .roundRobin ? "arrow.triangle.2.circlepath" : "hand.tap.fill")
                                    .font(.system(size: 10, weight: .bold))
                                Text(viewModel.inputMode == .roundRobin ? "Tuần tự" : "Từng tụ")
                                    .font(.system(size: 10.5, weight: .bold))
                                    .lineLimit(1)
                            }
                            .foregroundColor(.blue)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 6.5)
                            .background(Color.blue.opacity(0.11))
                            .cornerRadius(8)
                        }
                        .buttonStyle(PlainButtonStyle())
                    }

                    // Cảnh báo nổi nếu vô tình đang bật "Chỉ Làm Mic" để không bao giờ bị nhầm sao App không nạp bài
                    if viewModel.useServerVoiceAI && remoteVoice.isMicOnlyMode {
                        HStack(spacing: 6) {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .font(.system(size: 11, weight: .bold))
                            Text("Đang bật 'Chỉ Làm Mic' — máy này chỉ gửi lên Server1, không tự nạp bài.")
                                .font(.system(size: 10.5, weight: .bold))
                                .lineLimit(2)
                            Spacer(minLength: 4)
                            Button("Tắt") {
                                remoteVoice.isMicOnlyMode = false
                            }
                            .font(.system(size: 10.5, weight: .black))
                            .foregroundColor(.white)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background(Color.red)
                            .cornerRadius(6)
                            .buttonStyle(PlainButtonStyle())
                        }
                        .foregroundColor(.orange)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 5)
                        .background(Color.orange.opacity(0.14))
                        .overlay(
                            RoundedRectangle(cornerRadius: 8)
                                .stroke(Color.orange.opacity(0.45), lineWidth: 1)
                        )
                        .cornerRadius(8)
                    }
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(Color(.systemBackground))
                .shadow(color: Color.black.opacity(0.04), radius: 2, x: 0, y: 1)

                // 2. UPPER: Bảng các tụ bài
                ScrollView {
                    PlayerCardsView(viewModel: viewModel, scale: CGFloat(playerScale))
                        .padding(.horizontal)
                        .padding(.vertical, max(4, 8 * CGFloat(playerScale)))
                }

                Divider()

                // 3. LOWER: Khu điều khiển đồng nhất cho cả 3 chế độ
                VStack(spacing: 6) {
                    switch viewModel.activeInputViewMode {
                    case .keyboard:
                        if licenseService.isVoiceUnlocked, let banner = viewModel.voiceBannerText {
                            UnifiedVoiceStatusBanner(
                                text: banner,
                                isRecording: viewModel.voiceService.isRecording,
                                clarity: viewModel.voiceService.clarityStatus
                            )
                        }

                        if licenseService.isVoiceUnlocked {
                            UnifiedVoiceControlBar(
                                viewModel: viewModel,
                                remoteVoice: remoteVoice,
                                onOpenHomophoneTrainer: { isShowingHomophoneTrainer = true }
                            )
                        }

                        UnifiedActionRow(
                            viewModel: viewModel,
                            voiceService: viewModel.voiceService,
                            showInlineMic: licenseService.isVoiceUnlocked
                        )

                        Deck52GridView(viewModel: viewModel)
                            .padding(.horizontal, 8)
                            .padding(.bottom, 6)
                            .zIndex(10)

                    case .voice:
                        VoiceOnlyControlView(
                            viewModel: viewModel,
                            voiceService: viewModel.voiceService,
                            remoteVoice: remoteVoice,
                            onOpenHomophoneTrainer: { isShowingHomophoneTrainer = true }
                        )

                    case .remote:
                        OnlineRemoteControlView(
                            viewModel: viewModel,
                            voiceService: viewModel.voiceService,
                            socketService: socketService,
                            remoteVoice: remoteVoice,
                            showVoiceControls: licenseService.isVoiceUnlocked,
                            onOpenHomophoneTrainer: { isShowingHomophoneTrainer = true }
                        )
                    }
                }
                .padding(.top, 5)
                .background(Color(.systemBackground))
                .shadow(color: Color.black.opacity(0.06), radius: 3, x: 0, y: -2)
                .zIndex(10)
            }
            .navigationTitle("GiaLapSoBai")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button(action: {
                        viewModel.reconnectServerSync()
                    }) {
                        HStack(spacing: 5) {
                            Circle()
                                .fill(isServerConnected ? Color.green : Color.orange)
                                .frame(width: 8, height: 8)
                            Text(isServerConnected
                                 ? "Server1 • \(AppAuthManager.shared.currentUsername ?? "OK")"
                                 : "Đang nối Server1...")
                                .font(.system(size: 11, weight: .bold))
                                .lineLimit(1)
                        }
                        .foregroundColor(isServerConnected ? .green : .orange)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(isServerConnected ? Color.green.opacity(0.13) : Color.orange.opacity(0.13))
                        .cornerRadius(11)
                    }
                }
                ToolbarItem(placement: .navigationBarTrailing) {
                    HStack(spacing: 12) {
                        if licenseService.isVoiceUnlocked {
                            Button(action: { isShowingHomophoneTrainer = true }) {
                                Image(systemName: "text.bubble.fill")
                                    .imageScale(.medium)
                                    .foregroundColor(.blue)
                            }
                        }
                        Button(action: { isShowingSettings = true }) {
                            Image(systemName: "gearshape.fill")
                                .imageScale(.medium)
                        }
                    }
                }
            }
            .sheet(isPresented: $viewModel.isShowResultModal, onDismiss: {
                // Đóng bảng kết quả GIỮ NGUYÊN bài & kết quả trên Web; chỉ khi bấm Làm mới / VÁN MỚI trên điện thoại mới xóa
                VoiceFeedbackAudioService.shared.stopSpeakingIfNeeded()
            }) {
                ResultModalView(viewModel: viewModel)
            }
            .sheet(isPresented: $viewModel.isShowingHistory) {
                HistoryView(viewModel: viewModel)
            }
            .sheet(isPresented: $isShowingSettings) {
                SettingsView(viewModel: viewModel)
            }
            .sheet(isPresented: $isShowingHomophoneTrainer) {
                PersonalVoiceTrainingView(viewModel: viewModel)
            }
            .sheet(isPresented: $viewModel.showVoiceLicenseModal) {
                VoiceLicenseModalView()
            }
        }
        .navigationViewStyle(StackNavigationViewStyle())
        .defersSystemGestures(on: viewModel.isRankOnlyActive ? [.bottom, .leading, .trailing] : Edge.Set())
    }
}

// MARK: - Unified Voice Status Banner (Dùng chung cho mọi chế độ)
private struct UnifiedVoiceStatusBanner: View {
    let text: String
    let isRecording: Bool
    let clarity: String

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: isRecording ? "waveform" : "checkmark.circle.fill")
                .font(.system(size: 11.5, weight: .bold))
            Text(text)
                .font(.system(size: 11.5, weight: .bold))
                .lineLimit(1)
            if isRecording && !clarity.isEmpty {
                Text("• \(clarity)")
                    .font(.system(size: 10.5, weight: .semibold))
                    .opacity(0.92)
                    .lineLimit(1)
            }
        }
        .foregroundColor(.white)
        .padding(.horizontal, 11)
        .padding(.vertical, 5)
        .background(isRecording ? Color.red : Color.blue)
        .cornerRadius(11)
        .padding(.horizontal, 10)
        .animation(.easeInOut(duration: 0.15), value: isRecording)
    }
}

// MARK: - Unified 1-Row Voice & Sync Control Bar (Đồng nhất 100% ở cả 3 chế độ)
private struct UnifiedVoiceControlBar: View {
    @ObservedObject var viewModel: GameViewModel
    @ObservedObject var remoteVoice: RemoteVoiceStreamService
    let onOpenHomophoneTrainer: () -> Void

    private var feedbackIcon: String {
        switch viewModel.voiceFeedbackMode {
        case .ting: return "bell.fill"
        case .speakCard: return "speaker.wave.2.fill"
        case .off: return "speaker.slash.fill"
        }
    }

    private var feedbackShort: String {
        switch viewModel.voiceFeedbackMode {
        case .ting: return "Ting"
        case .speakCard: return "Đọc bài"
        case .off: return "Im lặng"
        }
    }

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                // 1. Chọn lõi AI: Server1 <-> Offline
                Button(action: {
                    viewModel.useServerVoiceAI.toggle()
                }) {
                    HStack(spacing: 4) {
                        Image(systemName: viewModel.useServerVoiceAI ? "cloud.fill" : "iphone")
                            .font(.system(size: 10.5, weight: .bold))
                        Text(viewModel.useServerVoiceAI ? "Server1 AI" : "Offline iPhone")
                            .font(.system(size: 10.5, weight: .bold))
                    }
                    .foregroundColor(.white)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 5.5)
                    .background(viewModel.useServerVoiceAI ? Color.blue : Color.gray)
                    .cornerRadius(9)
                }
                .buttonStyle(PlainButtonStyle())

                // 2. Chế độ chống ồn tương ứng
                if viewModel.useServerVoiceAI {
                    ForEach(ServerVoiceDenoiseMode.allCases) { mode in
                        Button(action: {
                            remoteVoice.denoiseMode = mode
                        }) {
                            Text(mode.shortTitle)
                                .font(.system(size: 10.5, weight: .bold))
                                .foregroundColor(remoteVoice.denoiseMode == mode ? .white : .secondary)
                                .padding(.horizontal, 8.5)
                                .padding(.vertical, 5.5)
                                .background(remoteVoice.denoiseMode == mode ? Color.purple : Color(.secondarySystemBackground))
                                .cornerRadius(9)
                        }
                        .buttonStyle(PlainButtonStyle())
                    }

                    if remoteVoice.denoiseMode != .discordServer {
                        Button(action: {
                            viewModel.openAppleMicrophoneModesUI(autoStartMicIfNeeded: true)
                        }) {
                            HStack(spacing: 3) {
                                Image(systemName: remoteVoice.isAppleVoiceIsolationActive ? "checkmark.seal.fill" : "slider.horizontal.3")
                                    .font(.system(size: 10, weight: .bold))
                                Text(remoteVoice.isAppleVoiceIsolationActive ? "Tách giọng ✓" : "Tách giọng iOS")
                                    .font(.system(size: 10.5, weight: .bold))
                            }
                            .foregroundColor(remoteVoice.isAppleVoiceIsolationActive ? .green : .orange)
                            .padding(.horizontal, 8.5)
                            .padding(.vertical, 5.5)
                            .background(remoteVoice.isAppleVoiceIsolationActive ? Color.green.opacity(0.14) : Color.orange.opacity(0.14))
                            .cornerRadius(9)
                        }
                        .buttonStyle(PlainButtonStyle())
                    }

                    // Vai trò máy: Nhập bài (mặc định) <-> Chỉ làm Mic (máy 2)
                    Button(action: {
                        remoteVoice.isMicOnlyMode.toggle()
                    }) {
                        HStack(spacing: 3) {
                            Image(systemName: remoteVoice.isMicOnlyMode ? "mic.circle.fill" : "iphone")
                                .font(.system(size: 10, weight: .bold))
                            Text(remoteVoice.isMicOnlyMode ? "Chỉ làm Mic" : "Vừa Mic vừa Nhập")
                                .font(.system(size: 10.5, weight: .bold))
                        }
                        .foregroundColor(remoteVoice.isMicOnlyMode ? .white : .teal)
                        .padding(.horizontal, 8.5)
                        .padding(.vertical, 5.5)
                        .background(remoteVoice.isMicOnlyMode ? Color.orange : Color.teal.opacity(0.13))
                        .cornerRadius(9)
                    }
                    .buttonStyle(PlainButtonStyle())
                } else {
                    if viewModel.personalVoiceAI.isInstantModelReady {
                        Button(action: {
                            viewModel.personalVoiceAI.isInstantZeroLatencyEnabled.toggle()
                        }) {
                            HStack(spacing: 3) {
                                Image(systemName: viewModel.personalVoiceAI.isInstantZeroLatencyEnabled ? "bolt.fill" : "waveform")
                                    .font(.system(size: 10, weight: .bold))
                                Text(viewModel.personalVoiceAI.isInstantZeroLatencyEnabled ? "AI 0s+6000h" : "6000h Thuần")
                                    .font(.system(size: 10.5, weight: .bold))
                            }
                            .foregroundColor(viewModel.personalVoiceAI.isInstantZeroLatencyEnabled ? .white : .secondary)
                            .padding(.horizontal, 8.5)
                            .padding(.vertical, 5.5)
                            .background(viewModel.personalVoiceAI.isInstantZeroLatencyEnabled ? Color.orange : Color(.secondarySystemBackground))
                            .cornerRadius(9)
                        }
                        .buttonStyle(PlainButtonStyle())
                    }

                    Button(action: {
                        viewModel.personalVoiceAI.useAppleVoiceProcessing.toggle()
                    }) {
                        HStack(spacing: 3) {
                            Image(systemName: viewModel.personalVoiceAI.useAppleVoiceProcessing ? "waveform.circle.fill" : "mic.fill")
                                .font(.system(size: 10, weight: .bold))
                            Text(viewModel.personalVoiceAI.useAppleVoiceProcessing ? "Mic Apple" : "Đặt bàn")
                                .font(.system(size: 10.5, weight: .bold))
                        }
                        .foregroundColor(viewModel.personalVoiceAI.useAppleVoiceProcessing ? .white : .secondary)
                        .padding(.horizontal, 8.5)
                        .padding(.vertical, 5.5)
                        .background(viewModel.personalVoiceAI.useAppleVoiceProcessing ? Color.purple : Color(.secondarySystemBackground))
                        .cornerRadius(9)
                    }
                    .buttonStyle(PlainButtonStyle())
                }

                // 3. Nút học 10 lần từ đồng âm lên Server1
                Button(action: onOpenHomophoneTrainer) {
                    HStack(spacing: 3) {
                        Image(systemName: "text.bubble.fill")
                            .font(.system(size: 10, weight: .bold))
                        let aliasTotal = remoteVoice.totalServerAliasWordsCount
                        Text(aliasTotal > 0 ? "Đồng âm (+\(aliasTotal))" : "Từ đồng âm")
                            .font(.system(size: 10.5, weight: .bold))
                    }
                    .foregroundColor(.indigo)
                    .padding(.horizontal, 8.5)
                    .padding(.vertical, 5.5)
                    .background(Color.indigo.opacity(0.13))
                    .cornerRadius(9)
                }
                .buttonStyle(PlainButtonStyle())

                // 4. Xoay nhanh âm phản hồi 1 chạm (Ting -> Đọc bài -> Im lặng)
                Button(action: {
                    viewModel.cycleVoiceFeedbackMode()
                }) {
                    HStack(spacing: 3) {
                        Image(systemName: feedbackIcon)
                            .font(.system(size: 10, weight: .bold))
                        Text(feedbackShort)
                            .font(.system(size: 10.5, weight: .bold))
                    }
                    .foregroundColor(viewModel.voiceFeedbackMode == .off ? .secondary : .primary)
                    .padding(.horizontal, 8.5)
                    .padding(.vertical, 5.5)
                    .background(Color(.secondarySystemBackground))
                    .cornerRadius(9)
                }
                .buttonStyle(PlainButtonStyle())
            }
            .padding(.horizontal, 10)
        }
    }
}

// MARK: - Unified Bottom Action Row (100% đồng nhất chiều cao 46pt, bo góc 11pt, thứ tự nút ở cả 3 chế độ)
private struct UnifiedActionRow: View {
    @ObservedObject var viewModel: GameViewModel
    @ObservedObject var voiceService: SpeechRecognitionService
    let showInlineMic: Bool

    var body: some View {
        HStack(spacing: 6) {
            // 1. Hoàn tác
            Button(action: { viewModel.undoLastAction() }) {
                VStack(spacing: 2) {
                    Image(systemName: "arrow.uturn.backward")
                        .font(.system(size: 13.5, weight: .bold))
                    Text("Hoàn tác")
                        .font(.system(size: 10, weight: .semibold))
                }
                .foregroundColor(.primary)
                .frame(minWidth: 52, maxWidth: showInlineMic ? 60 : 88, minHeight: 46)
                .background(Color(.secondarySystemBackground))
                .cornerRadius(11)
            }
            .buttonStyle(PlainButtonStyle())

            // 2. Nút Mic (hiện cố định ở chế độ Bàn phím & Nhận từ xa)
            if showInlineMic {
                Button(action: { viewModel.toggleVoiceRecognition() }) {
                    VStack(spacing: 2) {
                        Image(systemName: voiceService.isRecording ? "stop.circle.fill" : "mic.fill")
                            .font(.system(size: 16, weight: .bold))
                        Text(voiceService.isRecording ? "DỪNG LẠI" : "NÓI BÀI")
                            .font(.system(size: 10, weight: .black))
                    }
                    .foregroundColor(.white)
                    .frame(minWidth: 68, maxWidth: 82, minHeight: 46)
                    .background(
                        voiceService.isRecording
                        ? LinearGradient(colors: [Color.red, Color.orange], startPoint: .topLeading, endPoint: .bottomTrailing)
                        : LinearGradient(colors: [Color.blue, Color.purple], startPoint: .topLeading, endPoint: .bottomTrailing)
                    )
                    .cornerRadius(11)
                    .shadow(color: (voiceService.isRecording ? Color.red : Color.blue).opacity(0.32), radius: 3, y: 1.5)
                    .animation(.easeInOut(duration: 0.15), value: voiceService.isRecording)
                }
                .buttonStyle(PlainButtonStyle())
            }

            // 3. Nút chính ở giữa: KHÔNG THẤY / VÁN MỚI
            if viewModel.hasCalculatedResults {
                Button(action: { viewModel.startNewRound() }) {
                    HStack(spacing: 6) {
                        Image(systemName: "arrow.clockwise.circle.fill")
                            .font(.system(size: 17, weight: .black))
                        Text("VÁN MỚI")
                            .font(.system(size: 14, weight: .black))
                    }
                    .foregroundColor(.white)
                    .frame(maxWidth: .infinity, minHeight: 46)
                    .background(
                        LinearGradient(colors: [Color.green, Color.teal], startPoint: .leading, endPoint: .trailing)
                    )
                    .cornerRadius(11)
                    .shadow(color: Color.green.opacity(0.32), radius: 3, y: 1.5)
                }
                .buttonStyle(PlainButtonStyle())
            } else {
                Button(action: { viewModel.onHiddenCardTapped() }) {
                    HStack(spacing: 6) {
                        Image(systemName: "questionmark.circle.fill")
                            .font(.system(size: 17, weight: .black))
                        Text("KHÔNG THẤY")
                            .font(.system(size: 14, weight: .black))
                    }
                    .foregroundColor(.white)
                    .frame(maxWidth: .infinity, minHeight: 46)
                    .background(
                        LinearGradient(colors: [Color.orange, Color.red], startPoint: .leading, endPoint: .trailing)
                    )
                    .cornerRadius(11)
                    .shadow(color: Color.orange.opacity(0.32), radius: 3, y: 1.5)
                }
                .buttonStyle(PlainButtonStyle())
            }

            // 4. Làm mới
            Button(action: { viewModel.resetTable() }) {
                VStack(spacing: 2) {
                    Image(systemName: "trash")
                        .font(.system(size: 13.5, weight: .bold))
                    Text("Làm mới")
                        .font(.system(size: 10, weight: .semibold))
                }
                .foregroundColor(.red)
                .frame(minWidth: 52, maxWidth: showInlineMic ? 60 : 88, minHeight: 46)
                .background(Color.red.opacity(0.11))
                .cornerRadius(11)
            }
            .buttonStyle(PlainButtonStyle())
        }
        .padding(.horizontal, 8)
    }
}

// MARK: - Voice Only Control View (Chế độ Giọng nói gọn gàng, dùng chung thanh điều khiển & hàng nút đáy)
struct VoiceOnlyControlView: View {
    @ObservedObject var viewModel: GameViewModel
    @ObservedObject var voiceService: SpeechRecognitionService
    @ObservedObject var remoteVoice: RemoteVoiceStreamService
    let onOpenHomophoneTrainer: () -> Void

    var body: some View {
        VStack(spacing: 8) {
            if let banner = viewModel.voiceBannerText {
                UnifiedVoiceStatusBanner(
                    text: banner,
                    isRecording: voiceService.isRecording,
                    clarity: voiceService.clarityStatus
                )
            } else {
                Text(voiceService.isRecording ? "🎙️ Đang nghe... Hãy đọc tên các lá bài" : "Chạm mic để bắt đầu đọc bài qua Server1")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundColor(.secondary)
            }

            // Nút Micro Tròn To Bản ở giữa
            HStack(spacing: 14) {
                VStack(alignment: .trailing, spacing: 3) {
                    Text(voiceService.currentInputDeviceName)
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundColor(.secondary)
                        .lineLimit(1)
                    Text(viewModel.useServerVoiceAI ? remoteVoice.activeDenoiserDisplayName : "AI Offline")
                        .font(.system(size: 10.5, weight: .bold))
                        .foregroundColor(.purple)
                        .lineLimit(1)
                }
                .frame(maxWidth: .infinity, alignment: .trailing)

                Button(action: { viewModel.toggleVoiceRecognition() }) {
                    VStack(spacing: 3) {
                        Image(systemName: voiceService.isRecording ? "stop.circle.fill" : "mic.fill")
                            .font(.system(size: 30, weight: .bold))
                            .foregroundColor(.white)
                        Text(voiceService.isRecording ? "DỪNG LẠI" : "NÓI BÀI")
                            .font(.system(size: 10.5, weight: .black))
                            .foregroundColor(.white)
                    }
                    .frame(width: 78, height: 78)
                    .background(
                        Circle().fill(
                            voiceService.isRecording
                            ? LinearGradient(colors: [Color.red, Color.orange], startPoint: .topLeading, endPoint: .bottomTrailing)
                            : LinearGradient(colors: [Color.blue, Color.purple], startPoint: .topLeading, endPoint: .bottomTrailing)
                        )
                    )
                    .overlay(Circle().stroke(Color.white.opacity(0.4), lineWidth: 2.5))
                    .shadow(color: (voiceService.isRecording ? Color.red : Color.blue).opacity(0.38), radius: voiceService.isRecording ? 9 : 4, y: 3)
                    .animation(.easeInOut(duration: 0.15), value: voiceService.isRecording)
                }
                .buttonStyle(PlainButtonStyle())

                VStack(alignment: .leading, spacing: 3) {
                    Text(voiceService.isRecording ? voiceService.clarityStatus : "⚪ Sẵn sàng")
                        .font(.system(size: 10.5, weight: .bold))
                        .foregroundColor(voiceService.isRecording ? .green : .secondary)
                        .lineLimit(1)
                    Text("Top 3 ➔ Web")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundColor(.blue)
                        .lineLimit(1)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.horizontal, 10)

            UnifiedVoiceControlBar(
                viewModel: viewModel,
                remoteVoice: remoteVoice,
                onOpenHomophoneTrainer: onOpenHomophoneTrainer
            )

            UnifiedActionRow(
                viewModel: viewModel,
                voiceService: voiceService,
                showInlineMic: false
            )
            .padding(.bottom, 6)
        }
    }
}

// MARK: - Online Remote Control View (Chế độ Nhận từ xa đồng nhất nút Mic & thanh điều khiển)
struct OnlineRemoteControlView: View {
    @ObservedObject var viewModel: GameViewModel
    @ObservedObject var voiceService: SpeechRecognitionService
    @ObservedObject var socketService: LiveRemoteSocketService
    @ObservedObject var remoteVoice: RemoteVoiceStreamService
    let showVoiceControls: Bool
    let onOpenHomophoneTrainer: () -> Void

    private var isConnected: Bool {
        viewModel.isOnlineRemoteConnected || socketService.isConnected
    }

    var body: some View {
        VStack(spacing: 8) {
            // Trạng thái phòng đang nhận số từ Server1
            HStack(spacing: 8) {
                Circle()
                    .fill(isConnected ? Color.green : Color.orange)
                    .frame(width: 9, height: 9)
                Text(isConnected
                     ? "Đang nhận số phòng [\(AppAuthManager.shared.currentUsername ?? "User")] ➔ Tự tính KQ & đẩy Top 3"
                     : socketService.connectionStatus)
                    .font(.system(size: 11.5, weight: .bold))
                    .foregroundColor(isConnected ? .green : .orange)
                    .lineLimit(1)
                Spacer()
                if !isConnected {
                    Button("Nối lại") {
                        viewModel.reconnectServerSync()
                    }
                    .font(.system(size: 10.5, weight: .bold))
                    .foregroundColor(.white)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(Color.orange)
                    .cornerRadius(7)
                    .buttonStyle(PlainButtonStyle())
                }
            }
            .padding(.horizontal, 12)

            if showVoiceControls, let banner = viewModel.voiceBannerText {
                UnifiedVoiceStatusBanner(
                    text: banner,
                    isRecording: voiceService.isRecording,
                    clarity: voiceService.clarityStatus
                )
            }

            if showVoiceControls {
                UnifiedVoiceControlBar(
                    viewModel: viewModel,
                    remoteVoice: remoteVoice,
                    onOpenHomophoneTrainer: onOpenHomophoneTrainer
                )
            }

            UnifiedActionRow(
                viewModel: viewModel,
                voiceService: voiceService,
                showInlineMic: showVoiceControls
            )
            .padding(.bottom, 6)
        }
    }
}
