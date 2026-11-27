import AMDBCore
import AMDBKit
import SwiftUI

/// The welcome screen's background: columns of trending posters drifting slowly up and down, dimmed so text reads on
/// top. Still with Reduce Motion; the app's ambient gradient until (or unless) posters arrive.
struct PosterWall: View {
    @Environment(AppModel.self) private var app
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var paths: [String] = []

    #if os(tvOS)
    private let columns = 7
    private let posterWidth: CGFloat = 260
    #else
    private let columns = 4
    private let posterWidth: CGFloat = 118
    #endif
    private let spacing: CGFloat = 12
    /// Points a second.
    private let speed: Double = 9

    var body: some View {
        GeometryReader { proxy in
            let height = posterWidth * 1.5
            ZStack {
                Color.black
                if !paths.isEmpty {
                    TimelineView(.animation(paused: reduceMotion)) { timeline in
                        let time = reduceMotion ? 0 : timeline.date.timeIntervalSinceReferenceDate
                        HStack(alignment: .top, spacing: spacing) {
                            ForEach(0..<columns, id: \.self) { column in
                                columnView(column, posterHeight: height, time: time)
                            }
                        }
                        .frame(width: proxy.size.width + posterWidth, alignment: .center)
                        .rotationEffect(.degrees(-8))
                        .scaleEffect(1.15)
                    }
                    .transition(.opacity)
                }
                LinearGradient(colors: [.black.opacity(0.4), .black.opacity(0.78), .black.opacity(0.97)],
                               startPoint: .top, endPoint: .bottom)
                #if os(tvOS)
                // The TV's text sits on the left: darker there.
                LinearGradient(colors: [.black.opacity(0.85), .black.opacity(0.35), .clear],
                               startPoint: .leading, endPoint: .trailing)
                #endif
            }
            .frame(width: proxy.size.width, height: proxy.size.height)
            .clipped()
        }
        .ignoresSafeArea()
        .accessibilityHidden(true)
        .task {
            guard paths.isEmpty, let catalog = app.catalog,
                  let items = try? await catalog.trending(nil) else { return }
            // Who's watching? opened from a Kids profile: only posters of titles rated for the child's age.
            let found = await app.kidsAllowed(items).compactMap(\.posterPath)
            withAnimation(.easeIn(duration: 0.8)) { paths = found }
        }
    }

    /// One column: its posters twice over, scrolled by `time` and wrapped, odd columns up and even ones down.
    private func columnView(_ column: Int, posterHeight: CGFloat, time: Double) -> some View {
        let perColumn = max(paths.count / columns, 4)
        let start = (column * perColumn) % max(paths.count, 1)
        let slice = (0..<perColumn).map { paths[(start + $0) % paths.count] }
        let cycle = Double(perColumn) * Double(posterHeight + spacing)
        let travel = (time * speed + Double(column) * 97).truncatingRemainder(dividingBy: cycle)
        let offset = column.isMultiple(of: 2) ? -travel : travel - cycle
        return VStack(spacing: spacing) {
            ForEach(Array((slice + slice).enumerated()), id: \.offset) { _, path in
                RemoteImage(path: path, size: "w342", seed: path)
                    .frame(width: posterWidth, height: posterHeight)
                    .clipShape(RoundedRectangle(cornerRadius: posterWidth * 0.08))
            }
        }
        .offset(y: offset)
    }
}
