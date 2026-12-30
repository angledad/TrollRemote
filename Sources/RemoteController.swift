import Foundation
import SwiftUI

struct KeyLogEntry: Identifiable {
    let id = UUID()
    let timestamp: String
    let usagePage: UInt32
    let usage: UInt32
    let actionName: String
}

final class RemoteController: ObservableObject {
    static let shared = RemoteController()

    @Published var isRunning: Bool = false
    @Published var statusMessage: String = "未启动（点击上方开关开始后台监听）"
    @Published var logs: [KeyLogEntry] = []

    /// Customizable tap X position (0.05 ~ 0.35 from screen edge)
    @Published var edgeMargin: Double = 0.12
    /// Swipe duration in seconds
    @Published var swipeDuration: Double = 0.16

    private var lastEventTime: Date = .distantPast
    private let debounceInterval: TimeInterval = 0.12
    private let timeFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm:ss"
        return f
    }()

    init() {
        HIDBridge.shared().onKeyEvent = { [weak self] usagePage, usage, isDown in
            self?.handleKey(usagePage: usagePage, usage: usage, isDown: isDown)
        }
    }

    func toggleService(_ enabled: Bool) {
        if enabled {
            start()
        } else {
            stop()
        }
    }

    func start() {
        var errMsg: NSString?
        let ok = HIDBridge.shared().startListeningWithError(&errMsg)
        if ok {
            KeepAliveManager.shared.start()
            isRunning = true
            statusMessage = "运行中 · 后台静音保活已开启，可直接切去抖音或小说 App"
            appendLog(page: 0, usage: 0, action: "服务已启动（IOKit 监听就绪）")
        } else {
            isRunning = false
            statusMessage = (errMsg as String?) ?? "启动失败"
            appendLog(page: 0, usage: 0, action: "启动失败：\(statusMessage)")
        }
    }

    func stop() {
        HIDBridge.shared().stopListening()
        KeepAliveManager.shared.stop()
        isRunning = false
        statusMessage = "已停止"
        appendLog(page: 0, usage: 0, action: "服务已停止")
    }

    // MARK: - Manual Test Triggers (works without remote)

    func triggerSwipeUp() {
        HIDBridge.shared().swipe(fromX: 0.50, y: 0.78, toX: 0.50, y: 0.22, duration: swipeDuration)
    }

    func triggerSwipeDown() {
        HIDBridge.shared().swipe(fromX: 0.50, y: 0.24, toX: 0.50, y: 0.80, duration: swipeDuration)
    }

    func triggerTapLeft() {
        HIDBridge.shared().tapAtNormalizedX(edgeMargin, y: 0.50)
    }

    func triggerTapRight() {
        HIDBridge.shared().tapAtNormalizedX(1.0 - edgeMargin, y: 0.50)
    }

    func triggerTapCenter() {
        HIDBridge.shared().tapAtNormalizedX(0.50, y: 0.50)
    }

    func triggerDoubleTapLike() {
        HIDBridge.shared().doubleTapAtNormalizedX(0.50, y: 0.48)
    }

    // MARK: - HID Key Mapping (Chromecast / Google TV Remote)

    private func handleKey(usagePage: UInt32, usage: UInt32, isDown: Bool) {
        guard isDown else { return }

        let now = Date()
        if now.timeIntervalSince(lastEventTime) < debounceInterval {
            return
        }
        lastEventTime = now

        var actionName = "未映射（仅记录键码）"

        switch (usagePage, usage) {
        // 方向上 (Keyboard Up 0x52 / Consumer Menu Up 0x42) -> 屏幕下滑（上一个视频）
        case (0x07, 0x52), (0x0C, 0x42):
            triggerSwipeDown()
            actionName = "屏幕下滑（上一条视频）"

        // 方向下 (Keyboard Down 0x51 / Consumer Menu Down 0x43) -> 屏幕上滑（下一个视频）
        case (0x07, 0x51), (0x0C, 0x43):
            triggerSwipeUp()
            actionName = "屏幕上滑（下一条视频）"

        // 方向左 (Keyboard Left 0x50 / Consumer Menu Left 0x44) -> 点左侧（小说上一页）
        case (0x07, 0x50), (0x0C, 0x44):
            triggerTapLeft()
            actionName = "点左侧（小说上一页）"

        // 方向右 (Keyboard Right 0x4F / Consumer Menu Right 0x45) -> 点右侧（小说下一页）
        case (0x07, 0x4F), (0x0C, 0x45):
            triggerTapRight()
            actionName = "点右侧（小说下一页）"

        // 中间确认 OK (Enter 0x28 / Space 0x2C / Consumer Menu Pick 0x41 / PlayPause 0xCD) -> 点中央
        case (0x07, 0x28), (0x07, 0x2C), (0x0C, 0x41), (0x0C, 0xCD):
            triggerTapCenter()
            actionName = "点中央（暂停/呼出菜单）"

        // 返回键 (Escape 0x29 / Consumer AC Back 0x224) -> 双击点赞
        case (0x07, 0x29), (0x0C, 0x224):
            triggerDoubleTapLike()
            actionName = "双击屏幕中央（点赞）"

        default:
            break
        }

        appendLog(page: usagePage, usage: usage, action: actionName)
    }

    private func appendLog(page: UInt32, usage: UInt32, action: String) {
        let entry = KeyLogEntry(
            timestamp: timeFormatter.string(from: Date()),
            usagePage: page,
            usage: usage,
            actionName: action
        )
        logs.insert(entry, at: 0)
        if logs.count > 40 {
            logs.removeLast()
        }
    }

    func clearLogs() {
        logs.removeAll()
    }
}
