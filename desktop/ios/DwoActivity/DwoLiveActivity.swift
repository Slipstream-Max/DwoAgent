import ActivityKit
import SwiftUI
import WidgetKit

private typealias State = DwoActivityAttributes.ContentState

private struct Mark: View {
  var body: some View {
    Image("DwoAgent").resizable().scaledToFit().frame(width: 20, height: 20)
  }
}

private struct Count: View {
  let state: State
  let stale: Bool
  var body: some View {
    Text(stale ? "–" : String(state.running))
      .font(.system(.callout, design: .rounded).weight(.semibold))
      .monospacedDigit().lineLimit(1).minimumScaleFactor(0.6)
      .accessibilityLabel(stale
        ? (state.english ? "Update pending" : "等待更新")
        : (state.english ? "\(state.running) running" : "\(state.running) 个会话运行中"))
  }
}

private struct Detail: View {
  let state: State
  let stale: Bool
  var body: some View {
    VStack(alignment: .leading, spacing: 7) {
      HStack(spacing: 8) {
        Mark()
        Text(state.title).font(.headline).lineLimit(1).privacySensitive()
        Spacer(minLength: 4)
        if stale {
          Image(systemName: "clock")
        } else if state.finished {
          Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
        } else {
          Text(state.english ? "\(state.running) running" : "\(state.running) 运行中")
            .font(.caption).foregroundStyle(.secondary).fixedSize()
        }
      }
      Text(stale ? (state.english ? "Open to refresh" : "轻点打开以更新状态") : state.body)
        .font(.subheadline).lineLimit(2).foregroundStyle(.secondary).privacySensitive()
      if !stale, !state.finished, let done = state.done, let total = state.total, total > 0 {
        ProgressView(value: Double(done), total: Double(total)).tint(.blue)
      }
    }
  }
}

@main
struct DwoLiveActivity: Widget {
  var body: some WidgetConfiguration {
    ActivityConfiguration(for: DwoActivityAttributes.self) { context in
      Detail(state: context.state, stale: context.isStale)
        .padding(16).widgetURL(context.state.link)
    } dynamicIsland: { context in
      DynamicIsland {
        DynamicIslandExpandedRegion(.bottom) {
          Detail(state: context.state, stale: context.isStale)
            .padding(.horizontal, 6).padding(.bottom, 6)
        }
      } compactLeading: {
        Mark()
      } compactTrailing: {
        Count(state: context.state, stale: context.isStale)
      } minimal: {
        Count(state: context.state, stale: context.isStale)
      }
      .widgetURL(context.state.link)
    }
  }
}
