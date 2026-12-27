import SwiftUI
import ActivityKit
import UIKit

struct DownloadActivity:ActivityAttributes {
    struct ContentState:Codable,Hashable {
        let job:UUID
        let title:String
        let percent:Int
        let done:Int
        let total:Int
    }
    let batch:UUID
}
#if WIDGET
import WidgetKit
private struct Brand:View {
    let size:CGFloat
    var body:some View {
        Group {
            if let path = Bundle.main.path(forResource:"Badge",ofType:"png"), let icon = UIImage(contentsOfFile:path) {
                Image(uiImage:icon).resizable().clipShape(RoundedRectangle(cornerRadius:size*0.22))
            } else { Image(systemName:"arrow.down.circle.fill").resizable().foregroundStyle(.orange) }
        }.frame(width:size,height:size).accessibilityHidden(true)
    }
}
private struct ProgressRing:View {
    let percent:Int
    var stop = false
    var body:some View {
        ZStack {
            Circle().stroke(Color.white.opacity(0.20),lineWidth:stop ? 4 : 2.5)
            Circle().trim(from:0,to:CGFloat(percent)/100)
                .stroke(.white,style:StrokeStyle(lineWidth:stop ? 4 : 2.5,lineCap:.round))
                .rotationEffect(.degrees(-90))
            if stop { RoundedRectangle(cornerRadius:3).fill(.white).frame(width:13,height:13) }
        }.frame(width:stop ? 34 : 18,height:stop ? 34 : 18)
            .accessibilityLabel(stop ? "Остановить загрузку" : "Загрузка")
            .accessibilityValue("\(percent)%")
    }
}
private struct TransferSummary:View {
    let info:DownloadActivity.ContentState
    var body:some View {
        HStack(spacing:11) {
            Brand(size:35)
            VStack(alignment:.leading,spacing:3) {
                Text(info.title).font(.subheadline.weight(.semibold)).lineLimit(1).privacySensitive()
                Text("\(info.percent)%  ·  Главы \(info.done) из \(info.total)")
                    .font(.caption).foregroundStyle(.secondary).monospacedDigit()
            }.frame(maxWidth:.infinity,alignment:.leading)
            Link(destination:URL(string:"mangalibapp://stop/\(info.job.uuidString)")!) {
                ProgressRing(percent:info.percent,stop:true).frame(width:44,height:44)
            }.accessibilityLabel("Подтвердить остановку в MangaLib")
        }.foregroundStyle(.white)
    }
}
@main struct MangaLibProgress:Widget {
    private let destination = URL(string:"mangalibapp://downloads")
    var body:some WidgetConfiguration {
        ActivityConfiguration(for:DownloadActivity.self) { context in
            VStack(spacing:10) {
                TransferSummary(info:context.state)
                ProgressView(value:Double(context.state.percent),total:100).tint(.orange)
            }.padding(16).activityBackgroundTint(.black.opacity(0.88)).activitySystemActionForegroundColor(.white)
                .widgetURL(destination)
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.bottom) {
                    TransferSummary(info:context.state).padding(.horizontal,6).padding(.bottom,5)
                }
            } compactLeading: { Brand(size:22) }
              compactTrailing: { ProgressRing(percent:context.state.percent).padding(.trailing,2) }
              minimal: { ProgressRing(percent:context.state.percent) }
              .widgetURL(destination).keylineTint(.orange)
        }
    }
}
#else
@MainActor final class IslandController {
    static let shared = IslandController()
    typealias Live = Activity<DownloadActivity>
    private var target:DownloadActivity.ContentState?
    private var working = false
    private var previous:DownloadActivity.ContentState?
    private var last = Date.distantPast
    func show(_ state:DownloadActivity.ContentState?) {
        target = UserDefaults.standard.bool(forKey:"hideIsland") ? nil : state
        guard !working else { return }
        working = true
        Task {
            defer { working = false }
            while true {
                let next = target
                await apply(next)
                if target == next { break }
            }
        }
    }
    private func apply(_ value:DownloadActivity.ContentState?) async {
        let state = ActivityAuthorizationInfo().areActivitiesEnabled ? value : nil
        for activity in Live.activities where activity.attributes.batch != state?.job {
            await activity.end(nil,dismissalPolicy:.immediate)
        }
        guard let state else { previous = nil; return }
        let content = ActivityContent(state:state,staleDate:Date().addingTimeInterval(900))
        if let current = Live.activities.first(where:{$0.attributes.batch == state.job}) {
            if previous == state { return }
            if previous?.done == state.done && previous?.total == state.total &&
               Date().timeIntervalSince(last) < 0.9 {
                try? await Task.sleep(for:.milliseconds(850))
                guard state == target else { return }
            }
            await current.update(content)
        } else {
            guard previous?.job != state.job,UIApplication.shared.applicationState == .active,
                  state == target, !Privacy.isOn else { return }
            do { _ = try Live.request(attributes:DownloadActivity(batch:state.job),content:content,pushType:nil) }
            catch { return }
        }
        previous = state
        last = Date()
    }
}
#endif
