/*
 * DSHLiveActivity.swift — DSH 手机操控进度的灵动岛 / 锁屏 Live Activity。
 *
 * 数据来自 App Group 共享容器里的 live-snapshot.json（由 OC 侧 DSHAppGroupStore
 * 原子写 + Darwin 通知触发）。ActivityKit 负责灵动岛/锁屏呈现，WidgetKit 负责
 * 主屏/锁屏小组件，控制中心由 App Intents / Widget 提供。
 *
 * 只在 CI (macos-15 + Xcode) 编译；Linux 沙箱只产出源码。
 */
import ActivityKit
import WidgetKit
import SwiftUI

// App 与 Widget 共享的快照模型（与 OC live-snapshot.json 字段一致）。
struct DSHLiveSnapshot: Codable {
    var verb: String = "待命"
    var detail: String = ""
    var step: Int = 0
    var total: Int = 0
    var state: String = "idle"   // idle / running / paused / done / error
    var updatedAt: TimeInterval = 0
}

// ActivityKit 的静态属性：一次 Activity 生命周期内不变的内容。
struct DSHProgressAttributes: ActivityAttributes {
    public struct ContentState: Codable, Hashable {
        var verb: String
        var detail: String
        var step: Int
        var total: Int
        var state: String
    }
    var sessionTitle: String
}

@available(iOS 16.1, *)
struct DSHLiveActivityManager {
    static let groupID = "group.dev.airdevs.dsh"
    static let snapFile = "live-snapshot.json"

    static func readSnapshot() -> DSHLiveSnapshot? {
        guard let url = FileManager.default
                .containerURL(forSecurityApplicationGroupIdentifier: groupID)?
                .appendingPathComponent(snapFile),
              let data = try? Data(contentsOf: url),
              let snap = try? JSONDecoder().decode(DSHLiveSnapshot.self, from: data) else {
            return nil
        }
        return snap
    }

    @MainActor
    static func startOrUpdate(title: String) {
        let snap = readSnapshot() ?? DSHLiveSnapshot()
        let state = DSHProgressAttributes.ContentState(
            verb: snap.verb, detail: snap.detail,
            step: snap.step, total: snap.total, state: snap.state)
        if let current = Activity<DSHProgressAttributes>.activities.first {
            Task { await current.update(using: state) }
        } else {
            let attrs = DSHProgressAttributes(sessionTitle: title)
            let content = ActivityContent(state: state, staleDate: nil)
            try? Activity.request(attributes: attrs, content: content, pushType: nil)
        }
    }

    @MainActor
    static func end() {
        let snap = readSnapshot() ?? DSHLiveSnapshot()
        let state = DSHProgressAttributes.ContentState(
            verb: snap.verb, detail: snap.detail,
            step: snap.step, total: snap.total, state: snap.state)
        for a in Activity<DSHProgressAttributes>.activities {
            Task { await a.end(using: state, dismissalPolicy: .default) }
        }
    }
}
