import SwiftUI
import Carbon
import IOKit
import ServiceManagement

// ================== НАСТРОЙКИ / SETTINGS ==================
// m1ddc необязателен: если установлен — используется он, иначе встроенный DDC.
let m1ddcCandidates = ["/opt/homebrew/bin/m1ddc", "/usr/local/bin/m1ddc"]
// Если мониторов несколько (только для m1ddc): ["display", "2"]
let displayArgs: [String] = []
// Глобальный хоткей: ⌃⌥⌘M — следующий вход
let hotKeyCode: UInt32 = UInt32(kVK_ANSI_M)
let hotKeyModifiers: UInt32 = UInt32(controlKey | optionKey | cmdKey)
let hotKeyLabel = "⌃⌥⌘M"
// Набор входов, если монитор не отдал свой список
let fallbackInputs = [0x0F, 0x11, 0x12]
// ==========================================================

// MARK: - Локализация (RU / EN)

var appLang = "en"

func resolveLanguage(_ setting: String) -> String {
    if setting == "ru" || setting == "en" { return setting }
    let pref = Locale.preferredLanguages.first ?? "en"
    return pref.hasPrefix("ru") ? "ru" : "en"
}

func L(_ ru: String, _ en: String) -> String { appLang == "ru" ? ru : en }

// MARK: - Названия и иконки

func portLabel(_ c: Int) -> String {
    let hex = String(format: "0x%02X", c)
    switch c {
    case 0x01: return "VGA · \(hex)"
    case 0x03: return "DVI · \(hex)"
    case 0x0F: return "DisplayPort 1 · \(hex)"
    case 0x10: return "DisplayPort 2 · \(hex)"
    case 0x11: return "HDMI 1 · \(hex)"
    case 0x12: return "HDMI 2 · \(hex)"
    case 0x1B: return "USB-C · \(hex)"
    default:   return L("Вход", "Input") + " · \(hex)"
    }
}

func shortPortName(_ c: Int) -> String {
    switch c {
    case 0x0F: return "DP 1"
    case 0x10: return "DP 2"
    case 0x11: return "HDMI 1"
    case 0x12: return "HDMI 2"
    case 0x1B: return "USB-C"
    default:   return L("Вход", "Input") + String(format: " %02X", c)
    }
}

func iconChoices() -> [(String, String)] {
    [
        ("laptopcomputer", L("Ноутбук", "Laptop")),
        ("desktopcomputer", L("Компьютер", "Desktop")),
        ("macmini", "Mac mini"),
        ("pc", L("ПК", "PC")),
        ("gamecontroller", L("Консоль", "Console")),
        ("tv", L("ТВ-приставка", "TV box")),
        ("display", L("Монитор", "Display")),
    ]
}

// MARK: - m1ddc (необязательно)

let m1ddcPath: String? = m1ddcCandidates.first { FileManager.default.isExecutableFile(atPath: $0) }

func runM1DDC(_ args: [String]) -> (ok: Bool, output: String) {
    guard let path = m1ddcPath else { return (false, "m1ddc not found") }
    let p = Process()
    p.executableURL = URL(fileURLWithPath: path)
    p.arguments = displayArgs + args
    let pipe = Pipe()
    p.standardOutput = pipe
    p.standardError = pipe
    do { try p.run() } catch { return (false, error.localizedDescription) }
    let data = pipe.fileHandleForReading.readDataToEndOfFile()
    p.waitUntilExit()
    return (p.terminationStatus == 0, String(decoding: data, as: UTF8.self))
}

// MARK: - Встроенный DDC через IOAVService (Apple Silicon)

private typealias AVCreateFn = @convention(c) (UnsafeMutableRawPointer?, io_service_t) -> UnsafeMutableRawPointer?
private typealias AVI2CFn = @convention(c) (UnsafeMutableRawPointer, UInt32, UInt32, UnsafeMutableRawPointer, UInt32) -> IOReturn

private let ioKitHandle = dlopen("/System/Library/Frameworks/IOKit.framework/IOKit", RTLD_NOW)

private func ioSym<T>(_ name: String, _ type: T.Type) -> T? {
    guard let h = ioKitHandle, let p = dlsym(h, name) else { return nil }
    return unsafeBitCast(p, to: type)
}

private func externalAVService() -> UnsafeMutableRawPointer? {
    guard let create = ioSym("IOAVServiceCreateWithService", AVCreateFn.self) else { return nil }
    var iter = io_iterator_t()
    let root = IORegistryGetRootEntry(kIOMainPortDefault)
    defer { IOObjectRelease(root) }
    guard IORegistryEntryCreateIterator(root, kIOServicePlane,
                                        IOOptionBits(kIORegistryIterateRecursively), &iter) == KERN_SUCCESS
    else { return nil }
    defer { IOObjectRelease(iter) }

    var entry = IOIteratorNext(iter)
    while entry != 0 {
        var name = [CChar](repeating: 0, count: 128)
        if IORegistryEntryGetName(entry, &name) == KERN_SUCCESS,
           String(cString: name) == "DCPAVServiceProxy" {
            let loc = IORegistryEntryCreateCFProperty(entry, "Location" as CFString,
                                                      kCFAllocatorDefault, 0)?.takeRetainedValue() as? String
            if loc == "External", let svc = create(nil, entry) {
                IOObjectRelease(entry)
                return svc
            }
        }
        IOObjectRelease(entry)
        entry = IOIteratorNext(iter)
    }
    return nil
}

/// Все обращения к DDC идут через одну последовательную очередь.
final class DDC {
    static let shared = DDC()
    let queue = DispatchQueue(label: "monitorswitch.ddc")

    private var svc: UnsafeMutableRawPointer?
    private let writeFn = ioSym("IOAVServiceWriteI2C", AVI2CFn.self)
    private let readFn = ioSym("IOAVServiceReadI2C", AVI2CFn.self)

    private func service() -> UnsafeMutableRawPointer? {
        if svc == nil { svc = externalAVService() }
        return svc
    }

    private func send(_ payload: [UInt8]) -> Bool {
        guard let s = service(), let write = writeFn else { return false }
        var packet: [UInt8] = [0x80 | UInt8(payload.count)] + payload
        var chk: UInt8 = 0x6E ^ 0x51
        for b in packet { chk ^= b }
        packet.append(chk)
        return packet.withUnsafeMutableBytes {
            write(s, 0x37, 0x51, $0.baseAddress!, UInt32($0.count))
        } == 0
    }

    private func receive(_ count: Int) -> [UInt8]? {
        guard let s = service(), let read = readFn else { return nil }
        var reply = [UInt8](repeating: 0, count: count)
        let r = reply.withUnsafeMutableBytes {
            read(s, 0x37, 0x51, $0.baseAddress!, UInt32($0.count))
        }
        return r == 0 ? reply : nil
    }

    func getVCP(_ code: UInt8) -> Int? {
        for _ in 0..<4 {
            guard send([0x01, code]) else { usleep(30_000); continue }
            usleep(50_000)
            guard let reply = receive(12) else { continue }
            for s in 0...2 where reply[s + 2] == 0x02 && reply[s + 4] == code {
                guard reply[s + 3] == 0 else { return nil }
                return (Int(reply[s + 8]) << 8) | Int(reply[s + 9])
            }
        }
        return nil
    }

    func setVCP(_ code: UInt8, _ value: Int) -> Bool {
        for _ in 0..<3 {
            if send([0x03, code, UInt8((value >> 8) & 0xFF), UInt8(value & 0xFF)]) { return true }
            usleep(30_000)
        }
        return false
    }

    private func capsChunk(_ offset: Int) -> [UInt8]? {
        for _ in 0..<5 {
            guard send([0xF3, UInt8((offset >> 8) & 0xFF), UInt8(offset & 0xFF)]) else { usleep(30_000); continue }
            usleep(60_000)
            guard let reply = receive(40) else { continue }
            for s in 0...2 where reply[s + 2] == 0xE3 {
                let len = Int(reply[s + 1] & 0x7F)
                guard len >= 3, s + 2 + len <= reply.count else { continue }
                let echoed = (Int(reply[s + 3]) << 8) | Int(reply[s + 4])
                guard echoed == offset else { continue }
                return Array(reply[(s + 5)..<(s + 2 + len)])
            }
        }
        return nil
    }

    func capabilities() -> String? {
        var result = [UInt8]()
        var offset = 0
        for _ in 0..<300 {
            guard let chunk = capsChunk(offset), !chunk.isEmpty else { break }
            result += chunk
            offset += chunk.count
            if result.count > 8192 { break }
        }
        result.removeAll { $0 == 0 }
        return result.isEmpty ? nil : String(decoding: result, as: UTF8.self)
    }
}

// Высокоуровневые операции: m1ddc, если установлен, иначе встроенный DDC
func currentInputCode() -> Int? {
    if m1ddcPath != nil {
        let r = runM1DDC(["get", "input"])
        if r.ok, let v = Int(r.output.trimmingCharacters(in: .whitespacesAndNewlines)) { return v }
    }
    return DDC.shared.getVCP(0x60).map { $0 & 0xFF }
}

func setInput(_ code: Int) -> Bool {
    if m1ddcPath != nil, runM1DDC(["set", "input", String(code)]).ok { return true }
    return DDC.shared.setVCP(0x60, code)
}

/// Достаёт значения VCP 0x60 (входы) из capabilities-строки: ...vcp(... 60(0F 11 12) ...)...
func parseInputCodes(_ caps: String) -> [Int]? {
    guard let vcp = caps.range(of: "vcp(") else { return nil }
    let chars = Array(caps[vcp.upperBound...])
    var depth = 0
    var token = ""
    var i = 0
    while i < chars.count {
        let c = chars[i]
        if c == "(" {
            let t = token.uppercased()
            if depth == 0 && t.count % 2 == 0 && t.hasSuffix("60") {
                var inner = ""
                var j = i + 1
                while j < chars.count && chars[j] != ")" { inner.append(chars[j]); j += 1 }
                var parts = inner.split(separator: " ").map(String.init)
                if parts.count == 1, let one = parts.first, one.count > 2 {
                    parts = stride(from: 0, to: one.count - 1, by: 2).map {
                        let a = one.index(one.startIndex, offsetBy: $0)
                        return String(one[a..<one.index(a, offsetBy: 2)])
                    }
                }
                var seen = Set<Int>()
                let codes = parts.compactMap { Int($0, radix: 16) }.filter { seen.insert($0).inserted }
                return codes.isEmpty ? nil : codes
            }
            depth += 1
            token = ""
        } else if c == ")" {
            if depth == 0 { break }
            depth -= 1
            token = ""
        } else if c == " " {
            token = ""
        } else {
            token.append(c)
        }
        i += 1
    }
    return nil
}

// MARK: - Глобальный хоткей (Carbon)

final class HotKey {
    static var action: (() -> Void)?
    private var ref: EventHotKeyRef?

    init(keyCode: UInt32, modifiers: UInt32) {
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard),
                                 eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { _, _, _ in
            DispatchQueue.main.async { HotKey.action?() }
            return noErr
        }, 1, &spec, nil, nil)
        let id = EventHotKeyID(signature: OSType(0x4D4F4E49), id: 1)
        RegisterEventHotKey(keyCode, modifiers, id, GetApplicationEventTarget(), 0, &ref)
    }
}

// MARK: - Модель

struct Port: Codable, Identifiable, Equatable {
    var code: Int
    var name: String
    var icon: String
    var visible: Bool
    var id: Int { code }
}

struct DetectResult {
    let fromMonitor: Bool
    let count: Int
    let foundCurrent: Bool
}

final class MonitorModel: ObservableObject {
    @Published var ports: [Port] = [] { didSet { save() } }
    @Published var current: Int? = nil
    @Published var busy = false
    @Published var detecting = false
    @Published var detectResult: DetectResult? = nil
    @Published var error: String? = nil
    @Published var launchAtLogin = SMAppService.mainApp.status == .enabled
    @Published var language: String {
        didSet {
            UserDefaults.standard.set(language, forKey: "language")
            appLang = resolveLanguage(language)
        }
    }

    private var hotKey: HotKey?
    private let storeKey = "ports.v1"

    var visiblePorts: [Port] { ports.filter(\.visible) }
    var currentPort: Port? { ports.first { $0.code == current } }

    init() {
        let lang = UserDefaults.standard.string(forKey: "language") ?? "system"
        language = lang
        appLang = resolveLanguage(lang)

        if let d = UserDefaults.standard.data(forKey: storeKey),
           let p = try? JSONDecoder().decode([Port].self, from: d) {
            ports = p
        }
        hotKey = HotKey(keyCode: hotKeyCode, modifiers: hotKeyModifiers)
        HotKey.action = { [weak self] in self?.switchToNext() }

        if ports.isEmpty {
            detect(openSetup: true)   // первый запуск
        } else {
            refresh()
        }
    }

    private func save() {
        if let d = try? JSONEncoder().encode(ports) {
            UserDefaults.standard.set(d, forKey: storeKey)
        }
    }

    private func defaultPort(_ code: Int, isMac: Bool) -> Port {
        Port(code: code,
             name: isMac ? "Mac" : shortPortName(code),
             icon: isMac ? "laptopcomputer" : "display",
             visible: true)
    }

    /// Читает у монитора список входов и обновляет настройки (подписи сохраняются).
    func detect(openSetup: Bool = false) {
        detecting = true
        if openSetup {
            DispatchQueue.main.async { SetupWindow.show(model: self) }
        }
        DDC.shared.queue.async {
            let codes = DDC.shared.capabilities().flatMap(parseInputCodes)
            let cur = currentInputCode()
            DispatchQueue.main.async {
                self.detecting = false
                if let cur { self.current = cur }
                var list = codes ?? fallbackInputs
                if let c = cur, !list.contains(c) { list.append(c) }
                self.detectResult = DetectResult(fromMonitor: codes != nil, count: list.count,
                                                 foundCurrent: cur != nil)
                let existing = Dictionary(uniqueKeysWithValues: self.ports.map { ($0.code, $0) })
                self.ports = list.map { existing[$0] ?? self.defaultPort($0, isMac: $0 == cur) }
            }
        }
    }

    func refresh() {
        DDC.shared.queue.async {
            let cur = currentInputCode()
            DispatchQueue.main.async { if let cur { self.current = cur } }
        }
    }

    func switchTo(_ p: Port) {
        busy = true
        error = nil
        DDC.shared.queue.async {
            let ok = setInput(p.code)
            DispatchQueue.main.async {
                self.busy = false
                if ok { self.current = p.code }
                else { self.error = L("Монитор не ответил. Включён ли DDC/CI в меню монитора?",
                                      "The display didn't respond. Is DDC/CI enabled in the monitor menu?") }
            }
        }
    }

    func switchToNext() {
        let v = visiblePorts
        guard !v.isEmpty else { return }
        let idx = v.firstIndex { $0.code == current } ?? -1
        switchTo(v[(idx + 1) % v.count])
    }

    func setLaunchAtLogin(_ on: Bool) {
        do {
            if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
        } catch {
            self.error = L("Автозапуск: ", "Launch at login: ") + error.localizedDescription
        }
        launchAtLogin = SMAppService.mainApp.status == .enabled
    }
}

// MARK: - Окно настройки входов

final class SetupWindow {
    static var window: NSWindow?

    static func show(model: MonitorModel) {
        if window == nil {
            let host = NSHostingView(rootView: AnyView(SetupView().environmentObject(model)))
            let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 480, height: 440),
                             styleMask: [.titled, .closable],
                             backing: .buffered, defer: false)
            w.isReleasedWhenClosed = false
            w.contentView = host
            w.center()
            window = w
        }
        window?.title = "Monitor Switch"
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }

    static func close() { window?.close() }
}

struct LanguagePicker: View {
    @EnvironmentObject var model: MonitorModel
    var body: some View {
        Picker("", selection: $model.language) {
            Text(L("Авто", "Auto")).tag("system")
            Text("Русский").tag("ru")
            Text("English").tag("en")
        }
        .pickerStyle(.segmented)
        .labelsHidden()
    }
}

struct PortRow: View {
    @Binding var port: Port
    let isCurrent: Bool

    var body: some View {
        HStack(spacing: 12) {
            Menu {
                ForEach(iconChoices(), id: \.0) { icon, title in
                    Button { port.icon = icon } label: { Label(title, systemImage: icon) }
                }
            } label: {
                Image(systemName: port.icon)
            }
            .menuStyle(.borderlessButton)
            .frame(width: 48)
            .help(L("Иконка", "Icon"))

            VStack(alignment: .leading, spacing: 3) {
                TextField(L("Название", "Name"), text: $port.name)
                    .textFieldStyle(.roundedBorder)
                HStack(spacing: 6) {
                    Text(portLabel(port.code))
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundStyle(.secondary)
                    if isCurrent {
                        Text(L("СЕЙЧАС", "NOW"))
                            .font(.system(size: 9, weight: .bold))
                            .padding(.horizontal, 5).padding(.vertical, 1)
                            .background(Capsule().fill(Color.accentColor.opacity(0.25)))
                    }
                }
            }

            Toggle("", isOn: $port.visible)
                .toggleStyle(.switch)
                .labelsHidden()
                .controlSize(.small)
                .help(L("Показывать в меню", "Show in menu"))
        }
        .padding(10)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(isCurrent ? Color.accentColor.opacity(0.10) : Color.primary.opacity(0.05))
        )
        .opacity(port.visible ? 1 : 0.55)
    }
}

struct SetupView: View {
    @EnvironmentObject var model: MonitorModel

    private var note: String {
        guard let r = model.detectResult else { return "" }
        var s = r.fromMonitor
            ? L("Монитор сообщил входы: \(r.count).", "The display reported \(r.count) inputs.")
            : L("Монитор не отдал список входов — показан стандартный набор.",
                "The display didn't report its inputs — showing a standard set.")
        if r.foundCurrent {
            s += " " + L("Подсвечен вход, на котором сейчас этот Mac.",
                         "The highlighted input is the one this Mac is on.")
        }
        return s
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(L("Входы монитора", "Display inputs")).font(.system(size: 20, weight: .bold))
                    if model.detecting {
                        HStack(spacing: 6) {
                            ProgressView().controlSize(.small)
                            Text(L("Читаю данные монитора…", "Reading display info…")).foregroundStyle(.secondary)
                        }
                    } else {
                        Text(note).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                Spacer()
                LanguagePicker().frame(width: 190)
            }

            VStack(spacing: 8) {
                ForEach($model.ports) { $port in
                    PortRow(port: $port, isCurrent: model.current == port.code)
                }
            }

            Text(L("Подпишите порты, к которым что-то подключено, выберите иконки и выключите ненужные — в меню останутся только ваши устройства.",
                   "Name the ports that have something plugged in, pick icons and switch off the rest — only your devices will stay in the menu."))
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            HStack {
                Button(L("Найти входы заново", "Detect inputs again")) { model.detect() }
                    .disabled(model.detecting)
                Spacer()
                Button(L("Готово", "Done")) { SetupWindow.close() }
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 480)
    }
}

// MARK: - Панель в строке меню

struct PortCard: View {
    let port: Port
    let active: Bool
    let action: () -> Void
    @State private var hover = false

    var body: some View {
        Button(action: action) {
            VStack(spacing: 7) {
                Image(systemName: port.icon)
                    .font(.system(size: 28))
                    .foregroundStyle(active ? Color.accentColor : .primary)
                Text(port.name)
                    .font(.system(size: 13, weight: .semibold))
                    .lineLimit(1)
                Text(active ? L("активен", "active") : shortPortName(port.code))
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 13)
            .background(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(active ? Color.accentColor.opacity(0.18)
                                 : Color.primary.opacity(hover ? 0.10 : 0.05))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(active ? Color.accentColor.opacity(0.7) : .clear, lineWidth: 1.5)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hover = $0 }
        .animation(.easeOut(duration: 0.15), value: active)
    }
}

struct PanelView: View {
    @EnvironmentObject var model: MonitorModel

    var body: some View {
        let visible = model.visiblePorts
        let cols = Array(repeating: GridItem(.flexible(), spacing: 10),
                         count: min(max(visible.count, 1), 3))

        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Image(systemName: "display")
                Text(L("Монитор", "Display")).font(.system(size: 13, weight: .bold))
                Spacer()
                if model.busy || model.detecting { ProgressView().controlSize(.small) }
                Button { SetupWindow.show(model: model) } label: {
                    Image(systemName: "gearshape")
                }
                .buttonStyle(.borderless)
                .help(L("Настроить входы", "Set up inputs"))
            }

            if visible.isEmpty {
                Text(model.detecting ? L("Ищу входы…", "Looking for inputs…")
                                     : L("Нет входов — нажмите ⚙︎, чтобы настроить.",
                                         "No inputs — click ⚙︎ to set up."))
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, minHeight: 60)
            } else {
                LazyVGrid(columns: cols, spacing: 10) {
                    ForEach(visible) { p in
                        PortCard(port: p, active: model.current == p.code) { model.switchTo(p) }
                    }
                }
            }

            if let e = model.error {
                Text(e).font(.system(size: 11)).foregroundStyle(.red).lineLimit(3)
            }

            Divider()

            Toggle(L("Запускать при входе", "Launch at login"), isOn: Binding(
                get: { model.launchAtLogin },
                set: { model.setLaunchAtLogin($0) }
            ))
            .toggleStyle(.switch)
            .controlSize(.small)
            .font(.system(size: 12))

            LanguagePicker().controlSize(.small)

            HStack {
                Text("\(hotKeyLabel) — " + L("следующий вход", "next input"))
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                Spacer()
                Button(L("Выйти", "Quit")) { NSApp.terminate(nil) }
                    .buttonStyle(.borderless)
                    .font(.system(size: 11))
            }
        }
        .padding(14)
        .frame(width: 300)
        .onAppear { model.refresh() }
    }
}

@main
struct MonitorSwitchApp: App {
    @StateObject private var model = MonitorModel()

    var body: some Scene {
        MenuBarExtra {
            PanelView().environmentObject(model)
        } label: {
            Image(systemName: model.currentPort?.icon ?? "display")
        }
        .menuBarExtraStyle(.window)
    }
}
