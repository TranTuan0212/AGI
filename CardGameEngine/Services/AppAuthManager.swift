import Foundation
import UIKit

public extension Notification.Name {
    static let appAuthSessionUpdated = Notification.Name("AppAuthSessionUpdated")
}

/// AppAuthManager quản lý xác thực tài khoản trên App Nhập (Voice Entry),
/// định danh phần cứng máy (UUID & Fingerprint) gửi lên Server,
/// và tự động ghi nhớ trạng thái đăng nhập (Auto-login) an toàn qua iOS Keychain.
public class AppAuthManager: ObservableObject {
    public static let shared = AppAuthManager()

    public static let defaultServerURL = "http://161.248.146.201:4000"

    private let tokenKeychainKey = "app_input_auth_token"
    private let usernameDefaultsKey = "app_input_saved_username"
    private let userIdDefaultsKey = "app_input_saved_user_id"
    private let expiresDefaultsKey = "app_input_saved_expires"
    private let serverUrlDefaultsKey = "app_input_server_url"

    @Published public var serverURL: String = defaultServerURL {
        didSet {
            UserDefaults.standard.set(serverURL, forKey: serverUrlDefaultsKey)
        }
    }

    @Published public var isAuthenticated: Bool = false
    @Published public var currentUsername: String? = nil
    @Published public var currentUserId: String? = nil
    @Published public var userExpiresAt: String? = nil
    @Published public var authToken: String? = nil
    @Published public var errorMessage: String? = nil
    @Published public var isLoading: Bool = false

    private var sessionValidationTimer: Timer?

    private init() {
        self.serverURL = AppAuthManager.defaultServerURL
        UserDefaults.standard.set(AppAuthManager.defaultServerURL, forKey: serverUrlDefaultsKey)

        // Tự động khôi phục phiên đăng nhập đã lưu (Ghi nhớ đăng nhập)
        restoreSavedSession()

        // Mỗi lần mở lại app từ nền -> kiểm tra lại online với server
        NotificationCenter.default.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            self?.validateSessionOnline()
        }

        // Kiểm tra định kỳ mỗi 45 giây khi đang mở app (Admin xóa tài khoản / xóa máy là đá ra ngay)
        sessionValidationTimer = Timer.scheduledTimer(withTimeInterval: 45.0, repeats: true) { [weak self] _ in
            guard let self = self, self.isAuthenticated else { return }
            self.validateSessionOnline()
        }
    }

    deinit {
        sessionValidationTimer?.invalidate()
    }

    /// Khôi phục phiên đăng nhập từ iOS Keychain
    public func restoreSavedSession() {
        guard let savedToken = KeychainManager.shared.load(key: tokenKeychainKey), !savedToken.isEmpty else {
            self.isAuthenticated = false
            return
        }

        let savedUser = UserDefaults.standard.string(forKey: usernameDefaultsKey)
        let savedUserId = UserDefaults.standard.string(forKey: userIdDefaultsKey)
        let savedExpires = UserDefaults.standard.string(forKey: expiresDefaultsKey)

        // Kiểm tra xem hạn dùng đã quá hạn chưa nếu có thông tin
        if let expStr = savedExpires, let expDate = ISO8601DateFormatter().date(from: expStr) {
            if expDate < Date() {
                // Đã hết hạn -> xóa phiên và yêu cầu login lại
                logout()
                self.errorMessage = "Phiên đăng nhập đã hết hạn. Vui lòng đăng nhập lại!"
                return
            }
        }

        self.authToken = savedToken
        self.currentUsername = savedUser
        self.currentUserId = savedUserId
        self.userExpiresAt = savedExpires
        self.isAuthenticated = true

        // Trì hoãn sang chu kỳ main runloop kế tiếp để hoàn tất init() singleton (tránh deadlock dispatch_once)
        DispatchQueue.main.async { [weak self] in
            guard let self = self else { return }
            self.validateSessionOnline()
            LicenseService.shared.syncLicenseStatusFromServer(serverUrl: self.serverURL, authToken: savedToken)
        }
    }

    /// Kiểm tra online với server (GET /api/auth/me) giống app Live.
    /// - Server trả 401/403/404 (tài khoản bị xóa, token vô hiệu, hết hạn) -> đăng xuất + xóa bản quyền.
    /// - Nếu tài khoản USER nhưng máy này đã bị Admin gỡ khỏi danh sách devices -> đăng xuất + khóa giọng nói ngay.
    public func validateSessionOnline() {
        guard let token = self.authToken, !token.isEmpty else { return }
        let clean = AppAuthManager.normalizeURL(serverURL)
        guard let url = URL(string: "\(clean)/api/auth/me") else { return }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalAndRemoteCacheData, timeoutInterval: 8.0)
        request.httpMethod = "GET"
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")

        URLSession.shared.dataTask(with: request) { [weak self] data, response, error in
            guard let self = self, error == nil, let http = response as? HTTPURLResponse else { return }
            DispatchQueue.main.async {
                if [401, 403, 404].contains(http.statusCode) {
                    self.logout()
                    self.errorMessage = "Tài khoản không còn hiệu lực. Vui lòng đăng nhập lại!"
                    return
                }
                guard http.statusCode == 200, let data = data,
                      let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                      let user = json["user"] as? [String: Any] else { return }

                // Kiểm tra thiết bị hiện tại có còn trong danh sách devices trên Server không (Admin Reset/Xóa máy)
                let role = (user["role"] as? String ?? "USER").uppercased()
                if role != "ADMIN", let devices = user["devices"] as? [[String: Any]] {
                    let myUuid = DeviceIdentityService.shared.getOrCreateHardwareUUID()
                    let myFpNorm = Self.normalizeFingerprintForMatch(DeviceIdentityService.shared.getDeviceFingerprint())
                    let stillBound = devices.contains { dev in
                        if let devUuid = dev["deviceUuid"] as? String, devUuid == myUuid {
                            return true
                        }
                        if let devFp = dev["deviceFingerprint"] as? String,
                           !devFp.isEmpty,
                           Self.normalizeFingerprintForMatch(devFp) == myFpNorm {
                            return true
                        }
                        return false
                    }
                    if !stillBound {
                        self.logout()
                        self.errorMessage = "Thiết bị này đã bị Admin gỡ khỏi tài khoản. Vui lòng đăng nhập lại!"
                        return
                    }
                }

                var didUpdateIdentity = false
                if let uid = user["id"] as? String, !uid.isEmpty, uid != self.currentUserId {
                    self.currentUserId = uid
                    UserDefaults.standard.set(uid, forKey: self.userIdDefaultsKey)
                    didUpdateIdentity = true
                }
                if let exp = user["expiresAt"] as? String {
                    self.userExpiresAt = exp
                    UserDefaults.standard.set(exp, forKey: self.expiresDefaultsKey)
                }
                if let uname = user["username"] as? String, uname != self.currentUsername {
                    LicenseService.shared.clearLicenseIfOwnerMismatch(currentUser: uname)
                    self.currentUsername = uname
                    UserDefaults.standard.set(uname, forKey: self.usernameDefaultsKey)
                    didUpdateIdentity = true
                }
                if didUpdateIdentity {
                    NotificationCenter.default.post(name: .appAuthSessionUpdated, object: nil)
                }

                // Đồng bộ luôn trạng thái Key giọng nói trực tiếp từ Server
                LicenseService.shared.syncLicenseStatusFromServer(serverUrl: clean)
            }
        }.resume()
    }

    private static func normalizeFingerprintForMatch(_ raw: String) -> String {
        return raw.uppercased().filter { $0.isASCII && ($0.isLetter || $0.isNumber) }
    }

    public static func normalizeURL(_ raw: String) -> String {
        var clean = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if clean.isEmpty { return clean }
        if !clean.hasPrefix("http://") && !clean.hasPrefix("https://") {
            clean = "http://\(clean)"
        }
        while clean.hasSuffix("/") {
            clean.removeLast()
        }
        return clean
    }

    /// Đăng nhập tài khoản, gửi định danh phần cứng máy lên Server (Tối đa 2 máy Nhập)
    public func login(username: String, password: String, completion: @escaping (Bool) -> Void) {
        let cleanUsername = username.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanPassword = password.trimmingCharacters(in: .whitespacesAndNewlines)

        guard !cleanUsername.isEmpty, !cleanPassword.isEmpty else {
            self.errorMessage = "Vui lòng nhập đầy đủ Tài khoản và Mật khẩu."
            completion(false)
            return
        }

        let cleanServer = AppAuthManager.normalizeURL(self.serverURL)
        guard let url = URL(string: "\(cleanServer)/api/auth/login") else {
            self.errorMessage = "Địa chỉ Server URL không hợp lệ."
            completion(false)
            return
        }

        self.isLoading = true
        self.errorMessage = nil

        let deviceUuid = DeviceIdentityService.shared.getOrCreateHardwareUUID()
        let deviceFingerprint = DeviceIdentityService.shared.getDeviceFingerprint()
        let deviceModel = DeviceIdentityService.shared.getDeviceModelName()

        let payload: [String: Any] = [
            "username": cleanUsername,
            "password": cleanPassword,
            "platform": "mobile",
            "appType": "APP_INPUT",
            "deviceUuid": deviceUuid,
            "deviceFingerprint": deviceFingerprint,
            "deviceModel": deviceModel
        ]

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 10.0
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try? JSONSerialization.data(withJSONObject: payload)

        URLSession.shared.dataTask(with: request) { [weak self] data, response, error in
            guard let self = self else { return }

            DispatchQueue.main.async {
                self.isLoading = false

                if let error = error {
                    self.errorMessage = "Không thể kết nối máy chủ: \(error.localizedDescription)"
                    completion(false)
                    return
                }

                guard let data = data, let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                    self.errorMessage = "Dữ liệu máy chủ trả về không hợp lệ."
                    completion(false)
                    return
                }

                if let errStr = json["error"] as? String {
                    self.errorMessage = errStr
                    completion(false)
                    return
                }

                guard let token = json["token"] as? String, let user = json["user"] as? [String: Any] else {
                    self.errorMessage = "Đăng nhập thất bại. Thiếu token xác thực."
                    completion(false)
                    return
                }

                let username = user["username"] as? String ?? cleanUsername
                let userId = user["id"] as? String
                let expiresAt = user["expiresAt"] as? String

                LicenseService.shared.clearLicenseIfOwnerMismatch(currentUser: username)
                self.authToken = token
                self.currentUsername = username
                self.currentUserId = userId
                self.userExpiresAt = expiresAt
                self.isAuthenticated = true
                self.errorMessage = nil

                // Ghi nhớ phiên đăng nhập an toàn vào iOS Keychain & UserDefaults
                KeychainManager.shared.save(key: self.tokenKeychainKey, value: token)
                UserDefaults.standard.set(username, forKey: self.usernameDefaultsKey)
                if let uid = userId {
                    UserDefaults.standard.set(uid, forKey: self.userIdDefaultsKey)
                }
                if let exp = expiresAt {
                    UserDefaults.standard.set(exp, forKey: self.expiresDefaultsKey)
                }

                // KHÔNG lưu token bản quyền cục bộ vào Keychain — luôn hỏi trạng thái sống từ Server
                // Nếu máy đã kích hoạt trên Server -> mở khóa và hỏi luôn quyền Micro + Giọng nói nếu chưa cấp
                LicenseService.shared.syncLicenseStatusFromServer(
                    serverUrl: cleanServer,
                    promptPermissionsIfActive: true
                )

                NotificationCenter.default.post(name: .appAuthSessionUpdated, object: nil)
                completion(true)
            }
        }.resume()
    }

    /// Đăng xuất và xóa phiên đăng nhập đã lưu
    public func logout() {
        self.authToken = nil
        self.currentUsername = nil
        self.currentUserId = nil
        self.userExpiresAt = nil
        self.isAuthenticated = false
        self.errorMessage = nil

        KeychainManager.shared.delete(key: tokenKeychainKey)
        UserDefaults.standard.removeObject(forKey: usernameDefaultsKey)
        UserDefaults.standard.removeObject(forKey: userIdDefaultsKey)
        UserDefaults.standard.removeObject(forKey: expiresDefaultsKey)
        LicenseService.shared.clearLicense()
    }
}
