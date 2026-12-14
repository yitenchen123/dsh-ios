/*
 * DSHWidget.swift — DSH 灵动岛 / 锁屏 / 主屏小组件 + 控制中心。
 * 读取 App Group 共享快照，展示手机操控进度。iOS 16 强制灵动岛样式。
 */
import WidgetKit
import SwiftUI
import ActivityKit

struct DSHWidgetBundle: WidgetBundle {
    var body: some Widget {
        DSHProgressWidget()
        if #available(iOS 16.2, *) {
            DSHProgressLiveActivity()
        }
    }
}

// 主屏 / 锁屏小组件。
struct DSHProgressWidget: Widget {
    let kind = "DSHProgressWidget"
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: kind, provider: DSHSnapshotProvider()) { entry in
            DSHProgressCard(entry: entry)
        }
        .configurationDisplayName("DSH 进度")
        .description("手机操控实时进度")
        .supportedFamilies([.systemSmall, .systemMedium, .accessoryCircular, .accessoryRectangular])
    }
}

struct DSHSnapshotEntry: TimelineEntry {
    let date: Date
    let snap: DSHLiveSnapshot
}

struct DSHSnapshotProvider: TimelineProvider {
    func placeholder(in context: Context) -> DSHSnapshotEntry {
        DSHSnapshotEntry(date: Date(), snap: DSHLiveSnapshot())
    }
    func getSnapshot(in context: Context, completion: @escaping (DSHSnapshotEntry) -> Void) {
        completion(DSHSnapshotEntry(date: Date(), snap: DSHLiveActivityManager.readSnapshot() ?? DSHLiveSnapshot()))
    }
    func getTimeline(in context: Context, completion: @escaping (Timeline<DSHSnapshotEntry>) -> Void) {
        let entry = DSHSnapshotEntry(date: Date(), snap: DSHLiveActivityManager.readSnapshot() ?? DSHLiveSnapshot())
        // 每 15 秒刷新一次（控制中心/小组件无推送时的兜底轮询）。
        let timeline = Timeline(entries: [entry], policy: .after(Date().addingTimeInterval(15)))
        completion(timeline)
    }
}

struct DSHProgressCard: View {
    let entry: DSHSnapshotEntry
    @Environment(\.widgetFamily) var family

    var body: some View {
        switch family {
        case .accessoryCircular:
            Gauge(value: progress, label: { Text("DSH") })
                .gaugeStyle(.accessoryCircularCapacity)
        case .accessoryRectangular:
            VStack(alignment: .leading, spacing: 2) {
                Text(entry.snap.verb).font(.headline)
                Text(progressText).font(.caption).foregroundColor(.secondary)
            }
        default:
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Circle().fill(color).frame(width: 10, height: 10)
                    Text(entry.snap.verb).font(.headline).lineLimit(1)
                }
                Text(entry.snap.detail).font(.caption).foregroundColor(.secondary).lineLimit(2)
                ProgressView(value: progress).tint(.blue)
                Text(progressText).font(.caption2).foregroundColor(.secondary)
            }
            .padding()
        }
    }

    var progress: Double {
        entry.snap.total > 0 ? Double(entry.snap.step) / Double(entry.snap.total) : 0
    }
    var progressText: String {
        entry.snap.total > 0 ? "\(entry.snap.step)/\(entry.snap.total)" : entry.snap.state
    }
    var color: Color {
        switch entry.snap.state {
        case "running": return .blue
        case "paused": return .orange
        case "error", "failed": return .red
        case "done": return .green
        default: return .gray
        }
    }
}

// iOS 16 灵动岛 Live Activity 呈现（系统强制药丸/岛形态）。
@available(iOS 16.2, *)
struct DSHProgressLiveActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: DSHProgressAttributes.self) { context in
            // 锁屏 / 横幅呈现
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text(context.attributes.sessionTitle).font(.caption).foregroundColor(.secondary)
                    Spacer()
                    Text(context.state.state).font(.caption2).foregroundColor(.secondary)
                }
                Text(context.state.verb).font(.headline)
                ProgressView(value: context.state.total > 0 ? Double(context.state.step)/Double(context.state.total) : 0)
                Text(context.state.detail).font(.caption).foregroundColor(.secondary).lineLimit(1)
            }
            .padding()
            .activityBackgroundTint(Color(.secondarySystemBackground))
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    Label("\(context.state.step)/\(context.state.total)", systemImage: "gearshape.arrow.trianglehead.2.rotate.rotate")
                }
                DynamicIslandExpandedRegion(.trailing) {
                    Text(context.state.state).foregroundColor(.secondary)
                }
                DynamicIslandExpandedRegion(.bottom) {
                    VStack(alignment: .leading) {
                        Text(context.state.verb).font(.headline)
                        ProgressView(value: context.state.total > 0 ? Double(context.state.step)/Double(context.state.total) : 0)
                        Text(context.state.detail).font(.caption).foregroundColor(.secondary)
                    }
                }
            } compactLeading: {
                Circle().fill(.blue).frame(width: 8, height: 8)
            } compactTrailing: {
                Text("\(context.state.step)/\(context.state.total)").font(.caption2)
            } minimal: {
                Circle().fill(.blue)
            }
        }
    }
}
