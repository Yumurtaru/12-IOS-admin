import Foundation

/// Ответ сервера после снятия конверта.
///
/// Сервер отвечает двумя конвертами (core/Response.php и routes/api_v1.php):
///   `{"ok":true,"data":…,"error":null,"meta":{…}}` и
///   `{"success":true,"data":…,"meta":…,"error":null}`.
/// `data` — содержимое поля data, `meta` — поле meta (или .null),
/// `raw` — весь ответ целиком (если нужно что-то вне data).
struct APIResult {
    /// Поле `data` конверта (или весь ответ, если конверта нет).
    let data: JSON
    /// Поле `meta` конверта (или .null).
    let meta: JSON
    /// Весь разобранный ответ.
    let raw: JSON
    /// HTTP-код ответа.
    let status: Int
    /// Заголовок `Idempotency-Replayed: true` (А618): сервер не выполнял запрос второй раз,
    /// а отдал сохранённый ответ первой попытки. Нет заголовка (старый сервер) — false.
    var replayed: Bool = false
}

/// Ошибка запроса с русским текстом для показа человеку.
///
/// `error.message` — готовый текст: сообщение сервера (поле error / error.message /
/// message, плюс тексты полей errors при 422) либо понятная фраза про сеть.
/// `APIError.describe(anyError)` — то же для любой ошибки Swift.
enum APIError: Error, LocalizedError, Equatable {
    /// Нет связи с сервером (нет интернета, таймаут, DNS).
    case offline
    /// Запрос отменён (экран закрыли) — показывать не нужно.
    case cancelled
    /// 401: сессия истекла и обновить её не удалось (Session уже разлогинил).
    case unauthorized(String)
    /// 403: нет прав или нужен код 2FA/пароль — details содержит, например, `{"need":"2fa"}`.
    case forbidden(String, details: JSON)
    /// 404: объект не найден.
    case notFound(String)
    /// 422: ошибки полей формы (поле → текст).
    case validation(String, fields: [String: String])
    /// Любой другой отказ сервера (409, 429, 500 …) с текстом и деталями.
    case server(status: Int, message: String, details: JSON)
    /// Ответ не разобрался или данные не подготовились.
    case badResponse(String)

    /// Текст для человека.
    var message: String {
        switch self {
        case .offline: return "Нет связи с сервером. Проверьте интернет и повторите."
        case .cancelled: return "Запрос отменён"
        case .unauthorized(let m): return m
        case .forbidden(let m, _): return m
        case .notFound(let m): return m
        case .validation(let m, let fields):
            let parts = fields.keys.sorted().compactMap { fields[$0] }
            if parts.isEmpty { return m }
            // А819: сервер часто кладёт тот же текст и в error, и в errors.<поле> («Укажите
            // решение…») — второй раз его не повторяем.
            let extra = parts.filter { !m.contains($0) }
            if extra.isEmpty { return m }
            let joined = extra.joined(separator: "\n")
            if m.isEmpty || m == "Проверьте правильность заполнения" { return joined }
            return m + "\n" + joined
        case .server(_, let m, _): return m
        case .badResponse(let m): return m
        }
    }

    /// Волна 82-AD-2: ошибки полей, которые форма уже показывает под своими полями, из текста убираем — тот же текст не
    /// выводится дважды (под полем и в тосте / баннере). Не 422 и нет совпадающих ключей — ошибка как есть.
    func hidingFields(_ shown: Set<String>) -> APIError {
        guard case .validation(let m, let fields) = self else { return self }
        let rest = fields.filter { !shown.contains($0.key) }
        return rest.count == fields.count ? self : .validation(m, fields: rest)
    }

    /// Круг Б (№14): не-GET запрос не дождался ответа (таймаут) — он мог дойти до сервера и выполниться, поэтому не
    /// «Нет связи». Это `.badResponse` с этим текстом: статус 0, повтор/«исход неизвестен» — как у сетевых ошибок.
    static let unconfirmedText = "Не удалось подтвердить — действие могло выполниться, обновите список."

    /// true — таймаут не-GET запроса (см. unconfirmedText).
    var isUnconfirmed: Bool { self == .badResponse(APIError.unconfirmedText) }

    /// HTTP-код (0 для сетевых ошибок).
    var status: Int {
        switch self {
        case .offline, .cancelled, .badResponse: return 0
        case .unauthorized: return 401
        case .forbidden: return 403
        case .notFound: return 404
        case .validation: return 422
        case .server(let s, _, _): return s
        }
    }

    /// Дополнительные данные сервера (поле errors / error.details), иначе .null.
    var details: JSON {
        switch self {
        case .forbidden(_, let d): return d
        case .server(_, _, let d): return d
        default: return .null
        }
    }

    /// Ошибки полей (только для 422), иначе пусто.
    var fieldErrors: [String: String] {
        if case .validation(_, let f) = self { return f }
        return [:]
    }

    /// true, если сервер просит код двухфакторной аутентификации (`errors.need == "2fa"`).
    var needs2FA: Bool { details["need"].string == "2fa" }

    var errorDescription: String? { message }

    /// Русский текст для любой ошибки (APIError, URLError, прочее).
    static func describe(_ error: Error) -> String {
        if let e = error as? APIError { return e.message }
        if let u = error as? URLError { return API.map(u).message }
        if error is CancellationError { return APIError.cancelled.message }
        return API.plainText(error)
    }

    /// true для отмены (её не показывают пользователю).
    static func isCancellation(_ error: Error) -> Bool {
        if let e = error as? APIError, e == .cancelled { return true }
        if error is CancellationError { return true }
        if let u = error as? URLError, u.code == .cancelled { return true }
        return false
    }
}

/// HTTP-клиент админки. Все пути — от корня сайта: `"/api/admin/shops"`.
///
/// ```
/// let data = try await API.shared.get("/api/admin/shops", query: ["q": text, "page": "1"])
/// let res  = try await API.shared.post("/api/admin/shops/5/publish")
/// try await API.shared.put("/api/admin/cities/3", body: ["name": name, "is_active": 1])
/// ```
/// Возвращает уже распакованное поле `data`. Нужен `meta` или весь ответ —
/// `request(...)` / `getResult(...)` дают `APIResult`.
/// 401 → одна попытка обновить токен (POST /api/v1/auth/refresh) и повтор;
/// не вышло → Session разлогинивает с пометкой «сессия истекла».
final class API {
    /// Единственный экземпляр.
    static let shared = API()

    /// Адрес сайта.
    static let baseURL: URL = URL(string: "https://yumurta.ru") ?? URL(fileURLWithPath: "/")

    /// Сессия с общим хранилищем cookie: PHP-сессия входа (шаг TOTP) и
    /// refresh_token приходят cookie и должны переживать запросы.
    let session: URLSession

    /// Сессия для долгих запросов (`timeout:` у request/post): тот же cookie-склад,
    /// но ожидание ответа до `timeout` запроса (200–660 с) — розыгрыш (сервер синхронно
    /// шлёт push победителям), денежные формы, рассылки, удаление организации (до 11 мин).
    /// Обычные запросы её не используют.
    let slowSession: URLSession

    private let refresher = TokenRefresher()

    private init() {
        let cfg = URLSessionConfiguration.default
        cfg.timeoutIntervalForRequest = 30
        cfg.httpCookieStorage = HTTPCookieStorage.shared
        cfg.httpCookieAcceptPolicy = .always
        cfg.httpShouldSetCookies = true
        cfg.requestCachePolicy = .reloadIgnoringLocalCacheData
        cfg.urlCache = nil
        session = URLSession(configuration: cfg)
        let slow = URLSessionConfiguration.default
        // Потолок сессии — 680 с, а ожидание ответа задаёт `timeout` самого запроса
        // (розыгрыш и деньги — 200 с, рассылка организациям — 310 с: сервер
        // set_time_limit 300; удаление организации — 660 с: сервер доводит его до
        // 10 мин). Весь запрос — до 12 мин.
        slow.timeoutIntervalForRequest = 680
        slow.timeoutIntervalForResource = 720
        slow.httpCookieStorage = HTTPCookieStorage.shared
        slow.httpCookieAcceptPolicy = .always
        slow.httpShouldSetCookies = true
        slow.requestCachePolicy = .reloadIgnoringLocalCacheData
        slow.urlCache = nil
        slowSession = URLSession(configuration: slow)
    }

    // MARK: - Короткие методы (возвращают data)

    /// GET → поле data.
    func get(_ path: String, query: [String: String?] = [:]) async throws -> JSON {
        try await request("GET", path, query: query).data
    }

    /// GET → весь APIResult (data + meta + raw).
    func getResult(_ path: String, query: [String: String?] = [:]) async throws -> APIResult {
        try await request("GET", path, query: query)
    }

    /// POST с JSON-телом → поле data. `timeout` — ожидание ответа в секундах для
    /// долгих ручек (nil — обычные 30 с); с ним запрос идёт через `slowSession`.
    @discardableResult
    func post(_ path: String, body: [String: Any?] = [:], query: [String: String?] = [:],
              timeout: TimeInterval? = nil) async throws -> JSON {
        try await request("POST", path, query: query, body: body, timeout: timeout).data
    }

    /// PUT с JSON-телом → поле data.
    @discardableResult
    func put(_ path: String, body: [String: Any?] = [:], query: [String: String?] = [:]) async throws -> JSON {
        try await request("PUT", path, query: query, body: body).data
    }

    /// DELETE (тело необязательно — часть ручек его читает) → поле data.
    @discardableResult
    func delete(_ path: String, body: [String: Any?]? = nil, query: [String: String?] = [:]) async throws -> JSON {
        try await request("DELETE", path, query: query, body: body).data
    }

    /// POST с ключом повтора (заголовок `Idempotency-Key`, core/helpers.php apiIdemKey).
    /// Повтор с тем же ключом и тем же телом сервер не выполняет второй раз, а
    /// отдаёт сохранённый ответ (`Idempotency-Replayed: true`). Ключ держит
    /// вызывающий: тот же — для повтора после обрыва связи, новый — после
    /// окончательного ответа сервера.
    @discardableResult
    func postIdempotent(_ path: String, body: [String: Any?], key: String) async throws -> APIResult {
        try await request("POST", path, body: body, headers: ["Idempotency-Key": key])
    }

    /// POST с заголовком `Idempotency-Key` и (по желанию) долгим ожиданием ответа.
    /// Денежные ручки админки (shops/{id}/topup, user-wallets/{id}/correct, payouts,
    /// pool/couriers/{id}/adjust) принимают ключ с П-62 (А316): повтор с тем же ключом и
    /// тем же телом отдаёт сохранённый ответ (24 ч), операция второй раз не проводится.
    /// Ключ и повтор держит форма (MoneyOpGuard).
    @discardableResult
    func postKeyed(_ path: String, body: [String: Any?], key: String,
                   timeout: TimeInterval? = nil) async throws -> APIResult {
        try await request("POST", path, body: body, headers: ["Idempotency-Key": key], timeout: timeout)
    }

    /// То же с готовыми байтами тела (`JSONBody.data`, с полем `idempotency_key`): повтор
    /// денежной операции, в том числе после перезапуска приложения, уходит байт в байт как
    /// первая отправка — отпечаток тела на сервере совпадёт.
    @discardableResult
    func postKeyed(_ path: String, bodyData: Data, key: String,
                   timeout: TimeInterval? = nil) async throws -> APIResult {
        try await requestData("POST", path, bodyData: bodyData, headers: ["Idempotency-Key": key], timeout: timeout)
    }

    // MARK: - Общий запрос

    /// Любой запрос. `auth: false` — без токена и без попытки обновить его (вход).
    /// `headers` — дополнительные заголовки (ключ повтора и т.п.).
    /// `timeout` — ожидание ответа в секундах для долгих ручек (nil — обычные 30 с):
    /// запрос идёт через `slowSession` и со своим timeoutInterval.
    func request(_ method: String, _ path: String, query: [String: String?] = [:],
                 body: [String: Any?]? = nil, auth: Bool = true,
                 headers: [String: String] = [:], timeout: TimeInterval? = nil) async throws -> APIResult {
        let bodyData: Data? = try body.map { try JSONBody.data($0) }
        return try await requestData(method, path, query: query, bodyData: bodyData, auth: auth,
                                     headers: headers, timeout: timeout)
    }

    /// Любой запрос с готовыми байтами JSON-тела (nil — без тела).
    func requestData(_ method: String, _ path: String, query: [String: String?] = [:],
                     bodyData: Data?, auth: Bool = true,
                     headers: [String: String] = [:], timeout: TimeInterval? = nil) async throws -> APIResult {
        let build: () throws -> URLRequest = {
            var req = try self.makeRequest(method, path, query: query, auth: auth, contentType: bodyData == nil ? nil : "application/json")
            for (name, value) in headers { req.setValue(value, forHTTPHeaderField: name) }
            if let t = timeout { req.timeoutInterval = t }
            return req
        }
        let urlSession = timeout == nil ? session : slowSession
        return try await perform(auth: auth, method: method) {
            var req = try build()
            req.httpBody = bodyData
            return try await urlSession.data(for: req)
        }
    }

    /// Загрузка файла multipart/form-data (поле файла по умолчанию `file`).
    /// ```
    /// let jpeg = ImageDownscaler.jpeg(image) ?? Data()
    /// let r = try await API.shared.upload("/api/admin/upload", fileData: jpeg, fileName: "banner.jpg",
    ///                                     mime: "image/jpeg", query: ["dir": "banners"])
    /// let path = r["path"].stringValue
    /// ```
    func upload(_ path: String, fileData: Data, fileName: String, mime: String,
                fileField: String = "file", fields: [String: String] = [:],
                query: [String: String?] = [:]) async throws -> JSON {
        let boundary = "Boundary-" + UUID().uuidString
        let body = API.multipartBody(boundary: boundary, fileData: fileData, fileName: fileName,
                                     mime: mime, fileField: fileField, fields: fields)
        let res = try await perform(auth: true, method: "POST") {
            var req = try self.makeRequest("POST", path, query: query, auth: true,
                                           contentType: "multipart/form-data; boundary=" + boundary)
            req.timeoutInterval = 120
            return try await self.session.upload(for: req, from: body)
        }
        return res.data
    }

    /// Скачать файл (CSV, резервная копия) во временную папку. Возвращает URL файла
    /// с именем из Content-Disposition (или `suggestedName`) — его можно отдать в ShareSheet.
    func download(_ path: String, query: [String: String?] = [:], suggestedName: String? = nil) async throws -> URL {
        var attempt = 0
        while true {
            attempt += 1
            let req = try makeRequest("GET", path, query: query, auth: true, contentType: nil)
            let pair: (URL, URLResponse)
            do {
                pair = try await session.download(for: req)
            } catch {
                throw API.mapTransport(error)
            }
            let tmp = pair.0
            let response = pair.1
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            if (200..<300).contains(status) {
                let name = suggestedName ?? response.suggestedFilename ?? "file"
                let dir = TempFiles.newFolder()
                try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true,
                                                        attributes: [.protectionKey: FileProtectionType.complete])
                let clean = (name as NSString).lastPathComponent
                let dest = dir.appendingPathComponent(TempFiles.safeName(clean))
                try FileManager.default.moveItem(at: tmp, to: dest)
                try? FileManager.default.setAttributes([.protectionKey: FileProtectionType.complete], ofItemAtPath: dest.path)
                return dest
            }
            let data = (try? Data(contentsOf: tmp)) ?? Data()
            try? FileManager.default.removeItem(at: tmp)
            if status == 401 && attempt == 1 {
                if try await refreshAfter401() { continue }
            }
            let parsed = API.unwrap(JSON.parse(data), status: status)
            throw API.error(status: status, message: parsed.message, details: parsed.details,
                            retryAfter: (response as? HTTPURLResponse).flatMap { API.retryAfterSeconds($0) })
        }
    }

    // MARK: - Адреса

    /// Полный URL для пути сайта и параметров (nil-значения пропускаются).
    static func url(_ path: String, query: [String: String?] = [:]) -> URL? {
        let full = path.hasPrefix("http") ? path : baseURL.absoluteString + (path.hasPrefix("/") ? path : "/" + path)
        guard var comps = URLComponents(string: full) else { return nil }
        var items = comps.queryItems ?? []
        for key in query.keys.sorted() {
            if let value = query[key] ?? nil {
                items.append(URLQueryItem(name: key, value: value))
            }
        }
        comps.queryItems = items.isEmpty ? nil : items
        // «+» в значении URLComponents не кодирует, а PHP читает его как пробел.
        comps.percentEncodedQuery = comps.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        return comps.url
    }

    /// Абсолютный URL картинки/файла: "/uploads/x.webp" → https://yumurta.ru/uploads/x.webp.
    static func absoluteURL(_ pathOrURL: String?) -> URL? {
        guard let s = pathOrURL?.trimmingCharacters(in: .whitespacesAndNewlines), !s.isEmpty else { return nil }
        if s.hasPrefix("http://") || s.hasPrefix("https://") { return URL(string: s) }
        let p = s.hasPrefix("/") ? s : "/" + s
        let encoded = p.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? p
        return URL(string: baseURL.absoluteString + encoded)
    }

    // MARK: - Внутреннее

    private func makeRequest(_ method: String, _ path: String, query: [String: String?], auth: Bool,
                             contentType: String?) throws -> URLRequest {
        guard let url = API.url(path, query: query) else { throw APIError.badResponse("Неверный адрес запроса") }
        var req = URLRequest(url: url)
        req.httpMethod = method
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        req.setValue(API.userAgent, forHTTPHeaderField: "User-Agent")
        API.applyAppHeaders(&req)
        if let ct = contentType { req.setValue(ct, forHTTPHeaderField: "Content-Type") }
        if auth, let token = TokenStore.shared.accessToken {
            req.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
        }
        return req
    }

    /// Выполнить запрос, разобрать конверт, при 401 — обновить токен и повторить один раз.
    /// `method` — HTTP-метод: таймаут не-GET запроса — «не удалось подтвердить», а не «нет связи» (mapTransport(_:method:)).
    private func perform(auth: Bool, method: String, _ send: () async throws -> (Data, URLResponse)) async throws -> APIResult {
        var attempt = 0
        while true {
            attempt += 1
            let pair: (Data, URLResponse)
            do {
                pair = try await send()
            } catch {
                throw API.mapTransport(error, method: method)
            }
            let data = pair.0
            let response = pair.1
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            let json = JSON.parse(data)
            // 204 No Content — успешное подтверждение без тела: не «непонятный ответ».
            if status == 204 {
                return APIResult(data: .null, meta: .null, raw: .null, status: status)
            }
            let env = API.unwrap(json, status: status)
            // Ответ 200 не-JSON (страница Wi-Fi-авторизации, HTML прокси) успехом не считаем:
            // раньше он проходил как «готово» с пустыми данными, и проверка ниже не срабатывала.
            if env.ok && json != nil && (200..<300).contains(status) {
                let replayHeader = (response as? HTTPURLResponse)?.value(forHTTPHeaderField: "Idempotency-Replayed")
                let replayed = replayHeader?.trimmingCharacters(in: .whitespaces).lowercased() == "true"
                return APIResult(data: env.data, meta: env.meta, raw: json ?? .null, status: status, replayed: replayed)
            }
            if status == 401 && auth && attempt == 1 {
                if try await refreshAfter401() { continue }
                throw APIError.unauthorized("Сессия истекла. Войдите снова.")
            }
            if json == nil && (200..<300).contains(status) {
                throw APIError.badResponse("Сервер вернул непонятный ответ. Повторите позже.")
            }
            throw API.error(status: status, message: env.message, details: env.details,
                            retryAfter: (response as? HTTPURLResponse).flatMap { API.retryAfterSeconds($0) })
        }
    }

    /// 401 при авторизованном запросе: true — токен обновлён, можно повторить;
    /// false — refresh отклонён (Session уже разлогинен). Сетевая ошибка — бросается.
    private func refreshAfter401() async throws -> Bool {
        let outcome = await refresher.refresh { await self.performRefresh() }
        switch outcome {
        case .refreshed:
            return true
        case .rejected:
            await MainActor.run { Session.shared.handleExpired() }
            return false
        case .failed(let err):
            throw err
        }
    }

    /// Сам вызов POST /api/v1/auth/refresh {refresh_token} → data.token.
    fileprivate func performRefresh() async -> RefreshOutcome {
        guard let rt = TokenStore.shared.refreshToken, !rt.isEmpty else { return .rejected }
        let epoch = TokenStore.shared.epoch
        do {
            let res = try await request("POST", "/api/v1/auth/refresh", body: ["refresh_token": rt], auth: false)
            guard let token = res.data["token"].nonEmptyString else { return .rejected }
            // Пока шло продление, нажали «Выйти» (или сессия сброшена): токены не пишем, cookie не ставим.
            guard TokenStore.shared.save(access: token, ifEpoch: epoch) else { return .failed(.cancelled) }
            API.syncAccessCookie(token)
            API.deleteCookie("refresh_token")
            return .refreshed
        } catch let e as APIError {
            // Круг Б (№14): таймаут продления — сбой связи исходного запроса (часто GET), а не «действие могло выполниться».
            if e.isUnconfirmed { return .failed(.offline) }
            switch e {
            case .offline, .cancelled: return .failed(e)
            // HTML хостинга/пустой ответ на продление — сбой связи, а не отказ: сессию не сбрасываем.
            case .badResponse: return .failed(e)
            case .server(let s, _, _) where s >= 500 || s == 429: return .failed(e)
            default: return .rejected
            }
        } catch {
            return .failed(API.mapTransport(error))
        }
    }

    /// Обновить cookie access_token свежим токеном. Сервер читает токен из
    /// заголовка Authorization, а если хостинг его срезал — из этой cookie;
    /// без синхронизации там остался бы старый, уже просроченный токен.
    static func syncAccessCookie(_ token: String) {
        let storage = HTTPCookieStorage.shared
        for c in storage.cookies(for: baseURL) ?? [] where c.name == "access_token" {
            storage.deleteCookie(c)
        }
        let props: [HTTPCookiePropertyKey: Any] = [
            .domain: baseURL.host ?? "yumurta.ru",
            .path: "/",
            .name: "access_token",
            .value: token,
            .secure: "TRUE",
        ]
        if let cookie = HTTPCookie(properties: props) { storage.setCookie(cookie) }
    }

    /// Значение cookie сайта по имени (refresh_token после входа).
    static func cookieValue(_ name: String) -> String? {
        let all = HTTPCookieStorage.shared.cookies(for: baseURL) ?? []
        return all.first(where: { $0.name == name && !$0.value.isEmpty })?.value
    }

    /// Удалить cookie сайта по имени (refresh_token: у него есть срок жизни — cookie попала бы на диск и в резервную копию;
    /// продление шлёт токен в теле, из Keychain).
    static func deleteCookie(_ name: String) {
        let storage = HTTPCookieStorage.shared
        for c in storage.cookies(for: baseURL) ?? [] where c.name == name { storage.deleteCookie(c) }
    }

    /// Стереть все cookie сайта (выход).
    static func clearCookies() {
        let storage = HTTPCookieStorage.shared
        for c in storage.cookies(for: baseURL) ?? [] { storage.deleteCookie(c) }
    }

    /// Заголовки версии приложения (X-App-Version, X-Client, X-Platform) для всех запросов к API.
    static func applyAppHeaders(_ req: inout URLRequest) {
        let v = (Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String) ?? "1.0"
        let b = (Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String) ?? ""
        req.setValue(b.isEmpty ? v : v + " (" + b + ")", forHTTPHeaderField: "X-App-Version")
        req.setValue("admin", forHTTPHeaderField: "X-Client")
        req.setValue("ios", forHTTPHeaderField: "X-Platform")
    }

    private static let userAgent: String = {
        let v = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.0"
        return "YumurtaAdmin/" + v + " (iOS)"
    }()

    /// Снять конверт ответа.
    static func unwrap(_ json: JSON?, status: Int) -> (ok: Bool, data: JSON, meta: JSON, message: String?, details: JSON) {
        guard let j = json else { return ((200..<300).contains(status), .null, .null, nil, .null) }
        let hasEnvelope = j.isObject && (j.object["ok"] != nil || j.object["success"] != nil)
        if !hasEnvelope {
            let msg = j["error"].nonEmptyString ?? j["message"].nonEmptyString
            return ((200..<300).contains(status), j, .null, msg, j["errors"])
        }
        let okFlag = j.object["ok"] != nil ? j["ok"].boolValue : j["success"].boolValue
        var message = j["error"].nonEmptyString
        var details = j["errors"]
        if j["error"].isObject {
            message = j["error"]["message"].nonEmptyString
            if details.isNull { details = j["error"]["details"] }
        }
        if message == nil { message = j["message"].nonEmptyString }
        // Ключ повтора (А618): код ошибки лежит в верхнем `code`, а `errors` пустой (`[]`).
        // Кладём его в details, чтобы MoneyOp.idemReply видел `details["code"]`. Только для
        // idempotency_* и не для 422 (там details читают как ошибки полей формы).
        if status != 422, details.object.isEmpty,
           let code = j["code"].nonEmptyString, (code.hasPrefix("idempotency_") || code == "bonus_unavailable") {
            details = .object(["code": .string(code)])
        }
        return (okFlag, j["data"], j["meta"], message, details)
    }

    /// Ошибка по HTTP-коду и тексту сервера.
    static func error(status: Int, message: String?, details: JSON, retryAfter: Int? = nil) -> APIError {
        switch status {
        case 401: return .unauthorized(message ?? "Требуется вход")
        case 403: return .forbidden(message ?? "Нет прав на это действие. Обратитесь к главному администратору.", details: details)
        case 404: return .notFound(message ?? "Не найдено")
        case 422: return .validation(message ?? "Проверьте правильность заполнения", fields: fieldErrors(details))
        case 429: return .server(status: 429, message: message ?? tooManyText(retryAfter: retryAfter), details: details)
        default:
            // Волна 82-AD-1: без кода в тексте («Ошибка сервера (код 502)» человеку ничего не говорило) — только что делать.
            let fallback = status >= 500 ? "Сервер временно недоступен. Повторите позже." : "Запрос не выполнен. Обновите экран и повторите."
            return .server(status: status, message: message ?? fallback, details: details)
        }
    }

    /// Волна 82-AD-1: 429 без текста сервера — «Слишком много попыток, подождите N с» (Retry-After; до 2 минут — секундами,
    /// дальше — минутами); нет паузы — прежнее «Подождите минуту».
    static func tooManyText(retryAfter: Int?) -> String {
        guard let s = retryAfter, s > 0 else { return "Слишком много запросов. Подождите минуту." }
        if s <= 120 { return "Слишком много попыток, подождите " + String(s) + " с" }
        return "Слишком много попыток, подождите " + String((s + 59) / 60) + " мин"
    }

    /// Retry-After ответа в секундах (1...3600; дата и мусор — nil).
    static func retryAfterSeconds(_ r: HTTPURLResponse) -> Int? {
        guard let v = r.value(forHTTPHeaderField: "Retry-After"),
              let s = Int(v.trimmingCharacters(in: .whitespaces)), (1...3600).contains(s) else { return nil }
        return s
    }

    /// errors {поле: "текст"} или {поле: ["текст", …]} → поле: текст.
    static func fieldErrors(_ details: JSON) -> [String: String] {
        var out: [String: String] = [:]
        for (key, value) in details.object {
            if let s = value.nonEmptyString {
                out[key] = s
            } else {
                let texts = value.array.compactMap { $0.nonEmptyString }
                if !texts.isEmpty { out[key] = texts.joined(separator: " ") }
            }
        }
        return out
    }

    /// Ошибка транспорта → APIError.
    static func mapTransport(_ error: Error) -> APIError {
        if let e = error as? APIError { return e }
        if error is CancellationError { return .cancelled }
        if let u = error as? URLError { return map(u) }
        return .badResponse(plainText(error))
    }

    /// Ошибка транспорта с учётом метода. Круг Б (№14): POST/PUT/PATCH/DELETE ушёл, а ответ не дождались (таймаут) —
    /// действие могло выполниться («Одобрить», «Опубликовать»): текст APIError.unconfirmedText. GET и прочие ошибки
    /// связи — как раньше («Нет связи с сервером…»).
    static func mapTransport(_ error: Error, method: String) -> APIError {
        if method.uppercased() != "GET", let u = error as? URLError, u.code == .timedOut {
            return .badResponse(APIError.unconfirmedText)
        }
        return mapTransport(error)
    }

    /// Русский текст для системной ошибки (Decoding/NSError): `localizedDescription` на устройстве
    /// с английским языком — «The data couldn't be read…», и такое показывать нельзя.
    static func plainText(_ error: Error) -> String {
        if let e = error as? APIError { return e.message }
        if let u = error as? URLError { return map(u).message }
        if error is CancellationError { return APIError.cancelled.message }
        if error is DecodingError { return "Ответ сервера не разобрался. Повторите позже." }
        let ns = error as NSError
        if ns.domain == NSCocoaErrorDomain {
            switch ns.code {
            case 640: return "Не хватает свободного места на устройстве."
            case 257, 513: return "Нет доступа к файлу."
            case 260, 4: return "Файл не найден."
            default: break
            }
        }
        return "Не удалось выполнить операцию (код \(ns.code))."
    }

    /// URLError → APIError.
    static func map(_ u: URLError) -> APIError {
        switch u.code {
        case .cancelled: return .cancelled
        case .notConnectedToInternet, .timedOut, .networkConnectionLost, .cannotFindHost,
             .cannotConnectToHost, .dnsLookupFailed, .internationalRoamingOff, .dataNotAllowed,
             .secureConnectionFailed:
            return .offline
        default:
            return .badResponse("Ошибка сети (код \(u.errorCode)). Повторите позже.")
        }
    }

    private static func multipartBody(boundary: String, fileData: Data, fileName: String, mime: String,
                                      fileField: String, fields: [String: String]) -> Data {
        var body = Data()
        let crlf = "\r\n"
        func append(_ s: String) { if let d = s.data(using: .utf8) { body.append(d) } }
        for key in fields.keys.sorted() {
            append("--" + boundary + crlf)
            append("Content-Disposition: form-data; name=\"" + key + "\"" + crlf + crlf)
            append((fields[key] ?? "") + crlf)
        }
        let safeName = fileName.replacingOccurrences(of: "\"", with: "")
        append("--" + boundary + crlf)
        append("Content-Disposition: form-data; name=\"" + fileField + "\"; filename=\"" + safeName + "\"" + crlf)
        append("Content-Type: " + mime + crlf + crlf)
        body.append(fileData)
        append(crlf + "--" + boundary + "--" + crlf)
        return body
    }
}

/// Итог попытки обновить токен.
enum RefreshOutcome {
    case refreshed
    case rejected
    case failed(APIError)
}

/// Одно обновление токена на всех: десять запросов, получивших 401 разом,
/// ждут один и тот же вызов /api/v1/auth/refresh.
actor TokenRefresher {
    private var inFlight: Task<RefreshOutcome, Never>?

    /// Выполнить `work` или дождаться уже идущего обновления.
    func refresh(_ work: @escaping @Sendable () async -> RefreshOutcome) async -> RefreshOutcome {
        if let t = inFlight { return await t.value }
        let t = Task { await work() }
        inFlight = t
        let result = await t.value
        inFlight = nil
        return result
    }
}

/// Скачанные базы и CSV: tmp/AdminFiles/<UUID>/файл. Файл закрыт (complete protection), удаляется после
/// закрытия окна «Поделиться», при выходе и при запуске.
enum TempFiles {
    static var root: URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("AdminFiles", isDirectory: true)
    }

    /// Адрес новой подпапки (создаёт вызывающий).
    static func newFolder() -> URL {
        root.appendingPathComponent(UUID().uuidString, isDirectory: true)
    }

    /// Имя без служебных "." и ".." (иначе путь выйдет из своей подпапки).
    static func safeName(_ clean: String) -> String {
        let t = clean.trimmingCharacters(in: .whitespacesAndNewlines)
        return (t.isEmpty || t == "." || t == "..") ? "file" : clean
    }

    /// Записать данные файлом `name` в новую подпапку с защитой complete.
    static func write(_ data: Data, name: String) throws -> URL {
        let dir = newFolder()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true,
                                                attributes: [.protectionKey: FileProtectionType.complete])
        let clean = (name as NSString).lastPathComponent
        let url = dir.appendingPathComponent(safeName(clean))
        try data.write(to: url, options: [.atomic, .completeFileProtection])
        return url
    }

    /// Удалить файл (с его подпапкой), если он лежит в нашей папке.
    static func remove(_ url: URL) {
        let rootPath = root.standardizedFileURL.path
        let dir = url.deletingLastPathComponent().standardizedFileURL
        guard dir.path.hasPrefix(rootPath + "/") else { return }
        try? FileManager.default.removeItem(at: dir)
    }

    /// Стереть всё (выход, запуск).
    static func clearAll() {
        try? FileManager.default.removeItem(at: root)
    }
}
