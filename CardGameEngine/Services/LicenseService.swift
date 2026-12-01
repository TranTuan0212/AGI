import Foundation
import Combine
import UIKit
import AVFoundation
import Speech

public enum LicenseStatus {
    case unactivated
    case active(expiresAt: Date, isLifetime: Bool)
    case expired(expiredAt: Date)
}

public extension Notification.Name {
    static let licenseLost = Notification.Name("LicenseServiceLicenseLost")
}

/// LicenseService quản lý bản quyền Giọng nói theo trạng thái trực tiếp từ Server:
/// - KHÔNG lưu token mở khóa trong Keychain máy (tránh máy bị Admin xóa key vẫn mở khóa được).
/// - Tự động đồng bộ trạng thái từ GET /api/license/status/:deviceFingerprint khi mở app,
///   khi quay lại app, khi bấm mic và định kỳ mỗi 30 giây.
public class LicenseService: ObservableObject {
    public static let shared = LicenseService()

    // Các key Keychain cũ cần dọn sạch để không còn tồn dư bản quyền lưu cục bộ
    private let legacyLicenseTokenKey = "voice_license_token"
    private let legacyLicenseDataKey = "voice_license_data_json"
    private let legacyLicenseOwnerKey = "voice_license_owner_username"

    public static let defaultServerUrl = "http://157.66.100.10:4000"

    @Published public var isVoiceUnlocked: Bool = false
    @Published public var licenseStatus: LicenseStatus = .unactivated
    @Published public var registeredAtDate: Date? = nil
    @Published public var expiresAtDate: Date? = nil
    @Published public var isLifetime: Bool = false
    @Published public var remainingTimeText: String = "Đang kiểm tra máy chủ..."
    @Published public var statusMessage: String = ""
    @Published public var isSyncingFromServer: Bool = false

    private var timer: Timer?
    private var lastServerVerifiedAt: Date? = nil
    private var lastSyncAttemptAt: Date? = nil
    private var consecutiveNetworkFailures: Int = 0
    private var activeObserver: NSObjectProtocol?

    private init() {
        purgeLegacyLocalLicenseStorage()
        startPeriodicCheck()

        activeObserver = NotificationCenter.default.addObserver(
            forName: UIApplication.didBecomeActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            guard let self = self, AppAuthManager.shared.isAuthenticated else { return }
            self.syncLicenseStatusFromServer()
        }
    }

    deinit {
        timer?.invalidate()
        if let obs = activeObserver {
            NotificationCenter.default.removeObserver(obs)
        }
    }

    /// Xóa bỏ hoàn toàn dữ liệu bản quyền lưu cục bộ cũ trong Keychain
    private func purgeLegacyLocalLicenseStorage() {
        KeychainManager.shared.delete(key: legacyLicenseTokenKey)
        KeychainManager.shared.delete(key: legacyLicenseDataKey)
        KeychainManager.shared.delete(key: legacyLicenseOwnerKey)
    }

    private func startPeriodicCheck() {
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 30.0, repeats: true) { [weak self] _ in
            guard let self = self, AppAuthManager.shared.isAuthenticated else { return }
            self.syncLicenseStatusFromServer()
        }
    }

    /// Giữ tương thích chữ ký cũ (không lưu owner vào Keychain nữa)
    public func bindLicenseToCurrentUser() {
        purgeLegacyLocalLicenseStorage()
    }

    /// Xóa trạng thái bản quyền trên RAM khi đổi tài khoản
    public func clearLicenseIfOwnerMismatch(currentUser: String) {
        clearLicense()
    }

    /// Khóa bản quyền ngay lập tức trên RAM và dọn sạch Keychain cũ
    public func clearLicense() {
        purgeLegacyLocalLicenseStorage()
        lastServerVerifiedAt = nil
        consecutiveNetworkFailures = 0
        applyLockedState(status: .unactivated, text: "Chưa kích hoạt")
    }

    /// Kiểm tra nhanh trạng thái hiện tại trên RAM (từ lần đồng bộ Server gần nhất)
    /// và tự kích hoạt đồng bộ lại từ Server nếu đã quá 5 giây.
    public func checkLicenseOffline() {
        if isVoiceUnlocked {
            if !isLifetime, let exp = expiresAtDate, Date() > exp {
                applyLockedState(status: .expired(expiredAt: exp), text: "Đã hết hạn vào: \(formatDate(exp))")
                return
            }
            if !isLifetime, let exp = expiresAtDate {
                DispatchQueue.main.async {
                    self.remainingTimeText = self.formatRemainingTime(from: Date(), to: exp)
                }
            }
        }

        let shouldResync: Bool
        if let lastAttempt = lastSyncAttemptAt {
            shouldResync = Date().timeIntervalSince(lastAttempt) > 5.0
        } else {
            shouldResync = true
        }
        if shouldResync && AppAuthManager.shared.isAuthenticated {
            syncLicenseStatusFromServer()
        }
    }

    /// Hỏi trực tiếp trạng thái bản quyền từ Server (GET /api/license/status/:deviceFingerprint)
    public func syncLicenseStatusFromServer(
        serverUrl: String? = nil,
        authToken: String? = nil,
        promptPermissionsIfActive: Bool = false,
        completion: ((Bool) -> Void)? = nil
    ) {
        let baseRaw = serverUrl ?? AppAuthManager.shared.serverURL
        let cleanUrl = AppAuthManager.normalizeURL(baseRaw.isEmpty ? LicenseService.defaultServerUrl : baseRaw)
        let myFingerprint = DeviceIdentityService.shared.getDeviceFingerprint()
        let encodedFp = myFingerprint.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? myFingerprint

        guard let url = URL(string: "\(cleanUrl)/api/license/status/\(encodedFp)") else {
            DispatchQueue.main.async { completion?(self.isVoiceUnlocked) }
            return
        }

        lastSyncAttemptAt = Date()
        DispatchQueue.main.async {
            self.isSyncingFromServer = true
        }

        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalAndRemoteCacheData, timeoutInterval: 8.0)
        request.httpMethod = "GET"
        let resolvedToken = authToken ?? AppAuthManager.shared.authToken
        if let token = resolvedToken, !token.isEmpty {
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        }

        URLSession.shared.dataTask(with: request) { [weak self] data, response, error in
            guard let self = self else { return }

            DispatchQueue.main.async {
                self.isSyncingFromServer = false

                guard error == nil,
                      let http = response as? HTTPURLResponse,
                      http.statusCode == 200,
                      let data = data,
                      let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                    self.consecutiveNetworkFailures += 1
                    let verifiedExpired: Bool
                    if let lastOk = self.lastServerVerifiedAt {
                        verifiedExpired = Date().timeIntervalSince(lastOk) > 60.0
                    } else {
                        verifiedExpired = true
                    }

                    // Nếu chưa từng xác thực từ Server hoặc mất mạng liên tiếp (>= 2 lần / > 60s) -> khóa giọng nói
                    if self.consecutiveNetworkFailures >= 2 || verifiedExpired {
                        self.applyLockedState(status: .unactivated, text: "Cần kết nối mạng để xác thực máy chủ")
                    }
                    completion?(self.isVoiceUnlocked)
                    return
                }

                self.consecutiveNetworkFailures = 0

                let registered = json["registered"] as? Bool ?? false
                let isUsed = json["isUsed"] as? Bool ?? false
                let isExpired = json["isExpired"] as? Bool ?? false
                let life = json["isLifetime"] as? Bool ?? false
                let regDate = self.parseISODate(json["registeredAt"] as? String)
                let expDate = self.parseISODate(json["expiresAt"] as? String)

                // Key bị Admin xóa trên Server hoặc chưa kích hoạt
                if !registered || !isUsed {
                    self.lastServerVerifiedAt = nil
                    self.applyLockedState(status: .unactivated, text: "Chưa kích hoạt")
                    completion?(false)
                    return
                }

                // Key đã hết hạn
                if isExpired || (!life && expDate != nil && expDate! < Date()) {
                    self.lastServerVerifiedAt = nil
                    let exp = expDate ?? Date()
                    self.applyLockedState(status: .expired(expiredAt: exp), text: "Đã hết hạn vào: \(self.formatDate(exp))")
                    completion?(false)
                    return
                }

                // Hợp lệ từ Server -> mở khóa trên RAM (không lưu xuống Keychain)
                self.applyUnlockedState(registeredAt: regDate, expiresAt: expDate, isLifetime: life)
                if promptPermissionsIfActive {
                    self.requestVoicePermissionsIfNeeded()
                }
                completion?(true)
            }
        }.resume()
    }

    private func applyUnlockedState(registeredAt: Date?, expiresAt: Date?, isLifetime: Bool) {
        self.lastServerVerifiedAt = Date()
        self.consecutiveNetworkFailures = 0
        self.isVoiceUnlocked = true
        self.registeredAtDate = registeredAt
        self.expiresAtDate = expiresAt
        self.isLifetime = isLifetime

        if isLifetime {
            self.licenseStatus = .active(expiresAt: expiresAt ?? Date(), isLifetime: true)
            self.remainingTimeText = "Vĩnh viễn (Lifetime)"
        } else if let exp = expiresAt {
            self.licenseStatus = .active(expiresAt: exp, isLifetime: false)
            self.remainingTimeText = self.formatRemainingTime(from: Date(), to: exp)
        } else {
            self.licenseStatus = .active(expiresAt: Date(), isLifetime: false)
            self.remainingTimeText = "Đang hoạt động"
        }
    }

    private func applyLockedState(status: LicenseStatus, text: String) {
        let update = {
            let wasUnlocked = self.isVoiceUnlocked
            self.isVoiceUnlocked = false
            self.licenseStatus = status
            self.remainingTimeText = text
            switch status {
            case .unactivated:
                self.registeredAtDate = nil
                self.expiresAtDate = nil
                self.isLifetime = false
            case .expired(let exp):
                self.expiresAtDate = exp
                self.isLifetime = false
            case .active:
                break
            }
            if wasUnlocked {
                NotificationCenter.default.post(name: .licenseLost, object: nil)
            }
        }
        if Thread.isMainThread {
            update()
        } else {
            DispatchQueue.main.async(execute: update)
        }
    }

    /// Xin tuần tự quyền Micro và quyền Nhận diện giọng nói ngay lập tức nếu máy chưa cấp
    public func requestVoicePermissionsIfNeeded(completion: ((Bool) -> Void)? = nil) {
        let requestSpeechThenFinish: (Bool) -> Void = { micGranted in
            let speechStatus = SFSpeechRecognizer.authorizationStatus()
            if speechStatus == .notDetermined {
                SFSpeechRecognizer.requestAuthorization { _ in
                    DispatchQueue.main.async {
                        completion?(micGranted)
                    }
                }
            } else {
                DispatchQueue.main.async {
                    completion?(micGranted)
                }
            }
        }

        let audioSession = AVAudioSession.sharedInstance()
        switch audioSession.recordPermission {
        case .undetermined:
            audioSession.requestRecordPermission { granted in
                DispatchQueue.main.async {
                    requestSpeechThenFinish(granted)
                }
            }
        case .granted:
            requestSpeechThenFinish(true)
        case .denied:
            requestSpeechThenFinish(false)
        @unknown default:
            requestSpeechThenFinish(false)
        }
    }

    /// Kích hoạt bản quyền trực tiếp trên Server (KHÔNG lưu token mở khóa cục bộ vào Keychain)
    public func activateWithKey(
        serverUrl: String = defaultServerUrl,
        licenseKey: String,
        completion: @escaping (Result<String, Error>) -> Void
    ) {
        let cleanKey = licenseKey.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        let cleanUrl = AppAuthManager.normalizeURL(serverUrl.isEmpty ? LicenseService.defaultServerUrl : serverUrl)
        let myFingerprint = DeviceIdentityService.shared.getDeviceFingerprint()
        let myModel = DeviceIdentityService.shared.getDeviceModelName()

        guard let url = URL(string: "\(cleanUrl)/api/license/activate") else {
            completion(.failure(NSError(domain: "LicenseService", code: 400, userInfo: [NSLocalizedDescriptionKey: "Server URL không hợp lệ."])))
            return
        }

        let payload: [String: Any] = [
            "licenseKey": cleanKey,
            "deviceFingerprint": myFingerprint,
            "deviceModel": myModel
        ]

        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalAndRemoteCacheData, timeoutInterval: 10.0)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try? JSONSerialization.data(withJSONObject: payload)

        URLSession.shared.dataTask(with: request) { [weak self] data, response, error in
            guard let self = self else { return }

            if let error = error {
                DispatchQueue.main.async {
                    completion(.failure(NSError(domain: "LicenseService", code: 500, userInfo: [NSLocalizedDescriptionKey: "Không thể kết nối Server: \(error.localizedDescription)"])))
                }
                return
            }

            guard let data = data, let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                DispatchQueue.main.async {
                    completion(.failure(NSError(domain: "LicenseService", code: 500, userInfo: [NSLocalizedDescriptionKey: "Dữ liệu phản hồi từ server không hợp lệ."])))
                }
                return
            }

            if let errStr = json["error"] as? String {
                DispatchQueue.main.async {
                    completion(.failure(NSError(domain: "LicenseService", code: 403, userInfo: [NSLocalizedDescriptionKey: errStr])))
                }
                return
            }

            let isSuccess = (json["success"] as? Bool == true) || (json["licenseToken"] as? String != nil)
            guard isSuccess else {
                DispatchQueue.main.async {
                    completion(.failure(NSError(domain: "LicenseService", code: 500, userInfo: [NSLocalizedDescriptionKey: "Server không xác nhận kích hoạt thành công."])))
                }
                return
            }

            self.purgeLegacyLocalLicenseStorage()
            let regDate = self.parseISODate(json["registeredAt"] as? String)
            let expDate = self.parseISODate(json["expiresAt"] as? String)
            let life = json["isLifetime"] as? Bool ?? false
            let msg = json["message"] as? String ?? "Kích hoạt bản quyền thành công!"

            DispatchQueue.main.async {
                self.applyUnlockedState(registeredAt: regDate, expiresAt: expDate, isLifetime: life)
                self.syncLicenseStatusFromServer(serverUrl: cleanUrl)
                completion(.success(msg))
            }
        }.resume()
    }

    /// Gia hạn bản quyền trực tiếp trên Server (KHÔNG lưu token mở khóa cục bộ vào Keychain)
    public func renewWithKey(
        serverUrl: String = defaultServerUrl,
        renewKey: String,
        completion: @escaping (Result<String, Error>) -> Void
    ) {
        let cleanKey = renewKey.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        let cleanUrl = AppAuthManager.normalizeURL(serverUrl.isEmpty ? LicenseService.defaultServerUrl : serverUrl)
        let myFingerprint = DeviceIdentityService.shared.getDeviceFingerprint()

        guard let url = URL(string: "\(cleanUrl)/api/license/renew") else {
            completion(.failure(NSError(domain: "LicenseService", code: 400, userInfo: [NSLocalizedDescriptionKey: "Server URL không hợp lệ."])))
            return
        }

        let payload: [String: Any] = [
            "renewKey": cleanKey,
            "deviceFingerprint": myFingerprint
        ]

        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalAndRemoteCacheData, timeoutInterval: 10.0)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try? JSONSerialization.data(withJSONObject: payload)

        URLSession.shared.dataTask(with: request) { [weak self] data, response, error in
            guard let self = self else { return }

            if let error = error {
                DispatchQueue.main.async {
                    completion(.failure(NSError(domain: "LicenseService", code: 500, userInfo: [NSLocalizedDescriptionKey: "Không thể kết nối Server: \(error.localizedDescription)"])))
                }
                return
            }

            guard let data = data, let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                DispatchQueue.main.async {
                    completion(.failure(NSError(domain: "LicenseService", code: 500, userInfo: [NSLocalizedDescriptionKey: "Dữ liệu phản hồi từ server không hợp lệ."])))
                }
                return
            }

            if let errStr = json["error"] as? String {
                DispatchQueue.main.async {
                    completion(.failure(NSError(domain: "LicenseService", code: 403, userInfo: [NSLocalizedDescriptionKey: errStr])))
                }
                return
            }

            let isSuccess = (json["success"] as? Bool == true) || (json["licenseToken"] as? String != nil)
            guard isSuccess else {
                DispatchQueue.main.async {
                    completion(.failure(NSError(domain: "LicenseService", code: 500, userInfo: [NSLocalizedDescriptionKey: "Server không xác nhận gia hạn thành công."])))
                }
                return
            }

            self.purgeLegacyLocalLicenseStorage()
            let regDate = self.parseISODate(json["registeredAt"] as? String)
            let expDate = self.parseISODate(json["expiresAt"] as? String)
            let life = json["isLifetime"] as? Bool ?? false
            let msg = json["message"] as? String ?? "Gia hạn bản quyền thành công!"

            DispatchQueue.main.async {
                self.applyUnlockedState(registeredAt: regDate, expiresAt: expDate, isLifetime: life)
                self.syncLicenseStatusFromServer(serverUrl: cleanUrl)
                completion(.success(msg))
            }
        }.resume()
    }

    private func parseISODate(_ raw: String?) -> Date? {
        guard let str = raw, !str.isEmpty else { return nil }
        let isoWithFrac = ISO8601DateFormatter()
        isoWithFrac.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let d = isoWithFrac.date(from: str) { return d }
        return ISO8601DateFormatter().date(from: str)
    }

    public func formatRemainingTime(from start: Date, to end: Date) -> String {
        let diff = end.timeIntervalSince(start)
        if diff <= 0 { return "Đã hết hạn" }

        let days = Int(diff) / 86400
        let hours = (Int(diff) % 86400) / 3600
        let minutes = (Int(diff) % 3600) / 60

        if days > 0 {
            return "Còn \(days) ngày \(hours) giờ"
        } else if hours > 0 {
            return "Còn \(hours) giờ \(minutes) phút"
        } else {
            return "Còn \(minutes) phút"
        }
    }

    public func formatDate(_ date: Date) -> String {
        let df = DateFormatter()
        df.locale = Locale(identifier: "vi_VN")
        df.dateFormat = "dd/MM/yyyy HH:mm"
        return df.string(from: date)
    }
}
