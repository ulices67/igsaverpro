import Foundation
import UIKit
import Photos
import Security
import Combine
import CryptoKit
import WebKit

@MainActor
class APIClient: ObservableObject {
    private var serverURL = APIClient.cloudWorkerURL
    private var installationToken: String?
    @Published private(set) var isServiceAvailable = false
    @Published var sessionStatus = SessionStatus(logged_in: false, user_id: nil, username: nil, session_file_exists: false)
    @Published var isLoading = false
    @Published var errorMessage: String?
    @Published var toastMessage: String?
    @Published var savedAccounts: [SavedLoginAccount] = []
    @Published var storyHistory: [StoryHistoryEntry] = []
    @Published var autoSaveViewedStories: Bool = true
    @Published var useLocalIPDirectMode: Bool = true
    @Published var vaultUsername: String = ""
    @Published var isVaultSyncing: Bool = false
    static let cloudWorkerURL = "https://igsaver-cloud.societext.workers.dev"
    static let fallbackOriginURL = "https://igsaver-origin.onrender.com"

    private static let sessionKeyService = "com.igsaverpro.auth"
    private static let sessionKeyAccount = "instagram_sessionid"
    private static let sessionStatusDefaultsKey = "ig_cached_session_status"
    private static let savedAccountsDefaultsKey = "ig_saved_login_accounts"
    private static let storyHistoryDefaultsKey = "ig_story_history_v1"
    private static let autoSaveStoriesDefaultsKey = "ig_auto_save_viewed_stories"
    private static let localIPModeDefaultsKey = "ig_use_local_ip_direct_mode"
    private static let webCookiesDefaultsKey = "ig_web_cookies_jar_v1"
    private static let vaultUsernameKey = "ig_vault_username"
    private static let vaultSyncTokenKey = "ig_vault_sync_token"

    // Caché en memoria para perfiles (0ms respuesta instantánea al re-visitar)
    private var profileCache: [String: (response: ResolveResponse, timestamp: Date)] = [:]

    init() {
        // Old saved tunnels must never override the production endpoint.
        UserDefaults.standard.removeObject(forKey: "ig_server_url")

        // Caché de alto rendimiento (50MB RAM + 250MB Disco) para imágenes y medios
        let memoryCap = 50 * 1024 * 1024
        let diskCap = 250 * 1024 * 1024
        URLCache.shared = URLCache(memoryCapacity: memoryCap, diskCapacity: diskCap, diskPath: "igsaver_url_cache")

        do {
            installationToken = try Self.loadInstallationToken()
        } catch {
            errorMessage = "No se pudo preparar la conexión segura. Desbloquea el iPhone y vuelve a abrir la app."
        }

        // Cargar cuentas guardadas
        self.savedAccounts = Self.loadSavedAccounts()

        // Cargar historial de historias y modo guardado automático (activo por defecto)
        self.storyHistory = Self.loadStoryHistory()
        if UserDefaults.standard.object(forKey: Self.autoSaveStoriesDefaultsKey) == nil {
            UserDefaults.standard.set(true, forKey: Self.autoSaveStoriesDefaultsKey)
            self.autoSaveViewedStories = true
        } else {
            self.autoSaveViewedStories = UserDefaults.standard.bool(forKey: Self.autoSaveStoriesDefaultsKey)
        }
        if UserDefaults.standard.object(forKey: Self.localIPModeDefaultsKey) == nil {
            UserDefaults.standard.set(true, forKey: Self.localIPModeDefaultsKey)
            self.useLocalIPDirectMode = true
        } else {
            self.useLocalIPDirectMode = UserDefaults.standard.bool(forKey: Self.localIPModeDefaultsKey)
        }
        self.vaultUsername = UserDefaults.standard.string(forKey: Self.vaultUsernameKey) ?? ""
        Task {
            _ = await self.relinkSessionSilentlyFromDevice(showToast: false)
            await self.syncStoryHistoryWithServer()
        }

        // Cargar inmediatamente la sesión activa para inicio instantáneo (0s espera)
        if let cached = Self.loadCachedSessionStatus(), cached.logged_in {
            self.sessionStatus = cached
            self.isServiceAvailable = true
        } else if let first = self.savedAccounts.first {
            let restored = SessionStatus(
                logged_in: true,
                user_id: nil,
                username: first.username,
                session_file_exists: true
            )
            self.sessionStatus = restored
            Self.saveCachedSessionStatus(restored)
            Self.saveSessionId(first.sessionid)
            self.isServiceAvailable = true
        }
    }

    private static let sessionFallbackDefaultsKey = "ig_sessionid_fallback"
    private static let installationTokenKey = "ig_installation_token_fallback"

    static func saveSessionId(_ sessionid: String) {
        let trimmed = sessionid.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        UserDefaults.standard.set(trimmed, forKey: sessionFallbackDefaultsKey)

        guard let data = trimmed.data(using: .utf8) else { return }
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: sessionKeyService,
            kSecAttrAccount as String: sessionKeyAccount
        ]
        SecItemDelete(query as CFDictionary)
        var attributes = query
        attributes[kSecValueData as String] = data
        attributes[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        _ = SecItemAdd(attributes as CFDictionary, nil)
    }

    static func loadSavedSessionId() -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: sessionKeyService,
            kSecAttrAccount as String: sessionKeyAccount,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        if status == errSecSuccess, let data = item as? Data, let sid = String(data: data, encoding: .utf8) {
            let trimmed = sid.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty { return trimmed }
        }
        return UserDefaults.standard.string(forKey: sessionFallbackDefaultsKey)
    }

    static func deleteSavedSessionId() {
        UserDefaults.standard.removeObject(forKey: sessionFallbackDefaultsKey)
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: sessionKeyService,
            kSecAttrAccount as String: sessionKeyAccount
        ]
        SecItemDelete(query as CFDictionary)
    }

    static func saveCachedSessionStatus(_ status: SessionStatus) {
        if let data = try? JSONEncoder().encode(status) {
            UserDefaults.standard.set(data, forKey: sessionStatusDefaultsKey)
        }
    }

    static func loadCachedSessionStatus() -> SessionStatus? {
        guard let data = UserDefaults.standard.data(forKey: sessionStatusDefaultsKey),
              let status = try? JSONDecoder().decode(SessionStatus.self, from: data) else {
            return nil
        }
        return status
    }

    static func clearCachedSessionStatus() {
        UserDefaults.standard.removeObject(forKey: sessionStatusDefaultsKey)
    }

    // MARK: - Helpers de Identidad
    static func isPlaceholderUsername(_ name: String?) -> Bool {
        guard let name = name?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty else { return true }
        if name.hasPrefix("user_") {
            let suffix = name.dropFirst(5)
            return !suffix.isEmpty && suffix.allSatisfy(\.isNumber)
        }
        return false
    }

    static func extractUserId(fromSessionId sid: String) -> String? {
        let decoded = sid.removingPercentEncoding ?? sid
        let prefix = decoded.prefix(while: \.isNumber)
        return prefix.isEmpty ? nil : String(prefix)
    }

    // MARK: - Multi-Cuenta (Cuentas Guardadas)
    static func loadSavedAccounts() -> [SavedLoginAccount] {
        guard let data = UserDefaults.standard.data(forKey: savedAccountsDefaultsKey),
              var list = try? JSONDecoder().decode([SavedLoginAccount].self, from: data) else {
            // Migración automática si ya existía sesión en Keychain
            if let sid = loadSavedSessionId(), let cached = loadCachedSessionStatus(), let uname = cached.username, cached.logged_in {
                let first = SavedLoginAccount(
                    username: uname,
                    sessionid: sid,
                    full_name: uname,
                    profile_pic_url: "",
                    dateAdded: Date()
                )
                saveSavedAccounts([first])
                return [first]
            }
            return []
        }
        // Limpiar cuentas placeholder (user_<digits>) si existe la cuenta real con el mismo user ID
        let realUserIds = Set(list.compactMap { acc -> String? in
            guard !isPlaceholderUsername(acc.username) else { return nil }
            return extractUserId(fromSessionId: acc.sessionid)
        })
        let cleaned = list.filter { acc in
            if isPlaceholderUsername(acc.username), let uid = extractUserId(fromSessionId: acc.sessionid), realUserIds.contains(uid) {
                return false
            }
            return true
        }
        if cleaned.count != list.count {
            list = cleaned
            saveSavedAccounts(list)
        }
        return list
    }

    static func saveSavedAccounts(_ accounts: [SavedLoginAccount]) {
        if let data = try? JSONEncoder().encode(accounts) {
            UserDefaults.standard.set(data, forKey: savedAccountsDefaultsKey)
        }
    }

    func addOrUpdateSavedAccount(username: String, sessionid: String, fullName: String = "", profilePic: String = "") {
        var list = Self.loadSavedAccounts()
        let cleanUname = username.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: "@", with: "")
        let incomingUid = Self.extractUserId(fromSessionId: sessionid)

        // Si el username recibido es placeholder (user_12345) y ya existe una cuenta real para este uid, no la sobrescribimos ni duplicamos
        if Self.isPlaceholderUsername(cleanUname), let uid = incomingUid,
           let existingRealIdx = list.firstIndex(where: { !Self.isPlaceholderUsername($0.username) && Self.extractUserId(fromSessionId: $0.sessionid) == uid }) {
            let existing = list[existingRealIdx]
            list[existingRealIdx] = SavedLoginAccount(
                username: existing.username,
                sessionid: sessionid,
                full_name: existing.full_name,
                profile_pic_url: profilePic.isEmpty ? existing.profile_pic_url : profilePic,
                dateAdded: Date()
            )
            Self.saveSavedAccounts(list)
            DispatchQueue.main.async {
                self.savedAccounts = list
            }
            return
        }

        // Si llega una cuenta real, eliminamos cualquier placeholder antiguo para ese mismo uid
        if !Self.isPlaceholderUsername(cleanUname), let uid = incomingUid {
            list.removeAll { Self.isPlaceholderUsername($0.username) && Self.extractUserId(fromSessionId: $0.sessionid) == uid }
        }

        let finalFullName = fullName.isEmpty ? cleanUname : fullName

        if let idx = list.firstIndex(where: { $0.id == cleanUname.lowercased() }) {
            list[idx] = SavedLoginAccount(
                username: cleanUname,
                sessionid: sessionid,
                full_name: finalFullName,
                profile_pic_url: profilePic.isEmpty ? list[idx].profile_pic_url : profilePic,
                dateAdded: Date()
            )
        } else {
            let newAcc = SavedLoginAccount(
                username: cleanUname,
                sessionid: sessionid,
                full_name: finalFullName,
                profile_pic_url: profilePic,
                dateAdded: Date()
            )
            list.insert(newAcc, at: 0)
        }
        Self.saveSavedAccounts(list)
        DispatchQueue.main.async {
            self.savedAccounts = list
        }
    }

    func switchToAccount(_ account: SavedLoginAccount) async {
        isLoading = true
        defer { isLoading = false }

        profileCache.removeAll()

        // 1. Cambio visual optimista instantáneo (0ms)
        let updatedStatus = SessionStatus(
            logged_in: true,
            user_id: nil,
            username: account.username,
            session_file_exists: true
        )
        self.sessionStatus = updatedStatus
        Self.saveCachedSessionStatus(updatedStatus)
        Self.saveSessionId(account.sessionid)

        // 2. Mover la cuenta al inicio
        var list = Self.loadSavedAccounts()
        list.removeAll { $0.id == account.id }
        var updatedAccount = account
        updatedAccount.dateAdded = Date()
        list.insert(updatedAccount, at: 0)
        Self.saveSavedAccounts(list)
        self.savedAccounts = list

        // 3. Sincronizar backend con la sesión enviando el username conocido para evitar fallback user_...
        do {
            let payload = LoginPayload(
                username: Self.isPlaceholderUsername(account.username) ? nil : account.username,
                password: nil,
                verification_code: nil,
                sessionid: account.sessionid
            )
            _ = try await login(payload: payload)
            let activeName = Self.isPlaceholderUsername(self.sessionStatus.username) ? account.username : (self.sessionStatus.username ?? account.username)
            toastMessage = "✅ Conectado a @\(activeName)"
        } catch {
            // Mantenemos la sesión local seleccionada para que las siguientes peticiones usen X-Instagram-Session
            toastMessage = "✅ Cambiado a @\(account.username)"
        }
    }

    func removeSavedAccount(_ account: SavedLoginAccount) async {
        var list = Self.loadSavedAccounts()
        list.removeAll { $0.id == account.id }
        Self.saveSavedAccounts(list)
        self.savedAccounts = list

        // Si la cuenta eliminada era la activa actual
        if sessionStatus.username?.lowercased() == account.username.lowercased() {
            if let next = list.first {
                await switchToAccount(next)
            } else {
                await logout()
            }
        }
    }

    private static func loadInstallationToken() throws -> String {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: "com.igsaverpro.connection",
            kSecAttrAccount as String: "installation"
        ]
        var read = query
        read[kSecReturnData as String] = true
        read[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        let result = SecItemCopyMatching(read as CFDictionary, &item)
        if result == errSecSuccess, let data = item as? Data,
           let token = String(data: data, encoding: .utf8) {
            UserDefaults.standard.set(token, forKey: installationTokenKey)
            return token
        }
        if let stored = UserDefaults.standard.string(forKey: installationTokenKey), !stored.isEmpty {
            return stored
        }
        var bytes = [UInt8](repeating: 0, count: 32)
        let generatedToken: String
        if SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes) == errSecSuccess {
            generatedToken = bytes.map { String(format: "%02x", $0) }.joined()
        } else {
            generatedToken = UUID().uuidString.replacingOccurrences(of: "-", with: "") + UUID().uuidString.replacingOccurrences(of: "-", with: "")
        }
        var add = query
        add[kSecValueData as String] = Data(generatedToken.utf8)
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        _ = SecItemAdd(add as CFDictionary, nil)
        UserDefaults.standard.set(generatedToken, forKey: installationTokenKey)
        return generatedToken
    }

    private func requestData(for request: URLRequest) async throws -> (Data, URLResponse) {
        guard let token = installationToken else {
            throw NSError(domain: "IGSaver", code: 401, userInfo: [NSLocalizedDescriptionKey:
                "No se pudo acceder a la conexión segura. Vuelve a abrir la app."])
        }
        var authenticated = request
        authenticated.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        let reqPath = authenticated.url?.path ?? ""
        let isAuthMutation = reqPath.hasSuffix("/api/login") || reqPath.hasSuffix("/api/logout")
        let isHistorySync = reqPath.hasSuffix("/api/story-history")
        if !isAuthMutation, let sid = Self.loadSavedSessionId(), !sid.isEmpty {
            if isHistorySync {
                // Solo enviamos el ID numérico para correspondencia del historial, nunca la cookie secreta sessionid
                if let uid = Self.extractUserId(fromSessionId: sid), !uid.isEmpty {
                    authenticated.setValue(uid, forHTTPHeaderField: "X-Instagram-Session")
                }
            } else {
                authenticated.setValue(sid, forHTTPHeaderField: "X-Instagram-Session")
                if let originalURL = authenticated.url,
                   var comps = URLComponents(url: originalURL, resolvingAgainstBaseURL: false) {
                    var items = comps.queryItems ?? []
                    if !items.contains(where: { $0.name == "sessionid" }) {
                        items.append(URLQueryItem(name: "sessionid", value: sid))
                        comps.queryItems = items
                        authenticated.url = comps.url
                    }
                }
            }
        }
        authenticated.cachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        // A sleeping cloud container needs time to start.
        authenticated.timeoutInterval = 90
        func swappedToFallback(_ req: URLRequest) -> URLRequest? {
            guard serverURL != APIClient.fallbackOriginURL,
                  let raw = req.url?.absoluteString,
                  raw.hasPrefix(APIClient.cloudWorkerURL) else { return nil }
            let nextRaw = raw.replacingOccurrences(of: APIClient.cloudWorkerURL, with: APIClient.fallbackOriginURL)
            guard let nextURL = URL(string: nextRaw) else { return nil }
            var copy = req
            copy.url = nextURL
            serverURL = APIClient.fallbackOriginURL
            return copy
        }

        do {
            var result = try await URLSession.shared.data(for: authenticated)
            guard var response = result.1 as? HTTPURLResponse else { throw URLError(.badServerResponse) }
            if (response.statusCode == 429 || response.statusCode == 502 || response.statusCode == 503 || response.statusCode == 504),
               let fallbackReq = swappedToFallback(authenticated) {
                let retryResult = try await URLSession.shared.data(for: fallbackReq)
                if let retryHttp = retryResult.1 as? HTTPURLResponse {
                    result = retryResult
                    response = retryHttp
                }
            }
            if !(200..<300).contains(response.statusCode) {
                if response.statusCode == 429 || response.statusCode == 502 || response.statusCode == 503 || response.statusCode == 504 { isServiceAvailable = false }
                let detail = (try? JSONDecoder().decode(LoginResponse.self, from: result.0))?.detail
                let message = (detail != nil && !detail!.isEmpty)
                    ? detail!
                    : (response.statusCode >= 500
                        ? "El servicio no está disponible temporalmente. Inténtalo de nuevo en unos momentos."
                        : "No se pudo completar la operación.")
                throw NSError(domain: "IGSaver", code: response.statusCode,
                              userInfo: [NSLocalizedDescriptionKey: message])
            }
            isServiceAvailable = true
            return result
        } catch let error as URLError {
            if error.code != .notConnectedToInternet, error.code != .cancelled, let fallbackReq = swappedToFallback(authenticated) {
                do {
                    let retryResult = try await URLSession.shared.data(for: fallbackReq)
                    if let retryHttp = retryResult.1 as? HTTPURLResponse, (200..<300).contains(retryHttp.statusCode) {
                        isServiceAvailable = true
                        return retryResult
                    }
                } catch {}
            }
            isServiceAvailable = false
            let message = error.code == .notConnectedToInternet
                ? "No hay conexión a internet. Revisa el Wi-Fi o tus datos móviles."
                : "No se pudo conectar con el servicio. Inténtalo de nuevo en unos momentos."
            throw NSError(domain: "IGSaver", code: error.errorCode,
                          userInfo: [NSLocalizedDescriptionKey: message])
        }
    }

    func proxyURL(for rawURL: String, filename: String = "media.jpg") -> URL? {
        guard installationToken != nil,
              var comps = URLComponents(string: "\(serverURL)/api/proxy-file") else { return nil }
        comps.queryItems = [
            URLQueryItem(name: "file_url", value: rawURL),
            URLQueryItem(name: "filename", value: filename),
            URLQueryItem(name: "access_token", value: installationToken)
        ]
        return comps.url
    }

    func checkStatus(silent: Bool = false) async {
        if useLocalIPDirectMode {
            let ok = await relinkSessionSilentlyFromDevice(showToast: false)
            if ok {
                self.isServiceAvailable = true
                return
            }
            if let sid = Self.loadSavedSessionId(), !sid.isEmpty {
                let uid = Self.extractUserId(fromSessionId: sid)
                let uname = self.sessionStatus.username
                    ?? self.savedAccounts.first(where: { Self.extractUserId(fromSessionId: $0.sessionid) == uid })?.username
                    ?? "usuario"
                let kept = SessionStatus(logged_in: true, user_id: uid, username: uname, session_file_exists: true)
                self.sessionStatus = kept
                Self.saveCachedSessionStatus(kept)
                self.isServiceAvailable = true
                return
            }
            self.isServiceAvailable = true
            return
        }
        guard let url = URL(string: "\(serverURL)/api/status") else { return }
        do {
            let (data, _) = try await requestData(for: URLRequest(url: url))
            let status = try JSONDecoder().decode(SessionStatus.self, from: data)
            if status.logged_in {
                var resolvedStatus = status
                if Self.isPlaceholderUsername(status.username) {
                    if let current = self.sessionStatus.username, !Self.isPlaceholderUsername(current) {
                        resolvedStatus = SessionStatus(logged_in: true, user_id: status.user_id, username: current, session_file_exists: status.session_file_exists)
                    } else if let sid = Self.loadSavedSessionId(), let uid = Self.extractUserId(fromSessionId: sid),
                              let match = self.savedAccounts.first(where: { !Self.isPlaceholderUsername($0.username) && Self.extractUserId(fromSessionId: $0.sessionid) == uid }) {
                        resolvedStatus = SessionStatus(logged_in: true, user_id: status.user_id, username: match.username, session_file_exists: status.session_file_exists)
                    }
                }
                self.sessionStatus = resolvedStatus
                Self.saveCachedSessionStatus(resolvedStatus)
                self.isServiceAvailable = true
            } else if let savedSid = Self.loadSavedSessionId(), !savedSid.isEmpty {
                // El contenedor en la nube se reinició o despertó en frío.
                // Restauramos la sesión en segundo plano con la cookie guardada en el Keychain.
                do {
                    let restorePayload = LoginPayload(username: nil, password: nil, verification_code: nil, sessionid: savedSid)
                    _ = try await self.loginSilent(payload: restorePayload)
                } catch let err as NSError where err.code == 400 || err.code == 401 {
                    // Solo borramos la cookie si el servidor confirmó explícitamente que la sesión expiró o es inválida
                    Self.deleteSavedSessionId()
                    Self.clearCachedSessionStatus()
                    self.sessionStatus = status
                } catch {
                    // En caso de fallo de red o servidor temporal, mantenemos la sesión guardada localmente
                    print("Aviso: Error temporal al restaurar sesión en segundo plano: \(error.localizedDescription)")
                }
            } else {
                self.sessionStatus = status
                Self.clearCachedSessionStatus()
            }
        } catch {
            if !silent {
                isServiceAvailable = false
                errorMessage = error.localizedDescription
            }
        }
    }

    private func loginSilent(payload: LoginPayload) async throws {
        guard let url = URL(string: "\(serverURL)/api/login") else { return }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try JSONEncoder().encode(payload)

        let (data, response) = try await requestData(for: req)
        guard let httpResp = response as? HTTPURLResponse, httpResp.statusCode == 200 else {
            throw URLError(.userAuthenticationRequired)
        }
        let decoded = try JSONDecoder().decode(LoginResponse.self, from: data)
        let restored = SessionStatus(
            logged_in: true,
            user_id: nil,
            username: decoded.username ?? sessionStatus.username,
            session_file_exists: true
        )
        self.sessionStatus = restored
        Self.saveCachedSessionStatus(restored)
        self.isServiceAvailable = true
        if let sid = payload.sessionid ?? decoded.sessionid, !sid.isEmpty {
            Self.saveSessionId(sid)
        }
    }

    func login(payload: LoginPayload) async throws -> String {
        guard let url = URL(string: "\(serverURL)/api/login") else {
            throw URLError(.badURL)
        }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try JSONEncoder().encode(payload)

        let (data, response) = try await requestData(for: req)
        let decoded = try JSONDecoder().decode(LoginResponse.self, from: data)
        if let httpResp = response as? HTTPURLResponse, httpResp.statusCode != 200 {
            throw NSError(domain: "IGLogin", code: httpResp.statusCode, userInfo: [
                NSLocalizedDescriptionKey: decoded.detail ?? "Error al iniciar sesión"
            ])
        }

        let sid = payload.sessionid ?? decoded.sessionid ?? ""
        let matchedSavedAccount: SavedLoginAccount? = {
            guard !sid.isEmpty, let uid = Self.extractUserId(fromSessionId: sid) else { return nil }
            return Self.loadSavedAccounts().first { !Self.isPlaceholderUsername($0.username) && Self.extractUserId(fromSessionId: $0.sessionid) == uid }
        }()
        let uname: String
        if let serverName = decoded.username, !Self.isPlaceholderUsername(serverName) {
            uname = serverName
        } else if let reqName = payload.username?.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: "@", with: ""), !reqName.isEmpty, !Self.isPlaceholderUsername(reqName) {
            uname = reqName
        } else if let saved = matchedSavedAccount {
            uname = saved.username
        } else if let cur = sessionStatus.username, !Self.isPlaceholderUsername(cur) {
            uname = cur
        } else {
            uname = decoded.username ?? "usuario"
        }
        let fullName = (!Self.isPlaceholderUsername(decoded.full_name) ? decoded.full_name : nil) ?? matchedSavedAccount?.full_name ?? uname
        let profilePic = (decoded.profile_pic_url?.isEmpty == false ? decoded.profile_pic_url : nil) ?? matchedSavedAccount?.profile_pic_url ?? ""

        if !sid.isEmpty {
            Self.saveSessionId(sid)
            addOrUpdateSavedAccount(
                username: uname,
                sessionid: sid,
                fullName: fullName,
                profilePic: profilePic
            )
        }

        let updated = SessionStatus(
            logged_in: true,
            user_id: nil,
            username: uname,
            session_file_exists: true
        )
        self.sessionStatus = updated
        Self.saveCachedSessionStatus(updated)
        self.isServiceAvailable = true

        await checkStatus(silent: true)
        return decoded.message ?? "Sesión iniciada"
    }

    func logout() async {
        Self.deleteSavedSessionId()
        Self.clearCachedSessionStatus()
        Self.saveSavedAccounts([])
        self.savedAccounts = []
        sessionStatus = SessionStatus(logged_in: false, user_id: nil, username: nil, session_file_exists: false)
        guard let url = URL(string: "\(serverURL)/api/logout") else { return }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        do {
            _ = try await requestData(for: req)
        } catch {
            // Local state already erased
        }
    }

    func searchAccounts(query: String) async throws -> [SearchUser] {
        if useLocalIPDirectMode {
            if let direct = try? await directSearchAccountsFromDevice(query: query), !direct.isEmpty {
                return direct
            }
            if await relinkSessionSilentlyFromDevice(showToast: false),
               let retry = try? await directSearchAccountsFromDevice(query: query), !retry.isEmpty {
                return retry
            }
        }
        do {
            return try await executeSearch(query: query)
        } catch {
            if let direct = try? await directSearchAccountsFromDevice(query: query), !direct.isEmpty {
                return direct
            }
            throw error
        }
    }

    private func executeSearch(query: String) async throws -> [SearchUser] {
        guard var comps = URLComponents(string: "\(serverURL)/api/search") else { return [] }
        comps.queryItems = [URLQueryItem(name: "q", value: query)]
        guard let url = comps.url else { return [] }

        var req = URLRequest(url: url)
        req.timeoutInterval = 15
        let (data, response) = try await requestData(for: req)
        if let http = response as? HTTPURLResponse, http.statusCode != 200 {
            let errObj = try? JSONDecoder().decode(LoginResponse.self, from: data)
            throw NSError(domain: "IGSearch", code: http.statusCode, userInfo: [
                NSLocalizedDescriptionKey: errObj?.detail ?? "Error al buscar cuentas"
            ])
        }
        let decoded = try JSONDecoder().decode(SearchResponse.self, from: data)
        return decoded.users
    }

    func getCachedProfile(for input: String) -> ResolveResponse? {
        let key = input.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard let item = profileCache[key] else { return nil }
        let hasContent = (item.response.posts?.isEmpty == false) || (item.response.highlights?.isEmpty == false)
        let ttl: TimeInterval = hasContent ? 300 : 5
        if Date().timeIntervalSince(item.timestamp) < ttl {
            return item.response
        }
        return nil
    }

    func setCachedProfile(for input: String, response: ResolveResponse) {
        let key = input.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        profileCache[key] = (response, Date())
    }

    func clearAllCaches() {
        profileCache.removeAll()
        URLCache.shared.removeAllCachedResponses()
        toastMessage = "✅ Caché borrada correctamente."
    }

    func resolve(input: String, userId: String? = nil, forceRefresh: Bool = false) async throws -> ResolveResponse {
        if !forceRefresh, let cached = getCachedProfile(for: input) {
            return cached
        }
        if useLocalIPDirectMode, let uname = extractUsernameForDirectFallback(input) {
            do {
                let direct = try await directResolveProfileFromDevice(username: uname, knownUserId: userId)
                setCachedProfile(for: input, response: direct)
                return direct
            } catch {
                if await relinkSessionSilentlyFromDevice(showToast: false),
                   let retry = try? await directResolveProfileFromDevice(username: uname, knownUserId: userId) {
                    setCachedProfile(for: input, response: retry)
                    return retry
                }
                // Si el modo local falla (p. ej. 403/429), caer automáticamente al servidor en la nube
                if let cloud = try? await executeResolve(input: input, userId: userId, forceRefresh: forceRefresh) {
                    return cloud
                }
                throw error
            }
        }
        do {
            return try await executeResolve(input: input, userId: userId, forceRefresh: forceRefresh)
        } catch {
            if let uname = extractUsernameForDirectFallback(input),
               let direct = try? await directResolveProfileFromDevice(username: uname, knownUserId: userId) {
                setCachedProfile(for: input, response: direct)
                return direct
            }
            throw error
        }
    }

    private func executeResolve(input: String, userId: String? = nil, forceRefresh: Bool = false) async throws -> ResolveResponse {
        let key = input.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if !forceRefresh, let cached = getCachedProfile(for: input) {
            return cached
        }

        guard var comps = URLComponents(string: "\(serverURL)/api/resolve") else {
            throw URLError(.badURL)
        }
        var queryItems = [URLQueryItem(name: "url", value: input)]
        if let uid = userId, !uid.isEmpty {
            queryItems.append(URLQueryItem(name: "user_id", value: uid))
        }
        comps.queryItems = queryItems
        guard let url = comps.url else { throw URLError(.badURL) }

        var req = URLRequest(url: url)
        req.timeoutInterval = 25
        let (data, response) = try await requestData(for: req)
        if let http = response as? HTTPURLResponse, http.statusCode != 200 {
            let errObj = try? JSONDecoder().decode(LoginResponse.self, from: data)
            throw NSError(domain: "IGResolve", code: http.statusCode, userInfo: [
                NSLocalizedDescriptionKey: errObj?.detail ?? "No se pudo obtener el contenido"
            ])
        }
        let decoded = try JSONDecoder().decode(ResolveResponse.self, from: data)
        setCachedProfile(for: input, response: decoded)
        return decoded
    }

    func fetchHighlight(pk: String) async throws -> HighlightDetailResponse {
        if useLocalIPDirectMode {
            if let direct = try? await directFetchHighlightFromDevice(pk: pk) {
                return direct
            }
            if await relinkSessionSilentlyFromDevice(showToast: false),
               let retry = try? await directFetchHighlightFromDevice(pk: pk) {
                return retry
            }
        }
        do {
            return try await executeFetchHighlight(pk: pk)
        } catch {
            if let direct = try? await directFetchHighlightFromDevice(pk: pk) {
                return direct
            }
            throw error
        }
    }

    private func executeFetchHighlight(pk: String) async throws -> HighlightDetailResponse {
        let cleanPK = pk.filter(\.isNumber)
        guard !cleanPK.isEmpty,
              let url = URL(string: "\(serverURL)/api/highlight/\(cleanPK)") else {
            throw URLError(.badURL)
        }
        var req = URLRequest(url: url)
        req.timeoutInterval = 25
        let (data, _) = try await requestData(for: req)
        return try JSONDecoder().decode(HighlightDetailResponse.self, from: data)
    }

    func fetchMorePosts(userId: String, username: String, cursor: String) async throws -> MorePostsResponse {
        guard var comps = URLComponents(string: "\(serverURL)/api/user-posts/\(userId)") else {
            throw URLError(.badURL)
        }
        comps.queryItems = [
            URLQueryItem(name: "username", value: username),
            URLQueryItem(name: "cursor", value: cursor)
        ]
        guard let url = comps.url else { throw URLError(.badURL) }
        var req = URLRequest(url: url)
        req.timeoutInterval = 20
        let (data, _) = try await requestData(for: req)
        return try JSONDecoder().decode(MorePostsResponse.self, from: data)
    }

    func fetchFollowList(
        userId: String,
        type: String,
        cursor: String = "",
        query: String = "",
        amount: Int = 50
    ) async throws -> FollowListResponse {
        let endpoint = type == "following" ? "user-following" : "user-followers"
        guard var comps = URLComponents(string: "\(serverURL)/api/\(endpoint)/\(userId)") else {
            throw URLError(.badURL)
        }
        var items: [URLQueryItem] = [
            URLQueryItem(name: "amount", value: String(amount))
        ]
        if !cursor.isEmpty {
            items.append(URLQueryItem(name: "cursor", value: cursor))
        }
        if !query.isEmpty {
            items.append(URLQueryItem(name: "query", value: query))
        }
        comps.queryItems = items
        guard let url = comps.url else { throw URLError(.badURL) }
        var req = URLRequest(url: url)
        req.timeoutInterval = 25
        let (data, _) = try await requestData(for: req)
        return try JSONDecoder().decode(FollowListResponse.self, from: data)
    }

    /// Descarga un recurso multimedia (foto o video de historia/destacada) a caché local con extensión real (.mp4/.jpg).
    /// Intenta primero descarga directa desde CDN de Instagram (sigue redirecciones 302 rápido) y usa el proxy de respaldo.
    func downloadMediaToCache(rawURL: String, filename: String = "media", expectVideo: Bool) async throws -> URL {
        let clean = rawURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty, clean != "None" else {
            throw URLError(.badURL)
        }

        let cacheDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("ig_story_cache", isDirectory: true)
        try? FileManager.default.createDirectory(at: cacheDir, withIntermediateDirectories: true)

        let hash = SHA256.hash(data: Data(clean.utf8)).map { String(format: "%02x", $0) }.joined()
        let ext = expectVideo ? "mp4" : "jpg"
        let cachedURL = cacheDir.appendingPathComponent("\(hash).\(ext)")

        if let attrs = try? FileManager.default.attributesOfItem(atPath: cachedURL.path),
           let size = attrs[.size] as? Int, size > 512 {
            return cachedURL
        }

        if let directURL = URL(string: clean),
           let saved = await fetchAndStoreMedia(from: directURL, cachedURL: cachedURL, cacheDir: cacheDir, ext: ext, expectVideo: expectVideo, useAuth: false) {
            return saved
        }

        if let proxiedURL = proxyURL(for: clean, filename: filename),
           let saved = await fetchAndStoreMedia(from: proxiedURL, cachedURL: cachedURL, cacheDir: cacheDir, ext: ext, expectVideo: expectVideo, useAuth: true) {
            return saved
        }

        throw NSError(domain: "IGSaverMedia", code: 502, userInfo: [
            NSLocalizedDescriptionKey: "No se pudo cargar el archivo multimedia. Inténtalo de nuevo."
        ])
    }

    private func fetchAndStoreMedia(
        from remoteURL: URL,
        cachedURL: URL,
        cacheDir: URL,
        ext: String,
        expectVideo: Bool,
        useAuth: Bool
    ) async -> URL? {
        var req = URLRequest(url: remoteURL)
        req.timeoutInterval = 35
        req.cachePolicy = .reloadIgnoringLocalCacheData
        req.setValue(
            "Mozilla/5.0 (iPhone; CPU iPhone OS 17_5 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.5 Mobile/15E148 Safari/604.1",
            forHTTPHeaderField: "User-Agent"
        )
        if useAuth, let token = installationToken {
            req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        }

        let tempURL: URL
        let resp: URLResponse
        do {
            (tempURL, resp) = try await URLSession.shared.download(for: req)
        } catch {
            return nil
        }
        guard let http = resp as? HTTPURLResponse,
              (200..<300).contains(http.statusCode) else {
            try? FileManager.default.removeItem(at: tempURL)
            return nil
        }

        let ct = (http.value(forHTTPHeaderField: "Content-Type") ?? "").lowercased()
        if ct.hasPrefix("application/json") || ct.hasPrefix("text/") {
            try? FileManager.default.removeItem(at: tempURL)
            return nil
        }

        guard let attrs = try? FileManager.default.attributesOfItem(atPath: tempURL.path),
              let size = attrs[.size] as? Int, size > 512 else {
            try? FileManager.default.removeItem(at: tempURL)
            return nil
        }

        let stagedURL = cacheDir.appendingPathComponent(UUID().uuidString + "." + ext)
        do {
            try FileManager.default.moveItem(at: tempURL, to: stagedURL)
            if !expectVideo && UIImage(contentsOfFile: stagedURL.path) == nil {
                try? FileManager.default.removeItem(at: stagedURL)
                return nil
            }
            if FileManager.default.fileExists(atPath: cachedURL.path) {
                try? FileManager.default.removeItem(at: stagedURL)
                return cachedURL
            }
            try FileManager.default.moveItem(at: stagedURL, to: cachedURL)
            return cachedURL
        } catch {
            try? FileManager.default.removeItem(at: tempURL)
            try? FileManager.default.removeItem(at: stagedURL)
            if FileManager.default.fileExists(atPath: cachedURL.path) {
                return cachedURL
            }
            return nil
        }
    }

    /// Descarga una foto o video desde Instagram y lo guarda directamente en el carrete de FOTOS de iOS
    func saveMediaToPhotos(item: StoryItem) async {
        do {
            let status = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
            guard status == .authorized || status == .limited else {
                self.errorMessage = "Permiso denegado para guardar en Fotos. Actívalo en Ajustes."
                return
            }

            let isVideo = item.media_type == "video"
            let cachedFile = try await downloadMediaToCache(
                rawURL: item.url,
                filename: item.filename,
                expectVideo: isVideo
            )
            let ext = isVideo ? "mp4" : "jpg"
            let targetURL = FileManager.default.temporaryDirectory
                .appendingPathComponent(UUID().uuidString + "." + ext)
            defer { try? FileManager.default.removeItem(at: targetURL) }
            try FileManager.default.copyItem(at: cachedFile, to: targetURL)

            try await PHPhotoLibrary.shared().performChanges {
                if isVideo {
                    PHAssetChangeRequest.creationRequestForAssetFromVideo(atFileURL: targetURL)
                } else {
                    PHAssetChangeRequest.creationRequestForAssetFromImage(atFileURL: targetURL)
                }
            }
            try? FileManager.default.removeItem(at: targetURL)
            self.toastMessage = "✅ Guardado en Fotos con éxito"
        } catch {
            if let networkError = error as? URLError {
                self.errorMessage = networkError.code == .notConnectedToInternet
                    ? "No hay conexión a internet. Revisa el Wi-Fi o tus datos móviles."
                    : "No se pudo descargar el archivo. Inténtalo de nuevo en unos momentos."
            } else {
                self.errorMessage = "Error al guardar en Fotos: \(error.localizedDescription)"
            }
        }
    }

    // MARK: - Conexión Directa en la Nube y Diagnóstico
    func pingCloudServers() async -> (gateway: Bool, backend: Bool, latencyMs: Int, message: String) {
        let startTime = CFAbsoluteTimeGetCurrent()
        var gwOk = false
        var beOk = false
        var latency = 0
        for base in [APIClient.cloudWorkerURL, APIClient.fallbackOriginURL] {
            guard let healthURL = URL(string: "\(base)/cloud-health") else { continue }
            do {
                var req = URLRequest(url: healthURL)
                req.timeoutInterval = 10
                req.setValue("Mozilla/5.0", forHTTPHeaderField: "User-Agent")
                let (data, resp) = try await URLSession.shared.data(for: req)
                if let http = resp as? HTTPURLResponse, http.statusCode == 200 {
                    gwOk = true
                    latency = Int((CFAbsoluteTimeGetCurrent() - startTime) * 1000)
                    serverURL = base
                    if let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                        if let beStatus = json["backend"] as? String {
                            beOk = (beStatus == "online")
                        } else if let origin = json["origin"] as? [String: Any], let ready = origin["ready"] as? Bool {
                            beOk = ready
                        }
                    }
                    if beOk { break }
                }
            } catch {
                print("[CloudHealth] Ping falló (\(base)): \(error)")
            }
        }

        if !beOk {
            if let statusURL = URL(string: "\(serverURL)/api/status") {
                do {
                    _ = try await self.requestData(for: URLRequest(url: statusURL))
                    beOk = true
                    latency = Int((CFAbsoluteTimeGetCurrent() - startTime) * 1000)
                } catch {
                    print("[StatusCheck] Fallback status falló: \(error)")
                }
            }
        }

        let msg = (gwOk && beOk)
            ? "Servidores en la nube conectados y activos (\(latency) ms)"
            : (gwOk ? "Gateway conectado, activando servidor en la nube..." : "No se pudo conectar a los servidores en la nube")
        return (gwOk, beOk, latency, msg)
    }

    func loginWithCredentials(username: String, password: String, verificationCode: String? = nil) async throws -> String {
        let payload = LoginPayload(
            username: username.trimmingCharacters(in: .whitespacesAndNewlines),
            password: password,
            verification_code: (verificationCode?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == true) ? nil : verificationCode?.trimmingCharacters(in: .whitespacesAndNewlines),
            sessionid: nil
        )
        return try await login(payload: payload)
    }

    func connectWithSessionId(_ sessionId: String) async throws -> String {
        let cleanSid = sessionId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanSid.isEmpty else {
            throw NSError(domain: "IGSaver", code: 400, userInfo: [NSLocalizedDescriptionKey: "Pega una cookie sessionid válida."])
        }
        if useLocalIPDirectMode {
            InstagramLocalWebBridge.shared.reset()
            Self.saveSessionId(cleanSid)
            var jar = Self.loadInstagramWebCookies()
            jar["sessionid"] = cleanSid
            if let uid = Self.extractUserId(fromSessionId: cleanSid), !uid.isEmpty {
                jar["ds_user_id"] = uid
            }
            Self.saveInstagramWebCookieMap(jar)

            let verified = await directVerifyCurrentUserFromDevice(sessionId: cleanSid)
            let uid = Self.extractUserId(fromSessionId: cleanSid)
            let existing = Self.loadSavedAccounts().first {
                !Self.isPlaceholderUsername($0.username) && Self.extractUserId(fromSessionId: $0.sessionid) == uid
            }
            let uname = verified?.username ?? existing?.username ?? (uid != nil ? "user_\(uid!)" : "usuario")
            let fullName = verified?.fullName ?? existing?.full_name ?? uname
            let pic = verified?.profilePic ?? existing?.profile_pic_url ?? ""

            addOrUpdateSavedAccount(username: uname, sessionid: cleanSid, fullName: fullName, profilePic: pic)
            let updated = SessionStatus(logged_in: true, user_id: uid, username: uname, session_file_exists: true)
            self.sessionStatus = updated
            Self.saveCachedSessionStatus(updated)
            self.isServiceAvailable = true
            Task { await self.syncStoryHistoryWithServer() }
            return "✅ Conectado desde tu propia IP (@\(uname))"
        }
        let payload = LoginPayload(
            username: nil,
            password: nil,
            verification_code: nil,
            sessionid: cleanSid
        )
        return try await login(payload: payload)
    }

    // MARK: - Historial de Historias Vistas y Descargadas
    private static func loadStoryHistory() -> [StoryHistoryEntry] {
        guard let data = UserDefaults.standard.data(forKey: storyHistoryDefaultsKey),
              let decoded = try? JSONDecoder().decode([StoryHistoryEntry].self, from: data) else {
            return []
        }
        return decoded
    }

    private func persistStoryHistory() {
        let trimmed = Array(storyHistory.prefix(300))
        if trimmed.count != storyHistory.count {
            storyHistory = trimmed
        }
        if let data = try? JSONEncoder().encode(trimmed) {
            UserDefaults.standard.set(data, forKey: Self.storyHistoryDefaultsKey)
        }
    }

    func setAutoSaveViewedStories(_ enabled: Bool) {
        autoSaveViewedStories = enabled
        UserDefaults.standard.set(enabled, forKey: Self.autoSaveStoriesDefaultsKey)
    }

    func storyHistoryForAccount(_ username: String) -> [StoryHistoryEntry] {
        let target = username.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "@", with: "")
            .lowercased()
        guard !target.isEmpty else { return [] }
        return storyHistory.filter { $0.username.lowercased() == target }
    }

    func recordStoryHistory(
        item: StoryItem,
        username: String,
        profilePic: String = "",
        sourceType: String = "story",
        highlightTitle: String = "",
        highlightId: String = "",
        action: String
    ) {
        let cleanUser = username.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "@", with: "")
        let finalUser = cleanUser.isEmpty ? "usuario" : cleanUser
        let lowerUser = finalUser.lowercased()
        let entryId: String
        if let pk = item.pk, !pk.isEmpty {
            entryId = "\(lowerUser)::pk::\(pk)"
        } else if !item.filename.isEmpty {
            entryId = "\(lowerUser)::fn::\(item.filename)"
        } else {
            let cleanUrl = item.url.components(separatedBy: "?").first ?? item.url
            entryId = "\(lowerUser)::url::\(cleanUrl)"
        }

        let now = Date()
        var list = storyHistory
        let existingIdx = list.firstIndex(where: { $0.id == entryId })
        let prev = existingIdx != nil ? list.remove(at: existingIdx!) : nil

        let resolvedSource = !sourceType.isEmpty ? sourceType : (prev?.source_type ?? "story")
        let resolvedHighlightTitle: String
        if resolvedSource == "highlight" {
            resolvedHighlightTitle = !highlightTitle.isEmpty ? highlightTitle : (prev?.highlight_title ?? "Destacada")
        } else {
            resolvedHighlightTitle = (prev?.source_type == "highlight") ? (prev?.highlight_title ?? "") : ""
        }

        let entry = StoryHistoryEntry(
            id: entryId,
            username: finalUser,
            profile_pic: !profilePic.isEmpty ? profilePic : (prev?.profile_pic ?? ""),
            url: item.url,
            thumbnail: (item.thumbnail?.isEmpty == false) ? item.thumbnail! : item.url,
            media_type: item.media_type == "video" ? "video" : "photo",
            filename: item.filename,
            taken_at: item.taken_at ?? prev?.taken_at ?? "",
            source_type: !resolvedHighlightTitle.isEmpty ? "highlight" : resolvedSource,
            highlight_title: resolvedHighlightTitle,
            highlight_id: !highlightId.isEmpty ? highlightId : (prev?.highlight_id ?? ""),
            viewed: (prev?.viewed ?? false) || action == "viewed",
            downloaded: (prev?.downloaded ?? false) || action == "downloaded",
            viewed_at: action == "viewed" ? now : (prev?.viewed_at ?? now),
            downloaded_at: action == "downloaded" ? now : prev?.downloaded_at,
            updated_at: now
        )
        list.insert(entry, at: 0)
        storyHistory = list
        persistStoryHistory()
        Task { await self.pushStoryHistoryEvent(action: "upsert", entry: entry) }
    }

    func storyMatchStatus(for item: StoryItem, username: String) -> (viewed: Bool, downloaded: Bool)? {
        let lowerUser = username.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "@", with: "")
            .lowercased()
        let entryId: String
        if let pk = item.pk, !pk.isEmpty {
            entryId = "\(lowerUser)::pk::\(pk)"
        } else if !item.filename.isEmpty {
            entryId = "\(lowerUser)::fn::\(item.filename)"
        } else {
            let cleanUrl = item.url.components(separatedBy: "?").first ?? item.url
            entryId = "\(lowerUser)::url::\(cleanUrl)"
        }
        guard let found = storyHistory.first(where: { $0.id == entryId }) else { return nil }
        return (found.viewed, found.downloaded)
    }

    func removeStoryHistoryEntry(id: String) {
        storyHistory.removeAll { $0.id == id }
        persistStoryHistory()
        Task { await self.pushStoryHistoryEvent(action: "delete", deleteId: id) }
    }

    func clearStoryHistory(forAccount username: String? = nil) {
        if let username = username, !username.isEmpty {
            let target = username.trimmingCharacters(in: .whitespacesAndNewlines)
                .replacingOccurrences(of: "@", with: "")
                .lowercased()
            storyHistory.removeAll { $0.username.lowercased() == target }
        } else {
            storyHistory.removeAll()
        }
        persistStoryHistory()
        Task { await self.pushStoryHistoryEvent(action: "clear", clearUsername: username) }
    }

    private struct ServerStoryHistoryRecord: Codable {
        let id: String
        let username: String
        let profile_pic: String
        let url: String
        let thumbnail: String
        let media_type: String
        let filename: String
        let taken_at: String
        let source_type: String
        let highlight_title: String
        let highlight_id: String
        let viewed: Bool
        let downloaded: Bool
        let viewed_at: Double
        let downloaded_at: Double
        let updated_at: Double

        init(from entry: StoryHistoryEntry) {
            self.id = entry.id
            self.username = entry.username
            self.profile_pic = entry.profile_pic
            self.url = entry.url
            self.thumbnail = entry.thumbnail
            self.media_type = entry.media_type
            self.filename = entry.filename
            self.taken_at = entry.taken_at
            self.source_type = entry.source_type
            self.highlight_title = entry.highlight_title
            self.highlight_id = entry.highlight_id
            self.viewed = entry.viewed
            self.downloaded = entry.downloaded
            self.viewed_at = entry.viewed_at.timeIntervalSince1970 * 1000.0
            self.downloaded_at = (entry.downloaded_at?.timeIntervalSince1970 ?? 0) * 1000.0
            self.updated_at = entry.updated_at.timeIntervalSince1970 * 1000.0
        }

        func toLocalEntry() -> StoryHistoryEntry {
            StoryHistoryEntry(
                id: id,
                username: username,
                profile_pic: profile_pic,
                url: url,
                thumbnail: thumbnail,
                media_type: media_type,
                filename: filename,
                taken_at: taken_at,
                source_type: source_type,
                highlight_title: highlight_title,
                highlight_id: highlight_id,
                viewed: viewed,
                downloaded: downloaded,
                viewed_at: Date(timeIntervalSince1970: viewed_at / 1000.0),
                downloaded_at: downloaded_at > 0 ? Date(timeIntervalSince1970: downloaded_at / 1000.0) : nil,
                updated_at: Date(timeIntervalSince1970: updated_at / 1000.0)
            )
        }
    }

    private struct ServerStoryHistoryResponse: Codable {
        let status: String
        let count: Int?
        let items: [ServerStoryHistoryRecord]
    }

    func syncStoryHistoryWithServer() async {
        guard let url = URL(string: "\(serverURL)/api/story-history") else { return }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let payload: [String: Any] = [
            "action": "sync",
            "items": storyHistory.map { rec -> [String: Any] in
                let s = ServerStoryHistoryRecord(from: rec)
                return [
                    "id": s.id, "username": s.username, "profile_pic": s.profile_pic,
                    "url": s.url, "thumbnail": s.thumbnail, "media_type": s.media_type,
                    "filename": s.filename, "taken_at": s.taken_at, "source_type": s.source_type,
                    "highlight_title": s.highlight_title, "highlight_id": s.highlight_id,
                    "viewed": s.viewed, "downloaded": s.downloaded,
                    "viewed_at": s.viewed_at, "downloaded_at": s.downloaded_at, "updated_at": s.updated_at
                ]
            }
        ]
        guard let body = try? JSONSerialization.data(withJSONObject: payload) else { return }
        req.httpBody = body
        if let (data, _) = try? await requestData(for: req),
           let decoded = try? JSONDecoder().decode(ServerStoryHistoryResponse.self, from: data) {
            self.storyHistory = decoded.items.map { $0.toLocalEntry() }
            self.persistStoryHistory()
        }
    }

    private func pushStoryHistoryEvent(
        action: String,
        entry: StoryHistoryEntry? = nil,
        deleteId: String? = nil,
        clearUsername: String? = nil
    ) async {
        guard let url = URL(string: "\(serverURL)/api/story-history") else { return }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        var payload: [String: Any] = ["action": action]
        if let entry = entry {
            let s = ServerStoryHistoryRecord(from: entry)
            payload["item"] = [
                "id": s.id, "username": s.username, "profile_pic": s.profile_pic,
                "url": s.url, "thumbnail": s.thumbnail, "media_type": s.media_type,
                "filename": s.filename, "taken_at": s.taken_at, "source_type": s.source_type,
                "highlight_title": s.highlight_title, "highlight_id": s.highlight_id,
                "viewed": s.viewed, "downloaded": s.downloaded,
                "viewed_at": s.viewed_at, "downloaded_at": s.downloaded_at, "updated_at": s.updated_at
            ]
        }
        if let deleteId = deleteId { payload["id"] = deleteId }
        if let clearUsername = clearUsername { payload["username"] = clearUsername }
        guard let body = try? JSONSerialization.data(withJSONObject: payload) else { return }
        req.httpBody = body
        if let (data, _) = try? await requestData(for: req),
           let decoded = try? JSONDecoder().decode(ServerStoryHistoryResponse.self, from: data) {
            self.storyHistory = decoded.items.map { $0.toLocalEntry() }
            self.persistStoryHistory()
        }
    }

    // MARK: - Fallback Directo desde el iPhone (Evita bloqueo de IP de Render)
    func setLocalIPDirectMode(_ enabled: Bool) {
        useLocalIPDirectMode = enabled
        UserDefaults.standard.set(enabled, forKey: Self.localIPModeDefaultsKey)
    }

    static func saveInstagramWebCookies(_ cookies: [HTTPCookie]) {
        var map = loadInstagramWebCookies()
        for cookie in cookies {
            let domain = cookie.domain.lowercased()
            guard domain.contains("instagram.com") else { continue }
            let val = cookie.value.trimmingCharacters(in: .whitespacesAndNewlines)
            if !val.isEmpty && val != "\"\"" {
                map[cookie.name] = val
            }
        }
        saveInstagramWebCookieMap(map)
    }

    static func saveInstagramWebCookieMap(_ map: [String: String]) {
        if let data = try? JSONEncoder().encode(map) {
            UserDefaults.standard.set(data, forKey: webCookiesDefaultsKey)
        }
    }

    static func loadInstagramWebCookies() -> [String: String] {
        guard let data = UserDefaults.standard.data(forKey: webCookiesDefaultsKey),
              let decoded = try? JSONDecoder().decode([String: String].self, from: data) else {
            return [:]
        }
        return decoded
    }

    private func captureRotatedCookies(from response: URLResponse?) {
        guard let http = response as? HTTPURLResponse,
              let url = http.url,
              let fields = http.allHeaderFields as? [String: String] else { return }
        let cookies = HTTPCookie.cookies(withResponseHeaderFields: fields, for: url)
        guard !cookies.isEmpty else { return }
        Self.saveInstagramWebCookies(cookies)
        if let newSid = cookies.first(where: { $0.name.lowercased() == "sessionid" })?.value,
           newSid.count > 10 {
            Self.saveSessionId(newSid)
        }
    }

    /// Re-vincula silenciosamente la sesión leyendo las cookies persistentes del WebView del iPhone
    /// y refrescando cookies desde la propia IP del dispositivo, sin pedir contraseña ni crear un login nuevo.
    @discardableResult
    func relinkSessionSilentlyFromDevice(showToast: Bool = false) async -> Bool {
        let webCookies: [HTTPCookie] = await withCheckedContinuation { continuation in
            WKWebsiteDataStore.default().httpCookieStore.getAllCookies { cookies in
                continuation.resume(returning: cookies)
            }
        }
        let igCookies = webCookies.filter { $0.domain.lowercased().contains("instagram.com") }
        if !igCookies.isEmpty {
            Self.saveInstagramWebCookies(igCookies)
        }
        var jar = Self.loadInstagramWebCookies()
        if let webSid = igCookies.first(where: { $0.name.lowercased() == "sessionid" })?.value, webSid.count > 10 {
            Self.saveSessionId(webSid)
            jar["sessionid"] = webSid
            if let uid = Self.extractUserId(fromSessionId: webSid), !uid.isEmpty {
                jar["ds_user_id"] = uid
            }
            Self.saveInstagramWebCookieMap(jar)
        }

        guard let sid = Self.loadSavedSessionId(), !sid.isEmpty else {
            if showToast {
                toastMessage = "No hay sesión guardada en este iPhone. Inicia sesión una vez en Web Oficial."
            }
            return false
        }

        // Refrescar cookies (csrftoken / rur / sessionid rotado) desde la propia IP del iPhone
        if let homeURL = URL(string: "https://www.instagram.com/") {
            if let (_, resp) = try? await URLSession.shared.data(for: directInstagramRequest(url: homeURL)) {
                captureRotatedCookies(from: resp)
            }
        }

        let currentSid = Self.loadSavedSessionId() ?? sid
        let verified = await directVerifyCurrentUserFromDevice(sessionId: currentSid)
        if let verified = verified {
            let uid = Self.extractUserId(fromSessionId: currentSid)
            addOrUpdateSavedAccount(
                username: verified.username,
                sessionid: currentSid,
                fullName: verified.fullName,
                profilePic: verified.profilePic
            )
            let updated = SessionStatus(logged_in: true, user_id: uid, username: verified.username, session_file_exists: true)
            self.sessionStatus = updated
            Self.saveCachedSessionStatus(updated)
            self.isServiceAvailable = true
            if showToast {
                toastMessage = "✅ Sesión re-vinculada desde tu propia IP (@\(verified.username))"
            }
            return true
        }
        if showToast {
            toastMessage = "Cookies sincronizadas desde tu IP. Si Instagram pidió verificación, ábrelo una vez en Web Oficial."
        }
        return false
    }

    private func directVerifyCurrentUserFromDevice(sessionId: String) async -> (username: String, fullName: String, profilePic: String)? {
        let webRes = await InstagramLocalWebBridge.shared.fetchJSON(
            path: "/api/v1/accounts/current_user/?edit=true",
            fallbackSessionId: sessionId
        )
        if webRes.status == 200,
           let user = webRes.json?["user"] as? [String: Any],
           let uname = user["username"] as? String, !uname.isEmpty {
            let fullName = (user["full_name"] as? String) ?? uname
            let pic = (user["profile_pic_url"] as? String) ?? ""
            return (uname, fullName, pic)
        }
        guard let url = URL(string: "https://www.instagram.com/api/v1/accounts/current_user/?edit=true") else { return nil }
        guard let (data, resp) = try? await URLSession.shared.data(for: directInstagramRequest(url: url)) else { return nil }
        captureRotatedCookies(from: resp)
        guard let http = resp as? HTTPURLResponse, http.statusCode == 200,
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let user = json["user"] as? [String: Any],
              let uname = user["username"] as? String, !uname.isEmpty else { return nil }
        let fullName = (user["full_name"] as? String) ?? uname
        let pic = (user["profile_pic_url"] as? String) ?? ""
        return (uname, fullName, pic)
    }

    private func directInstagramRequest(url: URL) -> URLRequest {
        var req = URLRequest(url: url)
        req.timeoutInterval = 20
        req.httpShouldHandleCookies = false
        req.setValue("Mozilla/5.0 (iPhone; CPU iPhone OS 17_5 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.5 Mobile/15E148 Safari/604.1", forHTTPHeaderField: "User-Agent")
        req.setValue("936619743392459", forHTTPHeaderField: "X-IG-App-ID")
        req.setValue("XMLHttpRequest", forHTTPHeaderField: "X-Requested-With")
        req.setValue("0", forHTTPHeaderField: "X-IG-WWW-Claim")
        req.setValue("https://www.instagram.com/", forHTTPHeaderField: "Referer")
        req.setValue("*/*", forHTTPHeaderField: "Accept")
        req.setValue("es-MX,es;q=0.9,en;q=0.8", forHTTPHeaderField: "Accept-Language")
        req.setValue("same-origin", forHTTPHeaderField: "Sec-Fetch-Site")
        req.setValue("cors", forHTTPHeaderField: "Sec-Fetch-Mode")
        req.setValue("empty", forHTTPHeaderField: "Sec-Fetch-Dest")

        var jar = Self.loadInstagramWebCookies()
        if let sid = Self.loadSavedSessionId(), !sid.isEmpty {
            jar["sessionid"] = sid
            if let uid = Self.extractUserId(fromSessionId: sid), !uid.isEmpty {
                jar["ds_user_id"] = uid
            }
        }
        if let csrf = jar["csrftoken"], !csrf.isEmpty {
            req.setValue(csrf, forHTTPHeaderField: "X-CSRFToken")
        }
        if !jar.isEmpty {
            let cookieHeader = jar.map { "\($0.key)=\($0.value)" }.joined(separator: "; ")
            req.setValue(cookieHeader, forHTTPHeaderField: "Cookie")
        }
        return req
    }

    private func extractUsernameForDirectFallback(_ input: String) -> String? {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if trimmed.contains("/p/") || trimmed.contains("/reel/") || trimmed.contains("/tv/") || trimmed.contains("/stories/") {
            return nil
        }
        if let url = URL(string: trimmed), let host = url.host, host.contains("instagram.com") {
            let parts = url.pathComponents.filter { $0 != "/" }
            return parts.first?.replacingOccurrences(of: "@", with: "")
        }
        let clean = trimmed.replacingOccurrences(of: "@", with: "")
        return clean.contains(" ") ? nil : clean
    }

    private func directSearchAccountsFromDevice(query: String) async throws -> [SearchUser] {
        let clean = query.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: "@", with: "")
        guard !clean.isEmpty else { return [] }

        // 0) Bridge nativo WKWebView (misma sesión, TLS y cookies reales de Safari en tu iPhone)
        let qEnc = clean.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? clean
        let bridgeRes = await InstagramLocalWebBridge.shared.fetchJSON(
            path: "/api/v1/web/search/topsearch/?context=blended&query=\(qEnc)&include_reel=true",
            fallbackSessionId: Self.loadSavedSessionId()
        )
        if bridgeRes.status == 200,
           let usersArr = bridgeRes.json?["users"] as? [[String: Any]], !usersArr.isEmpty {
            return usersArr.compactMap { entry in
                let u = (entry["user"] as? [String: Any]) ?? entry
                guard let username = u["username"] as? String else { return nil }
                let pk = String(describing: u["pk"] ?? u["id"] ?? "")
                let fullName = (u["full_name"] as? String) ?? ""
                let pic = (u["profile_pic_url"] as? String) ?? ""
                let isPrivate = (u["is_private"] as? Bool) ?? false
                let isVerified = (u["is_verified"] as? Bool) ?? false
                let latestReel = (u["latest_reel_media"] as? Int) ?? 0
                return SearchUser(
                    pk: pk,
                    username: username,
                    full_name: fullName,
                    profile_pic_url: pic,
                    is_private: isPrivate,
                    is_verified: isVerified,
                    has_stories: latestReel > 0,
                    following: false
                )
            }
        }

        // 1) Endpoint móvil autenticado directo desde la IP del iPhone (i.instagram.com/api/v1/users/search/)
        if var comps = URLComponents(string: "https://i.instagram.com/api/v1/users/search/") {
            comps.queryItems = [
                URLQueryItem(name: "q", value: clean),
                URLQueryItem(name: "count", value: "15")
            ]
            if let url = comps.url,
               let (data, resp) = try? await URLSession.shared.data(for: directInstagramRequest(url: url)) {
                captureRotatedCookies(from: resp)
                if let http = resp as? HTTPURLResponse, http.statusCode == 200,
                   let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                   let usersArr = json["users"] as? [[String: Any]], !usersArr.isEmpty {
                    return usersArr.compactMap { u in
                        guard let username = u["username"] as? String else { return nil }
                        let pk = String(describing: u["pk"] ?? u["id"] ?? "")
                        let fullName = (u["full_name"] as? String) ?? ""
                        let pic = (u["profile_pic_url"] as? String) ?? ""
                        let isPrivate = (u["is_private"] as? Bool) ?? false
                        let isVerified = (u["is_verified"] as? Bool) ?? false
                        let latestReel = (u["latest_reel_media"] as? Int) ?? 0
                        return SearchUser(
                            pk: pk,
                            username: username,
                            full_name: fullName,
                            profile_pic_url: pic,
                            is_private: isPrivate,
                            is_verified: isVerified,
                            has_stories: latestReel > 0,
                            following: false
                        )
                    }
                }
            }
        }

        // 2) Fallback topsearch web
        if var comps = URLComponents(string: "https://www.instagram.com/api/v1/web/search/topsearch/") {
            comps.queryItems = [
                URLQueryItem(name: "context", value: "blended"),
                URLQueryItem(name: "query", value: clean),
                URLQueryItem(name: "include_reel", value: "true")
            ]
            if let url = comps.url,
               let (data, resp) = try? await URLSession.shared.data(for: directInstagramRequest(url: url)) {
                captureRotatedCookies(from: resp)
                if let http = resp as? HTTPURLResponse, http.statusCode == 200,
                   let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                   let usersArr = json["users"] as? [[String: Any]], !usersArr.isEmpty {
                    return usersArr.compactMap { entry in
                        let u = (entry["user"] as? [String: Any]) ?? entry
                        guard let username = u["username"] as? String else { return nil }
                        let pk = String(describing: u["pk"] ?? u["id"] ?? "")
                        let fullName = (u["full_name"] as? String) ?? ""
                        let pic = (u["profile_pic_url"] as? String) ?? ""
                        let isPrivate = (u["is_private"] as? Bool) ?? false
                        let isVerified = (u["is_verified"] as? Bool) ?? false
                        let latestReel = (u["latest_reel_media"] as? Int) ?? 0
                        return SearchUser(
                            pk: pk,
                            username: username,
                            full_name: fullName,
                            profile_pic_url: pic,
                            is_private: isPrivate,
                            is_verified: isVerified,
                            has_stories: latestReel > 0,
                            following: false
                        )
                    }
                }
            }
        }
        return []
    }

    private func directResolveProfileFromDevice(username: String, knownUserId: String? = nil) async throws -> ResolveResponse {
        let clean = username.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: "@", with: "")
        let encodedClean = clean.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? clean
        var lastStatusCode = 0
        var confirmedNotFoundByJson = false

        // Ruta 0: Bridge nativo WKWebView dentro de instagram.com (TLS real de Safari + cookies persistentes, cero 403)
        let qUser = clean.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? clean
        let wbProfile = await InstagramLocalWebBridge.shared.fetchJSON(
            path: "/api/v1/users/web_profile_info/?username=\(qUser)",
            fallbackSessionId: Self.loadSavedSessionId()
        )
        if wbProfile.status > 0 { lastStatusCode = wbProfile.status }
        if wbProfile.status == 200,
           let dataDict = wbProfile.json?["data"] as? [String: Any],
           let u = dataDict["user"] as? [String: Any],
           let pk = u["id"] as? String {
            return await buildDirectProfileResponse(fromWebProfileUser: u, pk: pk, fallbackUsername: clean)
        }
        if let json = wbProfile.json {
            let msgStr = String(describing: json["message"] ?? "").lowercased()
            if wbProfile.status == 404 && (msgStr.contains("not found") || msgStr.contains("couldn't find")) {
                confirmedNotFoundByJson = true
            }
        }

        // Ruta 1: web_profile_info vía URLSession
        if var comps = URLComponents(string: "https://www.instagram.com/api/v1/users/web_profile_info/") {
            comps.queryItems = [URLQueryItem(name: "username", value: clean)]
            if let url = comps.url,
               let (data, resp) = try? await URLSession.shared.data(for: directInstagramRequest(url: url)) {
                captureRotatedCookies(from: resp)
                let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
                if code > 0 { lastStatusCode = code }
                if let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                    if code == 200,
                       let dataDict = json["data"] as? [String: Any],
                       let u = dataDict["user"] as? [String: Any],
                       let pk = u["id"] as? String {
                        return await buildDirectProfileResponse(fromWebProfileUser: u, pk: pk, fallbackUsername: clean)
                    }
                    let msgStr = String(describing: json["message"] ?? "").lowercased()
                    if code == 404 && (msgStr.contains("not found") || msgStr.contains("couldn't find")) {
                        confirmedNotFoundByJson = true
                    }
                }
            }
        }

        // Ruta 2 y 3: /api/v1/users/{username}/usernameinfo/ (www y i.instagram.com — JSON real)
        let usernameInfoCandidates = [
            "https://www.instagram.com/api/v1/users/\(encodedClean)/usernameinfo/",
            "https://i.instagram.com/api/v1/users/\(encodedClean)/usernameinfo/"
        ]
        for urlStr in usernameInfoCandidates {
            guard let infoURL = URL(string: urlStr),
                  let (data, resp) = try? await URLSession.shared.data(for: directInstagramRequest(url: infoURL)) else { continue }
            captureRotatedCookies(from: resp)
            let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
            if code > 0 { lastStatusCode = code }
            if let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                if code == 200, let u = json["user"] as? [String: Any] {
                    return await buildDirectProfileResponse(fromMobileUser: u, fallbackUsername: clean)
                }
                let msgStr = String(describing: json["message"] ?? "").lowercased()
                if code == 404 && (msgStr.contains("not found") || msgStr.contains("couldn't find")) {
                    confirmedNotFoundByJson = true
                }
            }
        }

        // Ruta 4: Resolver userId (knownUserId o búsqueda móvil) y consultar i.instagram.com/api/v1/users/{uid}/info/
        var resolvedUid = (knownUserId?.filter(\.isNumber).isEmpty == false) ? knownUserId!.filter(\.isNumber) : ""
        var matchedSearchUser: SearchUser? = nil
        if resolvedUid.isEmpty {
            if let searchUsers = try? await directSearchAccountsFromDevice(query: clean) {
                matchedSearchUser = searchUsers.first(where: { $0.username.lowercased() == clean.lowercased() })
                if let m = matchedSearchUser, !m.pk.isEmpty {
                    resolvedUid = m.pk
                }
            }
        }

        if !resolvedUid.isEmpty,
           let infoURL = URL(string: "https://i.instagram.com/api/v1/users/\(resolvedUid)/info/"),
           let (data, resp) = try? await URLSession.shared.data(for: directInstagramRequest(url: infoURL)) {
            captureRotatedCookies(from: resp)
            let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
            if code > 0 { lastStatusCode = code }
            if code == 200,
               let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
               let u = json["user"] as? [String: Any] {
                return await buildDirectProfileResponse(fromMobileUser: u, fallbackUsername: clean, fallbackSearchUser: matchedSearchUser)
            }
        }

        // Ruta 5: Si al menos apareció en búsqueda, construir perfil con historias, destacadas y feed
        if let m = matchedSearchUser, !m.pk.isEmpty {
            async let storiesTask = directFetchActiveStoriesFromDevice(userId: m.pk, username: m.username)
            async let highlightsTask = directFetchHighlightsTrayFromDevice(userId: m.pk, defaultCover: m.profile_pic_url)
            async let postsTask = directFetchUserFeedPostsFromDevice(userId: m.pk, username: m.username)
            let (stories, highlights, posts) = await (storiesTask, highlightsTask, postsTask)

            let profileUser = ProfileUser(
                pk: m.pk,
                username: m.username,
                full_name: m.full_name.isEmpty ? m.username : m.full_name,
                biography: "",
                profile_pic_hd: m.profile_pic_url,
                is_private: m.is_private,
                is_verified: m.is_verified,
                media_count: posts.count,
                follower_count: 0,
                following_count: 0
            )
            return ResolveResponse(
                status: "ok",
                type: "profile",
                user: profileUser,
                stories: stories,
                highlights: highlights,
                posts: posts,
                next_cursor: "",
                username: m.username,
                count: 1,
                items: [StoryItem(pk: m.pk, media_type: "photo", url: m.profile_pic_url, thumbnail: m.profile_pic_url, taken_at: nil, filename: "\(m.username)_profile_hd.jpg")]
            )
        }

        let hasSession = (Self.loadSavedSessionId()?.isEmpty == false)
        let msg: String
        if confirmedNotFoundByJson {
            msg = "Instagram indicó que @\(clean) no existe, cambió de nombre o te bloqueó."
        } else if !hasSession || lastStatusCode == 401 || lastStatusCode == 403 {
            msg = "Tu sesión de Instagram necesita actualizarse en este iPhone (HTTP \(lastStatusCode)). Entra a Sesión → Web Oficial una vez."
        } else if lastStatusCode == 429 {
            msg = "Instagram limitó temporalmente las consultas desde tu IP (429). Espera unos segundos y vuelve a intentar."
        } else {
            msg = "No se pudo cargar @\(clean) desde tu IP (HTTP \(lastStatusCode)). Revisa tu sesión en Web Oficial."
        }
        throw NSError(domain: "IGDirect", code: lastStatusCode, userInfo: [NSLocalizedDescriptionKey: msg])
    }

    private func buildDirectProfileResponse(
        fromMobileUser u: [String: Any],
        fallbackUsername: String,
        fallbackSearchUser: SearchUser? = nil
    ) async -> ResolveResponse {
        let pk = String(describing: u["pk"] ?? u["id"] ?? fallbackSearchUser?.pk ?? "")
        let uname = (u["username"] as? String) ?? fallbackSearchUser?.username ?? fallbackUsername
        let fullName = (u["full_name"] as? String) ?? fallbackSearchUser?.full_name ?? uname
        let bio = (u["biography"] as? String) ?? ""
        let hdPic = ((u["hd_profile_pic_url_info"] as? [String: Any])?["url"] as? String)
            ?? (u["profile_pic_url"] as? String)
            ?? fallbackSearchUser?.profile_pic_url ?? ""
        let isPrivate = (u["is_private"] as? Bool) ?? fallbackSearchUser?.is_private ?? false
        let isVerified = (u["is_verified"] as? Bool) ?? fallbackSearchUser?.is_verified ?? false
        let mediaCount = (u["media_count"] as? Int) ?? 0
        let followerCount = (u["follower_count"] as? Int) ?? 0
        let followingCount = (u["following_count"] as? Int) ?? 0

        async let storiesTask = directFetchActiveStoriesFromDevice(userId: pk, username: uname)
        async let highlightsTask = directFetchHighlightsTrayFromDevice(userId: pk, defaultCover: hdPic)
        async let postsTask = directFetchUserFeedPostsFromDevice(userId: pk, username: uname)
        let (stories, highlights, posts) = await (storiesTask, highlightsTask, postsTask)

        let profileUser = ProfileUser(
            pk: pk,
            username: uname,
            full_name: fullName,
            biography: bio,
            profile_pic_hd: hdPic,
            is_private: isPrivate,
            is_verified: isVerified,
            media_count: mediaCount,
            follower_count: followerCount,
            following_count: followingCount
        )
        return ResolveResponse(
            status: "ok",
            type: "profile",
            user: profileUser,
            stories: stories,
            highlights: highlights,
            posts: posts,
            next_cursor: "",
            username: uname,
            count: 1,
            items: [StoryItem(pk: pk, media_type: "photo", url: hdPic, thumbnail: hdPic, taken_at: nil, filename: "\(uname)_profile_hd.jpg")]
        )
    }

    private func buildDirectProfileResponse(fromWebProfileUser u: [String: Any], pk: String, fallbackUsername: String) async -> ResolveResponse {
        let uname = (u["username"] as? String) ?? fallbackUsername
        let fullName = (u["full_name"] as? String) ?? uname
        let bio = (u["biography"] as? String) ?? ""
        let hdPic = (u["profile_pic_url_hd"] as? String) ?? (u["profile_pic_url"] as? String) ?? ""
        let isPrivate = (u["is_private"] as? Bool) ?? false
        let isVerified = (u["is_verified"] as? Bool) ?? false
        let mediaConn = u["edge_owner_to_timeline_media"] as? [String: Any]
        let mediaCount = (mediaConn?["count"] as? Int) ?? 0
        let followerCount = ((u["edge_followed_by"] as? [String: Any])?["count"] as? Int) ?? 0
        let followingCount = ((u["edge_follow"] as? [String: Any])?["count"] as? Int) ?? 0

        let edges = (mediaConn?["edges"] as? [[String: Any]]) ?? []
        let posts: [PostItem] = edges.prefix(9).compactMap { edge in
            guard let node = edge["node"] as? [String: Any],
                  let postId = node["id"] as? String,
                  let shortcode = node["shortcode"] as? String else { return nil }
            let isVideo = (node["is_video"] as? Bool) ?? false
            let thumb = (node["display_url"] as? String) ?? ""
            let vidUrl = (node["video_url"] as? String) ?? thumb
            let item = StoryItem(
                pk: postId,
                media_type: isVideo ? "video" : "photo",
                url: isVideo ? vidUrl : thumb,
                thumbnail: thumb,
                taken_at: nil,
                filename: "\(uname)_\(shortcode).\(isVideo ? "mp4" : "jpg")"
            )
            return PostItem(
                pk: postId,
                code: shortcode,
                media_type: isVideo ? "video" : "photo",
                thumbnail: thumb,
                caption: "",
                like_count: ((node["edge_liked_by"] as? [String: Any])?["count"] as? Int) ?? 0,
                comment_count: ((node["edge_media_to_comment"] as? [String: Any])?["count"] as? Int) ?? 0,
                taken_at: "",
                items: [item]
            )
        }

        async let storiesTask = directFetchActiveStoriesFromDevice(userId: pk, username: uname)
        async let highlightsTask = directFetchHighlightsTrayFromDevice(userId: pk, defaultCover: hdPic)
        let (stories, highlights) = await (storiesTask, highlightsTask)

        let profileUser = ProfileUser(
            pk: pk,
            username: uname,
            full_name: fullName,
            biography: bio,
            profile_pic_hd: hdPic,
            is_private: isPrivate,
            is_verified: isVerified,
            media_count: mediaCount,
            follower_count: followerCount,
            following_count: followingCount
        )
        return ResolveResponse(
            status: "ok",
            type: "profile",
            user: profileUser,
            stories: stories,
            highlights: highlights,
            posts: posts,
            next_cursor: "",
            username: uname,
            count: 1,
            items: [StoryItem(pk: pk, media_type: "photo", url: hdPic, thumbnail: hdPic, taken_at: nil, filename: "\(uname)_profile_hd.jpg")]
        )
    }

    private func directFetchUserFeedPostsFromDevice(userId: String, username: String) async -> [PostItem] {
        guard let url = URL(string: "https://www.instagram.com/api/v1/feed/user/\(userId)/?count=12") else { return [] }
        guard let (data, resp) = try? await URLSession.shared.data(for: directInstagramRequest(url: url)),
              let http = resp as? HTTPURLResponse, http.statusCode == 200,
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let rawItems = json["items"] as? [[String: Any]] else { return [] }
        return rawItems.prefix(9).compactMap { item in
            let pk = String(describing: item["pk"] ?? item["id"] ?? "")
            let code = (item["code"] as? String) ?? pk
            guard !pk.isEmpty else { return nil }
            let mediaType = (item["media_type"] as? Int) ?? 1
            let isVideo = (mediaType == 2)
            let thumb = (((item["image_versions2"] as? [String: Any])?["candidates"] as? [[String: Any]])?.first?["url"] as? String) ?? ""
            let vid = ((item["video_versions"] as? [[String: Any]])?.first?["url"] as? String) ?? thumb
            let urlStr = isVideo ? vid : thumb
            guard !urlStr.isEmpty else { return nil }
            let mediaItem = StoryItem(
                pk: pk,
                media_type: isVideo ? "video" : "photo",
                url: urlStr,
                thumbnail: thumb.isEmpty ? urlStr : thumb,
                taken_at: nil,
                filename: "\(username)_\(code).\(isVideo ? "mp4" : "jpg")"
            )
            return PostItem(
                pk: pk,
                code: code,
                media_type: isVideo ? "video" : "photo",
                thumbnail: thumb.isEmpty ? urlStr : thumb,
                caption: ((item["caption"] as? [String: Any])?["text"] as? String) ?? "",
                like_count: (item["like_count"] as? Int) ?? 0,
                comment_count: (item["comment_count"] as? Int) ?? 0,
                taken_at: "",
                items: [mediaItem]
            )
        }
    }

    private func directFetchActiveStoriesFromDevice(userId: String, username: String) async -> [StoryItem] {
        let wb = await InstagramLocalWebBridge.shared.fetchJSON(
            path: "/api/v1/feed/reels_media/?reel_ids=\(userId)",
            fallbackSessionId: Self.loadSavedSessionId()
        )
        if wb.status == 200,
           let reels = wb.json?["reels"] as? [String: Any],
           let reel = (reels[userId] as? [String: Any]) ?? (reels.values.first as? [String: Any]),
           let rawItems = reel["items"] as? [[String: Any]] {
            return parseDirectReelItems(rawItems, username: username, prefix: "story")
        }
        guard let url = URL(string: "https://www.instagram.com/api/v1/feed/reels_media/?reel_ids=\(userId)") else { return [] }
        guard let (data, resp) = try? await URLSession.shared.data(for: directInstagramRequest(url: url)),
              let http = resp as? HTTPURLResponse, http.statusCode == 200,
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let reels = json["reels"] as? [String: Any],
              let reel = reels[userId] as? [String: Any],
              let rawItems = reel["items"] as? [[String: Any]] else { return [] }
        return parseDirectReelItems(rawItems, username: username, prefix: "story")
    }

    private func directFetchHighlightsTrayFromDevice(userId: String, defaultCover: String) async -> [HighlightTrayItem] {
        let wb = await InstagramLocalWebBridge.shared.fetchJSON(
            path: "/api/v1/highlights/\(userId)/highlights_tray/",
            fallbackSessionId: Self.loadSavedSessionId()
        )
        if wb.status == 200, let tray = wb.json?["tray"] as? [[String: Any]] {
            return tray.compactMap { h in
                let rawId = String(describing: h["id"] ?? "")
                let pk = rawId.replacingOccurrences(of: "highlight:", with: "")
                guard !pk.isEmpty else { return nil }
                let title = (h["title"] as? String) ?? "Destacada"
                let cover = ((h["cover_media"] as? [String: Any])?["cropped_image_version"] as? [String: Any])?["url"] as? String ?? defaultCover
                let count = (h["media_count"] as? Int) ?? 0
                return HighlightTrayItem(pk: pk, title: title, cover_url: cover, media_count: count)
            }
        }
        guard let url = URL(string: "https://www.instagram.com/api/v1/highlights/\(userId)/highlights_tray/") else { return [] }
        guard let (data, resp) = try? await URLSession.shared.data(for: directInstagramRequest(url: url)),
              let http = resp as? HTTPURLResponse, http.statusCode == 200,
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let tray = json["tray"] as? [[String: Any]] else { return [] }
        return tray.compactMap { h in
            let rawId = String(describing: h["id"] ?? "")
            let pk = rawId.replacingOccurrences(of: "highlight:", with: "")
            guard !pk.isEmpty else { return nil }
            let title = (h["title"] as? String) ?? "Destacada"
            let cover = ((h["cover_media"] as? [String: Any])?["cropped_image_version"] as? [String: Any])?["url"] as? String ?? defaultCover
            let count = (h["media_count"] as? Int) ?? 0
            return HighlightTrayItem(pk: pk, title: title, cover_url: cover, media_count: count)
        }
    }

    private func directFetchHighlightFromDevice(pk: String) async throws -> HighlightDetailResponse {
        let cleanPK = pk.filter(\.isNumber)
        guard !cleanPK.isEmpty else { throw URLError(.badURL) }
        let wb = await InstagramLocalWebBridge.shared.fetchJSON(
            path: "/api/v1/feed/reels_media/?reel_ids=highlight%3A\(cleanPK)",
            fallbackSessionId: Self.loadSavedSessionId()
        )
        if wb.status == 200,
           let reels = wb.json?["reels"] as? [String: Any],
           let reel = (reels["highlight:\(cleanPK)"] as? [String: Any]) ?? (reels.values.first as? [String: Any]),
           let rawItems = reel["items"] as? [[String: Any]] {
            let uname = ((reel["user"] as? [String: Any])?["username"] as? String) ?? "user"
            let title = (reel["title"] as? String) ?? "Destacada"
            let items = parseDirectReelItems(rawItems, username: uname, prefix: "highlight_\(cleanPK)")
            return HighlightDetailResponse(status: "ok", pk: cleanPK, title: title, username: uname, count: items.count, items: items)
        }
        guard let url = URL(string: "https://www.instagram.com/api/v1/feed/reels_media/?reel_ids=highlight%3A\(cleanPK)") else {
            throw URLError(.badURL)
        }
        let (data, resp) = try await URLSession.shared.data(for: directInstagramRequest(url: url))
        captureRotatedCookies(from: resp)
        let statusCode = (resp as? HTTPURLResponse)?.statusCode ?? 0
        guard statusCode == 200,
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let reels = json["reels"] as? [String: Any],
              let reel = (reels["highlight:\(cleanPK)"] as? [String: Any]) ?? (reels.values.first as? [String: Any]),
              let rawItems = reel["items"] as? [[String: Any]] else {
            throw NSError(domain: "IGHighlight", code: statusCode, userInfo: [
                NSLocalizedDescriptionKey: "No se pudo cargar esta destacada (HTTP \(statusCode)). Intenta re-vincular tu sesión en Configuración."
            ])
        }
        let uname = ((reel["user"] as? [String: Any])?["username"] as? String) ?? "user"
        let title = (reel["title"] as? String) ?? "Destacada"
        let items = parseDirectReelItems(rawItems, username: uname, prefix: "highlight_\(cleanPK)")
        return HighlightDetailResponse(status: "ok", pk: cleanPK, title: title, username: uname, count: items.count, items: items)
    }

    private func parseDirectReelItems(_ rawItems: [[String: Any]], username: String, prefix: String) -> [StoryItem] {
        return rawItems.compactMap { item in
            let pk = String(describing: item["pk"] ?? item["id"] ?? UUID().uuidString).components(separatedBy: "_").first ?? ""
            let mediaType = (item["media_type"] as? Int) ?? 1
            let isVideo = (mediaType == 2)
            var mediaURL = ""
            if isVideo, let vids = item["video_versions"] as? [[String: Any]], let best = vids.first {
                mediaURL = (best["url"] as? String) ?? ""
            }
            var thumbURL = ""
            if let imgs = (item["image_versions2"] as? [String: Any])?["candidates"] as? [[String: Any]], let bestImg = imgs.first {
                thumbURL = (bestImg["url"] as? String) ?? ""
            }
            if mediaURL.isEmpty { mediaURL = thumbURL }
            guard !mediaURL.isEmpty else { return nil }
            let ext = isVideo ? "mp4" : "jpg"
            return StoryItem(
                pk: pk,
                media_type: isVideo ? "video" : "photo",
                url: mediaURL,
                thumbnail: thumbURL.isEmpty ? mediaURL : thumbURL,
                taken_at: nil,
                filename: "\(username)_\(prefix)_\(pk).\(ext)"
            )
        }
    }
    // MARK: - Cuenta de Respaldo en la Nube (Cloud Vault — Guarda Todos los Datos)
    var isVaultLoggedIn: Bool {
        !vaultUsername.isEmpty && !(UserDefaults.standard.string(forKey: Self.vaultSyncTokenKey) ?? "").isEmpty
    }

    private func buildVaultBackupDict(favoritesJSON: String, recentsJSON: String) -> [String: Any] {
        let favs = (try? JSONSerialization.jsonObject(with: Data(favoritesJSON.utf8)) as? [[String: Any]]) ?? []
        let recs = (try? JSONSerialization.jsonObject(with: Data(recentsJSON.utf8)) as? [[String: Any]]) ?? []
        let igAccs: [[String: Any]] = savedAccounts.map { acc in
            [
                "username": acc.username,
                "sessionid": acc.sessionid,
                "full_name": acc.full_name,
                "profile_pic_url": acc.profile_pic_url
            ]
        }
        let storiesArr: [[String: Any]] = storyHistory.map { rec in
            let s = ServerStoryHistoryRecord(from: rec)
            return [
                "id": s.id, "username": s.username, "profile_pic": s.profile_pic,
                "url": s.url, "thumbnail": s.thumbnail, "media_type": s.media_type,
                "filename": s.filename, "taken_at": s.taken_at, "source_type": s.source_type,
                "highlight_title": s.highlight_title, "highlight_id": s.highlight_id,
                "viewed": s.viewed, "downloaded": s.downloaded,
                "viewed_at": s.viewed_at, "downloaded_at": s.downloaded_at, "updated_at": s.updated_at
            ]
        }
        return [
            "story_history": storiesArr,
            "favorites": favs,
            "recent_searches": recs,
            "saved_ig_accounts": igAccs,
            "settings": [
                "auto_save_stories": autoSaveViewedStories,
                "local_ip_mode": useLocalIPDirectMode
            ]
        ]
    }

    private func applyVaultBackupDict(_ backup: [String: Any]) -> (favoritesJSON: String?, recentsJSON: String?) {
        if let rawStories = backup["story_history"] as? [[String: Any]],
           let data = try? JSONSerialization.data(withJSONObject: rawStories),
           let decoded = try? JSONDecoder().decode([ServerStoryHistoryRecord].self, from: data) {
            self.storyHistory = decoded.map { $0.toLocalEntry() }
            self.persistStoryHistory()
        }
        if let rawIg = backup["saved_ig_accounts"] as? [[String: Any]] {
            for item in rawIg {
                if let u = item["username"] as? String, !u.isEmpty,
                   let sid = item["sessionid"] as? String, !sid.isEmpty {
                    addOrUpdateSavedAccount(
                        username: u,
                        sessionid: sid,
                        fullName: (item["full_name"] as? String) ?? u,
                        profilePic: (item["profile_pic_url"] as? String) ?? ""
                    )
                }
            }
        }
        var favStr: String? = nil
        if let favs = backup["favorites"] as? [[String: Any]],
           let d = try? JSONSerialization.data(withJSONObject: favs),
           let s = String(data: d, encoding: .utf8) {
            favStr = s
        }
        var recStr: String? = nil
        if let recs = backup["recent_searches"] as? [[String: Any]],
           let d = try? JSONSerialization.data(withJSONObject: recs),
           let s = String(data: d, encoding: .utf8) {
            recStr = s
        }
        return (favStr, recStr)
    }

    func vaultAuthenticate(
        mode: String,
        username: String,
        password: String,
        favoritesJSON: String,
        recentsJSON: String
    ) async throws -> (favoritesJSON: String?, recentsJSON: String?) {
        isVaultSyncing = true
        defer { isVaultSyncing = false }

        let cleanUser = username.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let payload: [String: Any] = [
            "username": cleanUser,
            "password": password,
            "backup": buildVaultBackupDict(favoritesJSON: favoritesJSON, recentsJSON: recentsJSON)
        ]
        guard let body = try? JSONSerialization.data(withJSONObject: payload),
              let url = URL(string: "\(serverURL)/api/vault/\(mode)") else {
            throw URLError(.badURL)
        }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = body

        let (data, _) = try await requestData(for: req)
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let uname = json["username"] as? String,
              let token = json["sync_token"] as? String else {
            throw NSError(domain: "IGVault", code: 500, userInfo: [NSLocalizedDescriptionKey: "Respuesta inválida del servidor."])
        }
        UserDefaults.standard.set(uname, forKey: Self.vaultUsernameKey)
        UserDefaults.standard.set(token, forKey: Self.vaultSyncTokenKey)
        self.vaultUsername = uname

        var mergedResult: (String?, String?) = (nil, nil)
        if let backup = json["backup"] as? [String: Any] {
            mergedResult = applyVaultBackupDict(backup)
        }
        toastMessage = "✅ Cuenta @\(uname) conectada y datos guardados en la nube."
        return mergedResult
    }

    func vaultSyncNow(
        favoritesJSON: String,
        recentsJSON: String,
        showToast: Bool = true
    ) async -> (favoritesJSON: String?, recentsJSON: String?) {
        guard isVaultLoggedIn,
              let token = UserDefaults.standard.string(forKey: Self.vaultSyncTokenKey),
              let url = URL(string: "\(serverURL)/api/vault/sync") else { return (nil, nil) }
        isVaultSyncing = true
        defer { isVaultSyncing = false }

        let payload: [String: Any] = [
            "username": vaultUsername,
            "sync_token": token,
            "backup": buildVaultBackupDict(favoritesJSON: favoritesJSON, recentsJSON: recentsJSON)
        ]
        guard let body = try? JSONSerialization.data(withJSONObject: payload) else { return (nil, nil) }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = body

        if let (data, _) = try? await requestData(for: req),
           let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let backup = json["backup"] as? [String: Any] {
            let merged = applyVaultBackupDict(backup)
            if showToast { toastMessage = "☁️ Todos tus datos fueron respaldados en la nube." }
            return merged
        }
        return (nil, nil)
    }

    func vaultLogout() {
        UserDefaults.standard.removeObject(forKey: Self.vaultUsernameKey)
        UserDefaults.standard.removeObject(forKey: Self.vaultSyncTokenKey)
        vaultUsername = ""
        toastMessage = "Sesión de respaldo cerrada."
    }
}

// MARK: - Bridge WKWebView Local (Misma IP, TLS real de Safari y cookies persistentes de instagram.com)
@MainActor
final class InstagramLocalWebBridge: NSObject, WKNavigationDelegate {
    static let shared = InstagramLocalWebBridge()
    private var webView: WKWebView?
    private var isReady = false
    private var isLoadingPage = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    func reset() {
        webView?.stopLoading()
        webView?.removeFromSuperview()
        webView = nil
        isReady = false
        isLoadingPage = false
        let list = waiters
        waiters.removeAll()
        for c in list { c.resume() }
    }

    func ensureLoaded(fallbackSessionId: String?) async {
        if isReady, let wv = webView, wv.url?.host?.contains("instagram.com") == true {
            return
        }
        if let sid = fallbackSessionId, !sid.isEmpty {
            await injectSessionCookieIfMissing(sessionId: sid)
        }
        if webView == nil {
            let config = WKWebViewConfiguration()
            config.websiteDataStore = WKWebsiteDataStore.default()
            let wv = WKWebView(frame: CGRect(x: 0, y: 0, width: 1, height: 1), configuration: config)
            wv.alpha = 0.001
            wv.isUserInteractionEnabled = false
            wv.customUserAgent = "Mozilla/5.0 (iPhone; CPU iPhone OS 17_5 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.5 Mobile/15E148 Safari/604.1"
            wv.navigationDelegate = self
            if let scene = UIApplication.shared.connectedScenes.first as? UIWindowScene,
               let win = scene.windows.first(where: { $0.isKeyWindow }) ?? scene.windows.first {
                win.addSubview(wv)
            }
            self.webView = wv
        }
        if !isLoadingPage, let wv = webView, let homeURL = URL(string: "https://www.instagram.com/") {
            isLoadingPage = true
            wv.load(URLRequest(url: homeURL))
        }
        await withCheckedContinuation { cont in
            if isReady {
                cont.resume()
            } else {
                waiters.append(cont)
                // Timeout de seguridad (10s) para no bloquear nunca
                DispatchQueue.main.asyncAfter(deadline: .now() + 10) { [weak self] in
                    self?.resumeAllWaiters()
                }
            }
        }
    }

    private func injectSessionCookieIfMissing(sessionId: String) async {
        let store = WKWebsiteDataStore.default().httpCookieStore
        let existing: [HTTPCookie] = await withCheckedContinuation { cont in
            store.getAllCookies { cookies in cont.resume(returning: cookies) }
        }
        let hasSid = existing.contains { $0.domain.lowercased().contains("instagram.com") && $0.name.lowercased() == "sessionid" && !$0.value.isEmpty }
        if !hasSid, let cookie = HTTPCookie(properties: [
            .domain: ".instagram.com",
            .path: "/",
            .name: "sessionid",
            .value: sessionId,
            .secure: true,
            .expires: Date().addingTimeInterval(86400 * 90)
        ]) {
            await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
                store.setCookie(cookie) { cont.resume() }
            }
        }
    }

    private func resumeAllWaiters() {
        isReady = true
        isLoadingPage = false
        let list = waiters
        waiters.removeAll()
        for c in list { c.resume() }
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        resumeAllWaiters()
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        resumeAllWaiters()
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        resumeAllWaiters()
    }

    func fetchJSON(path: String, fallbackSessionId: String?) async -> (status: Int, json: [String: Any]?) {
        await ensureLoaded(fallbackSessionId: fallbackSessionId)
        guard let wv = webView else { return (0, nil) }
        let js = """
        const csrf = (document.cookie.match(/(?:^|;\\s*)csrftoken=([^;]+)/) || [])[1] || '';
        const headers = {
            'X-IG-App-ID': '936619743392459',
            'X-Requested-With': 'XMLHttpRequest',
            'Accept': '*/*'
        };
        if (csrf) headers['X-CSRFToken'] = decodeURIComponent(csrf);
        const res = await fetch(path, {
            method: 'GET',
            credentials: 'include',
            headers: headers
        });
        const text = await res.text();
        return { status: res.status, text: text };
        """
        guard let raw = try? await wv.callAsyncJavaScript(
            js,
            arguments: ["path": path],
            in: nil,
            contentWorld: .page
        ) as? [String: Any] else {
            return (0, nil)
        }
        let status = (raw["status"] as? Int) ?? 0
        let text = (raw["text"] as? String) ?? ""
        if let data = text.data(using: String.Encoding.utf8),
           let parsed = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            return (status, parsed)
        }
        return (status, nil)
    }
}
