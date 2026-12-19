import AppKit
import ServiceManagement
import Foundation
import Darwin

struct CommandResult {
    let status: Int32
    let output: String
}

enum Command {
    static func run(_ path: String, _ arguments: [String], timeout: TimeInterval = 8) -> CommandResult {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = arguments
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        process.standardInput = FileHandle.nullDevice
        let finished = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in finished.signal() }
        do { try process.run() }
        catch { return CommandResult(status: -1, output: error.localizedDescription) }
        if finished.wait(timeout: .now() + timeout) == .timedOut {
            process.terminate()
            if finished.wait(timeout: .now() + 1) == .timedOut {
                kill(process.processIdentifier, SIGKILL)
                _ = finished.wait(timeout: .now() + 2)
            }
            return CommandResult(status: -1, output: "Команда не ответила вовремя.")
        }
        return CommandResult(status: process.terminationStatus,
                             output: String(data: pipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? "")
    }
}

enum Power {
    static func parse(_ text: String) -> Bool? {
        let expression = try! NSRegularExpression(pattern: "(?m)^\\s*SleepDisabled[ \\t]+([01])[ \\t]*$")
        let range = NSRange(text.startIndex..., in: text)
        let matches = expression.matches(in: text, range: range)
        guard matches.count == 1, let value = Range(matches[0].range(at: 1), in: text) else { return nil }
        return text[value] == "1"
    }

    static func read() -> Bool? {
        let result = Command.run("/usr/bin/pmset", ["-g"])
        return result.status == 0 ? parse(result.output) : nil
    }

    static func set(_ enabled: Bool) -> CommandResult {
        // Ignore cached administrator credentials: switches must work via the installed narrow rule.
        Command.run("/usr/bin/sudo", ["-n", "-k", "--", "/usr/bin/pmset", "-a", "disablesleep", enabled ? "1" : "0"])
    }

    static func permitted() -> Bool {
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: Setup.rulePath),
              attributes[.type] as? FileAttributeType == .typeRegular,
              (attributes[.ownerAccountID] as? NSNumber)?.uint32Value == 0,
              (attributes[.groupOwnerAccountID] as? NSNumber)?.uint32Value == 0,
              (attributes[.posixPermissions] as? NSNumber)?.intValue == 0o440,
              (attributes[.size] as? NSNumber)?.intValue == Setup.rule.utf8.count else { return false }
        // Listing permissions does not change power settings or run pmset as root.
        return ["0", "1"].allSatisfy {
            Command.run("/usr/bin/sudo", ["-n", "-l", "--", "/usr/bin/pmset", "-a", "disablesleep", $0]).status == 0
        }
    }
}

enum Setup {
    static let username = NSUserName()
    static let rulePath = "/private/etc/sudoers.d/lidswitch-\(getuid())"
    static var validUser: Bool {
        username.range(of: "^[A-Za-z_][A-Za-z0-9_.-]*$", options: .regularExpression) != nil && getuid() >= 501
    }
    static var rule: String {
        "# LidSwitch: only the two fixed sleep switches for this local user.\n" +
        "\(username) ALL=(root) NOPASSWD: /usr/bin/pmset -a disablesleep 0, /usr/bin/pmset -a disablesleep 1\n"
    }
    static func shellQuote(_ value: String) -> String {
        "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }
    static func appleQuote(_ value: String) -> String {
        "\"" + value.replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
            .replacingOccurrences(of: "\n", with: "\\n") + "\""
    }

    static var installScript: String {
        """
        set -eu
        PATH=/usr/bin:/bin:/usr/sbin:/sbin
        export PATH
        umask 077
        /usr/bin/grep -Eq '^[[:space:]]*[#@]includedir[[:space:]]+/(private/)?etc/sudoers[.]d([[:space:]]|$)' /private/etc/sudoers || { echo 'sudoers.d is not enabled; no changes made.' >&2; exit 1; }
        destination=\(shellQuote(rulePath))
        [ ! -L "$destination" ] || { echo 'Unexpected symbolic link; no changes made.' >&2; exit 1; }
        temporary=$(/usr/bin/mktemp /private/etc/sudoers.d/.lidswitch-XXXXXX)
        trap '/bin/rm -f "$temporary"' EXIT
        /usr/bin/printf '%s' \(shellQuote(rule)) > "$temporary"
        /usr/sbin/chown root:wheel "$temporary"
        /bin/chmod 0440 "$temporary"
        /usr/sbin/visudo -c -f "$temporary"
        /usr/sbin/visudo -c
        if [ -e "$destination" ]; then
            /usr/bin/cmp -s "$temporary" "$destination" || { echo 'An unexpected permission file already exists; no changes made.' >&2; exit 1; }
        else
            /bin/mv "$temporary" "$destination"
            if ! /usr/sbin/visudo -c; then
                /bin/rm -f "$destination"
                exit 1
            fi
        fi
        """
    }

    static var uninstallScript: String {
        """
        set -eu
        destination=\(shellQuote(rulePath))
        [ ! -L "$destination" ] || exit 1
        if [ -e "$destination" ]; then
            actual=$(/bin/cat "$destination")
            expected=\(shellQuote(rule.trimmingCharacters(in: .newlines)))
            [ "$actual" = "$expected" ] || { echo 'Unexpected permission file; nothing removed.' >&2; exit 1; }
        fi
        /usr/bin/pmset -a disablesleep 0
        /bin/rm -f "$destination"
        /usr/sbin/visudo -c
        """
    }

    static func authorize(_ script: String) -> (Bool, String, Bool) {
        guard validUser else { return (false, "Не удалось проверить имя локального пользователя.", false) }
        var error: NSDictionary?
        let appleScript = NSAppleScript(source: "do shell script \(appleQuote(script)) with administrator privileges")!
        appleScript.executeAndReturnError(&error)
        if let error = error {
            return (false, error[NSAppleScript.errorMessage] as? String ?? "Не удалось завершить настройку.",
                    error[NSAppleScript.errorNumber] as? Int == -128)
        }
        return (true, "", false)
    }
}

enum MenuIcon {
    static func image(enabled: Bool?, busy: Bool = false) -> NSImage {
        if busy {
            return NSImage(systemSymbolName: "hourglass", accessibilityDescription: "Переключение")!
        }
        if enabled == nil {
            return NSImage(systemSymbolName: "questionmark.circle", accessibilityDescription: "Состояние неизвестно")!
        }
        let on = enabled == true
        let result = NSImage(size: NSSize(width: 20, height: 18), flipped: false) { _ in
            let ink = NSColor.labelColor.withAlphaComponent(on ? 0.95 : 0.78)
            let screen = NSBezierPath(roundedRect: NSRect(x: 3.25, y: 4.5, width: 13.5, height: 9.75), xRadius: 1.5, yRadius: 1.5)
            if on {
                NSColor.systemGreen.setFill()
                screen.fill()
            }
            ink.setStroke()
            screen.lineWidth = 1.2
            screen.stroke()
            let base = NSBezierPath()
            base.move(to: NSPoint(x: 3.25, y: 4.6))
            base.line(to: NSPoint(x: 1.2, y: 2.4))
            base.line(to: NSPoint(x: 18.8, y: 2.4))
            base.line(to: NSPoint(x: 16.75, y: 4.6))
            base.lineWidth = 1.15
            base.lineJoinStyle = .round
            base.lineCapStyle = .round
            base.stroke()
            if on {
                // A tiny power mark inside the lit screen; the screen fill carries the state at small sizes.
                NSColor.white.setStroke()
                let power = NSBezierPath()
                power.appendArc(withCenter: NSPoint(x: 10, y: 9.1), radius: 2.05, startAngle: 135, endAngle: 405, clockwise: false)
                power.lineWidth = 1.05
                power.lineCapStyle = .round
                power.stroke()
                let stem = NSBezierPath()
                stem.move(to: NSPoint(x: 10, y: 9.3))
                stem.line(to: NSPoint(x: 10, y: 12))
                stem.lineWidth = 1.05
                stem.lineCapStyle = .round
                stem.stroke()
            } else {
                ink.withAlphaComponent(0.4).setStroke()
                let line = NSBezierPath()
                line.move(to: NSPoint(x: 7.8, y: 9.4))
                line.line(to: NSPoint(x: 12.2, y: 9.4))
                line.lineWidth = 1.2
                line.lineCapStyle = .round
                line.stroke()
            }
            return true
        }
        result.isTemplate = false
        return result
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private var statusItem: NSStatusItem!
    private var state: Bool?
    private var ready = false
    private var busy = false
    private var refreshing = false
    private var timer: Timer?
    private var visibleMenu: NSMenu?
    private let contextMenu = NSMenu()
    private var eventMonitor: Any?
    private var quitting = false

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        contextMenu.delegate = self
        contextMenu.autoenablesItems = false
        if let button = statusItem.button {
            button.target = self
            button.action = #selector(clicked)
            button.menu = contextMenu
            button.sendAction(on: [.leftMouseUp])
        }
        // Local to our own status button. No accessibility/input-monitoring permission is needed.
        eventMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseUp, .rightMouseDown, .rightMouseUp]) { [weak self] event in
            guard let self = self, let button = self.statusItem?.button,
                  let window = button.window, event.window === window,
                  button.bounds.contains(button.convert(event.locationInWindow, from: nil)) else { return event }
            UserDefaults.standard.set("type=\(event.type.rawValue); button=\(event.buttonNumber)", forKey: "lastButtonInput")
            if event.type == .rightMouseDown {
                self.showMenu()
                return nil
            }
            return event
        }
        updateIcon()
        refresh(checkPermission: true) { [weak self] in
            guard let self = self else { return }
            if !self.ready && !UserDefaults.standard.bool(forKey: "setupShown") {
                UserDefaults.standard.set(true, forKey: "setupShown")
                self.configure()
            }
        }
        timer = Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { [weak self] _ in self?.refresh() }
        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(woke),
                                                         name: NSWorkspace.didWakeNotification, object: nil)
        if CommandLine.arguments.contains("--show-menu") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) { self.showMenu() }
        }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        showMenu()
        return false
    }

    @objc private func woke() { refresh(checkPermission: true) }

    private func refresh(checkPermission: Bool = false, completion: (() -> Void)? = nil) {
        guard !busy, !refreshing else { completion?(); return }
        refreshing = true
        DispatchQueue.global(qos: .utility).async {
            let value = Power.read()
            let allowed = checkPermission ? Power.permitted() : nil
            DispatchQueue.main.async {
                self.refreshing = false
                guard !self.busy else { completion?(); return }
                self.state = value
                if let allowed = allowed { self.ready = allowed }
                self.updateIcon()
                completion?()
            }
        }
    }

    private func updateIcon() {
        guard let button = statusItem?.button else { return }
        let message: String
        if busy { message = "Переключение…" }
        else if state == true { message = "ВКЛ: сон отключён · нажми, чтобы разрешить сон" }
        else if state == false { message = "ВЫКЛ: обычный сон · нажми, чтобы отключить сон" }
        else { message = "Не удалось прочитать состояние сна" }
        button.image = MenuIcon.image(enabled: state, busy: busy)
        button.imagePosition = .imageOnly
        button.title = ""
        button.toolTip = "Крышка — \(message)\nПравый клик или ⌥ Option + клик — настройки и выход"
        button.setAccessibilityLabel("Крышка. \(message)")
    }

    @objc private func clicked() {
        let event = NSApp.currentEvent
        UserDefaults.standard.set("action type=\(event?.type.rawValue ?? 0); button=\(event?.buttonNumber ?? -1)", forKey: "lastButtonInput")
        if event?.type == .rightMouseDown || event?.type == .rightMouseUp ||
            NSEvent.modifierFlags.contains(.control) || NSEvent.modifierFlags.contains(.option) {
            showMenu()
        } else { toggle() }
    }

    private func menuItem(_ title: String, _ action: Selector?, enabled: Bool = true) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
        item.target = self
        item.isEnabled = enabled
        return item
    }

    private func showMenu() {
        guard statusItem.button != nil, visibleMenu == nil else { return }
        let menu = NSMenu()
        menu.delegate = self
        populate(menu)
        visibleMenu = menu
        statusItem.menu = menu
        statusItem.button?.performClick(nil)
    }

    private func populate(_ menu: NSMenu) {
        menu.removeAllItems()
        menu.autoenablesItems = false
        menu.addItem(menuItem("Крышка", nil, enabled: false))
        let title = state == true ? "ВКЛ — работает с закрытой крышкой" : state == false ? "ВЫКЛ — обычный сон разрешён" : "Состояние сна неизвестно"
        menu.addItem(menuItem(title, nil, enabled: false))
        menu.addItem(.separator())
        menu.addItem(menuItem(state == true ? "Выключить режим" : "Включить режим", #selector(toggle), enabled: !busy && state != nil))
        if !ready { menu.addItem(menuItem("Настроить переключение без пароля…", #selector(configure), enabled: !busy)) }
        let login = menuItem("Запускать при входе в macOS", #selector(toggleLogin), enabled: !busy)
        login.state = SMAppService.mainApp.status == .enabled ? .on : .off
        menu.addItem(login)
        if SMAppService.mainApp.status == .requiresApproval {
            menu.addItem(menuItem("Разрешить автозапуск в настройках…", #selector(openLoginSettings)))
        }
        menu.addItem(menuItem("Как пользоваться…", #selector(showHelp)))
        menu.addItem(.separator())
        if ready { menu.addItem(menuItem("Удалить разрешение без пароля…", #selector(removePermission), enabled: !busy)) }
        menu.addItem(menuItem(state == true ? "Выключить режим и выйти" : "Выйти", #selector(quit), enabled: !busy))
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        if menu === contextMenu { populate(menu) }
    }

    func menuDidClose(_ menu: NSMenu) {
        // Restore one-click toggling after the native menu closes.
        if menu === visibleMenu {
            statusItem.menu = nil
            visibleMenu = nil
        }
    }

    @objc private func toggle() {
        guard !busy else { return }
        guard ready else { configure(); return }
        busy = true
        updateIcon()
        // Read again immediately before changing; an external pmset change must not invert the wrong cached value.
        DispatchQueue.global(qos: .userInitiated).async {
            guard let current = Power.read() else {
                DispatchQueue.main.async { self.finishFailure("Не удалось прочитать состояние сна. Настройки не изменены.") }
                return
            }
            let target = !current
            let result = Power.set(target)
            let actual = Power.read()
            DispatchQueue.main.async {
                self.busy = false
                self.state = actual
                self.updateIcon()
                if result.status != 0 || actual != target {
                    self.ready = false
                    self.alert("Режим не переключён", "\(result.output.trimmingCharacters(in: .whitespacesAndNewlines))\nПовтори настройку через правый клик по значку.")
                }
            }
        }
    }

    private func finishFailure(_ message: String) {
        busy = false
        state = Power.read()
        updateIcon()
        alert("Не удалось выполнить действие", message)
    }

    @objc private func configure() {
        guard !busy else { return }
        NSApp.activate(ignoringOtherApps: true)
        let dialog = NSAlert()
        dialog.messageText = "Настроить приложение «Крышка»?"
        dialog.informativeText = "Один раз введи пароль администратора в окне macOS. После этого левый клик по значку будет включать и выключать режим без пароля.\n\nЗелёный экран — режим включён.\nКонтурный экран — обычный сон разрешён.\n\nРазрешение действует только для двух команд переключения сна. Его можно удалить через меню приложения."
        dialog.addButton(withTitle: "Настроить")
        dialog.addButton(withTitle: "Позже")
        guard dialog.runModal() == .alertFirstButtonReturn else { return }
        busy = true
        updateIcon()
        let result = Setup.authorize(Setup.installScript)
        busy = false
        updateIcon()
        guard result.0 else {
            if !result.2 { alert("Настройка не завершена", result.1) }
            return
        }
        refresh(checkPermission: true) {
            if self.ready { self.showHelp() }
            else { self.alert("Разрешение не заработало", "Настройка завершилась, но переключение недоступно. Сон не изменён.") }
        }
    }

    @objc private func toggleLogin() {
        do {
            if SMAppService.mainApp.status == .enabled || SMAppService.mainApp.status == .requiresApproval {
                try SMAppService.mainApp.unregister()
            } else {
                try SMAppService.mainApp.register()
                if SMAppService.mainApp.status == .requiresApproval { SMAppService.openSystemSettingsLoginItems() }
            }
        } catch { alert("Не удалось изменить автозапуск", error.localizedDescription) }
    }

    @objc private func openLoginSettings() { SMAppService.openSystemSettingsLoginItems() }

    @objc private func showHelp() {
        alert("Крышка", "Левый клик — включить или выключить режим.\nПравый клик или ⌥ Option + клик — меню.\n\nЗелёный экран: работает с закрытой крышкой.\nКонтурный экран: обычный сон разрешён.\nТочное состояние также видно при наведении и в меню.\n\nЭто общее отключение системного сна, а не только реакция на крышку. Выключай режим, когда он больше не нужен. При выходе через меню приложение сначала разрешит сон.\n\nПункт «Запускать при входе в macOS» добавляет значок в строку меню после входа; сам режим при запуске не включается.")
    }

    @objc private func removePermission() {
        guard !busy else { return }
        NSApp.activate(ignoringOtherApps: true)
        let dialog = NSAlert()
        dialog.messageText = "Удалить разрешение приложения?"
        dialog.informativeText = "Будет восстановлен обычный сон и удалено разрешение переключать режим без пароля. macOS запросит пароль администратора."
        dialog.addButton(withTitle: "Удалить разрешение")
        dialog.addButton(withTitle: "Отмена")
        guard dialog.runModal() == .alertFirstButtonReturn else { return }
        busy = true
        let result = Setup.authorize(Setup.uninstallScript)
        busy = false
        if !result.0 && !result.2 { alert("Не удалось удалить разрешение", result.1) }
        refresh(checkPermission: true)
    }

    @objc private func quit() { NSApp.terminate(nil) }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        if quitting { return .terminateNow }
        guard !busy else { return .terminateCancel }
        busy = true
        updateIcon()
        DispatchQueue.global(qos: .userInitiated).async {
            let current = Power.read()
            var result = CommandResult(status: 0, output: "")
            if current == true { result = Power.set(false) }
            let actual = Power.read()
            DispatchQueue.main.async {
                self.busy = false
                self.state = actual
                self.updateIcon()
                if actual == false && result.status == 0 {
                    self.quitting = true
                    sender.reply(toApplicationShouldTerminate: true)
                } else {
                    sender.reply(toApplicationShouldTerminate: false)
                    self.alert("Сначала разреши обычный сон", "Не удалось подтвердить восстановление сна. Приложение остаётся в строке меню.\n\n\(result.output)")
                }
            }
        }
        return .terminateLater
    }

    private func alert(_ title: String, _ message: String) {
        NSApp.activate(ignoringOtherApps: true)
        let dialog = NSAlert()
        dialog.messageText = title
        dialog.informativeText = message
        dialog.addButton(withTitle: "Понятно")
        dialog.runModal()
    }
}

func selfTest() {
    var checks = 0
    func check(_ condition: Bool, _ name: String) {
        guard condition else { fputs("FAIL: \(name)\n", stderr); exit(1) }
        checks += 1
    }
    check(Power.parse("System-wide power settings:\n SleepDisabled\t\t0\n") == false, "read disabled")
    check(Power.parse("System-wide power settings:\n SleepDisabled\t\t1\n") == true, "read enabled")
    check(Power.parse(" sleep 0\n") == nil, "missing state is unknown")
    check(Power.parse(" SleepDisabled 2\n") == nil, "unexpected state is unknown")
    check(Power.parse(" SleepDisabled 1 garbage\n") == nil, "reject malformed state")
    check(Power.parse(" SleepDisabled 0\n SleepDisabled 1\n") == nil, "reject ambiguous state")
    check(Setup.validUser, "valid local identity")
    check(!Setup.rule.contains("*"), "no sudo wildcards")
    check(Setup.rule.contains("/usr/bin/pmset -a disablesleep 0, /usr/bin/pmset -a disablesleep 1"), "exact privilege scope")
    let quoteFixture = "a'b\n\"$()\\x"
    let roundTrip = Command.run("/bin/sh", ["-c", "printf '%s' " + Setup.shellQuote(quoteFixture)])
    check(roundTrip.status == 0 && roundTrip.output == quoteFixture, "shell quoting round trip")
    let script = NSAppleScript(source: "return \(Setup.appleQuote(quoteFixture))")!
    var error: NSDictionary?
    check(script.executeAndReturnError(&error).stringValue == quoteFixture && error == nil, "AppleScript quoting round trip")
    let fixture = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("lidswitch-\(UUID().uuidString)")
    try! Setup.rule.write(to: fixture, atomically: true, encoding: .utf8)
    defer { try? FileManager.default.removeItem(at: fixture) }
    let validation = Command.run("/usr/sbin/visudo", ["-c", "-f", fixture.path])
    check(validation.status == 0, "sudoers syntax: \(validation.output)")
    for (name, text) in [("install", Setup.installScript), ("uninstall", Setup.uninstallScript)] {
        check(Command.run("/bin/sh", ["-n", "-c", text]).status == 0, "\(name) shell syntax")
    }
    print("PASS \(checks) checks; no power settings changed")
}

if CommandLine.arguments.contains("--self-test") {
    selfTest()
    exit(0)
}
if CommandLine.arguments.contains("--diagnose") {
    let report: [String: Any] = ["sleepDisabled": Power.read().map { $0 as Any } ?? NSNull(),
                               "switchPermission": Power.permitted(), "rulePath": Setup.rulePath,
                               "appPath": Bundle.main.bundlePath]
    let data = try! JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys])
    print(String(decoding: data, as: UTF8.self))
    exit(0)
}
if CommandLine.arguments.contains("--test-switch-cycle") {
    guard Power.read() == false else { fputs("Test requires ordinary sleep enabled; no changes made.\n", stderr); exit(1) }
    let enabled = Power.set(true)
    let observedOn = Power.read()
    let disabled = Power.set(false)
    let observedOff = Power.read()
    guard enabled.status == 0, observedOn == true, disabled.status == 0, observedOff == false else {
        fputs("FAIL on=\(String(describing: observedOn)) off=\(String(describing: observedOff))\n\(enabled.output)\(disabled.output)\n", stderr)
        exit(1)
    }
    print("PASS real pmset cycle: 0 → 1 → 0; ordinary sleep restored")
    exit(0)
}

let application = NSApplication.shared
let delegate = AppDelegate()
application.delegate = delegate
application.run()
