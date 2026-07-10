import Darwin
import Foundation

// Module-level storage for terminal state restoration in signal handler
// Note: Access is serialized by signal handler, safe despite mutable global
nonisolated(unsafe) private var savedOriginalTermios: termios? = nil
private let stdoutFDForSignal = STDOUT_FILENO

// MARK: - Terminal Control

class TerminalState {
    private let stdoutFD = STDOUT_FILENO
    private var originalTermios: termios = termios()
    private var currentTermios: termios = termios()

    func setup() throws {
        // Save original termios
        guard tcgetattr(stdoutFD, &originalTermios) == 0 else {
            throw NSError(domain: "TerminalState", code: 1, userInfo: nil)
        }
        currentTermios = originalTermios
        // Store globally so SIGINT handler can access it
        savedOriginalTermios = originalTermios

        // Raw mode: disable ICANON and ECHO
        currentTermios.c_lflag &= ~(UInt(ICANON) | UInt(ECHO))
        currentTermios.c_cflag |= UInt(CS8)

        guard tcsetattr(stdoutFD, TCSAFLUSH, &currentTermios) == 0 else {
            throw NSError(domain: "TerminalState", code: 2, userInfo: nil)
        }

        // Enter alt screen
        write(stdoutFD, "\u{1b}[?1049h", 8)

        // Hide cursor
        write(stdoutFD, "\u{1b}[?25l", 6)

        // Enable SGR mouse mode
        write(stdoutFD, "\u{1b}[?1000;1006h", 16)

        // Clear screen and move to home
        write(stdoutFD, "\u{1b}[2J\u{1b}[H", 7)
    }

    func restore() {
        // Disable mouse mode
        write(stdoutFD, "\u{1b}[?1000;1006l", 16)

        // Show cursor
        write(stdoutFD, "\u{1b}[?25h", 6)

        // Leave alt screen
        write(stdoutFD, "\u{1b}[?1049l", 8)

        // Restore termios
        tcsetattr(stdoutFD, TCSAFLUSH, &originalTermios)
    }

    func getSize() -> (width: Int, height: Int) {
        var wsz = winsize()
        let result = ioctl(stdoutFD, UInt(TIOCGWINSZ), &wsz)
        if result == 0 {
            return (Int(wsz.ws_col), Int(wsz.ws_row))
        }
        return (80, 24)
    }
}

// MARK: - Input Handling

enum InputEvent {
    case key(String)
    case ctrlKey(Int)  // 1-26 for Ctrl+A through Ctrl+Z
    case altKey(String)
    case mouseClick(x: Int, y: Int, button: Int)
}

class InputReader {
    private let stdinFD = STDIN_FILENO

    func readEvent() -> InputEvent? {
        var buffer = [UInt8](repeating: 0, count: 32)
        let n = read(stdinFD, &buffer, buffer.count)

        if n <= 0 { return nil }

        // Handle escape sequences
        if buffer[0] == 27 && n > 1 {  // ESC
            // Mouse event: ESC [ < btn ; x ; y M/m
            if buffer[1] == 91 && buffer[2] == 60 && n >= 10 {  // ESC[< (min 10 bytes for single digits)
                let str = String(bytes: buffer[3..<n], encoding: .utf8) ?? ""
                // Simple parsing: look for semicolons and M/m terminator
                var parts: [String] = []
                var current = ""
                var isPress = false  // Track if M (press) or m (release)
                for char in str {
                    if char == ";" {
                        if !current.isEmpty {
                            parts.append(current)
                        }
                        current = ""
                    } else if char == "M" {
                        if !current.isEmpty {
                            parts.append(current)
                        }
                        isPress = true
                        current = ""
                        break  // Stop at terminator
                    } else if char == "m" {
                        if !current.isEmpty {
                            parts.append(current)
                        }
                        isPress = false
                        current = ""
                        break  // Stop at terminator
                    } else {
                        current.append(char)
                    }
                }
                // Only process press events (M), ignore release events (m)
                if isPress && parts.count >= 3 {
                    if let btn = Int(parts[0]),
                       let x = Int(parts[1]),
                       let y = Int(parts[2]) {
                        return .mouseClick(x: x, y: y, button: btn)
                    }
                }
                return nil
            }

            // Arrow keys: ESC [ A/B/C/D
            if buffer[1] == 91 && n == 3 {
                switch buffer[2] {
                case 65:  // A = Up
                    return .key("\u{1B}[A")
                case 66:  // B = Down
                    return .key("\u{1B}[B")
                case 67:  // C = Right
                    return .key("\u{1B}[C")
                case 68:  // D = Left
                    return .key("\u{1B}[D")
                default:
                    break
                }
            }

            // Alt+key: ESC followed by key
            if n == 2 && buffer[1] >= 32 && buffer[1] < 127 {
                let char = Character(UnicodeScalar(buffer[1]))
                return .altKey(String(char).lowercased())
            }

            // Other escape sequences
            return nil
        }

        // Ctrl+key (1-26)
        if buffer[0] < 27 {
            return .ctrlKey(Int(buffer[0]))
        }

        // Regular character
        if let str = String(bytes: buffer[0..<n], encoding: .utf8) {
            return .key(str)
        }

        return nil
    }
}

// MARK: - Menu System

struct MenuItem {
    let title: String
    let action: () -> Void
}

struct Menu {
    let title: String
    var items: [MenuItem] = []
}

// MARK: - UI State

class UIState {
    enum Modal {
        case none
        case about
    }

    var menus: [Menu] = [
        Menu(title: "File"),
        Menu(title: "Edit"),
        Menu(title: "View"),
        Menu(title: "Search"),
        Menu(title: "Run"),
        Menu(title: "Debug"),
        Menu(title: "Options"),
        Menu(title: "Help"),
    ]

    var activeMenuIndex: Int? = nil
    var activeMenuItemIndex: Int = 0
    var modal: Modal = .none
    var shouldQuit = false

    init() {
        // File menu
        menus[0].items = [
            MenuItem(title: "New", action: {}),
            MenuItem(title: "Open", action: {}),
            MenuItem(title: "Save", action: {}),
            MenuItem(title: "Exit", action: { self.shouldQuit = true }),
        ]

        // Edit menu
        menus[1].items = [
            MenuItem(title: "Undo", action: {}),
            MenuItem(title: "Copy", action: {}),
            MenuItem(title: "Paste", action: {}),
        ]

        // View menu
        menus[2].items = [
            MenuItem(title: "Output", action: {}),
            MenuItem(title: "Immediate", action: {}),
        ]

        // Search menu
        menus[3].items = [
            MenuItem(title: "Find", action: {}),
            MenuItem(title: "Replace", action: {}),
        ]

        // Run menu
        menus[4].items = [
            MenuItem(title: "Start", action: {}),
            MenuItem(title: "Continue", action: {}),
            MenuItem(title: "Stop", action: {}),
        ]

        // Debug menu
        menus[5].items = [
            MenuItem(title: "Trace", action: {}),
            MenuItem(title: "Step", action: {}),
        ]

        // Options menu
        menus[6].items = [
            MenuItem(title: "Environment", action: {}),
        ]

        // Help menu
        menus[7].items = [
            MenuItem(title: "About", action: { self.modal = .about }),
            MenuItem(title: "Contents", action: {}),
        ]
    }

    func closeMenu() {
        activeMenuIndex = nil
        activeMenuItemIndex = 0
    }

    func closeModal() {
        modal = .none
    }
}

// MARK: - Renderer

class Renderer {
    private let stdoutFD = STDOUT_FILENO
    private let terminalState: TerminalState
    private let uiState: UIState

    init(terminalState: TerminalState, uiState: UIState) {
        self.terminalState = terminalState
        self.uiState = uiState
    }

    func render() {
        let (width, height) = terminalState.getSize()

        // Clear with blue background
        let escape = "\u{1b}"
        let clearAndHome = "\(escape)[2J\(escape)[H"
        let blueBackground = "\(escape)[48;2;0;0;170m\(escape)[38;2;255;255;255m"  // RGB blue bg, white text
        let reset = "\(escape)[0m"

        write(stdoutFD, clearAndHome, clearAndHome.utf8.count)
        write(stdoutFD, blueBackground, blueBackground.utf8.count)

        // Fill entire screen with spaces
        let line = String(repeating: " ", count: width) + "\n"
        for _ in 0..<height {
            write(stdoutFD, line, line.utf8.count)
        }

        // Render menu bar (row 0)
        renderMenuBar(width: width, height: height)

        // Render status bar (bottom row)
        renderStatusBar(width: width, height: height)

        // Render dropdown menu if active
        if let activeIdx = uiState.activeMenuIndex {
            renderDropdown(menuIndex: activeIdx, width: width, height: height)
        }

        // Render modal if present
        switch uiState.modal {
        case .about:
            renderAboutModal(width: width, height: height)
        case .none:
            break
        }

        write(stdoutFD, reset, reset.utf8.count)
    }

    private func renderMenuBar(width: Int, height: Int) {
        let escape = "\u{1b}"
        var menuLine = ""
        var xPos = 1

        for (idx, menu) in uiState.menus.enumerated() {
            let isActive = uiState.activeMenuIndex == idx
            if isActive {
                // Highlight active menu title
                menuLine += "\(escape)[7m\(menu.title)\(escape)[0m\(escape)[48;2;0;0;170m\(escape)[38;2;255;255;255m"
            } else {
                menuLine += menu.title
            }
            menuLine += " "
            xPos += menu.title.count + 1
        }

        let posCmd = "\(escape)[\(1);1H"
        write(stdoutFD, posCmd, posCmd.utf8.count)
        write(stdoutFD, menuLine, menuLine.utf8.count)
    }

    private func renderDropdown(menuIndex: Int, width: Int, height: Int) {
        guard menuIndex < uiState.menus.count else { return }

        let menu = uiState.menus[menuIndex]
        let escape = "\u{1b}"

        // Calculate x position
        var xPos = 1
        for i in 0..<menuIndex {
            xPos += uiState.menus[i].title.count + 1
        }

        let yPos = 2

        // Draw dropdown box
        for (idx, item) in menu.items.enumerated() {
            let isSelected = idx == uiState.activeMenuItemIndex
            let posCmd = "\(escape)[\(yPos + idx);\(xPos)H"
            write(stdoutFD, posCmd, posCmd.utf8.count)

            // Pad item to reasonable width (avoid String(format:) with Swift String)
            let paddedItem = item.title.padding(toLength: 20, withPad: " ", startingAt: 0)

            if isSelected {
                let highlighted = "\(escape)[7m\(paddedItem)\(escape)[0m\(escape)[48;2;0;0;170m\(escape)[38;2;255;255;255m"
                write(stdoutFD, highlighted, highlighted.utf8.count)
            } else {
                write(stdoutFD, paddedItem, paddedItem.utf8.count)
            }
        }
    }

    private func renderStatusBar(width: Int, height: Int) {
        let escape = "\u{1b}"
        let posCmd = "\(escape)[\(height);1H"
        let statusText = " F1=Help  Shift+F5=Run "
        let padding = String(repeating: " ", count: max(0, width - statusText.count))

        write(stdoutFD, posCmd, posCmd.utf8.count)
        write(stdoutFD, statusText + padding, (statusText + padding).utf8.count)
    }

    private func renderAboutModal(width: Int, height: Int) {
        let escape = "\u{1b}"
        let title = "About QBTui"
        let text1 = "QBasic-style IDE in Swift"
        let text2 = "Pure Foundation + Darwin"
        let text3 = "Press ESC to close"

        let boxWidth = 40
        let boxHeight = 7
        let startY = max(1, (height - boxHeight) / 2)
        let startX = max(1, (width - boxWidth) / 2)

        // Draw shadow first
        for row in 0..<boxHeight {
            let posCmd = "\(escape)[\(startY + row + 2);1H"
            write(stdoutFD, posCmd, posCmd.utf8.count)

            let shadowLine = String(repeating: " ", count: startX + boxWidth + 2)
            write(stdoutFD, shadowLine, shadowLine.utf8.count)
        }

        // Draw white box
        let borderColor = "\(escape)[48;2;255;255;255m\(escape)[38;2;0;0;170m"
        let bgOnly = "\(escape)[48;2;255;255;255m\(escape)[38;2;0;0;0m"

        // Top border
        let posCmd = "\(escape)[\(startY);1H"
        write(stdoutFD, posCmd, posCmd.utf8.count)
        let topBorder = borderColor + String(repeating: " ", count: boxWidth) + "\(escape)[0m\(escape)[48;2;0;0;170m"
        write(stdoutFD, topBorder, topBorder.utf8.count)

        // Content lines
        let contentLines = [
            (title, true),
            ("", false),
            (text1, false),
            (text2, false),
            (text3, false),
        ]

        for (idx, (content, _)) in contentLines.enumerated() {
            let posCmd = "\(escape)[\(startY + idx + 1);1H"
            write(stdoutFD, posCmd, posCmd.utf8.count)

            let padding = max(0, boxWidth - content.count)
            let line = bgOnly + " " + content + String(repeating: " ", count: padding) + " \(escape)[0m\(escape)[48;2;0;0;170m"
            write(stdoutFD, line, line.utf8.count)
        }

        // Bottom border
        let posCmd2 = "\(escape)[\(startY + boxHeight - 1);1H"
        write(stdoutFD, posCmd2, posCmd2.utf8.count)
        let bottomBorder = borderColor + String(repeating: " ", count: boxWidth) + "\(escape)[0m\(escape)[48;2;0;0;170m"
        write(stdoutFD, bottomBorder, bottomBorder.utf8.count)
    }
}

// MARK: - Application

class Application {
    private let terminalState: TerminalState
    private let uiState: UIState
    private let inputReader: InputReader
    private let renderer: Renderer

    init() throws {
        terminalState = TerminalState()
        uiState = UIState()
        inputReader = InputReader()
        renderer = Renderer(terminalState: terminalState, uiState: uiState)

        try terminalState.setup()
    }

    func run() {
        // Install SIGINT handler
        signal(SIGINT, { _ in
            // Restore terminal on Ctrl+C
            let fd = STDOUT_FILENO
            write(fd, "\u{1b}[?1000;1006l", 16)  // Disable mouse
            write(fd, "\u{1b}[?25h", 6)           // Show cursor
            write(fd, "\u{1b}[?1049l", 8)         // Leave alt screen

            // Restore original termios if available
            if var origTermios = savedOriginalTermios {
                tcsetattr(fd, TCSAFLUSH, &origTermios)
            }

            // Exit gracefully
            exit(0)
        })

        // Initial render
        renderer.render()

        // Main loop
        while !uiState.shouldQuit {
            if let event = inputReader.readEvent() {
                handleEvent(event)
                renderer.render()
            } else {
                usleep(10000)  // 10ms
            }
        }

        cleanup()
    }

    private func handleEvent(_ event: InputEvent) {
        switch event {
        case .key(let key):
            handleKeyInput(key)

        case .ctrlKey(let code):
            if code == 17 {  // Ctrl+Q
                uiState.shouldQuit = true
            } else if code == 3 {  // Ctrl+C
                uiState.shouldQuit = true
            }

        case .altKey(let key):
            // Alt+letter opens menu
            if let idx = findMenuByFirstLetter(key) {
                uiState.activeMenuIndex = idx
                uiState.activeMenuItemIndex = 0
            }

        case .mouseClick(let x, let y, _):
            handleMouseClick(x: x, y: y)
        }
    }

    private func handleKeyInput(_ key: String) {
        switch key {
        case "\u{1b}":  // ESC
            if uiState.modal != .none {
                uiState.closeModal()
            } else if uiState.activeMenuIndex != nil {
                uiState.closeMenu()
            }

        case "\r":  // Enter
            if let menuIdx = uiState.activeMenuIndex,
               menuIdx < uiState.menus.count {
                let menu = uiState.menus[menuIdx]
                let itemIdx = uiState.activeMenuItemIndex
                if itemIdx < menu.items.count {
                    menu.items[itemIdx].action()
                    uiState.closeMenu()
                }
            }

        case "\u{1B}[A":  // Up arrow
            if uiState.activeMenuIndex != nil {
                uiState.activeMenuItemIndex = max(0, uiState.activeMenuItemIndex - 1)
            }

        case "\u{1B}[B":  // Down arrow
            if let menuIdx = uiState.activeMenuIndex,
               menuIdx < uiState.menus.count {
                let maxIdx = uiState.menus[menuIdx].items.count - 1
                uiState.activeMenuItemIndex = min(maxIdx, uiState.activeMenuItemIndex + 1)
            }

        case "\u{1B}[C":  // Right arrow
            if let idx = uiState.activeMenuIndex {
                uiState.activeMenuIndex = (idx + 1) % uiState.menus.count
                uiState.activeMenuItemIndex = 0
            }

        case "\u{1B}[D":  // Left arrow
            if let idx = uiState.activeMenuIndex {
                uiState.activeMenuIndex = idx == 0 ? uiState.menus.count - 1 : idx - 1
                uiState.activeMenuItemIndex = 0
            }

        default:
            break
        }
    }

    private func handleMouseClick(x: Int, y: Int) {
        // Click on menu bar (y == 1)
        if y == 1 {
            var menuPos = 1
            for (idx, menu) in uiState.menus.enumerated() {
                let menuEnd = menuPos + menu.title.count + 1
                if x >= menuPos && x < menuEnd {
                    if uiState.activeMenuIndex == idx {
                        uiState.closeMenu()
                    } else {
                        uiState.activeMenuIndex = idx
                        uiState.activeMenuItemIndex = 0
                    }
                    return
                }
                menuPos = menuEnd
            }
        }

        // Click on menu item
        if let menuIdx = uiState.activeMenuIndex,
           y > 1 && y <= 1 + uiState.menus[menuIdx].items.count {
            let itemIdx = y - 2
            if itemIdx < uiState.menus[menuIdx].items.count {
                uiState.menus[menuIdx].items[itemIdx].action()
                uiState.closeMenu()
                return  // Early return to prevent fallthrough that closes modals
            }
        }

        // Click elsewhere closes menu/modal
        if uiState.activeMenuIndex != nil || uiState.modal != .none {
            uiState.closeMenu()
            uiState.closeModal()
        }
    }

    private func findMenuByFirstLetter(_ letter: String) -> Int? {
        let lower = letter.lowercased()
        for (idx, menu) in uiState.menus.enumerated() {
            if menu.title.lowercased().first?.description == lower {
                return idx
            }
        }
        return nil
    }

    private func cleanup() {
        terminalState.restore()
    }
}

// MARK: - Main Entry Point

@main
struct QBTui {
    static func main() {
        do {
            let app = try Application()
            app.run()
        } catch {
            print("Error: \(error)")
            exit(1)
        }
    }
}
