/*
 * DSHLiveBridge — 暴露给 OC 的 Live Activity 控制接口（@objc）。
 * OC 侧 DSHAppDelegate 从 8091 /progress 轮询拿到进度后调用这里启/停灵动岛。
 */
import Foundation
import ActivityKit

@objc(DSHLiveBridge)
class DSHLiveBridge: NSObject {
    @objc static let shared = DSHLiveBridge()

    @objc func startOrUpdate(title: String, verb: String, detail: String,
                             step: Int, total: Int, state: String) {
        guard #available(iOS 16.1, *) else { return }
        let content = DSHProgressAttributes.ContentState(
            verb: verb, detail: detail, step: step, total: total, state: state)
        if let current = Activity<DSHProgressAttributes>.activities.first {
            Task { await current.update(using: content) }
        } else {
            let attrs = DSHProgressAttributes(sessionTitle: title)
            try? Activity.request(
                attributes: attrs,
                content: ActivityContent(state: content, staleDate: Date().addingTimeInterval(60)),
                pushType: nil)
        }
    }

    @objc func end(verb: String, detail: String, step: Int, total: Int, state: String) {
        guard #available(iOS 16.1, *) else { return }
        let content = DSHProgressAttributes.ContentState(
            verb: verb, detail: detail, step: step, total: total, state: state)
        for a in Activity<DSHProgressAttributes>.activities {
            Task { await a.end(using: content, dismissalPolicy: .default) }
        }
    }
}
