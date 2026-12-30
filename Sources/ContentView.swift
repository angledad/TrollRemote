import SwiftUI

struct ContentView: View {
    @ObservedObject private var controller = RemoteController.shared

    var body: some View {
        NavigationView {
            List {
                // 1. Main Switch
                Section {
                    Toggle(isOn: Binding(
                        get: { controller.isRunning },
                        set: { controller.toggleService($0) }
                    )) {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("开启遥控后台服务")
                                .font(.headline)
                            Text(controller.statusMessage)
                                .font(.caption)
                                .foregroundColor(controller.isRunning ? .green : .secondary)
                        }
                    }
                    .tint(.green)
                } header: {
                    Text("服务状态")
                }

                // 2. Key Map Legend
                Section {
                    KeyMapRow(key: "方向 ↑ / ↓", desc: "屏幕下滑 / 上滑（刷抖音切视频）")
                    KeyMapRow(key: "方向 ← / →", desc: "点屏幕左 / 右侧（看小说翻页）")
                    KeyMapRow(key: "中间确认 OK", desc: "点屏幕中央（暂停 / 呼出菜单）")
                    KeyMapRow(key: "返回键 ←", desc: "双击屏幕中央（抖音点赞）")
                } header: {
                    Text("通用键位（免切换模式）")
                }

                // 3. Touch Self-Test
                Section {
                    VStack(spacing: 10) {
                        HStack(spacing: 10) {
                            Button("测试下滑 ↑") { controller.triggerSwipeDown() }
                                .buttonStyle(.bordered)
                            Button("测试上滑 ↓") { controller.triggerSwipeUp() }
                                .buttonStyle(.bordered)
                        }
                        HStack(spacing: 10) {
                            Button("点左翻页") { controller.triggerTapLeft() }
                                .buttonStyle(.bordered)
                            Button("点中暂停") { controller.triggerTapCenter() }
                                .buttonStyle(.bordered)
                            Button("点右翻页") { controller.triggerTapRight() }
                                .buttonStyle(.bordered)
                        }
                        Button("测试双击点赞") { controller.triggerDoubleTapLike() }
                            .buttonStyle(.borderedProminent)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 4)

                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text("小说翻页点击距边缘")
                            Spacer()
                            Text("\(Int(controller.edgeMargin * 100))%")
                                .foregroundColor(.secondary)
                        }
                        Slider(value: $controller.edgeMargin, in: 0.05...0.30, step: 0.01)
                    }
                } header: {
                    Text("触控自测与微调")
                }

                // 4. Live HID Debug Log
                Section {
                    if controller.logs.isEmpty {
                        Text("开启服务后，按遥控器任意按键会在这里显示原始 HID 键码")
                            .font(.caption)
                            .foregroundColor(.secondary)
                    } else {
                        ForEach(controller.logs) { item in
                            VStack(alignment: .leading, spacing: 2) {
                                HStack {
                                    Text(item.timestamp)
                                        .font(.caption2.monospaced())
                                        .foregroundColor(.secondary)
                                    if item.usagePage != 0 || item.usage != 0 {
                                        Text(String(format: "Page=0x%02X Usage=0x%02X", item.usagePage, item.usage))
                                            .font(.caption2.monospaced())
                                            .foregroundColor(.blue)
                                    }
                                }
                                Text(item.actionName)
                                    .font(.footnote)
                            }
                            .padding(.vertical, 2)
                        }
                    }
                } header: {
                    HStack {
                        Text("实时按键抓包日志")
                        Spacer()
                        if !controller.logs.isEmpty {
                            Button("清空") { controller.clearLogs() }
                                .font(.caption)
                        }
                    }
                }
            }
            .navigationTitle("遥控助手")
        }
    }
}

private struct KeyMapRow: View {
    let key: String
    let desc: String

    var body: some View {
        HStack {
            Text(key)
                .font(.subheadline.bold())
                .frame(width: 110, alignment: .leading)
            Text(desc)
                .font(.subheadline)
                .foregroundColor(.secondary)
        }
    }
}
