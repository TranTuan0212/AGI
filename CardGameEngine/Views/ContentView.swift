import SwiftUI

public struct ContentView: View {
    @StateObject private var viewModel = GameViewModel()
    @ObservedObject private var licenseService = LicenseService.shared
    @State private var isShowingSettings = false
    @AppStorage("server1_player_scale") private var playerScale: Double = 1.0
    
    public init() {}
    
    public var body: some View {
        NavigationView {
            VStack(spacing: 0) {
                // 1. Compact Header (Game Selector & Player Count Controls)
                VStack(spacing: 8) {
                    HStack(spacing: 8) {
                        // Game Selector Menu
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
                            HStack(spacing: 6) {
                                Image(systemName: "suit.spade.fill")
                                    .font(.system(size: 13, weight: .bold))
                                    .foregroundColor(.blue)
                                
                                Text(viewModel.gameType.shortName)
                                    .font(.system(size: 14, weight: .bold))
                                    .foregroundColor(.primary)
                                    .lineLimit(1)
                                
                                Image(systemName: "chevron.up.chevron.down")
                                    .font(.system(size: 10, weight: .semibold))
                                    .foregroundColor(.secondary)
                            }
                            .padding(.horizontal, 8)
                            .padding(.vertical, 7)
                            .background(Color(.secondarySystemBackground))
                            .cornerRadius(8)
                        }
                        
                        // Thanh kéo to/nhỏ các Tụ & lá bài ở giữa
                        HStack(spacing: 4) {
                            Slider(value: $playerScale, in: 0.55...1.25, step: 0.05)
                                .tint(.blue)
                                .frame(maxWidth: .infinity)
                            Text("\(Int(round(playerScale * 100)))%")
                                .font(.system(size: 10, weight: .bold, design: .monospaced))
                                .foregroundColor(.blue)
                                .frame(width: 32, alignment: .trailing)
                        }
                        .padding(.horizontal, 2)
                        
                        // Custom Responsive Stepper
                        HStack(spacing: 4) {
                            Button(action: {
                                if viewModel.numberOfPlayers > viewModel.gameType.minPlayers {
                                    viewModel.numberOfPlayers -= 1
                                }
                            }) {
                                Image(systemName: "minus")
                                    .font(.system(size: 11, weight: .bold))
                                    .foregroundColor(viewModel.numberOfPlayers > viewModel.gameType.minPlayers ? .blue : .gray)
                                    .frame(width: 26, height: 26)
                                    .background(Color(.systemBackground))
                                    .cornerRadius(6)
                            }
                            .disabled(viewModel.numberOfPlayers <= viewModel.gameType.minPlayers)
                            
                            Text("\(viewModel.numberOfPlayers) Tụ")
                                .font(.system(size: 12, weight: .bold))
                                .foregroundColor(.blue)
                                .frame(minWidth: 42)
                            
                            Button(action: {
                                if viewModel.numberOfPlayers < viewModel.gameType.maxPlayers {
                                    viewModel.numberOfPlayers += 1
                                }
                            }) {
                                Image(systemName: "plus")
                                    .font(.system(size: 11, weight: .bold))
                                    .foregroundColor(viewModel.numberOfPlayers < viewModel.gameType.maxPlayers ? .blue : .gray)
                                    .frame(width: 26, height: 26)
                                    .background(Color(.systemBackground))
                                    .cornerRadius(6)
                            }
                            .disabled(viewModel.numberOfPlayers >= viewModel.gameType.maxPlayers)
                        }
                        .padding(3)
                        .background(Color(.secondarySystemBackground))
                        .cornerRadius(8)
                    }
                    
                    // Segmented Input Mode Picker (Short titles to prevent clipping on small iPhones)
                    Picker("Chế độ", selection: $viewModel.inputMode) {
                        ForEach(InputMode.allCases) { mode in
                            Text(mode.shortTitle).tag(mode)
                        }
                    }
                    .pickerStyle(SegmentedPickerStyle())
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .background(Color(.systemBackground))
                .shadow(color: Color.black.opacity(0.04), radius: 2, x: 0, y: 1)
                
                // 2. UPPER: Player Mats Area (Nhóm ở trên)
                ScrollView {
                    PlayerCardsView(viewModel: viewModel, scale: CGFloat(playerScale))
                        .padding(.horizontal)
                        .padding(.vertical, max(4, 8 * CGFloat(playerScale)))
                }
                
                Divider()
                
                // 3. LOWER: Pinned 52-Card Deck & Actions (Nhập ở dưới)
                if viewModel.isOnlineRemoteMode {
                    // Khi BẬT "Nhập Online": Ẩn toàn bộ bàn phím, chỉ hiện thanh trạng thái gọn nhẹ
                    OnlineRemoteControlView(viewModel: viewModel)
                        .background(Color(.systemBackground))
                        .shadow(color: Color.black.opacity(0.06), radius: 3, x: 0, y: -2)
                } else {
                    VStack(spacing: 6) {
                        if licenseService.isVoiceUnlocked && viewModel.isVoiceMode {
                            VoiceOnlyControlView(viewModel: viewModel, voiceService: viewModel.voiceService)
                        } else {
                            // Voice Banner Notification + Nút chuyển nhanh AI 0s / Khóa giọng ngay khi đang bật mic (không phải ẩn bàn phím!)
                            if licenseService.isVoiceUnlocked, let banner = viewModel.voiceBannerText {
                                VStack(spacing: 4) {
                                    HStack(spacing: 6) {
                                        Image(systemName: viewModel.voiceService.isRecording ? "waveform" : "mic.fill")
                                            .font(.system(size: 11, weight: .bold))
                                        Text(banner)
                                            .font(.system(size: 11, weight: .semibold))
                                            .lineLimit(1)
                                    }
                                    .foregroundColor(.white)
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 4)
                                    .background(viewModel.voiceService.isRecording ? Color.red : Color.blue)
                                    .cornerRadius(12)
                                    .animation(.easeInOut, value: viewModel.voiceService.isRecording)
                                    
                                    if viewModel.voiceService.isRecording {
                                        ScrollView(.horizontal, showsIndicators: false) {
                                            HStack(spacing: 6) {
                                                Button(action: {
                                                    viewModel.useServerVoiceAI.toggle()
                                                }) {
                                                    HStack(spacing: 3) {
                                                        Image(systemName: viewModel.useServerVoiceAI ? "cloud.fill" : "iphone")
                                                            .font(.system(size: 10, weight: .bold))
                                                        Text(viewModel.useServerVoiceAI ? "Server1 AI" : "Offline iPhone")
                                                            .font(.system(size: 10, weight: .bold))
                                                    }
                                                    .foregroundColor(.white)
                                                    .padding(.horizontal, 8)
                                                    .padding(.vertical, 3)
                                                    .background(viewModel.useServerVoiceAI ? Color.blue : Color.gray)
                                                    .cornerRadius(9)
                                                }
                                                .buttonStyle(PlainButtonStyle())

                                                if viewModel.useServerVoiceAI {
                                                    ForEach(ServerVoiceDenoiseMode.allCases) { mode in
                                                        Button(action: {
                                                            viewModel.remoteVoiceStream.denoiseMode = mode
                                                        }) {
                                                            Text(mode.shortTitle)
                                                                .font(.system(size: 10, weight: .bold))
                                                                .foregroundColor(viewModel.remoteVoiceStream.denoiseMode == mode ? .white : .secondary)
                                                                .padding(.horizontal, 8)
                                                                .padding(.vertical, 3)
                                                                .background(viewModel.remoteVoiceStream.denoiseMode == mode ? Color.purple : Color(.secondarySystemBackground))
                                                                .cornerRadius(9)
                                                        }
                                                        .buttonStyle(PlainButtonStyle())
                                                    }
                                                } else if viewModel.personalVoiceAI.isInstantModelReady {
                                                    Button(action: {
                                                        viewModel.personalVoiceAI.isInstantZeroLatencyEnabled.toggle()
                                                    }) {
                                                        HStack(spacing: 3) {
                                                            Image(systemName: viewModel.personalVoiceAI.isInstantZeroLatencyEnabled ? "bolt.fill" : "waveform")
                                                                .font(.system(size: 10, weight: .bold))
                                                            Text(viewModel.personalVoiceAI.isInstantZeroLatencyEnabled ? "AI 0s+6000h" : "6000h Thuần")
                                                                .font(.system(size: 10, weight: .bold))
                                                        }
                                                        .foregroundColor(viewModel.personalVoiceAI.isInstantZeroLatencyEnabled ? .white : .secondary)
                                                        .padding(.horizontal, 8)
                                                        .padding(.vertical, 3)
                                                        .background(viewModel.personalVoiceAI.isInstantZeroLatencyEnabled ? Color.orange : Color(.secondarySystemBackground))
                                                        .cornerRadius(9)
                                                    }
                                                    .buttonStyle(PlainButtonStyle())

                                                    if viewModel.personalVoiceAI.isInstantZeroLatencyEnabled && viewModel.personalVoiceAI.isSpeakerModelReady {
                                                        Button(action: {
                                                            viewModel.personalVoiceAI.isInstantOwnerLockEnabled.toggle()
                                                        }) {
                                                            HStack(spacing: 3) {
                                                                Image(systemName: viewModel.personalVoiceAI.isInstantOwnerLockEnabled ? "lock.fill" : "lock.open.fill")
                                                                    .font(.system(size: 10, weight: .bold))
                                                                Text(viewModel.personalVoiceAI.isInstantOwnerLockEnabled ? "Khóa giọng: BẬT" : "Khóa giọng: TẮT")
                                                                    .font(.system(size: 10, weight: .bold))
                                                            }
                                                            .foregroundColor(viewModel.personalVoiceAI.isInstantOwnerLockEnabled ? .white : .secondary)
                                                            .padding(.horizontal, 8)
                                                            .padding(.vertical, 3)
                                                            .background(viewModel.personalVoiceAI.isInstantOwnerLockEnabled ? Color.green : Color(.secondarySystemBackground))
                                                            .cornerRadius(9)
                                                        }
                                                        .buttonStyle(PlainButtonStyle())
                                                    }
                                                }
                                            }
                                        }
                                    }
                                }
                            }
                            
                            // Action Buttons: Balanced Row (Hoàn tác - Giọng nói to bản - KHÔNG THẤY - Làm mới)
                            HStack(spacing: 6) {
                                // Nút Hoàn tác
                                Button(action: { viewModel.undoLastAction() }) {
                                    VStack(spacing: 2) {
                                        Image(systemName: "arrow.uturn.backward")
                                            .font(.system(size: 13, weight: .bold))
                                        Text("Hoàn tác")
                                            .font(.system(size: 10, weight: .medium))
                                    }
                                    .foregroundColor(.primary)
                                    .frame(minWidth: 48, maxWidth: 58, minHeight: 44)
                                    .background(Color(.secondarySystemBackground))
                                    .cornerRadius(9)
                                }
                                
                                // Nút Giọng Nói To Bản (Chỉ hiển thị khi đã kích hoạt bản quyền giọng nói)
                                if licenseService.isVoiceUnlocked {
                                    Button(action: { viewModel.toggleVoiceRecognition() }) {
                                        VStack(spacing: 2) {
                                            Image(systemName: viewModel.voiceService.isRecording ? "stop.circle.fill" : "mic.fill")
                                                .font(.system(size: 16, weight: .bold))
                                            Text(viewModel.voiceService.isRecording ? "DỪNG LẠI" : "NÓI BÀI")
                                                .font(.system(size: 10, weight: .black))
                                        }
                                        .foregroundColor(.white)
                                        .frame(minWidth: 64, maxWidth: 80, minHeight: 44)
                                        .background(
                                            viewModel.voiceService.isRecording ?
                                            LinearGradient(colors: [Color.red, Color.orange], startPoint: .topLeading, endPoint: .bottomTrailing) :
                                            LinearGradient(colors: [Color.blue, Color.purple], startPoint: .topLeading, endPoint: .bottomTrailing)
                                        )
                                        .cornerRadius(9)
                                        .shadow(color: (viewModel.voiceService.isRecording ? Color.red : Color.blue).opacity(0.35), radius: 3, y: 1.5)
                                        .animation(.easeInOut(duration: 0.15), value: viewModel.voiceService.isRecording)
                                    }
                                }
                                
                                // Nút chính ở giữa: KHÔNG THẤY (BÀI ẨN) / VÁN MỚI (To bản, nổi bật nhất)
                                Group {
                                    if viewModel.hasCalculatedResults {
                                        Button(action: { viewModel.startNewRound() }) {
                                            HStack(spacing: 6) {
                                                Image(systemName: "arrow.clockwise.circle.fill")
                                                    .font(.system(size: 17, weight: .black))
                                                Text("VÁN MỚI")
                                                    .font(.system(size: 14, weight: .black))
                                            }
                                            .foregroundColor(.white)
                                            .frame(maxWidth: .infinity, minHeight: 44)
                                            .background(
                                                LinearGradient(colors: [Color.green, Color.teal], startPoint: .leading, endPoint: .trailing)
                                            )
                                            .cornerRadius(9)
                                            .shadow(color: Color.green.opacity(0.35), radius: 3, x: 0, y: 1.5)
                                        }
                                    } else {
                                        Button(action: { viewModel.onHiddenCardTapped() }) {
                                            HStack(spacing: 6) {
                                                Image(systemName: "questionmark.circle.fill")
                                                    .font(.system(size: 17, weight: .black))
                                                Text("KHÔNG THẤY")
                                                    .font(.system(size: 14, weight: .black))
                                            }
                                            .foregroundColor(.white)
                                            .frame(maxWidth: .infinity, minHeight: 44)
                                            .background(
                                                LinearGradient(colors: [Color.orange, Color.red], startPoint: .leading, endPoint: .trailing)
                                            )
                                            .cornerRadius(9)
                                            .shadow(color: Color.orange.opacity(0.35), radius: 3, x: 0, y: 1.5)
                                        }
                                    }
                                }
                                
                                // Nút phụ bên phải: Làm mới
                                Button(action: { viewModel.resetTable() }) {
                                    VStack(spacing: 2) {
                                        Image(systemName: "trash")
                                            .font(.system(size: 13, weight: .bold))
                                        Text("Làm mới")
                                            .font(.system(size: 10, weight: .medium))
                                    }
                                    .foregroundColor(.red)
                                    .frame(minWidth: 48, maxWidth: 58, minHeight: 44)
                                    .background(Color.red.opacity(0.1))
                                    .cornerRadius(9)
                                }
                            }
                            .padding(.horizontal, 8)
                            .padding(.top, 2)
                            .zIndex(1)
                            
                            // 52-Card Deck Grid (Fixed at the bottom like a keyboard)
                            Deck52GridView(viewModel: viewModel)
                                .padding(.horizontal, 8)
                                .padding(.bottom, 6)
                                .zIndex(10)
                        }
                    }
                    .background(Color(.systemBackground))
                    .shadow(color: Color.black.opacity(0.06), radius: 3, x: 0, y: -2)
                    .zIndex(10)
                }
            }
            .navigationTitle("GiaLapSoBai")

            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button(action: {
                        viewModel.toggleOnlineRemoteMode()
                    }) {
                        HStack(spacing: 4) {
                            Image(systemName: viewModel.isOnlineRemoteMode ? "antenna.radiowaves.left.and.right" : "wifi")
                                .font(.system(size: 12, weight: .bold))
                            Text(viewModel.isOnlineRemoteMode ? "Live Online" : "Nhập Online")
                                .font(.system(size: 11, weight: .bold))
                        }
                        .foregroundColor(viewModel.isOnlineRemoteMode ? .white : .primary)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(viewModel.isOnlineRemoteMode ? Color.green : Color(.secondarySystemBackground))
                        .cornerRadius(12)
                    }
                }
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button(action: { isShowingSettings = true }) {
                        Image(systemName: "gearshape.fill")
                            .imageScale(.medium)
                    }
                }
            }
            .sheet(isPresented: $viewModel.isShowResultModal, onDismiss: {
                if viewModel.isVoiceMode {
                    viewModel.resetTable()
                }
            }) {
                ResultModalView(viewModel: viewModel)
            }
            .sheet(isPresented: $viewModel.isShowingHistory) {
                HistoryView(viewModel: viewModel)
            }
            .sheet(isPresented: $isShowingSettings) {
                SettingsView(viewModel: viewModel)
            }
            .sheet(isPresented: $viewModel.showVoiceLicenseModal) {
                VoiceLicenseModalView()
            }
        }


        .navigationViewStyle(StackNavigationViewStyle())
        .defersSystemGestures(on: viewModel.isRankOnlyActive ? [.bottom, .leading, .trailing] : Edge.Set())
    }
}

// MARK: - Voice Only Control View (Giao diện chuyên chế độ giọng nói to bản)
struct VoiceOnlyControlView: View {
    @ObservedObject var viewModel: GameViewModel
    @ObservedObject var voiceService: SpeechRecognitionService
    
    var body: some View {
        VStack(spacing: 12) {
            // Live transcription banner
            if let banner = viewModel.voiceBannerText {
                HStack(spacing: 6) {
                    Image(systemName: voiceService.isRecording ? "waveform" : "checkmark.circle.fill")
                        .font(.system(size: 13, weight: .bold))
                    Text(banner)
                        .font(.system(size: 14, weight: .bold))
                        .lineLimit(2)
                        .multilineTextAlignment(.center)
                }
                .foregroundColor(.white)
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                .background(voiceService.isRecording ? Color.red : Color.blue)
                .cornerRadius(16)
                .shadow(color: (voiceService.isRecording ? Color.red : Color.blue).opacity(0.3), radius: 4, y: 2)
            } else {
                Text(voiceService.isRecording ? "🎙️ Đang nghe... Hãy đọc tên các lá bài" : "Chạm mic bên dưới để bắt đầu nói bài")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundColor(.secondary)
                    .padding(.vertical, 4)
            }
            
            // Nút Micro Tròn To Bản (Chạm để bật, chạm lại để dừng)
            Button(action: { viewModel.toggleVoiceRecognition() }) {
                VStack(spacing: 4) {
                    Image(systemName: voiceService.isRecording ? "stop.circle.fill" : "mic.fill")
                        .font(.system(size: 34, weight: .bold))
                        .foregroundColor(.white)
                    
                    Text(voiceService.isRecording ? "DỪNG LẠI" : "NÓI BÀI")
                        .font(.system(size: 11, weight: .black))
                        .foregroundColor(.white)
                }
                .frame(width: 82, height: 82)
                .background(
                    Circle().fill(
                        voiceService.isRecording ?
                        LinearGradient(colors: [Color.red, Color.orange], startPoint: .topLeading, endPoint: .bottomTrailing) :
                        LinearGradient(colors: [Color.blue, Color.purple], startPoint: .topLeading, endPoint: .bottomTrailing)
                    )
                )
                .overlay(
                    Circle()
                        .stroke(Color.white.opacity(0.4), lineWidth: 3)
                )
                .shadow(
                    color: (voiceService.isRecording ? Color.red : Color.blue).opacity(0.4),
                    radius: voiceService.isRecording ? 10 : 5,
                    x: 0,
                    y: 4
                )
                .animation(.easeInOut(duration: 0.15), value: voiceService.isRecording)
            }
            .buttonStyle(PlainButtonStyle())
            
            // Device Input & Clarity Status Badges
            HStack(spacing: 8) {
                // Device Input Indicator Badge
                HStack(spacing: 5) {
                    Circle()
                        .fill(voiceService.isRecording ? Color.green : Color.gray)
                        .frame(width: 6, height: 6)
                    Text("Đầu vào: \(voiceService.currentInputDeviceName)")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundColor(.secondary)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 3)
                .background(Color(.secondarySystemBackground))
                .cornerRadius(10)
                
                // Clarity Status Badge
                if voiceService.isRecording {
                    Text(voiceService.clarityStatus)
                        .font(.system(size: 11, weight: .bold))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 3)
                        .background(Color(.secondarySystemBackground))
                        .cornerRadius(10)
                        .transition(.opacity)
                }
            }
            
            // Công tắc Bật/Tắt Đồng bộ Web Live
            Button(action: {
                viewModel.isLiveSyncEnabled.toggle()
            }) {
                HStack(spacing: 6) {
                    Circle()
                        .fill(viewModel.isLiveSyncEnabled ? (viewModel.isOnlineRemoteConnected ? Color.green : Color.orange) : Color.gray)
                        .frame(width: 8, height: 8)
                    Image(systemName: "antenna.radiowaves.left.and.right")
                        .font(.system(size: 11, weight: .bold))
                    Text(viewModel.isLiveSyncEnabled ? (viewModel.isOnlineRemoteConnected ? "Đồng bộ Web Live: BẬT 🟢" : "Đồng bộ Web Live: Đang nối 🟡") : "Đồng bộ Web Live: TẮT ⚪")
                        .font(.system(size: 11, weight: .bold))
                }
                .foregroundColor(viewModel.isLiveSyncEnabled ? (viewModel.isOnlineRemoteConnected ? .green : .orange) : .secondary)
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .background(
                    viewModel.isLiveSyncEnabled ?
                    (viewModel.isOnlineRemoteConnected ? Color.green.opacity(0.12) : Color.orange.opacity(0.12)) :
                    Color(.secondarySystemBackground)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 12)
                        .stroke(viewModel.isLiveSyncEnabled ? (viewModel.isOnlineRemoteConnected ? Color.green.opacity(0.4) : Color.orange.opacity(0.4)) : Color.clear, lineWidth: 1)
                )
                .cornerRadius(12)
            }
            .buttonStyle(PlainButtonStyle())
            
            // Chọn nhanh phản hồi âm thanh ngay trên màn Giọng Nói (Ting 0ms không khóa mic / Đọc lá bài / Tắt)
            HStack(spacing: 6) {
                ForEach(VoiceFeedbackMode.allCases) { mode in
                    Button(action: {
                        viewModel.voiceFeedbackMode = mode
                    }) {
                        Text(mode.shortTitle)
                            .font(.system(size: 10.5, weight: viewModel.voiceFeedbackMode == mode ? .bold : .semibold))
                            .foregroundColor(viewModel.voiceFeedbackMode == mode ? .white : .secondary)
                            .padding(.horizontal, 9)
                            .padding(.vertical, 5)
                            .background(viewModel.voiceFeedbackMode == mode ? Color.blue : Color(.secondarySystemBackground))
                            .cornerRadius(10)
                    }
                    .buttonStyle(PlainButtonStyle())
                }
            }
            
            // Công tắc Server1 AI (Chống ồn Discord / Mic Apple) + AI Offline ngay trên màn chính
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    Button(action: {
                        viewModel.useServerVoiceAI.toggle()
                    }) {
                        HStack(spacing: 4) {
                            Image(systemName: viewModel.useServerVoiceAI ? "cloud.fill" : "iphone")
                                .font(.system(size: 10.5, weight: .bold))
                            Text(viewModel.useServerVoiceAI ? "Server1 AI: BẬT" : "Offline iPhone")
                                .font(.system(size: 10.5, weight: .bold))
                        }
                        .foregroundColor(viewModel.useServerVoiceAI ? .white : .secondary)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(viewModel.useServerVoiceAI ? Color.blue : Color(.secondarySystemBackground))
                        .cornerRadius(10)
                    }
                    .buttonStyle(PlainButtonStyle())

                    if viewModel.useServerVoiceAI {
                        ForEach(ServerVoiceDenoiseMode.allCases) { mode in
                            Button(action: {
                                viewModel.remoteVoiceStream.denoiseMode = mode
                            }) {
                                Text(mode.shortTitle)
                                    .font(.system(size: 10.5, weight: .bold))
                                    .foregroundColor(viewModel.remoteVoiceStream.denoiseMode == mode ? .white : .secondary)
                                    .padding(.horizontal, 9)
                                    .padding(.vertical, 5)
                                    .background(viewModel.remoteVoiceStream.denoiseMode == mode ? Color.purple : Color(.secondarySystemBackground))
                                    .cornerRadius(10)
                            }
                            .buttonStyle(PlainButtonStyle())
                        }

                        Button(action: {
                            viewModel.openAppleMicrophoneModesUI(autoStartMicIfNeeded: true)
                        }) {
                            HStack(spacing: 4) {
                                Image(systemName: viewModel.remoteVoiceStream.isAppleVoiceIsolationActive ? "checkmark.seal.fill" : "slider.horizontal.3")
                                    .font(.system(size: 10.5, weight: .bold))
                                Text(viewModel.remoteVoiceStream.isAppleVoiceIsolationActive ? "Tách giọng Apple ✓" : "Chọn Tách giọng iOS")
                                    .font(.system(size: 10.5, weight: .bold))
                            }
                            .foregroundColor(viewModel.remoteVoiceStream.isAppleVoiceIsolationActive ? .green : .orange)
                            .padding(.horizontal, 9)
                            .padding(.vertical, 5)
                            .background(viewModel.remoteVoiceStream.isAppleVoiceIsolationActive ? Color.green.opacity(0.14) : Color.orange.opacity(0.14))
                            .overlay(
                                RoundedRectangle(cornerRadius: 10)
                                    .stroke(viewModel.remoteVoiceStream.isAppleVoiceIsolationActive ? Color.green.opacity(0.45) : Color.orange.opacity(0.45), lineWidth: 1)
                            )
                            .cornerRadius(10)
                        }
                        .buttonStyle(PlainButtonStyle())
                    } else if viewModel.personalVoiceAI.isInstantModelReady {
                        Button(action: {
                            viewModel.personalVoiceAI.isInstantZeroLatencyEnabled.toggle()
                        }) {
                            HStack(spacing: 4) {
                                Image(systemName: viewModel.personalVoiceAI.isInstantZeroLatencyEnabled ? "bolt.fill" : "waveform")
                                    .font(.system(size: 10.5, weight: .bold))
                                Text(viewModel.personalVoiceAI.isInstantZeroLatencyEnabled ? "AI 0s+6000h" : "6000h Thuần")
                                    .font(.system(size: 10.5, weight: .bold))
                            }
                            .foregroundColor(viewModel.personalVoiceAI.isInstantZeroLatencyEnabled ? .white : .secondary)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(viewModel.personalVoiceAI.isInstantZeroLatencyEnabled ? Color.orange : Color(.secondarySystemBackground))
                            .cornerRadius(10)
                        }
                        .buttonStyle(PlainButtonStyle())
                    }
                    
                    if !viewModel.useServerVoiceAI {
                        Button(action: {
                            viewModel.personalVoiceAI.useAppleVoiceProcessing.toggle()
                        }) {
                            HStack(spacing: 4) {
                                Image(systemName: viewModel.personalVoiceAI.useAppleVoiceProcessing ? "waveform.circle.fill" : "mic.fill")
                                    .font(.system(size: 10.5, weight: .bold))
                                Text(viewModel.personalVoiceAI.useAppleVoiceProcessing ? "Mic Apple: BẬT" : "Mic Apple: TẮT")
                                    .font(.system(size: 10.5, weight: .bold))
                            }
                            .foregroundColor(viewModel.personalVoiceAI.useAppleVoiceProcessing ? .white : .secondary)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(viewModel.personalVoiceAI.useAppleVoiceProcessing ? Color.purple : Color(.secondarySystemBackground))
                            .cornerRadius(10)
                        }
                        .buttonStyle(PlainButtonStyle())

                        if viewModel.personalVoiceAI.isInstantModelReady && viewModel.personalVoiceAI.isInstantZeroLatencyEnabled && viewModel.personalVoiceAI.isSpeakerModelReady {
                            Button(action: {
                                viewModel.personalVoiceAI.isInstantOwnerLockEnabled.toggle()
                            }) {
                                HStack(spacing: 4) {
                                    Image(systemName: viewModel.personalVoiceAI.isInstantOwnerLockEnabled ? "lock.fill" : "lock.open.fill")
                                        .font(.system(size: 10.5, weight: .bold))
                                    Text(viewModel.personalVoiceAI.isInstantOwnerLockEnabled ? "Khóa giọng: BẬT" : "Khóa giọng: TẮT")
                                        .font(.system(size: 10.5, weight: .bold))
                                }
                                .foregroundColor(viewModel.personalVoiceAI.isInstantOwnerLockEnabled ? .white : .secondary)
                                .padding(.horizontal, 9)
                                .padding(.vertical, 5)
                                .background(viewModel.personalVoiceAI.isInstantOwnerLockEnabled ? Color.green : Color(.secondarySystemBackground))
                                .cornerRadius(10)
                            }
                            .buttonStyle(PlainButtonStyle())
                        } else if viewModel.personalVoiceAI.hasOwnerVoiceprint && viewModel.personalVoiceAI.isSpeakerModelReady {
                            Button(action: {
                                viewModel.personalVoiceAI.isOwnerVoiceLockEnabled.toggle()
                            }) {
                                HStack(spacing: 4) {
                                    Image(systemName: viewModel.personalVoiceAI.isOwnerVoiceLockEnabled ? "lock.fill" : "lock.open.fill")
                                        .font(.system(size: 10.5, weight: .bold))
                                    Text(viewModel.personalVoiceAI.isOwnerVoiceLockEnabled ? "Giọng chủ: BẬT" : "Giọng chủ: TẮT")
                                        .font(.system(size: 10.5, weight: .bold))
                                }
                                .foregroundColor(viewModel.personalVoiceAI.isOwnerVoiceLockEnabled ? .white : .secondary)
                                .padding(.horizontal, 9)
                                .padding(.vertical, 5)
                                .background(viewModel.personalVoiceAI.isOwnerVoiceLockEnabled ? Color.green : Color(.secondarySystemBackground))
                                .cornerRadius(10)
                            }
                            .buttonStyle(PlainButtonStyle())
                        }

                        if viewModel.personalVoiceAI.useAppleVoiceProcessing {
                            Button(action: {
                                viewModel.openAppleMicrophoneModesUI(autoStartMicIfNeeded: true)
                            }) {
                                HStack(spacing: 4) {
                                    Image(systemName: viewModel.personalVoiceAI.isAppleVoiceIsolationActive ? "checkmark.seal.fill" : "slider.horizontal.3")
                                        .font(.system(size: 10.5, weight: .bold))
                                    Text(viewModel.personalVoiceAI.isAppleVoiceIsolationActive ? "Tách giọng Apple ✓" : "Chọn Tách giọng iOS")
                                        .font(.system(size: 10.5, weight: .bold))
                                }
                                .foregroundColor(viewModel.personalVoiceAI.isAppleVoiceIsolationActive ? .green : .orange)
                                .padding(.horizontal, 9)
                                .padding(.vertical, 5)
                                .background(viewModel.personalVoiceAI.isAppleVoiceIsolationActive ? Color.green.opacity(0.14) : Color.orange.opacity(0.14))
                                .overlay(
                                    RoundedRectangle(cornerRadius: 10)
                                        .stroke(viewModel.personalVoiceAI.isAppleVoiceIsolationActive ? Color.green.opacity(0.45) : Color.orange.opacity(0.45), lineWidth: 1)
                                )
                                .cornerRadius(10)
                            }
                            .buttonStyle(PlainButtonStyle())
                        }
                    }
                }
            }
            
            // Action Buttons Row (Hoàn tác - KHÔNG THẤY / VÁN MỚI - Làm mới)
            HStack(spacing: 8) {
                // Hoàn tác
                Button(action: { viewModel.undoLastAction() }) {
                    HStack(spacing: 4) {
                        Image(systemName: "arrow.uturn.backward")
                            .font(.system(size: 12, weight: .bold))
                        Text("Hoàn tác")
                            .font(.system(size: 12, weight: .semibold))
                    }
                    .foregroundColor(.primary)
                    .frame(maxWidth: .infinity, minHeight: 42)
                    .background(Color(.secondarySystemBackground))
                    .cornerRadius(10)
                }
                
                // KHÔNG THẤY hoặc VÁN MỚI
                if viewModel.hasCalculatedResults {
                    Button(action: { viewModel.startNewRound() }) {
                        HStack(spacing: 6) {
                            Image(systemName: "arrow.clockwise.circle.fill")
                                .font(.system(size: 16, weight: .black))
                            Text("VÁN MỚI")
                                .font(.system(size: 13, weight: .black))
                        }
                        .foregroundColor(.white)
                        .frame(maxWidth: .infinity, minHeight: 42)
                        .background(
                            LinearGradient(colors: [Color.green, Color.teal], startPoint: .leading, endPoint: .trailing)
                        )
                        .cornerRadius(10)
                        .shadow(color: Color.green.opacity(0.3), radius: 3, y: 1.5)
                    }
                } else {
                    Button(action: { viewModel.onHiddenCardTapped() }) {
                        HStack(spacing: 6) {
                            Image(systemName: "questionmark.circle.fill")
                                .font(.system(size: 16, weight: .black))
                            Text("KHÔNG THẤY")
                                .font(.system(size: 13, weight: .black))
                        }
                        .foregroundColor(.white)
                        .frame(maxWidth: .infinity, minHeight: 42)
                        .background(
                            LinearGradient(colors: [Color.orange, Color.red], startPoint: .leading, endPoint: .trailing)
                        )
                        .cornerRadius(10)
                        .shadow(color: Color.orange.opacity(0.3), radius: 3, y: 1.5)
                    }
                }
                
                // Làm mới
                Button(action: { viewModel.resetTable() }) {
                    HStack(spacing: 4) {
                        Image(systemName: "trash")
                            .font(.system(size: 12, weight: .bold))
                        Text("Làm mới")
                            .font(.system(size: 12, weight: .semibold))
                    }
                    .foregroundColor(.red)
                    .frame(maxWidth: .infinity, minHeight: 42)
                    .background(Color.red.opacity(0.1))
                    .cornerRadius(10)
                }
            }
            .padding(.horizontal, 10)
            .padding(.bottom, 6)
        }
        .padding(.top, 4)
    }
}

// MARK: - Online Remote Control View (Hiển thị khi bật Nhập Online)
struct OnlineRemoteControlView: View {
    @ObservedObject var viewModel: GameViewModel
    @ObservedObject var socketService = LiveRemoteSocketService.shared
    
    private var isConnected: Bool {
        viewModel.isOnlineRemoteConnected || socketService.isConnected
    }
    
    var body: some View {
        VStack(spacing: 8) {
            // Live Status Bar
            HStack(spacing: 8) {
                HStack(spacing: 6) {
                    Circle()
                        .fill(isConnected ? Color.green : Color.orange)
                        .frame(width: 10, height: 10)
                    Text(isConnected ? "Live Online: [\(AppAuthManager.shared.currentUsername ?? "User")] Đang nhận số" : "Live Online: [\(AppAuthManager.shared.currentUsername ?? "User")] Đang kết nối...")
                        .font(.system(size: 12, weight: .bold))
                        .foregroundColor(isConnected ? .green : .orange)
                }
                
                Spacer()
                
                // Nút tắt chế độ Online về lại phím thường
                Button(action: {
                    viewModel.toggleOnlineRemoteMode()
                }) {
                    HStack(spacing: 4) {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 13))
                        Text("Tắt Online")
                            .font(.system(size: 11, weight: .semibold))
                    }
                    .foregroundColor(.secondary)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(Color(.secondarySystemBackground))
                    .cornerRadius(8)
                }
            }
            .padding(.horizontal, 12)
            .padding(.top, 6)
            
            // Hướng dẫn & Nút hành động nhanh
            HStack(spacing: 8) {
                // Hoàn tác
                Button(action: { viewModel.undoLastAction() }) {
                    HStack(spacing: 4) {
                        Image(systemName: "arrow.uturn.backward")
                            .font(.system(size: 13, weight: .bold))
                        Text("Hoàn tác")
                            .font(.system(size: 12, weight: .semibold))
                    }
                    .foregroundColor(.primary)
                    .frame(maxWidth: .infinity, minHeight: 40)
                    .background(Color(.secondarySystemBackground))
                    .cornerRadius(9)
                }
                
                // VÁN MỚI / KHÔNG THẤY
                if viewModel.hasCalculatedResults {
                    Button(action: { viewModel.startNewRound() }) {
                        HStack(spacing: 6) {
                            Image(systemName: "arrow.clockwise.circle.fill")
                                .font(.system(size: 15, weight: .black))
                            Text("VÁN MỚI")
                                .font(.system(size: 13, weight: .black))
                        }
                        .foregroundColor(.white)
                        .frame(maxWidth: .infinity, minHeight: 40)
                        .background(
                            LinearGradient(colors: [Color.green, Color.teal], startPoint: .leading, endPoint: .trailing)
                        )
                        .cornerRadius(9)
                    }
                } else {
                    Button(action: { viewModel.onHiddenCardTapped() }) {
                        HStack(spacing: 6) {
                            Image(systemName: "questionmark.circle.fill")
                                .font(.system(size: 15, weight: .black))
                            Text("KHÔNG THẤY")
                                .font(.system(size: 13, weight: .black))
                        }
                        .foregroundColor(.white)
                        .frame(maxWidth: .infinity, minHeight: 40)
                        .background(
                            LinearGradient(colors: [Color.orange, Color.red], startPoint: .leading, endPoint: .trailing)
                        )
                        .cornerRadius(9)
                    }
                }
                
                // Làm mới
                Button(action: { viewModel.resetTable() }) {
                    HStack(spacing: 4) {
                        Image(systemName: "trash")
                            .font(.system(size: 13, weight: .bold))
                        Text("Làm mới")
                            .font(.system(size: 12, weight: .semibold))
                    }
                    .foregroundColor(.red)
                    .frame(maxWidth: .infinity, minHeight: 40)
                    .background(Color.red.opacity(0.1))
                    .cornerRadius(9)
                }
            }
            .padding(.horizontal, 10)
            .padding(.bottom, 8)
        }
    }
}
