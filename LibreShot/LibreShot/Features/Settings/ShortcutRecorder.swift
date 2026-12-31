import SwiftUI
import Carbon

private extension Notification.Name {
    static let shortcutRecordingStarted = Notification.Name("LibreShot.shortcutRecordingStarted")
}

enum UnmodifiedShortcutKeys {
    case none, functionKeys, all

    func contains(_ keyCode: Int) -> Bool {
        switch self {
        case .none: return false
        case .functionKeys: return ShortcutUtils.functionKeyCodes.contains(keyCode)
        case .all: return true
        }
    }

    var rejectionPrompt: String {
        self == .functionKeys ? "请用功能键或组合键" : "请使用组合键"
    }
}

struct ShortcutRecorder: View {
    @Binding var keyCode: Int
    @Binding var modifiers: Int
    var onShortcutRecorded: ((Int, Int) -> Void)?
    var onClear: (() -> Void)?
    var unmodifiedKeys: UnmodifiedShortcutKeys = .none
    var recordingWidth: CGFloat = 136
    var actionTitle = ""
    var showAddLabel = true
    var onBegin: (() -> Void)?

    @State private var isRecording = false
    @State private var rejectedKey = false
    @State private var isHovering = false

    private var prompt: String {
        rejectedKey ? unmodifiedKeys.rejectionPrompt : "按下快捷键"
    }

    var body: some View {
        HStack(spacing: 6) {
            Button {
                rejectedKey = false
                if !isRecording { onBegin?() }
                isRecording.toggle()
            } label: {
                Group {
                    if isRecording {
                        Text(prompt)
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(Color.accentColor)
                            .lineLimit(1).minimumScaleFactor(0.8)
                    } else if keyCode >= 0 {
                        ShortcutKeycaps(keys: ShortcutUtils.keycaps(for: keyCode, modifiers: modifiers))
                            .accessibilityHidden(true)
                    } else if showAddLabel || isHovering {
                        Label("设置快捷键", systemImage: "plus")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(Color.accentColor)
                    } else {
                        Text("未设置").font(.callout).foregroundStyle(.secondary)
                    }
                }
                .frame(width: recordingWidth, height: 30,
                       alignment: isRecording || unmodifiedKeys == .all ? .center : .trailing)
                .contentShape(Rectangle())
                .background {
                    if isRecording {
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .fill(Color.accentColor.opacity(0.10))
                            .overlay(RoundedRectangle(cornerRadius: 7).stroke(Color.accentColor, lineWidth: 1.2))
                    }
                }
            }
            .buttonStyle(.plain)
            .onHover { isHovering = $0 }
            .foregroundStyle(isHovering ? Color.accentColor : Color.primary)
            .help(isRecording ? "按 Esc 取消录入" : "点击设置\(actionTitle)快捷键")
            .accessibilityLabel("\(actionTitle)快捷键")
            .accessibilityValue(isRecording ? prompt : (keyCode < 0 ? "未设置" : ShortcutUtils.string(for: keyCode, modifiers: modifiers)))
            .accessibilityHint(isRecording ? "按 Esc 取消录入" : "按下后输入新的快捷键")

            Button(action: clearShortcut) {
                Image(systemName: "xmark.circle.fill")
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)
                    .frame(width: 18, height: 24)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("清除\(actionTitle)快捷键")
            .accessibilityLabel("清除\(actionTitle)快捷键")
            .disabled(keyCode < 0 || isRecording)
            .opacity(keyCode < 0 || isRecording ? 0 : 0.65)
            .accessibilityHidden(keyCode < 0 || isRecording)
        }
        .background(
            RecorderWindowManager(
                isRecording: $isRecording,
                unmodifiedKeys: unmodifiedKeys,
                onKeyRecorded: { recordedKey, recordedMods in
                    if let onShortcutRecorded {
                        onShortcutRecorded(recordedKey, recordedMods)
                    } else {
                        keyCode = recordedKey
                        modifiers = recordedMods
                    }
                    isRecording = false
                },
                onKeyRejected: { rejectedKey = true },
                onCancel: { isRecording = false }
            )
        )
        .onDisappear { isRecording = false }
    }

    private func clearShortcut() {
        if let onClear { onClear() }
        else { keyCode = -1; modifiers = 0 }
    }
}

/// Treat multi-character keys (F19, Enter) as single keycaps.
struct ShortcutKeycaps: View {
    let keys: [String]
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        ViewThatFits(in: .horizontal) {
            row(width: 25, spacing: 4, font: 13)
            row(width: 18, spacing: 2, font: 11)
        }
    }

    private func row(width: CGFloat, spacing: CGFloat, font: CGFloat) -> some View {
        HStack(spacing: spacing) {
            ForEach(keys.indices, id: \.self) { index in
                Text(keys[index])
                    .font(.system(size: font, weight: .medium, design: .rounded))
                    .padding(.horizontal, spacing)
                    .frame(minWidth: width, minHeight: 23)
                    .background {
                        let shape = RoundedRectangle(cornerRadius: 5, style: .continuous)
                        shape.fill(scheme == .dark ? Color.white.opacity(0.11) : Color(white: 0.985))
                            .overlay(shape.strokeBorder(Color.primary.opacity(0.16), lineWidth: 0.7))
                            .shadow(color: .black.opacity(0.12), radius: 0.3, y: 1)
                    }
            }
        }
        .fixedSize()
    }
}

// A recording belongs to one visible key window, not the whole application.
struct RecorderWindowManager: NSViewRepresentable {
    @Binding var isRecording: Bool
    var unmodifiedKeys: UnmodifiedShortcutKeys = .none
    var onKeyRecorded: ((Int, Int) -> Void)?
    var onKeyRejected: (() -> Void)?
    var onCancel: (() -> Void)?
    
    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        return view
    }
    
    func updateNSView(_ nsView: NSView, context: Context) {
        context.coordinator.unmodifiedKeys = unmodifiedKeys
        context.coordinator.onKeyRecorded = onKeyRecorded
        context.coordinator.onKeyRejected = onKeyRejected
        context.coordinator.onCancel = onCancel
        if isRecording {
            context.coordinator.startMonitoring(in: nsView.window, recorder: nsView)
        } else {
            context.coordinator.stopMonitoring()
        }
    }
    
    func makeCoordinator() -> Coordinator {
        Coordinator(isRecording: $isRecording, onKeyRecorded: onKeyRecorded, onCancel: onCancel)
    }

    static func dismantleNSView(_ nsView: NSView, coordinator: Coordinator) {
        coordinator.stopMonitoring()
    }
    
    class Coordinator: NSObject {
        @Binding var isRecording: Bool
        var onKeyRecorded: ((Int, Int) -> Void)?
        var onKeyRejected: (() -> Void)?
        var onCancel: (() -> Void)?
        private var eventMonitor: Any?
        private var recordingObserver: NSObjectProtocol?
        private var windowObservers: [NSObjectProtocol] = []
        private weak var recordingWindow: NSWindow?
        var unmodifiedKeys: UnmodifiedShortcutKeys = .none
        
        init(isRecording: Binding<Bool>, onKeyRecorded: ((Int, Int) -> Void)?, onCancel: (() -> Void)?) {
            self._isRecording = isRecording
            self.onKeyRecorded = onKeyRecorded
            self.onCancel = onCancel
        }
        
        func startMonitoring(in window: NSWindow? = nil, recorder: NSView? = nil) {
            guard eventMonitor == nil, let owner = window ?? NSApp.keyWindow, owner.isVisible else { return }
            recordingWindow = owner
            recordingObserver = NotificationCenter.default.addObserver(forName: .shortcutRecordingStarted, object: nil, queue: .main) { [weak self] notification in
                guard let self, let other = notification.object as? Coordinator, other !== self else { return }
                self.cancelRecording()
            }
            NotificationCenter.default.post(name: .shortcutRecordingStarted, object: self)
            for name in [NSWindow.willCloseNotification, NSWindow.didResignKeyNotification] {
                windowObservers.append(NotificationCenter.default.addObserver(forName: name, object: owner, queue: .main) { [weak self] _ in
                    self?.cancelRecording()
                })
            }
            eventMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .leftMouseDown]) { [weak self, weak recorder] event in
                guard let self else { return event }
                if event.type == .leftMouseDown {
                    // Let a second click on the recorder toggle it off, and forward other clicks as usual.
                    if let recorder, event.window === recorder.window,
                       recorder.bounds.contains(recorder.convert(event.locationInWindow, from: nil)) { return event }
                    self.cancelRecording()
                    return event
                }
                return self.handleKeyEvent(event)
            }
        }

        func handleKeyEvent(_ event: NSEvent) -> NSEvent? {
            guard eventMonitor != nil, let owner = recordingWindow,
                  owner.isVisible, event.window === owner else {
                cancelRecording()
                return event
            }
            if event.keyCode == 53 {
                cancelRecording()
                return nil
            }
            let keyCode = Int(event.keyCode)
            let modifiers = ShortcutUtils.carbonModifiers(from: event.modifierFlags)
            guard modifiers != 0 || unmodifiedKeys.contains(keyCode) else {
                DispatchQueue.main.async { self.onKeyRejected?() }
                return nil
            }
            stopMonitoring()
            DispatchQueue.main.async { self.onKeyRecorded?(keyCode, modifiers) }
            return nil
        }

        private func cancelRecording() {
            stopMonitoring()
            DispatchQueue.main.async { self.onCancel?() }
        }
        
        func stopMonitoring() {
            if let recordingObserver {
                NotificationCenter.default.removeObserver(recordingObserver)
                self.recordingObserver = nil
            }
            if let monitor = eventMonitor {
                NSEvent.removeMonitor(monitor)
                eventMonitor = nil
            }
            windowObservers.forEach(NotificationCenter.default.removeObserver)
            windowObservers = []
            recordingWindow = nil
        }
        
        deinit {
            stopMonitoring()
        }
    }
}

struct RecorderOverlay: NSViewRepresentable {
    @Binding var keyCode: Int
    @Binding var modifiers: Int
    @Binding var isRecording: Bool
    var onRecord: ((Int, Int) -> Void)?
    
    func makeNSView(context: Context) -> NSView {
        let view = RecorderView()
        view.onKeyDown = { k, m in
            DispatchQueue.main.async {
                self.keyCode = k
                self.modifiers = m
                self.isRecording = false
                self.onRecord?(k, m)
            }
        }
        view.onFlagsChanged = { m in
            DispatchQueue.main.async {
                self.modifiers = m
            }
        }
        view.onCancel = {
            DispatchQueue.main.async {
                self.isRecording = false
            }
        }
        
        // Set frame to ensure the view is large enough to receive events
        view.frame = CGRect(x: 0, y: 0, width: 200, height: 50)
        
        return view
    }
    
    func updateNSView(_ nsView: NSView, context: Context) {
        // Request first responder through the window
        DispatchQueue.main.async {
            if let window = nsView.window {
                window.makeFirstResponder(nsView)
                print("RecorderOverlay: Requested first responder status")
            } else {
                print("RecorderOverlay: Warning - no window available")
            }
        }
    }
}

class RecorderView: NSView {
    var onKeyDown: ((Int, Int) -> Void)?
    var onFlagsChanged: ((Int) -> Void)?
    var onCancel: (() -> Void)?
    
    override var acceptsFirstResponder: Bool { true }
    
    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        // Set a transparent background to ensure the view is visible and can receive events
        wantsLayer = true
        layer?.backgroundColor = NSColor.clear.cgColor
    }
    
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
    
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard let window = window else { return }
        
        // Make this view the first responder to capture keyboard events
        DispatchQueue.main.async { [weak self] in
            guard let self = self else { return }
            let didBecome = window.makeFirstResponder(self)
            print("RecorderView became first responder: \(didBecome)")
        }
    }
    
    override func keyDown(with event: NSEvent) {
        print("RecorderView keyDown: keyCode=\(event.keyCode)")
        
        if event.keyCode == 53 { // Escape
            print("Escape pressed, cancelling")
            onCancel?()
            return
        }
        
        // Convert NSEvent modifiers to Carbon modifiers
        let carbonModifiers = ShortcutUtils.carbonModifiers(from: event.modifierFlags)
        print("Recording shortcut: keyCode=\(event.keyCode), modifiers=\(carbonModifiers)")
        onKeyDown?(Int(event.keyCode), carbonModifiers)
    }
    
    override func flagsChanged(with event: NSEvent) {
        let carbonModifiers = ShortcutUtils.carbonModifiers(from: event.modifierFlags)
        print("Flags changed: modifiers=\(carbonModifiers)")
        onFlagsChanged?(carbonModifiers)
    }
}

struct ShortcutUtils {
    static let functionKeyCodes = [
        kVK_F1, kVK_F2, kVK_F3, kVK_F4, kVK_F5, kVK_F6, kVK_F7, kVK_F8, kVK_F9, kVK_F10,
        kVK_F11, kVK_F12, kVK_F13, kVK_F14, kVK_F15, kVK_F16, kVK_F17, kVK_F18, kVK_F19
    ]

    static func keycaps(for keyCode: Int, modifiers: Int) -> [String] {
        var keys: [String] = []
        if modifiers & cmdKey != 0 { keys.append("⌘") }
        if modifiers & shiftKey != 0 { keys.append("⇧") }
        if modifiers & optionKey != 0 { keys.append("⌥") }
        if modifiers & controlKey != 0 { keys.append("⌃") }
        keys.append(keyString(for: keyCode) ?? "?")
        return keys
    }

    static func string(for keyCode: Int, modifiers: Int) -> String {
        keycaps(for: keyCode, modifiers: modifiers).joined()
    }

    static func carbonModifiers(from flags: NSEvent.ModifierFlags) -> Int {
        var mods = 0
        if flags.contains(.command) { mods |= cmdKey }
        if flags.contains(.shift) { mods |= shiftKey }
        if flags.contains(.option) { mods |= optionKey }
        if flags.contains(.control) { mods |= controlKey }
        return mods
    }
    
    static func keyString(for keyCode: Int) -> String? {
        // Map common key codes
        switch keyCode {
        case kVK_ANSI_A: return "A"
        case kVK_ANSI_S: return "S"
        case kVK_ANSI_D: return "D"
        case kVK_ANSI_F: return "F"
        case kVK_ANSI_H: return "H"
        case kVK_ANSI_G: return "G"
        case kVK_ANSI_Z: return "Z"
        case kVK_ANSI_X: return "X"
        case kVK_ANSI_C: return "C"
        case kVK_ANSI_V: return "V"
        case kVK_ANSI_B: return "B"
        case kVK_ANSI_Q: return "Q"
        case kVK_ANSI_W: return "W"
        case kVK_ANSI_E: return "E"
        case kVK_ANSI_R: return "R"
        case kVK_ANSI_Y: return "Y"
        case kVK_ANSI_T: return "T"
        case kVK_ANSI_1: return "1"
        case kVK_ANSI_2: return "2"
        case kVK_ANSI_3: return "3"
        case kVK_ANSI_4: return "4"
        case kVK_ANSI_6: return "6"
        case kVK_ANSI_5: return "5"
        case kVK_ANSI_Equal: return "="
        case kVK_ANSI_9: return "9"
        case kVK_ANSI_7: return "7"
        case kVK_ANSI_Minus: return "-"
        case kVK_ANSI_8: return "8"
        case kVK_ANSI_0: return "0"
        case kVK_ANSI_RightBracket: return "]"
        case kVK_ANSI_O: return "O"
        case kVK_ANSI_U: return "U"
        case kVK_ANSI_LeftBracket: return "["
        case kVK_ANSI_I: return "I"
        case kVK_ANSI_P: return "P"
        case kVK_ANSI_L: return "L"
        case kVK_ANSI_J: return "J"
        case kVK_ANSI_Quote: return "'"
        case kVK_ANSI_K: return "K"
        case kVK_ANSI_Semicolon: return ";"
        case kVK_ANSI_Backslash: return "\\"
        case kVK_ANSI_Comma: return ","
        case kVK_ANSI_Slash: return "/"
        case kVK_ANSI_N: return "N"
        case kVK_ANSI_M: return "M"
        case kVK_ANSI_Period: return "."
        case kVK_ANSI_Grave: return "`"
        case kVK_ANSI_KeypadDecimal: return "."
        case kVK_ANSI_KeypadMultiply: return "*"
        case kVK_ANSI_KeypadPlus: return "+"
        case kVK_ANSI_KeypadClear: return "Clear"
        case kVK_ANSI_KeypadDivide: return "/"
        case kVK_ANSI_KeypadEnter: return "Enter"
        case kVK_ANSI_KeypadMinus: return "-"
        case kVK_ANSI_KeypadEquals: return "="
        case kVK_ANSI_Keypad0: return "0"
        case kVK_ANSI_Keypad1: return "1"
        case kVK_ANSI_Keypad2: return "2"
        case kVK_ANSI_Keypad3: return "3"
        case kVK_ANSI_Keypad4: return "4"
        case kVK_ANSI_Keypad5: return "5"
        case kVK_ANSI_Keypad6: return "6"
        case kVK_ANSI_Keypad7: return "7"
        case kVK_ANSI_Keypad8: return "8"
        case kVK_ANSI_Keypad9: return "9"
        case kVK_Return: return "↩"
        case kVK_Tab: return "⇥"
        case kVK_Space: return "␣"
        case kVK_Delete: return "⌫"
        case kVK_Escape: return "⎋"
        case kVK_Command: return "⌘"
        case kVK_Shift: return "⇧"
        case kVK_CapsLock: return "⇪"
        case kVK_Option: return "⌥"
        case kVK_Control: return "⌃"
        case kVK_RightShift: return "⇧"
        case kVK_RightOption: return "⌥"
        case kVK_RightControl: return "⌃"
        case kVK_Function: return "Fn"
        case kVK_F17: return "F17"
        case kVK_VolumeUp: return "Vol+"
        case kVK_VolumeDown: return "Vol-"
        case kVK_Mute: return "Mute"
        case kVK_F18: return "F18"
        case kVK_F19: return "F19"
        case kVK_F20: return "F20"
        case kVK_F5: return "F5"
        case kVK_F6: return "F6"
        case kVK_F7: return "F7"
        case kVK_F3: return "F3"
        case kVK_F8: return "F8"
        case kVK_F9: return "F9"
        case kVK_F11: return "F11"
        case kVK_F13: return "F13"
        case kVK_F16: return "F16"
        case kVK_F14: return "F14"
        case kVK_F10: return "F10"
        case kVK_F12: return "F12"
        case kVK_F15: return "F15"
        case kVK_Help: return "Help"
        case kVK_Home: return "↖"
        case kVK_PageUp: return "⇞"
        case kVK_ForwardDelete: return "⌦"
        case kVK_F4: return "F4"
        case kVK_End: return "↘"
        case kVK_F2: return "F2"
        case kVK_PageDown: return "⇟"
        case kVK_F1: return "F1"
        case kVK_LeftArrow: return "←"
        case kVK_RightArrow: return "→"
        case kVK_DownArrow: return "↓"
        case kVK_UpArrow: return "↑"
        default: return nil
        }
    }
}
