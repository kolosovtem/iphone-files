// Файлы на iPhone - обмен файлами между Mac и iPhone по кабелю.
// Приложение в строке меню. Файлы попадают в папки приложений в «Файлы» -> «На iPhone».
// Разработано produmano.kg. Реклама: Агентство Добрых Дел, https://dobroe.agency/

import AppKit
import SwiftUI
import UniformTypeIdentifiers
import ServiceManagement

let kAgencyURL = "https://dobroe.agency/"
let kDevURL = "https://produmano.kg/"
let kRepoURL = "https://github.com/kolosovtem/iphone-files"
let kBoostyURL = "https://boosty.to/gambody"
let kVersionURL = "https://raw.githubusercontent.com/kolosovtem/iphone-files/main/VERSION"
let kInstallCommand = "curl -fsSL https://raw.githubusercontent.com/kolosovtem/iphone-files/main/install.sh | bash"

// MARK: - Обновления

enum Updater {
    /// Версия этой сборки (для проверки можно подменить: defaults write kg.produmano.iphonefiles versionOverride 0.9)
    static var current: String {
        UserDefaults.standard.string(forKey: "versionOverride")
            ?? (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0")
    }

    static func parts(_ v: String) -> [Int] {
        v.split(separator: ".").map { Int($0.filter(\.isNumber)) ?? 0 }
    }

    static func isNewer(_ a: String, than b: String) -> Bool {
        let x = parts(a), y = parts(b)
        for i in 0..<max(x.count, y.count) {
            let p = i < x.count ? x[i] : 0, q = i < y.count ? y[i] : 0
            if p != q { return p > q }
        }
        return false
    }

    /// Последняя версия на GitHub (файл VERSION) или nil, если нет сети
    static func fetchLatest() async -> String? {
        guard let url = URL(string: kVersionURL + "?t=\(Int(Date().timeIntervalSince1970))") else { return nil }
        var req = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
        req.setValue("iphone-files/\(current)", forHTTPHeaderField: "User-Agent")
        guard let (data, resp) = try? await URLSession.shared.data(for: req),
              (resp as? HTTPURLResponse)?.statusCode == 200,
              let text = String(data: data, encoding: .utf8) else { return nil }
        let v = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !v.isEmpty, v.count < 20, v.allSatisfy({ $0.isNumber || $0 == "." }) else { return nil }
        return v
    }

    static var logURL: URL {
        FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Logs/iphone-files-update.log")
    }

    /// Обновление в один клик, без Терминала: та же команда, что и установка, в фоне.
    /// В конце build.sh сам закрывает это приложение и открывает новую версию.
    /// Вывод идёт в файл, а не в канал: когда старое приложение закроется, установка не оборвётся.
    static func runUpdate(onFail: @escaping (String) -> Void) {
        let log = logURL
        try? FileManager.default.createDirectory(at: log.deletingLastPathComponent(), withIntermediateDirectories: true)
        FileManager.default.createFile(atPath: log.path, contents: nil)
        guard let fh = FileHandle(forWritingAtPath: log.path) else {
            onFail(L("нет доступа к папке журналов", "cannot write the log"))
            return
        }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/bash")
        p.arguments = ["-c", "export IPHONE_FILES_LANG=\(Lang.isRu ? "ru" : "en"); " + kInstallCommand]
        p.standardOutput = fh
        p.standardError = fh
        p.standardInput = FileHandle.nullDevice
        let appPath = Bundle.main.bundlePath
        p.terminationHandler = { proc in
            try? fh.close()
            if proc.terminationStatus == 0 {
                // установка прошла, а мы ещё живы: перезапускаемся в новую версию сами
                DispatchQueue.main.async {
                    let r = Process()
                    r.executableURL = URL(fileURLWithPath: "/bin/sh")
                    r.arguments = ["-c", "sleep 1; /usr/bin/open \"$0\"", appPath]
                    try? r.run()
                    NSApp.terminate(nil)
                }
                return
            }
            // сюда попадаем, только если установка не удалась
            if proc.terminationStatus != 0 {
                let text = (try? String(contentsOf: log, encoding: .utf8)) ?? ""
                let tail = text.split(separator: "\n").suffix(3).joined(separator: " ")
                    .replacingOccurrences(of: "\u{1B}[1m", with: "").replacingOccurrences(of: "\u{1B}[0m", with: "")
                    .replacingOccurrences(of: "\u{1B}[31m", with: "")
                DispatchQueue.main.async { onFail(tail) }
            }
        }
        do {
            try p.run()
        } catch {
            onFail(error.localizedDescription)
        }
    }
}

// MARK: - Язык (RU / EN)

enum Lang {
    /// "auto" (как в системе), "ru" или "en"
    static var setting: String {
        get { UserDefaults.standard.string(forKey: "lang") ?? "auto" }
        set { UserDefaults.standard.set(newValue, forKey: "lang") }
    }
    static var isRu: Bool {
        switch setting {
        case "ru": return true
        case "en": return false
        default: return (Locale.preferredLanguages.first ?? "en").lowercased().hasPrefix("ru")
        }
    }
}

/// Строка на текущем языке
func L(_ ru: String, _ en: String) -> String { Lang.isRu ? ru : en }

func appTitle() -> String { L("Файлы на iPhone", "iPhone Files") }

// MARK: - Помощник (Python, только стандартная библиотека)

typealias JSON = [String: Any]

enum Helper {
    static var script: String {
        Bundle.main.path(forResource: "iphone-helper", ofType: "py") ?? ""
    }

    /// Процесс с семафором завершения (waitUntilExit в фоне ненадёжен)
    static func makeProcess(_ args: [String]) -> (Process, Pipe) {
        let (p, pipe, _) = makeProcessWithExit(args)
        return (p, pipe)
    }

    static func makeProcessWithExit(_ args: [String]) -> (Process, Pipe, DispatchSemaphore) {
        let done = DispatchSemaphore(value: 0)
        let p = Process()
        p.terminationHandler = { _ in done.signal() }
        p.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        p.arguments = ["-I", "-B", script] + args
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = FileHandle.nullDevice
        p.standardInput = FileHandle.nullDevice
        return (p, pipe, done)
    }

    static func parse(_ line: Data) -> JSON? {
        guard !line.isEmpty, let obj = try? JSONSerialization.jsonObject(with: line) as? JSON else { return nil }
        return obj
    }

    /// Читает stdout построчно в фоне. onLine вызывается для каждой строки JSON.
    static func readLines(_ handle: FileHandle, onLine: (JSON) -> Void) {
        var buffer = Data()
        while true {
            let chunk = handle.availableData
            if chunk.isEmpty { break }
            buffer.append(chunk)
            while let nl = buffer.firstIndex(of: 0x0A) {
                let line = buffer.subdata(in: buffer.startIndex..<nl)
                buffer.removeSubrange(buffer.startIndex...nl)
                if let obj = parse(line) { onLine(obj) }
            }
        }
        if let obj = parse(buffer) { onLine(obj) }
    }

    /// Запуск команды. Возвращает последнюю строку JSON (результат).
    static func run(_ args: [String],
                    onStart: ((Process) -> Void)? = nil,
                    onProgress: ((JSON) -> Void)? = nil) async -> JSON {
        await withCheckedContinuation { (cont: CheckedContinuation<JSON, Never>) in
            let (p, pipe, done) = makeProcessWithExit(args)
            do {
                try p.run()
            } catch {
                cont.resume(returning: ["ok": false, "code": "python", "message": error.localizedDescription])
                return
            }
            onStart?(p)
            // сторож: короткие команды не дольше 90 секунд
            let long = ["push", "pull", "rm"].contains(args.first ?? "")
            if !long {
                DispatchQueue.global().asyncAfter(deadline: .now() + 90) {
                    if p.isRunning { p.terminate() }
                }
            }
            DispatchQueue.global(qos: .userInitiated).async {
                var last: JSON?
                readLines(pipe.fileHandleForReading) { obj in
                    if obj["progress"] != nil && obj["ok"] == nil {
                        onProgress?(obj)
                    } else {
                        last = obj
                    }
                }
                _ = done.wait(timeout: .now() + 30)
                if let last = last {
                    cont.resume(returning: last)
                } else if p.terminationReason == .uncaughtSignal {
                    cont.resume(returning: ["ok": false, "code": "cancelled", "message": "cancelled"])
                } else {
                    cont.resume(returning: ["ok": false, "code": "python", "message": "exit \(p.terminationStatus)"])
                }
            }
        }
    }
}

func errorText(_ r: JSON) -> String {
    let code = r["code"] as? String ?? ""
    let msg = r["message"] as? String ?? ""
    switch code {
    case "no_device": return L("iPhone отключён.", "iPhone is disconnected.")
    case "not_paired": return L("Разблокируйте iPhone и нажмите «Доверять».", "Unlock the iPhone and tap Trust.")
    case "locked": return L("Разблокируйте iPhone и повторите.", "Unlock the iPhone and try again.")
    case "app_not_found": return L("Приложение не найдено на iPhone. Обновите список.", "The app was not found on the iPhone. Refresh the list.")
    case "no_space": return L("На iPhone не хватает места.", "Not enough space on the iPhone.")
    case "exists": return L("Файл или папка с таким именем уже есть.", "A file or folder with this name already exists.")
    case "not_found": return L("Файл или папка не найдены. Обновите список.", "File or folder not found. Refresh the list.")
    case "permission": return L("Нет доступа к этому файлу.", "No access to this file.")
    case "invalid_name": return L("Недопустимое имя.", "Invalid name.")
    case "not_empty": return L("Папка не пуста.", "The folder is not empty.")
    case "usbmuxd": return L("Служба подключения iPhone в macOS не отвечает. Переподключите кабель.", "The macOS iPhone connection service is not responding. Reconnect the cable.")
    case "python": return L("Не запускается Python. Установите инструменты командой xcode-select --install", "Python does not start. Install the tools with xcode-select --install")
    case "local_io": return L("Ошибка на диске Mac: ", "Mac disk error: ") + msg
    case "ssl", "lockdown", "service", "connect_failed", "disconnected":
        return L("Связь с iPhone прервалась. Проверьте кабель и повторите.", "Connection to the iPhone was lost. Check the cable and try again.")
    default:
        return L("Ошибка: ", "Error: ") + (msg.isEmpty ? code : msg)
    }
}

// MARK: - Модель

struct Device: Identifiable, Equatable {
    let id: String          // UDID
    var name: String
    var model: String
    var ios: String
    var connection: String
    var error: String?
}

struct PhoneApp: Identifiable, Equatable {
    let id: String          // bundle id
    let name: String
    let filesApp: Bool      // видно в «Файлах»
}

struct FileItem: Identifiable, Hashable {
    var id: String { name }
    let name: String
    let isDir: Bool
    let size: Int64
    let mtime: Date?
}

enum PhoneState: Equatable {
    case none, connecting, notPaired, locked, ready, failed(String)
}

/// Размер файла на языке интерфейса (ByteCountFormatter берёт язык системы)
func bytes(_ n: Int64) -> String {
    let units = Lang.isRu ? ["Б", "КБ", "МБ", "ГБ", "ТБ"] : ["bytes", "KB", "MB", "GB", "TB"]
    var v = Double(n)
    var i = 0
    while v >= 1000 && i < units.count - 1 { v /= 1000; i += 1 }
    var num = i == 0 ? String(Int(v)) : (v >= 100 ? String(format: "%.0f", v) : String(format: "%.1f", v))
    if Lang.isRu { num = num.replacingOccurrences(of: ".", with: ",") }
    return num + " " + units[i]
}

func joinPath(_ base: String, _ name: String) -> String {
    base == "/" ? "/" + name : base + "/" + name
}

final class URLBox: @unchecked Sendable {
    private var urls: [URL] = []
    private let lock = NSLock()
    func add(_ u: URL) { lock.lock(); urls.append(u); lock.unlock() }
    var all: [URL] { lock.lock(); defer { lock.unlock() }; return urls }
}

@MainActor
final class AppModel: ObservableObject {
    @Published var devices: [Device] = []
    @Published var deviceID: String?
    @Published var state: PhoneState = .none
    @Published var apps: [PhoneApp] = []
    @Published var appsLoading = false
    @Published var appID: String?
    @Published var path = "/"
    @Published var items: [FileItem] = []
    @Published var listing = false
    @Published var selection = Set<String>()
    @Published var busy = false
    @Published var progress: Double = 0
    @Published var progressText = ""
    @Published var message: String?
    @Published var freeSpace: Int64?
    @Published var icons: [String: NSImage] = [:]
    @Published var langTick = 0

    var onNewDevice: (() -> Void)?
    var onUpdateFound: ((String) -> Void)?
    @Published var updateVersion: String?
    @Published var updating = false

    /// Одна кнопка: скачать, собрать, перезапустить. Повторно не предлагаем, пока идёт.
    func startUpdate() {
        guard !updating, let v = updateVersion else { return }
        updating = true
        message = nil
        UserDefaults.standard.set(v, forKey: "updateAttemptVersion")
        UserDefaults.standard.set(Date().timeIntervalSince1970, forKey: "updateAttemptTime")
        Updater.runUpdate { err in
            Task { @MainActor in
                self.updating = false
                self.message = L("Обновление не установилось: ", "The update failed: ") + err
                    + L(" Подробности: ~/Library/Logs/iphone-files-update.log", " Details: ~/Library/Logs/iphone-files-update.log")
            }
        }
    }

    /// Недавно уже пробовали поставить эту версию: не показываем окно снова (только полосу в окне)
    func recentlyTried(_ v: String) -> Bool {
        UserDefaults.standard.string(forKey: "updateAttemptVersion") == v
            && Date().timeIntervalSince1970 - UserDefaults.standard.double(forKey: "updateAttemptTime") < 15 * 60
    }
    private var updateTimer: Timer?

    /// Проверка обновлений: при запуске и каждые 6 часов
    func checkForUpdates(manual: Bool = false) async -> String? {
        guard let latest = await Updater.fetchLatest() else { return nil }
        if Updater.isNewer(latest, than: Updater.current) {
            let isNew = updateVersion != latest
            updateVersion = latest
            if isNew || manual { onUpdateFound?(latest) }
            return latest
        }
        updateVersion = nil
        return Updater.current
    }
    var onDevicesChanged: (() -> Void)?

    private var current: Process?
    private var watcher: Process?
    private var refreshPending = false
    private var refreshing = false
    private var knownUDIDs = Set<String>()
    private var pollTimer: Timer?
    private var stopped = false

    var device: Device? { devices.first { $0.id == deviceID } }
    var app: PhoneApp? { apps.first { $0.id == appID } }

    // MARK: подключение

    /// Демо-режим для скриншотов: defaults write kg.produmano.iphonefiles demoMode -bool true
    private func startDemo() {
        devices = [Device(id: "demo", name: "iPhone", model: "iPhone17,1", ios: "26.1", connection: "USB", error: nil)]
        deviceID = "demo"
        state = .ready
        let demo: [(String, String, String, NSColor)] = [
            ("vlc", "VLC", "play.fill", .systemOrange),
            ("docs", "Documents", "doc.fill", .systemBlue),
            ("pages", "Pages", "pencil", .systemOrange),
            ("numbers", "Numbers", "chart.bar.fill", .systemGreen),
            ("keynote", "Keynote", "rectangle.on.rectangle", .systemBlue),
            ("gb", "GarageBand", "guitars.fill", .systemRed),
            ("imovie", "iMovie", "star.fill", .systemPurple),
        ]
        apps = demo.map { PhoneApp(id: $0.0, name: $0.1, filesApp: true) }
        for (id, _, symbol, color) in demo {
            let img = NSImage(size: NSSize(width: 40, height: 40), flipped: false) { r in
                color.setFill()
                NSBezierPath(roundedRect: r, xRadius: 9, yRadius: 9).fill()
                let cfg = NSImage.SymbolConfiguration(pointSize: 20, weight: .semibold)
                if let sym = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?.withSymbolConfiguration(cfg) {
                    let tinted = NSImage(size: sym.size, flipped: false) { sr in
                        sym.draw(in: sr)
                        NSColor.white.set()
                        sr.fill(using: .sourceAtop)
                        return true
                    }
                    tinted.draw(in: NSRect(x: (r.width - sym.size.width) / 2, y: (r.height - sym.size.height) / 2,
                                           width: sym.size.width, height: sym.size.height))
                }
                return true
            }
            icons[id] = img
        }
        appID = "vlc"
        freeSpace = 84_300_000_000
        let now = Date()
        items = [
            FileItem(name: L("Фильмы", "Movies"), isDir: true, size: 0, mtime: now.addingTimeInterval(-3600 * 30)),
            FileItem(name: L("Сериалы", "TV Shows"), isDir: true, size: 0, mtime: now.addingTimeInterval(-3600 * 72)),
            FileItem(name: L("Отпуск в горах.mp4", "Mountain trip.mp4"), isDir: false, size: 1_840_000_000, mtime: now.addingTimeInterval(-600)),
            FileItem(name: L("Концерт.mov", "Concert.mov"), isDir: false, size: 734_000_000, mtime: now.addingTimeInterval(-7200)),
            FileItem(name: L("Мультики для дочки.mkv", "Cartoons.mkv"), isDir: false, size: 412_000_000, mtime: now.addingTimeInterval(-86400)),
            FileItem(name: L("Подкаст выпуск 12.mp3", "Podcast episode 12.mp3"), isDir: false, size: 58_000_000, mtime: now.addingTimeInterval(-86400 * 3)),
        ]
        selection = [items[2].name]
    }

    func start() {
        if UserDefaults.standard.bool(forKey: "demoMode") { startDemo(); return }
        Task {
            try? await Task.sleep(nanoseconds: 5_000_000_000)
            _ = await checkForUpdates()
        }
        updateTimer = Timer.scheduledTimer(withTimeInterval: 6 * 3600, repeats: true) { _ in
            Task { @MainActor in _ = await self.checkForUpdates() }
        }
        startWatcher()
        scheduleRefresh(delay: 0.1)
        // запасной опрос: пока ждём «Доверять» или iPhone заблокирован
        pollTimer = Timer.scheduledTimer(withTimeInterval: 4, repeats: true) { _ in
            Task { @MainActor in
                if self.state == .notPaired || self.state == .locked || self.watcher == nil {
                    self.scheduleRefresh(delay: 0)
                }
            }
        }
    }

    private func startWatcher() {
        let (p, pipe, done) = Helper.makeProcessWithExit(["watch"])
        do { try p.run() } catch { watcher = nil; return }
        watcher = p
        DispatchQueue.global(qos: .utility).async {
            Helper.readLines(pipe.fileHandleForReading) { obj in
                guard let ev = obj["event"] as? String, ev != "listening" else { return }
                Task { @MainActor in self.scheduleRefresh(delay: ev == "detached" ? 0.2 : 1.0) }
            }
            _ = done.wait(timeout: .now() + 10)
            Task { @MainActor in
                self.watcher = nil
                if self.stopped { return }
                try? await Task.sleep(nanoseconds: 3_000_000_000)
                self.startWatcher()
            }
        }
    }

    func stop() {
        stopped = true
        watcher?.terminate()
        current?.terminate()
    }

    func scheduleRefresh(delay: Double) {
        if refreshPending { return }
        refreshPending = true
        Task { @MainActor in
            if delay > 0 { try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000)) }
            self.refreshPending = false
            await self.refreshDevices()
        }
    }

    func refreshDevices() async {
        if refreshing { scheduleRefresh(delay: 1); return }
        refreshing = true
        defer { refreshing = false }
        if devices.isEmpty && state == .none { state = .connecting }
        let r = await Helper.run(["devices"])
        guard r["ok"] as? Bool == true, let rows = r["devices"] as? [JSON] else {
            if devices.isEmpty { state = .failed(errorText(r)) }
            return
        }
        let newDevices: [Device] = rows.compactMap { d in
            guard let udid = d["udid"] as? String else { return nil }
            return Device(id: udid,
                          name: d["name"] as? String ?? "iPhone",
                          model: d["model"] as? String ?? "",
                          ios: d["ios"] as? String ?? "",
                          connection: d["connection"] as? String ?? "USB",
                          error: d["error"] as? String)
        }
        let newIDs = Set(newDevices.map(\.id))
        let appeared = !newIDs.subtracting(knownUDIDs).isEmpty
        knownUDIDs = newIDs
        let oldDevice = device
        devices = newDevices
        if deviceID == nil || !newIDs.contains(deviceID!) {
            deviceID = newDevices.first(where: { $0.connection == "USB" })?.id ?? newDevices.first?.id
        }
        guard let dev = device else {
            state = .none
            clearPhone()
            onDevicesChanged?()
            return
        }
        let newState: PhoneState
        switch dev.error {
        case nil: newState = .ready
        case "not_paired": newState = .notPaired
        case "locked": newState = .locked
        default: newState = .failed(errorText(["code": dev.error ?? ""]))
        }
        let becameReady = newState == .ready && (state != .ready || oldDevice?.id != dev.id)
        state = newState
        if newState != .ready { clearPhone() }
        onDevicesChanged?()
        if appeared { onNewDevice?() }
        if becameReady { await loadApps() }
    }

    private func clearPhone() {
        apps = []; appID = nil; items = []; selection = []; path = "/"; freeSpace = nil
    }

    func selectDevice(_ id: String) {
        guard id != deviceID else { return }
        deviceID = id
        clearPhone()
        state = .connecting
        Task { await refreshDevices() }
    }

    // MARK: приложения

    func loadApps() async {
        guard let udid = deviceID else { return }
        appsLoading = true
        let r = await Helper.run(["apps", udid])
        appsLoading = false
        guard udid == deviceID else { return }
        guard r["ok"] as? Bool == true, let rows = r["apps"] as? [JSON] else {
            message = errorText(r)
            return
        }
        apps = rows.compactMap { a in
            guard let b = a["bundle"] as? String else { return nil }
            return PhoneApp(id: b, name: a["name"] as? String ?? b, filesApp: a["filesApp"] as? Bool ?? false)
        }
        let last = UserDefaults.standard.string(forKey: "lastApp.\(udid)")
        let pick = apps.first(where: { $0.id == last })?.id ?? apps.first?.id
        if let pick = pick {
            appID = pick
            path = "/"
            await list()
            await updateSpace()
        }
        await loadIcons()
    }

    private var iconDir: URL {
        let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        return base.appendingPathComponent("kg.produmano.iphonefiles/icons", isDirectory: true)
    }

    func loadIcons() async {
        guard let udid = deviceID else { return }
        let dir = iconDir.appendingPathComponent(udid, isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let missing = apps.map(\.id).filter {
            !FileManager.default.fileExists(atPath: dir.appendingPathComponent($0 + ".png").path)
        }
        if !missing.isEmpty {
            _ = await Helper.run(["icons", udid, dir.path] + missing)
        }
        var result = icons
        for a in apps {
            if let img = NSImage(contentsOf: dir.appendingPathComponent(a.id + ".png")) {
                result[a.id] = img
            }
        }
        icons = result
    }

    func selectApp(_ id: String?) {
        guard let id = id, id != appID, !busy else { return }
        appID = id
        if let udid = deviceID { UserDefaults.standard.set(id, forKey: "lastApp.\(udid)") }
        path = "/"
        items = []
        selection = []
        Task {
            await list()
            await updateSpace()
        }
    }

    // MARK: файлы

    func list() async {
        guard let udid = deviceID, let bundle = appID else { return }
        listing = true
        let want = path
        let r = await Helper.run(["ls", udid, bundle, want])
        listing = false
        guard udid == deviceID, bundle == appID, want == path else { return }
        guard r["ok"] as? Bool == true, let rows = r["items"] as? [JSON] else {
            if r["code"] as? String == "not_found" && path != "/" {
                path = "/"
                await self.list()
                return
            }
            message = errorText(r)
            if ["no_device", "not_paired", "locked", "disconnected"].contains(r["code"] as? String ?? "") {
                scheduleRefresh(delay: 0.3)
            }
            return
        }
        items = rows.compactMap { i in
            guard let n = i["name"] as? String else { return nil }
            let mt = i["mtime"] as? Double ?? 0
            return FileItem(name: n,
                            isDir: i["dir"] as? Bool ?? false,
                            size: (i["size"] as? NSNumber)?.int64Value ?? 0,
                            mtime: mt > 0 ? Date(timeIntervalSince1970: mt) : nil)
        }
        selection = selection.filter { s in items.contains { $0.name == s } }
    }

    func updateSpace() async {
        guard let udid = deviceID, let bundle = appID else { return }
        let r = await Helper.run(["space", udid, bundle])
        if r["ok"] as? Bool == true, let f = r["free"] as? NSNumber { freeSpace = f.int64Value }
    }

    func reload() {
        message = nil
        if state != .ready {
            scheduleRefresh(delay: 0)
            return
        }
        Task {
            if apps.isEmpty { await loadApps() } else { await list(); await updateSpace() }
        }
    }

    func go(to p: String) {
        guard !busy else { return }
        path = p
        selection = []
        items = []
        Task { await list() }
    }

    func goUp() {
        guard path != "/" else { return }
        let parent = (path as NSString).deletingLastPathComponent
        go(to: parent.isEmpty ? "/" : parent)
    }

    func open(_ ids: Set<String>) {
        let chosen = items.filter { ids.contains($0.id) }
        if chosen.count == 1, let it = chosen.first, it.isDir {
            go(to: joinPath(path, it.name))
            return
        }
        let files = chosen.filter { !$0.isDir }
        guard !files.isEmpty else { return }
        // открыть: копия во временную папку и открыть программой Mac
        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("iphone-files-open-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        Task {
            if let r = await operation(["pull", deviceID ?? "", appID ?? "", tmp.path] + files.map { joinPath(path, $0.name) },
                                       verb: L("Открываю", "Opening")),
               let names = r["names"] as? [String] {
                for n in names { NSWorkspace.shared.open(tmp.appendingPathComponent(n)) }
            }
        }
    }

    /// Операция с прогрессом. Одновременно только одна.
    func operation(_ args: [String], verb: String) async -> JSON? {
        guard !busy else { return nil }
        busy = true
        message = nil
        progress = 0
        progressText = verb + "..."
        let r = await Helper.run(args, onStart: { p in
            Task { @MainActor in self.current = p }
        }, onProgress: { obj in
            let done = (obj["progress"] as? NSNumber)?.int64Value ?? 0
            let total = (obj["total"] as? NSNumber)?.int64Value ?? 0
            let file = obj["file"] as? String ?? ""
            Task { @MainActor in
                self.progress = total > 0 ? min(1, Double(done) / Double(total)) : 0
                var t = verb
                if !file.isEmpty { t += " «\(file)»" }
                if total > 0 { t += "  " + bytes(done) + L(" из ", " of ") + bytes(total) }
                self.progressText = t
            }
        })
        current = nil
        busy = false
        progressText = ""
        if r["ok"] as? Bool == true { return r }
        if r["code"] as? String != "cancelled" { message = errorText(r) }
        return nil
    }

    func cancel() {
        current?.terminate()
    }

    func upload(_ urls: [URL]) {
        guard state == .ready, let udid = deviceID, let bundle = appID, !urls.isEmpty else { return }
        let target = path
        Task {
            let r = await operation(["push", udid, bundle, target] + urls.map(\.path), verb: L("Отправляю", "Sending"))
            await list()
            await updateSpace()
            if let names = r?["names"] as? [String] { selection = Set(names) }
        }
    }

    /// Без кабеля: отправка через AirDrop (системное окно выбора устройства)
    func airDrop(_ urls: [URL]) {
        guard !urls.isEmpty else { return }
        guard let service = NSSharingService(named: .sendViaAirDrop), service.canPerform(withItems: urls) else {
            message = L("AirDrop недоступен: включите Wi-Fi и Bluetooth на Mac и iPhone.",
                        "AirDrop is not available: turn on Wi-Fi and Bluetooth on the Mac and iPhone.")
            return
        }
        NSApp.activate(ignoringOtherApps: true)
        service.perform(withItems: urls)
    }

    func chooseAndAirDrop() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = true
        panel.prompt = L("Отправить по AirDrop", "Send with AirDrop")
        panel.message = L("Выберите файлы для отправки на iPhone по AirDrop", "Choose files to send to the iPhone with AirDrop")
        NSApp.activate(ignoringOtherApps: true)
        if panel.runModal() == .OK { airDrop(panel.urls) }
    }

    /// Куда уйдут перетащенные файлы: в папку iPhone по кабелю или по AirDrop
    var dropGoesByCable: Bool { state == .ready && appID != nil }

    func handleDrop(_ providers: [NSItemProvider]) -> Bool {
        guard !busy else { return false }
        let byCable = dropGoesByCable
        let group = DispatchGroup()
        let box = URLBox()
        for p in providers where p.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
            group.enter()
            p.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
                var url: URL?
                if let d = item as? Data { url = URL(dataRepresentation: d, relativeTo: nil) }
                else if let u = item as? URL { url = u }
                if let u = url { box.add(u) }
                group.leave()
            }
        }
        group.notify(queue: .main) {
            Task { @MainActor in
                if byCable { self.upload(box.all) } else { self.airDrop(box.all) }
            }
        }
        return true
    }

    func chooseAndUpload() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = true
        panel.prompt = L("Отправить на iPhone", "Send to iPhone")
        panel.message = L("Выберите файлы или папки для iPhone", "Choose files or folders for the iPhone")
        NSApp.activate(ignoringOtherApps: true)
        if panel.runModal() == .OK { upload(panel.urls) }
    }

    func download(_ ids: Set<String>) {
        guard let udid = deviceID, let bundle = appID else { return }
        let chosen = items.filter { ids.contains($0.id) }
        guard !chosen.isEmpty else { return }
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.prompt = L("Сохранить сюда", "Save here")
        panel.message = L("Куда сохранить файлы с iPhone?", "Where to save the files from the iPhone?")
        panel.directoryURL = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first
        NSApp.activate(ignoringOtherApps: true)
        guard panel.runModal() == .OK, let dir = panel.url else { return }
        Task {
            if let r = await operation(["pull", udid, bundle, dir.path] + chosen.map { joinPath(path, $0.name) },
                                       verb: L("Сохраняю", "Saving")),
               let names = r["names"] as? [String] {
                NSWorkspace.shared.activateFileViewerSelecting(names.map { dir.appendingPathComponent($0) })
            }
        }
    }

    func delete(_ ids: Set<String>) {
        guard let udid = deviceID, let bundle = appID else { return }
        let chosen = items.filter { ids.contains($0.id) }
        guard !chosen.isEmpty else { return }
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = chosen.count == 1
            ? L("Удалить «\(chosen[0].name)» с iPhone?", "Delete “\(chosen[0].name)” from the iPhone?")
            : L("Удалить с iPhone объектов: \(chosen.count)?", "Delete \(chosen.count) items from the iPhone?")
        alert.informativeText = L("Файлы удалятся сразу, без корзины. Это нельзя отменить.",
                                  "The files are deleted immediately, without Trash. This cannot be undone.")
        alert.addButton(withTitle: L("Удалить", "Delete"))
        alert.addButton(withTitle: L("Отмена", "Cancel"))
        NSApp.activate(ignoringOtherApps: true)
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        Task {
            _ = await operation(["rm", udid, bundle] + chosen.map { joinPath(path, $0.name) }, verb: L("Удаляю", "Deleting"))
            selection = []
            await list()
            await updateSpace()
        }
    }

    private func askName(title: String, button: String, initial: String) -> String? {
        let alert = NSAlert()
        alert.messageText = title
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 280, height: 24))
        field.stringValue = initial
        alert.accessoryView = field
        alert.addButton(withTitle: button)
        alert.addButton(withTitle: L("Отмена", "Cancel"))
        alert.window.initialFirstResponder = field
        NSApp.activate(ignoringOtherApps: true)
        guard alert.runModal() == .alertFirstButtonReturn else { return nil }
        let name = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        if name.isEmpty { return nil }
        if name.contains("/") || name == "." || name == ".." {
            message = errorText(["code": "invalid_name"])
            return nil
        }
        return name
    }

    func newFolder() {
        guard let udid = deviceID, let bundle = appID else { return }
        guard let name = askName(title: L("Новая папка на iPhone", "New folder on the iPhone"),
                                 button: L("Создать", "Create"),
                                 initial: L("Новая папка", "New Folder")) else { return }
        Task {
            let r = await operation(["mkdir", udid, bundle, joinPath(path, name)], verb: L("Создаю папку", "Creating folder"))
            await list()
            if let n = r?["name"] as? String { selection = [n] }
        }
    }

    func rename(_ ids: Set<String>) {
        guard ids.count == 1, let old = ids.first, let udid = deviceID, let bundle = appID else { return }
        guard let name = askName(title: L("Новое имя", "New name"), button: L("Переименовать", "Rename"), initial: old),
              name != old else { return }
        Task {
            _ = await operation(["rename", udid, bundle, joinPath(path, old), name], verb: L("Переименовываю", "Renaming"))
            await list()
            selection = [name]
        }
    }
}

// MARK: - Окно (SwiftUI)

struct MainView: View {
    @EnvironmentObject var m: AppModel

    var body: some View {
        let _ = m.langTick
        HStack(spacing: 0) {
            Sidebar()
                .frame(width: 240)
            Divider()
            DetailView()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(minWidth: 780, minHeight: 480)
    }
}

struct Sidebar: View {
    @EnvironmentObject var m: AppModel

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
                .padding(12)
            Divider()
            if m.state == .ready {
                if m.appsLoading && m.apps.isEmpty {
                    ProgressView().controlSize(.small).frame(maxWidth: .infinity).padding(.top, 20)
                    Spacer()
                } else {
                    List(selection: Binding(get: { m.appID }, set: { m.selectApp($0) })) {
                        Section(L("Папки приложений", "App folders")) {
                            ForEach(m.apps) { a in
                                HStack(spacing: 8) {
                                    if let img = m.icons[a.id] {
                                        Image(nsImage: img).resizable().frame(width: 20, height: 20)
                                            .clipShape(RoundedRectangle(cornerRadius: 5))
                                    } else {
                                        Image(systemName: "app.dashed").frame(width: 20, height: 20)
                                    }
                                    Text(a.name).lineLimit(1)
                                    Spacer(minLength: 0)
                                    if !a.filesApp {
                                        Image(systemName: "eye.slash")
                                            .foregroundColor(.secondary)
                                            .help(L("Не видно в «Файлах»: файлы откроются только в самом приложении",
                                                    "Not shown in Files: the files open only inside the app"))
                                    }
                                }
                                .tag(a.id as String?)
                            }
                        }
                    }
                    .listStyle(.sidebar)
                }
            } else {
                Spacer()
            }
            Divider()
            VStack(alignment: .leading, spacing: 4) {
                Button(L("Реклама: Агентство Добрых Дел", "Ad: Dobroe Agency")) {
                    NSWorkspace.shared.open(URL(string: kAgencyURL)!)
                }
                .buttonStyle(.link)
                Button(L("Поддержать автора на Boosty", "Support the author on Boosty")) {
                    NSWorkspace.shared.open(URL(string: kBoostyURL)!)
                }
                .buttonStyle(.link)
            }
            .font(.caption)
            .padding(10)
        }
    }

    @ViewBuilder var header: some View {
        HStack(spacing: 10) {
            Image(systemName: m.device?.model.hasPrefix("iPad") == true ? "ipad" : "iphone")
                .font(.system(size: 26))
                .foregroundColor(m.state == .ready ? .accentColor : .secondary)
            VStack(alignment: .leading, spacing: 2) {
                if m.devices.count > 1 {
                    Picker("", selection: Binding(get: { m.deviceID ?? "" }, set: { m.selectDevice($0) })) {
                        ForEach(m.devices) { d in Text(d.name).tag(d.id) }
                    }
                    .labelsHidden()
                } else {
                    Text(m.device?.name ?? L("iPhone не подключён", "No iPhone connected"))
                        .font(.headline).lineLimit(1)
                }
                Text(subtitle).font(.caption).foregroundColor(.secondary).lineLimit(1)
            }
        }
    }

    var subtitle: String {
        guard let d = m.device else { return L("Подключите кабелем", "Connect with a cable") }
        var s = d.ios.isEmpty ? "" : "iOS \(d.ios)"
        if d.connection != "USB" { s += (s.isEmpty ? "" : " · ") + "Wi-Fi" }
        if let f = m.freeSpace { s += (s.isEmpty ? "" : " · ") + L("свободно ", "free ") + bytes(f) }
        return s
    }
}

struct DetailView: View {
    @EnvironmentObject var m: AppModel
    @State private var dropTarget = false

    var body: some View {
        VStack(spacing: 0) {
            if let v = m.updateVersion {
                HStack {
                    if m.updating {
                        ProgressView().controlSize(.small)
                        Text(L("Обновляю до версии \(v). Приложение перезапустится само, это около минуты.",
                               "Updating to version \(v). The app will restart by itself in about a minute."))
                            .fontWeight(.medium).lineLimit(2)
                        Spacer()
                    } else {
                        Image(systemName: "arrow.down.circle.fill").foregroundColor(.accentColor)
                        Text(L("Вышла новая версия \(v). Обновите приложение.", "Version \(v) is out. Please update the app."))
                            .fontWeight(.medium).lineLimit(2)
                        Spacer()
                        Button(L("Обновить", "Update")) { m.startUpdate() }
                    }
                }
                .padding(8)
                .background(Color.accentColor.opacity(0.14))
            }
            if let msg = m.message {
                HStack {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundColor(.orange)
                    Text(msg).lineLimit(2)
                    Spacer()
                    Button(L("Закрыть", "Close")) { m.message = nil }.buttonStyle(.borderless)
                }
                .padding(8)
                .background(Color.orange.opacity(0.12))
            }
            content
            Divider()
            statusBar
        }
        .overlay(dropOverlay)
        .onDrop(of: [UTType.fileURL], isTargeted: $dropTarget) { providers in
            m.handleDrop(providers)
        }
    }

    @ViewBuilder var dropOverlay: some View {
        if dropTarget {
            RoundedRectangle(cornerRadius: 10)
                .strokeBorder(Color.accentColor, style: StrokeStyle(lineWidth: 3, dash: [8, 5]))
                .background(Color.accentColor.opacity(0.08))
                .overlay(Text(m.dropGoesByCable
                              ? L("Отпустите, чтобы отправить на iPhone", "Drop to send to the iPhone")
                              : L("Отпустите, чтобы отправить по AirDrop", "Drop to send with AirDrop"))
                            .font(.title3).padding(10)
                            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 8)))
                .padding(6)
                .allowsHitTesting(false)
        }
    }

    var airDropHelp: some View {
        VStack(spacing: 6) {
            Divider().frame(maxWidth: 360).padding(.vertical, 6)
            Text(L("Нет кабеля? Отправьте файлы по AirDrop", "No cable? Send files with AirDrop")).font(.headline)
            Text(L("Перетащите файлы в это окно или нажмите кнопку. На iPhone они появятся в «Файлы» -> «Загрузки» (фото и видео - в «Фото»).",
                   "Drag files into this window or click the button. On the iPhone they appear in Files -> Downloads (photos and videos go to Photos)."))
                .font(.callout).foregroundColor(.secondary).multilineTextAlignment(.center).frame(maxWidth: 440)
            Button { m.chooseAndAirDrop() } label: { Label(L("Отправить по AirDrop...", "Send with AirDrop..."), systemImage: "dot.radiowaves.left.and.right") }
                .padding(.top, 2)
        }
        .padding(.bottom, 24)
    }

    @ViewBuilder var content: some View {
        switch m.state {
        case .none:
            VStack(spacing: 0) {
                EmptyState(icon: "cable.connector",
                           title: L("Подключите iPhone кабелем", "Connect your iPhone with a cable"),
                           text: L("Разблокируйте iPhone. Если появится вопрос «Доверять этому компьютеру?», нажмите «Доверять». Без кабеля работает, если в Finder у iPhone включено «Показывать этот iPhone при подключении к Wi-Fi».",
                                   "Unlock the iPhone. If asked “Trust This Computer?”, tap Trust. Works without a cable if “Show this iPhone when on Wi-Fi” is on for it in Finder."))
                airDropHelp
            }
        case .connecting:
            VStack(spacing: 10) {
                ProgressView()
                Text(L("Подключаюсь к iPhone...", "Connecting to the iPhone...")).foregroundColor(.secondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        case .notPaired:
            EmptyState(icon: "hand.tap",
                       title: L("Нажмите «Доверять» на iPhone", "Tap Trust on the iPhone"),
                       text: L("Разблокируйте iPhone: на экране появится вопрос «Доверять этому компьютеру?». Нажмите «Доверять» и введите код iPhone. Если вопроса нет, откройте Finder и выберите iPhone слева или переподключите кабель.",
                               "Unlock the iPhone: it will ask “Trust This Computer?”. Tap Trust and enter the passcode. If there is no question, open Finder and select the iPhone in the sidebar, or reconnect the cable."),
                       button: L("Проверить снова", "Check again")) { m.reload() }
        case .locked:
            EmptyState(icon: "lock.iphone",
                       title: L("Разблокируйте iPhone", "Unlock the iPhone"),
                       text: L("После разблокировки список обновится сам.", "The list will refresh after unlocking."),
                       button: L("Проверить снова", "Check again")) { m.reload() }
        case .failed(let t):
            EmptyState(icon: "exclamationmark.triangle",
                       title: L("Не удалось подключиться к iPhone", "Could not connect to the iPhone"),
                       text: t,
                       button: L("Повторить", "Retry")) { m.reload() }
        case .ready:
            if m.apps.isEmpty && !m.appsLoading {
                EmptyState(icon: "folder.badge.questionmark",
                           title: L("Нет папок для обмена файлами", "No folders for file sharing"),
                           text: L("Установите на iPhone приложение со своей папкой в «Файлах», например Documents (Readdle), VLC, Pages или Numbers, и нажмите «Обновить».",
                                   "Install an app with its own folder in Files, for example Documents (Readdle), VLC, Pages or Numbers, then click Refresh."),
                           button: L("Обновить", "Refresh")) { m.reload() }
            } else if m.appID != nil {
                browser
            } else {
                Spacer()
            }
        }
    }

    var browser: some View {
        VStack(spacing: 0) {
            toolbar
                .padding(.horizontal, 10)
                .padding(.vertical, 7)
            Divider()
            ZStack {
                FileTable()
                if m.items.isEmpty && !m.listing {
                    VStack(spacing: 8) {
                        Image(systemName: "tray.and.arrow.down").font(.system(size: 34)).foregroundColor(.secondary)
                        Text(L("Папка пуста. Перетащите сюда файлы с Mac.", "The folder is empty. Drag files from your Mac here."))
                            .foregroundColor(.secondary)
                    }
                    .allowsHitTesting(false)
                }
                if m.listing && m.items.isEmpty {
                    ProgressView()
                }
            }
            hint
        }
    }

    var toolbar: some View {
        HStack(spacing: 6) {
            Button { m.goUp() } label: { Image(systemName: "chevron.left") }
                .disabled(m.path == "/" || m.busy)
                .help(L("Назад", "Back"))
            breadcrumb
            Spacer()
            Button { m.newFolder() } label: { Image(systemName: "folder.badge.plus") }
                .disabled(m.busy).help(L("Новая папка", "New folder"))
            Button { m.chooseAndUpload() } label: { Label(L("Добавить", "Add"), systemImage: "square.and.arrow.down.on.square") }
                .disabled(m.busy).help(L("Отправить файлы с Mac на iPhone", "Send files from Mac to iPhone"))
            Button { m.chooseAndAirDrop() } label: { Image(systemName: "dot.radiowaves.left.and.right") }
                .help(L("Отправить по AirDrop", "Send with AirDrop"))
                .accessibilityLabel("AirDrop")
            Button { m.download(m.selection) } label: { Label(L("На Mac", "To Mac"), systemImage: "square.and.arrow.up.on.square") }
                .disabled(m.busy || m.selection.isEmpty).help(L("Сохранить выбранное на Mac", "Save the selection to your Mac"))
            Button { m.delete(m.selection) } label: { Image(systemName: "trash") }
                .disabled(m.busy || m.selection.isEmpty).help(L("Удалить с iPhone", "Delete from the iPhone"))
            Button { m.reload() } label: { Image(systemName: "arrow.clockwise") }
                .disabled(m.busy).help(L("Обновить", "Refresh"))
        }
    }

    var breadcrumb: some View {
        let parts = m.path.split(separator: "/").map(String.init)
        return ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 2) {
                Button(m.app?.name ?? "") { m.go(to: "/") }
                    .buttonStyle(.borderless).font(.headline)
                ForEach(Array(parts.enumerated()), id: \.offset) { i, p in
                    Image(systemName: "chevron.right").font(.caption).foregroundColor(.secondary)
                    Button(p) { m.go(to: "/" + parts[0...i].joined(separator: "/")) }
                        .buttonStyle(.borderless)
                }
            }
        }
    }

    @ViewBuilder var hint: some View {
        if let a = m.app {
            Divider()
            HStack(spacing: 6) {
                Image(systemName: a.filesApp ? "info.circle" : "eye.slash").foregroundColor(.secondary)
                Text(a.filesApp
                     ? L("На iPhone: «Файлы» -> «На iPhone» -> «\(a.name)»", "On the iPhone: Files -> On My iPhone -> \(a.name)")
                     : L("Эта папка не видна в «Файлах»: файлы откроются в приложении «\(a.name)»", "This folder is not shown in Files: open the files in \(a.name)"))
                    .font(.caption).foregroundColor(.secondary).lineLimit(1)
                Spacer()
            }
            .padding(.horizontal, 10).padding(.vertical, 5)
        }
    }

    var statusBar: some View {
        HStack(spacing: 10) {
            if m.busy {
                ProgressView(value: m.progress).frame(width: 160)
                Text(m.progressText).font(.caption).lineLimit(1).truncationMode(.middle)
                Spacer()
                Button(L("Отмена", "Cancel")) { m.cancel() }.controlSize(.small)
            } else {
                Text(statusLine).font(.caption).foregroundColor(.secondary)
                Spacer()
            }
        }
        .padding(.horizontal, 10)
        .frame(height: 30)
    }

    var statusLine: String {
        guard m.state == .ready, m.appID != nil else { return "" }
        let n = m.items.count
        var s = L("Объектов: \(n)", "\(n) items")
        if !m.selection.isEmpty { s += L(", выбрано: \(m.selection.count)", ", \(m.selection.count) selected") }
        return s
    }
}

struct FileTable: View {
    @EnvironmentObject var m: AppModel
    static var iconCache: [String: NSImage] = [:]

    static func icon(_ it: FileItem) -> NSImage {
        let ext = it.isDir ? "/dir" : (it.name as NSString).pathExtension.lowercased()
        if let img = iconCache[ext] { return img }
        let type: UTType = it.isDir ? .folder : (UTType(filenameExtension: ext) ?? .data)
        let img = NSWorkspace.shared.icon(for: type)
        iconCache[ext] = img
        return img
    }

    static var formatters: [Bool: DateFormatter] = [:]
    static var dateFormatter: DateFormatter {
        if let f = formatters[Lang.isRu] { return f }
        let f = DateFormatter()
        f.locale = Locale(identifier: Lang.isRu ? "ru_RU" : "en_US")
        f.dateStyle = .medium
        f.timeStyle = .short
        formatters[Lang.isRu] = f
        return f
    }

    var body: some View {
        Table(m.items, selection: $m.selection) {
            TableColumn(L("Имя", "Name")) { it in
                HStack(spacing: 6) {
                    Image(nsImage: FileTable.icon(it)).resizable().frame(width: 16, height: 16)
                    Text(it.name).lineLimit(1).truncationMode(.middle)
                }
            }
            TableColumn(L("Размер", "Size")) { it in
                Text(it.isDir ? "-" : bytes(it.size)).foregroundColor(.secondary)
            }
            .width(min: 70, ideal: 90, max: 130)
            TableColumn(L("Изменён", "Modified")) { it in
                Text(it.mtime.map { FileTable.dateFormatter.string(from: $0) } ?? "").foregroundColor(.secondary)
            }
            .width(min: 110, ideal: 150, max: 200)
        }
        .contextMenu(forSelectionType: String.self) { ids in
            if !ids.isEmpty {
                Button(L("Открыть", "Open")) { m.open(ids) }
                Button(L("Сохранить на Mac...", "Save to Mac...")) { m.download(ids) }
                if ids.count == 1 {
                    Button(L("Переименовать...", "Rename...")) { m.rename(ids) }
                }
                Divider()
                Button(L("Удалить с iPhone", "Delete from iPhone")) { m.delete(ids) }
            } else {
                Button(L("Новая папка", "New Folder")) { m.newFolder() }
                Button(L("Добавить файлы с Mac...", "Add files from Mac...")) { m.chooseAndUpload() }
            }
        } primaryAction: { ids in
            m.open(ids)
        }
        .onDeleteCommand { m.delete(m.selection) }
        .disabled(m.busy)
    }
}

struct EmptyState: View {
    let icon: String
    let title: String
    let text: String
    var button: String? = nil
    var action: (() -> Void)? = nil

    var body: some View {
        VStack(spacing: 12) {
            Image(systemName: icon).font(.system(size: 44)).foregroundColor(.secondary)
            Text(title).font(.title2).multilineTextAlignment(.center)
            Text(text).foregroundColor(.secondary).multilineTextAlignment(.center).frame(maxWidth: 440)
            if let b = button, let a = action {
                Button(b, action: a).padding(.top, 4)
            }
        }
        .padding(30)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

// MARK: - Строка меню

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate, NSWindowDelegate {
    var statusItem: NSStatusItem!
    var window: NSWindow?
    let model = AppModel()

    func applicationDidFinishLaunching(_ notification: Notification) {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        updateIcon()
        let menu = NSMenu()
        menu.delegate = self
        statusItem.menu = menu

        model.onNewDevice = { [weak self] in
            guard let self = self else { return }
            if UserDefaults.standard.object(forKey: "openOnConnect") as? Bool ?? true { self.showWindow() }
        }
        model.onDevicesChanged = { [weak self] in self?.updateIcon() }
        model.onUpdateFound = { [weak self] v in self?.announceUpdate(v) }
        model.start()

        // первый запуск: показать окно, чтобы было понятно, что делать
        if !UserDefaults.standard.bool(forKey: "launchedBefore") {
            UserDefaults.standard.set(true, forKey: "launchedBefore")
            showWindow()
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        model.stop()
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        showWindow()
        return true
    }

    func updateIcon() {
        let connected = model.device != nil
        let symbol = model.updateVersion != nil ? "iphone.badge.exclamationmark" : (connected ? "iphone" : "iphone.slash")
        let img = NSImage(systemSymbolName: symbol,
                          accessibilityDescription: appTitle())
            ?? NSImage(systemSymbolName: "iphone", accessibilityDescription: appTitle())
        img?.isTemplate = true
        statusItem.button?.image = img
        statusItem.button?.toolTip = appTitle()
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        if model.devices.isEmpty {
            menu.addItem(disabled(L("iPhone не подключён", "No iPhone connected")))
        } else {
            for d in model.devices {
                var s = d.name
                if d.error == "not_paired" { s += L(" - нажмите «Доверять»", " - tap Trust") }
                else if d.error == "locked" { s += L(" - разблокируйте", " - unlock it") }
                else if !d.ios.isEmpty { s += " (iOS \(d.ios))" }
                menu.addItem(disabled(s))
            }
        }
        if let v = model.updateVersion {
            let up = model.updating
                ? disabled(L("Обновляю до версии \(v)...", "Updating to \(v)..."))
                : item(L("Доступно обновление \(v) - обновить", "Update \(v) available - update now"), #selector(updateNow))
            up.attributedTitle = NSAttributedString(string: up.title, attributes: [.font: NSFont.boldSystemFont(ofSize: 13)])
            menu.addItem(up)
            menu.addItem(.separator())
        }
        menu.addItem(item(L("Открыть окно с файлами", "Open files window"), #selector(openWindow), key: "o"))
        menu.addItem(item(L("Отправить по AirDrop...", "Send with AirDrop..."), #selector(sendAirDrop)))
        menu.addItem(.separator())

        let onConnect = item(L("Открывать окно при подключении iPhone", "Open the window when an iPhone is connected"), #selector(toggleOpenOnConnect))
        onConnect.state = (UserDefaults.standard.object(forKey: "openOnConnect") as? Bool ?? true) ? .on : .off
        menu.addItem(onConnect)
        let login = item(L("Запускать при входе в Mac", "Launch at login"), #selector(toggleLogin))
        login.state = SMAppService.mainApp.status == .enabled ? .on : .off
        menu.addItem(login)

        let langItem = NSMenuItem(title: L("Язык / Language", "Language / Язык"), action: nil, keyEquivalent: "")
        let sub = NSMenu()
        for (code, title) in [("auto", L("Как в системе", "System")), ("ru", "Русский"), ("en", "English")] {
            let i = item(title, #selector(setLang(_:)))
            i.representedObject = code
            i.state = Lang.setting == code ? .on : .off
            sub.addItem(i)
        }
        langItem.submenu = sub
        menu.addItem(langItem)
        menu.addItem(.separator())

        menu.addItem(item(L("Реклама: Агентство Добрых Дел - dobroe.agency", "Ad: Dobroe Agency - marketing, dobroe.agency"), #selector(openAgency)))
        menu.addItem(item(L("Поддержать автора на Boosty", "Support the author on Boosty"), #selector(openBoosty)))
        menu.addItem(item(L("Разработано produmano.kg", "Made by produmano.kg"), #selector(openDev)))
        menu.addItem(item(L("Исходный код на GitHub", "Source code on GitHub"), #selector(openRepo)))
        menu.addItem(item(L("Проверить обновления...", "Check for Updates...") + "  (\(Updater.current))", #selector(checkUpdatesManually)))
        menu.addItem(.separator())
        menu.addItem(item(L("Выйти", "Quit"), #selector(quit), key: "q"))
    }

    func item(_ title: String, _ sel: Selector, key: String = "") -> NSMenuItem {
        let i = NSMenuItem(title: title, action: sel, keyEquivalent: key)
        i.target = self
        return i
    }

    func disabled(_ title: String) -> NSMenuItem {
        let i = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        i.isEnabled = false
        return i
    }

    @objc func openWindow() { showWindow() }
    @objc func updateNow() { model.startUpdate() }

    @objc func checkUpdatesManually() {
        Task { @MainActor in
            let r = await model.checkForUpdates(manual: true)
            if model.updateVersion != nil { return }   // окно об обновлении уже показано
            let a = NSAlert()
            if r == nil {
                a.messageText = L("Не удалось проверить обновления", "Could not check for updates")
                a.informativeText = L("Проверьте интернет и попробуйте позже.", "Check your internet connection and try again later.")
            } else {
                a.messageText = L("У вас последняя версия", "You have the latest version")
                a.informativeText = L("Файлы на iPhone \(Updater.current)", "iPhone Files \(Updater.current)")
            }
            NSApp.activate(ignoringOtherApps: true)
            a.runModal()
        }
    }

    /// Обязательно сообщаем об обновлении: окно один раз на каждую новую версию (и при ручной проверке)
    func announceUpdate(_ v: String) {
        updateIcon()
        if model.updating || model.recentlyTried(v) { return }
        let a = NSAlert()
        a.messageText = L("Вышло обновление «Файлы на iPhone» \(v)", "iPhone Files \(v) is available")
        a.informativeText = L("У вас версия \(Updater.current). Обновите приложение, чтобы получить исправления и новые функции. Всё сделается само за один раз: скачается, установится и перезапустится примерно за минуту. Файлы на iPhone не затрагиваются.",
                              "You have version \(Updater.current). Please update the app to get fixes and new features. Everything happens in one go: download, install and restart in about a minute. Files on the iPhone are not touched.")
        a.addButton(withTitle: L("Обновить сейчас", "Update now"))
        a.addButton(withTitle: L("Позже", "Later"))
        NSApp.activate(ignoringOtherApps: true)
        if a.runModal() == .alertFirstButtonReturn {
            model.startUpdate()
            showWindow()
        }
    }
    @objc func sendAirDrop() { model.chooseAndAirDrop() }

    func showWindow() {
        if window == nil {
            let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 560),
                             styleMask: [.titled, .closable, .miniaturizable, .resizable],
                             backing: .buffered, defer: false)
            w.contentView = NSHostingView(rootView: MainView().environmentObject(model))
            w.isReleasedWhenClosed = false
            w.delegate = self
            w.center()
            w.setFrameAutosaveName("MainWindow")
            window = w
        }
        window?.title = appTitle()
        NSApp.setActivationPolicy(.regular)
        window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    func windowWillClose(_ notification: Notification) {
        // без окна снова живём только в строке меню
        DispatchQueue.main.async { NSApp.setActivationPolicy(.accessory) }
    }

    @objc func toggleOpenOnConnect() {
        let cur = UserDefaults.standard.object(forKey: "openOnConnect") as? Bool ?? true
        UserDefaults.standard.set(!cur, forKey: "openOnConnect")
    }

    @objc func toggleLogin() {
        do {
            if SMAppService.mainApp.status == .enabled {
                try SMAppService.mainApp.unregister()
            } else {
                try SMAppService.mainApp.register()
            }
        } catch {
            let a = NSAlert()
            a.messageText = L("Не удалось изменить автозапуск", "Could not change launch at login")
            a.informativeText = error.localizedDescription
            a.runModal()
        }
    }

    @objc func setLang(_ sender: NSMenuItem) {
        Lang.setting = sender.representedObject as? String ?? "auto"
        model.langTick += 1
        window?.title = appTitle()
        updateIcon()
    }

    @objc func openAgency() { NSWorkspace.shared.open(URL(string: kAgencyURL)!) }
    @objc func openBoosty() { NSWorkspace.shared.open(URL(string: kBoostyURL)!) }
    @objc func openDev() { NSWorkspace.shared.open(URL(string: kDevURL)!) }
    @objc func openRepo() { NSWorkspace.shared.open(URL(string: kRepoURL)!) }
    @objc func quit() { NSApp.terminate(nil) }
}

// MARK: - Запуск

@main
enum IPhoneFilesApp {
    @MainActor static var delegate: AppDelegate?

    @MainActor static func main() {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        let d = AppDelegate()
        delegate = d
        app.delegate = d
        // главное меню нужно для ⌘C/⌘V в полях ввода и ⌘W/⌘Q
        let mainMenu = NSMenu()
        let appItem = NSMenuItem()
        mainMenu.addItem(appItem)
        let appMenu = NSMenu()
        appMenu.addItem(NSMenuItem(title: L("Скрыть", "Hide"), action: #selector(NSApplication.hide(_:)), keyEquivalent: "h"))
        appMenu.addItem(NSMenuItem(title: L("Выйти", "Quit"), action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))
        appItem.submenu = appMenu
        let editItem = NSMenuItem()
        mainMenu.addItem(editItem)
        let edit = NSMenu(title: L("Правка", "Edit"))
        edit.addItem(NSMenuItem(title: L("Вырезать", "Cut"), action: #selector(NSText.cut(_:)), keyEquivalent: "x"))
        edit.addItem(NSMenuItem(title: L("Копировать", "Copy"), action: #selector(NSText.copy(_:)), keyEquivalent: "c"))
        edit.addItem(NSMenuItem(title: L("Вставить", "Paste"), action: #selector(NSText.paste(_:)), keyEquivalent: "v"))
        edit.addItem(NSMenuItem(title: L("Выбрать все", "Select All"), action: #selector(NSText.selectAll(_:)), keyEquivalent: "a"))
        editItem.submenu = edit
        let winItem = NSMenuItem()
        mainMenu.addItem(winItem)
        let win = NSMenu(title: L("Окно", "Window"))
        win.addItem(NSMenuItem(title: L("Закрыть", "Close"), action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w"))
        winItem.submenu = win
        app.mainMenu = mainMenu
        app.run()
    }
}
